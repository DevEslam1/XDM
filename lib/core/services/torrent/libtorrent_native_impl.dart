import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:libtorrent_dart/libtorrent_dart.dart' as lt;

import '../../domain/torrent_models.dart';
import '../../interfaces/i_torrent_native.dart';
import '../../utils/bencode_decoder.dart';
import '../../utils/url_utils.dart';
import 'native_torrent_pump.dart';

/// Production [ITorrentNative] implementation backed by `libtorrent_dart`
/// (libtorrent-rasterbar 2.0.11 via Dart Native Assets).
///
/// FIX(19): All native `libtorrent_dart` session ownership and periodic polling
/// (`status`, `files`, `pieces`, `peers`, and `alerts`) run on a dedicated
/// native-pump isolate via [NativeTorrentPumpClient]. The UI isolate only
/// consumes typed [NativePumpSnapshot] messages over `ReceivePort`/`SendPort`
/// and serves synchronous getters from the cached latest snapshots.
class LibtorrentNativeImpl implements ITorrentNative {
  LibtorrentNativeImpl({
    @visibleForTesting NativePumpSessionBackend Function()? pumpBackendFactory,
  }) : _pumpBackendFactory =
            pumpBackendFactory ?? defaultLibtorrentPumpBackendFactory;

  final NativePumpSessionBackend Function() _pumpBackendFactory;
  final NativeTorrentPumpClient _pump = NativeTorrentPumpClient();

  bool _initialized = false;
  bool _disposed = false;
  String _cachedVersion = '2.0.11';
  int _nextExternalId = 1;
  int _lastPollDurationUs = 0;
  int _snapshotCount = 0;

  NativeBtConfig _currentConfig = const NativeBtConfig();

  final Set<int> _activeExternalIds = {};
  final Map<int, String> _knownInfoHashV1 = {};
  final Map<int, String> _knownInfoHashV2 = {};
  final Map<int, String> _knownNames = {};
  final Map<int, NativeTorrentStatus> _latestStatuses = {};
  final Map<int, List<NativeFileInfo>> _latestFiles = {};
  final Map<int, List<int>> _latestPriorities = {};
  final Map<int, List<PeerConnectionQuality>> _latestPeers = {};
  final Map<int, List<NativeTrackerInfo>> _latestTrackers = {};
  final Map<int, Set<String>> _latestWebSeeds = {};

  StreamController<NativeAlertEvent> _alertController =
      StreamController<NativeAlertEvent>.broadcast();
  StreamController<Map<int, NativeTorrentStatus>> _statusController =
      StreamController<Map<int, NativeTorrentStatus>>.broadcast();

  static const Set<String> _streamableExtensions = {
    'mp4',
    'mkv',
    'avi',
    'mov',
    'webm',
    'mp3',
    'flac',
    'm4a',
    'wav',
    'ogg',
    'ts',
    'm4v',
  };

  @visibleForTesting
  static int get activeIsolateCountForTesting =>
      NativeTorrentPumpClient.activeIsolateCount;

  @visibleForTesting
  int get lastPollDurationUsForTesting => _lastPollDurationUs;

  @visibleForTesting
  int get snapshotCountForTesting => _snapshotCount;

  @override
  bool get isInitialized => _initialized && !_disposed;

  @override
  String get libraryVersion => isInitialized ? _cachedVersion : 'unknown';

  @override
  String? get bridgeDiagnostics =>
      'libtorrent_dart 1.2.1 (libtorrent ${isInitialized ? _cachedVersion : '2.0.11'})';

  @override
  bool get isBridgeCompatible => true;

  @override
  TorrentNativeCapabilities get capabilities =>
      const TorrentNativeCapabilities.v2011();

  @override
  bool get forceRecheckSupported => capabilities.forceRecheck;

  @override
  Stream<NativeAlertEvent> get alertStream => _alertController.stream;

  @override
  Stream<Map<int, NativeTorrentStatus>> get statusStream =>
      _statusController.stream;

  @override
  Future<void> init({
    String listenInterface = '',
    int downloadLimit = 0,
    int uploadLimit = 0,
    Duration pollInterval = const Duration(milliseconds: 600),
    bool fetchTrackers = true,
    String? defaultSavePath,
  }) async {
    if (_initialized && !_disposed) return;
    _disposed = false;
    if (_alertController.isClosed) {
      _alertController = StreamController<NativeAlertEvent>.broadcast();
    }
    if (_statusController.isClosed) {
      _statusController =
          StreamController<Map<int, NativeTorrentStatus>>.broadcast();
    }

    final initialConfig = NativeBtConfig(
      downloadRateLimit: downloadLimit > 0 ? downloadLimit : 0,
      uploadRateLimit: uploadLimit > 0 ? uploadLimit : 0,
    );
    _currentConfig = initialConfig;

    _cachedVersion = await _pump.start(
      listenInterface: listenInterface,
      config: initialConfig,
      pollInterval: pollInterval,
      fetchTrackers: fetchTrackers,
      backendFactory: _pumpBackendFactory,
      onSnapshot: _handlePumpSnapshot,
    );

    _initialized = true;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _initialized = false;

    await _pump.dispose();

    _activeExternalIds.clear();
    _knownInfoHashV1.clear();
    _knownInfoHashV2.clear();
    _knownNames.clear();
    _latestStatuses.clear();
    _latestFiles.clear();
    _latestPriorities.clear();
    _latestPeers.clear();
    _latestTrackers.clear();
    _latestWebSeeds.clear();

    if (!_alertController.isClosed) {
      await _alertController.close();
    }
    if (!_statusController.isClosed) {
      await _statusController.close();
    }
  }

  void _handlePumpSnapshot(NativePumpSnapshot snapshot) {
    if (!isInitialized) return;
    _snapshotCount++;
    _lastPollDurationUs = snapshot.pollDurationUs;

    if (!_alertController.isClosed) {
      for (final alert in snapshot.alerts) {
        _alertController.add(alert);
      }
    }

    for (final entry in snapshot.files.entries) {
      if (_activeExternalIds.contains(entry.key)) {
        _latestFiles[entry.key] = entry.value;
      }
    }

    for (final entry in snapshot.peers.entries) {
      if (_activeExternalIds.contains(entry.key)) {
        _latestPeers[entry.key] = entry.value;
      }
    }

    final mergedStatuses = <int, NativeTorrentStatus>{};
    for (final entry in snapshot.statuses.entries) {
      final id = entry.key;
      if (!_activeExternalIds.contains(id)) continue;

      var status = entry.value;
      final cachedPriorities = _latestPriorities[id] ??
          _latestStatuses[id]?.filePriorities ??
          const <int>[];
      if (snapshot.unchangedPrioritiesIds.contains(id) &&
          cachedPriorities.isNotEmpty) {
        status = status.copyWith(filePriorities: cachedPriorities);
      } else if (status.filePriorities.isNotEmpty) {
        _latestPriorities[id] = status.filePriorities;
      }

      if (snapshot.unchangedPiecesIds.contains(id)) {
        final prevPieces = _latestStatuses[id]?.pieces;
        if (prevPieces != null && prevPieces.isNotEmpty) {
          status = status.copyWith(pieces: prevPieces);
        }
      }

      if (status.name.isNotEmpty) {
        _knownNames[id] = status.name;
      } else if ((_knownNames[id] ?? '').isNotEmpty) {
        status = status.copyWith(name: _knownNames[id]);
      }

      if (status.infoHashV1.isNotEmpty) {
        _knownInfoHashV1[id] = status.infoHashV1.toLowerCase();
      }
      if (status.infoHashV2.isNotEmpty) {
        _knownInfoHashV2[id] = status.infoHashV2.toLowerCase();
      }

      _latestStatuses[id] = status;
      mergedStatuses[id] = status;
    }

    if (!_statusController.isClosed && mergedStatuses.isNotEmpty) {
      _statusController.add(mergedStatuses);
    }
  }

  @override
  int addMagnet(
    String magnetUri,
    String savePath, {
    bool streamOnly = false,
    List<int>? resumeData,
  }) {
    if (!isInitialized) return -1;

    final parsed = parseMagnetUrl(magnetUri);
    final initialName = parsed['name'] ?? '';
    final v1 = parsed['infoHashV1'] ?? parsed['infoHash'] ?? '';
    final v2 = parsed['infoHashV2'] ?? '';

    final externalId = _nextExternalId++;
    _activeExternalIds.add(externalId);
    if (initialName.isNotEmpty) _knownNames[externalId] = initialName;
    if (v1.isNotEmpty) _knownInfoHashV1[externalId] = v1.toLowerCase();
    if (v2.isNotEmpty) _knownInfoHashV2[externalId] = v2.toLowerCase();

    _pump.send(
      'addMagnet',
      id: externalId,
      payload: {
        'magnetUri': magnetUri,
        'savePath': savePath,
        'streamOnly': streamOnly,
        'resumeData': resumeData,
        'initialName': initialName,
        'infoHashV1': v1,
        'infoHashV2': v2,
      },
    );

    return externalId;
  }

  @override
  int addTorrentFile(
    String filePath,
    String savePath, {
    bool streamOnly = false,
    List<int>? resumeData,
  }) {
    if (!isInitialized) return -1;

    var initialName = '';
    var v1 = '';
    var v2 = '';
    final preParsedFiles = <NativeFileInfo>[];
    try {
      final bytes = File(filePath).readAsBytesSync();
      final meta = BencodeDecoder.parseTorrentBytes(bytes);
      if (meta != null) {
        initialName = (meta['name'] as String?) ?? '';
        v1 = (meta['infoHashV1'] as String?) ??
            (meta['infoHash'] as String?) ??
            '';
        v2 = (meta['infoHashV2'] as String?) ?? '';
        final rawFiles = meta['files'];
        if (rawFiles is List) {
          for (var i = 0; i < rawFiles.length; i++) {
            final row = rawFiles[i];
            if (row is Map) {
              final relPath = (row['name'] as String?) ?? '';
              final size = (row['length'] as num?)?.toInt() ?? 0;
              preParsedFiles.add(
                NativeFileInfo(
                  index: i,
                  name: _basename(relPath),
                  path: relPath,
                  size: size,
                  isStreamable: _isStreamablePath(relPath),
                ),
              );
            }
          }
        }
      }
    } catch (_) {}

    final externalId = _nextExternalId++;
    _activeExternalIds.add(externalId);
    if (initialName.isNotEmpty) _knownNames[externalId] = initialName;
    if (v1.isNotEmpty) _knownInfoHashV1[externalId] = v1.toLowerCase();
    if (v2.isNotEmpty) _knownInfoHashV2[externalId] = v2.toLowerCase();
    if (preParsedFiles.isNotEmpty) {
      _latestFiles[externalId] = List.unmodifiable(preParsedFiles);
    }

    _pump.send(
      'addTorrentFile',
      id: externalId,
      payload: {
        'filePath': filePath,
        'savePath': savePath,
        'streamOnly': streamOnly,
        'resumeData': resumeData,
        'initialName': initialName,
        'infoHashV1': v1,
        'infoHashV2': v2,
      },
    );

    return externalId;
  }

  @override
  void removeTorrent(int id, {bool deleteFiles = false}) {
    if (id < 0 || !isInitialized) return;
    _activeExternalIds.remove(id);
    _knownInfoHashV1.remove(id);
    _knownInfoHashV2.remove(id);
    _knownNames.remove(id);
    _latestStatuses.remove(id);
    _latestFiles.remove(id);
    _latestPriorities.remove(id);
    _latestPeers.remove(id);
    _latestTrackers.remove(id);
    _latestWebSeeds.remove(id);

    _pump.send(
      'removeTorrent',
      id: id,
      payload: {'deleteFiles': deleteFiles},
    );
  }

  @override
  Future<void> pauseTorrent(int id, {bool graceful = true}) async {
    if (id < 0 || !isInitialized) return;
    try {
      await _pump.request<void>(
        'pauseTorrent',
        id: id,
        payload: {'graceful': graceful},
      );
    } catch (e) {
      debugPrint('[LibtorrentNative] pauseTorrent($id) failed: $e');
    }
  }

  @override
  Future<void> resumeTorrent(int id) async {
    if (id < 0 || !isInitialized) return;
    try {
      await _pump.request<void>('resumeTorrent', id: id);
    } catch (e) {
      debugPrint('[LibtorrentNative] resumeTorrent($id) failed: $e');
    }
  }

  @override
  void recheckTorrent(int id) {
    if (id < 0 || !isInitialized) return;
    _pump.send('recheckTorrent', id: id);
  }

  @override
  Future<bool> moveStorage(int id, String newPath, {int flags = 0}) async {
    if (id < 0 || !isInitialized || newPath.trim().isEmpty) return false;
    try {
      final result = await _pump.request<bool>(
        'moveStorage',
        id: id,
        payload: {'newPath': newPath, 'flags': flags},
      );
      return result == true;
    } catch (_) {
      return false;
    }
  }

  @override
  NativeTorrentStatus? getTorrentStatus(int id) {
    if (id < 0 || !isInitialized) return null;
    return _latestStatuses[id];
  }

  @override
  Map<int, NativeTorrentStatus> getAllTorrentStatuses() {
    if (!isInitialized || _latestStatuses.isEmpty) return const {};
    return Map<int, NativeTorrentStatus>.unmodifiable(_latestStatuses);
  }

  /// Decodes piece availability bytes from `TorrentHandle.getPieces()`.
  ///
  /// FIX(17): Verified against `libtorrent_dart 1.2.0` source
  /// (`lib/src/high_level/torrent_handle.dart` & `README.md`): `getPieces()`
  /// returns one owned byte (`0` or `1`) per piece (`length == numPieces`).
  /// If a caller or future bridge instead supplies an MSB-first packed
  /// bitfield (`length == ceil(expectedNumPieces / 8) < expectedNumPieces`),
  /// unpack bits so `pieces` and `piecesDone` remain exact.
  static ({List<bool> pieces, int piecesDone, int numPieces})
      decodePiecesAvailability(
    Uint8List pieceBytes, {
    int expectedNumPieces = 0,
  }) {
    if (pieceBytes.isEmpty) {
      return (
        pieces: const <bool>[],
        piecesDone: 0,
        numPieces: expectedNumPieces > 0 ? expectedNumPieces : 0,
      );
    }

    final List<bool> pieces;
    final packedByteLen =
        expectedNumPieces > 0 ? (expectedNumPieces + 7) ~/ 8 : 0;
    if (expectedNumPieces > 1 &&
        pieceBytes.length < expectedNumPieces &&
        pieceBytes.length == packedByteLen) {
      // Unpack MSB-first bitfield (bit 0 of byte 0 is 0x80).
      pieces = List<bool>.generate(expectedNumPieces, (i) {
        final byte = pieceBytes[i >> 3];
        final mask = 0x80 >> (i & 7);
        return (byte & mask) != 0;
      }, growable: false);
    } else {
      final count =
          expectedNumPieces > 0 && pieceBytes.length > expectedNumPieces
              ? expectedNumPieces
              : pieceBytes.length;
      pieces = List<bool>.generate(
        count,
        (i) => pieceBytes[i] != 0,
        growable: false,
      );
    }

    var done = 0;
    for (final have in pieces) {
      if (have) done++;
    }
    return (
      pieces: pieces,
      piecesDone: done,
      numPieces: expectedNumPieces > 0 ? expectedNumPieces : pieces.length,
    );
  }

  String _basename(String path) {
    final norm = path.replaceAll('\\', '/');
    final idx = norm.lastIndexOf('/');
    return idx >= 0 ? norm.substring(idx + 1) : norm;
  }

  bool _isStreamablePath(String path) {
    final dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return false;
    return _streamableExtensions
        .contains(path.substring(dot + 1).toLowerCase());
  }

  @override
  List<NativeFileInfo> getFiles(int id) {
    if (id < 0 || !isInitialized) return const [];
    return _latestFiles[id] ?? const [];
  }

  @override
  void setFilePriorities(int id, List<int> priorities) {
    if (id < 0 || !isInitialized) return;
    final copy = List<int>.unmodifiable(priorities);
    _latestPriorities[id] = copy;
    final existing = _latestStatuses[id];
    if (existing != null) {
      _latestStatuses[id] = existing.copyWith(filePriorities: copy);
    }
    _pump.send(
      'setFilePriorities',
      id: id,
      payload: {'priorities': List<int>.from(priorities)},
    );
  }

  @override
  List<int> getFilePriorities(int id) {
    if (id < 0 || !isInitialized) return const [];
    return _latestPriorities[id] ??
        _latestStatuses[id]?.filePriorities ??
        const [];
  }

  @override
  List<int> getFileProgress(int id) {
    if (id < 0 || !isInitialized) return const [];
    return _latestStatuses[id]?.fileProgress ?? const [];
  }

  @override
  Future<List<PeerConnectionQuality>> getPeers(int torrentId) async {
    if (torrentId < 0 || !isInitialized) return const [];
    final cached = _latestPeers[torrentId];
    if (cached != null) return cached;
    try {
      final peers = await _pump.request<List<PeerConnectionQuality>>(
        'getPeers',
        id: torrentId,
        timeout: const Duration(seconds: 2),
      );
      if (peers != null) {
        _latestPeers[torrentId] = peers;
        return peers;
      }
    } catch (_) {}
    return const [];
  }

  @override
  Future<List<int>?> saveResumeData(
    int id, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (id < 0 || !isInitialized) return null;
    try {
      return await _pump.request<List<int>>(
        'saveResumeData',
        id: id,
        timeout: timeout,
      );
    } catch (e) {
      debugPrint('[LibtorrentNative] saveResumeData($id) failed: $e');
      return null;
    }
  }

  @override
  bool loadResumeData(int id, List<int> data) {
    // libtorrent 2.x applies resume data at add_torrent time via
    // addMagnet(..., resumeData:) or addTorrentFile(..., resumeData:).
    return false;
  }

  @override
  void setDownloadLimit(int bps) {
    final safeBps = bps < 0 ? 0 : bps;
    _currentConfig = _currentConfig.copyWith(downloadRateLimit: safeBps);
    if (!isInitialized) return;
    _pump.send('setDownloadLimit', payload: {'bps': safeBps});
  }

  @override
  void setUploadLimit(int bps) {
    final safeBps = bps < 0 ? 0 : bps;
    _currentConfig = _currentConfig.copyWith(uploadRateLimit: safeBps);
    if (!isInitialized) return;
    _pump.send('setUploadLimit', payload: {'bps': safeBps});
  }

  @override
  void setTorrentDownloadLimit(int id, int bps) {
    if (!isInitialized || !_activeExternalIds.contains(id)) return;
    final safeBps = bps < 0 ? 0 : bps;
    _pump.send('setTorrentDownloadLimit', id: id, payload: {'bps': safeBps});
  }

  @override
  void setTorrentUploadLimit(int id, int bps) {
    if (!isInitialized || !_activeExternalIds.contains(id)) return;
    final safeBps = bps < 0 ? 0 : bps;
    _pump.send('setTorrentUploadLimit', id: id, payload: {'bps': safeBps});
  }

  @override
  void configureSession(NativeBtConfig config) {
    _currentConfig = config;
    if (!isInitialized) return;
    _pump.send('configureSession', payload: {'config': config});
  }

  @override
  void setPollInterval(Duration interval) {
    if (!isInitialized) return;
    final clampedMs = interval.inMilliseconds.clamp(250, 10000);
    _pump.send('setPollInterval', payload: {'intervalMs': clampedMs});
  }

  @override
  void setPeerPollingEnabled(int torrentId, bool enabled) {
    if (!isInitialized || torrentId < 0) return;
    if (!enabled) {
      _latestPeers.remove(torrentId);
    }
    _pump.send(
      'setPeerPollingEnabled',
      id: torrentId,
      payload: {'enabled': enabled},
    );
  }

  @visibleForTesting
  NativeBtConfig get currentConfigForTesting => _currentConfig;

  @override
  NativeBtConfig getDefaultConfig() => const NativeBtConfig();

  @override
  List<NativeTrackerInfo> getTrackers(int id) {
    if (id < 0 || !isInitialized) return const [];
    return _latestTrackers[id] ?? const [];
  }

  @override
  void addTracker(int id, String trackerUrl, {int tier = 0}) {
    final clean = trackerUrl.trim();
    if (id < 0 || !isInitialized || clean.isEmpty) return;
    final list = _latestTrackers.putIfAbsent(id, () => []);
    if (!list.any((t) => t.url == clean)) {
      list.add(
        NativeTrackerInfo(
          url: clean,
          tier: tier,
          status: 'active',
          seeds: 0,
          peers: 0,
          message: '',
        ),
      );
    }
    _pump.send(
      'addTracker',
      id: id,
      payload: {'trackerUrl': clean, 'tier': tier},
    );
  }

  @override
  void removeTracker(int id, String trackerUrl) {
    if (id < 0 || !isInitialized) return;
    final clean = trackerUrl.trim();
    _latestTrackers[id]?.removeWhere((t) => t.url.trim() == clean);
    _pump.send(
      'removeTracker',
      id: id,
      payload: {'trackerUrl': clean},
    );
  }

  @override
  void announceNow(int id) {
    if (id < 0 || !isInitialized) return;
    _pump.send('announceNow', id: id);
  }

  @override
  void setSequentialDownload(int id, bool enabled) {
    if (id < 0 || !isInitialized) return;
    _pump.send(
      'setSequentialDownload',
      id: id,
      payload: {'enabled': enabled},
    );
  }

  @override
  void setSuperSeeding(int id, bool enabled) {
    if (id < 0 || !isInitialized) return;
    _pump.send(
      'setSuperSeeding',
      id: id,
      payload: {'enabled': enabled},
    );
  }

  @override
  void setPieceDeadline(int id, int pieceIndex, int deadlineMs) {
    if (id < 0 || !isInitialized) return;
    _pump.send(
      'setPieceDeadline',
      id: id,
      payload: {'pieceIndex': pieceIndex, 'deadlineMs': deadlineMs},
    );
  }

  static void _encodeBencode(dynamic value, BytesBuilder out) {
    if (value is int) {
      out.add(utf8.encode('i${value}e'));
    } else if (value is Uint8List) {
      out.add(utf8.encode('${value.length}:'));
      out.add(value);
    } else if (value is List<int>) {
      out.add(utf8.encode('${value.length}:'));
      out.add(value);
    } else if (value is String) {
      final bytes = utf8.encode(value);
      out.add(utf8.encode('${bytes.length}:'));
      out.add(bytes);
    } else if (value is List) {
      out.addByte(0x6C); // 'l'
      for (final item in value) {
        _encodeBencode(item, out);
      }
      out.addByte(0x65); // 'e'
    } else if (value is Map) {
      out.addByte(0x64); // 'd'
      final entries = value.entries.map((e) {
        final keyBytes = e.key is Uint8List
            ? e.key as Uint8List
            : Uint8List.fromList(utf8.encode(e.key.toString()));
        return MapEntry(keyBytes, e.value);
      }).toList()
        ..sort((a, b) {
          final len = a.key.length < b.key.length ? a.key.length : b.key.length;
          for (var i = 0; i < len; i++) {
            final diff = a.key[i] - b.key[i];
            if (diff != 0) return diff;
          }
          return a.key.length - b.key.length;
        });
      for (final entry in entries) {
        out.add(utf8.encode('${entry.key.length}:'));
        out.add(entry.key);
        _encodeBencode(entry.value, out);
      }
      out.addByte(0x65); // 'e'
    } else {
      throw FormatException('Unsupported bencode value type: ${value.runtimeType}');
    }
  }

  @override
  Future<String?> createTorrent({
    required String sourcePath,
    required String outputPath,
    required List<String> trackers,
    String comment = '',
    int pieceSize = 0,
    bool isPrivate = false,
    List<String> webSeeds = const [],
    String sourceTag = '',
  }) async {
    if (sourcePath.isEmpty || outputPath.isEmpty) return null;
    if (!File(sourcePath).existsSync() && !Directory(sourcePath).existsSync()) {
      return null;
    }
    try {
      final outDir = File(outputPath).parent;
      if (!outDir.existsSync()) {
        outDir.createSync(recursive: true);
      }
      final cleanTrackers =
          trackers.map((t) => t.trim()).where((t) => t.isNotEmpty).toList();
      final cleanWebSeeds =
          webSeeds.map((w) => w.trim()).where((w) => w.isNotEmpty).toList();
      final cleanComment = comment.trim();
      final cleanSourceTag = sourceTag.trim();

      return await Isolate.run(() {
        lt.createTorrentFile(
          sourcePath: sourcePath,
          outputPath: outputPath,
          trackerUrl: cleanTrackers.isNotEmpty ? cleanTrackers.first : null,
          pieceSize: pieceSize,
        );
        final outFile = File(outputPath);
        if (!outFile.existsSync()) return null;

        final needsPatch = isPrivate ||
            cleanTrackers.length > 1 ||
            cleanComment.isNotEmpty ||
            cleanWebSeeds.isNotEmpty ||
            cleanSourceTag.isNotEmpty;
        if (needsPatch) {
          final rawBytes = outFile.readAsBytesSync();
          final decoded = BencodeDecoder(rawBytes).decode();
          if (decoded is Map) {
            final root = Map<String, dynamic>.from(decoded);
            if (cleanTrackers.length > 1) {
              root['announce-list'] = cleanTrackers.map((t) => [t]).toList();
            }
            if (cleanComment.isNotEmpty) {
              root['comment'] = cleanComment;
            }
            if (cleanWebSeeds.length == 1) {
              root['url-list'] = cleanWebSeeds.first;
            } else if (cleanWebSeeds.length > 1) {
              root['url-list'] = cleanWebSeeds;
            }
            final rawInfo = root['info'];
            if (rawInfo is Map && (isPrivate || cleanSourceTag.isNotEmpty)) {
              final info = Map<String, dynamic>.from(rawInfo);
              if (isPrivate) {
                info['private'] = 1;
              }
              if (cleanSourceTag.isNotEmpty) {
                info['source'] = cleanSourceTag;
              }
              root['info'] = info;
            }
            // Strip synthetic 'info_bytes' injected by BencodeDecoder so we
            // don't double the .torrent file size on re-encoding.
            root.remove('info_bytes');
            if (root['info'] is Map) {
              (root['info'] as Map).remove('info_bytes');
            }
            final builder = BytesBuilder(copy: false);
            _encodeBencode(root, builder);
            outFile.writeAsBytesSync(builder.takeBytes(), flush: true);
          }
        }
        return outFile.existsSync() ? outputPath : null;
      });
    } catch (e) {
      debugPrint('[LibtorrentNative] createTorrent failed: $e');
      return null;
    }
  }

  @override
  Future<bool> loadIpFilter(String filePath) async => false;

  @override
  Future<void> setProxy({
    required String host,
    required int port,
    required int type,
    String? username,
    String? password,
  }) async {
    if (!isInitialized) return;
    try {
      await _pump.request<void>(
        'setProxy',
        payload: {
          'host': host,
          'port': port,
          'type': type,
          'username': username,
          'password': password,
        },
      );
    } catch (e) {
      debugPrint('[LibtorrentNative] setProxy failed: $e');
    }
  }

  @override
  Future<void> setSslCertificate({
    required String certPath,
    required String privateKeyPath,
    String? dhParamsPath,
  }) async {
    // Not exposed by libtorrent_dart 1.2.0.
  }

  @override
  void addWebSeed(int id, String url) {
    final clean = url.trim();
    if (id < 0 || !isInitialized || clean.isEmpty) return;
    _latestWebSeeds.putIfAbsent(id, () => <String>{}).add(clean);
    _pump.send('addWebSeed', id: id, payload: {'url': clean});
  }

  @override
  void removeWebSeed(int id, String url) {
    if (id < 0 || !isInitialized) return;
    final clean = url.trim();
    _latestWebSeeds[id]?.remove(clean);
    _pump.send('removeWebSeed', id: id, payload: {'url': clean});
  }

  @override
  List<String> getWebSeeds(int id) {
    if (id < 0 || !isInitialized) return const [];
    return _latestWebSeeds[id]?.toList(growable: false) ?? const [];
  }
}
