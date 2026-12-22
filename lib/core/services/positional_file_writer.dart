import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:logging/logging.dart';
import 'package:synchronized/synchronized.dart';
import 'download_engine.dart';
import 'engine/engine_exceptions.dart';
import 'service_registry.dart';

final _log = Logger('PositionalFileWriter');

/// I/O failure inside the writer. The engine maps message heuristics
/// (ENOSPC / "space") onto [InsufficientStorageException].
class PositionalFileWriterException implements Exception {
  const PositionalFileWriterException(this.message);
  final String message;
  @override
  String toString() => 'PositionalFileWriterException: $message';
}

/// Buffer for accumulating writes per chunk before performing disk I/O.
class _ChunkBuffer {
  _ChunkBuffer(this.maxCapacity);

  final int maxCapacity;
  int startPos = -1;
  final BytesBuilder builder = BytesBuilder(copy: false);

  int get length => builder.length;
  bool get isEmpty => builder.isEmpty;
  bool get isNotEmpty => builder.isNotEmpty;

  void add(int absolutePosition, Uint8List data) {
    if (isEmpty) {
      startPos = absolutePosition;
    }
    builder.add(data);
  }

  Uint8List takeBytes() {
    final bytes = builder.takeBytes();
    startPos = -1;
    return bytes;
  }
}

/// Random-access writer for chunked downloads with per-chunk handles and write buffers.
class PositionalFileWriter
    implements DisposableService, MemoryPressureListener {
  PositionalFileWriter._({
    required this.path,
    required this.totalSize,
    required this.threadCount,
    int? bufferSize,
    int? maxPendingBytes,
    this.diskWriteBatching = true,
  })  : _bufferSize = bufferSize ?? 256 * 1024,
        maxPendingBytes = maxPendingBytes ?? defaultMaxPendingBytes {
    ServiceRegistry.registerMemoryPressureListener(this);
  }

  static const int defaultMaxPendingBytes = 8 * 1024 * 1024; // 8MB

  /// F23: maps an OS write/flush error onto [InsufficientStorageException]
  /// when it is a disk-full condition — errno 28 (ENOSPC) on POSIX, OS error
  /// 112 (ERROR_DISK_FULL) on Windows, or the message heuristics used by
  /// [_flushBufferInternal]. Returns null for any other error. Shared with
  /// the single-stream path, whose raw RandomAccessFile writes bypass
  /// [write]'s internal mapping.
  static InsufficientStorageException? mapDiskFullError(Object error) {
    if (error is FileSystemException) {
      final osError = error.osError;
      if (osError != null &&
          (osError.errorCode == 28 || osError.errorCode == 112)) {
        return const InsufficientStorageException();
      }
      final msg = error.message.toLowerCase();
      if (msg.contains('no space left') || msg.contains('not enough space')) {
        return const InsufficientStorageException();
      }
    }
    return null;
  }

  final String path;
  final int totalSize;
  final int threadCount;
  final int maxPendingBytes;

  /// When false, each [write] is flushed to the OS immediately instead of being
  /// accumulated in the per-chunk buffer. Trades throughput for a smaller
  /// in-memory footprint and a tighter crash-durability window.
  final bool diskWriteBatching;
  int _bufferSize;
  int _pendingBytes = 0;
  final Lock _metaLock = Lock();

  @visibleForTesting
  int get pendingBytes => _pendingBytes;

  void setBufferSize(int newSize) {
    if (newSize > 0) {
      _bufferSize = newSize;
    }
  }

  /// Optional callback invoked after [bytes] for [bufferKey] at
  /// [absolutePosition] have been written to the OS handle inside
  /// [_flushBufferInternal] (P1 #16 incremental chunk prefix hashing).
  void Function(int bufferKey, int absolutePosition, Uint8List bytes)?
      onBytesFlushed;

  final Map<int, RandomAccessFile> _handles = {};
  final Map<int, Lock> _handleLocks = {};
  final Map<int, _ChunkBuffer> _buffers = {};
  Completer<void>? _drainCompleter;
  bool _closed = false;

  static Future<PositionalFileWriter> open(
    String path, {
    required int totalSize,
    required int threadCount,
    int? bufferSize,
    int? maxPendingBytes,
    bool diskWriteBatching = true,
  }) async {
    try {
      final file = File(path);
      await file.parent.create(recursive: true);
      final raf = await file.open(mode: FileMode.write);
      if (totalSize > 0) {
        await raf.truncate(totalSize);
      }
      await raf.close();

      final writer = PositionalFileWriter._(
        path: path,
        totalSize: totalSize,
        threadCount: threadCount,
        bufferSize: bufferSize,
        maxPendingBytes: maxPendingBytes,
        diskWriteBatching: diskWriteBatching,
      );
      return writer;
    } catch (e) {
      throw PositionalFileWriterException('open failed: $e');
    }
  }

  static Future<PositionalFileWriter> openForResume(
    String path, {
    required int threadCount,
    int? totalSize,
    int? bufferSize,
    int? maxPendingBytes,
    bool diskWriteBatching = true,
  }) async {
    try {
      final file = File(path);
      if (!await file.exists()) {
        await file.parent.create(recursive: true);
        // FIX P0-1 (#2): Use non-truncating writeOnlyAppend + explicit
        // truncate(totalSize) so existing data is never wiped on resume and
        // setPosition()+writeFrom() writes at exact offsets across Windows,
        // Linux, and macOS. (Dart's FileMode.writeOnly sets O_TRUNC/CREATE_ALWAYS.)
        final raf = await file.open(mode: FileMode.writeOnlyAppend);
        try {
          if (totalSize != null && totalSize > 0) {
            await raf.truncate(totalSize);
          }
        } finally {
          await raf.close();
        }
      } else {
        // FIX P0-1 (#2): FileMode.writeOnly sets O_TRUNC and wipes existing
        // resume bytes. FileMode.writeOnlyAppend opens O_WRONLY|O_CREAT without
        // O_TRUNC or O_APPEND (single initial seek), preserving partial data
        // while allowing explicit length management via length()/truncate().
        final raf = await file.open(mode: FileMode.writeOnlyAppend);
        try {
          if (totalSize != null && totalSize > 0) {
            final len = await raf.length();
            if (len != totalSize) {
              await raf.truncate(totalSize);
            }
          }
        } finally {
          await raf.close();
        }
      }

      return PositionalFileWriter._(
        path: path,
        totalSize: totalSize ?? 0,
        threadCount: threadCount,
        bufferSize: bufferSize,
        maxPendingBytes: maxPendingBytes,
        diskWriteBatching: diskWriteBatching,
      );
    } on PositionalFileWriterException {
      rethrow;
    } catch (e) {
      throw PositionalFileWriterException('openForResume failed: $e');
    }
  }

  static const int _maxHandles = 8;

  Future<RandomAccessFile> _getHandle(int threadIndex) async {
    if (_closed) throw const PositionalFileWriterException('writer is closed');
    final key = threadIndex < 0 ? 0 : threadIndex;
    final handleKey = key % _maxHandles;

    if (!_handles.containsKey(handleKey) || !_buffers.containsKey(key)) {
      await _metaLock.synchronized(() async {
        _checkOpen();
        _buffers[key] ??= _ChunkBuffer(_bufferSize);
        if (!_handles.containsKey(handleKey)) {
          try {
            final file = File(path);
            // FIX P0-1 (#2): Use FileMode.writeOnlyAppend (non-truncating;
            // Dart's FileMode.writeOnly passes O_TRUNC and would wipe prior
            // handles' writes and resumed bytes). In Dart VM, writeOnlyAppend
            // opens without O_APPEND (single lseek(SEEK_END) on open), so
            // setPosition()+writeFrom() lands at exact offsets on Windows,
            // Linux, and macOS.
            final raf = await file.open(mode: FileMode.writeOnlyAppend);
            _handles[handleKey] = raf;
            _handleLocks[handleKey] = Lock();
          } catch (e) {
            throw PositionalFileWriterException(
                'failed to open thread handle: $e');
          }
        }
      });
    }
    return _handles[handleKey]!;
  }

  /// Highest absolute file offset written to the OS page cache per buffer key
  /// (chunk index), updated inside [_flushBufferInternal] after `writeFrom`.
  final Map<int, int> _writtenHighWater = {};

  /// FIX(C-2): Highest absolute file offset durably fsynced per buffer key
  /// (chunk index), promoted from [_writtenHighWater] ONLY after
  /// `handle.flush()` completes. Lets callers clamp persisted progress so saved
  /// state can never claim more bytes than are actually durable on disk.
  final Map<int, int> _flushedHighWater = {};

  void _promoteFlushedHighWater(int bufferKey) {
    final written = _writtenHighWater[bufferKey];
    if (written == null) return;
    final flushed = _flushedHighWater[bufferKey] ?? 0;
    if (written > flushed) {
      _flushedHighWater[bufferKey] = written;
    }
  }

  /// Point-in-time copy of per-key flushed high-water offsets.
  Map<int, int> snapshotFlushedHighWater() =>
      Map<int, int>.from(_flushedHighWater);

  /// Discards any unwritten buffered data and resets the durable high-water
  /// offset for [chunkIndex] so a reset/corrupted chunk cannot carry stale
  /// offsets into [_durableStateSnapshot].
  Future<void> resetChunkHighWater(int chunkIndex,
      [int? baselineAbsoluteEnd]) async {
    await _metaLock.synchronized(() async {
      final key = chunkIndex < 0 ? 0 : chunkIndex;
      final handleKey = key % _maxHandles;
      final handleLock = _handleLocks[handleKey];
      void resetState() {
        final buf = _buffers[key];
        if (buf != null && buf.isNotEmpty) {
          final dropped = buf.takeBytes();
          _pendingBytes = math.max(0, _pendingBytes - dropped.length);
          if (_pendingBytes < maxPendingBytes &&
              _drainCompleter != null &&
              !_drainCompleter!.isCompleted) {
            _drainCompleter!.complete();
            _drainCompleter = null;
          }
        }
        if (baselineAbsoluteEnd == null || baselineAbsoluteEnd <= 0) {
          _writtenHighWater.remove(key);
          _flushedHighWater.remove(key);
        } else {
          _writtenHighWater[key] = baselineAbsoluteEnd;
          _flushedHighWater[key] = baselineAbsoluteEnd;
        }
      }

      if (handleLock != null) {
        await handleLock.synchronized(() async {
          resetState();
        });
      } else {
        resetState();
      }
    });
  }

  /// Writes [data] at [absolutePosition].
  Future<void> write(
      int threadIndex, int absolutePosition, Uint8List data) async {
    _checkOpen();
    if (data.isEmpty) return;
    if (absolutePosition < 0) {
      throw const PositionalFileWriterException('negative write position');
    }
    if (totalSize > 0 && absolutePosition + data.length > totalSize) {
      throw PositionalFileWriterException(
          'write exceeds declared total: pos=$absolutePosition '
          'len=${data.length} total=$totalSize');
    }

    // Bounded write buffer: drain when pending bytes exceed maxPendingBytes
    while (_pendingBytes + data.length > maxPendingBytes && !_closed) {
      await flushBuffers();
      if (_pendingBytes + data.length > maxPendingBytes && !_closed) {
        _drainCompleter ??= Completer<void>();
        try {
          await _drainCompleter!.future
              .timeout(const Duration(milliseconds: 100));
        } catch (_) {
          // Timeout fallback - loop will re-evaluate conditions
        }
      }
    }

    final key = threadIndex < 0 ? 0 : threadIndex;
    final handleKey = key % _maxHandles;
    final raf = await _getHandle(key);
    final handleLock = _handleLocks[handleKey]!;
    final buffer = _buffers[key]!;

    try {
      await handleLock.synchronized(() async {
        _checkOpen();

        // Check if write is non-sequential with buffer start
        if (buffer.isNotEmpty &&
            buffer.startPos + buffer.length != absolutePosition) {
          await _flushBufferInternal(raf, buffer, bufferKey: key);
        }

        buffer.add(absolutePosition, data);
        _pendingBytes += data.length;
        _bytesSinceLastFlush += data.length;

        // With batching disabled, push each write straight to the OS instead of
        // waiting for the buffer to reach [_bufferSize].
        if (!diskWriteBatching || buffer.length >= _bufferSize) {
          await _flushBufferInternal(raf, buffer, bufferKey: key);
        }
      });
    } on FileSystemException catch (e) {
      final osError = e.osError;
      if (osError != null &&
          (osError.errorCode == 28 || osError.errorCode == 112)) {
        throw const InsufficientStorageException();
      }
      throw PositionalFileWriterException('write failed: ${e.message}');
    }
  }

  Future<void> _flushBufferInternal(RandomAccessFile raf, _ChunkBuffer buffer,
      {int? bufferKey}) async {
    if (buffer.isEmpty) return;
    final pos = buffer.startPos;
    final bytes = buffer.takeBytes();
    _pendingBytes = math.max(0, _pendingBytes - bytes.length);
    if (_pendingBytes < maxPendingBytes &&
        _drainCompleter != null &&
        !_drainCompleter!.isCompleted) {
      _drainCompleter!.complete();
      _drainCompleter = null;
    }
    try {
      await raf.setPosition(pos);
      await raf.writeFrom(bytes);
      // Track OS page-cache write offset; promoted to _flushedHighWater only
      // after handle.flush() (fsync) succeeds.
      if (bufferKey != null) {
        final end = pos + bytes.length;
        final existing = _writtenHighWater[bufferKey] ?? 0;
        if (end > existing) _writtenHighWater[bufferKey] = end;
        onBytesFlushed?.call(bufferKey, pos, bytes);
      }
    } on FileSystemException catch (e) {
      buffer.add(pos, bytes);
      _pendingBytes += bytes.length;
      // Detect disk-full specifically
      final osError = e.osError;
      if (osError != null &&
          (osError.errorCode == 28 || osError.errorCode == 112)) {
        throw const InsufficientStorageException();
      }
      if (e.message.toLowerCase().contains('no space left') ||
          e.message.toLowerCase().contains('not enough space')) {
        throw const InsufficientStorageException();
      }
      throw PositionalFileWriterException('write failed: $e');
    } catch (e) {
      buffer.add(pos, bytes);
      _pendingBytes += bytes.length;
      throw PositionalFileWriterException('write failed: $e');
    }
  }

  /// Durability barrier for a specific [threadIndex] or all if -1.
  Future<void> flush([int threadIndex = -1]) async {
    _checkOpen();
    if (threadIndex >= 0) {
      final handleKey = threadIndex % _maxHandles;
      final handle = _handles[handleKey];
      final lock = _handleLocks[handleKey];
      final buffer = _buffers[threadIndex];
      if (handle != null && lock != null && buffer != null) {
        await lock.synchronized(() async {
          _checkOpen();
          await _flushBufferInternal(handle, buffer, bufferKey: threadIndex);
          await handle.flush();
          _promoteFlushedHighWater(threadIndex);
        });
      }
    } else {
      await flushAll();
    }
  }

  Future<void> flushAll() async {
    if (_closed) return;
    _checkOpen();
    // FIX(C-1): Take _metaLock while iterating _handles/_buffers. _getHandle
    // can structurally mutate both maps while we await inside per-handle
    // locks, which previously crashed with "Concurrent modification during
    // iteration" mid-download. Callers that already hold _metaLock
    // (readRange/length/close) use _flushAllInternal directly.
    await _metaLock.synchronized(_flushAllInternal);
  }

  /// Must be called while holding [_metaLock] (or when no other mutation can
  /// race us) so map iteration cannot observe concurrent insertion.
  Future<void> _flushAllInternal() async {
    for (final entry in _handles.entries.toList(growable: false)) {
      final handleKey = entry.key;
      final handle = entry.value;
      final lock = _handleLocks[handleKey]!;
      await lock.synchronized(() async {
        if (!_closed) {
          final keysForHandle = <int>[];
          final bufferKeys = _buffers.keys.toList(growable: false);
          for (final bKey in bufferKeys) {
            if (bKey % _maxHandles == handleKey) {
              final buf = _buffers[bKey];
              if (buf != null) {
                keysForHandle.add(bKey);
                await _flushBufferInternal(handle, buf, bufferKey: bKey);
              }
            }
          }
          await handle.flush();
          for (final key in keysForHandle) {
            _promoteFlushedHighWater(key);
          }
        }
      });
    }
  }

  DateTime _lastPacedFlush = DateTime.fromMillisecondsSinceEpoch(0);
  int _bytesSinceLastFlush = 0;
  static const Duration minFlushInterval =
      Duration(milliseconds: 2000); // was 500ms
  static const int flushByteThreshold = 4 * 1024 * 1024; // was 1MB

  /// Paced flush: flushes only if 2000ms has elapsed or 4MB written since last flush (F-01/F-02).
  Future<void> flushPaced() async {
    final now = DateTime.now();
    if (now.difference(_lastPacedFlush) >= minFlushInterval ||
        _bytesSinceLastFlush >= flushByteThreshold) {
      _lastPacedFlush = now;
      _bytesSinceLastFlush = 0;
      await flushBuffers();
    }
  }

  /// Flushes buffered writes to the OS without an fsync barrier. Used for
  /// periodic progress saves where full durability is unnecessary; call
  /// [flushAll] at pause/stop/completion to force durability.
  Future<void> flushBuffers() async {
    _checkOpen();
    // FIX(C-1): Same _metaLock discipline as flushAll.
    await _metaLock.synchronized(_flushBuffersInternal);
  }

  /// Must be called while holding [_metaLock] — see [_flushAllInternal].
  Future<void> _flushBuffersInternal() async {
    for (final entry in _handles.entries.toList(growable: false)) {
      final handleKey = entry.key;
      final handle = entry.value;
      final lock = _handleLocks[handleKey]!;
      await lock.synchronized(() async {
        if (!_closed) {
          final bufferKeys = _buffers.keys.toList(growable: false);
          for (final bKey in bufferKeys) {
            if (bKey % _maxHandles == handleKey) {
              final buf = _buffers[bKey];
              if (buf != null) {
                await _flushBufferInternal(handle, buf, bufferKey: bKey);
              }
            }
          }
        }
      });
    }
  }

  /// Reads a byte range back from disk.
  Future<Uint8List> readRange(int start, int length) async {
    return _metaLock.synchronized(() async {
      _checkOpen();
      await _flushAllInternal();
      RandomAccessFile? tempRaf;
      try {
        final file = File(path);
        tempRaf = await file.open(mode: FileMode.read);
        await tempRaf.setPosition(start);
        final bytes = await tempRaf.read(length);
        return bytes;
      } catch (e) {
        throw PositionalFileWriterException('readRange failed: $e');
      } finally {
        await tempRaf?.close();
      }
    });
  }

  /// Streams a byte range from disk in bounded chunks (default 64 KB) to avoid
  /// loading multi-GB resume prefixes into RAM or holding [_metaLock] across
  /// the entire read.
  Future<void> readRangeStreamed(
    int start,
    int length,
    void Function(Uint8List chunk) onChunk, {
    int chunkSize = 64 * 1024,
  }) async {
    if (length <= 0) return;
    await _metaLock.synchronized(() async {
      _checkOpen();
      await _flushAllInternal();
    });
    RandomAccessFile? tempRaf;
    try {
      final file = File(path);
      tempRaf = await file.open(mode: FileMode.read);
      await tempRaf.setPosition(start);
      var remaining = length;
      while (remaining > 0) {
        final toRead = remaining < chunkSize ? remaining : chunkSize;
        final bytes = await tempRaf.read(toRead);
        if (bytes.isEmpty) break;
        onChunk(bytes);
        remaining -= bytes.length;
      }
    } catch (e) {
      throw PositionalFileWriterException('readRangeStreamed failed: $e');
    } finally {
      await tempRaf?.close();
    }
  }

  Future<int> length() async {
    return _metaLock.synchronized(() async {
      _checkOpen();
      await _flushAllInternal();
      final file = File(path);
      if (await file.exists()) {
        return file.length();
      }
      return 0;
    });
  }

  Future<int> fileSize() => length();

  @override
  void onMemoryPressure() {
    if (!_closed) {
      unawaited(flushBuffers());
    }
  }

  @override
  Future<void> dispose() => close();

  bool get isClosed => _closed;

  Future<void> close() async {
    ServiceRegistry.unregisterMemoryPressureListener(this);
    if (_drainCompleter != null && !_drainCompleter!.isCompleted) {
      try {
        await _drainCompleter!.future.timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
    await _metaLock.synchronized(() async {
      if (_closed) return;
      try {
        await _flushAllInternal(); // let errors propagate
      } on InsufficientStorageException {
        // FIX(C-4): Disk-full must not be swallowed. InsufficientStorageException
        // implements Exception directly (not PositionalFileWriterException), so
        // the previous catch clause silently converted ENOSPC during the final
        // close-flush into a short/holey "complete" file.
        rethrow;
      } on PositionalFileWriterException {
        rethrow; // disk-full must not be swallowed
      } catch (e, st) {
        _log.warning('flushAll during close failed: $e', e, st);
      } finally {
        _closed = true;
        for (final entry in _handles.entries) {
          final handleKey = entry.key;
          final handle = entry.value;
          final lock = _handleLocks[handleKey];
          try {
            if (lock != null) {
              await lock.synchronized(() async {
                final bufferKeys = _buffers.keys.toList(growable: false);
                for (final bKey in bufferKeys) {
                  if (bKey % _maxHandles == handleKey) {
                    final buf = _buffers[bKey];
                    if (buf != null) {
                      try {
                        await _flushBufferInternal(handle, buf,
                            bufferKey: bKey);
                      } catch (e, st) {
                        _log.finest('Flush buffer during close failed', e, st);
                      }
                    }
                  }
                }
                try {
                  await handle.flush();
                } catch (e, st) {
                  _log.finest('Flush handle during close failed', e, st);
                }
                try {
                  await handle.close();
                } catch (e, st) {
                  _log.finest('Close handle in lock failed', e, st);
                }
              });
            } else {
              try {
                await handle.close();
              } catch (e, st) {
                _log.finest('Close handle failed', e, st);
              }
            }
          } catch (e, st) {
            _log.finest('Handle cleanup failed', e, st);
          }
        }
        _handles.clear();
        _handleLocks.clear();
        _buffers.clear();
        _pendingBytes = 0;
        if (_drainCompleter != null && !_drainCompleter!.isCompleted) {
          _drainCompleter!.complete();
          _drainCompleter = null;
        }
      }
    });
  }

  void _checkOpen() {
    if (_closed) {
      throw const PositionalFileWriterException('writer is closed');
    }
  }
}

/// A write batch task in the async write pipeline.
class _WriteBatch {
  final int position;
  final Uint8List data;
  final int? chunkKey;
  _WriteBatch(this.position, this.data, [this.chunkKey]);
}

/// High-throughput write-behind queue for asynchronous disk I/O with backpressure.
class AsyncWritePipeline {
  AsyncWritePipeline(this._raf, {int? maxQueueBytes})
      : maxQueueBytes = maxQueueBytes ?? 8 * 1024 * 1024;

  final RandomAccessFile _raf;
  final int maxQueueBytes;
  final List<_WriteBatch> _queue = [];
  final Lock _drainLock = Lock();
  Completer<void>? _drainCompleter;
  int _queueBytes = 0;
  bool _draining = false;
  bool _closed = false;

  int get queueBytes => _queueBytes;
  bool get isDraining => _draining;

  /// Enqueues [data] to be written at [position]. Suspends if queue exceeds [maxQueueBytes].
  Future<void> enqueue(int position, Uint8List data, [int? chunkKey]) async {
    if (_closed) {
      throw const PositionalFileWriterException('Pipeline is closed');
    }
    _queue.add(_WriteBatch(position, data, chunkKey));
    _queueBytes += data.length;

    // Backpressure enforcement
    if (_queueBytes > maxQueueBytes) {
      _drainCompleter ??= Completer<void>();
      await _drainCompleter!.future.timeout(
        const Duration(milliseconds: 200),
        onTimeout: () => null,
      );
    }

    _triggerDrain();
  }

  void _triggerDrain() {
    if (!_draining && _queue.isNotEmpty && !_closed) {
      unawaited(_drainQueue());
    }
  }

  Future<void> _drainQueue() async {
    await _drainLock.synchronized(() async {
      _draining = true;
      try {
        while (_queue.isNotEmpty && !_closed) {
          final batch = _queue.removeAt(0);
          try {
            await _raf.setPosition(batch.position);
            await _raf.writeFrom(batch.data);
          } finally {
            _queueBytes = math.max(0, _queueBytes - batch.data.length);
          }
        }
      } finally {
        _draining = false;
        if (_queueBytes <= maxQueueBytes / 2 &&
            _drainCompleter != null &&
            !_drainCompleter!.isCompleted) {
          _drainCompleter!.complete();
          _drainCompleter = null;
        }
      }
    });
  }

  /// Flushes all enqueued batches to disk and waits for full drain.
  Future<void> flush() async {
    while (_queue.isNotEmpty && !_closed) {
      await _drainQueue();
    }
    await _raf.flush();
  }

  /// Flushes remaining writes and closes the pipeline.
  Future<void> close() async {
    _closed = true;
    await flush();
    if (_drainCompleter != null && !_drainCompleter!.isCompleted) {
      _drainCompleter!.complete();
      _drainCompleter = null;
    }
  }
}

/// Windowed memory-mapped / windowed buffer writer for large files (> 1 GB).
class MappedFileWriter {
  MappedFileWriter._(this._raf, this._fileSize, this._windowSize);

  final RandomAccessFile _raf;
  final int _fileSize;
  final int _windowSize;
  Uint8List? _windowBuffer;
  int _windowOffset = -1;
  bool _isDirty = false;

  static const int defaultWindowSize = 32 * 1024 * 1024; // 32MB window

  static Future<MappedFileWriter> open(
    String path, {
    required int fileSize,
    int windowSize = defaultWindowSize,
  }) async {
    final file = File(path);
    if (!await file.exists()) {
      await file.parent.create(recursive: true);
    }
    // FIX P0-1 (#2): Use FileMode.append (non-truncating read-write), not
    // FileMode.writeOnly: Dart's FileMode.writeOnly passes O_TRUNC (wiping
    // existing bytes) and forbids read() which write() calls to populate the
    // window. FileMode.append opens without O_APPEND in Dart VM, so
    // length()/truncate()/setPosition()+writeFrom()/read() work at exact offsets
    // across Windows, Linux, and macOS.
    final raf = await file.open(mode: FileMode.append);
    if (fileSize > 0) {
      final len = await raf.length();
      if (len != fileSize) {
        await raf.truncate(fileSize);
      }
    }
    return MappedFileWriter._(raf, fileSize, windowSize);
  }

  /// Writes [data] at [position] utilizing windowed buffering.
  Future<void> write(int position, Uint8List data) async {
    if (data.isEmpty) return;

    // Check if write is completely contained in current active window
    if (_windowBuffer != null &&
        position >= _windowOffset &&
        position + data.length <= _windowOffset + _windowBuffer!.length) {
      _windowBuffer!.setRange(
        position - _windowOffset,
        position - _windowOffset + data.length,
        data,
      );
      _isDirty = true;
      return;
    }

    // Flush existing window if dirty
    await flushWindow();

    // If data size exceeds window size, write directly
    if (data.length >= _windowSize) {
      await _raf.setPosition(position);
      await _raf.writeFrom(data);
      return;
    }

    // Initialize new window around write position
    _windowOffset = (position ~/ _windowSize) * _windowSize;
    final currentWindowLen = math.min(
        _windowSize, _fileSize > 0 ? _fileSize - _windowOffset : _windowSize);
    _windowBuffer = Uint8List(math.max(data.length, currentWindowLen));

    // Read existing file content for this window if present
    await _raf.setPosition(_windowOffset);
    final readBytes = await _raf.read(currentWindowLen);
    if (readBytes.isNotEmpty) {
      _windowBuffer!.setRange(0, readBytes.length, readBytes);
    }

    // Apply write to window buffer
    _windowBuffer!.setRange(
      position - _windowOffset,
      position - _windowOffset + data.length,
      data,
    );
    _isDirty = true;
  }

  Future<void> flushWindow() async {
    if (_isDirty && _windowBuffer != null && _windowOffset >= 0) {
      await _raf.setPosition(_windowOffset);
      await _raf.writeFrom(_windowBuffer!);
      await _raf.flush();
      _isDirty = false;
    }
  }

  Future<void> close() async {
    await flushWindow();
    await _raf.close();
    _windowBuffer = null;
  }
}
