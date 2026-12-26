import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart'
    show ValueNotifier, listEquals, visibleForTesting;
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:synchronized/synchronized.dart';

import '../../features/settings/provider/settings_provider.dart';
import '../domain/torrent_models.dart';
import '../interfaces/i_torrent_native.dart';
import '../interfaces/i_torrent_service.dart';
import '../utils/bencode_decoder.dart';
import '../utils/url_utils.dart';
import 'download_engine.dart';
import 'power_monitor.dart';
import 'tick_manager.dart';
import 'torrent/libtorrent_native_impl.dart';
import 'torrent_resume_store.dart';
import 'tracker_manager.dart';

final _log = Logger('TorrentService');

enum TorrentSessionLifecycleState {
  uninitialized,
  initializing,
  ready,
  pausing,
  disposing,
  disposed,
}

class TorrentService {
  // FIX(P2.6.10): Unified single lock for all mutable state — the previous
  // two-lock design (_libtorrentLock + _torrentLock) caused data races since
  // both mutated the same maps (_activeTorrentIds, _latestProgress, etc.)
  // without mutual exclusion across the two Lock instances.
  static final Lock _torrentLock = Lock();
  static TorrentSessionLifecycleState _state =
      TorrentSessionLifecycleState.uninitialized;
  static Completer<void>? _initCompleter;
  static Completer<void>? _disposeCompleter;
  static Set<int> _activeTorrentIds = {};
  static final Set<String> _registeredInfoHashes = {};
  static StreamSubscription? _updatesSub;
  static StreamSubscription? _alertsSub;
  static StreamController<Map<int, TorrentUpdateInfo>>? _updateController;
  static final StreamController<TorrentAlertEvent> _alertController =
      StreamController<TorrentAlertEvent>.broadcast();
  static Timer? _periodicResumeTimer;

  static ITorrentNative _native = LibtorrentNativeImpl();

  @visibleForTesting
  static void setNativeForTesting(ITorrentNative native) {
    _native = native;
    _state = TorrentSessionLifecycleState.ready;
    isPluginAvailable = true;
    _startTrackingAlerts();
    _startTrackingUpdates();
    _startPeriodicResumeSave();
  }

  static void _startPeriodicResumeSave() {
    _stopPeriodicResumeSave();
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    // Nothing to save without the export — the timer would wake every 30s only
    // to have every call report unavailable.
    if (!resumeDataSupported) {
      _log.info(
        'Periodic resume-data save disabled: this native binary has no '
        'lt_save_resume_data export, so torrents will re-check on next launch.',
      );
      return;
    }
    // FIX-02: Consolidate into TickManager
    TickManager.instance.registerTick(
      id: 'torrent_periodic_resume_save',
      interval: const Duration(seconds: 30),
      priority: TickPriority.normal,
      callback: (_) {
        if (isInitialized && _activeTorrentIds.isNotEmpty) {
          saveAllResumeData();
        }
      },
    );
  }

  static void _stopPeriodicResumeSave() {
    TickManager.instance.unregisterTick('torrent_periodic_resume_save');
    _periodicResumeTimer?.cancel();
    _periodicResumeTimer = null;
  }

  // Capability flags, derived from what the loaded native bridge actually
  // exports instead of asserted. The 1.9.2 matrix and its rationale live on
  // [TorrentNativeCapabilities.v192]; a bridge that overrides
  // [ITorrentNative.capabilities] auto-enables features here without editing
  // these getters.
  static bool get fileProgressSupported => _native.capabilities.fileProgress;
  static bool get filePrioritiesSupported =>
      _native.capabilities.filePriorities;
  static bool get resumeDataSupported => _native.capabilities.resumeData;
  static bool get forceRecheckSupported => _native.capabilities.forceRecheck;
  static bool get trackersSupported => _native.capabilities.trackers;
  static bool get reannounceSupported => _native.capabilities.reannounce;
  static bool get createTorrentSupported => _native.capabilities.createTorrent;
  static bool get ipFilterSupported => _native.capabilities.ipFilter;
  static bool get sequentialDownloadSupported =>
      _native.capabilities.sequentialDownload;
  static bool get superSeedingSupported => _native.capabilities.superSeeding;
  static bool get pieceDeadlineSupported => _native.capabilities.pieceDeadline;
  static bool get webSeedsSupported => _native.capabilities.webSeeds;
  static bool get proxySupported => _native.capabilities.proxy;
  static bool get sslSupported => _native.capabilities.ssl;
  static bool get peerExchangeSupported => _native.capabilities.peerExchange;
  static bool get localPeerDiscoverySupported =>
      _native.capabilities.localPeerDiscovery;
  static bool get natPmpSupported => _native.capabilities.natPmp;
  static bool get anonymousModeSupported => _native.capabilities.anonymousMode;
  static bool get perTorrentConnectionLimitSupported =>
      _native.capabilities.perTorrentConnectionLimit;
  static bool get moveStorageSupported => _native.capabilities.moveStorage;
  static bool get perTorrentSpeedLimitsSupported =>
      _native.capabilities.perTorrentSpeedLimits;

  static Future<void> forceStopTorrent(int id) async {
    await _torrentLock.synchronized(() async {
      try {
        await _saveResumeDataAfterPause(id);
      } catch (e, st) {
        _log.warning(
          'forceStopTorrent: save resume data failed for id=$id',
          e,
          st,
        );
      }
      // FIX(P2.6.10): Attempt native pause BEFORE cleaning Dart-side state so
      // the native handle is properly stopped. If it fails, we still clean up
      // Dart-side (the caller expects it), but we log the failure so operators
      // know the native session may hold an orphaned handle.
      try {
        await _native.pauseTorrent(id, graceful: false);
      } catch (e, st) {
        _log.warning(
          'forceStopTorrent: native pause failed for id=$id '
          '(native handle may be orphaned) - attempting emergency native remove',
          e,
          st,
        );
        try {
          _native.removeTorrent(id, deleteFiles: false);
        } catch (_) {}
      }
      // B5: release any pending pauseTorrent waiter promptly — force-stop
      // removes the stats the waiter would otherwise time out waiting for.
      final waiterEntry = _pauseConfirmWaiters.remove(id);
      if (waiterEntry != null && !waiterEntry.completer.isCompleted) {
        waiterEntry.completer.complete();
      }
      _activeTorrentIds.remove(id);
      _latestProgress.remove(id);
      _latestStats.remove(id);
      _metadataProbeAt.remove(id);
      _torrentSources.remove(id);
      _cachedPrioritiesSnapshot.remove(id);
      _latestResumeBlobs.remove(id);
      _lastSavedDownloadedBytes.remove(id);
      _lastResumeSaveAt.remove(id);
    });
  }

  static final Map<int, double> _latestProgress = {};
  static final Map<int, String> _torrentSources = {};
  static final Map<int, int> _lastSavedDownloadedBytes = {};
  static final Map<int, DateTime> _lastResumeSaveAt = {};
  static StreamSubscription<bool>? _screenStateSub;
  static final Map<int, List<int>> _cachedPrioritiesSnapshot = {};
  static final Map<int, TorrentUpdateInfo> _latestStats = {};
  // getFiles() is synchronous FFI; throttle compatibility metadata probes so
  // they cannot starve Flutter's UI isolate on every status tick.
  static final Map<int, DateTime> _metadataProbeAt = {};

  // B5: per-torrent pause confirmations with timestamp to prevent leaks.
  static final Map<int, ({Completer<void> completer, DateTime createdAt})>
      _pauseConfirmWaiters = {};

  static void _sweepStalePauseWaiters() {
    if (_pauseConfirmWaiters.isEmpty) return;
    final now = DateTime.now();
    _pauseConfirmWaiters.removeWhere((id, entry) {
      if (entry.completer.isCompleted) return true;
      if (now.difference(entry.createdAt).inSeconds > 20) {
        if (!entry.completer.isCompleted) {
          entry.completer.complete();
        }
        return true;
      }
      return false;
    });
  }

  static DateTime? _lastEmitTime;
  static Map<int, TorrentUpdateInfo>? _pendingUpdate;
  static Timer? _throttleTimer;

  static bool isPluginAvailable = false;
  static final ValueNotifier<bool> isAvailable = ValueNotifier(false);

  static bool get isSupported => true;
  static bool get isInitialized =>
      _state == TorrentSessionLifecycleState.ready && isPluginAvailable;
  static Set<int> get activeTorrentIds => Set.unmodifiable(_activeTorrentIds);
  static Map<int, TorrentUpdateInfo> get latestStats =>
      Map.unmodifiable(_latestStats);

  static Future<void> get ready {
    if (_state == TorrentSessionLifecycleState.ready && isPluginAvailable) {
      return Future.value();
    }
    if (_state == TorrentSessionLifecycleState.initializing &&
        _initCompleter != null) {
      return _initCompleter!.future;
    }
    if (_state == TorrentSessionLifecycleState.uninitialized) {
      return init();
    }
    return Future.error(StateError('TorrentService is in state $_state'));
  }

  static Future<bool> hasResumeData(String source) async {
    if (!isPluginAvailable) return false;
    await _readyOrThrow();
    final bytes = await TorrentResumeStore.loadResumeDataForSource(source);
    return bytes != null && bytes.isNotEmpty;
  }

  static double progressFor(int id) => _latestProgress[id] ?? 0.0;

  static final Map<int, Uint8List> _latestResumeBlobs = {};

  static Uint8List? resumeBlobFor(int id) {
    final cached = _latestResumeBlobs[id];
    if (cached != null && cached.isNotEmpty) return cached;
    return null;
  }

  static int? idForSource(String source) {
    if (source.isEmpty) return null;
    for (final entry in _torrentSources.entries) {
      if (entry.value == source) return entry.key;
    }
    if (source.startsWith('magnet:')) {
      final info = parseMagnetUrl(source);
      final hash = info['infoHash'] ?? info['infoHashV1'];
      if (hash != null && hash.isNotEmpty) {
        for (final entry in _torrentSources.entries) {
          if (entry.value.startsWith('magnet:')) {
            final entryInfo = parseMagnetUrl(entry.value);
            final entryHash = entryInfo['infoHash'] ?? entryInfo['infoHashV1'];
            if (entryHash != null &&
                entryHash.toLowerCase() == hash.toLowerCase()) {
              return entry.key;
            }
          }
        }
      }
    }
    return null;
  }

  static Future<void> _readyOrThrow() async {
    if (_state == TorrentSessionLifecycleState.ready && isPluginAvailable) {
      return;
    }
    await ready;
  }

  static Future<void> init() async {
    if (_state == TorrentSessionLifecycleState.ready) return;
    if (_state == TorrentSessionLifecycleState.initializing &&
        _initCompleter != null) {
      return _initCompleter!.future;
    }
    if (_state == TorrentSessionLifecycleState.pausing ||
        _state == TorrentSessionLifecycleState.disposing) {
      if (_disposeCompleter != null) {
        try {
          await _disposeCompleter!.future;
        } catch (e, st) {
          _log.warning('[torrent_service_ffi] operation failed', e, st);
        }
      }
    }

    _state = TorrentSessionLifecycleState.initializing;
    _initCompleter = Completer<void>();
    try {
      try {
        await _native.init().timeout(const Duration(seconds: 10));
        isPluginAvailable = true;
        _logBridgeHealth();
        _configureSessionFromSettings();
        // Must precede the _startTracking* calls: they bail out unless
        // isInitialized is already true, which requires this state.
        _state = TorrentSessionLifecycleState.ready;
        _startTrackingUpdates();
        _startTrackingAlerts();
        _startPeriodicResumeSave();
        isAvailable.value = true;
      } on TimeoutException {
        _log.severe('libtorrent init timed out');
        _state = TorrentSessionLifecycleState.uninitialized;
        isPluginAvailable = false;
        isAvailable.value = false;
      } catch (nativeErr) {
        _log.warning(
          'Native libtorrent init failed (unsupported platform or native library missing): $nativeErr',
        );
        _state = TorrentSessionLifecycleState.uninitialized;
        isPluginAvailable = false;
        isAvailable.value = false;
      }
      _initCompleter?.complete();
    } catch (e) {
      _state = TorrentSessionLifecycleState.uninitialized;
      isPluginAvailable = false;
      isAvailable.value = false;
      _initCompleter?.completeError(e);
      rethrow;
    } finally {
      _initCompleter = null;
    }
  }

  static bool _sequentialDownload = false;
  static double _shareRatioLimit = 2.0;
  static int _maxSeedingTimeMinutes = 0;

  /// Whether the loaded native bridge lays out `lt_torrent_status` the way the
  /// Dart FFI bindings read it.
  ///
  /// This tracks *struct layout agreement only*. The bindings are pinned to
  /// bridge ABI 1, which is what the bundled `liblibtorrent_flutter` binaries
  /// actually provide, so the normal case is true.
  ///
  /// False means the binary disagrees about the struct — in practice, a binary
  /// newer than the bindings. The failure mode is worse than missing data:
  /// because the bindings read a fixed-size `lt_torrent_status` (see
  /// `kExpectedStatusSize`), a differing layout makes every field past the drift
  /// point decode as unrelated memory — a freshly added torrent can report 100%
  /// progress with zero bytes done and invented transfer rates.
  ///
  /// Callers must not present anything derived from the status struct as fact
  /// while this is false.
  ///
  /// Note what this deliberately does *not* cover: ABI-2-only exports such as
  /// `lt_get_file_progress`, `lt_get_trackers` and the resume-data functions are
  /// absent from the pinned binaries, so per-file progress, tracker management,
  /// swarm counters and fast resume are unavailable. Those cost features, never
  /// correctness, so they are reported through `bridgeDiagnostics` and must not
  /// gate this flag — treating them as incompatibility is what previously
  /// blanked speeds, peers, seeds and downloaded sizes to zero.
  static bool bridgeCompatible = true;

  /// Last bridge health report, or null when the platform has no native bridge.
  static String? bridgeDiagnostics;

  static void _logBridgeHealth() {
    try {
      final report = _native.bridgeDiagnostics;
      bridgeDiagnostics = report;
      bridgeCompatible = _native.isBridgeCompatible;
      if (report == null) return;
      if (bridgeCompatible) {
        _log.info('Native bridge: $report');
      } else {
        _log.severe('Native bridge: $report');
      }
    } catch (e, st) {
      _log.fine('Bridge health probe failed: $e', e, st);
    }
  }

  // FIX(H-9): Only report sequential mode as active when the native binary
  // actually supports it — the setter is a no-op on libtorrent_flutter 1.9.2,
  // so the flag would mislead the per-file progress estimator.
  static bool get sequentialDownloadEnabled =>
      _sequentialDownload && sequentialDownloadSupported;

  /// The raw user setting captured by [configureSession], before the
  /// capability gate applied by [sequentialDownloadEnabled]. The 1.9.2
  /// native setter is a no-op, so the gated getter must stay false; the
  /// wiring guard test asserts this field to prove the setting is captured.
  @visibleForTesting
  static bool get sequentialDownloadSettingForTesting => _sequentialDownload;
  static double get shareRatioLimit => _shareRatioLimit;
  static int get maxSeedingTimeMinutes => _maxSeedingTimeMinutes;

  static int? _lastDynamicDownloadLimitBps;
  static int? _lastDynamicUploadLimitBps;

  static void configureSession(
    [TorrentSessionSettings? settings, bool preserveDynamicLimits = false]
  ) {
    try {
      final s = settings ?? const TorrentSessionSettings();
      if (!preserveDynamicLimits) {
        _lastDynamicDownloadLimitBps = null;
        _lastDynamicUploadLimitBps = null;
      }
      final effectiveDownloadRateLimit =
          (preserveDynamicLimits ? _lastDynamicDownloadLimitBps : null) ??
              (s.downloadRateLimitKbps * 1024);
      final effectiveUploadRateLimit =
          (preserveDynamicLimits ? _lastDynamicUploadLimitBps : null) ??
              (s.uploadRateLimitKbps * 1024);
      // FIX: [Audit] Standardize FFI boundary to Bytes/sec by multiplying kbps * 1024
      final config = NativeBtConfig(
        disableDht: !s.enableDht,
        disableUpnp: !s.enableUpnp,
        disableNatPmp: !s.enableNatPmp,
        disableLsd: !s.enableLsd,
        disablePex: !s.enablePex,
        anonymousMode: s.enableAnonymousMode,
        maxConnectionsPerTorrent: s.maxConnectionsPerTorrent,
        forceEncrypt: s.forceEncrypt,
        connectionsLimit: s.torrentConnectionsLimit,
        downloadRateLimit: effectiveDownloadRateLimit,
        uploadRateLimit: effectiveUploadRateLimit,
        disableUtp: !s.enableUtp,
        cacheSize: s.diskCacheSizeBytes,
      );
      _native.configureSession(config);

      _sequentialDownload = s.sequentialDownload;
      _shareRatioLimit = s.shareRatioLimit;
      _maxSeedingTimeMinutes = s.maxSeedingTimeMinutes;

      for (final id in _activeTorrentIds) {
        _native.setSequentialDownload(id, _sequentialDownload);
      }
    } catch (e) {
      _log.warning('Session configuration failed: $e');
    }
  }

  static void _configureSessionFromSettings({
    bool preserveDynamicLimits = false,
  }) {
    TorrentSessionSettings settings;
    try {
      settings = SettingsProvider.instance.toTorrentSessionSettings();
    } catch (e) {
      _log.warning(
          'Failed to read torrent session settings, using defaults: $e');
      settings = const TorrentSessionSettings();
    }
    configureSession(settings, preserveDynamicLimits);
    _applyProxyFromSettings();
  }

  static void _applyProxyFromSettings() {
    try {
      final sp = SettingsProvider.instance;
      final proxyType = ProxyType.fromString(sp.proxyType);
      if (sp.enableProxy &&
          sp.proxyHost.isNotEmpty &&
          proxyType != ProxyType.none) {
        unawaited(setProxy(
          host: sp.proxyHost,
          port: sp.proxyPort,
          type: proxyType,
          username: (sp.proxyUsername ?? '').isEmpty ? null : sp.proxyUsername,
          password: (sp.proxyPassword ?? '').isEmpty ? null : sp.proxyPassword,
        ));
      } else {
        unawaited(setProxy(host: '', port: 0, type: ProxyType.none));
      }
    } catch (e) {
      _log.warning('Failed to apply torrent proxy settings: $e');
    }
  }

  static void _startTrackingAlerts() {
    _alertsSub?.cancel();
    _alertsSub = _native.alertStream.listen((event) {
      // FIX: [Audit] Rely on semantic enum TorrentAlertType rather than magic int
      if (event.type == TorrentAlertType.fastresumeRejected ||
          event.alertCode == 19) {
        _log.warning(
          'Fastresume rejected for torrent ${event.torrentId}, triggering integrity recheck',
        );
        try {
          _native.recheckTorrent(event.torrentId);
        } catch (e) {
          _log.warning('Recheck failed after fastresume rejected: $e');
        }
      }
      _alertController.add(TorrentAlertEvent(
        type: event.alertCode,
        torrentId: event.torrentId,
        message: event.message,
        timestamp: event.timestamp,
        category: event.type.name,
      ));
    });
  }

  static void _startTrackingUpdates() {
    if (_state == TorrentSessionLifecycleState.disposed) {
      return;
    }
    if (!isInitialized) {
      if (_state == TorrentSessionLifecycleState.initializing &&
          _initCompleter != null) {
        unawaited(_initCompleter!.future.then((_) {
          if (_state == TorrentSessionLifecycleState.ready) {
            _startTrackingUpdates();
          }
        }));
      }
      return;
    }
    if (_screenStateSub == null) {
      _native.setPollInterval(
        PowerMonitor.screenOff
            ? const Duration(milliseconds: 2500)
            : const Duration(milliseconds: 600),
      );
      _screenStateSub = PowerMonitor.screenStateStream.listen((screenOn) {
        if (!isInitialized) return;
        _native.setPollInterval(
          screenOn
              ? const Duration(milliseconds: 600)
              : const Duration(milliseconds: 2500),
        );
      });
    }
    if (_updatesSub != null) return;
    StreamController<Map<int, TorrentUpdateInfo>>? controller;
    StreamSubscription? sub;
    try {
      controller = StreamController<Map<int, TorrentUpdateInfo>>.broadcast();
      sub = _native.statusStream.listen(
        (torrents) async {
          await _torrentLock.synchronized(() async {
            try {
              // FIX-2.3: Throttle torrent stream listener - skip only when all
              // download, seeding, peer, and metadata fields are unchanged.
              bool anyChanged = false;
              for (final entry in torrents.entries) {
                final prev = _latestStats[entry.key];
                final next = entry.value;
                if (prev == null ||
                    prev.progress != next.progress ||
                    prev.stateLabel != next.stateLabel ||
                    prev.downloadRate != next.downloadRate ||
                    prev.uploadRate != next.uploadRate ||
                    prev.totalPayloadUpload != next.totalUploaded ||
                    prev.seedingTime != next.seedingTime ||
                    prev.numPeers != next.numPeers ||
                    prev.numSeeds != next.numSeeds ||
                    prev.hasMetadata != next.hasMetadata ||
                    prev.isPaused != next.isPaused ||
                    prev.totalWantedDone != next.totalWantedDone) {
                  anyChanged = true;
                  break;
                }
              }
              if (!anyChanged && torrents.length == _latestStats.length) return;

              final nativeIds = Set<int>.from(torrents.keys);
              _activeTorrentIds = _activeTorrentIds.union(nativeIds);
              final previousIds = Set<int>.from(_latestProgress.keys);
              // FIX: Do NOT evict an ID just because it was absent from one
              // status batch. The native stream omits quiet/idle torrents from
              // some ticks, which caused isTorrentAlive() to return false and
              // triggered a spurious restart loop (downloads stopped after 2-4 MB,
              // magnet re-added, metadata cleared, repeat).
              // Only evict IDs that have disappeared AND have no cached stats —
              // meaning they were never properly tracked. Active IDs are kept until
              // the aliveness watchdog (with its two-miss guard) declares them gone.
              _activeTorrentIds.retainWhere(
                (id) =>
                    nativeIds.contains(id) ||
                    _latestStats
                        .containsKey(id), // keep while we have any state
              );
              final removedIds = previousIds.difference(_activeTorrentIds);
              for (final removedId in removedIds) {
                _latestProgress.remove(removedId);
                _latestStats.remove(removedId);
                _metadataProbeAt.remove(removedId);
                _torrentSources.remove(removedId);
                _cachedPrioritiesSnapshot.remove(removedId);
              }
              final mapped = torrents.map((key, value) {
                // Some older prebuilt Android bridges reported metadata_received
                // before updating torrent_status.has_metadata. The native file
                // table is authoritative, so use it as a compatibility fallback
                // until the matching rebuilt bridge is installed.
                var hasMetadata = value.hasMetadata;
                var name = value.name;
                var totalWanted = value.totalWanted;
                final lastMetadataProbe = _metadataProbeAt[value.id];
                final shouldProbeMetadata = lastMetadataProbe == null ||
                    DateTime.now().difference(lastMetadataProbe) >=
                        const Duration(seconds: 2);
                if (!hasMetadata && shouldProbeMetadata) {
                  _metadataProbeAt[value.id] = DateTime.now();
                  try {
                    final nativeFiles = _native.getFiles(value.id);
                    if (nativeFiles.isNotEmpty) {
                      hasMetadata = true;
                      if (name.isEmpty) name = nativeFiles.first.name;
                      if (totalWanted <= 0) {
                        totalWanted = nativeFiles.fold<int>(
                          0,
                          (sum, file) => sum + file.size,
                        );
                      }
                    }
                  } catch (_) {}
                }

                _latestProgress[value.id] = value.progress;

                // FIX: [Audit] Populate all FFI fields and map numeric state to enum
                final info = TorrentUpdateInfo(
                  id: value.id,
                  name: name,
                  progress: value.progress,
                  downloadRate: value.downloadRate,
                  uploadRate: value.uploadRate,
                  totalDone: value.totalDone,
                  totalWanted: totalWanted,
                  totalWantedDone: value.totalWantedDone,
                  hasMetadata: hasMetadata,
                  state: stateFromInt(value.state),
                  isPaused: value.isPaused,
                  stateLabel: value.stateLabel,
                  numSeeds: value.numSeeds < 0 ? 0 : value.numSeeds,
                  numPeers: value.numPeers < 0 ? 0 : value.numPeers,
                  numComplete: value.numComplete,
                  numIncomplete: value.numIncomplete,
                  piecesHave: value.piecesDone,
                  piecesTotal: value.numPieces,
                  downloadPayloadRate: value.downloadRate,
                  uploadPayloadRate: value.uploadRate,
                  totalPayloadDownload: value.totalDone,
                  totalPayloadUpload: value.totalUploaded,
                  currentTracker: value.currentTracker.isNotEmpty
                      ? value.currentTracker
                      : () {
                          final src = _torrentSources[value.id];
                          if (src != null &&
                              src.toLowerCase().startsWith('magnet:')) {
                            final uri = Uri.tryParse(src);
                            final tr = uri?.queryParametersAll['tr'];
                            if (tr != null && tr.isNotEmpty) return tr.first;
                          }
                          return TrackerManager.defaultTrackers.isNotEmpty
                              ? TrackerManager.defaultTrackers.first
                              : '';
                        }(),
                  nextAnnounceSeconds: value.nextAnnounceSeconds > 0
                      ? value.nextAnnounceSeconds
                      : 0,
                  infoHash: value.infoHashV1.isNotEmpty
                      ? value.infoHashV1
                      : value.infoHashV2,
                  infoHashV1: value.infoHashV1,
                  infoHashV2: value.infoHashV2,
                  distributedCopies: value.distributedCopies,
                  activeTime: value.activeTime,
                  seedingTime: value.seedingTime,
                  fileProgress: value.fileProgress,
                  fileSpeeds: value.fileSpeeds,
                  filePriorities: value.filePriorities,
                  pieces: value.pieces,
                );
                _latestStats[value.id] = info;
                final source = _torrentSources[value.id];
                if (source != null && value.infoHashV1.isNotEmpty) {
                  final regKey = '$source|${value.infoHashV1}';
                  if (_registeredInfoHashes.add(regKey)) {
                    unawaited(
                      TorrentResumeStore.registerInfoHash(
                        source,
                        value.infoHashV1,
                      ),
                    );
                  }
                }

                // B5: complete a pauseTorrent waiter inline. Completing a
                // completer is synchronous and needs no lock re-entry, so the
                // waiter resolves as soon as the paused label is processed —
                // even while the producer holds the lock.
                final pauseEntry = _pauseConfirmWaiters[value.id];
                if (pauseEntry != null && !pauseEntry.completer.isCompleted) {
                  final label = info.stateLabel.toLowerCase();
                  if (info.isPaused ||
                      label.contains('paused') ||
                      label.contains('stopped') ||
                      label.contains('pausing')) {
                    _pauseConfirmWaiters.remove(value.id);
                    pauseEntry.completer.complete();
                  }
                }
                return MapEntry(key, info);
              });

              _sweepStalePauseWaiters();

              _pendingUpdate = mapped;
              final now = DateTime.now();
              Duration interval;
              try {
                interval =
                    (PowerMonitor.screenOff || !DownloadEngine.appInForeground)
                        ? const Duration(seconds: 2)
                        : const Duration(milliseconds: 500);
              } catch (_) {
                interval = const Duration(milliseconds: 500);
              }
              if (_lastEmitTime == null ||
                  now.difference(_lastEmitTime!) >= interval) {
                _lastEmitTime = now;
                _throttleTimer?.cancel();
                _throttleTimer = null;
                if (controller != null && !controller.isClosed) {
                  controller.add(Map.unmodifiable(mapped));
                }
              } else {
                _throttleTimer ??= Timer(interval, () {
                  _lastEmitTime = DateTime.now();
                  _throttleTimer = null;
                  if (_pendingUpdate != null &&
                      controller != null &&
                      !controller.isClosed) {
                    controller.add(Map.unmodifiable(_pendingUpdate!));
                  }
                });
              }
            } catch (e, st) {
              _log.warning('Error in torrent updates processing: $e', e, st);
            }
          });
        },
        onError: (Object e, StackTrace st) {
          _log.warning('Native torrent updates stream error: $e', e, st);
          if (controller != null && !controller.isClosed) {
            controller.addError(e, st);
          }
        },
        onDone: () {
          if (controller != null && !controller.isClosed) {
            controller.close();
          }
        },
      );
      _updatesSub = sub;
      _updateController = controller;
    } catch (e) {
      sub?.cancel();
      controller?.close();
      _log.severe('Failed to establish torrent status tracking', e);
    }
  }

  static Uint8List? fetchResumeBytes(int torrentId) => resumeBlobFor(torrentId);

  /// Relocate an active or paused torrent's files on disk to [newPath]
  /// without removing the handle, and persist updated resume data on success.
  static Future<bool> moveStorage(
    int torrentId,
    String newPath, {
    int flags = 0,
  }) async {
    if (!isInitialized || torrentId < 0 || newPath.trim().isEmpty) {
      return false;
    }
    if (!moveStorageSupported) {
      _log.warning('moveStorage is not supported by the loaded native bridge');
      return false;
    }
    try {
      final moved = await _native.moveStorage(
        torrentId,
        newPath,
        flags: flags,
      );
      if (moved) {
        await saveResumeData(torrentId);
      }
      return moved;
    } catch (e) {
      _log.warning('moveStorage failed for torrentId=$torrentId: $e');
      return false;
    }
  }

  /// Relocates torrent files to [newPath], optionally checking available disk
  /// space first, and waits for libtorrent's `storageMoved` or
  /// `storageMovedFailed` alert before persisting updated resume data.
  static Future<bool> moveStorageAndWait(
    int torrentId,
    String newPath, {
    TorrentMoveStorageFlags flags = TorrentMoveStorageFlags.alwaysReplaceFiles,
    Duration timeout = const Duration(seconds: 30),
    Future<bool> Function(String path, int requiredBytes)? freeSpaceChecker,
  }) async {
    if (!isInitialized || torrentId < 0 || newPath.trim().isEmpty) {
      return false;
    }
    if (!moveStorageSupported) {
      _log.warning(
          'moveStorageAndWait is not supported by the loaded native bridge');
      return false;
    }

    final requiredBytes = _latestStats[torrentId]?.totalWanted ??
        _native.getTorrentStatus(torrentId)?.totalWanted ??
        0;
    if (freeSpaceChecker != null && requiredBytes > 0) {
      try {
        final hasSpace = await freeSpaceChecker(newPath, requiredBytes);
        if (!hasSpace) {
          _log.warning(
              'moveStorageAndWait aborted: insufficient free space at $newPath for $requiredBytes bytes');
          return false;
        }
      } catch (e) {
        _log.warning('moveStorageAndWait free-space check failed: $e');
        return false;
      }
    }

    final completer = Completer<bool>();
    StreamSubscription<NativeAlertEvent>? sub;
    try {
      sub = _native.alertStream.listen((alert) {
        if (alert.torrentId != torrentId) return;
        if (alert.type == TorrentAlertType.storageMoved) {
          if (!completer.isCompleted) completer.complete(true);
        } else if (alert.type == TorrentAlertType.storageMovedFailed) {
          if (!completer.isCompleted) completer.complete(false);
        }
      });

      final dispatched = await _native.moveStorage(
        torrentId,
        newPath,
        flags: flags.nativeValue,
      );
      if (!dispatched) return false;

      final confirmed = await completer.future.timeout(
        timeout,
        onTimeout: () => false,
      );
      if (confirmed) {
        await saveResumeData(torrentId);
      }
      return confirmed;
    } catch (e) {
      _log.warning('moveStorageAndWait failed for torrentId=$torrentId: $e');
      return false;
    } finally {
      await sub?.cancel();
    }
  }

  static Future<void> saveResumeData(int torrentId) async {
    if (_state == TorrentSessionLifecycleState.uninitialized ||
        _state == TorrentSessionLifecycleState.initializing) {
      return;
    }
    try {
      final data = await _native.saveResumeData(torrentId);
      if (data != null && data.isNotEmpty) {
        final uint8Data = Uint8List.fromList(data);
        _latestResumeBlobs[torrentId] = uint8Data;
        final source = _torrentSources[torrentId];
        if (source != null) {
          List<Map<String, dynamic>>? torrentFiles;
          try {
            final items = getFiles(torrentId);
            if (items.isNotEmpty) {
              torrentFiles = items
                  .map((f) => {
                        'name': f.name,
                        'length': f.size,
                        'lengthKnown': f.size > 0,
                        'size': f.size,
                        'priority': f.priority,
                        'selected': f.selected,
                        'downloadedBytes': f.safeDownloadedBytes,
                        'isComplete':
                            f.size > 0 && f.safeDownloadedBytes >= f.size,
                      })
                  .toList();
            }
          } catch (_) {}
          final stats = _latestStats[torrentId];
          await TorrentResumeStore.saveAndWait(
            torrentId: torrentId,
            sourceUrl: source,
            fetchResumeData: () => uint8Data,
            files: torrentFiles,
            pieceBitfield: stats?.pieces,
            piecesTotal: stats?.piecesTotal,
            piecesDone: stats?.piecesHave,
            infoHash: stats?.infoHashV1,
          );
          _lastResumeSaveAt[torrentId] = DateTime.now();
          if (stats != null) {
            _lastSavedDownloadedBytes[torrentId] = stats.totalDone;
          }
        }
      }
    } catch (e) {
      _log.warning('saveResumeData failed for torrentId $torrentId: $e');
    }
  }

  static Future<void> saveAllResumeData({bool force = false}) async {
    final activeIds = Set<int>.from(_activeTorrentIds);
    for (final id in activeIds) {
      try {
        if (!force) {
          final stats = _latestStats[id];
          if (stats != null) {
            final label = stats.stateLabel.toLowerCase();
            final lastBytes = _lastSavedDownloadedBytes[id];
            if ((stats.isPaused ||
                    label.contains('paused') ||
                    label.contains('seeding')) &&
                lastBytes != null &&
                lastBytes == stats.totalDone) {
              continue;
            }
            if (lastBytes != null && lastBytes == stats.totalDone) {
              continue;
            }
          }
        }
        await saveResumeData(id);
      } catch (e) {
        _log.warning('saveResumeData failed during batch save for $id: $e');
      }
    }
  }

  static void setDownloadLimit(int bytesPerSecond) {
    _lastDynamicDownloadLimitBps = bytesPerSecond;
    if (!isInitialized) return;
    try {
      _native.setDownloadLimit(bytesPerSecond);
    } catch (e) {
      _log.warning('setDownloadLimit failed: $e');
    }
  }

  static void setUploadLimit(int bps) {
    _lastDynamicUploadLimitBps = bps;
    if (!isInitialized) return;
    try {
      _native.setUploadLimit(bps);
    } catch (e) {
      _log.warning('setUploadLimit failed: $e');
    }
  }

  /// Sets a per-torrent download rate cap in bytes/second (`0` = unlimited).
  static void setTorrentDownloadLimit(int torrentId, int bytesPerSecond) {
    if (!isInitialized || !perTorrentSpeedLimitsSupported) return;
    try {
      _native.setTorrentDownloadLimit(
        torrentId,
        bytesPerSecond < 0 ? 0 : bytesPerSecond,
      );
    } catch (e) {
      _log.warning('setTorrentDownloadLimit failed for $torrentId: $e');
    }
  }

  /// Sets a per-torrent upload rate cap in bytes/second (`0` = unlimited).
  static void setTorrentUploadLimit(int torrentId, int bytesPerSecond) {
    if (!isInitialized || !perTorrentSpeedLimitsSupported) return;
    try {
      _native.setTorrentUploadLimit(
        torrentId,
        bytesPerSecond < 0 ? 0 : bytesPerSecond,
      );
    } catch (e) {
      _log.warning('setTorrentUploadLimit failed for $torrentId: $e');
    }
  }

  static Future<void> dispose() async {
    if (_state == TorrentSessionLifecycleState.disposed ||
        _state == TorrentSessionLifecycleState.uninitialized) {
      return;
    }

    if (_state == TorrentSessionLifecycleState.initializing &&
        _initCompleter != null) {
      try {
        await _initCompleter!.future;
      } catch (e, st) {
        _log.warning('[torrent_service_ffi] operation failed', e, st);
      }
    }

    if (_disposeCompleter != null) return _disposeCompleter!.future;

    _disposeCompleter = Completer<void>();
    _state = TorrentSessionLifecycleState.pausing;

    try {
      await saveAllResumeData(force: true);
    } catch (e) {
      _log.warning('Error saving resume data during dispose: $e');
    }

    _state = TorrentSessionLifecycleState.disposing;
    _stopPeriodicResumeSave();
    await _screenStateSub?.cancel();
    _screenStateSub = null;
    await _updatesSub?.cancel();
    _updatesSub = null;
    await _alertsSub?.cancel();
    _alertsSub = null;
    _throttleTimer?.cancel();
    _throttleTimer = null;
    await _updateController?.close();
    _updateController = null;
    _pendingUpdate = null;
    _lastEmitTime = null;
    _activeTorrentIds.clear();
    _torrentSources.clear();
    _latestProgress.clear();
    _latestStats.clear();
    _metadataProbeAt.clear();
    _registeredInfoHashes.clear();
    _cachedPrioritiesSnapshot.clear();
    _filesCache.clear();
    _latestResumeBlobs.clear();
    _lastSavedDownloadedBytes.clear();
    _lastDynamicDownloadLimitBps = null;
    _lastDynamicUploadLimitBps = null;
    _lastResumeSaveAt.clear();
    _webSeeds.clear();

    try {
      await _native.dispose();
    } catch (e) {
      _log.warning('Error disposing native torrent engine: $e');
    }
    _state = TorrentSessionLifecycleState.disposed;
    isAvailable.value = false;
    _disposeCompleter?.complete();
    _disposeCompleter = null;
  }

  // FIX P0-6: Enrich tracker-less magnets with default trackers so
  // metadata can resolve via trackers when DHT is unavailable (1.9.2 stub)
  // or behind NAT without bootstrap nodes.  See tracker_manager defaultTrackers.
  static String _enrichMagnetWithTrackersIfNeeded(String magnetUri) {
    if (!magnetUri.toLowerCase().startsWith('magnet:')) return magnetUri;
    final parsed = Uri.tryParse(magnetUri);
    final existingRaw = parsed?.queryParametersAll['tr'] ?? const <String>[];
    if (existingRaw.length >= 5) return magnetUri;
    final existingNorm =
        existingRaw.map((t) => t.trim().toLowerCase()).toSet();
    final buffer = StringBuffer(magnetUri);
    var added = 0;
    // Mix reliable UDP + HTTP/HTTPS trackers up to 8 total so magnets with
    // only 1-4 dead UDP trackers still resolve behind restrictive NATs.
    final allTrackers = TrackerManager.effectiveDefaultTrackers;
    final udpTrackers =
        allTrackers.where((t) => t.startsWith('udp://')).toList();
    final httpTrackers = allTrackers
        .where((t) => t.startsWith('http://') || t.startsWith('https://'))
        .toList();
    final interleaved = <String>[];
    final maxLen = udpTrackers.length > httpTrackers.length
        ? udpTrackers.length
        : httpTrackers.length;
    for (var i = 0; i < maxLen; i++) {
      if (i < httpTrackers.length) interleaved.add(httpTrackers[i]);
      if (i < udpTrackers.length) interleaved.add(udpTrackers[i]);
    }
    for (final tr in interleaved) {
      if (existingNorm.length + added >= 8) break;
      if (existingNorm.contains(tr.toLowerCase())) continue;
      buffer.write('&tr=${Uri.encodeComponent(tr)}');
      added++;
    }
    return buffer.toString();
  }

  // FIX-1.3: Lock TorrentService state mutations
  static int addMagnet(String magnetUri, String savePath,
      {List<int>? resumeData}) {
    if (!isInitialized) return -1;
    _startTrackingUpdates();
    // B4: a magnet already active in this session (same source URL or same
    // info-hash) must not gain a second native handle — concurrent re-adds
    // (handler + session-manager resume) would otherwise create duplicate
    // handles for the same info-hash + save dir.
    final existing = idForSource(magnetUri);
    if (existing != null && isTorrentAlive(existing)) {
      String? existingSavePath;
      try {
        existingSavePath = _native.getTorrentStatus(existing)?.savePath;
      } catch (_) {}
      String normalizePath(String path) =>
          path.replaceAll('\\', '/').toLowerCase();
      if (existingSavePath == null ||
          normalizePath(existingSavePath) == normalizePath(savePath)) {
        _log.fine(
            'addMagnet: source already active as torrent $existing — reusing handle.');
        return existing;
      }
      _log.warning(
          'addMagnet: torrent $existing already exists with a different save path; adding a separate handle.');
    } else if (existing != null) {
      // Stale mapping to a dead handle: drop the bookkeeping so the fresh add
      // registers cleanly. Resume data is keyed by source, not handle, and is
      // deliberately kept.
      _torrentSources.remove(existing);
      _activeTorrentIds.remove(existing);
      _latestStats.remove(existing);
      _latestProgress.remove(existing);
      _metadataProbeAt.remove(existing);
    }
    final enrichedUri = _enrichMagnetWithTrackersIfNeeded(magnetUri);
    try {
      final id =
          _native.addMagnet(enrichedUri, savePath, resumeData: resumeData);
      if (id >= 0) {
        _torrentLock.synchronized(() {
          _activeTorrentIds.add(id);
          _torrentSources[id] = magnetUri;
          if (resumeData != null && resumeData.isNotEmpty) {
            _latestResumeBlobs[id] = Uint8List.fromList(resumeData);
          }
        });
      }
      return id;
    } catch (e) {
      _log.warning('addMagnet failed: $e');
      return -1;
    }
  }

  static Future<int> addMagnetWithMetadataTimeout(
    String magnetUri,
    String savePath, {
    Duration timeout = const Duration(seconds: 300),
    void Function(String message)? onStatusUpdate,
    int maxRetries = 2,
    Duration retryDelay = const Duration(seconds: 10),
    List<int>? resumeData,
  }) async {
    final id = addMagnet(magnetUri, savePath, resumeData: resumeData);
    if (id < 0) return -1;

    int attempt = 0;
    while (attempt <= maxRetries) {
      attempt++;
      final stopwatch = Stopwatch()..start();
      final completer = Completer<int>();
      Timer? messageTimer;
      Timer? metadataProbeTimer;
      StreamSubscription? sub;

      void completeIfMetadataReady() {
        if (completer.isCompleted) return;
        try {
          // The native status flag can lag behind metadata_received_alert.
          // getFiles() is an authoritative native-side metadata check and
          // also covers the prebuilt Android bridge's status timing.
          if (_native.getFiles(id).isNotEmpty) {
            messageTimer?.cancel();
            metadataProbeTimer?.cancel();
            sub?.cancel();
            stopwatch.stop();
            completer.complete(id);
          }
        } catch (_) {
          // Metadata is still being resolved; the next probe will retry.
        }
      }

      messageTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        final elapsedSec = stopwatch.elapsed.inSeconds;
        final msg = 'Fetching metadata... (${elapsedSec}s elapsed)';
        onStatusUpdate?.call(msg);
        _log.fine('Magnet $id: $msg');
      });

      sub = torrentUpdates.listen((updateMap) {
        final info = updateMap[id];
        if (info != null && info.hasMetadata) {
          messageTimer?.cancel();
          metadataProbeTimer?.cancel();
          sub?.cancel();
          stopwatch.stop();
          if (!completer.isCompleted) completer.complete(id);
        }
      });
      // Poll the native file table as a fallback for status/alert races.
      metadataProbeTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        completeIfMetadataReady();
      });
      completeIfMetadataReady();

      try {
        return await completer.future.timeout(timeout);
      } on TimeoutException {
        messageTimer.cancel();
        metadataProbeTimer.cancel();
        sub.cancel();
        stopwatch.stop();
        _log.warning(
          'Magnet metadata fetch timed out (attempt $attempt/${maxRetries + 1}) for $magnetUri',
        );

        if (attempt <= maxRetries) {
          // FIX(H-8): Only add trackers if the native binary supports it.
          // Previous code called addTracker unconditionally, which is a no-op
          // on libtorrent_flutter 1.9.2, making the "retrying with trackers"
          // message misleading.
          if (trackersSupported) {
            onStatusUpdate?.call(
              'Retrying metadata fetch with additional default trackers (Attempt ${attempt + 1})...',
            );
            for (final tracker in TrackerManager.defaultTrackers) {
              addTracker(id, tracker);
            }
          } else {
            onStatusUpdate?.call(
              'Retrying metadata fetch (DHT/PEX only — tracker add not supported)...',
            );
          }
          await Future.delayed(retryDelay);
          continue;
        }

        // FIX(M6-b): Remove handle on timeout.
        // B20: deleteFiles must stay false — libtorrent may already have
        // re-attached to existing files for this info-hash, so deleting would
        // erase real partial data. The caller cleans up its own temp .torrent
        // artifact; on-disk payload belongs to the task.
        try {
          removeTorrent(id, deleteFiles: false);
        } catch (_) {}
        onStatusUpdate
            ?.call('Metadata fetch failed. Try adding trackers manually.');
        throw TimeoutException(
          'Magnet metadata fetch timed out after $maxRetries retries',
          timeout,
        );
      } catch (e) {
        messageTimer.cancel();
        metadataProbeTimer.cancel();
        sub.cancel();
        stopwatch.stop();
        // B20: same hazard as the timeout path above — never erase partial
        // payload because the metadata probe failed; drop the handle only.
        try {
          removeTorrent(id, deleteFiles: false);
        } catch (_) {}
        rethrow;
      }
    }
    return -1;
  }

  // FIX-1.3: Lock TorrentService state mutations
  static int addTorrentFile(
    String filePath,
    String savePath, {
    String? sourceKey,
    List<int>? resumeData,
  }) {
    if (!isInitialized) return -1;
    _startTrackingUpdates();
    try {
      final source = sourceKey ?? filePath;
      final id =
          _native.addTorrentFile(filePath, savePath, resumeData: resumeData);
      if (id >= 0) {
        _torrentLock.synchronized(() {
          _activeTorrentIds.add(id);
          _torrentSources[id] = source;
          if (resumeData != null && resumeData.isNotEmpty) {
            _latestResumeBlobs[id] = Uint8List.fromList(resumeData);
          }
        });
      }
      return id;
    } catch (e) {
      _log.warning('addTorrentFile failed: $e');
      return -1;
    }
  }

  // FIX-1.3: Lock TorrentService state mutations
  static void removeTorrent(
    int id, {
    bool deleteFiles = false,
    bool deleteResumeData = false,
  }) {
    if (!isInitialized) return;
    if (id >= 0) {
      _torrentLock.synchronized(() {
        try {
          if (isTorrentAlive(id)) {
            _native.removeTorrent(id, deleteFiles: deleteFiles);
          } else if (deleteFiles) {
            // FIX(H-11): When the native handle is dead, _native.removeTorrent
            // can't be called. TorrentUpdateInfo lacks savePath, so we cannot
            // delete files from here. Log a warning so callers know the
            // deletion was not performed.
            _log.warning(
              'deleteFiles=true but handle $id is dead; '
              'on-disk files must be cleaned up manually or by the caller',
            );
          }
          if (deleteResumeData) {
            unawaited(TorrentResumeStore.delete(id));
            final source = _torrentSources.remove(id);
            if (source != null) {
              unawaited(TorrentResumeStore.deleteResumeDataForSource(source));
            }
          } else {
            _torrentSources.remove(id);
          }
          final waiterEntry = _pauseConfirmWaiters.remove(id);
          if (waiterEntry != null && !waiterEntry.completer.isCompleted) {
            waiterEntry.completer.complete();
          }
          _latestProgress.remove(id);
          _latestStats.remove(id);
          _metadataProbeAt.remove(id);
          _latestResumeBlobs.remove(id);
          _activeTorrentIds.remove(id);
          _cachedPrioritiesSnapshot.remove(id);
        } catch (e) {
          _log.warning('removeTorrent failed for id $id: $e');
        }
      });
    }
  }

  static Future<void> _saveResumeDataAfterPause(int id) async {
    final lastSaved = _lastResumeSaveAt[id];
    if (lastSaved != null &&
        DateTime.now().difference(lastSaved) < const Duration(seconds: 3)) {
      return;
    }
    _lastResumeSaveAt[id] = DateTime.now();
    List<Map<String, dynamic>>? torrentFiles;
    try {
      final items = getFiles(id);
      if (items.isNotEmpty) {
        torrentFiles = items
            .map((f) => {
                  'name': f.name,
                  'length': f.size,
                  'lengthKnown': f.size > 0,
                  'size': f.size,
                  'priority': f.priority,
                  'selected': f.selected,
                  'downloadedBytes': f.safeDownloadedBytes,
                  'isComplete': f.size > 0 && f.safeDownloadedBytes >= f.size,
                })
            .toList();
      }
    } catch (e) {
      _log.warning('getFiles snapshot failed for id $id: $e');
    }

    try {
      final source = _torrentSources[id];
      if (source != null) {
        Uint8List? uint8;
        try {
          final resumeBytes = await _native.saveResumeData(id);
          if (resumeBytes != null && resumeBytes.isNotEmpty) {
            uint8 = Uint8List.fromList(resumeBytes);
          }
        } catch (_) {}

        final stats = _latestStats[id];
        await TorrentResumeStore.saveAndWait(
          torrentId: id,
          sourceUrl: source,
          fetchResumeData: () => uint8,
          files: torrentFiles,
          pieceBitfield: stats?.pieces,
          piecesTotal: stats?.piecesTotal,
          piecesDone: stats?.piecesHave,
          degradedFallback: uint8 == null || uint8.isEmpty,
          infoHash: stats?.infoHashV1,
        );
      }
    } catch (e) {
      _log.warning('saveResumeData failed for id $id: $e');
    }
  }

  /// Returns true if the native torrent handle is currently paused or stopped,
  /// checking both the live [_native.getTorrentStatus] (which reflects the real
  /// libtorrent state immediately) and the cached [_latestStats] label.
  static bool _isTorrentPausedOrStopped(int id) {
    try {
      final nativeStatus = _native.getTorrentStatus(id);
      if (nativeStatus != null && nativeStatus.isPaused) return true;
    } catch (_) {}
    final stats = _latestStats[id];
    if (stats != null) {
      final label = stats.stateLabel.toLowerCase();
      if (label.contains('paused') ||
          label.contains('stopped') ||
          label.contains('pausing')) {
        return true;
      }
    }
    return false;
  }

  static Future<void> pauseTorrent(int id) async {
    if (!isPluginAvailable || !isInitialized || !isTorrentAlive(id)) return;
    if (id >= 0) {
      // B5: restructured so the confirmation wait happens OUTSIDE
      // _torrentLock. The status producer adds ticks from inside the same
      // lock, so awaiting the stream inside it could only match events
      // buffered before the wait began — 5s timeouts ×3 attempts, spurious
      // force-stops, and every other locked op serialised behind it.
      var confirmed = false;
      for (var attempt = 1; attempt <= 3; attempt++) {
        // Registered BEFORE the native pause call so no tick can slip past
        // between the call and the wait.
        final waiter = Completer<void>();
        _pauseConfirmWaiters[id] =
            (completer: waiter, createdAt: DateTime.now());
        try {
          await _torrentLock.synchronized(() async {
            try {
              await _native.pauseTorrent(id, graceful: attempt < 3);
            } catch (e) {
              _log.fine(
                  'Pause attempt $attempt native call failed for $id: $e');
            }

            // Check immediately via native status before waiting on the
            // waiter at all.
            if (_isTorrentPausedOrStopped(id)) {
              confirmed = true;
            }
          });
          if (confirmed) break;

          try {
            await waiter.future.timeout(const Duration(seconds: 5));
            confirmed = true;
            break;
          } on TimeoutException {
            // One last chance: re-query native status after timeout.
            if (_isTorrentPausedOrStopped(id)) {
              confirmed = true;
              break;
            }
            _log.warning('Pause attempt $attempt/3 timed out for torrent $id');
          }
        } catch (e) {
          _log.fine('Pause verification check attempt $attempt caught: $e');
        } finally {
          final current = _pauseConfirmWaiters[id];
          if (current != null && identical(current.completer, waiter)) {
            _pauseConfirmWaiters.remove(id);
          }
        }
      }

      // Final force-pause + resume save, still under the lock as before.
      await _torrentLock.synchronized(() async {
        if (!confirmed) {
          _log.severe(
            'Force-stopping torrent $id after 3 failed pause attempts',
          );
          try {
            await _native.pauseTorrent(id, graceful: false);
          } catch (e) {
            _log.severe('Force-pause call failed for torrent $id: $e');
          }
        }

        await _saveResumeDataAfterPause(id);
      });
    }
  }

  // FIX-1.3: Lock TorrentService state mutations
  static Future<void> resumeTorrent(int id) async {
    if (!isInitialized || !isTorrentAlive(id)) return;
    if (id >= 0) {
      await _torrentLock.synchronized(() async {
        try {
          await _native.resumeTorrent(id);
        } catch (e) {
          _log.warning('resumeTorrent failed for id $id: $e');
        }
      });
    }
  }

  static bool loadResumeData(int id, List<int> data) {
    if (!isInitialized || id < 0) return false;
    final loaded = _native.loadResumeData(id, data);
    // B21: cache the blob only once the engine actually accepted it. Caching
    // before the native call made _saveResumeDataBeforePause trust a phantom
    // blob on libtorrent 1.9.2 (loadResumeData always returns false there)
    // and skip the degraded files/piece snapshot, so nothing restorable got
    // persisted at pause time.
    if (loaded) {
      _latestResumeBlobs[id] = Uint8List.fromList(data);
    }
    return loaded;
  }

  static bool isTorrentAlive(int id) {
    if (!isInitialized || id < 0) return false;
    try {
      final status = _native.getTorrentStatus(id);
      if (status != null) {
        _activeTorrentIds.add(id);
        return true;
      }
      if (!_activeTorrentIds.contains(id)) return false;
      final stats = _latestStats[id];
      if (stats != null) {
        final label = stats.stateLabel.toLowerCase();
        if (label.contains('paused') || label.contains('stopped')) {
          return true;
        }
      }
      return false;
    } catch (_) {
      // FIX(P2.6): The native handle threw — treat it as dead regardless of
      // stale stats. Previously a stale "paused"/"stopped" label could keep
      // the handle alive indefinitely after a native crash.
      _activeTorrentIds.remove(id);
      _latestProgress.remove(id);
      _latestStats.remove(id);
      _metadataProbeAt.remove(id);
      _torrentSources.remove(id);
      _cachedPrioritiesSnapshot.remove(id);
      return false;
    }
  }

  static void recheckTorrent(int id) {
    if (!isInitialized) return;
    if (id >= 0) {
      _native.recheckTorrent(id);
    }
  }

  static final Map<int, ({List<TorrentFileItem> files, DateTime fetched})>
      _filesCache = {};

  static String? sourceFor(int id) => _torrentSources[id];

  static List<int> getFilePriorities(int id) {
    final cached = _cachedPrioritiesSnapshot[id];
    if (cached != null && cached.isNotEmpty) return List<int>.from(cached);
    if (!isInitialized || id < 0) return const [];
    try {
      final nativePriorities = _native.getFilePriorities(id);
      if (nativePriorities.isNotEmpty) {
        _cachedPrioritiesSnapshot[id] = List.unmodifiable(nativePriorities);
        return List<int>.from(nativePriorities);
      }
    } catch (_) {}
    return const [];
  }

  static void setFilePriorities(int id, List<int> priorities) {
    if (!isInitialized || id < 0) return;
    _filesCache.remove(id);
    final fileCount = getFileCount(id);
    if (fileCount > 0 && priorities.length != fileCount) {
      _log.warning(
        'setFilePriorities length mismatch for torrent $id: expected $fileCount but got ${priorities.length}. Skipping.',
      );
      return;
    }

    final cached = _cachedPrioritiesSnapshot[id];
    if (cached != null && listEquals(cached, priorities)) {
      return;
    }

    _cachedPrioritiesSnapshot[id] = List.unmodifiable(priorities);
    _native.setFilePriorities(id, priorities);

    final source = _torrentSources[id];
    if (source != null && source.isNotEmpty) {
      unawaited(
        TorrentResumeStore.saveFilePrioritiesForSource(
          sourceUrl: source,
          filePriorities: List<int>.from(priorities),
          torrentId: id,
        ).catchError((_) => false),
      );
    }
  }

  static int getFileCount(int id) {
    if (!isInitialized || id < 0) return 0;
    try {
      return _native.getFiles(id).length;
    } catch (e) {
      _log.warning('getFileCount failed for id $id: $e');
      return 0;
    }
  }

  static List<TorrentFileItem> getFiles(int id) {
    if (!isInitialized || !isTorrentAlive(id)) return [];
    if (id >= 0) {
      try {
        final files = _native.getFiles(id);
        final progress = _native.getFileProgress(id);
        final priorities = _native.getFilePriorities(id);
        final speeds = _latestStats[id]?.fileSpeeds ?? const <double>[];

        return List.generate(files.length, (i) {
          final f = files[i];
          int resolvedDownloadedBytes;

          if (i < progress.length) {
            final rawBytes = progress[i];
            if (rawBytes >= 0) {
              // Only clamp against a real size. A zero size means the engine
              // could not report one, and clamping would erase real bytes.
              resolvedDownloadedBytes =
                  f.size > 0 ? rawBytes.clamp(0, f.size) : rawBytes;
            } else {
              resolvedDownloadedBytes = -1;
            }
          } else {
            resolvedDownloadedBytes = -1;
          }

          return TorrentFileItem(
            index: f.index,
            name: f.name,
            size: f.size,
            downloadedBytes: resolvedDownloadedBytes,
            downloadSpeed: (i < speeds.length && speeds[i] > 0) ? speeds[i] : 0.0,
            priority: (i < priorities.length) ? priorities[i] : 4,
            selected: (i < priorities.length) ? priorities[i] > 0 : true,
          );
        });
      } catch (e) {
        _log.warning('getFiles failed for id $id: $e');
      }
    }
    return [];
  }

  static NativeTorrentStatus? getTorrentStatus(int id) {
    if (!isInitialized || id < 0) return null;
    try {
      return _native.getTorrentStatus(id);
    } catch (e) {
      _log.warning('getTorrentStatus failed for id $id: $e');
      return null;
    }
  }

  static List<int> getFileProgress(int id) {
    if (!isInitialized || id < 0) return const [];
    try {
      return _native.getFileProgress(id);
    } catch (e) {
      _log.warning('getFileProgress failed for id $id: $e');
      return const [];
    }
  }

  static List<TorrentFileItem> getFilesCached(int id) {
    final cached = _filesCache[id];
    if (cached != null &&
        DateTime.now().difference(cached.fetched).inSeconds < 5) {
      return cached.files;
    }
    final fresh = getFiles(id);
    _filesCache[id] = (files: fresh, fetched: DateTime.now());
    return fresh;
  }

  static Stream<Map<int, TorrentUpdateInfo>> get torrentUpdates {
    if (_state == TorrentSessionLifecycleState.uninitialized ||
        _state == TorrentSessionLifecycleState.initializing) {
      return Stream.fromFuture(ready).asyncExpand((_) {
        _startTrackingUpdates();
        return _updateController?.stream ?? const Stream.empty();
      });
    }
    _startTrackingUpdates();
    return _updateController?.stream ?? const Stream.empty();
  }

  static Stream<TorrentAlertEvent> get alertUpdates => _alertController.stream;

  static List<TorrentAlertEvent> getRecentAlerts([int? torrentId]) => const [];

  static List<TrackerInfo> getTrackers(int torrentId) {
    if (!isInitialized || torrentId < 0) return [];
    return _native
        .getTrackers(torrentId)
        .map((t) => TrackerInfo(
              url: t.url,
              tier: t.tier,
              status: t.status,
              seeds: t.seeds,
              peers: t.peers,
              message: t.message,
            ))
        .toList();
  }

  static void addTracker(int torrentId, String trackerUrl, {int tier = 0}) {
    if (!isInitialized || torrentId < 0) return;
    final lower = trackerUrl.trim().toLowerCase();
    if (!lower.startsWith('http://') &&
        !lower.startsWith('https://') &&
        !lower.startsWith('udp://')) {
      _log.warning(
        'addTracker skipped: invalid scheme for "$trackerUrl"',
      );
      return;
    }
    _native.addTracker(torrentId, trackerUrl, tier: tier);
  }

  static void removeTracker(int torrentId, String trackerUrl) {
    if (!isInitialized || torrentId < 0) return;
    _native.removeTracker(torrentId, trackerUrl);
  }

  static void announceNow(int torrentId) {
    if (!isInitialized || torrentId < 0) return;
    _native.announceNow(torrentId);
  }

  static Future<String?> createTorrent({
    required String sourcePath,
    required String outputPath,
    required List<String> trackers,
    String comment = '',
    int pieceSize = 0,
    bool isPrivate = false,
    List<String> webSeeds = const [],
    String sourceTag = '',
  }) async {
    if (!isInitialized) return null;
    return _native.createTorrent(
      sourcePath: sourcePath,
      outputPath: outputPath,
      trackers: trackers,
      comment: comment,
      pieceSize: pieceSize,
      isPrivate: isPrivate,
      webSeeds: webSeeds,
      sourceTag: sourceTag,
    );
  }

  static Future<bool> loadIpFilter(String filePath) async {
    if (!isInitialized) return false;
    final file = File(filePath);
    if (!await file.exists()) return false;
    return _native.loadIpFilter(filePath);
  }

  static Future<bool> downloadAndApplyBlocklist(String url) async {
    final tempDir = await getTemporaryDirectory();
    final tempPath = p.join(tempDir.path, 'blocklist.p2p');
    try {
      final dio = Dio();
      await dio.download(url, tempPath);
      return await loadIpFilter(tempPath);
    } catch (e) {
      _log.warning('downloadAndApplyBlocklist failed: $e');
      return false;
    } finally {
      // FIX P1-17: Always delete temp blocklist file.
      try {
        final f = File(tempPath);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  static void enableSequentialDownload(int torrentId, bool enabled) {
    if (!isInitialized || torrentId < 0) return;
    if (sequentialDownloadSupported) {
      _native.setSequentialDownload(torrentId, enabled);
    } else {
      _log.fine('Sequential download not supported by native engine; ignored');
    }
  }

  static void setPieceDeadline(int torrentId, int pieceIndex, int deadlineMs) {
    if (!isInitialized || torrentId < 0) return;
    _native.setPieceDeadline(torrentId, pieceIndex, deadlineMs);
  }

  static void enableSuperSeeding(int torrentId, bool enabled) {
    if (!isInitialized || torrentId < 0) return;
    _native.setSuperSeeding(torrentId, enabled);
  }

  /// Reads per-file download progress for [torrentId].
  ///
  /// The engine's own per-file byte counter (`lt_get_file_progress`) is the only
  /// exact measure of how much of each file has been downloaded, so it is used
  /// whenever it is available. **On-disk file length is not a substitute:**
  /// libtorrent allocates every file to its full length the moment a torrent is
  /// added — sparsely by default, fully under `storage_mode_allocate` — and
  /// `File.length()` reports the full logical size in both cases. Treating it as
  /// a byte count made a torrent added seconds ago read as ~100% complete.
  ///
  /// When the engine cannot report per-file bytes, disk is used only to tell an
  /// absent file (genuinely 0 bytes) from a present one, and the present one is
  /// reported as unknown — `downloadedBytes: 0` with [TorrentFileProgress
  /// .isEstimated] set — rather than having its allocated length passed off as
  /// downloaded data.
  ///
  /// [knownSizes] maps a file index to a length the caller already trusts
  /// (parsed from the torrent metadata). It is used whenever the engine reports
  /// a size of `0`, which means "unknown" rather than "empty" — without it a
  /// bridge that cannot report sizes would report every file as 100% complete.
  static Future<List<TorrentFileProgress>> getAccurateFileProgress(
    int torrentId,
    String savePath, {
    Map<int, int>? knownSizes,
  }) async {
    if (!isInitialized || torrentId < 0) return [];
    try {
      final nativeFiles = _native.getFiles(torrentId);
      if (nativeFiles.isEmpty) return [];

      // A bridge that does not match these FFI bindings returns noise from every
      // status/progress call, so do not ask it for byte counts at all.
      List<int> engineBytes = const [];
      if (bridgeCompatible) {
        try {
          engineBytes = _native.getFileProgress(torrentId);
        } catch (e) {
          _log.fine('getFileProgress unavailable for torrent $torrentId: $e');
        }
      }
      final bool engineBytesUsable = engineBytes.length == nativeFiles.length;

      final progress = <TorrentFileProgress>[];
      for (var i = 0; i < nativeFiles.length; i++) {
        final native = nativeFiles[i];
        final resolvedSize = native.size > 0
            ? native.size
            : ((knownSizes?[i] ?? 0) > 0 ? knownSizes![i]! : 0);
        final relPath = native.path.isNotEmpty ? native.path : native.name;
        final file = File(p.join(savePath, relPath));
        final exists = await file.exists();

        int downloaded;
        bool estimated;
        if (engineBytesUsable && engineBytes[i] >= 0) {
          downloaded = engineBytes[i];
          estimated = false;
        } else if (!exists) {
          // Nothing allocated yet: this zero is a measurement, not a guess.
          downloaded = 0;
          estimated = false;
        } else {
          downloaded = 0;
          estimated = true;
        }

        final resolved =
            resolvedSize > 0 ? downloaded.clamp(0, resolvedSize) : downloaded;
        progress.add(TorrentFileProgress(
          index: i,
          name: native.name,
          size: resolvedSize,
          downloadedBytes: resolved,
          // With no resolved size there is nothing to measure against, so the
          // file is reported as 0% and incomplete rather than falsely done.
          progress: resolvedSize > 0
              ? (resolved / resolvedSize).clamp(0.0, 1.0)
              : 0.0,
          exists: exists,
          // Completeness must come from a real byte count; an unknown file is
          // never complete.
          isComplete:
              !estimated && resolvedSize > 0 && resolved >= resolvedSize,
          isEstimated: estimated,
        ));
      }
      return progress;
    } catch (e) {
      _log.warning('getAccurateFileProgress failed for torrent $torrentId: $e');
      return [];
    }
  }

  static bool shouldStopSeeding({
    required double progress,
    required int uploadedBytes,
    required int downloadedBytes,
    required double shareRatioLimit,
    required int maxSeedingMinutes,
    DateTime? completedAt,
    Duration? seedingDuration,
    double? customRatioLimit,
    int? customMaxTimeMinutes,
  }) {
    if (progress < 0.999) return false;
    final ratioLimit = customRatioLimit ?? shareRatioLimit;
    if (ratioLimit > 0 && downloadedBytes > 0) {
      final ratio = uploadedBytes / downloadedBytes;
      if (ratio >= ratioLimit) return true;
    }

    final maxMinutes = customMaxTimeMinutes ?? maxSeedingMinutes;
    if (maxMinutes > 0) {
      final duration = seedingDuration ??
          (completedAt != null
              ? DateTime.now().difference(completedAt)
              : Duration.zero);
      if (duration.inMinutes >= maxMinutes) return true;
    }

    return false;
  }

  static final Map<int, Set<String>> _webSeeds = {};

  static void addWebSeed(int torrentId, String url) {
    if (url.trim().isEmpty) return;
    _webSeeds.putIfAbsent(torrentId, () => {}).add(url.trim());
    try {
      _native.addWebSeed(torrentId, url.trim());
    } catch (_) {}
  }

  static void removeWebSeed(int torrentId, String url) {
    _webSeeds[torrentId]?.remove(url.trim());
    try {
      _native.removeWebSeed(torrentId, url.trim());
    } catch (_) {}
  }

  static List<String> getWebSeeds(int torrentId) {
    return _webSeeds[torrentId]?.toList() ?? const [];
  }

  /// Updates the tracked source URL for an active [torrentId], merging any
  /// newly supplied trackers/web-seeds without removing or resetting progress.
  static void updateTorrentSource(int torrentId, String newSourceUrl) {
    final cleanUrl = newSourceUrl.trim();
    if (cleanUrl.isEmpty || torrentId < 0) return;

    _torrentSources[torrentId] = cleanUrl;
    TorrentResumeStore.registerSource(torrentId, cleanUrl);
    if (!isInitialized) return;

    final newTrackers = <String>{};
    final newWebSeeds = <String>{};

    if (cleanUrl.toLowerCase().startsWith('magnet:')) {
      final parsed = parseMagnetUrl(cleanUrl);
      final hash = parsed['infoHashV1'] ?? parsed['infoHash'] ?? '';
      if (hash.isNotEmpty) {
        unawaited(TorrentResumeStore.registerInfoHash(cleanUrl, hash));
      }
      final uri = Uri.tryParse(cleanUrl);
      if (uri != null) {
        for (final tr in uri.queryParametersAll['tr'] ?? const <String>[]) {
          final t = tr.trim();
          if (t.isNotEmpty) newTrackers.add(t);
        }
        for (final ws in uri.queryParametersAll['ws'] ?? const <String>[]) {
          final w = ws.trim();
          if (w.isNotEmpty) newWebSeeds.add(w);
        }
      }
    } else {
      final file = File(cleanUrl);
      if (file.existsSync() && file.lengthSync() < 4 * 1024 * 1024) {
        try {
          final bytes = file.readAsBytesSync();
          final meta = BencodeDecoder.parseTorrentBytes(bytes);
          final hash =
              meta?['infoHashV1'] as String? ?? meta?['infoHash'] as String?;
          if (hash != null && hash.isNotEmpty) {
            unawaited(TorrentResumeStore.registerInfoHash(cleanUrl, hash));
          }
          final decoded = BencodeDecoder(bytes).decode();
          final normalized = BencodeDecoder.toNormalTypes(decoded);
          if (normalized is Map) {
            final announce = normalized['announce'];
            if (announce is String && announce.trim().isNotEmpty) {
              newTrackers.add(announce.trim());
            }
            final announceList = normalized['announce-list'];
            if (announceList is List) {
              for (final tier in announceList) {
                if (tier is List) {
                  for (final tr in tier) {
                    final s = tr?.toString().trim() ?? '';
                    if (s.isNotEmpty) newTrackers.add(s);
                  }
                }
              }
            }
            final urlList = normalized['url-list'];
            if (urlList is String && urlList.trim().isNotEmpty) {
              newWebSeeds.add(urlList.trim());
            } else if (urlList is List) {
              for (final ws in urlList) {
                final s = ws?.toString().trim() ?? '';
                if (s.isNotEmpty) newWebSeeds.add(s);
              }
            }
          }
        } catch (_) {}
      }
    }

    if (newTrackers.isNotEmpty) {
      final existing = getTrackers(torrentId).map((t) => t.url.trim()).toSet();
      for (final tr in newTrackers) {
        if (!existing.contains(tr)) {
          addTracker(torrentId, tr, tier: 0);
        }
      }
    }

    if (newWebSeeds.isNotEmpty) {
      final existing = getWebSeeds(torrentId).map((w) => w.trim()).toSet();
      for (final ws in newWebSeeds) {
        if (!existing.contains(ws)) {
          addWebSeed(torrentId, ws);
        }
      }
    }

    if (isTorrentAlive(torrentId)) {
      announceNow(torrentId);
    }
  }

  static Future<void> setProxy({
    required String host,
    required int port,
    required ProxyType type,
    String? username,
    String? password,
  }) async {
    try {
      await _native.setProxy(
        host: host,
        port: port,
        type: type.index,
        username: username,
        password: password,
      );
    } catch (_) {}
  }

  static Future<void> setSslCertificate({
    required String certPath,
    required String privateKeyPath,
    String? dhParamsPath,
  }) async {
    try {
      await _native.setSslCertificate(
        certPath: certPath,
        privateKeyPath: privateKeyPath,
        dhParamsPath: dhParamsPath,
      );
    } catch (_) {}
  }

  static void reconfigureSession() =>
      _configureSessionFromSettings(preserveDynamicLimits: true);

  /// Global torrent seeding master switch, driven by the user setting.
  /// When disabled, completed torrents are not promoted to the seeding cycle
  /// state and the seeding manager stops any in-progress uploads.
  static bool get seedingEnabled {
    try {
      return SettingsProvider.instance.globalTorrentSeeding;
    } catch (_) {
      return true;
    }
  }

  static void boostMagnetDiscovery(int torrentId) {
    if (!isInitialized || torrentId < 0) return;
    try {
      final existingUrls = _native
          .getTrackers(torrentId)
          .map((t) => t.url.trim().toLowerCase())
          .toSet();
      var added = 0;
      for (final tr in TrackerManager.effectiveDefaultTrackers) {
        if (added >= 6) break;
        if (!existingUrls.contains(tr.toLowerCase())) {
          _native.addTracker(torrentId, tr, tier: 1);
          added++;
        }
      }
      _native.announceNow(torrentId);
    } catch (e, st) {
      _log.warning('boostMagnetDiscovery failed for $torrentId: $e', e, st);
    }
  }

  /// Computes non-overlapping leading and trailing piece indices (first/last
  /// [edgePercent] of pieces, clamped to 1..[maxEdgePieces] per edge) for fast
  /// video/archive header & footer preview.
  static ({List<int> leading, List<int> trailing}) computeEdgePieceIndices(
    int totalPieces, {
    double edgePercent = 0.02,
    int maxEdgePieces = 8,
  }) {
    if (totalPieces <= 0) {
      return (leading: const <int>[], trailing: const <int>[]);
    }
    if (totalPieces == 1) {
      return (leading: const <int>[0], trailing: const <int>[]);
    }
    final edgeCount = (totalPieces * edgePercent)
        .ceil()
        .clamp(1, maxEdgePieces);
    final leadingCount = edgeCount.clamp(1, totalPieces);
    final leading = List<int>.generate(leadingCount, (i) => i);
    final trailingStart = (totalPieces - edgeCount).clamp(leadingCount, totalPieces);
    final trailing = [
      for (var i = trailingStart; i < totalPieces; i++) i,
    ];
    return (leading: leading, trailing: trailing);
  }

  /// Prioritizes the first and last pieces of [torrentId] via piece deadlines
  /// so media headers (MP4 moov / MKV cues) and archive central directories
  /// finish first. Returns the number of piece deadlines scheduled.
  static int prioritizeFirstAndLastPieces(
    int torrentId, {
    required int totalPieces,
    double edgePercent = 0.02,
    int maxEdgePieces = 8,
  }) {
    if (torrentId < 0 || totalPieces <= 0) return 0;
    final edges = computeEdgePieceIndices(
      totalPieces,
      edgePercent: edgePercent,
      maxEdgePieces: maxEdgePieces,
    );
    var scheduled = 0;
    for (var i = 0; i < edges.leading.length; i++) {
      _native.setPieceDeadline(torrentId, edges.leading[i], 100 + i * 50);
      scheduled++;
    }
    for (var i = 0; i < edges.trailing.length; i++) {
      _native.setPieceDeadline(torrentId, edges.trailing[i], 200 + i * 50);
      scheduled++;
    }
    return scheduled;
  }

  static void autoEnableSequentialForVideo(int torrentId) {
    if (!isInitialized || torrentId < 0) return;
    try {
      final nativeFiles = _native.getFiles(torrentId);
      final hasVideo = nativeFiles.any((f) {
        final lower = f.name.toLowerCase();
        return f.size > 50 * 1024 * 1024 &&
            (lower.endsWith('.mp4') ||
                lower.endsWith('.mkv') ||
                lower.endsWith('.avi') ||
                lower.endsWith('.webm') ||
                lower.endsWith('.mov') ||
                lower.endsWith('.m4v') ||
                lower.endsWith('.ts'));
      });
      final hasArchive = nativeFiles.any((f) {
        final lower = f.name.toLowerCase();
        return lower.endsWith('.zip') ||
            lower.endsWith('.rar') ||
            lower.endsWith('.7z');
      });
      if (hasVideo || hasArchive) {
        if (hasVideo && sequentialDownloadSupported) {
          enableSequentialDownload(torrentId, true);
        }
        final totalPieces = _latestStats[torrentId]?.piecesTotal ?? 0;
        if (totalPieces > 0) {
          prioritizeFirstAndLastPieces(torrentId, totalPieces: totalPieces);
        }
      }
    } catch (_) {}
  }

  static Future<void> autoSaveResumeData() async {
    if (!isPluginAvailable || _activeTorrentIds.isEmpty) return;
    final idsSnapshot = List<int>.from(_activeTorrentIds);
    for (final id in idsSnapshot) {
      try {
        final data = await _native.saveResumeData(id);
        if (data != null && data.isNotEmpty) {
          final uint8 = Uint8List.fromList(data);
          if (TorrentResumeStore.validateResumeData(uint8)) {
            final source = _torrentSources[id];
            if (source != null) {
              await TorrentResumeStore.saveAndWait(
                torrentId: id,
                sourceUrl: source,
                fetchResumeData: () => uint8,
              );
            }
          }
        }
      } catch (e) {
        _log.fine('Auto-save resume data skipped for $id: $e');
      }
    }
  }

  // FIX: [Audit] Expose getPieceProgress from native status for multi-file ratio estimation
  static Future<Map<String, dynamic>?> getPieceProgress(int torrentId) async {
    final st = _native.getTorrentStatus(torrentId);
    if (st == null) return null;
    return {
      'piecesHave': st.piecesDone,
      'piecesTotal': st.numPieces,
      'pieces': st.pieces,
    };
  }

  // FIX: [Audit] Expose getPeers from native bridge
  static Future<List<PeerConnectionQuality>> getPeers(int torrentId) async {
    if (!isInitialized) return const [];
    try {
      return await _native.getPeers(torrentId);
    } catch (_) {
      return const [];
    }
  }

  static void setSequentialDownload(int torrentId, bool enabled) =>
      enableSequentialDownload(torrentId, enabled);

  static void prioritizeFile(int torrentId, int fileIndex, {int priority = 7}) {
    if (!isInitialized || torrentId < 0) return;
    try {
      var cached = _cachedPrioritiesSnapshot[torrentId];
      if (cached == null || cached.isEmpty) {
        cached = _native.getFilePriorities(torrentId);
      }
      final current = List<int>.from(cached);
      if (fileIndex >= 0 && fileIndex < current.length) {
        current[fileIndex] = priority;
        setFilePriorities(torrentId, current);
      }
    } catch (_) {}
  }
}

class TorrentServiceImpl implements ITorrentService {
  @override
  bool get isSupported => TorrentService.isSupported;
  @override
  bool get isInitialized => TorrentService.isInitialized;
  @override
  Future<void> get ready => TorrentService.ready;
  @override
  ValueNotifier<bool> get isAvailable => TorrentService.isAvailable;
  @override
  Set<int> get activeTorrentIds => TorrentService.activeTorrentIds;
  @override
  double progressFor(int id) => TorrentService.progressFor(id);
  @override
  Uint8List? fetchResumeBytes(int id) => TorrentService.fetchResumeBytes(id);
  @override
  Uint8List? resumeBlobFor(int id) => TorrentService.resumeBlobFor(id);
  @override
  bool get fileProgressSupported => TorrentService.fileProgressSupported;
  @override
  bool get filePrioritiesSupported => TorrentService.filePrioritiesSupported;
  @override
  bool get resumeDataSupported => TorrentService.resumeDataSupported;
  @override
  bool get forceRecheckSupported => TorrentService.forceRecheckSupported;
  @override
  bool get trackersSupported => TorrentService.trackersSupported;
  @override
  bool get createTorrentSupported => TorrentService.createTorrentSupported;
  @override
  bool get ipFilterSupported => TorrentService.ipFilterSupported;
  @override
  bool get sequentialDownloadSupported =>
      TorrentService.sequentialDownloadSupported;
  @override
  bool get superSeedingSupported => TorrentService.superSeedingSupported;
  @override
  bool get pieceDeadlineSupported => TorrentService.pieceDeadlineSupported;
  @override
  bool get sequentialDownloadEnabled =>
      TorrentService.sequentialDownloadEnabled;
  @override
  bool get seedingEnabled => TorrentService.seedingEnabled;
  @override
  double get shareRatioLimit => TorrentService.shareRatioLimit;
  @override
  int get maxSeedingTimeMinutes => TorrentService.maxSeedingTimeMinutes;

  @override
  Future<bool> hasResumeData(String source) =>
      TorrentService.hasResumeData(source);
  @override
  Future<void> init() => TorrentService.init();
  @override
  Future<void> saveResumeData(int torrentId) =>
      TorrentService.saveResumeData(torrentId);
  @override
  Future<void> saveAllResumeData() => TorrentService.saveAllResumeData();
  @override
  Future<void> dispose() => TorrentService.dispose();

  @override
  int addMagnet(String magnetUri, String savePath, {List<int>? resumeData}) =>
      TorrentService.addMagnet(magnetUri, savePath, resumeData: resumeData);
  @override
  Future<int> addMagnetWithMetadataTimeout(
    String magnetUri,
    String savePath, {
    Duration timeout = const Duration(seconds: 300),
    void Function(String message)? onStatusUpdate,
    int maxRetries = 2,
    Duration retryDelay = const Duration(seconds: 10),
    List<int>? resumeData,
  }) =>
      TorrentService.addMagnetWithMetadataTimeout(
        magnetUri,
        savePath,
        timeout: timeout,
        onStatusUpdate: onStatusUpdate,
        maxRetries: maxRetries,
        retryDelay: retryDelay,
        resumeData: resumeData,
      );

  @override
  int addTorrentFile(String filePath, String savePath,
          {String? sourceKey, List<int>? resumeData}) =>
      TorrentService.addTorrentFile(filePath, savePath,
          sourceKey: sourceKey, resumeData: resumeData);

  @override
  void removeTorrent(int id,
          {bool deleteFiles = false, bool deleteResumeData = false}) =>
      TorrentService.removeTorrent(id,
          deleteFiles: deleteFiles, deleteResumeData: deleteResumeData);
  @override
  Future<void> pauseTorrent(int id) => TorrentService.pauseTorrent(id);
  @override
  Future<void> forceStopTorrent(int id) => TorrentService.forceStopTorrent(id);
  @override
  Future<void> resumeTorrent(int id) => TorrentService.resumeTorrent(id);
  @override
  bool loadResumeData(int id, List<int> data) =>
      TorrentService.loadResumeData(id, data);
  @override
  bool isTorrentAlive(int id) => TorrentService.isTorrentAlive(id);
  @override
  void recheckTorrent(int id) => TorrentService.recheckTorrent(id);
  @override
  void setFilePriorities(int id, List<int> priorities) =>
      TorrentService.setFilePriorities(id, priorities);
  @override
  int getFileCount(int id) => TorrentService.getFileCount(id);
  @override
  void setUploadLimit(int bps) => TorrentService.setUploadLimit(bps);
  @override
  void setDownloadLimit(int bps) => TorrentService.setDownloadLimit(bps);
  @override
  List<TorrentFileItem> getFiles(int id) => TorrentService.getFiles(id);
  @override
  Stream<Map<int, TorrentUpdateInfo>> get torrentUpdates =>
      TorrentService.torrentUpdates;
  @override
  Map<int, TorrentUpdateInfo> get latestStats => TorrentService.latestStats;
  @override
  int? idForSource(String source) => TorrentService.idForSource(source);
  @override
  Map<String, dynamic>? getTorrentSnapshot(int id) => null;
  @override

  /// Native core version bundled by libtorrent_dart (libtorrent 2.0.11).
  @override
  String get nativeVersion => TorrentService._native.isInitialized
      ? TorrentService._native.libraryVersion
      : '2.0.11';
  @override
  void configureSession([TorrentSessionSettings? settings]) =>
      TorrentService.configureSession(settings);
  @override
  void reconfigureSession() => TorrentService.reconfigureSession();
  @override
  void autoEnableSequentialForVideo(int torrentId) =>
      TorrentService.autoEnableSequentialForVideo(torrentId);
  @override
  Future<void> autoSaveResumeData() => TorrentService.autoSaveResumeData();

  @override
  List<TrackerInfo> getTrackers(int torrentId) =>
      TorrentService.getTrackers(torrentId);
  @override
  void addTracker(int torrentId, String trackerUrl, {int tier = 0}) =>
      TorrentService.addTracker(torrentId, trackerUrl, tier: tier);
  @override
  void removeTracker(int torrentId, String trackerUrl) =>
      TorrentService.removeTracker(torrentId, trackerUrl);
  @override
  void announceNow(int torrentId) => TorrentService.announceNow(torrentId);
  @override
  void boostMagnetDiscovery(int torrentId) =>
      TorrentService.boostMagnetDiscovery(torrentId);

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
  }) =>
      TorrentService.createTorrent(
        sourcePath: sourcePath,
        outputPath: outputPath,
        trackers: trackers,
        comment: comment,
        pieceSize: pieceSize,
        isPrivate: isPrivate,
      );

  @override
  Future<bool> loadIpFilter(String filePath) =>
      TorrentService.loadIpFilter(filePath);
  @override
  Future<bool> downloadAndApplyBlocklist(String url) =>
      TorrentService.downloadAndApplyBlocklist(url);

  @override
  void enableSequentialDownload(int torrentId, bool enabled) =>
      TorrentService.enableSequentialDownload(torrentId, enabled);
  @override
  void setSequentialDownload(int torrentId, bool enabled) =>
      TorrentService.enableSequentialDownload(torrentId, enabled);
  @override
  void prioritizeFile(int torrentId, int fileIndex, {int priority = 7}) =>
      TorrentService.prioritizeFile(torrentId, fileIndex, priority: priority);
  @override
  void setPieceDeadline(int torrentId, int pieceIndex, int deadlineMs) =>
      TorrentService.setPieceDeadline(torrentId, pieceIndex, deadlineMs);
  @override
  void enableSuperSeeding(int torrentId, bool enabled) =>
      TorrentService.enableSuperSeeding(torrentId, enabled);

  @override
  Stream<TorrentAlertEvent> get alertUpdates => TorrentService.alertUpdates;
  @override
  List<TorrentAlertEvent> getRecentAlerts([int? torrentId]) => const [];

  @override
  Future<List<TorrentFileProgress>> getAccurateFileProgress(
    int torrentId,
    String savePath, {
    Map<int, int>? knownSizes,
  }) =>
      TorrentService.getAccurateFileProgress(torrentId, savePath,
          knownSizes: knownSizes);

  @override
  Future<Map<String, dynamic>?> getPieceProgress(int torrentId) =>
      TorrentService.getPieceProgress(torrentId);

  @override
  Future<List<PeerConnectionQuality>> getPeers(int torrentId) =>
      TorrentService.getPeers(torrentId);

  @override
  Future<void> setProxy({
    required String host,
    required int port,
    required ProxyType type,
    String? username,
    String? password,
  }) =>
      TorrentService.setProxy(
        host: host,
        port: port,
        type: type,
        username: username,
        password: password,
      );

  @override
  Future<void> setSslCertificate({
    required String certPath,
    required String privateKeyPath,
    String? dhParamsPath,
  }) =>
      TorrentService.setSslCertificate(
        certPath: certPath,
        privateKeyPath: privateKeyPath,
        dhParamsPath: dhParamsPath,
      );

  @override
  void addWebSeed(int torrentId, String url) =>
      TorrentService.addWebSeed(torrentId, url);
  @override
  void removeWebSeed(int torrentId, String url) =>
      TorrentService.removeWebSeed(torrentId, url);
  @override
  List<String> getWebSeeds(int torrentId) =>
      TorrentService.getWebSeeds(torrentId);
  @override
  void updateTorrentSource(int torrentId, String newSourceUrl) =>
      TorrentService.updateTorrentSource(torrentId, newSourceUrl);

  @override
  bool shouldStopSeeding({
    required double progress,
    required int uploadedBytes,
    int? totalBytes,
    int? downloadedBytes,
    Duration? seedingDuration,
    double? shareRatioLimit,
    double? customRatioLimit,
    int? maxSeedingMinutes,
    int? customMaxTimeMinutes,
    DateTime? completedAt,
  }) =>
      TorrentService.shouldStopSeeding(
        progress: progress,
        uploadedBytes: uploadedBytes,
        // FIX(H-14): Never substitute a fake denominator — use totalBytes
        // as the canonical fallback (totalDownloaded for ratio calc) rather
        // than 1, which would cause ratio = uploadedBytes / 1 = huge.
        downloadedBytes: downloadedBytes ?? totalBytes ?? 0,
        shareRatioLimit: shareRatioLimit ?? 2.0,
        maxSeedingMinutes: maxSeedingMinutes ?? 0,
        completedAt: completedAt,
        seedingDuration: seedingDuration,
        customRatioLimit: customRatioLimit,
        customMaxTimeMinutes: customMaxTimeMinutes,
      );
}

class TorrentServiceStub implements ITorrentService {
  @override
  bool get isSupported => false;
  @override
  bool get isInitialized => false;
  @override
  Future<void> get ready => Future.value();
  @override
  final ValueNotifier<bool> isAvailable = ValueNotifier(false);
  @override
  Set<int> get activeTorrentIds => const <int>{};
  @override
  double progressFor(int id) => 0.0;
  @override
  Uint8List? fetchResumeBytes(int id) => null;
  @override
  Uint8List? resumeBlobFor(int id) => null;
  @override
  bool get fileProgressSupported => false;
  @override
  bool get filePrioritiesSupported => false;
  @override
  bool get resumeDataSupported => false;
  @override
  bool get forceRecheckSupported => false;
  @override
  bool get trackersSupported => false;
  @override
  bool get createTorrentSupported => false;
  @override
  bool get ipFilterSupported => false;
  @override
  bool get sequentialDownloadSupported => false;
  @override
  bool get superSeedingSupported => false;
  @override
  bool get pieceDeadlineSupported => false;
  @override
  bool get sequentialDownloadEnabled => false;
  @override
  bool get seedingEnabled => true;
  @override
  double get shareRatioLimit => 2.0;
  @override
  int get maxSeedingTimeMinutes => 0;

  @override
  Future<bool> hasResumeData(String source) async => false;
  @override
  Future<void> init() async {}
  @override
  Future<void> saveResumeData(int torrentId) async {}
  @override
  Future<void> saveAllResumeData() async {}
  @override
  Future<void> dispose() async {}

  @override
  int addMagnet(String magnetUri, String savePath, {List<int>? resumeData}) =>
      -1;
  @override
  Future<int> addMagnetWithMetadataTimeout(
    String magnetUri,
    String savePath, {
    Duration timeout = const Duration(seconds: 300),
    void Function(String message)? onStatusUpdate,
    int maxRetries = 2,
    Duration retryDelay = const Duration(seconds: 10),
    List<int>? resumeData,
  }) async =>
      -1;
  @override
  int addTorrentFile(String filePath, String savePath,
          {String? sourceKey, List<int>? resumeData}) =>
      -1;

  @override
  void removeTorrent(int id,
      {bool deleteFiles = false, bool deleteResumeData = false}) {}
  @override
  Future<void> pauseTorrent(int id) async {}
  @override
  Future<void> forceStopTorrent(int id) async {}
  @override
  Future<void> resumeTorrent(int id) async {}
  @override
  bool loadResumeData(int id, List<int> data) => false;
  @override
  bool isTorrentAlive(int id) => false;
  @override
  void recheckTorrent(int id) {}
  @override
  void setFilePriorities(int id, List<int> priorities) {}
  @override
  int getFileCount(int id) => 0;
  @override
  void setUploadLimit(int bps) {}
  @override
  void setDownloadLimit(int bps) {}
  @override
  List<TorrentFileItem> getFiles(int id) => [];
  @override
  Stream<Map<int, TorrentUpdateInfo>> get torrentUpdates =>
      const Stream.empty();
  @override
  Map<int, TorrentUpdateInfo> get latestStats => const {};
  @override
  int? idForSource(String source) => null;
  @override
  Map<String, dynamic>? getTorrentSnapshot(int id) => null;
  @override
  String get nativeVersion => 'stub';
  @override
  void configureSession([TorrentSessionSettings? settings]) {}
  @override
  void reconfigureSession() {}
  @override
  void autoEnableSequentialForVideo(int torrentId) {}
  @override
  Future<void> autoSaveResumeData() async {}

  @override
  List<TrackerInfo> getTrackers(int torrentId) => [];
  @override
  void addTracker(int torrentId, String trackerUrl, {int tier = 0}) {}
  @override
  void removeTracker(int torrentId, String trackerUrl) {}
  @override
  void announceNow(int torrentId) {}
  @override
  void boostMagnetDiscovery(int torrentId) {}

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
  }) async =>
      null;

  @override
  Future<bool> loadIpFilter(String filePath) async => false;
  @override
  Future<bool> downloadAndApplyBlocklist(String url) async => false;

  @override
  void enableSequentialDownload(int torrentId, bool enabled) {}
  @override
  void setSequentialDownload(int torrentId, bool enabled) {}
  @override
  void prioritizeFile(int torrentId, int fileIndex, {int priority = 7}) {}
  @override
  void setPieceDeadline(int torrentId, int pieceIndex, int deadlineMs) {}
  @override
  void enableSuperSeeding(int torrentId, bool enabled) {}

  @override
  Stream<TorrentAlertEvent> get alertUpdates => const Stream.empty();
  @override
  List<TorrentAlertEvent> getRecentAlerts([int? torrentId]) => const [];

  @override
  Future<List<TorrentFileProgress>> getAccurateFileProgress(
    int torrentId,
    String savePath, {
    Map<int, int>? knownSizes,
  }) async =>
      [];

  @override
  Future<Map<String, dynamic>?> getPieceProgress(int torrentId) async => null;

  @override
  Future<List<PeerConnectionQuality>> getPeers(int torrentId) async => const [];

  @override
  Future<void> setProxy({
    required String host,
    required int port,
    required ProxyType type,
    String? username,
    String? password,
  }) async {}

  @override
  Future<void> setSslCertificate({
    required String certPath,
    required String privateKeyPath,
    String? dhParamsPath,
  }) async {}

  @override
  void addWebSeed(int torrentId, String url) {}
  @override
  void removeWebSeed(int torrentId, String url) {}
  @override
  List<String> getWebSeeds(int torrentId) => const [];
  @override
  void updateTorrentSource(int torrentId, String newSourceUrl) {}

  @override
  bool shouldStopSeeding({
    required double progress,
    required int uploadedBytes,
    int? totalBytes,
    int? downloadedBytes,
    Duration? seedingDuration,
    double? shareRatioLimit,
    double? customRatioLimit,
    int? maxSeedingMinutes,
    int? customMaxTimeMinutes,
    DateTime? completedAt,
  }) =>
      false;
}
