import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:libtorrent_dart/libtorrent_dart.dart' as lt;

import '../../domain/torrent_models.dart';
import '../../interfaces/i_torrent_native.dart';
import 'libtorrent_native_impl.dart';

/// Typed snapshot shipped from the dedicated native-pump isolate to the UI
/// isolate over `SendPort`/`ReceivePort`.
///
/// FIX(19): Keeps all libtorrent FFI polling (`status`, `files`, `pieces`,
/// `peers`, and `alerts`) off the UI isolate. Static/rarely-changing tables such
/// as [files] are only attached when newly discovered or invalidated so 10k-file
/// torrents do not re-serialize large metadata lists on every tick.
class NativePumpSnapshot {
  final Map<int, NativeTorrentStatus> statuses;
  final Map<int, List<NativeFileInfo>> files;
  final Map<int, List<PeerConnectionQuality>> peers;
  final List<NativeAlertEvent> alerts;
  final Set<int> unchangedPrioritiesIds;
  final Set<int> unchangedPiecesIds;
  final int sequence;
  final int pollDurationUs;

  const NativePumpSnapshot({
    required this.statuses,
    required this.files,
    required this.peers,
    required this.alerts,
    this.unchangedPrioritiesIds = const {},
    this.unchangedPiecesIds = const {},
    required this.sequence,
    required this.pollDurationUs,
  });
}

class _NativePumpReady {
  final SendPort commandPort;
  final String libraryVersion;
  const _NativePumpReady({
    required this.commandPort,
    required this.libraryVersion,
  });
}

class _NativePumpReply {
  final int requestId;
  final Object? value;
  final String? error;
  const _NativePumpReply({
    required this.requestId,
    this.value,
  }) : error = null;
}

class _NativePumpInitArgs {
  final SendPort mainPort;
  final String listenInterface;
  final NativeBtConfig config;
  final int pollIntervalUs;
  final bool fetchTrackers;
  final NativePumpSessionBackend Function() backendFactory;

  const _NativePumpInitArgs({
    required this.mainPort,
    required this.listenInterface,
    required this.config,
    required this.pollIntervalUs,
    required this.fetchTrackers,
    required this.backendFactory,
  });
}

class _NativePumpCommand {
  final String type;
  final int? requestId;
  final int? id;
  final Map<String, Object?> payload;

  const _NativePumpCommand(
    this.type, {
    this.requestId,
    this.id,
    this.payload = const {},
  });
}

/// Abstract session/handle backend running exclusively inside the native-pump
/// isolate. Production uses [_LibtorrentPumpSessionBackend]; tests may inject a
/// top-level/static factory to drive real isolate polling at 60Hz (e.g. 10k-file
/// jank gate tests) without requiring live swarm network peers.
abstract class NativePumpSessionBackend {
  String open({
    required String listenInterface,
    required NativeBtConfig config,
  });

  void close();

  void configureSession(NativeBtConfig config);
  void setDownloadLimit(int bps);
  void setUploadLimit(int bps);
  Future<void> setProxy({
    required String host,
    required int port,
    required int type,
    String? username,
    String? password,
  });

  void addMagnet({
    required int externalId,
    required String magnetUri,
    required String savePath,
    required bool streamOnly,
    required List<int>? resumeData,
    required String initialName,
    required String infoHashV1,
    required String infoHashV2,
  });

  void addTorrentFile({
    required int externalId,
    required String filePath,
    required String savePath,
    required bool streamOnly,
    required List<int>? resumeData,
    required String initialName,
    required String infoHashV1,
    required String infoHashV2,
  });

  void removeTorrent(int id, {required bool deleteFiles});
  void pauseTorrent(int id, {required bool graceful});
  void resumeTorrent(int id);
  void recheckTorrent(int id);
  bool moveStorage(int id, String newPath, {int flags = 0}) => false;
  void setTorrentDownloadLimit(int id, int bps) {}
  void setTorrentUploadLimit(int id, int bps) {}

  void setFilePriorities(int id, List<int> priorities);
  void addTracker(int id, String trackerUrl, int tier);
  void removeTracker(int id, String trackerUrl);
  List<NativeTrackerInfo> getTrackers(int id);
  void announceNow(int id);
  void setSequentialDownload(int id, bool enabled);
  void setSuperSeeding(int id, bool enabled);
  void setPieceDeadline(int id, int pieceIndex, int deadlineMs);
  void setPeerPollingEnabled(int id, bool enabled) {}
  List<PeerConnectionQuality> getPeersNow(int id) => const [];
  void addWebSeed(int id, String url);
  void removeWebSeed(int id, String url);
  List<String> getWebSeeds(int id);
  List<int>? saveResumeData(int id);

  /// Polls alerts, status, files, pieces, and peers in a single pass on the
  /// pump isolate and returns a typed [NativePumpSnapshot].
  NativePumpSnapshot poll(int sequence);
}

/// Computes EMA-smoothed per-file download speeds (bytes/sec) from
/// consecutive `getFileProgress()` byte deltas, since libtorrent does not
/// expose a native per-file download rate API.
class TorrentFileSpeedTracker {
  static const double _emaAlpha = 0.35;
  static const double _minIntervalSec = 0.05;

  final Map<int, List<int>> _prevBytes = {};
  final Map<int, int> _prevTimestampUs = {};
  final Map<int, List<double>> _emaSpeeds = {};

  List<double> update(
    int id,
    List<int> fileProgress, {
    required bool isPaused,
    List<int> filePriorities = const [],
    int? nowUs,
  }) {
    if (fileProgress.isEmpty) return const [];
    final tsUs = nowUs ?? DateTime.now().microsecondsSinceEpoch;
    final count = fileProgress.length;

    if (isPaused) {
      _prevBytes[id] = List<int>.from(fileProgress);
      _prevTimestampUs[id] = tsUs;
      final zeros = Float64List(count);
      _emaSpeeds[id] = zeros;
      return zeros;
    }

    final prev = _prevBytes[id];
    final prevTs = _prevTimestampUs[id];
    final ema = _emaSpeeds[id];

    if (prev == null ||
        prevTs == null ||
        ema == null ||
        prev.length != count ||
        ema.length != count) {
      _prevBytes[id] = List<int>.from(fileProgress);
      _prevTimestampUs[id] = tsUs;
      final zeros = Float64List(count);
      _emaSpeeds[id] = zeros;
      return zeros;
    }

    final dtSec = (tsUs - prevTs) / 1000000.0;
    if (dtSec < _minIntervalSec) {
      return Float64List.fromList(ema);
    }

    final next = Float64List(count);
    for (var i = 0; i < count; i++) {
      final skipped = i < filePriorities.length && filePriorities[i] == 0;
      if (skipped) {
        next[i] = 0.0;
        continue;
      }
      final delta = fileProgress[i] - prev[i];
      final instRate = delta > 0 ? (delta / dtSec) : 0.0;
      final prevRate = ema[i];
      final smoothed = prevRate <= 0.0
          ? instRate
          : (_emaAlpha * instRate + (1.0 - _emaAlpha) * prevRate);
      next[i] = smoothed < 1.0 ? 0.0 : smoothed;
    }

    _prevBytes[id] = List<int>.from(fileProgress);
    _prevTimestampUs[id] = tsUs;
    _emaSpeeds[id] = next;
    return Float64List.fromList(next);
  }

  void remove(int id) {
    _prevBytes.remove(id);
    _prevTimestampUs.remove(id);
    _emaSpeeds.remove(id);
  }

  void clear() {
    _prevBytes.clear();
    _prevTimestampUs.clear();
    _emaSpeeds.clear();
  }
}

NativePumpSessionBackend defaultLibtorrentPumpBackendFactory() =>
    _LibtorrentPumpSessionBackend();

class _LibtorrentPumpSessionBackend implements NativePumpSessionBackend {
  lt.Session? _session;
  String _cachedVersion = '2.0.11';
  NativeBtConfig _currentConfig = const NativeBtConfig();

  final Map<int, lt.TorrentHandle> _handlesByExternalId = {};
  final Map<int, int> _nativeToExternalId = {};
  final Map<int, String> _knownInfoHashV1 = {};
  final Map<int, String> _knownInfoHashV2 = {};
  final Map<int, String> _knownNames = {};
  final Map<int, List<lt.TorrentFileEntry>> _cachedFiles = {};
  final Set<int> _filesDispatched = {};
  final Map<int, List<int>> _cachedPriorities = {};
  final Map<int, List<int>> _lastSentPriorities = {};
  final Map<int, String> _cachedSavePaths = {};
  final Map<int, int> _lastPiecesDone = {};
  final Map<int, int> _lastPiecesTotalDone = {};
  final Set<int> _peerPollingIds = {};
  final TorrentFileSpeedTracker _fileSpeedTracker = TorrentFileSpeedTracker();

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

  @override
  String open({
    required String listenInterface,
    required NativeBtConfig config,
  }) {
    final session = lt.createSession();
    _session = session;
    try {
      _cachedVersion = lt.getLibtorrentVersion();
    } catch (_) {
      _cachedVersion = '2.0.11';
    }

    try {
      session.setIntSetting(
        lt.LibtorrentSettingsTag.alertMask,
        lt.LibtorrentAlertCategory.error |
            lt.LibtorrentAlertCategory.storage |
            lt.LibtorrentAlertCategory.tracker |
            lt.LibtorrentAlertCategory.status |
            lt.LibtorrentAlertCategory.progress,
      );
    } catch (_) {}

    if (listenInterface.isNotEmpty) {
      try {
        session.setStringSetting(
          lt.LibtorrentSettingsTag.listenInterfaces,
          listenInterface,
        );
      } catch (_) {}
    }

    configureSession(config);
    return _cachedVersion;
  }

  @override
  void close() {
    final session = _session;
    _session = null;
    if (session != null) {
      try {
        session.close();
      } catch (_) {}
    }
    _handlesByExternalId.clear();
    _nativeToExternalId.clear();
    _knownInfoHashV1.clear();
    _knownInfoHashV2.clear();
    _knownNames.clear();
    _cachedFiles.clear();
    _filesDispatched.clear();
    _cachedPriorities.clear();
    _lastSentPriorities.clear();
    _cachedSavePaths.clear();
    _lastPiecesDone.clear();
    _lastPiecesTotalDone.clear();
    _peerPollingIds.clear();
    _fileSpeedTracker.clear();
  }

  @override
  void configureSession(NativeBtConfig config) {
    _currentConfig = config;
    final session = _session;
    if (session == null) return;
    try {
      session.applyConfig(
        lt.SessionConfig(
          uploadRateLimit: config.disableUpload
              ? 1
              : (config.uploadRateLimit > 0 ? config.uploadRateLimit : 0),
          downloadRateLimit:
              config.downloadRateLimit > 0 ? config.downloadRateLimit : 0,
          connectionsLimit: config.connectionsLimit,
          activeDownloads: 64,
          activeSeeds: 64,
          activeLimit: 500,
          torrentPort:
              config.peersListenPort > 0 ? config.peersListenPort : null,
          outgoingEncryptionPolicy: config.forceEncrypt
              ? lt.LibtorrentEncryptionPolicy.forced
              : lt.LibtorrentEncryptionPolicy.enabled,
          incomingEncryptionPolicy: config.forceEncrypt
              ? lt.LibtorrentEncryptionPolicy.forced
              : lt.LibtorrentEncryptionPolicy.enabled,
          allowedEncryptionLevel: lt.LibtorrentEncryptionLevel.both,
          anonymousMode: config.anonymousMode,
          enableIncomingTcp: !config.disableTcp,
          enableOutgoingTcp: !config.disableTcp,
          enableIncomingUtp: !config.disableUtp,
          enableOutgoingUtp: !config.disableUtp,
        ),
      );
      session.setAnonymousModeEnabled(config.anonymousMode);
      session.setUpnpEnabled(!config.disableUpnp);
      session.setNatPmpEnabled(!config.disableNatPmp);
      session.setLsdEnabled(!config.disableLsd);
      session.setDhtEnabled(!config.disableDht);
      try {
        session.setBoolSetting(
          lt.LibtorrentSettingsTag.closeRedundantConnections,
          true,
        );
      } catch (_) {}
      for (final handle in _handlesByExternalId.values) {
        if (config.maxConnectionsPerTorrent > 0) {
          try {
            handle.setMaxConnections(config.maxConnectionsPerTorrent);
          } catch (_) {}
        }
        try {
          if (config.disablePex) {
            handle.setFlags(lt.LibtorrentTorrentFlags.disablePex);
          } else {
            handle.unsetFlags(lt.LibtorrentTorrentFlags.disablePex);
          }
        } catch (_) {}
      }

      if (!config.disableDht) {
        try {
          session.startDht();
        } catch (_) {}
        for (final node in config.dhtBootstrapNodes) {
          final colonIdx = node.lastIndexOf(':');
          if (colonIdx <= 0 || colonIdx == node.length - 1) continue;
          final host = node.substring(0, colonIdx).trim();
          final port = int.tryParse(node.substring(colonIdx + 1).trim());
          if (host.isNotEmpty && port != null && port > 0) {
            try {
              session.addDhtNode(hostname: host, port: port);
            } catch (_) {}
          }
        }
      } else {
        try {
          session.stopDht();
        } catch (_) {}
      }
    } catch (_) {}
  }

  @override
  void setDownloadLimit(int bps) {
    final safeBps = bps < 0 ? 0 : bps;
    try {
      _session?.setDownloadRateLimit(safeBps);
    } catch (_) {}
  }

  @override
  void setUploadLimit(int bps) {
    final safeBps = bps < 0 ? 0 : bps;
    try {
      _session?.setUploadRateLimit(safeBps);
    } catch (_) {}
  }

  @override
  Future<void> setProxy({
    required String host,
    required int port,
    required int type,
    String? username,
    String? password,
  }) async {
    final session = _session;
    if (session == null) return;
    final hasAuth = (username != null && username.isNotEmpty) ||
        (password != null && password.isNotEmpty);
    final int ltType;
    switch (type) {
      case 1:
        ltType = hasAuth
            ? lt.LibtorrentProxyType.socks5Password
            : lt.LibtorrentProxyType.socks5;
      case 2:
        ltType = hasAuth
            ? lt.LibtorrentProxyType.httpPassword
            : lt.LibtorrentProxyType.http;
      default:
        ltType = lt.LibtorrentProxyType.none;
    }
    try {
      session.setProxy(
        lt.ProxySetting(
          hostname: host,
          port: port,
          username: username ?? '',
          password: password ?? '',
          type: ltType,
        ),
      );
    } catch (_) {}
  }

  void _registerHandle(
    int externalId,
    lt.TorrentHandle handle, {
    String name = '',
    String infoHashV1 = '',
    String infoHashV2 = '',
  }) {
    _handlesByExternalId[externalId] = handle;
    _nativeToExternalId[handle.id] = externalId;
    if (_currentConfig.maxConnectionsPerTorrent > 0) {
      try {
        handle.setMaxConnections(_currentConfig.maxConnectionsPerTorrent);
      } catch (_) {}
    }
    try {
      if (_currentConfig.disablePex) {
        handle.setFlags(lt.LibtorrentTorrentFlags.disablePex);
      } else {
        handle.unsetFlags(lt.LibtorrentTorrentFlags.disablePex);
      }
    } catch (_) {}
    if (name.isNotEmpty) _knownNames[externalId] = name;
    if (infoHashV1.isNotEmpty) {
      _knownInfoHashV1[externalId] = infoHashV1.toLowerCase();
    }
    if (infoHashV2.isNotEmpty) {
      _knownInfoHashV2[externalId] = infoHashV2.toLowerCase();
    }
  }

  @override
  void addMagnet({
    required int externalId,
    required String magnetUri,
    required String savePath,
    required bool streamOnly,
    required List<int>? resumeData,
    required String initialName,
    required String infoHashV1,
    required String infoHashV2,
  }) {
    final session = _session;
    if (session == null) return;

    try {
      Directory(savePath).createSync(recursive: true);
    } catch (_) {}

    var resolvedName = initialName;
    var resolvedV1 = infoHashV1;
    if (resolvedV1.isEmpty || resolvedName.isEmpty) {
      try {
        final ltMeta = lt.parseMagnetUri(magnetUri);
        if (resolvedV1.isEmpty && ltMeta.infohashHex.isNotEmpty) {
          resolvedV1 = ltMeta.infohashHex;
        }
        if (resolvedName.isEmpty && ltMeta.name.isNotEmpty) {
          resolvedName = ltMeta.name;
        }
      } catch (_) {}
    }

    lt.TorrentHandle? handle;
    if (resumeData != null && resumeData.isNotEmpty) {
      try {
        final resumeBytes = Uint8List.fromList(resumeData);
        handle = session.addTorrentFromTags([
          lt.LibtorrentTagItem.stringValue(
            lt.LibtorrentTag.torMagnetLink,
            magnetUri,
          ),
          lt.LibtorrentTagItem.stringValue(
            lt.LibtorrentTag.torSavePath,
            savePath,
          ),
          lt.LibtorrentTagItem.bytesValue(
            lt.LibtorrentTag.torResumeData,
            resumeBytes,
          ),
          lt.LibtorrentTagItem.intValue(
            lt.LibtorrentTag.torResumeDataSize,
            resumeBytes.length,
          ),
          lt.LibtorrentTagItem.intValue(lt.LibtorrentTag.torAutoManaged, 0),
          lt.LibtorrentTagItem.intValue(lt.LibtorrentTag.torPaused, 0),
        ]);
      } catch (_) {}
    }

    handle ??= session.addMagnet(magnetUri: magnetUri, savePath: savePath);

    try {
      handle.unsetFlags(lt.LibtorrentTorrentFlags.autoManaged);
      if (streamOnly) {
        handle.setSequentialDownload(true);
      }
      handle.resume();
      handle.forceReannounce();
      if (!_currentConfig.disableDht) {
        handle.forceDhtAnnounce();
      }
      if (!_currentConfig.disableLsd) {
        handle.forceLsdAnnounce();
      }
    } catch (_) {}

    _registerHandle(
      externalId,
      handle,
      name: resolvedName,
      infoHashV1: resolvedV1,
      infoHashV2: infoHashV2,
    );
  }

  @override
  void addTorrentFile({
    required int externalId,
    required String filePath,
    required String savePath,
    required bool streamOnly,
    required List<int>? resumeData,
    required String initialName,
    required String infoHashV1,
    required String infoHashV2,
  }) {
    final session = _session;
    if (session == null) return;

    try {
      Directory(savePath).createSync(recursive: true);
    } catch (_) {}

    var resolvedName = initialName;
    var resolvedV1 = infoHashV1;
    if (resolvedV1.isEmpty || resolvedName.isEmpty) {
      try {
        final ltFileInfo = lt.loadTorrentFile(filePath);
        if (resolvedV1.isEmpty && ltFileInfo.infohashHex.isNotEmpty) {
          resolvedV1 = ltFileInfo.infohashHex;
        }
        if (resolvedName.isEmpty && ltFileInfo.name.isNotEmpty) {
          resolvedName = ltFileInfo.name;
        }
      } catch (_) {}
    }

    lt.TorrentHandle? handle;
    if (resumeData != null && resumeData.isNotEmpty) {
      try {
        final resumeBytes = Uint8List.fromList(resumeData);
        handle = session.addTorrentFromTags([
          lt.LibtorrentTagItem.stringValue(
            lt.LibtorrentTag.torFilename,
            filePath,
          ),
          lt.LibtorrentTagItem.stringValue(
            lt.LibtorrentTag.torSavePath,
            savePath,
          ),
          lt.LibtorrentTagItem.bytesValue(
            lt.LibtorrentTag.torResumeData,
            resumeBytes,
          ),
          lt.LibtorrentTagItem.intValue(
            lt.LibtorrentTag.torResumeDataSize,
            resumeBytes.length,
          ),
          lt.LibtorrentTagItem.intValue(lt.LibtorrentTag.torAutoManaged, 0),
          lt.LibtorrentTagItem.intValue(lt.LibtorrentTag.torPaused, 0),
        ]);
      } catch (_) {}
    }

    handle ??=
        session.addTorrentFile(torrentPath: filePath, savePath: savePath);

    try {
      handle.unsetFlags(lt.LibtorrentTorrentFlags.autoManaged);
      if (streamOnly) {
        handle.setSequentialDownload(true);
      }
      handle.resume();
      handle.forceReannounce();
      if (!_currentConfig.disableDht) {
        handle.forceDhtAnnounce();
      }
      if (!_currentConfig.disableLsd) {
        handle.forceLsdAnnounce();
      }
    } catch (_) {}

    _registerHandle(
      externalId,
      handle,
      name: resolvedName,
      infoHashV1: resolvedV1,
      infoHashV2: infoHashV2,
    );
  }

  @override
  void removeTorrent(int id, {required bool deleteFiles}) {
    final handle = _handlesByExternalId.remove(id);
    _knownInfoHashV1.remove(id);
    _knownInfoHashV2.remove(id);
    _knownNames.remove(id);
    _cachedFiles.remove(id);
    _filesDispatched.remove(id);
    _cachedPriorities.remove(id);
    _lastSentPriorities.remove(id);
    _cachedSavePaths.remove(id);
    _lastPiecesDone.remove(id);
    _lastPiecesTotalDone.remove(id);
    _peerPollingIds.remove(id);
    _fileSpeedTracker.remove(id);
    if (handle == null) return;
    _nativeToExternalId.remove(handle.id);

    try {
      _session?.removeTorrent(
        handle,
        deleteFiles: deleteFiles,
        deletePartfile: deleteFiles,
      );
    } catch (_) {}
  }

  @override
  void pauseTorrent(int id, {required bool graceful}) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      handle.unsetFlags(lt.LibtorrentTorrentFlags.autoManaged);
      handle.pause();
      if (graceful) {
        try {
          handle.flushCache();
        } catch (_) {}
      }
    } catch (_) {}
  }

  @override
  void resumeTorrent(int id) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      try {
        handle.clearError();
      } catch (_) {}
      handle.unsetFlags(lt.LibtorrentTorrentFlags.autoManaged);
      handle.resume();
      try {
        handle.forceReannounce();
        if (!_currentConfig.disableDht) {
          handle.forceDhtAnnounce();
        }
        if (!_currentConfig.disableLsd) {
          handle.forceLsdAnnounce();
        }
      } catch (_) {}
    } catch (_) {}
  }

  @override
  void recheckTorrent(int id) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      handle.forceRecheck();
    } catch (_) {}
  }

  @override
  bool moveStorage(int id, String newPath, {int flags = 0}) {
    final handle = _handlesByExternalId[id];
    if (handle == null || newPath.trim().isEmpty) return false;
    try {
      handle.moveStorage(newPath, flags: flags);
      _cachedSavePaths.remove(id);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void setTorrentDownloadLimit(int id, int bps) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      handle.setDownloadLimit(bps < 0 ? 0 : bps);
    } catch (_) {}
  }

  @override
  void setTorrentUploadLimit(int id, int bps) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      handle.setUploadLimit(bps < 0 ? 0 : bps);
    } catch (_) {}
  }

  @override
  void setFilePriorities(int id, List<int> priorities) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      handle.prioritizeFiles(priorities);
      _cachedPriorities[id] = List<int>.from(priorities);
      _lastSentPriorities.remove(id);
    } catch (_) {}
  }

  @override
  void addTracker(int id, String trackerUrl, int tier) {
    final handle = _handlesByExternalId[id];
    if (handle == null || trackerUrl.trim().isEmpty) return;
    try {
      handle.addTracker(trackerUrl.trim(), tier: tier);
    } catch (_) {}
  }

  @override
  void removeTracker(int id, String trackerUrl) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      final target = trackerUrl.trim();
      final remaining = handle
          .getTrackers()
          .where((url) => url.trim() != target)
          .toList(growable: false);
      handle.replaceTrackers(remaining);
    } catch (_) {}
  }

  @override
  List<NativeTrackerInfo> getTrackers(int id) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return const [];
    try {
      final urls = handle.getTrackers();
      return urls
          .asMap()
          .entries
          .map(
            (e) => NativeTrackerInfo(
              url: e.value,
              tier: e.key,
              status: 'active',
              seeds: 0,
              peers: 0,
              message: '',
            ),
          )
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  @override
  void announceNow(int id) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      handle.forceReannounce();
    } catch (_) {}
    if (!_currentConfig.disableDht) {
      try {
        handle.forceDhtAnnounce();
      } catch (_) {}
    }
    if (!_currentConfig.disableLsd) {
      try {
        handle.forceLsdAnnounce();
      } catch (_) {}
    }
  }

  @override
  void setSequentialDownload(int id, bool enabled) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      handle.setSequentialDownload(enabled);
    } catch (_) {}
  }

  @override
  void setSuperSeeding(int id, bool enabled) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      handle.setSuperSeeding(enabled);
    } catch (_) {}
  }

  @override
  void setPieceDeadline(int id, int pieceIndex, int deadlineMs) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      handle.setPieceDeadline(pieceIndex, deadlineMs);
    } catch (_) {}
  }

  @override
  void setPeerPollingEnabled(int id, bool enabled) {
    if (enabled) {
      _peerPollingIds.add(id);
    } else {
      _peerPollingIds.remove(id);
    }
  }

  @override
  List<PeerConnectionQuality> getPeersNow(int id) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return const [];
    return _readPeersFromHandle(handle) ?? const [];
  }

  List<PeerConnectionQuality>? _readPeersFromHandle(lt.TorrentHandle handle) {
    try {
      final rawPeers = handle.getPeerInfo();
      return rawPeers
          .map(
            (p) => PeerConnectionQuality(
              ip: p.ip,
              port: p.port,
              client: p.client,
              downloadSpeed:
                  (p.payloadDownSpeed > 0 ? p.payloadDownSpeed : p.downSpeed)
                      .toDouble(),
              uploadSpeed:
                  (p.payloadUpSpeed > 0 ? p.payloadUpSpeed : p.upSpeed)
                      .toDouble(),
              progress: 0.0,
              // libtorrent 2.0.11 peer_info flags:
              // local_connection = 1<<5 (0x20), seed = 1<<10 (0x400),
              // rc4_encrypted = 1<<16 (0x10000), plaintext_encrypted = 1<<17 (0x20000).
              isSeed: (p.flags & 0x400) != 0,
              isEncrypted: (p.flags & 0x30000) != 0,
              isOutgoing: (p.flags & 0x20) != 0,
            ),
          )
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  @override
  void addWebSeed(int id, String url) {
    final handle = _handlesByExternalId[id];
    if (handle == null || url.trim().isEmpty) return;
    try {
      handle.addUrlSeed(url.trim());
    } catch (_) {}
  }

  @override
  void removeWebSeed(int id, String url) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return;
    try {
      handle.removeUrlSeed(url.trim());
    } catch (_) {}
  }

  @override
  List<String> getWebSeeds(int id) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return const [];
    try {
      return handle.getUrlSeeds();
    } catch (_) {
      return const [];
    }
  }

  @override
  List<int>? saveResumeData(int id) {
    final handle = _handlesByExternalId[id];
    if (handle == null) return null;
    try {
      final data = handle.getResumeData(flags: 3);
      return data.isEmpty ? null : data;
    } catch (_) {
      return null;
    }
  }

  @override
  NativePumpSnapshot poll(int sequence) {
    final sw = Stopwatch()..start();
    final alerts = _drainAlerts();
    final statuses = <int, NativeTorrentStatus>{};
    final filesOut = <int, List<NativeFileInfo>>{};
    final peersOut = <int, List<PeerConnectionQuality>>{};
    final unchangedPriorities = <int>{};
    final unchangedPieces = <int>{};

    for (final id in List<int>.from(_handlesByExternalId.keys)) {
      final handle = _handlesByExternalId[id];
      if (handle == null) continue;
      final polled = _pollHandle(id, handle);
      if (polled != null) {
        statuses[id] = polled.status;
        if (polled.files != null) {
          filesOut[id] = polled.files!;
        }
        if (polled.peers != null) {
          peersOut[id] = polled.peers!;
        }
        if (polled.prioritiesUnchanged) {
          unchangedPriorities.add(id);
        }
        if (polled.piecesUnchanged) {
          unchangedPieces.add(id);
        }
      }
    }
    sw.stop();

    return NativePumpSnapshot(
      statuses: statuses,
      files: filesOut,
      peers: peersOut,
      alerts: alerts,
      unchangedPrioritiesIds: unchangedPriorities,
      unchangedPiecesIds: unchangedPieces,
      sequence: sequence,
      pollDurationUs: sw.elapsedMicroseconds,
    );
  }

  List<NativeAlertEvent> _drainAlerts() {
    final session = _session;
    if (session == null) return const [];
    final out = <NativeAlertEvent>[];
    for (var i = 0; i < 128; i++) {
      lt.AlertInfo? alert;
      try {
        alert = session.popAlertInfo();
      } catch (_) {
        break;
      }
      if (alert == null) break;
      final externalId = alert.torrentId != null
          ? (_nativeToExternalId[alert.torrentId!] ?? -1)
          : -1;
      final type = _mapAlertType(alert);
      out.add(
        NativeAlertEvent(
          type: type,
          alertCode: alert.type,
          torrentId: externalId,
          message: alert.message,
          timestamp: DateTime.now(),
          pieceIndex: alert.pieceIndex,
          error: type == TorrentAlertType.torrentError ||
                  type == TorrentAlertType.trackerError ||
                  type == TorrentAlertType.fastresumeRejected ||
                  type == TorrentAlertType.saveResumeDataFailed
              ? alert.message
              : null,
        ),
      );
    }
    return out;
  }

  TorrentAlertType _mapAlertType(lt.AlertInfo alert) {
    final what = alert.what.toLowerCase().replaceAll('_alert', '').trim();
    switch (what) {
      case 'metadata_received':
        return TorrentAlertType.metadataReceived;
      case 'torrent_paused':
        return TorrentAlertType.torrentPaused;
      case 'torrent_resumed':
        return TorrentAlertType.torrentResumed;
      case 'piece_finished':
        return TorrentAlertType.pieceFinished;
      case 'save_resume_data':
        return TorrentAlertType.saveResumeDataCompleted;
      case 'save_resume_data_failed':
        return TorrentAlertType.saveResumeDataFailed;
      case 'tracker_reply':
        return TorrentAlertType.trackerReply;
      case 'tracker_error':
        return TorrentAlertType.trackerError;
      case 'fastresume_rejected':
        return TorrentAlertType.fastresumeRejected;
      case 'torrent_error':
        return TorrentAlertType.torrentError;
      case 'storage_moved':
        return TorrentAlertType.storageMoved;
      case 'storage_moved_failed':
        return TorrentAlertType.storageMovedFailed;
      default:
        return TorrentAlertType.fromNativeType(alert.type);
    }
  }

  ({
    NativeTorrentStatus status,
    List<NativeFileInfo>? files,
    List<PeerConnectionQuality>? peers,
    bool prioritiesUnchanged,
    bool piecesUnchanged,
  })? _pollHandle(int id, lt.TorrentHandle handle) {
    try {
      final st = handle.getStatus();
      var flags = 0;
      try {
        flags = handle.flags;
      } catch (_) {}
      final isPaused =
          st.paused || ((flags & lt.LibtorrentTorrentFlags.paused) != 0);

      var hasMetadata = false;
      var files = _cachedFiles[id];
      if (files != null && files.isNotEmpty) {
        hasMetadata = true;
      } else {
        try {
          files = handle.getFiles();
          if (files.isNotEmpty) {
            _cachedFiles[id] = files;
            hasMetadata = true;
          }
        } catch (_) {}
      }
      if (!hasMetadata && st.numPieces > 0) {
        hasMetadata = true;
      }

      List<NativeFileInfo>? newFiles;
      if (files != null && files.isNotEmpty && !_filesDispatched.contains(id)) {
        _filesDispatched.add(id);
        newFiles = files
            .map(
              (entry) => NativeFileInfo(
                index: entry.index,
                name: _basename(entry.path),
                path: entry.path,
                size: entry.size,
                offset: entry.offset,
                isStreamable: _isStreamablePath(entry.path),
              ),
            )
            .toList(growable: false);
      }

      List<int> fileProgress = const [];
      List<double> fileSpeeds = const [];
      List<int> filePriorities = const [];
      var prioritiesUnchanged = false;
      var piecesUnchanged = false;
      List<bool> pieces = const [];
      var piecesDone = 0;
      var numPieces = st.numPieces;

      if (hasMetadata) {
        try {
          final rawProgress = handle.getFileProgress();
          if (rawProgress.isNotEmpty) {
            fileProgress = Int64List.fromList(rawProgress);
          }
        } catch (_) {}
        try {
          final rawPriorities = handle.getFilePriorities();
          if (rawPriorities.isNotEmpty) {
            _cachedPriorities[id] = rawPriorities;
            final lastSent = _lastSentPriorities[id];
            if (lastSent != null && _intListsEqual(lastSent, rawPriorities)) {
              prioritiesUnchanged = true;
            } else {
              _lastSentPriorities[id] = List<int>.from(rawPriorities);
              filePriorities = Int32List.fromList(rawPriorities);
            }
          } else if (_cachedPriorities[id] != null &&
              _lastSentPriorities[id] != null) {
            prioritiesUnchanged = true;
          }
        } catch (_) {
          if (_cachedPriorities[id] != null &&
              _lastSentPriorities[id] != null) {
            prioritiesUnchanged = true;
          }
        }
        final prevTotalDone = _lastPiecesTotalDone[id];
        if (prevTotalDone != null && prevTotalDone == st.totalDone) {
          piecesUnchanged = true;
          piecesDone = _lastPiecesDone[id] ?? 0;
        } else {
          try {
            final pieceBytes = handle.getPieces();
            if (pieceBytes.isNotEmpty) {
              final decoded = LibtorrentNativeImpl.decodePiecesAvailability(
                pieceBytes,
                expectedNumPieces: numPieces,
              );
              pieces = decoded.pieces;
              piecesDone = decoded.piecesDone;
              if (numPieces <= 0) numPieces = decoded.numPieces;
              _lastPiecesDone[id] = piecesDone;
              _lastPiecesTotalDone[id] = st.totalDone;
            }
          } catch (_) {}
        }
      }

      List<PeerConnectionQuality>? peers;
      if (_peerPollingIds.contains(id)) {
        peers = _readPeersFromHandle(handle);
      }

      var name = _knownNames[id] ?? '';
      if (files != null && files.isNotEmpty) {
        final firstPath = files.first.path;
        if (files.length == 1) {
          name = _basename(firstPath);
        } else {
          final norm = firstPath.replaceAll('\\', '/');
          final slash = norm.indexOf('/');
          name = slash > 0 ? norm.substring(0, slash) : _basename(norm);
        }
        if (name.isNotEmpty) _knownNames[id] = name;
      }

      var savePath = _cachedSavePaths[id] ?? '';
      if (savePath.isEmpty) {
        try {
          savePath = handle.savePath;
          if (savePath.isNotEmpty) _cachedSavePaths[id] = savePath;
        } catch (_) {}
      }

      final hasError = st.error.isNotEmpty;
      final isFinished = st.state == lt.LibtorrentTorrentState.finished ||
          st.state == lt.LibtorrentTorrentState.seeding ||
          (hasMetadata &&
              st.totalWanted > 0 &&
              st.totalWantedDone >= st.totalWanted &&
              st.state != lt.LibtorrentTorrentState.checkingFiles &&
              st.state != lt.LibtorrentTorrentState.checkingResumeData);

      final dlRate = st.downloadPayloadRate > 0
          ? st.downloadPayloadRate.round()
          : st.downloadRate.round();
      final ulRate = st.uploadPayloadRate > 0
          ? st.uploadPayloadRate.round()
          : st.uploadRate.round();

      var queuePos = -1;
      try {
        queuePos = handle.queuePosition;
      } catch (_) {}

      if (fileProgress.isNotEmpty) {
        fileSpeeds = _fileSpeedTracker.update(
          id,
          fileProgress,
          isPaused: isPaused,
          filePriorities: _cachedPriorities[id] ?? filePriorities,
        );
      }

      final clampedWantedDone =
          st.totalWanted > 0 && st.totalWantedDone > st.totalWanted
              ? st.totalWanted
              : st.totalWantedDone;

      final status = NativeTorrentStatus(
        id: id,
        name: name,
        savePath: savePath,
        errorMsg: st.error,
        state: _mapDomainState(st.state, hasError: hasError),
        stateLabel: _mapStateLabel(
          st.state,
          isPaused: isPaused,
          hasError: hasError,
        ),
        progress: st.progress.clamp(0.0, 1.0),
        downloadRate: isPaused ? 0 : dlRate,
        uploadRate: isPaused ? 0 : ulRate,
        totalDone: st.totalDone,
        totalWanted: st.totalWanted,
        totalWantedDone: clampedWantedDone,
        totalUploaded:
            st.totalPayloadUpload > 0 ? st.totalPayloadUpload : st.totalUpload,
        numPeers: st.numPeers < 0 ? 0 : st.numPeers,
        numSeeds: st.numSeeds < 0 ? 0 : st.numSeeds,
        numComplete: st.numComplete >= 0 ? st.numComplete : null,
        numIncomplete: st.numIncomplete >= 0 ? st.numIncomplete : null,
        numPieces: numPieces,
        pieceLength: hasMetadata ? handle.pieceLength : 0,
        piecesDone: piecesDone,
        pieces: pieces,
        isPaused: isPaused,
        isFinished: isFinished,
        hasMetadata: hasMetadata,
        queuePosition: queuePos,
        fileProgress: fileProgress,
        fileSpeeds: fileSpeeds,
        filePriorities: filePriorities,
        infoHashV1: _knownInfoHashV1[id] ?? '',
        infoHashV2: _knownInfoHashV2[id] ?? '',
        distributedCopies: st.distributedCopies,
        activeTime: st.activeTime,
        seedingTime: st.seedingTime,
        currentTracker: st.currentTracker,
        nextAnnounceSeconds: st.nextAnnounce > 0 ? st.nextAnnounce : 0,
      );

      return (
        status: status,
        files: newFiles,
        peers: peers,
        prioritiesUnchanged: prioritiesUnchanged,
        piecesUnchanged: piecesUnchanged,
      );
    } catch (_) {
      return null;
    }
  }

  static bool _intListsEqual(List<int> a, List<int> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  int _mapDomainState(int ltState, {required bool hasError}) {
    if (hasError) return -2;
    switch (ltState) {
      case lt.LibtorrentTorrentState.queuedForChecking:
      case lt.LibtorrentTorrentState.checkingFiles:
        return 0;
      case lt.LibtorrentTorrentState.downloadingMetadata:
        return 1;
      case lt.LibtorrentTorrentState.downloading:
        return 2;
      case lt.LibtorrentTorrentState.finished:
        return 3;
      case lt.LibtorrentTorrentState.seeding:
        return 4;
      case lt.LibtorrentTorrentState.allocating:
        return 5;
      case lt.LibtorrentTorrentState.checkingResumeData:
        return 6;
      default:
        return -1;
    }
  }

  String _mapStateLabel(
    int ltState, {
    required bool isPaused,
    required bool hasError,
  }) {
    if (hasError) return 'Error';
    if (isPaused) return 'Paused';
    switch (ltState) {
      case lt.LibtorrentTorrentState.queuedForChecking:
        return 'Queued';
      case lt.LibtorrentTorrentState.checkingFiles:
        return 'Checking files';
      case lt.LibtorrentTorrentState.downloadingMetadata:
        return 'Downloading metadata';
      case lt.LibtorrentTorrentState.downloading:
        return 'Downloading';
      case lt.LibtorrentTorrentState.finished:
        return 'Finished';
      case lt.LibtorrentTorrentState.seeding:
        return 'Seeding';
      case lt.LibtorrentTorrentState.allocating:
        return 'Allocating';
      case lt.LibtorrentTorrentState.checkingResumeData:
        return 'Checking resume data';
      default:
        return 'Unknown';
    }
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
}

/// Top-level isolate entrypoint for the dedicated native-pump isolate.
void _nativePumpIsolateMain(_NativePumpInitArgs args) {
  final backend = args.backendFactory();
  final commandPort = ReceivePort();
  final version = backend.open(
    listenInterface: args.listenInterface,
    config: args.config,
  );

  var sequence = 0;
  var closed = false;

  void emitSnapshot() {
    if (closed) return;
    sequence++;
    final snapshot = backend.poll(sequence);
    args.mainPort.send(snapshot);
  }

  Timer? pollTimer = Timer.periodic(
    Duration(microseconds: args.pollIntervalUs),
    (_) => emitSnapshot(),
  );

  void updatePollInterval(int intervalMs) {
    pollTimer?.cancel();
    pollTimer = Timer.periodic(
      Duration(milliseconds: intervalMs.clamp(250, 10000)),
      (_) => emitSnapshot(),
    );
  }

  commandPort.listen((raw) {
    if (raw is! _NativePumpCommand) return;
    switch (raw.type) {
      case 'setPollInterval':
        final intervalMs = raw.payload['intervalMs'] as int?;
        if (intervalMs != null && intervalMs > 0) {
          updatePollInterval(intervalMs);
        }
        break;
      case 'setPeerPollingEnabled':
        backend.setPeerPollingEnabled(
          raw.id!,
          raw.payload['enabled'] as bool,
        );
        break;
      case 'getPeers':
        final peers = backend.getPeersNow(raw.id!);
        if (raw.requestId != null) {
          args.mainPort.send(
            _NativePumpReply(requestId: raw.requestId!, value: peers),
          );
        }
        break;
      case 'configureSession':
        backend.configureSession(raw.payload['config'] as NativeBtConfig);
        break;
      case 'setDownloadLimit':
        backend.setDownloadLimit(raw.payload['bps'] as int);
        break;
      case 'setUploadLimit':
        backend.setUploadLimit(raw.payload['bps'] as int);
        break;
      case 'setProxy':
        unawaited(
          backend
              .setProxy(
            host: raw.payload['host'] as String,
            port: raw.payload['port'] as int,
            type: raw.payload['type'] as int,
            username: raw.payload['username'] as String?,
            password: raw.payload['password'] as String?,
          )
              .then((_) {
            if (raw.requestId != null) {
              args.mainPort.send(_NativePumpReply(requestId: raw.requestId!));
            }
          }),
        );
        break;
      case 'addMagnet':
        backend.addMagnet(
          externalId: raw.id!,
          magnetUri: raw.payload['magnetUri'] as String,
          savePath: raw.payload['savePath'] as String,
          streamOnly: raw.payload['streamOnly'] as bool,
          resumeData: raw.payload['resumeData'] as List<int>?,
          initialName: raw.payload['initialName'] as String,
          infoHashV1: raw.payload['infoHashV1'] as String,
          infoHashV2: raw.payload['infoHashV2'] as String,
        );
        emitSnapshot();
        break;
      case 'addTorrentFile':
        backend.addTorrentFile(
          externalId: raw.id!,
          filePath: raw.payload['filePath'] as String,
          savePath: raw.payload['savePath'] as String,
          streamOnly: raw.payload['streamOnly'] as bool,
          resumeData: raw.payload['resumeData'] as List<int>?,
          initialName: raw.payload['initialName'] as String,
          infoHashV1: raw.payload['infoHashV1'] as String,
          infoHashV2: raw.payload['infoHashV2'] as String,
        );
        emitSnapshot();
        break;
      case 'removeTorrent':
        backend.removeTorrent(
          raw.id!,
          deleteFiles: raw.payload['deleteFiles'] as bool,
        );
        break;
      case 'pauseTorrent':
        backend.pauseTorrent(
          raw.id!,
          graceful: raw.payload['graceful'] as bool,
        );
        emitSnapshot();
        if (raw.requestId != null) {
          args.mainPort.send(_NativePumpReply(requestId: raw.requestId!));
        }
        break;
      case 'resumeTorrent':
        backend.resumeTorrent(raw.id!);
        emitSnapshot();
        if (raw.requestId != null) {
          args.mainPort.send(_NativePumpReply(requestId: raw.requestId!));
        }
        break;
      case 'recheckTorrent':
        backend.recheckTorrent(raw.id!);
        break;
      case 'moveStorage':
        final moved = backend.moveStorage(
          raw.id!,
          raw.payload['newPath'] as String,
          flags: (raw.payload['flags'] as int?) ?? 0,
        );
        emitSnapshot();
        if (raw.requestId != null) {
          args.mainPort.send(
            _NativePumpReply(requestId: raw.requestId!, value: moved),
          );
        }
        break;
      case 'setFilePriorities':
        backend.setFilePriorities(
          raw.id!,
          raw.payload['priorities'] as List<int>,
        );
        emitSnapshot();
        break;
      case 'addTracker':
        backend.addTracker(
          raw.id!,
          raw.payload['trackerUrl'] as String,
          raw.payload['tier'] as int,
        );
        break;
      case 'removeTracker':
        backend.removeTracker(
          raw.id!,
          raw.payload['trackerUrl'] as String,
        );
        break;
      case 'getTrackers':
        final trackers = backend.getTrackers(raw.id!);
        if (raw.requestId != null) {
          args.mainPort.send(
            _NativePumpReply(requestId: raw.requestId!, value: trackers),
          );
        }
        break;
      case 'announceNow':
        backend.announceNow(raw.id!);
        break;
      case 'setSequentialDownload':
        backend.setSequentialDownload(
          raw.id!,
          raw.payload['enabled'] as bool,
        );
        break;
      case 'setSuperSeeding':
        backend.setSuperSeeding(
          raw.id!,
          raw.payload['enabled'] as bool,
        );
        break;
      case 'setPieceDeadline':
        backend.setPieceDeadline(
          raw.id!,
          raw.payload['pieceIndex'] as int,
          raw.payload['deadlineMs'] as int,
        );
        break;
      case 'addWebSeed':
        backend.addWebSeed(raw.id!, raw.payload['url'] as String);
        break;
      case 'removeWebSeed':
        backend.removeWebSeed(raw.id!, raw.payload['url'] as String);
        break;
      case 'getWebSeeds':
        final seeds = backend.getWebSeeds(raw.id!);
        if (raw.requestId != null) {
          args.mainPort.send(
            _NativePumpReply(requestId: raw.requestId!, value: seeds),
          );
        }
        break;
      case 'saveResumeData':
        final data = backend.saveResumeData(raw.id!);
        if (raw.requestId != null) {
          args.mainPort.send(
            _NativePumpReply(requestId: raw.requestId!, value: data),
          );
        }
        break;
      case 'pollNow':
        emitSnapshot();
        break;
      case 'dispose':
        closed = true;
        pollTimer?.cancel();
        backend.close();
        commandPort.close();
        if (raw.requestId != null) {
          args.mainPort.send(_NativePumpReply(requestId: raw.requestId!));
        }
        break;
    }
  });

  args.mainPort.send(
    _NativePumpReady(
        commandPort: commandPort.sendPort, libraryVersion: version),
  );
}

/// Main-isolate client controlling the single dedicated native-pump [Isolate].
class NativeTorrentPumpClient {
  static int _activeIsolateCount = 0;

  /// Active native-pump isolate count for leak detection in tests.
  static int get activeIsolateCount => _activeIsolateCount;

  Isolate? _isolate;
  ReceivePort? _receivePort;
  ReceivePort? _exitPort;
  SendPort? _commandPort;
  Completer<void>? _exitCompleter;
  int _nextRequestId = 1;
  final Map<int, Completer<Object?>> _pendingReplies = {};

  bool get isRunning => _isolate != null && _commandPort != null;

  Future<String> start({
    required String listenInterface,
    required NativeBtConfig config,
    required Duration pollInterval,
    required bool fetchTrackers,
    required NativePumpSessionBackend Function() backendFactory,
    required void Function(NativePumpSnapshot snapshot) onSnapshot,
  }) async {
    if (isRunning) return '2.0.11';

    final receivePort = ReceivePort();
    final exitPort = ReceivePort();
    final exitCompleter = Completer<void>();
    final readyCompleter = Completer<_NativePumpReady>();

    _receivePort = receivePort;
    _exitPort = exitPort;
    _exitCompleter = exitCompleter;

    exitPort.listen((_) {
      if (_activeIsolateCount > 0) {
        _activeIsolateCount--;
      }
      if (!exitCompleter.isCompleted) {
        exitCompleter.complete();
      }
    });

    receivePort.listen((message) {
      if (message is _NativePumpReady) {
        _commandPort = message.commandPort;
        if (!readyCompleter.isCompleted) {
          readyCompleter.complete(message);
        }
      } else if (message is NativePumpSnapshot) {
        onSnapshot(message);
      } else if (message is _NativePumpReply) {
        final completer = _pendingReplies.remove(message.requestId);
        if (completer != null && !completer.isCompleted) {
          if (message.error != null) {
            completer.completeError(StateError(message.error!));
          } else {
            completer.complete(message.value);
          }
        }
      }
    });

    final isolate = await Isolate.spawn<_NativePumpInitArgs>(
      _nativePumpIsolateMain,
      _NativePumpInitArgs(
        mainPort: receivePort.sendPort,
        listenInterface: listenInterface,
        config: config,
        pollIntervalUs: pollInterval.inMicroseconds > 0
            ? pollInterval.inMicroseconds
            : 1000,
        fetchTrackers: fetchTrackers,
        backendFactory: backendFactory,
      ),
      onExit: exitPort.sendPort,
      debugName: 'dmx_native_torrent_pump',
    );
    _isolate = isolate;
    _activeIsolateCount++;

    final ready = await readyCompleter.future.timeout(
      const Duration(seconds: 10),
    );
    return ready.libraryVersion;
  }

  void send(
    String type, {
    int? id,
    Map<String, Object?> payload = const {},
  }) {
    final port = _commandPort;
    if (port == null) return;
    port.send(_NativePumpCommand(type, id: id, payload: payload));
  }

  Future<T?> request<T>(
    String type, {
    int? id,
    Map<String, Object?> payload = const {},
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final port = _commandPort;
    if (port == null) return null;
    final reqId = _nextRequestId++;
    final completer = Completer<Object?>();
    _pendingReplies[reqId] = completer;
    port.send(
      _NativePumpCommand(type, requestId: reqId, id: id, payload: payload),
    );
    final res = await completer.future.timeout(timeout);
    return res as T?;
  }

  Future<void> dispose() async {
    final isolate = _isolate;
    final port = _commandPort;
    final exitCompleter = _exitCompleter;
    _commandPort = null;
    _isolate = null;
    _exitCompleter = null;

    for (final completer in _pendingReplies.values) {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    }
    _pendingReplies.clear();

    if (port != null) {
      try {
        final reqId = _nextRequestId++;
        final ack = Completer<Object?>();
        _pendingReplies[reqId] = ack;
        port.send(_NativePumpCommand('dispose', requestId: reqId));
        await ack.future.timeout(const Duration(seconds: 2));
      } catch (_) {
        _pendingReplies.clear();
      }
    }

    if (isolate != null &&
        exitCompleter != null &&
        !exitCompleter.isCompleted) {
      try {
        await exitCompleter.future.timeout(const Duration(seconds: 2));
      } catch (_) {
        isolate.kill(priority: Isolate.immediate);
        try {
          await exitCompleter.future.timeout(const Duration(seconds: 1));
        } catch (_) {
          if (_activeIsolateCount > 0) _activeIsolateCount--;
        }
      }
    }

    _receivePort?.close();
    _receivePort = null;
    _exitPort?.close();
    _exitPort = null;
  }
}
