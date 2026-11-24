import 'dart:io';
import 'dart:typed_data';

import 'package:dmx/core/services/engine/engine_exceptions.dart';
import 'package:dmx/core/services/positional_file_writer.dart';
import 'package:flutter_test/flutter_test.dart';

final class _ModeRecorderIOOverrides extends IOOverrides {
  _ModeRecorderIOOverrides(this.targetPath);

  final String targetPath;
  final List<FileMode> observedOpenModes = [];

  @override
  File createFile(String path) {
    final inner = super.createFile(path);
    if (path == targetPath) {
      return _ModeRecorderFile(inner, observedOpenModes);
    }
    return inner;
  }
}

class _ModeRecorderFile implements File {
  _ModeRecorderFile(this._inner, this._observedOpenModes);

  final File _inner;
  final List<FileMode> _observedOpenModes;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) {
    _observedOpenModes.add(mode);
    return _inner.open(mode: mode);
  }

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    _observedOpenModes.add(mode);
    return _inner.openSync(mode: mode);
  }

  @override
  Directory get parent => _inner.parent;

  @override
  Future<bool> exists() => _inner.exists();

  @override
  bool existsSync() => _inner.existsSync();

  @override
  Future<int> length() => _inner.length();

  @override
  int lengthSync() => _inner.lengthSync();

  @override
  String get path => _inner.path;

  @override
  Uri get uri => _inner.uri;

  @override
  File get absolute => _inner.absolute;

  @override
  Future<Uint8List> readAsBytes() => _inner.readAsBytes();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('Unhandled File call: ${invocation.memberName}');
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('pos_writer_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  group('PositionalFileWriter', () {
    test('open creates a new file and pre-allocates', () async {
      final path = '${tempDir.path}/test_open.dat';
      final writer = await PositionalFileWriter.open(
        path,
        totalSize: 1024,
        threadCount: 2,
      );

      final size = await writer.fileSize();
      expect(size, 1024);

      await writer.close();
      final file = File(path);
      expect(await file.exists(), true);
      expect(await file.length(), 1024);
    });

    test(
      'positional_file_writer_resume_does_not_truncate_existing_file',
      () async {
        final path = '${tempDir.path}/test_resume.dat';
        // 1. Create a file with known bytes
        final originalBytes = Uint8List.fromList(
          List.generate(100, (i) => i % 256),
        );
        await File(path).writeAsBytes(originalBytes);

        // 2. Open for resume
        final writer = await PositionalFileWriter.openForResume(
          path,
          threadCount: 2,
        );

        // 3. Write at a middle offset
        final newBytes = Uint8List.fromList([0xFF, 0xFE, 0xFD]);
        await writer.write(0, 50, newBytes);

        // 4. Close and verify
        await writer.close();

        final file = File(path);
        final result = await file.readAsBytes();

        // File length should NOT be reset to zero (should still be 100)
        expect(result.length, 100,
            reason: 'File length must not be reset to zero on resume');

        // Original bytes before written region should be preserved
        expect(result.sublist(0, 50), originalBytes.sublist(0, 50),
            reason: 'Bytes before written region must be preserved');

        // New bytes at offset 50
        expect(result.sublist(50, 53), newBytes,
            reason: 'New bytes must be written at correct offset');

        // Original bytes after written region should be preserved
        expect(result.sublist(53), originalBytes.sublist(53),
            reason: 'Bytes after written region must be preserved');
      },
    );

    test('write preserves data from multiple threads', () async {
      final path = '${tempDir.path}/test_multithread.dat';
      final writer = await PositionalFileWriter.open(
        path,
        totalSize: 200,
        threadCount: 2,
      );

      final thread0Bytes = Uint8List.fromList(List.generate(50, (i) => 0xAB));
      final thread1Bytes = Uint8List.fromList(List.generate(50, (i) => 0xCD));

      await writer.write(0, 0, thread0Bytes);
      await writer.write(1, 100, thread1Bytes);

      await writer.close();

      final result = await File(path).readAsBytes();
      expect(result.sublist(0, 50), thread0Bytes);
      expect(result.sublist(100, 150), thread1Bytes);
      // Gap between writes should remain zero (from preallocation)
      expect(result.sublist(50, 100), List.filled(50, 0));
    });

    test('close is idempotent', () async {
      final path = '${tempDir.path}/test_close_idempotent.dat';
      final writer = await PositionalFileWriter.open(
        path,
        totalSize: 10,
        threadCount: 1,
      );
      await writer.write(0, 0, Uint8List.fromList([1, 2, 3]));
      await writer.close();
      // Second close should not throw
      await writer.close();
    });

    test('write after close throws StateError', () async {
      final path = '${tempDir.path}/test_write_after_close.dat';
      final writer = await PositionalFileWriter.open(
        path,
        totalSize: 10,
        threadCount: 1,
      );
      await writer.close();
      expect(
        () => writer.write(0, 0, Uint8List.fromList([1])),
        throwsA(isA<PositionalFileWriterException>()),
      );
    });

    test('fileSize returns correct length', () async {
      final path = '${tempDir.path}/test_file_size.dat';
      // Create file with known size first
      await File(path).writeAsBytes(Uint8List(42));

      final writer = await PositionalFileWriter.openForResume(
        path,
        threadCount: 1,
      );
      expect(await writer.fileSize(), 42);
      await writer.close();
    });

    test('flushAll writes all pending buffers', () async {
      final path = '${tempDir.path}/test_flush_all.dat';
      final writer = await PositionalFileWriter.open(
        path,
        totalSize: 100,
        threadCount: 2,
      );

      await writer.write(
          0, 0, Uint8List.fromList(List.generate(10, (_) => 0xAA)));
      await writer.write(
          1, 50, Uint8List.fromList(List.generate(10, (_) => 0xBB)));

      // Flush all and verify data on disk
      await writer.flushAll();

      final partial = await File(path).readAsBytes();
      expect(partial.sublist(0, 10), List.filled(10, 0xAA));
      expect(partial.sublist(50, 60), List.filled(10, 0xBB));

      await writer.close();
    });

    test('openForResume creates file if not exists', () async {
      final path = '${tempDir.path}/test_create_if_not_exists.dat';
      final writer = await PositionalFileWriter.openForResume(
        path,
        threadCount: 1,
      );

      expect(await writer.fileSize(), 0);
      await writer.write(0, 0, Uint8List.fromList([42]));
      await writer.close();

      final file = File(path);
      expect(await file.exists(), true);
      expect(await file.length(), 1);
    });

    test(
        'P0-2: multi-chunk out-of-order writes land at exact offsets with non-truncating writeOnlyAppend',
        () async {
      final path = '${tempDir.path}/p0_2_multichunk.dat';
      const chunkLen = 1024;
      const chunkCount = 4;
      const totalSize = chunkLen * chunkCount;

      final chunk0 =
          Uint8List.fromList(List.generate(chunkLen, (i) => 0x10 + (i % 16)));
      final chunk1 =
          Uint8List.fromList(List.generate(chunkLen, (i) => 0x20 + (i % 16)));
      final chunk2 =
          Uint8List.fromList(List.generate(chunkLen, (i) => 0x30 + (i % 16)));
      final chunk3 =
          Uint8List.fromList(List.generate(chunkLen, (i) => 0x40 + (i % 16)));

      final overrides = _ModeRecorderIOOverrides(path);
      await IOOverrides.runWithIOOverrides(() async {
        // 1. Fresh open + out-of-order multi-chunk writes (chunk 3, then 1, then 0).
        final writer = await PositionalFileWriter.open(
          path,
          totalSize: totalSize,
          threadCount: chunkCount,
          bufferSize: 256,
        );
        await writer.write(3, 3 * chunkLen, chunk3);
        await writer.write(1, 1 * chunkLen, chunk1);
        await writer.write(0, 0, chunk0);
        await writer.flushAll();
        await writer.close();

        // 2. Re-open for resume with explicit length check & write remaining chunk 2.
        final resumeWriter = await PositionalFileWriter.openForResume(
          path,
          totalSize: totalSize,
          threadCount: chunkCount,
          bufferSize: 256,
        );
        await resumeWriter.write(2, 2 * chunkLen, chunk2);
        await resumeWriter.flushAll();
        await resumeWriter.close();
      }, overrides);

      // Handles and resume open must use non-truncating FileMode.writeOnlyAppend.
      expect(overrides.observedOpenModes, contains(FileMode.writeOnlyAppend));
      expect(overrides.observedOpenModes, isNot(contains(FileMode.writeOnly)));

      final result = await File(path).readAsBytes();
      expect(result.length, equals(totalSize));
      expect(result.sublist(0, chunkLen), equals(chunk0));
      expect(result.sublist(chunkLen, 2 * chunkLen), equals(chunk1));
      expect(result.sublist(2 * chunkLen, 3 * chunkLen), equals(chunk2));
      expect(result.sublist(3 * chunkLen, 4 * chunkLen), equals(chunk3));
    });

    test(
        'P0-2: openForResume explicit length management extends undersized partial file without truncating prefix',
        () async {
      final path = '${tempDir.path}/p0_2_resume_len.dat';
      final prefix = Uint8List.fromList(List.generate(500, (i) => i % 251));
      await File(path).writeAsBytes(prefix, flush: true);

      final overrides = _ModeRecorderIOOverrides(path);
      await IOOverrides.runWithIOOverrides(() async {
        final writer = await PositionalFileWriter.openForResume(
          path,
          totalSize: 2000,
          threadCount: 2,
          bufferSize: 128,
        );
        expect(await writer.length(), equals(2000));
        await writer.write(1, 1500, Uint8List.fromList(List.filled(200, 0xEE)));
        await writer.close();
      }, overrides);

      expect(overrides.observedOpenModes, contains(FileMode.writeOnlyAppend));
      final bytes = await File(path).readAsBytes();
      expect(bytes.length, equals(2000));
      expect(bytes.sublist(0, 500), equals(prefix));
      expect(bytes.sublist(1500, 1700), equals(List.filled(200, 0xEE)));
    });

    test(
        'P0-2: MappedFileWriter.open preserves existing bytes and supports windowed read-modify-write',
        () async {
      final path = '${tempDir.path}/p0_2_mapped_resume.dat';
      final initial =
          Uint8List.fromList(List.generate(128, (i) => (i + 1) % 256));
      await File(path).writeAsBytes(initial, flush: true);

      final mapped = await MappedFileWriter.open(
        path,
        fileSize: 128,
        windowSize: 32,
      );
      final patch = Uint8List.fromList([0xAA, 0xBB, 0xCC, 0xDD]);
      await mapped.write(40, patch);
      await mapped.close();

      final actual = await File(path).readAsBytes();
      expect(actual.length, equals(128));
      expect(actual.sublist(0, 40), equals(initial.sublist(0, 40)));
      expect(actual.sublist(40, 44), equals(patch));
      expect(actual.sublist(44, 128), equals(initial.sublist(44, 128)));
    });

    test(
        'F23: mapDiskFullError detects POSIX ENOSPC, Windows 112, and messages',
        () {
      expect(
        PositionalFileWriter.mapDiskFullError(
          const FileSystemException('write failed', '', OSError('ENOSPC', 28)),
        ),
        isA<InsufficientStorageException>(),
      );
      expect(
        PositionalFileWriter.mapDiskFullError(
          const FileSystemException(
              'write failed', '', OSError('ERROR_DISK_FULL', 112)),
        ),
        isA<InsufficientStorageException>(),
      );
      expect(
        PositionalFileWriter.mapDiskFullError(
          const FileSystemException('No space left on device'),
        ),
        isA<InsufficientStorageException>(),
      );
      expect(
        PositionalFileWriter.mapDiskFullError(
          const FileSystemException(
              'Permission denied', '', OSError('EACCES', 13)),
        ),
        isNull,
      );
    });

    test(
        'FIX(C-1) & FIX(C-2): concurrent handle creation with flushAll and snapshotFlushedHighWater/resetChunkHighWater',
        () async {
      final path = '${tempDir.path}/c1_c2.dat';
      final writer = await PositionalFileWriter.open(
        path,
        totalSize: 4096,
        threadCount: 4,
        bufferSize: 64,
      );

      await Future.wait([
        for (var t = 0; t < 4; t++)
          writer.write(t, t * 512, Uint8List.fromList(List.filled(128, t + 1))),
        writer.flushBuffers(),
        writer.flushAll(),
      ]);
      await writer.flushAll();

      final hw = writer.snapshotFlushedHighWater();
      expect(hw[0], equals(128));
      expect(hw[1], equals(512 + 128));

      await writer.resetChunkHighWater(1, 512);
      expect(writer.snapshotFlushedHighWater()[1], equals(512));
      await writer.resetChunkHighWater(0);
      expect(writer.snapshotFlushedHighWater().containsKey(0), isFalse);

      await writer.close();
    });
  });
}
