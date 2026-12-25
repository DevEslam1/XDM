import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:synchronized/synchronized.dart';

import '../interfaces/i_torrent_native.dart';

/// Cached magnet/torrent metadata entry keyed by normalized lowercase infoHash.
class CachedTorrentMetadata {
  final String infoHash;
  final String name;
  final int totalSize;
  final int cachedAtMs;
  final int lastAccessedMs;
  final List<NativeFileInfo> files;
  final int? pieceLength;
  final List<String> trackers;

  const CachedTorrentMetadata({
    required this.infoHash,
    required this.name,
    required this.totalSize,
    required this.cachedAtMs,
    required this.lastAccessedMs,
    required this.files,
    this.pieceLength,
    this.trackers = const [],
  });

  Map<String, dynamic> toJson() => {
        'version': 1,
        'infoHash': infoHash,
        'name': name,
        'totalSize': totalSize,
        'cachedAtMs': cachedAtMs,
        'lastAccessedMs': lastAccessedMs,
        if (pieceLength != null && pieceLength! > 0) 'pieceLength': pieceLength,
        if (trackers.isNotEmpty) 'trackers': trackers,
        'files': [
          for (final f in files)
            {
              'index': f.index,
              'name': f.name,
              'path': f.path,
              'size': f.size,
              'isStreamable': f.isStreamable,
            },
        ],
      };

  static CachedTorrentMetadata? fromJson(Map<String, dynamic> json) {
    if (json['version'] != 1) return null;
    final hash = (json['infoHash'] as String?)?.trim().toLowerCase() ?? '';
    final name = (json['name'] as String?)?.trim() ?? '';
    final totalSize = (json['totalSize'] as num?)?.toInt() ?? 0;
    final rawFiles = json['files'];
    if (hash.isEmpty ||
        totalSize <= 0 ||
        rawFiles is! List ||
        rawFiles.isEmpty) {
      return null;
    }
    final files = <NativeFileInfo>[];
    for (final item in rawFiles) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      files.add(NativeFileInfo(
        index: (map['index'] as num?)?.toInt() ?? files.length,
        name: (map['name'] as String?) ?? '',
        path: (map['path'] as String?) ?? (map['name'] as String? ?? ''),
        size: (map['size'] as num?)?.toInt() ?? 0,
        isStreamable: (map['isStreamable'] as bool?) ?? false,
      ));
    }
    if (files.isEmpty) return null;
    final rawTrackers = json['trackers'];
    final trackers = rawTrackers is List
        ? rawTrackers
            .whereType<String>()
            .map((t) => t.trim())
            .where((t) => t.isNotEmpty)
            .toList()
        : const <String>[];
    final pieceLen = (json['pieceLength'] as num?)?.toInt();
    final now = DateTime.now().millisecondsSinceEpoch;
    return CachedTorrentMetadata(
      infoHash: hash,
      name: name,
      totalSize: totalSize,
      cachedAtMs: (json['cachedAtMs'] as num?)?.toInt() ?? now,
      lastAccessedMs: (json['lastAccessedMs'] as num?)?.toInt() ?? now,
      files: List.unmodifiable(files),
      pieceLength: (pieceLen != null && pieceLen > 0) ? pieceLen : null,
      trackers: List.unmodifiable(trackers),
    );
  }

  /// Converts cached files to the legacy map format used by `DownloadMetadata`.
  List<Map<String, dynamic>> toMetadataFileMaps() => files
      .map((f) => {
            'name': f.name,
            'length': f.size,
            'selected': true,
            'priority': 4,
            'downloadedBytes': 0,
          })
      .toList();
}

/// Bounded persistent LRU cache for magnet/torrent metadata keyed by normalized
/// lowercase infoHash (supports v1 hex, v1 base32, and v2 multihash).
///
/// Uses an in-memory LRU index with debounced persistence so `get()` avoids
/// disk writes on every read, while `put()`, `invalidate()`, `flushIndex()`,
/// and `clear()` persist atomically.
class TorrentMetadataCache {
  TorrentMetadataCache._();

  static const int defaultMaxEntries = 200;
  static const int defaultMaxTotalBytes = 10 * 1024 * 1024; // 10 MiB
  static const Duration defaultFlushDebounce = Duration(seconds: 30);

  static final Lock _lock = Lock();
  static Directory? _cacheDirOverride;
  static int _maxEntries = defaultMaxEntries;
  static int _maxTotalBytes = defaultMaxTotalBytes;
  static Duration _flushDebounce = defaultFlushDebounce;

  static Map<String, Map<String, dynamic>>? _memoryIndex;
  static String? _memoryIndexDirPath;
  static bool _indexDirty = false;
  static Timer? _flushTimer;

  @visibleForTesting
  static int indexDiskWriteCountForTesting = 0;

  @visibleForTesting
  static void configureForTesting({
    Directory? directory,
    int maxEntries = defaultMaxEntries,
    int maxTotalBytes = defaultMaxTotalBytes,
    Duration flushDebounce = defaultFlushDebounce,
  }) {
    _flushTimer?.cancel();
    _flushTimer = null;
    _memoryIndex = null;
    _memoryIndexDirPath = null;
    _indexDirty = false;
    indexDiskWriteCountForTesting = 0;
    _cacheDirOverride = directory;
    _maxEntries = maxEntries;
    _maxTotalBytes = maxTotalBytes;
    _flushDebounce = flushDebounce;
  }

  /// Normalizes either a raw infoHash or a full `magnet:?xt=...` URI into a
  /// safe lowercase hex cache key. Returns `null` if none can be extracted.
  static String? extractNormalizedKey(String infoHashOrMagnet) {
    final trimmed = infoHashOrMagnet.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.toLowerCase().startsWith('magnet:')) {
      final raw = _extractHashFromMagnet(trimmed);
      if (raw == null || raw.isEmpty) return null;
      return _sanitizeKey(_normalizeInfoHashLower(raw));
    }

    return _sanitizeKey(_normalizeInfoHashLower(trimmed));
  }

  static String? _extractHashFromMagnet(String magnetUri) {
    final uri = Uri.tryParse(magnetUri);
    if (uri == null) return null;
    final xts = uri.queryParametersAll['xt'] ?? const [];
    String? v2Fallback;
    for (final xt in xts) {
      final lower = xt.trim().toLowerCase();
      if (lower.startsWith('urn:btih:')) {
        final hash = xt.trim().substring('urn:btih:'.length);
        if (hash.isNotEmpty) return hash;
      } else if (lower.startsWith('urn:btmh:1220')) {
        final hash = xt.trim().substring('urn:btmh:1220'.length);
        if (hash.isNotEmpty) v2Fallback ??= hash;
      }
    }
    return v2Fallback;
  }

  static String _normalizeInfoHashLower(String raw) {
    var cleaned = raw.trim();
    final lower = cleaned.toLowerCase();
    if (lower.startsWith('urn:btih:')) {
      cleaned = cleaned.substring('urn:btih:'.length);
    } else if (lower.startsWith('urn:btmh:1220')) {
      cleaned = cleaned.substring('urn:btmh:1220'.length);
    }
    if (cleaned.length == 32 &&
        RegExp(r'^[A-Za-z2-7]{32}$').hasMatch(cleaned)) {
      final decoded = _base32ToHex(cleaned);
      if (decoded != null) return decoded;
    }
    return cleaned.toLowerCase();
  }

  static String? _base32ToHex(String input) {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
    var bits = 0;
    var value = 0;
    final bytes = <int>[];
    for (final codeUnit in input.toUpperCase().codeUnits) {
      final idx = alphabet.indexOf(String.fromCharCode(codeUnit));
      if (idx < 0) return null;
      value = (value << 5) | idx;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        bytes.add((value >> bits) & 0xff);
      }
    }
    if (bytes.length != 20) return null;
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  static String? _sanitizeKey(String key) {
    final lower = key.trim().toLowerCase();
    if (lower.isEmpty) return null;
    if (!RegExp(r'^[a-z0-9]{16,80}$').hasMatch(lower)) return null;
    return lower;
  }

  static Future<Directory> _resolveDir() async {
    final override = _cacheDirOverride;
    if (override != null) {
      if (!await override.exists()) {
        await override.create(recursive: true);
      }
      return override;
    }
    final appSupport = await getApplicationSupportDirectory();
    final dir = Directory(p.join(appSupport.path, 'torrent_metadata_cache'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static File _indexFile(Directory dir) => File(p.join(dir.path, 'index.json'));
  static File _entryFile(Directory dir, String key) =>
      File(p.join(dir.path, '$key.meta.json'));

  static Future<Map<String, Map<String, dynamic>>> _getIndexLocked(
    Directory dir,
  ) async {
    if (_memoryIndex != null && _memoryIndexDirPath == dir.path) {
      return _memoryIndex!;
    }
    final file = _indexFile(dir);
    final loaded = <String, Map<String, dynamic>>{};
    if (await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (k is String && v is Map) {
              loaded[k] = Map<String, dynamic>.from(v);
            }
          });
        }
      } catch (_) {}
    }
    _memoryIndex = loaded;
    _memoryIndexDirPath = dir.path;
    _indexDirty = false;
    return loaded;
  }

  static Future<void> _writeAtomically(File target, String content) async {
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    if (await target.exists()) {
      try {
        await target.delete();
      } catch (_) {}
    }
    await tmp.rename(target.path);
  }

  static Future<void> _persistIndexLocked(Directory dir) async {
    final index = _memoryIndex;
    if (index == null) return;
    _flushTimer?.cancel();
    _flushTimer = null;
    _indexDirty = false;
    await _writeAtomically(_indexFile(dir), jsonEncode(index));
    indexDiskWriteCountForTesting++;
  }

  static void _scheduleLazyFlush() {
    _indexDirty = true;
    _flushTimer?.cancel();
    _flushTimer = Timer(_flushDebounce, () {
      unawaited(flushIndex());
    });
  }

  /// Flushes any pending in-memory LRU timestamp updates to `index.json`.
  static Future<void> flushIndex() async {
    await _lock.synchronized(() async {
      if (!_indexDirty || _memoryIndex == null) return;
      try {
        final dir = await _resolveDir();
        await _persistIndexLocked(dir);
      } catch (_) {}
    });
  }

  /// Looks up cached metadata by raw infoHash or magnet URI. Updates LRU
  /// access timestamp in memory (lazy disk flush) and auto-cleans corrupt or
  /// TTL-expired entries.
  static Future<CachedTorrentMetadata?> get(
    String infoHashOrMagnet, {
    DateTime? now,
    Duration? maxAge,
  }) async {
    final key = extractNormalizedKey(infoHashOrMagnet);
    if (key == null) return null;

    return _lock.synchronized(() async {
      try {
        final dir = await _resolveDir();
        final file = _entryFile(dir, key);
        if (!await file.exists()) return null;

        final decoded = jsonDecode(await file.readAsString());
        if (decoded is! Map) {
          await _deleteQuietly(file);
          return null;
        }
        final entry = CachedTorrentMetadata.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        if (entry == null) {
          await _deleteQuietly(file);
          return null;
        }

        final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
        if (maxAge != null && (nowMs - entry.cachedAtMs) > maxAge.inMilliseconds) {
          await _deleteQuietly(file);
          final index = await _getIndexLocked(dir);
          if (index.remove(key) != null) {
            await _persistIndexLocked(dir);
          }
          return null;
        }

        final index = await _getIndexLocked(dir);
        final meta = index[key];
        if (meta != null) {
          meta['lastAccessedMs'] = nowMs;
          _scheduleLazyFlush();
        }
        return entry;
      } catch (_) {
        try {
          final dir = await _resolveDir();
          await _deleteQuietly(_entryFile(dir, key));
        } catch (_) {}
        return null;
      }
    });
  }

  /// Persists metadata for [infoHashOrMagnet] if [files] is non-empty and
  /// resolved total size > 0, then runs bounded LRU eviction.
  static Future<bool> put({
    required String infoHashOrMagnet,
    required String name,
    required List<NativeFileInfo> files,
    int? totalSize,
    int? pieceLength,
    List<String> trackers = const [],
    DateTime? now,
  }) async {
    final key = extractNormalizedKey(infoHashOrMagnet);
    if (key == null || files.isEmpty) return false;
    final computedSize = totalSize ??
        files.fold<int>(0, (sum, f) => sum + (f.size > 0 ? f.size : 0));
    if (computedSize <= 0) return false;

    return _lock.synchronized(() async {
      try {
        final dir = await _resolveDir();
        final ts = (now ?? DateTime.now()).millisecondsSinceEpoch;
        final entry = CachedTorrentMetadata(
          infoHash: key,
          name: name.trim(),
          totalSize: computedSize,
          cachedAtMs: ts,
          lastAccessedMs: ts,
          files: List.unmodifiable(files),
          pieceLength:
              (pieceLength != null && pieceLength > 0) ? pieceLength : null,
          trackers: List.unmodifiable(
            trackers.map((t) => t.trim()).where((t) => t.isNotEmpty),
          ),
        );
        final encoded = jsonEncode(entry.toJson());
        final file = _entryFile(dir, key);
        await _writeAtomically(file, encoded);

        final index = await _getIndexLocked(dir);
        index[key] = {
          'lastAccessedMs': ts,
          'byteSize': utf8.encode(encoded).length,
          'name': entry.name,
          'totalSize': computedSize,
          'fileCount': files.length,
        };
        await _evictLocked(dir, index);
        await _persistIndexLocked(dir);
        return true;
      } catch (_) {
        return false;
      }
    });
  }

  /// Removes a single cached torrent metadata entry (e.g. for manual refresh).
  static Future<bool> invalidate(String infoHashOrMagnet) async {
    final key = extractNormalizedKey(infoHashOrMagnet);
    if (key == null) return false;

    return _lock.synchronized(() async {
      try {
        final dir = await _resolveDir();
        final file = _entryFile(dir, key);
        final existed = await file.exists();
        await _deleteQuietly(file);
        final index = await _getIndexLocked(dir);
        final removedFromIndex = index.remove(key) != null;
        if (removedFromIndex) {
          await _persistIndexLocked(dir);
        }
        return existed || removedFromIndex;
      } catch (_) {
        return false;
      }
    });
  }

  static Future<void> _evictLocked(
    Directory dir,
    Map<String, Map<String, dynamic>> index,
  ) async {
    int totalBytes = index.values.fold<int>(
      0,
      (sum, m) => sum + ((m['byteSize'] as num?)?.toInt() ?? 0),
    );
    if (index.length <= _maxEntries && totalBytes <= _maxTotalBytes) return;

    final sortedKeys = index.keys.toList()
      ..sort((a, b) {
        final ta = (index[a]?['lastAccessedMs'] as num?)?.toInt() ?? 0;
        final tb = (index[b]?['lastAccessedMs'] as num?)?.toInt() ?? 0;
        return ta.compareTo(tb);
      });

    for (final k in sortedKeys) {
      if (index.length <= _maxEntries && totalBytes <= _maxTotalBytes) break;
      final removed = index.remove(k);
      totalBytes -= (removed?['byteSize'] as num?)?.toInt() ?? 0;
      await _deleteQuietly(_entryFile(dir, k));
    }
  }

  static Future<void> clear() async {
    await _lock.synchronized(() async {
      _flushTimer?.cancel();
      _flushTimer = null;
      _memoryIndex = {};
      _indexDirty = false;
      try {
        final dir = await _resolveDir();
        if (await dir.exists()) {
          await for (final entity in dir.list()) {
            try {
              await entity.delete(recursive: true);
            } catch (_) {}
          }
        }
      } catch (_) {}
    });
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }
}
