import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' hide Cookie;
import 'dart:isolate';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:dmx/core/services/logging_service.dart';
import 'package:ffmpeg_kit_flutter_new_min/ffprobe_kit.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:synchronized/synchronized.dart';

import '../../../core/interfaces/i_download_engine.dart';
import '../../../core/services/android_system_bridge.dart';
import '../../../core/services/background_service.dart';
import '../../../core/services/checksum_service.dart';
import '../../../core/services/database_service.dart';
import '../../../core/services/diagnostic_service.dart';
import '../../../core/services/domain_rule_store.dart';
import '../../../core/services/download_engine.dart';
import '../../../core/services/download_journal.dart';
import '../../../core/services/download_metrics.dart';
import '../../../core/services/engine/engine_utils.dart';
import '../../../core/services/engine/hls_dash_downloader.dart';
import '../../../core/services/error_taxonomy.dart';
import '../../../core/services/expired_url_refresher.dart';
import '../../../core/services/ffmpeg_mux_service.dart';
import '../../../core/services/permission_service.dart';
import '../../../core/services/positional_file_writer.dart';
import '../../../core/services/post_download_processor.dart';
import '../../../core/services/power_monitor.dart';
import '../../../core/services/site_intelligence/site_intelligence_service.dart';
import '../../../core/services/torrent_resume_store.dart';
import '../../../core/services/torrent_service.dart';
import '../../../core/services/youtube_service.dart';
import '../../../core/utils/bencode_decoder.dart';
import '../../../core/utils/file_utils.dart';
import '../../../core/utils/semaphore.dart';
import '../../../core/utils/url_utils.dart';
import '../../../shared/accessibility/xdm_announcer.dart';
import '../../settings/provider/settings_provider.dart';
import '../models/download_task.dart';
import 'download_provider.dart';
import 'network_monitor.dart';
import 'notification_coordinator.dart';

/// Contract the [DownloadOrchestrator] needs from its host
/// (the `DownloadProvider`).
/// Follows the same abstract-contract idiom as the provider mixins: the
/// orchestrator only sees this narrow interface, keeping it decoupled from
/// the provider's public API and independently testable. Members that
/// already exist on the provider (mixin contracts such as [providerTasks],
/// [pumpQueue], [downloadingTasksCount]…) are reused verbatim.
abstract class DownloadOrchestratorHost {
  // Shared task/tracking state (owned by the provider).
  List<DownloadTask> get providerTasks;
  Map<String, CancelToken> get cancelTokens;
  Map<String, ({CancelToken video, CancelToken audio})> get orchestratorTokens;
  Map<String, Future<void>> get activeFutures;
  Map<String, Timer> get retryTimers;
  Map<String, int> get retryCounts;
  Map<String, Queue<double>> get speedHistories;
  Map<String, int> get lastProgressUpdateTimes;
  Map<String, int> get lastTorrentFileDiskSync;
  Set<String> get pendingProgressUpdates;
  Map<String, int> get ytLowSpeedCounts;
  Map<String, bool> get ytThrottlingRefreshing;
  Map<String, int> get providerTorrentIds;
  Map<String, int> get effectiveThreadOverrides;
  Map<int, TorrentUpdateInfo> get providerLatestTorrentStats;
  Map<String, bool> get resumeRejectionRestarts;
  bool get providerDisposed;
  Map<String, DownloadMetrics> get downloadMetrics;
  bool get enableBackgroundTimers;

  // Collaborators.
  SettingsProvider get providerSettingsProvider;
  DatabaseService get providerDatabaseService;
  IDownloadEngine get downloadEngine;
  NotificationCoordinator get notifications;
  NetworkMonitor get networkMonitor;

  // Derived counters (provided by the filter mixin on the provider).
  int get downloadingTasksCount;
  int get activeOrSeedingCount;

  // Behavior callbacks into the provider.
  Future<void> setTaskState(DownloadTask task);
  DownloadTask? findTaskById(String id);
  void pumpQueue();
  Future<void> flushPendingProgress(String id);
  int effectiveSpeedLimit();
  ({int total, List<Map<String, dynamic>>? files}) scanExistingTorrentData(
    String rootPath,
    List<Map<String, dynamic>>? fileList,
  );
  Future<void> updateTaskUrlAndResume(
    String id,
    String newUrl, {
    String? newAudioUrl,
    Map<String, String>? customHeaders,
    String? downloadPageUrl,
  });
  void updateTelemetryWidget();
  void providerStartWidgetTimer();
  void providerStopWidgetTimer();
  void providerNotifyListeners();
  void updateProgressTask(DownloadTask updated);
  void pushProgressTick(String taskId, double progress, double speed);
  List<Map<String, dynamic>> markTorrentFilesCompleted(
    List<Map<String, dynamic>> files,
  );
  Future<void> cleanupPartFiles(DownloadTask task,
      {bool preserveParts = false});
  Future<void> startOverTask(
    String id,
    String newUrl, {
    String? newAudioUrl,
    bool clearAudioUrl = false,
    bool fromError = false,
    int? newFileSize,
    int? newAudioSize,
    bool deleteTempFiles = false,
  });
}

/// Owns the download start/execute/merge/finalize lifecycle.
///
/// Extracted from `DownloadProvider` (Refactor A). The provider remains a
/// facade: queue pumping calls [startTask], and all shared task state stays
/// on the provider, accessed through [DownloadOrchestratorHost]. Logic was
/// moved verbatim — no behavior changes.
class DownloadOrchestrator {
  DownloadOrchestrator(this._host) {
    _startPeriodicResumeSave();
    // FIX-2.5: Remove orphan cleanup from 1s tick and use 60s periodic timer
    if (_host.enableBackgroundTimers) {
      _orphanCleanupTimer = Timer.periodic(const Duration(seconds: 60), (_) {
        if (_host.providerDisposed) return;
        unawaited(_sweepOrphanSidecars());
      });
    }
  }

  final DownloadOrchestratorHost _host;
  // FIX-1.2: Lock orchestrator shared maps
  final Lock _orchLock = Lock();

  /// Limits concurrent YouTube stream resolutions to 4
  /// to avoid overwhelming the backend / getting rate-limited.
  static final Semaphore _streamResolveSemaphore = Semaphore(4);

  Timer? _periodicResumeSaveTimer;
  Timer? _orphanCleanupTimer;
  final Map<String, String> _resolvedTaskCookies = {};
  final Map<String, int> _sessionCachedTotalSize = {};

  void _startPeriodicResumeSave() {
    _periodicResumeSaveTimer?.cancel();
    if (!_host.enableBackgroundTimers) return;
    final isBg = PowerMonitor.screenOff ||
        !DownloadEngine.appInForeground ||
        DownloadEngine.isInBackground;
    final interval =
        isBg ? const Duration(seconds: 60) : const Duration(seconds: 30);
    _periodicResumeSaveTimer = Timer.periodic(
      interval,
      (_) {
        // BUG6: Persist progress-only task updates on this cadence so a
        // force-kill mid-download doesn't leave the DB row (read by
        // widgets/backup/export) at stale byte counts.
        unawaited(flushPendingProgressToDatabase());
        // FIX-2.2: progress ticks parked in pendingProgressUpdates only
        // refresh the model between throttle windows — coalesce a listener
        // refresh on this cadence (no-op when backgrounded / nothing pending).
        onProgressTick();
        if (TorrentService.activeTorrentIds.isNotEmpty) {
          unawaited(() async {
            try {
              if (TorrentService.resumeDataSupported) {
                for (final tid in List<int>.from(
                  TorrentService.activeTorrentIds,
                )) {
                  await TorrentService.saveResumeData(tid).catchError(
                    (e) => debugPrint('[DMX] saveResumeData failed: $e'),
                  );
                }
              }
              await TorrentResumeStore.saveAll(
                TorrentService.activeTorrentIds,
                TorrentService.resumeBlobFor,
                (tid) {
                  // FIX-T1: Persist per-file progress for resume after app kill
                  if (_host.providerTasks.isEmpty) return null;
                  final matching = _host.providerTasks.where(
                    (t) => _host.providerTorrentIds[t.id] == tid,
                  );
                  if (matching.isEmpty) return null;
                  return matching.first.torrentFiles;
                },
              );
            } catch (e) {
              debugPrint('[DMX] Periodic resume save failed: $e');
            }
          }());
        }
      },
    );
  }

  static const _mediaChannel = MethodChannel('com.dmx.app/media');

  /// FIX-2.5: Periodic orphan-sidecar sweep. Removes `.dmxstate`/`.journal`
  /// sidecars whose temp part file is already gone (task completed, failed
  /// with cleaned parts, or cancelled) — leftovers the finalize/failure
  /// cleanup missed. Tasks that can still resume (part file present) and all
  /// active tasks are never touched.
  Future<void> _sweepOrphanSidecars() async {
    try {
      for (final task in _host.providerTasks) {
        final tempPath = task.tempFilePath;
        if (tempPath.isEmpty) continue;
        final isTerminal = task.status == DownloadStatus.completed ||
            task.status == DownloadStatus.failed ||
            task.isCancelled;
        if (!isTerminal) continue;
        if (await File(tempPath).exists()) continue;
        for (final sidecar in [
          '$tempPath.dmxstate',
          '$tempPath.journal',
          '$tempPath.audio.dmxstate',
          '$tempPath.audio.journal',
        ]) {
          try {
            final f = File(sidecar);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('[DMX] Orphan sidecar sweep failed: $e');
    }
  }

  /// Records a classified, bounded diagnostic entry for [taskId]'s failure.
  void _recordDownloadFailure(String taskId, Object error) {
    final classification = ErrorTaxonomy.classify(error);
    final task = _host.findTaskById(taskId);
    final retryCount = _host.retryCounts[taskId] ?? 0;
    final metrics = _host.downloadMetrics[taskId];
    final elapsedMs = metrics != null ? metrics.elapsed.inMilliseconds : 0;
    final host = task != null ? (Uri.tryParse(task.url)?.host ?? '-') : '-';
    final threadCount = task?.threadCount ?? 1;
    final fileSize = task?.fileSize ?? 0;

    DiagnosticService.instance.record(
      'download',
      classification.message,
      error: error,
      details: 'task=$taskId family=${classification.family.name} '
          'status=${classification.httpStatus ?? '-'} '
          'retryable=${classification.retryable} '
          'retries=$retryCount elapsedMs=$elapsedMs '
          'host=$host threads=$threadCount fileSize=$fileSize',
    );
  }

  final Set<String> _startingTaskIds = {};
  final Map<String, bool> _pushScheduled = {};
  final Map<String, ({String cookie, DateTime timestamp})> _cookieCache = {};

  /// FIX-2.1: Clean up per-task maps on terminal state
  void _cleanupTaskState(String taskId) {
    _orchLock.synchronized(() {
      _sessionCachedTotalSize.remove(taskId);
      _startingTaskIds.remove(taskId);
      _ytRefreshAttempts.remove(taskId);
      _autoRefreshAttempted.remove(taskId);
      _pushScheduled.remove(taskId);
      _lastAudioStateSaveMs.remove(taskId);
      final cleanupTask = _host.findTaskById(taskId);
      if (cleanupTask != null && cleanupTask.tempFilePath.isNotEmpty) {
        _lastAudioStateSaveMs
            .removeWhere((k, _) => k.startsWith(cleanupTask.tempFilePath));
      }
      StateStore.removeCachedPayload(taskId);
      _host.speedHistories.remove(taskId);
      _host.lastProgressUpdateTimes.remove(taskId);
      _host.lastTorrentFileDiskSync.remove(taskId);
      _host.ytLowSpeedCounts.remove(taskId);
      _host.ytThrottlingRefreshing.remove(taskId);
      _host.retryCounts.remove(taskId);
      _host.retryTimers.remove(taskId)?.cancel();
      _streamResolveRetries.remove(taskId);
      _host.pendingProgressUpdates.remove(taskId);
    });

    final task = _host.findTaskById(taskId);
    if (task != null) {
      final uri = Uri.tryParse(task.url);
      if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
        _cookieCache.remove('${uri.scheme}://${uri.host}');
      }
    }
  }

  void cleanupTaskState(String taskId) => _cleanupTaskState(taskId);

  void clearPushScheduled(String taskId) {
    _orchLock.synchronized(() => _pushScheduled.remove(taskId));
  }

  void clearSessionCachedTotalSize(String taskId) {
    _orchLock.synchronized(() => _sessionCachedTotalSize.remove(taskId));
  }

  void clearStartingFlag(String taskId) {
    _orchLock.synchronized(() => _startingTaskIds.remove(taskId));
  }

  void dispose() {
    _periodicResumeSaveTimer?.cancel();
    _periodicResumeSaveTimer = null;
    _orphanCleanupTimer?.cancel();
    _orphanCleanupTimer = null;
    _orchLock.synchronized(() {
      _sessionCachedTotalSize.clear();
      _startingTaskIds.clear();
      _ytRefreshAttempts.clear();
      _pushScheduled.clear();
      _lastAudioStateSaveMs.clear();
      _cookieCache.clear();
    });
  }

  // FIX-2.2: Skip _onProgressTick when nothing changed
  void onProgressTick() {
    if (_host.pendingProgressUpdates.isEmpty && _host.speedHistories.isEmpty) {
      return;
    }
    if (!_host.providerDisposed &&
        !DownloadEngine.isInBackground &&
        !PowerMonitor.screenOff) {
      _host.providerNotifyListeners();
    }
  }

  /// BUG6: Applies pending progress-only updates to the database.
  ///
  /// Progress-only ticks park in `_pendingProgressUpdates` and used to be
  /// flushed only at finalize/failure, so a force-kill 2h into a 3h download
  /// left the DB row at ~0 bytes. Runs on the periodic resume-save cadence
  /// (30s foreground / 60s background); the engine `.dmxstate` remains the
  /// byte-level source of truth — this keeps the DB row useful.
  @visibleForTesting
  Future<void> flushPendingProgressToDatabase() async {
    if (_host.providerDisposed) return;
    for (final id in _host.pendingProgressUpdates.toList()) {
      final task = _host.findTaskById(id);
      if (task == null || task.status != DownloadStatus.downloading) {
        _host.pendingProgressUpdates.remove(id);
        continue;
      }
      try {
        await _host.flushPendingProgress(id);
      } catch (e) {
        debugPrint('[DMX] BUG6: periodic progress flush failed for $id: $e');
      }
    }
  }

  @visibleForTesting
  void evictStaleCookies() {
    final now = DateTime.now();
    _cookieCache.removeWhere(
      (_, v) => now.difference(v.timestamp) >= const Duration(minutes: 5),
    );
    if (_cookieCache.length >= _cookieCacheMaxSize) {
      final oldestKey = _cookieCache.entries
          .reduce(
              (a, b) => a.value.timestamp.isBefore(b.value.timestamp) ? a : b)
          .key;
      _cookieCache.remove(oldestKey);
    }
  }

  @visibleForTesting
  Map<String, ({String cookie, DateTime timestamp})> get cookieCache =>
      _cookieCache;
  static const int _cookieCacheMaxSize = 50;

  @visibleForTesting
  Future<DownloadTask> validateResumeState(
    DownloadTask task, {
    int? threadCount,
    int? knownFileSize,
  }) async {
    final live = _host.findTaskById(task.id);
    if (live != null) {
      task = live;
    }
    // Torrents use libtorrent resume, not .dmxstate
    if (task.isTorrent) {
      debugPrint(
          '[DMX-FIX-02] Torrent task ${task.id}: skipping .dmxstate validation');
      // FIX-T3: Minimal torrent validation
      try {
        final saveDir = Directory(task.savePath);
        if (!await saveDir.exists()) {
          debugPrint(
              '[FIX-T3] Torrent save directory missing: ${task.savePath}');
          return task.copyWith(
            status: DownloadStatus.failed,
            errorMessage:
                'Torrent save directory missing. Please re-add the torrent.',
          );
        }
        // Validate torrentFiles list integrity
        if (task.torrentFiles != null && task.torrentFiles!.isNotEmpty) {
          final hasInvalidEntry = task.torrentFiles!.any((f) {
            final name = f['name'] as String?;
            final length = f['length'] as num?;
            return name == null || name.isEmpty || length == null || length < 0;
          });
          if (hasInvalidEntry) {
            debugPrint(
                '[FIX-T3] Torrent files list has invalid entries, clearing');
            return task.copyWith(clearTorrentFiles: true);
          }
        }
      } catch (e) {
        debugPrint('[FIX-T3] Torrent validation error: $e');
      }
      return task;
    }

    // BUG9: byte count confirmed by the state store, used to clamp the task
    // when validation fails part-way through.
    int? validatedBytes;
    try {
      if (task.downloadedBytes > 0 || task.tempFilePath.isNotEmpty) {
        final effectiveThreads = threadCount ?? task.threadCount;
        final effectiveFileSize = (knownFileSize != null && knownFileSize > 0)
            ? knownFileSize
            : task.fileSize;
        final result = await StateStore.loadOrCreate(
          task.tempFilePath,
          url: task.url,
          threadCount: effectiveThreads,
          knownFileSize: effectiveFileSize,
          // F28: the engine persists resume state to the TASK-SCOPED sidecar
          // (`<temp>.<taskId>.dmxstate`). Loading without the taskId read the
          // legacy un-suffixed file instead, which is usually absent or stale —
          // so a pause/resume showed 0 progress and re-downloaded. Pass the id
          // so validation reads the same file the engine wrote (it still falls
          // back to the legacy path when the scoped file is missing).
          taskId: task.id,
        );

        final state = result.state;
        validatedBytes = state.downloadedBytes;
        // BUG-3: Only downgrade progress if disk explicitly adjusted downwards AND state claims progress,
        // or if state has MORE data. Never wipe task to 0 simply because result.created is true
        // when task already claims progress.
        if (state.downloadedBytes > task.downloadedBytes ||
            (result.diskAdjusted && state.downloadedBytes > 0) ||
            result.migratedFrom != null) {
          task = task.copyWith(
            downloadedBytes: state.downloadedBytes,
            chunkDetails: state.chunks.isNotEmpty
                ? chunkDetailsFromTransferChunks(state.chunks)
                : null,
            clearChunkDetails: state.chunks.isEmpty,
            statusMessage: result.migratedFrom != null
                ? 'Resumed from legacy state'
                : null,
          );
          // FIX-TESTS: Only delete stale state file when BOTH task and state have 0 progress
          // and state was explicitly adjusted or migrated. Never delete when task claims progress!
          final staleStateFile = task.downloadedBytes == 0 &&
              state.downloadedBytes == 0 &&
              !result.created &&
              (result.diskAdjusted || (result.migratedFrom != null));
          if (staleStateFile) {
            for (final f in [
              File(StateStore.pathFor(task.tempFilePath, taskId: task.id)),
              File('${task.tempFilePath}.dmxstate'),
            ]) {
              if (await f.exists()) {
                try {
                  await f.delete();
                } catch (e, st) {
                  LoggingService.logger('DownloadOrchestrator')
                      .warning('Operation failed', e, st);
                }
              }
            }
          }
          await _host.setTaskState(task);
        }
      }

      // FIX-H5: Independently check main video/payload file existence on disk
      if (task.tempFilePath.isNotEmpty &&
          !await File(task.tempFilePath).exists()) {
        final dir = File(task.tempFilePath).parent;
        final fileName = p.basename(task.tempFilePath);
        var existsNearby = false;
        if (await dir.exists()) {
          try {
            await dir.list().firstWhere(
                  (e) => e is File && p.basename(e.path) == fileName,
                );
            existsNearby = true;
          } catch (_) {}
        }
        if (!existsNearby &&
            (task.downloadedBytes > 0 ||
                (task.statusMessage != null &&
                    task.statusMessage!.isNotEmpty))) {
          // BUG-1: Don't blindly zero if state file has valid resume data.
          // Check if task-scoped or legacy state file exists before resetting.
          final statePath =
              StateStore.pathFor(task.tempFilePath, taskId: task.id);
          final stateExists = await File(statePath).exists() ||
              await File('${task.tempFilePath}.dmxstate').exists();
          if (!stateExists) {
            task = task.copyWith(
              downloadedBytes: 0,
              clearChunkDetails: true,
              clearStatusMessage: true,
            );
            await _host.setTaskState(task);
          }
        }
      }

      // FIX-C4: YouTube — audio progress validation on resume
      if (task.hasMergedAudio && task.tempFilePath.isNotEmpty) {
        final audioPath = '${task.tempFilePath}.audio';
        final audioScopedPath = StateStore.pathFor(audioPath, taskId: task.id);
        final hasAudioState = await File(audioScopedPath).exists() ||
            await File('$audioPath.dmxstate').exists();
        if (!hasAudioState) {
          task = task.copyWith(audioProgress: 0.0, audioDownloadedBytes: 0);
        } else {
          final audioBytes = await actualDownloadedBytes(
            audioPath,
            threadCount: max(1, task.audioThreadCount),
            taskId: task.id,
          );
          if (task.audioSize > 0) {
            final frac = (audioBytes / task.audioSize).clamp(0.0, 1.0);
            task = task.copyWith(
              audioProgress: frac,
              audioDownloadedBytes: audioBytes,
            );
          }
        }
        await _host.setTaskState(task);
      }
    } catch (e, st) {
      // BUG9: a validation failure must not pass silently — log it with the
      // task id and clamp the task to whatever byte count validation managed
      // to confirm, so the resume never claims more than was validated.
      LoggingService.logger('DownloadOrchestrator').warning(
        '[BUG9] StateStore validation failed for task ${task.id}; '
        'proceeding with best-effort state',
        e,
        st,
      );
      final confirmed = validatedBytes;
      if (confirmed != null &&
          confirmed >= 0 &&
          confirmed < task.downloadedBytes) {
        task = task.copyWith(downloadedBytes: confirmed);
      }
    }

    return task;
  }

  final Map<String, int> _ytRefreshAttempts = {};
  final Set<String> _autoRefreshAttempted = {};

  /// BUG8: Retry budget for the stream-resolution phase only. Kept separate
  /// from `_host.retryCounts` (download-phase retries) so resolution retries
  /// don't starve download retries.
  final Map<String, int> _streamResolveRetries = {};

  // FIX-1.2: Lock orchestrator shared maps
  int get pendingStartCount => _startingTaskIds.length;
  bool isTaskPendingStart(String taskId) => _startingTaskIds.contains(taskId);

  bool startTask(DownloadTask task) {
    // Synchronous check+insert is atomic within the single-threaded Dart isolate
    // and avoids the unawaited _orchLock race that could strand task.id in
    // _startingTaskIds when the lock is contended.
    if (_host.cancelTokens.containsKey(task.id)) return false;
    if (!_startingTaskIds.add(task.id)) return false;
    try {
      unawaited(_runStartTaskBody(task)
          .catchError((e) => debugPrint('[DMX] startTaskBody failed: $e')));
    } catch (_) {
      _startingTaskIds.remove(task.id);
      rethrow;
    }
    return true;
  }

  Future<void> _runStartTaskBody(DownloadTask task) async {
    try {
      final liveTask = _host.findTaskById(task.id);
      if (liveTask == null || liveTask.status != DownloadStatus.queued) {
        return; // Task was modified or removed between check and execution
      }
      await _startTaskBody(liveTask);
    } finally {
      _orchLock.synchronized(() => _startingTaskIds.remove(task.id));
      // M6: _startTaskBody may return early without consuming a slot (task no
      // longer queued, stream resolution rejected, cancelled mid-gap). Re-pump
      // the queue so the freed concurrency slot is handed to the next queued
      // task instead of idling until an unrelated event triggers a pump.
      // pumpQueue() coalesces re-entry and early-exits when the cap is met.
      _host.pumpQueue();
    }
  }

  /// BUG1: `_resolveStreamUrl` returns null for TWO different outcomes:
  /// (a) a retry was scheduled — the task is left `queued` with a pending
  /// retry timer, or (b) resolution failed permanently — the task is already
  /// `failed`. Only fail a still-queued task when no retry timer is actually
  /// pending, otherwise the scheduled auto-retry is silently overwritten and
  /// the UI flashes "Retrying in N seconds" and then flips to Failed.
  @visibleForTesting
  Future<void> failTaskIfNoRetryScheduled(String taskId) async {
    if (_host.retryTimers.containsKey(taskId)) {
      return; // retry scheduled — the timer callback will re-pump the queue
    }
    final live = _host.findTaskById(taskId);
    if (live != null && live.status == DownloadStatus.queued) {
      await _host.setTaskState(live.copyWith(
        status: DownloadStatus.failed,
        errorMessage: 'Failed to resolve download stream.',
      ));
    }
  }

  /// BUG4: True when a pause/cancel landed during the async gap between the
  /// `queued` check and the `downloading` commit. Committing `downloading`
  /// over such a pause creates a zombie: `setTaskState`'s guard only blocks
  /// pausedByUser/failed/completed overrides, and NetworkMonitor removed the
  /// cancel token, so nothing else unwinds the started transfer.
  bool _pauseLandedDuringStart(DownloadTask task, CancelToken cancelToken) {
    if (cancelToken.isCancelled) return true;
    final live = _host.findTaskById(task.id);
    if (live == null) return true;
    return live.status != DownloadStatus.queued &&
        live.status != DownloadStatus.downloading;
  }

  /// BUG4: Aborts a start whose task was policy-paused mid-gap. Unwinds the
  /// placeholder future/cancel token and cancels+removes the orchestrator
  /// stream tokens so no transfer keeps running behind the pause.
  Future<void> _abortStartAfterPolicyPause(
    DownloadTask task,
    Completer<void> earlyReturnCompleter,
  ) async {
    debugPrint(
        '[DMX] BUG4: aborting start of ${task.id} — a pause landed during start');
    _host.cancelTokens.remove(task.id);
    final orchTokens = _host.orchestratorTokens.remove(task.id);
    if (orchTokens != null) {
      if (!orchTokens.video.isCancelled) {
        try {
          orchTokens.video.cancel('policy_pause');
        } catch (_) {}
      }
      if (!orchTokens.audio.isCancelled) {
        try {
          orchTokens.audio.cancel('policy_pause');
        } catch (_) {}
      }
    }
    if (!earlyReturnCompleter.isCompleted) earlyReturnCompleter.complete();
    _host.activeFutures.remove(task.id);
  }

  // FIX-S10: Detect YouTube web page URLs that require stream resolution
  static bool isYouTubePageUrl(String url) {
    if (url.isEmpty) return false;
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    final isYtHost = host == 'youtube.com' ||
        host.endsWith('.youtube.com') ||
        host == 'youtu.be' ||
        host.endsWith('.youtu.be');
    if (!isYtHost) return false;

    final path = uri.path.toLowerCase();
    final isPagePath = path.contains('/watch') ||
        path.contains('/playlist') ||
        path.contains('/shorts') ||
        path == '/' ||
        path.isEmpty;
    final hasItag = uri.queryParameters.containsKey('itag');

    return isPagePath || !hasItag;
  }

  /// Extract cookies and resolve YouTube stream URLs.
  /// Returns the cookie string needed for download, or null if the task
  /// was queued for retry / marked as failed (caller should return).
  // FIX-C1: Return updated DownloadTask (or null on failure) so caller holds fresh reference
  Future<DownloadTask?> _resolveStreamUrl(DownloadTask task) async {
    evictStaleCookies(); // FIX-15: Evict stale cookies before acquiring semaphore

    String cookieString = '';

    try {
      final cookieUrl = task.downloadPageUrl ?? task.url;
      final uri = Uri.tryParse(cookieUrl);
      // FIX #1: Prevent empty/malformed URL from causing FormatException in WebUri
      if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
        final origin = '${uri.scheme}://${uri.host}';
        final now = DateTime.now();
        final cached = _cookieCache[origin];
        if (cached != null &&
            now.difference(cached.timestamp) < const Duration(minutes: 5)) {
          cookieString = cached.cookie;
        } else {
          try {
            final cookies =
                await CookieManager.instance().getCookies(url: WebUri(origin));
            cookieString =
                cookies.map((c) => '${c.name}=${c.value}').join('; ');
            _cookieCache[origin] = (cookie: cookieString, timestamp: now);
            if (_cookieCache.length >= _cookieCacheMaxSize) {
              evictStaleCookies();
            }
          } catch (e) {
            debugPrint('[DMX] CookieManager getCookies error for $origin: $e');
          }
        }
      }
    } catch (e) {
      debugPrint('[DMX] Cookie resolution error: $e');
    }

    if (cookieString.isEmpty && YoutubeService.currentCookies != null) {
      cookieString = YoutubeService.currentCookies!;
    }
    _resolvedTaskCookies[task.id] = cookieString;

    // FIX-INTEL: Use site intelligence to guide resolution and headers
    final analysis = SiteIntelligenceService().analyzeUrl(task.url);

    final youtubeUrl = task.downloadPageUrl ?? task.url;
    if (task.youtubeQualityPreset != null &&
        (youtubeUrl.contains('youtube.com/') ||
            youtubeUrl.contains('youtu.be/'))) {
      if (cookieString.isNotEmpty) {
        YoutubeService.signIn(cookieString);
      }
      // Acquire semaphore before hitting the backend (10s timeout)
      bool acquired = false;
      try {
        await _streamResolveSemaphore
            .acquireWithTimeout(const Duration(seconds: 10));
        acquired = true;
        final videoId = YoutubeService.extractVideoId(youtubeUrl);
        if (videoId != null) {
          // Directly return stored task URL for download start if it's already a resolved stream URL
          if (task.url.isNotEmpty && !isYouTubePageUrl(task.url)) {
            return task;
          }

          Map<String, dynamic>? streamInfo;
          try {
            streamInfo = await YoutubeService.getStreamForVideo(
              videoId,
              task.youtubeQualityPreset,
            ).timeout(
              const Duration(seconds: 35),
              onTimeout: () =>
                  throw TimeoutException('Stream resolution timed out (35s)'),
            );
          } catch (e) {
            debugPrint('[DMX] Pre-download stream resolution failed: $e');
            rethrow;
          }

          if (streamInfo != null) {
            final type = streamInfo['type'] as String? ?? 'muxed';
            final ext = streamInfo['ext'] as String? ?? 'mp4';
            final title = streamInfo['title'] as String? ?? '';
            final requiresMuxing = youtubeStreamRequiresMuxing(type);
            final resolvedUrl = streamInfo['src']?.toString() ?? '';

            if (resolvedUrl.isEmpty) {
              throw Exception('Stream URL is empty');
            }

            // Guard: reject page URLs returned by backend
            final resolvedUri = Uri.tryParse(resolvedUrl);
            if (resolvedUri != null &&
                (resolvedUri.host.contains('youtube.com') ||
                    resolvedUri.host == 'youtu.be')) {
              throw Exception('Backend returned page URL, not stream');
            }

            if (shouldRejectResolvedYoutubeUrl(resolvedUrl)) {
              throw Exception(
                'Backend returned a page URL instead of a stream URL: $resolvedUrl',
              );
            }

            String resolvedFileName;
            final isVideo = type != 'audio';
            final targetExt = isVideo ? 'mp4' : ext;
            if (type == 'audio') {
              resolvedFileName =
                  title.isNotEmpty ? '$title.$ext' : task.fileName;
            } else {
              final qLabel = streamInfo['quality'] as String? ?? '';
              resolvedFileName = title.isNotEmpty && qLabel.isNotEmpty
                  ? '$title [$qLabel].$targetExt'
                  : (title.isNotEmpty ? '$title.$targetExt' : task.fileName);
            }
            resolvedFileName = safeFileName(resolvedFileName);

            var resolvedLocalPath = task.localFilePath.isNotEmpty
                ? task.localFilePath
                : await getUniqueFilePath(
                    task.savePath,
                    resolvedFileName,
                  );
            if (isVideo &&
                p.extension(resolvedLocalPath).toLowerCase() == '.webm') {
              resolvedLocalPath =
                  '${p.withoutExtension(resolvedLocalPath)}.mp4';
            }
            final resolvedTempPath = task.tempFilePath.isNotEmpty
                ? task.tempFilePath
                : _host.downloadEngine.buildTempFilePath(
                    p.dirname(resolvedLocalPath),
                    resolvedFileName,
                  );

            // FIX-INTEL: Apply recommended headers from site profile
            if (analysis.profile?.needsBrowserUserAgent == true) {
              // Custom UA logic can be injected here or handled in engine
            }

            if (requiresMuxing) {
              final rawVideoSize = streamInfo['videoSize'] as int? ?? 0;
              final rawAudioSize = streamInfo['audioSize'] as int? ?? 0;
              final fallbackSize = streamInfo['size'] as int? ?? 0;

              // FIX YT-3: If sub-sizes are missing, use the combined size
              final videoSize = rawVideoSize > 0
                  ? rawVideoSize
                  : (fallbackSize > rawAudioSize
                      ? fallbackSize - rawAudioSize
                      : 0);
              final audioSize = rawAudioSize > 0 ? rawAudioSize : 0;
              final totalSize = (videoSize + audioSize) > 0
                  ? videoSize + audioSize
                  : fallbackSize;

              // FIX-YT-4: Guard mergedAudioUrl from empty string wipes
              final rawAudioUrl = streamInfo['audioSrc']?.toString();
              final effectiveAudioUrl =
                  (rawAudioUrl != null && rawAudioUrl.isNotEmpty)
                      ? rawAudioUrl
                      : null;

              // FIX-YT-2: Reset audioProgress when audio URL/format changes
              final oldAudioItag = Uri.tryParse(task.mergedAudioUrl ?? '')
                  ?.queryParameters['itag'];
              final newAudioItag = Uri.tryParse(effectiveAudioUrl ?? '')
                  ?.queryParameters['itag'];
              final audioFormatChanged = oldAudioItag != null &&
                  newAudioItag != null &&
                  oldAudioItag != newAudioItag;
              if (audioFormatChanged) {
                for (final p in [
                  '${task.tempFilePath}.audio',
                  '${task.tempFilePath}.audio.dmxstate',
                  '${task.tempFilePath}.audio.journal'
                ]) {
                  try {
                    final f = File(p);
                    if (await f.exists()) await f.delete();
                  } catch (e, st) {
                    LoggingService.logger('DownloadOrchestrator')
                        .warning('Operation failed', e, st);
                  }
                }
              }

              task = task.copyWith(
                url: resolvedUrl,
                mergedAudioUrl: effectiveAudioUrl ?? task.mergedAudioUrl,
                audioProgress: audioFormatChanged ? 0.0 : task.audioProgress,
                audioSize: audioFormatChanged
                    ? audioSize
                    : (audioSize > 0 ? audioSize : task.audioSize),
                fileSize: totalSize,
                fileName:
                    task.fileName.isNotEmpty ? task.fileName : resolvedFileName,
                localFilePath: resolvedLocalPath,
                tempFilePath: resolvedTempPath,
              );
            } else {
              task = task.copyWith(
                url: resolvedUrl,
                mergedAudioUrl: null,
                fileSize: streamInfo['size'] as int? ?? 0,
                fileName:
                    task.fileName.isNotEmpty ? task.fileName : resolvedFileName,
                localFilePath: resolvedLocalPath,
                tempFilePath: resolvedTempPath,
              );
            }
            await _host.setTaskState(task);
          } else if (streamInfo == null) {
            final uri = Uri.tryParse(task.url);
            if (uri != null &&
                (uri.host.contains('youtube.com') || uri.host == 'youtu.be')) {
              throw Exception(
                  'YouTube stream resolution returned null for page URL');
            }
          } else if (task.url.isNotEmpty &&
              !task.url.contains('youtube.com/')) {
            debugPrint(
              '[DMX] YoutubeService.getStreamForVideo returned null; proceeding with pre-resolved stream URL.',
            );
            return task;
          } else {
            throw Exception('Stream not available');
          }
        }
      } catch (e) {
        if (task.url.isNotEmpty && !task.url.contains('youtube.com/')) {
          debugPrint(
            '[DMX] YoutubeService stream resolution error ($e); proceeding with pre-resolved stream URL.',
          );
          return task;
        } else {
          final isRetryable = isRetryableError(e) ||
              (_isYouTubeTask(task) && _isYouTubeStreamError(e));
          final maxRetries =
              _host.providerSettingsProvider.autoRetryEnabled && isRetryable
                  ? _host.providerSettingsProvider.maxRetries
                  : 0;
          // BUG8: consume the resolution-phase budget, not the download-phase
          // `_host.retryCounts`, so stream-resolution retries don't starve the
          // download retry loop.
          final currentRetry = _streamResolveRetries[task.id] ?? 0;

          if (currentRetry < maxRetries) {
            _streamResolveRetries[task.id] = currentRetry + 1;
            // BUG7: exponential backoff with a hard cap.
            final delaySeconds = retryBackoffSeconds(
                _host.providerSettingsProvider.retryDelaySeconds, currentRetry);
            debugPrint(
              'Transient error resolving stream for task ${task.id}. Retrying (${currentRetry + 1}/$maxRetries) in $delaySeconds seconds...',
            );

            await _host.setTaskState(
              task.copyWith(
                status: DownloadStatus.queued,
                speed: 0,
                errorMessage:
                    'Retrying in $delaySeconds seconds: ${errorMessage(e)}',
              ),
            );

            _host.retryTimers[task.id]?.cancel();
            _host.retryTimers[task.id] = Timer(
              Duration(seconds: delaySeconds),
              () {
                _host.retryTimers.remove(task.id);
                if (_host.providerDisposed) return;
                final checkedTask = _host.findTaskById(task.id);
                if (checkedTask != null &&
                    checkedTask.status == DownloadStatus.queued) {
                  _host.pumpQueue();
                }
              },
            );
            return null;
          }

          _streamResolveRetries.remove(task.id);
          await _host.setTaskState(
            task.copyWith(
              status: DownloadStatus.failed,
              errorMessage:
                  'Failed to resolve YouTube stream: ${errorMessage(e)}',
            ),
          );
          _host.pumpQueue();
          _host.updateTelemetryWidget();
          return null;
        }
      } finally {
        if (acquired) {
          _streamResolveSemaphore.release();
        }
      }
    }
    return task;
  }

  /// Merge audio and video streams via FFmpeg.
  /// Returns true on success, false if no merge was needed or already handled.
  Future<bool> _mergeAudioVideo(String taskId, String audioTempPath,
      {int? notificationId}) async {
    var current = _host.findTaskById(taskId);
    if (current == null) return false;

    // FIX-03: Guard against cancelled/dead task before marking merge in progress
    final token = _host.cancelTokens[taskId];
    if (token != null && token.isCancelled) return false;
    if (current.status != DownloadStatus.downloading &&
        current.status != DownloadStatus.merging) {
      return false;
    }

    // FIX-O-01: Check isMergeInProgress flag
    if (current.isMergeInProgress) return false;

    // Mark merge as in progress in the model
    await _host.setTaskState(current.copyWith(isMergeInProgress: true));

    // Re-resolve current task to ensure we have the latest instance
    current = _host.findTaskById(taskId);
    if (current == null) return false;

    final tempPath = current.tempFilePath;
    String? mergedPath;
    try {
      final token = _host.cancelTokens[taskId];
      if (token != null && token.isCancelled) {
        return false;
      }

      // FIX-MERGE-1: Add status guard to _mergeAudioVideo
      if (current.status != DownloadStatus.downloading &&
          current.status != DownloadStatus.merging) {
        debugPrint(
            '[DMX] _mergeAudioVideo skipped: task $taskId status is ${current.status}');
        return false;
      }

      final hasAudio = !current.isTorrent &&
          current.mergedAudioUrl != null &&
          current.mergedAudioUrl!.isNotEmpty;
      if (!hasAudio) return false;

      // FIX-O-02: Set merging status before merge starts
      DownloadStateMachine(
        taskId: current.id,
        initialState: DownloadStateMachine.fromStatus(current.status),
      ).transition(DomainDownloadState.merging);

      await _host.setTaskState(
        current.copyWith(
          statusMessage: DownloadStatusMessages.merging,
          cycleState: CycleState.merging,
        ),
      );

      var actualVideoPath = current.localFilePath;
      if (!await File(actualVideoPath).exists() &&
          await File(current.tempFilePath).exists()) {
        actualVideoPath = current.tempFilePath;
      }
      var actualAudioPath = audioTempPath;
      if (!await File(actualAudioPath).exists() &&
          await File('${current.tempFilePath}.audio').exists()) {
        actualAudioPath = '${current.tempFilePath}.audio';
      }
      // FIX(F4): Restore video-only file from a previous merge failure
      final videoOnlyPath =
          '${p.withoutExtension(current.localFilePath)}_video_only${p.extension(current.localFilePath).isNotEmpty ? p.extension(current.localFilePath) : '.mp4'}';
      final videoOnlyFile = File(videoOnlyPath);
      if (videoOnlyFile.existsSync() &&
          !File(current.localFilePath).existsSync()) {
        debugPrint('[DMX] F4: Restoring video-only file for merge retry');
        await videoOnlyFile.rename(current.localFilePath);
      }

      final videoExt = p.extension(actualVideoPath).isNotEmpty
          ? p.extension(actualVideoPath)
          : '.mp4';

      mergedPath = actualVideoPath == current.localFilePath
          ? '${current.tempFilePath}.merged$videoExt'
          : '${p.withoutExtension(actualVideoPath)}$videoExt.merged$videoExt';

      final mergedFile = File(mergedPath);
      if (await mergedFile.exists()) {
        final mergedLen = await mergedFile.length();
        // FIX-H4: When fileSize is known, the merged output must reach 90% of
        // it; when unknown (0), require a minimum size to avoid treating a
        // truncated/empty output as complete.
        final expectedMinLen =
            current.fileSize > 0 ? (current.fileSize * 0.9).round() : 1024;
        if (mergedLen >= expectedMinLen) {
          debugPrint(
            '[DMX] FIX-S2: Merge output already exists ($mergedLen bytes), finalizing move without re-running FFmpeg',
          );
          final targetFile = File(current.localFilePath);
          if (mergedPath != current.localFilePath) {
            final backupPath = '${current.localFilePath}.bak';
            final backupFile = File(backupPath);
            var hadBackup = false;
            if (await targetFile.exists()) {
              try {
                if (await backupFile.exists()) await backupFile.delete();
                await targetFile.rename(backupPath);
                hadBackup = true;
              } catch (e, st) {
                LoggingService.logger('DownloadOrchestrator')
                    .warning('Backup rename before merge move failed', e, st);
              }
            }
            try {
              try {
                await mergedFile.rename(current.localFilePath);
              } catch (_) {
                await mergedFile.copy(current.localFilePath);
                final copiedLen = await File(current.localFilePath).length();
                if (copiedLen == mergedLen) {
                  await mergedFile.delete();
                } else {
                  throw Exception('File copy verification failed after merge.');
                }
              }
              if (hadBackup && await backupFile.exists()) {
                try {
                  await backupFile.delete();
                } catch (_) {}
              }
            } catch (e) {
              if (hadBackup &&
                  await backupFile.exists() &&
                  !await targetFile.exists()) {
                try {
                  await backupFile.rename(current.localFilePath);
                } catch (_) {}
              }
              rethrow;
            }
          }
          for (final audioSidecar in [
            '${current.tempFilePath}.audio',
            '${current.tempFilePath}.audio.dmxstate',
            '${current.tempFilePath}.audio.journal',
          ]) {
            try {
              final f = File(audioSidecar);
              if (await f.exists()) await f.delete();
            } catch (_) {}
          }
          return true;
        } else {
          debugPrint(
            '[DMX] H4: Existing merged file is invalid/truncated ($mergedLen bytes, fileSize=${current.fileSize}). Deleting and re-merging.',
          );
          try {
            await mergedFile.delete();
          } catch (e, st) {
            LoggingService.logger('DownloadOrchestrator')
                .warning('Operation failed', e, st);
          }
        }
      }

      await _host.setTaskState(current.copyWith(
        statusMessage: DownloadStatusMessages.merging,
        cycleState: CycleState.merging,
      ));

      debugPrint('[DMX] Phase 3 — Merge starting:');

      debugPrint('[DMX]   Video: $actualVideoPath');
      debugPrint('[DMX]   Audio: $actualAudioPath');
      debugPrint('[DMX]   Output: $mergedPath');

      final videoFile = File(actualVideoPath);
      final audioFile = File(actualAudioPath);

      if (!await videoFile.exists()) {
        debugPrint(
            '[DMX] FIX-B4: _mergeAudioVideo: video file missing: $actualVideoPath');
        await _host.setTaskState(
          current.copyWith(
            status: DownloadStatus.failed,
            statusMessage: DownloadStatusMessages.ffmpegMergeFailed,
            errorMessage: 'Video file missing. Please retry the download.',
          ),
        );
        return false;
      }
      if (!await audioFile.exists()) {
        debugPrint(
            '[DMX] FIX-B4: _mergeAudioVideo: audio file missing: $actualAudioPath');
        await _host.setTaskState(
          current.copyWith(
            status: DownloadStatus.failed,
            statusMessage: DownloadStatusMessages.ffmpegMergeFailed,
            errorMessage: 'Audio file missing. Please retry the download.',
          ),
        );
        return false;
      }

      final videoLen = await actualDownloadedBytes(
        actualVideoPath,
        threadCount: current.threadCount,
        taskId: current.id,
      );
      final audioLen = await actualDownloadedBytes(
        actualAudioPath,
        threadCount: max(1, current.audioThreadCount),
        taskId: current.id,
      );
      debugPrint('[DMX]   Video size: $videoLen bytes');
      debugPrint('[DMX]   Audio size: $audioLen bytes');

      // FIX YT-7 & FIX-10 (M10): Consolidated video completeness check
      if (videoLen == 0) {
        await _host.setTaskState(current.copyWith(
          status: DownloadStatus.failed,
          errorMessage: 'Video file is empty. Cannot merge.',
        ));
        return false;
      }
      final expectedVideoSize = current.videoStreamSize > 0
          ? current.videoStreamSize
          : (current.fileSize > 0
              ? (current.fileSize -
                  (current.audioSize > 0 ? current.audioSize : 0))
              : 0);
      if (expectedVideoSize > 0 &&
          videoLen < (expectedVideoSize * 0.95).toInt()) {
        final deficit = expectedVideoSize - videoLen;
        final deficitPct =
            (deficit / expectedVideoSize * 100).toStringAsFixed(1);
        debugPrint(
          '[DMX] M10: video file incomplete: $videoLen / $expectedVideoSize '
          'bytes ($deficitPct% missing). Failing merge.',
        );
        await _host.setTaskState(current.copyWith(
          status: DownloadStatus.failed,
          statusMessage: DownloadStatusMessages.ffmpegMergeFailed,
          errorMessage:
              '${DownloadStatusMessages.ffmpegMergeFailed}Video file incomplete: '
              '$videoLen / $expectedVideoSize bytes ($deficitPct% missing). Please retry.',
        ));
        return false;
      }

      final tempPath = current.tempFilePath;
      void cleanCorruptedAudio() {
        for (final fPath in [
          actualAudioPath,
          '$actualAudioPath.dmxstate',
          '$actualAudioPath.journal',
          '$tempPath.audio',
          '$tempPath.audio.dmxstate',
          '$tempPath.audio.journal',
        ]) {
          try {
            final f = File(fPath);
            if (f.existsSync()) f.deleteSync();
          } catch (e) {
            debugPrint('[DMX] audio cleanup failed for $fPath: $e');
          }
        }
      }

      if (audioLen == 0) {
        debugPrint('[DMX] FIX-B4: audio file empty: $actualAudioPath');
        cleanCorruptedAudio();
        await _host.setTaskState(
          current.copyWith(
            status: DownloadStatus.failed,
            statusMessage: DownloadStatusMessages.ffmpegMergeFailed,
            errorMessage:
                '${DownloadStatusMessages.ffmpegMergeFailed}Audio file is empty. Please retry the download.',
            audioProgress: 0.0,
            audioDownloadedBytes: 0,
          ),
        );
        return false;
      }

      // ── FIX-1: Validate audio file integrity before merge (95% tolerance matching retryMergeOnly) ──
      final expectedAudioSize = current.audioSize;
      if (expectedAudioSize > 0 && audioLen < (expectedAudioSize * 0.95).toInt()) {
        final deficit = expectedAudioSize - audioLen;
        final deficitPct =
            (deficit / expectedAudioSize * 100).toStringAsFixed(1);
        debugPrint(
          '[DMX] FIX-1: audio file incomplete: $audioLen / $expectedAudioSize '
          'bytes ($deficitPct% missing). Failing merge.',
        );
        cleanCorruptedAudio();
        await _host.setTaskState(
          current.copyWith(
            status: DownloadStatus.failed,
            statusMessage: DownloadStatusMessages.ffmpegMergeFailed,
            errorMessage:
                '${DownloadStatusMessages.ffmpegMergeFailed}Audio file incomplete: '
                '$audioLen / $expectedAudioSize bytes '
                '($deficitPct% missing). Please retry the download.',
            audioProgress: 0.0,
            audioDownloadedBytes: 0,
          ),
        );
        return false;
      }

      // STEP 2: Write merge checkpoint
      try {
        final mergeCheckpointFile =
            File('${current.tempFilePath}.merge_checkpoint');
        await mergeCheckpointFile.writeAsString(
            jsonEncode({
              'taskId': taskId,
              'video': actualVideoPath,
              'audio': actualAudioPath,
              'merged': mergedPath,
              'timestamp': DateTime.now().millisecondsSinceEpoch,
            }),
            flush: true);
      } catch (e) {
        debugPrint('[DMX] Write merge checkpoint failed: $e');
      }

      Duration? expectedDuration;
      try {
        final probe = await FFprobeKit.executeWithArguments([
          '-v',
          'error',
          '-show_entries',
          'format=duration',
          '-of',
          'default=noprint_wrappers=1',
          actualVideoPath,
        ]);
        final logs = await probe.getLogsAsString();
        final match = RegExp(r'duration=([\d.]+)').firstMatch(logs);
        final durSecs = double.tryParse(match?.group(1) ?? '');
        if (durSecs != null && durSecs > 0) {
          expectedDuration = Duration(milliseconds: (durSecs * 1000).round());
        }
      } catch (e) {
        debugPrint('[DMX] FFprobe video duration probe exception: $e');
      }

      final preMergeCheck = _host.findTaskById(taskId);
      if (preMergeCheck == null ||
          (preMergeCheck.status != DownloadStatus.downloading &&
              preMergeCheck.status != DownloadStatus.merging)) {
        debugPrint(
            '[DMX] _mergeAudioVideo aborted: task paused/cancelled during merge');
        return false;
      }

      int lastMergeUpdateMs = 0;
      final success = await FFmpegMuxService.mergeVideoAudio(
        actualVideoPath,
        actualAudioPath,
        mergedPath,
        deleteInputsIfTemp: false,
        expectedDuration: expectedDuration,
        onProgress: (double p) async {
          // FIX-12: Throttle merge progress updates to at most twice per second
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          if (nowMs - lastMergeUpdateMs < 500) return;
          lastMergeUpdateMs = nowMs;
          final live = _host.findTaskById(taskId);
          if (live != null &&
              (live.status == DownloadStatus.downloading ||
                  live.status == DownloadStatus.merging)) {
            final pct = (p * 100).toStringAsFixed(0);
            await _host.setTaskState(
              live.copyWith(statusMessage: 'Merging… $pct%'),
            );
            if (notificationId != null) {
              _host.notifications.showProgress(
                notificationId: notificationId,
                title: live.fileName,
                progressPercent: 100,
                speed: 'Merging… $pct%',
                eta: '',
                payload: _host.notifications.opaqueHandleFor(live.id),
              );
            }
          }
        },
      );

      final latest = _host.findTaskById(taskId);
      if (latest == null ||
          (latest.status != DownloadStatus.downloading &&
              latest.status != DownloadStatus.merging)) {
        debugPrint(
          '[DMX] Task $taskId was cancelled or deleted during FFmpeg merge — cleaning up merged file.',
        );
        try {
          final mergedFile = File(mergedPath);
          if (await mergedFile.exists()) await mergedFile.delete();
        } catch (e, st) {
          LoggingService.logger('DownloadOrchestrator')
              .warning('Operation failed', e, st);
        }
        return false;
      }

      if (success) {
        final mergedFile = File(mergedPath);
        if (await mergedFile.exists()) {
          final mergedLen = await mergedFile.length();
          // FIX M-3: Require merged file to be at least 90% of expected size
          final expectedMinSize =
              current.fileSize > 0 ? (current.fileSize * 0.9).toInt() : 1024;
          if (mergedLen < expectedMinSize) {
            debugPrint('[DMX] M-3: Merged file too small: '
                '$mergedLen < $expectedMinSize. Deleting.');
            try {
              await mergedFile.delete();
            } catch (e, st) {
              LoggingService.logger('DownloadOrchestrator')
                  .warning('Operation failed', e, st);
            }
            return false;
          }
          debugPrint('[DMX] Merge successful: $mergedPath ($mergedLen bytes)');
          final targetFile = File(current.localFilePath);
          if (await targetFile.exists()) {
            try {
              await targetFile.delete();
            } catch (e, st) {
              Logger(
                'download_orchestrator',
              ).warning('[download_orchestrator] operation failed', e, st);
            }
          }
          try {
            await mergedFile.rename(current.localFilePath);
          } catch (e) {
            await mergedFile.copy(current.localFilePath);
            final copiedLen = await File(current.localFilePath).length();
            if (copiedLen == mergedLen) {
              await mergedFile.delete();
            } else {
              throw Exception('File copy verification failed after merge.');
            }
          }
          debugPrint('[DMX] Original video replaced with merged file');
          // FIX-B2: Clean up audio sidecars after successful merge
          for (final audioSidecar in [
            '${current.tempFilePath}.audio',
            '${current.tempFilePath}.audio.dmxstate',
            '${current.tempFilePath}.audio.journal',
          ]) {
            try {
              final f = File(audioSidecar);
              if (await f.exists()) await f.delete();
            } catch (e) {
              debugPrint('[DMX] B2 cleanup failed for $audioSidecar: $e');
            }
          }
          // FIX-C1: Guard so cleanup NEVER deletes a path equal to current.localFilePath
          if (current.tempFilePath != current.localFilePath &&
              actualVideoPath != current.localFilePath) {
            try {
              await videoFile.delete();
            } catch (e, st) {
              LoggingService.logger('DownloadOrchestrator')
                  .warning('Operation failed', e, st);
            }
            try {
              await File('${current.tempFilePath}.dmxstate').delete();
            } catch (e, st) {
              LoggingService.logger('DownloadOrchestrator')
                  .warning('Operation failed', e, st);
            }
            try {
              await File('${current.tempFilePath}.journal').delete();
            } catch (e, st) {
              LoggingService.logger('DownloadOrchestrator')
                  .warning('Operation failed', e, st);
            }
          }
        } else {
          throw Exception('Merged output file not found after FFmpeg success');
        }
      } else {
        // FIX-06: Preserve video-only file for merge retry without recursing file names
        final rawBase =
            current.localFilePath.replaceAll(RegExp(r'(_video_only)+'), '');
        final ext =
            p.extension(rawBase).isNotEmpty ? p.extension(rawBase) : '.mp4';
        final cleanBase = p.withoutExtension(rawBase);
        final videoOnlyPath = '${cleanBase}_video_only$ext';
        try {
          if (videoFile.path != videoOnlyPath && await videoFile.exists()) {
            await videoFile.rename(videoOnlyPath);
          }
        } catch (e) {
          debugPrint('[DMX] FIX-06: rename failed: $e');
        }

        await _host.setTaskState(
          current.copyWith(
            status: DownloadStatus.failed,
            // FIX-19: Mark so retry knows to attempt merge-only instead of
            // re-downloading the whole video.
            statusMessage: 'MERGE_FAILED',
            errorMessage:
                '${DownloadStatusMessages.ffmpegMergeFailed} Audio preserved — retry to re-attempt merge.',
            localFilePath: '$cleanBase$ext',
            // FIX-F1: Preserve audio progress — audio file still exists on disk
            audioProgress: current.audioProgress,
          ),
        );
        return false;
      }
    } finally {
      try {
        final cp = File('$tempPath.merge_checkpoint');
        if (await cp.exists()) await cp.delete();
      } catch (_) {}
      final latest = _host.findTaskById(taskId);
      if (latest != null) {
        await _host.setTaskState(latest.copyWith(isMergeInProgress: false));
        if (latest.status == DownloadStatus.failed && mergedPath != null) {
          try {
            final f = File(mergedPath);
            if (await f.exists()) await f.delete();
          } catch (e, st) {
            LoggingService.logger('DownloadOrchestrator')
                .warning('Operation failed', e, st);
          }
        }
      }
    }

    return true;
  }

  /// FIX-B2: Re-attempt merge only when both video and audio files already exist on disk
  Future<void> retryMergeOnly(DownloadTask task) async {
    // FIX-C6: Check if merge output already exists with sufficient size
    final ext = p.extension(task.localFilePath).isNotEmpty
        ? p.extension(task.localFilePath)
        : '.mp4';
    final mergedPath = '${task.tempFilePath}.merged$ext';
    final mergedFile = File(mergedPath);
    if (await mergedFile.exists()) {
      final mergedLen = await mergedFile.length();
      final expectedMin =
          task.fileSize > 0 ? (task.fileSize * 0.9).round() : 1024;
      if (mergedLen >= expectedMin) {
        // Merge already done — set merging status and skip straight to finalize
        await _host.setTaskState(
          task.copyWith(
            status: DownloadStatus.merging,
            statusMessage: 'Finalizing merged download...',
            clearError: true,
          ),
        );
        final videoOnlyPath =
            '${p.withoutExtension(task.localFilePath)}_video_only$ext';
        final videoOnlyFile = File(videoOnlyPath);
        if (videoOnlyFile.existsSync()) {
          try {
            await videoOnlyFile.delete();
          } catch (e, st) {
            LoggingService.logger('DownloadOrchestrator')
                .warning('Operation failed', e, st);
          }
        }
        final destFile = File(task.localFilePath);
        if (await destFile.exists()) {
          try {
            await destFile.delete();
          } catch (_) {}
        }
        try {
          await mergedFile.rename(task.localFilePath);
        } catch (_) {
          final mergedLen = await mergedFile.length();
          await mergedFile.copy(task.localFilePath);
          if (await File(task.localFilePath).length() == mergedLen) {
            await mergedFile.delete();
          } else {
            throw Exception('File copy verification failed during retryMergeOnly.');
          }
        }
        await _finalizeDownload(task.id, _host.notifications.idFor(task.id));
        return;
      }
    }

    final audioTempPath = '${task.tempFilePath}.audio';

    // FIX: Restore video-only file from previous merge failure
    final videoOnlyPath =
        '${p.withoutExtension(task.localFilePath)}_video_only$ext';
    final videoOnlyFile = File(videoOnlyPath);
    if (videoOnlyFile.existsSync() && !File(task.localFilePath).existsSync()) {
      debugPrint('[DMX] FIX-B1: Restoring video-only file for merge retry');
      await videoOnlyFile.rename(task.localFilePath);
    }

    final videoExists = (await File(task.tempFilePath).exists()) ||
        (await File(task.localFilePath).exists());
    final audioExists = await File(audioTempPath).exists();

    if (!videoExists || !audioExists) {
      debugPrint(
        '[DMX] FIX-N4: Cannot retry merge for ${task.id}: '
        'video=$videoExists, audio=$audioExists',
      );
      await _host.setTaskState(task.copyWith(
        status: DownloadStatus.failed,
        statusMessage: 'MERGE_FAILED',
        errorMessage: 'Missing ${!videoExists ? "video" : "audio"} file. '
            'Please re-download.',
      ));
      return;
    }
    // FIX YT-RT1 / YT-5: Verify the audio file has actual content and is not truncated before
    // attempting the merge.
    final audioFileForCheck = File(audioTempPath);
    final audioLen = await audioFileForCheck.length();
    final isAudioTruncated = audioLen == 0 ||
        (task.audioSize > 0 && audioLen < (task.audioSize * 0.95).toInt());
    if (isAudioTruncated) {
      debugPrint(
        '[DMX] FIX YT-RT1 / YT-5: Audio file is incomplete ($audioLen / ${task.audioSize} bytes) for ${task.id}, '
        'cannot merge.',
      );
      await _host.setTaskState(task.copyWith(
        status: DownloadStatus.failed,
        statusMessage: 'MERGE_FAILED',
        errorMessage:
            'Audio file is incomplete ($audioLen / ${task.audioSize} bytes). Please re-download the audio.',
      ));
      return;
    }

    final notificationId = _host.notifications.idFor(task.id);
    await _host.setTaskState(
      task.copyWith(
        status: DownloadStatus.merging,
        statusMessage: 'Merging video and audio...',
        clearError: true,
      ),
    );

    final mergeOk = await _mergeAudioVideo(task.id, audioTempPath);

    if (mergeOk) {
      await _finalizeDownload(task.id, notificationId);
    } else {
      final current = _host.findTaskById(task.id);
      if (current != null) {
        await _host.setTaskState(
          current.copyWith(
            status: DownloadStatus.failed,
            statusMessage: 'MERGE_FAILED', // FIX-B2
            errorMessage:
                '${DownloadStatusMessages.ffmpegMergeFailed} Video saved without audio. Tap retry to re-attempt merge.',
          ),
        );
      }
    }
  }

  /// Finalize a completed download: SHA-256 check, status update, notification.
  Future<void> _finalizeDownload(String taskId, int notificationId) async {
    await _host.flushPendingProgress(taskId);
    _host.speedHistories.remove(taskId);
    _host.lastProgressUpdateTimes.remove(taskId);

    final taskObj = _host.findTaskById(taskId);
    _host.ytLowSpeedCounts.remove(taskId);
    _host.ytThrottlingRefreshing.remove(taskId);
    _ytRefreshAttempts.remove(taskId);
    _host.lastTorrentFileDiskSync.remove(taskId);
    if (taskObj == null) return;
    // FIX F1: Allow merging status as well so YouTube and merge-retry paths finalize cleanly
    if (taskObj.status != DownloadStatus.downloading &&
        taskObj.status != DownloadStatus.merging) {
      return;
    }

    var current = taskObj;

    // Finalize DownloadMetrics
    final metrics = _host.downloadMetrics[taskId];
    if (metrics != null) {
      metrics.markCompleted();
      metrics.totalRetries = _host.retryCounts[taskId] ?? 0;
      metrics.totalBytesDownloaded = current.downloadedBytes;
    }

    final videoOnlyPath = '${p.withoutExtension(current.localFilePath)}'
        '_video_only${p.extension(current.localFilePath)}';
    final videoOnlyFile = File(videoOnlyPath);
    if (videoOnlyFile.existsSync() &&
        !File(current.localFilePath).existsSync()) {
      try {
        await videoOnlyFile.rename(current.localFilePath);
      } catch (e, st) {
        LoggingService.logger('DownloadOrchestrator')
            .warning('Operation failed', e, st);
      }
    }

    // FIX-AUDIT-D3: Verify output file exists before marking completed
    if (!current.isTorrent) {
      final outputFile = File(current.localFilePath);
      if (!await outputFile.exists()) {
        await _host.setTaskState(current.copyWith(
          status: DownloadStatus.failed,
          errorMessage:
              'Output file missing after download/merge. Please retry.',
        ));
        return;
      }
    }

    final now = DateTime.now();
    // Auto-Move completed torrent storage BEFORE removing the native handle.
    if (current.isTorrent &&
        _host.providerSettingsProvider.autoMoveCompletedTorrents) {
      final moveDest =
          _host.providerSettingsProvider.completedTorrentMovePath.trim();
      final tid = _host.providerTorrentIds[current.id];
      if (tid != null &&
          moveDest.isNotEmpty &&
          p.canonicalize(moveDest) != p.canonicalize(current.savePath)) {
        try {
          final moved = await TorrentService.moveStorageAndWait(tid, moveDest);
          if (moved) {
            current = current.copyWith(
              savePath: moveDest,
              localFilePath: p.join(moveDest, current.fileName),
            );
          }
        } catch (e) {
          debugPrint('[DMX] Auto-move completed torrent failed: $e');
        }
      }
    }

    final isSeedingTorrent = current.isTorrent && current.seedingEnabled;
    if (!isSeedingTorrent && current.isTorrent) {
      final tid = _host.providerTorrentIds[current.id];
      if (tid != null) {
        TorrentService.removeTorrent(tid, deleteFiles: false);
        _host.providerTorrentIds.remove(current.id);
      }
    }

    final finalFileSize = current.fileSize > 0
        ? current.fileSize
        : (current.downloadedBytes > 0 ? current.downloadedBytes : 0);
    var effectiveFinalSize = finalFileSize;

    if (!current.isTorrent &&
        (current.category == 'Video' || current.category == 'Audio')) {
      final file = File(current.localFilePath);
      if (await file.exists()) {
        final size = await file.length();
        if (size < 100 * 1024) {
          await _host.setTaskState(
            current.copyWith(
              status: DownloadStatus.failed,
              errorMessage:
                  'Downloaded file is only $size bytes — likely an error page, not valid media. Stream URL may have expired. Please retry.',
            ),
          );
          return;
        }
      }
    }

    // P0-7: Completion Integrity Gate (run existence & size checks BEFORE
    // expensive SHA-256 hashing so missing or truncated files fail fast).
    if (!current.isTorrent) {
      final file = File(current.localFilePath);
      if (!await file.exists()) {
        debugPrint(
            '[CompletionGate] Final file missing at ${current.localFilePath}');
        await _host.setTaskState(
          current.copyWith(
            status: DownloadStatus.failed,
            errorMessage:
                'Final file not found on disk at ${current.localFilePath}',
            failureCategory: FailureCategory.unknown,
            recoveryHint:
                'The completed file could not be found. Check storage permissions and retry.',
          ),
        );
        return;
      }

      final actualSize = await file.length();
      // 2. Non-merged download size check
      if (current.fileSize > 0 && !current.hasMergedAudio) {
        if (actualSize < current.fileSize) {
          debugPrint(
            '[CompletionGate] File size mismatch: expected ${current.fileSize} bytes, got $actualSize bytes',
          );
          await _host.setTaskState(
            current.copyWith(
              status: DownloadStatus.failed,
              errorMessage:
                  'Download incomplete: expected ${current.fileSize} bytes, '
                  'got $actualSize bytes.',
              failureCategory: FailureCategory.integrityError,
              recoveryHint:
                  'The downloaded payload is smaller than expected. Tap resume to complete the remaining bytes.',
            ),
          );
          return;
        }
      }
      if (!current.hasMergedAudio && actualSize > 0) {
        effectiveFinalSize = actualSize;
      }

      // 3. Merged stream size check (5% tolerance for container/codec differences)
      if (current.hasMergedAudio && current.fileSize > 0) {
        final expectedMin = (current.fileSize * 0.95).round();
        if (actualSize < expectedMin) {
          debugPrint(
            '[CompletionGate] Merged file too small: $actualSize < $expectedMin',
          );
          await _host.setTaskState(
            current.copyWith(
              status: DownloadStatus.failed,
              errorMessage:
                  'Merged file size mismatch: expected ~${current.fileSize}, got $actualSize',
              failureCategory: FailureCategory.mergeFailed,
              recoveryHint:
                  'The merged media file was smaller than expected. Tap Retry to remux.',
            ),
          );
          return;
        }
      }
    }

    var updatedTask = current;
    var sha256AlreadyVerified = false;
    if (current.expectedSha256 != null &&
        current.expectedSha256!.trim().isNotEmpty) {
      try {
        final file = File(current.localFilePath);
        // Skip SHA-256 for multi-file torrents where localFilePath is a directory.
        if (!Directory(current.localFilePath).existsSync() &&
            await file.exists()) {
          final digest = await Isolate.run(
            () => ChecksumService.sha256File(current.localFilePath),
          );
          final matches =
              digest.toLowerCase() == current.expectedSha256!.trim().toLowerCase();
          if (metrics != null) {
            metrics.checksumAlgorithm = 'SHA-256';
            metrics.checksumVerified = true;
            metrics.checksumPassed = matches;
          }
          if (!matches) {
            await _host.setTaskState(
              current.copyWith(
                status: DownloadStatus.failed,
                errorMessage:
                    'Checksum verification failed: expected ${current.expectedSha256}, got $digest',
                failureCategory: FailureCategory.integrityError,
                recoveryHint:
                    'The downloaded file failed SHA-256 verification. Tap Restart Download to re-fetch from the source.',
              ),
            );
            return;
          }
          sha256AlreadyVerified = true;
        }
      } catch (e) {
        debugPrint('[DMX] SHA-256 verification failed: $e');
        await _host.setTaskState(
          current.copyWith(
            status: DownloadStatus.failed,
            errorMessage: 'Checksum verification error: $e',
          ),
        );
        return;
      }
    } else if (_host.providerSettingsProvider.autoVerifyChecksum) {
      try {
        final file = File(current.localFilePath);
        if (!Directory(current.localFilePath).existsSync() &&
            await file.exists()) {
          final digest = await Isolate.run(
            () => ChecksumService.sha256File(current.localFilePath),
          );
          updatedTask = current.copyWith(expectedSha256: digest);
          await _host.setTaskState(updatedTask);
          current = updatedTask;

          if (metrics != null) {
            metrics.checksumAlgorithm = 'SHA-256';
            metrics.checksumVerified = true;
            metrics.checksumPassed = true;
          }
          sha256AlreadyVerified = true;
        }
      } catch (e) {
        debugPrint('[DMX] Auto-SHA-256 computation failed: $e');
      }
    }

    if (!current.isTorrent) {

      // 4. SHA-256 Checksum validation gate (skip if already computed & verified above)
      if (!sha256AlreadyVerified &&
          current.expectedSha256 != null &&
          current.expectedSha256!.trim().isNotEmpty) {
        final expectedHash = current.expectedSha256!.trim();
        final matches = await ChecksumService.verify(
          current.localFilePath,
          expectedHash,
          'sha256',
        );

        if (metrics != null) {
          metrics.checksumAlgorithm = 'SHA-256';
          metrics.checksumVerified = true;
          metrics.checksumPassed = matches;
        }

        if (!matches) {
          debugPrint(
            '[CompletionGate] SHA-256 mismatch for task ${current.id} at ${current.localFilePath}',
          );
          await _host.setTaskState(
            current.copyWith(
              status: DownloadStatus.failed,
              errorMessage:
                  'Integrity verification failed: computed checksum does not match expected SHA-256 hash.',
              failureCategory: FailureCategory.integrityError,
              recoveryHint:
                  'The downloaded file failed SHA-256 verification. Tap Restart Download to re-fetch from the source.',
            ),
          );
          return;
        }
      }
    }

    await _host.setTaskState(
      current.copyWith(
        clearError: true,
        clearStatusMessage: true,
        status: DownloadStatus.completed,
        fileSize: effectiveFinalSize,
        // FIX-B12: On torrent completion, compute totalFromFiles and use max(totalFromFiles, fileSize)
        downloadedBytes: current.isTorrent
            ? max(
                current.torrentFiles?.fold<int>(
                      0,
                      (s, f) =>
                          s + ((f['downloadedBytes'] as num?)?.toInt() ?? 0),
                    ) ??
                    effectiveFinalSize,
                effectiveFinalSize,
              )
            : (effectiveFinalSize > 0
                ? effectiveFinalSize
                : current.downloadedBytes.clamp(
                    0,
                    effectiveFinalSize > 0
                        ? effectiveFinalSize
                        : current.downloadedBytes,
                  )),

        speed: 0,
        eta: 0,
        clearChunkDetails: true,
        completedAt: now,
        updatedAt: now,
        torrentFiles: current.torrentFiles != null
            ? _host.markTorrentFilesCompleted(current.torrentFiles!)
            : null,
      ),
    );

    _sessionCachedTotalSize.remove(taskId);

    // H1: the DB has now committed `completed`, so the durable `.dmxdone`
    // completion marker written by the worker's _finalize has served its
    // crash-recovery purpose. Delete it best-effort so markers don't
    // accumulate across a long session (startup reconcile is the fallback).
    if (!current.isTorrent && current.tempFilePath.isNotEmpty) {
      try {
        final doneMarker = File('${current.tempFilePath}.dmxdone');
        if (await doneMarker.exists()) await doneMarker.delete();
      } catch (_) {}
    }

    // FIX-M6: Cleanup orphan audio sidecars after successful merge
    if (current.hasMergedAudio && current.tempFilePath.isNotEmpty) {
      await DownloadEngine.cleanupOrphanFiles(
        current.tempFilePath,
        mergeConfirmed: true,
      );
    }

    if (_host.providerSettingsProvider.vibration) {
      HapticFeedback.vibrate();
    }

    // FIX-INTEL: Record successful outcome on shared singleton
    SiteIntelligenceService.instance.recordOutcome(current.url, true);

    XdmAnnouncer.announce('${current.fileName} download complete');

    if (current.localFilePath.isNotEmpty) {
      unawaited(AndroidSystemBridge.scanMediaFile(current.localFilePath));
    }

    // Auto-unarchive completed archives when matching per-domain rule enables it.
    if (!current.isTorrent &&
        PostDownloadProcessor.isSupportedArchive(current.localFilePath)) {
      try {
        final rule = await DomainRuleStore().matchRule(current.url);
        if (rule != null && rule.autoUnarchive) {
          final extractResult = await PostDownloadProcessor.extractArchive(
            current.localFilePath,
            deleteArchiveOnSuccess: rule.deleteArchiveAfterExtract,
          );
          if (extractResult.error != null) {
            debugPrint(
              '[PostDownloadProcessor] Auto-unarchive failed for ${current.fileName}: ${extractResult.error}',
            );
          }
        }
      } catch (e) {
        debugPrint('[PostDownloadProcessor] Auto-unarchive error: $e');
      }
    }

    final finalPath = current.localFilePath.isNotEmpty
        ? current.localFilePath
        : p.join(current.savePath, current.fileName);
    final autoScanMedia = Platform.isAndroid
        ? (await AndroidSystemBridge.loadConfig()).autoScanMedia
        : false;
    if (Platform.isAndroid && autoScanMedia && finalPath.isNotEmpty) {
      if (current.isTorrent && Directory(finalPath).existsSync()) {
        // Multi-file torrent: finalPath is a directory — insert each file.
        final torrentDir = Directory(finalPath);
        try {
          await for (final entity in torrentDir.list(recursive: true)) {
            if (entity is! File) continue;
            final ext = p.extension(entity.path);
            if (ext == '.txt') continue;
            final mimeType = _mimeTypeFromExtension(ext);
            final mediaResult = await PermissionService().insertIntoMediaStore(
              p.basename(entity.path),
              mimeType,
              entity.path,
            );
            if (mediaResult == null) {
              try {
                unawaited(
                  _mediaChannel.invokeMethod('scanMedia', {
                    'path': entity.path,
                  }).catchError(
                      (e) => debugPrint('[DMX] scanMedia failed: $e')),
                );
              } catch (e) {
                debugPrint('Failed to scan media: $e');
              }
            }
          }
        } catch (e) {
          debugPrint('Failed to list or scan torrent directory: $e');
        }
      } else if (current.isTorrent && !File(finalPath).existsSync()) {
        // Single-file torrent: guessed name differs from actual metadata name.
        String actualFilePath = finalPath;
        String actualFileName = current.fileName;
        final torrentFiles = current.torrentFiles;
        if (torrentFiles != null && torrentFiles.isNotEmpty) {
          final targetRelName = torrentFiles.first['name'] as String?;
          if (targetRelName != null && targetRelName.isNotEmpty) {
            final canonicalSave = p.canonicalize(current.savePath);
            final candidate = p.canonicalize(
              p.join(current.savePath, targetRelName),
            );
            // SECURITY: only follow the name if it stays inside savePath.
            if (p.isWithin(canonicalSave, candidate) &&
                File(candidate).existsSync()) {
              actualFilePath = candidate;
              actualFileName = p.basename(candidate);
            }
          }
        }
        if (!File(actualFilePath).existsSync()) {
          final saveDir = Directory(current.savePath);
          if (saveDir.existsSync()) {
            await for (final entity in saveDir.list(recursive: false)) {
              if (entity is File &&
                  p.extension(entity.path) == p.extension(finalPath)) {
                actualFilePath = entity.path;
                actualFileName = p.basename(entity.path);
                break;
              }
            }
          }
        }
        final mimeType = _mimeTypeFromExtension(p.extension(actualFileName));
        final mediaResult = await PermissionService().insertIntoMediaStore(
          actualFileName,
          mimeType,
          actualFilePath,
        );
        if (mediaResult == null) {
          try {
            unawaited(
              _mediaChannel.invokeMethod('scanMedia', {
                'path': actualFilePath
              }).catchError((e) => debugPrint('[DMX] scanMedia failed: $e')),
            );
          } catch (e) {
            debugPrint('Failed to scan media: $e');
          }
        }
      } else {
        // HTTP download: original behavior.
        final mimeType = _mimeTypeFromExtension(p.extension(current.fileName));
        final mediaResult = await PermissionService().insertIntoMediaStore(
          current.fileName,
          mimeType,
          finalPath,
        );
        if (mediaResult == null) {
          try {
            unawaited(
              _mediaChannel
                  .invokeMethod('scanMedia', {'path': finalPath}).catchError(
                      (e) => debugPrint('[DMX] scanMedia failed: $e')),
            );
          } catch (e) {
            debugPrint('Failed to scan media: $e');
          }
        }
      }
    }

    _host.notifications.showComplete(current, notificationId);
    // FIX-2.1: Clean up per-task maps on completion
    _cleanupTaskState(current.id);
  }

  /// Execute the download retry loop with parallel video/audio downloads.
  Future<void> _executeDownload(
    DownloadTask task,
    int runtimeThreadCount,
    String cookieString,
    int notificationId,
    bool isAutoName,
    bool hasAudio,
    String? audioTempPath,
    bool isYoutube,
    int videoTransferSize,
    int? torrentId,
    CancelToken cancelToken,
  ) async {
    // FIX-1.5: Guard _executeDownload early return if task was removed or completed
    final liveTask = _host.findTaskById(task.id);
    if (liveTask == null || liveTask.status == DownloadStatus.completed) {
      return;
    }
    // FIX-AUDIT-B2: Clear one-shot flag at start of each download attempt
    _host.resumeRejectionRestarts.remove(task.id);
    final streamThreadCount = runtimeThreadCount;
    task = liveTask;

    final analysis = SiteIntelligenceService().analyzeUrl(task.url);

    // FIX(B-5): Reset audioProgress to 0.0 when retrying download after failure
    if (task.mergedAudioUrl != null && task.status == DownloadStatus.failed) {
      task = task.copyWith(audioProgress: 0.0);
      await _host.setTaskState(task);
    }

    // FIX H-7: Validate state file integrity before retry loop (A-2)
    final scopedStatePath =
        StateStore.pathFor(task.tempFilePath, taskId: task.id);
    final stateFile = File(scopedStatePath).existsSync()
        ? File(scopedStatePath)
        : File('${task.tempFilePath}.dmxstate');
    if (await stateFile.exists()) {
      try {
        final content = await stateFile.readAsString();
        jsonDecode(content); // throws on corrupt JSON
      } catch (e) {
        debugPrint('[DMX] H-7 FIX: Corrupt .dmxstate detected, deleting.');
        try {
          await stateFile.delete();
        } catch (e, st) {
          LoggingService.logger('DownloadOrchestrator')
              .warning('Operation failed', e, st);
        }
        task = task.copyWith(
          downloadedBytes: 0,
          clearChunkDetails: true,
        );
        await _host.setTaskState(task);
      }
    }

    final maxRetries = _host.providerSettingsProvider.autoRetryEnabled
        ? _host.providerSettingsProvider.maxRetries
        : 0;
    int attempt = 0;

    // Track effective thread count and TTFB in metrics
    _host.downloadMetrics[task.id]?.effectiveThreads = runtimeThreadCount;
    int? ttfbTimestamp;

    final ext = p.extension(task.localFilePath).isNotEmpty
        ? p.extension(task.localFilePath)
        : '.mp4';
    final videoOnlyPath =
        '${p.withoutExtension(task.localFilePath)}_video_only$ext';
    if (File(videoOnlyPath).existsSync() &&
        !File(task.localFilePath).existsSync()) {
      try {
        await File(videoOnlyPath).rename(task.localFilePath);
      } catch (e, st) {
        LoggingService.logger('DownloadOrchestrator')
            .warning('Operation failed', e, st);
      }
    }

    int videoBytesFromDisk;
    final hasStateFile = await File(scopedStatePath).exists() ||
        await File('${task.tempFilePath}.dmxstate').exists();

    if (task.threadCount > 1) {
      // Pre-allocated file length is meaningless without the state file.
      videoBytesFromDisk = hasStateFile
          ? await _readDmxStateBytes(task.tempFilePath,
              threadCount: task.threadCount, taskId: task.id)
          : 0;
    } else {
      final tempFile = File(task.tempFilePath);
      videoBytesFromDisk = tempFile.existsSync() ? await tempFile.length() : 0;
    }

    // Also fix audio bytes — same pre-allocation issue applies
    int audioBytesFromDisk = 0;
    final effectiveAudioPath = audioTempPath ?? '${task.tempFilePath}.audio';
    if (task.mergedAudioUrl != null && task.mergedAudioUrl!.isNotEmpty) {
      // FIX-AUDIO-INIT: Load audio state explicitly from StateStore and verify against disk
      final audioThreadCount = max(1, task.audioThreadCount);
      final audioStateResult = await StateStore.loadOrCreate(
        effectiveAudioPath,
        url: task.mergedAudioUrl!,
        threadCount: audioThreadCount,
        knownFileSize: task.audioSize,
        taskId: task.id,
      );
      final stateAudioBytes = audioStateResult.state.downloadedBytes;
      final diskAudioBytes = await actualDownloadedBytes(
        effectiveAudioPath,
        threadCount: audioThreadCount,
        taskId: task.id,
      );
      audioBytesFromDisk = min(stateAudioBytes, diskAudioBytes);
      if (diskAudioBytes == 0 && stateAudioBytes > 0) {
        audioBytesFromDisk = 0;
      }
      final freshProgress = task.audioSize > 0
          ? (audioBytesFromDisk / task.audioSize).clamp(0.0, 1.0)
          : (task.audioProgress > 0 ? task.audioProgress : 0.0);
      task = task.copyWith(
        audioProgress: freshProgress,
        audioDownloadedBytes: audioBytesFromDisk,
      );
      await _host.setTaskState(task);
    }
    int audioBytesSoFar = audioBytesFromDisk;
    bool audioDone = false; // FIX-02: Track audio stream completion state

    int videoBytesSoFar = videoBytesFromDisk; // FIX-B1
    // FIX-B8: Speed resets on resume — speed is a live metric, not persisted.
    double audioSpeedNow = 0.0;
    double videoSpeedNow = 0.0;
    int videoSizeSoFar = videoTransferSize;

    void pushCombinedProgress({
      List<ChunkDetail>? chunkDetailsOverride,
      bool? supportsResumeOverride,
      List<Map<String, dynamic>>? torrentFilesOverride,
      String? fileNameOverride,
      String? localFilePathOverride,
      String? tempFilePathOverride,
      String? categoryOverride,
      String? statusMessageOverride,
      CycleState? cycleStateOverride,
    }) {
      // FIX-BG-08: When backgrounded, still update the in-memory task model so
      // stats are current the moment the app returns to foreground. Only skip
      // the microtask scheduling (and thus notifyListeners). Previously the
      // entire function returned early on background, leaving zeros in the task
      // model that the UI would show for the first few frames after resuming.
      final isBackground =
          !DownloadEngine.appInForeground || PowerMonitor.screenOff;
      // FIX-AUDIT-10: Microtask coalescing guard to prevent interleaved reads
      if (_pushScheduled[task.id] == true) return;
      _pushScheduled[task.id] = true;
      scheduleMicrotask(() {
        if (_host.providerDisposed) return;
        try {
          final index = _host.providerTasks.indexWhere((t) => t.id == task.id);
          if (index == -1) return;
          final base = _host.providerTasks[index];

          // FIX-MERGE-5: Guard pushCombinedProgress against cancelled tasks
          if (base.status != DownloadStatus.downloading) return;

          int torrentDerivedSize = 0;
          if (base.isTorrent) {
            final files = torrentFilesOverride ?? base.torrentFiles;
            if (files != null && files.isNotEmpty) {
              torrentDerivedSize = files
                  .where((f) => isTorrentFileSelected(f))
                  .fold<int>(
                      0, (s, f) => s + ((f['length'] as num?)?.toInt() ?? 0));
            }
            if (torrentDerivedSize == 0) {
              final tid = _host.providerTorrentIds[task.id] ??
                  TorrentService.idForSource(task.url);
              if (tid != null) {
                final stats = TorrentService.latestStats[tid];
                if (stats != null && stats.totalWanted > 0) {
                  torrentDerivedSize = stats.totalWanted;
                }
              }
            }
          }

          // FIX YT-S1: When both runtime sizes are unknown, subtract audioSize
          // from fileSize to avoid double-counting the audio contribution.
          // Prefer live engine size → persisted videoStreamSize → derived → fileSize.
          final effectiveVideoSize = base.isTorrent && torrentDerivedSize > 0
              ? torrentDerivedSize
              : (videoSizeSoFar > 0
                  ? videoSizeSoFar
                  : (base.videoStreamSize > 0
                      ? base.videoStreamSize
                      : (videoTransferSize > 0
                          ? videoTransferSize
                          : (hasAudio && base.audioSize > 0
                              ? (base.fileSize - base.audioSize)
                                  .clamp(0, base.fileSize)
                              : base.fileSize))));
          // FIX-2: When audioSize is still unknown, use the larger of
          // audioBytesSoFar and the task's stored audioDownloadedBytes so
          // the denominator doesn't shrink between ticks.  Once the engine
          // reports the real size the task field is updated and this
          // fallback is no longer reached.
          // Use the live audioBytesSoFar first (updated on every audio tick),
          // then fall back to the persisted audioDownloadedBytes, then 0.
          final audioContribution = hasAudio
              ? (base.audioSize > 0
                  ? base.audioSize
                  : base.audioDownloadedBytes)
              : 0;
          var calculatedTotal = effectiveVideoSize + audioContribution;
          if (!base.isTorrent &&
              base.fileSize > 0 &&
              calculatedTotal > base.fileSize) {
            calculatedTotal = base.fileSize;
          }
          final cachedMax = _sessionCachedTotalSize[task.id] ?? 0;
          final int totalSize;
          if (calculatedTotal > cachedMax) {
            totalSize = calculatedTotal;
            _sessionCachedTotalSize[task.id] = calculatedTotal;
          } else {
            totalSize =
                cachedMax > 0 ? cachedMax : calculatedTotal; // never shrink
          }

          // FIX-09: Clamp numerator totalDownloaded
          final totalDownloaded = (audioBytesSoFar + videoBytesSoFar).clamp(0,
              totalSize > 0 ? totalSize : (audioBytesSoFar + videoBytesSoFar));
          final instantSpeed = audioSpeedNow + videoSpeedNow;
          final speedQueue =
              _host.speedHistories.putIfAbsent(task.id, () => Queue<double>());
          speedQueue.add(instantSpeed);
          if (speedQueue.length > 20) speedQueue.removeFirst();
          final combinedSpeed = speedQueue.isNotEmpty
              ? speedQueue.reduce((a, b) => a + b) / speedQueue.length
              : instantSpeed;

          // An ETA is only meaningful while the speed behind it is. Past a sane
          // horizon it stops being an estimate and becomes noise dressed up as
          // one: a single near-zero sample is what rendered "390024h 6m".
          const maxSaneEtaSeconds = 30 * 24 * 60 * 60;
          int? calculatedEta;
          if (combinedSpeed.isFinite &&
              combinedSpeed > 0 &&
              totalSize > totalDownloaded) {
            final remainingBytes = max(0, totalSize - totalDownloaded);
            final rawEtaSeconds = remainingBytes / combinedSpeed;
            if (rawEtaSeconds.isFinite &&
                rawEtaSeconds >= 1 &&
                rawEtaSeconds <= maxSaneEtaSeconds) {
              final rawEta = rawEtaSeconds.round();
              final prevEta = base.eta;
              // Smooth only while the new and previous estimates agree to within
              // a factor of four. Beyond that the rate has genuinely changed, and
              // blending 70% of the stale value in would let one bad sample
              // dominate the readout for hundreds of ticks.
              if (prevEta != null &&
                  prevEta > 0 &&
                  prevEta <= maxSaneEtaSeconds &&
                  rawEta < prevEta * 4 &&
                  prevEta < rawEta * 4) {
                calculatedEta = ((0.3 * rawEta) + (0.7 * prevEta)).round();
              } else {
                calculatedEta = rawEta;
              }
            }
          }

          // FIX YT-S2: When audioSize is unknown, estimate progress from the
          // ratio of audio bytes to the total audio contribution so the bar
          // actually moves during the session.
          final computedAudioProgress = audioDone
              ? 1.0
              : ((hasAudio && base.audioSize > 0)
                  ? (audioBytesSoFar / base.audioSize).clamp(0.0, 1.0)
                  : (hasAudio && audioBytesSoFar > 0 && audioContribution > 0
                      ? (audioBytesSoFar / audioContribution).clamp(0.0, 0.95)
                      : base.audioProgress));

          // Once real bytes are actively transferring, ensure the task status
          // is promoted out of queued/waiting and any stale updatingLinks or
          // urlExpired state is cleared so the UI always shows Downloading.
          final bool isActivelyTransferring = !base.isMergeInProgress &&
              (combinedSpeed > 0 ||
                  cycleStateOverride == CycleState.downloading);
          final DownloadStatus effectiveStatus =
              (isActivelyTransferring && base.status == DownloadStatus.queued)
                  ? DownloadStatus.downloading
                  : base.status;
          final CycleState? effectiveCycleState = base.isMergeInProgress
              ? null
              : (isActivelyTransferring &&
                      cycleStateOverride != CycleState.verifying &&
                      cycleStateOverride != CycleState.merging
                  ? CycleState.downloading
                  : cycleStateOverride);

          final updated = base.copyWith(
            status: effectiveStatus,
            fileName: fileNameOverride ?? base.fileName,
            localFilePath: localFilePathOverride ?? base.localFilePath,
            tempFilePath: tempFilePathOverride ?? base.tempFilePath,
            category: categoryOverride ?? base.category,
            fileSize: totalSize,
            // FIX-B1: Store ONLY video bytes in downloadedBytes for tasks with audio
            downloadedBytes: hasAudio ? videoBytesSoFar : totalDownloaded,
            audioProgress: computedAudioProgress, // FIX-B14
            speed: combinedSpeed,
            eta: calculatedEta,
            clearEta: calculatedEta == null,
            chunkDetails: (!hasAudio &&
                    chunkDetailsOverride != null &&
                    chunkDetailsOverride.isNotEmpty)
                ? chunkDetailsOverride
                : null,
            supportsResume: supportsResumeOverride ?? base.supportsResume,
            torrentFiles: torrentFilesOverride ?? base.torrentFiles,
            // Merge owns the cycle state once it starts, so a trailing engine
            // tick must not reset it back to downloading.
            cycleState: effectiveCycleState,
            clearPauseReason: isActivelyTransferring,
            clearError: isActivelyTransferring,
            clearFailureCategory: isActivelyTransferring,
            clearRecoveryHint: isActivelyTransferring,
            statusMessage: (statusMessageOverride == 'Completed' &&
                    hasAudio &&
                    audioBytesSoFar < audioContribution)
                ? null
                : statusMessageOverride,
            clearStatusMessage: (statusMessageOverride == 'Completed' &&
                hasAudio &&
                audioBytesSoFar < audioContribution),
          );

          final bool lifecyclePromoted = base.status != updated.status ||
              base.cycleState != updated.cycleState ||
              base.pauseReason != updated.pauseReason;
          final bool hasNewlyResolvedMetadata =
              (base.fileSize <= 0 && updated.fileSize > 0) ||
                  ((base.torrentFiles == null || base.torrentFiles!.isEmpty) &&
                      (updated.torrentFiles != null &&
                          updated.torrentFiles!.isNotEmpty)) ||
                  (base.fileName != updated.fileName);

          if (hasNewlyResolvedMetadata || lifecyclePromoted) {
            unawaited(_host.setTaskState(updated).catchError((e) => debugPrint(
                '[DMX] setTaskState failed on metadata update: $e')));
          }

          final now = DateTime.now().millisecondsSinceEpoch;
          final lastUpdate = _host.lastProgressUpdateTimes[task.id] ?? 0;
          final throttleMs = PowerMonitor.screenOff
              ? 30000
              : (DownloadEngine.isInBackground ? 5000 : 250);
          if (now - lastUpdate >= throttleMs || lifecyclePromoted) {
            _host.lastProgressUpdateTimes[task.id] = now;
            _host.updateProgressTask(updated);
            // FIX-BG-08: Skip UI notify when backgrounded but still write model
            if (!isBackground) {
              _host.pushProgressTick(task.id, updated.progress, updated.speed);
              _host.providerNotifyListeners();

              final progressPercent = totalSize > 0
                  ? ((totalDownloaded / totalSize) * 100).round().clamp(0, 100)
                  : 0;
              _host.notifications.showProgress(
                notificationId: notificationId,
                title: updated.fileName,
                progressPercent: progressPercent,
                speed: updated.speedFormatted,
                eta: updated.etaFormatted,
                payload: _host.notifications.opaqueHandleFor(task.id),
              );
              unawaited(BackgroundService.sendHeartbeat().catchError(
                  (e) => debugPrint('[DMX] sendHeartbeat failed: $e')));
            }
          } else {
            _host.updateProgressTask(updated);
            if (!isBackground) {
              _host.pushProgressTick(task.id, updated.progress, updated.speed);
            }
            _host.pendingProgressUpdates.add(task.id);
          }
          // Throttled progress telemetry for the home-screen widget; the
          // provider debounces and the bridge throttles further.
          _host.updateTelemetryWidget();
        } finally {
          _pushScheduled[task.id] = false;
        }
      });
    }

    StreamSubscription? cancelSub;
    CancelToken? activeVideoCancelToken;
    CancelToken? activeAudioCancelToken;

    cancelSub = cancelToken.whenCancel.asStream().listen((_) {
      final v = activeVideoCancelToken;
      final a = activeAudioCancelToken;
      final reason = cancelToken.cancelError?.message ?? 'cancelled';
      if (v != null && !v.isCancelled) {
        try {
          v.cancel(reason);
        } catch (_) {}
      }
      if (a != null && !a.isCancelled) {
        try {
          a.cancel(reason);
        } catch (_) {}
      }
    });

    // FIX A-3: Early-exit merge path before retry loop when both streams exist and are complete
    if (hasAudio) {
      final videoFile = File(task.tempFilePath);
      final audioFile = File(effectiveAudioPath);
      if (await videoFile.exists() && await audioFile.exists()) {
        try {
          final videoLen = await actualDownloadedBytes(
            task.tempFilePath,
            threadCount: task.threadCount,
            taskId: task.id,
          );
          final audioLen = await actualDownloadedBytes(
            effectiveAudioPath,
            threadCount: max(1, task.audioThreadCount),
            taskId: task.id,
          );
          // FIX(YT-2): When videoTransferSize is unknown (0), use a minimum threshold
          // to avoid merging incomplete video. Require at least 1KB for video.
          final expectedVideo =
              videoTransferSize > 0 ? videoTransferSize : 1024;
          final expectedAudio = task.audioSize > 0 ? task.audioSize : 1;
          // M4: When the video transfer size is unknown, the 1KB heuristic
          // must not be trusted alone — a pre-allocated temp file reports its
          // full length. Require a .dmxstate so the byte count is proven.
          final videoSizeProven = videoTransferSize > 0 ||
              await File(StateStore.pathFor(task.tempFilePath, taskId: task.id))
                  .exists() ||
              await File('${task.tempFilePath}.dmxstate').exists();
          if (videoSizeProven &&
              videoLen >= expectedVideo &&
              audioLen >= expectedAudio) {
            debugPrint(
                '[DMX] FIX A-3: Both streams complete. Merge-only path.');
            await _host.setTaskState(task.copyWith(
              statusMessage: DownloadStatusMessages.merging,
              cycleState: CycleState.merging,
            ));
            final merged = await _mergeAudioVideo(task.id, effectiveAudioPath);
            if (cancelToken.isCancelled) return;
            if (merged) {
              await _finalizeDownload(task.id, notificationId);
              return;
            }
          }
        } catch (e) {
          debugPrint('[DMX] Fast-path merge failed with exception: $e');
          await _host.setTaskState(task.copyWith(
            status: DownloadStatus.failed,
            errorMessage: 'Pre-merge stream check failed: $e',
            statusMessage: DownloadStatusMessages.ffmpegMergeFailed,
          ));
          return;
        }
      }
    }

    try {
      while (true) {
        attempt++;

        final videoCancelToken = CancelToken();
        final audioCancelToken = CancelToken();
        activeVideoCancelToken = videoCancelToken;
        activeAudioCancelToken = audioCancelToken;
        _host.orchestratorTokens[task.id] =
            (video: videoCancelToken, audio: audioCancelToken);

        try {
          Future<void> runAudio() async {
            final liveAudioTask = _host.findTaskById(task.id);
            if (liveAudioTask == null) return;
            final liveHasAudio = !liveAudioTask.isTorrent &&
                !HlsDashDownloader.isHlsOrDashUrl(liveAudioTask.url) &&
                liveAudioTask.mergedAudioUrl != null &&
                liveAudioTask.mergedAudioUrl!.isNotEmpty;
            if (!liveHasAudio) return;
            final liveAudioTempPath =
                audioTempPath ?? '${liveAudioTask.tempFilePath}.audio';
            final liveAudioSize = liveAudioTask.audioSize;

            final audioFile = File(liveAudioTempPath);
            final audioExists = await audioFile.exists();
            final audioLen = audioExists
                ? await actualDownloadedBytes(
                    liveAudioTempPath,
                    threadCount: max(1, liveAudioTask.audioThreadCount),
                    taskId: liveAudioTask.id,
                  )
                : 0;

            // FIX(YT-4): Only treat audio as complete when:
            // 1. Progress hit 1.0 (exact stream completion), OR
            // 2. Audio exists on disk AND size is known AND bytes >= expected size.
            // When size is unknown (0), we CANNOT declare complete from file alone —
            // rely on audioProgress only. This prevents merging truncated audio.
            final isAudioComplete =
                // Normal: known size and enough bytes on disk
                (audioExists &&
                        audioLen > 0 &&
                        liveAudioSize > 0 &&
                        audioLen >= liveAudioSize) ||
                    // Progress explicitly hit 1.0
                    (audioExists &&
                        audioLen > 0 &&
                        liveAudioTask.audioProgress >= 1.0) ||
                    // Unknown size: require explicit .dmxdone marker or progress >= 0.99
                    // (a .dmxstate file exists even for 1% paused downloads, so never treat it as complete).
                    (audioExists &&
                        audioLen > 0 &&
                        liveAudioSize <= 0 &&
                        (await File('$liveAudioTempPath.dmxdone').exists() ||
                            liveAudioTask.audioProgress >= 0.99));
            if (isAudioComplete) {
              debugPrint(
                  '[DMX-FIX-05] Audio stream complete ($audioLen / $liveAudioSize bytes)');
            }

            if (isAudioComplete) {
              debugPrint(
                '[DMX] Audio stream already complete ($audioLen bytes, progress: ${liveAudioTask.audioProgress}). Skipping audio re-download.',
              );
              audioDone = true;
              audioBytesSoFar = liveAudioSize > 0 ? liveAudioSize : audioLen;
              audioSpeedNow = 0.0;
              final idx = _host.providerTasks.indexWhere(
                (x) => x.id == task.id,
              );
              if (idx != -1) {
                _host.providerTasks[idx] = _host.providerTasks[idx].copyWith(
                  audioProgress: 1.0,
                );
                _host.updateProgressTask(_host.providerTasks[idx]);
              }
              pushCombinedProgress();
              return;
            }

            // FIX-C3: Validate audio file integrity before resume.
            // If the audio file on disk is shorter than what the recorded audioProgress
            // implies, the file is corrupted or truncated — reset progress and delete it.
            if (audioExists &&
                liveAudioTask.audioProgress > 0 &&
                liveAudioSize > 0) {
              final expectedBytes =
                  (liveAudioTask.audioProgress * liveAudioSize).toInt();
              if (audioLen < expectedBytes) {
                debugPrint(
                  '[DMX] Audio file shorter than recorded progress '
                  '($audioLen < $expectedBytes bytes), resetting audio progress',
                );
                final idx =
                    _host.providerTasks.indexWhere((x) => x.id == task.id);
                if (idx != -1) {
                  _host.providerTasks[idx] = _host.providerTasks[idx].copyWith(
                    audioProgress: 0.0,
                    audioDownloadedBytes: 0,
                  );
                  _host.updateProgressTask(_host.providerTasks[idx]);
                }
                // Delete the corrupted audio file and its sidecar state so it's re-downloaded cleanly.
                for (final stale in [
                  liveAudioTempPath,
                  StateStore.pathFor(liveAudioTempPath, taskId: task.id),
                  StateStore.journalPathFor(liveAudioTempPath, taskId: task.id),
                  '$liveAudioTempPath.dmxstate',
                  '$liveAudioTempPath.journal',
                  '$liveAudioTempPath.dmxdone',
                ]) {
                  try {
                    final sf = File(stale);
                    if (await sf.exists()) await sf.delete();
                  } catch (e, st) {
                    LoggingService.logger('DownloadOrchestrator')
                        .warning('Audio stale cleanup failed', e, st);
                  }
                }
              }
            }

            final resolvedAudioThreads = liveAudioSize <= 0
                ? 2
                : liveAudioSize < 5 * 1024 * 1024
                    ? 1
                    : liveAudioSize < 50 * 1024 * 1024
                        ? 2
                        : min(4, liveAudioSize > 200 * 1024 * 1024 ? 4 : 3);

            // FIX-AUDIO-THREADS: Persist the actual thread count used for the audio
            // stream so pause/resume/validate always reads the correct state layout.
            final liveTaskForThreads = _host.findTaskById(task.id);
            if (liveTaskForThreads != null &&
                liveTaskForThreads.audioThreadCount != resolvedAudioThreads) {
              await _host.setTaskState(
                liveTaskForThreads.copyWith(
                    audioThreadCount: resolvedAudioThreads),
              );
            }

            final audioTaskIdx =
                _host.providerTasks.indexWhere((x) => x.id == task.id);
            if (audioTaskIdx != -1) {
              final audioTask = _host.providerTasks[audioTaskIdx];
              // BUG 6 FIX: Preserve recorded audioThreadCount if already set > 0
              final stateThreadCount = audioTask.audioThreadCount > 0
                  ? audioTask.audioThreadCount
                  : resolvedAudioThreads;
              await _host.setTaskState(
                audioTask.copyWith(audioThreadCount: stateThreadCount),
              );
            }

            debugPrint(
                '[DMX] Parallel download: starting audio stream ($resolvedAudioThreads threads).');
            final audioReferer = analysis.profile?.requiresReferer == true
                ? (analysis.profile?.refererValue ??
                    liveAudioTask.mergedAudioUrl)
                : (isYoutube
                    ? (task.downloadPageUrl ?? 'https://www.youtube.com/')
                    : null);

            // FIX-M2: Write itag sidecar at audio download start
            final audioItag = Uri.tryParse(liveAudioTask.mergedAudioUrl ?? '')
                ?.queryParameters['itag'];
            if (audioItag != null) {
              try {
                await File('$liveAudioTempPath.itag').writeAsString(audioItag);
              } catch (e, st) {
                LoggingService.logger('DownloadOrchestrator')
                    .warning('Operation failed', e, st);
              }
            }

            int resolvedLiveAudioSize = liveAudioSize;
            if (resolvedLiveAudioSize <= 0 &&
                liveAudioTask.mergedAudioUrl != null) {
              try {
                final dioProbe = Dio();
                final headResp = await dioProbe.head(
                  liveAudioTask.mergedAudioUrl!,
                  options: Options(
                    headers: {
                      if (cookieString.isNotEmpty) 'Cookie': cookieString,
                      if (YoutubeService.oauthToken != null)
                        'Authorization': 'Bearer ${YoutubeService.oauthToken}',
                    },
                    followRedirects: true,
                    validateStatus: (s) => s != null && s < 400,
                  ),
                );
                final lenStr =
                    headResp.headers.value(Headers.contentLengthHeader);
                final probedLen = int.tryParse(lenStr ?? '');
                if (probedLen != null && probedLen > 0) {
                  resolvedLiveAudioSize = probedLen;
                  final idx =
                      _host.providerTasks.indexWhere((x) => x.id == task.id);
                  if (idx != -1) {
                    final updated =
                        _host.providerTasks[idx].copyWith(audioSize: probedLen);
                    _host.providerTasks[idx] = updated;
                    _host.updateProgressTask(updated);
                    unawaited(_host.providerDatabaseService
                        .saveTask(updated)
                        .catchError((_) {}));
                  }
                }
              } catch (e) {
                debugPrint('[DMX] Probing counterpart audio size failed: $e');
              }
            }

            await _host.downloadEngine.download(
              taskId: task.id,
              url: liveAudioTask.mergedAudioUrl!,
              tempFilePath: liveAudioTempPath,
              localFilePath: liveAudioTempPath,
              knownFileSize: resolvedLiveAudioSize,
              supportsResume: true,
              cancelToken: audioCancelToken,
              cookies: cookieString,
              oauthToken: YoutubeService.oauthToken,
              threadCount: resolvedAudioThreads,
              adaptiveThreads: _host.providerSettingsProvider.adaptiveThreads,
              speedLimitKbps: task.speedLimitKbps,
              ytStreamKind: YtStreamKind.audio,
              ytCounterpartSize: videoTransferSize,
              ytCounterpartDownloadedBytes: videoBytesSoFar,
              onProgress: (progress) {
                if (audioCancelToken.isCancelled || cancelToken.isCancelled) {
                  return;
                }
                final t = _host.findTaskById(task.id);
                if (t == null || t.status != DownloadStatus.downloading) return;
                audioBytesSoFar = progress.downloadedBytes;
                audioSpeedNow = progress.speed;
                // FIX-YT-01: Use engine-reported fileSize; fall back to byte-count heuristic
                final size = t.audioSize > 0 ? t.audioSize : progress.fileSize;
                // FIX-AUDIO-SIZE: keep audioBytesSoFar consistent when audioSize
                // resolves mid-session so pushCombinedProgress denominator is correct.
                if (size > 0 && audioBytesSoFar > size) {
                  audioBytesSoFar = size;
                }

                // FIX YT-01b: Propagate discovered audio size back to task
                if (t.audioSize == 0 && progress.fileSize > 0) {
                  final idx =
                      _host.providerTasks.indexWhere((x) => x.id == task.id);
                  if (idx != -1) {
                    final updated = _host.providerTasks[idx].copyWith(
                      audioSize: progress.fileSize,
                    );
                    _host.providerTasks[idx] = updated;
                    // H3: Persist the discovered audio size immediately so a
                    // crash doesn't leave audioSize == 0 across a restart
                    // (which would corrupt the combined size denominator).
                    unawaited(
                      _host.providerDatabaseService
                          .saveTask(updated)
                          .catchError((e) => debugPrint(
                              '[DMX] saveTask failed on audio size discovery: $e')),
                    );
                  }
                }

                final idx = _host.providerTasks.indexWhere(
                  (x) => x.id == task.id,
                );
                if (idx != -1) {
                  _host.providerTasks[idx] = _host.providerTasks[idx].copyWith(
                    audioDownloadedBytes: progress.downloadedBytes,
                    audioSize:
                        size > 0 ? size : _host.providerTasks[idx].audioSize,
                    // FIX-H1: Persist audio fraction on every tick
                    audioProgress: size > 0
                        ? (progress.downloadedBytes / size).clamp(0.0, 1.0)
                        : _host.providerTasks[idx].audioProgress,
                  );
                  _host.updateProgressTask(_host.providerTasks[idx]);
                }
                pushCombinedProgress(
                  statusMessageOverride: progress.statusMessage,
                );
// REPLACE:
                // FIX-AUDIT-A1: Persist audio progress to sidecar at 2s intervals per-task
                final audioNow = DateTime.now().millisecondsSinceEpoch;
                final lastSave = _lastAudioStateSaveMs[task.id] ?? 0;
                if (audioNow - lastSave >= 2000) {
                  _lastAudioStateSaveMs[task.id] = audioNow;
                  // HttpTransferJob already persists authoritative multi-thread chunk state
                  // to task-scoped StateStore; only persist the task row to DB here so we
                  // never clobber multi-thread resume metadata with a legacy single-thread sidecar.
                  // FIX-AUDIO-DB: also persist the task row so a crash does not
                  // lose audioDownloadedBytes/audioProgress in the DB.
                  final audioDbIdx =
                      _host.providerTasks.indexWhere((x) => x.id == task.id);
                  if (audioDbIdx != -1) {
                    unawaited(_host
                        .setTaskState(_host.providerTasks[audioDbIdx])
                        .catchError((e) => debugPrint(
                            '[DMX] setTaskState failed for audio: $e')));
                  }
                }
              },
              speedLimitBytesPerSecond: () {
                final current = _host.findTaskById(task.id);
                if (current != null && current.speedLimitKbps > 0) {
                  return current.speedLimitKbps * 125;
                }
                return _host.effectiveSpeedLimit();
              },
              activeDownloadCount: () => _host.downloadingTasksCount,
              customUserAgent: analysis.profile?.needsBrowserUserAgent == true
                  ? _host.providerSettingsProvider.customUserAgent
                  : _host.providerSettingsProvider.customUserAgent,
              referer: audioReferer,
              isNameAutoGenerated: false,
            );

            if (!await audioFile.exists()) {
              throw Exception(
                'Audio file not found after download: $liveAudioTempPath',
              );
            }
            final downloadedAudioLen = await audioFile.length();
            debugPrint(
              '[DMX] Audio download complete: $effectiveAudioPath ($downloadedAudioLen bytes)',
            );
            if (downloadedAudioLen == 0) {
              throw Exception('Audio file is empty: $effectiveAudioPath');
            }
            // FIX-AUDIO-CLAMP: never report more audio bytes than actually on disk.
            audioBytesSoFar = task.audioSize > 0
                ? task.audioSize.clamp(0, downloadedAudioLen).toInt()
                : downloadedAudioLen;
            audioSpeedNow = 0.0;

            final liveTask = _host.findTaskById(task.id);
            if (liveTask == null ||
                liveTask.status != DownloadStatus.downloading) {
              debugPrint(
                  '[DMX] runAudio: task no longer downloading, skipping audioProgress update');
              return;
            }

            // Only mark audioDone = true when disk length confirms completeness;
            // never mark truncated audio complete or inflate its byte count.
            if (task.audioSize > 0 && downloadedAudioLen < task.audioSize) {
              audioDone = false;
              audioBytesSoFar = downloadedAudioLen;
              final frac =
                  (downloadedAudioLen / task.audioSize).clamp(0.0, 1.0);
              final idx =
                  _host.providerTasks.indexWhere((x) => x.id == task.id);
              if (idx != -1) {
                _host.providerTasks[idx] = _host.providerTasks[idx].copyWith(
                  audioProgress: frac,
                  audioDownloadedBytes: downloadedAudioLen,
                );
                _host.updateProgressTask(_host.providerTasks[idx]);
              }
              throw Exception(
                'Audio stream truncated ($downloadedAudioLen / ${task.audioSize} bytes)',
              );
            } else {
              audioDone = true;
              audioBytesSoFar = max(
                audioBytesSoFar,
                task.audioSize > 0 ? task.audioSize : downloadedAudioLen,
              );
              final idx =
                  _host.providerTasks.indexWhere((x) => x.id == task.id);
              if (idx != -1) {
                _host.providerTasks[idx] =
                    _host.providerTasks[idx].copyWith(audioProgress: 1.0);
                _host.updateProgressTask(_host.providerTasks[idx]);
              }
            }

            // Explicit audio state flush
            try {
              final scopedAudioStatePath =
                  StateStore.pathFor(liveAudioTempPath, taskId: task.id);
              final audioStateFile = File(scopedAudioStatePath).existsSync()
                  ? File(scopedAudioStatePath)
                  : File('$liveAudioTempPath.dmxstate');
              if (await audioStateFile.exists()) {
                final content = await audioStateFile.readAsString();
                final decoded = jsonDecode(content);
                if (decoded is Map) {
                  decoded['downloadedBytes'] = audioBytesSoFar;
                  await audioStateFile.writeAsString(jsonEncode(decoded),
                      flush: true);
                }
              }
            } catch (e, st) {
              LoggingService.logger('DownloadOrchestrator')
                  .warning('Operation failed', e, st);
            }

            final currentTask = _host.findTaskById(task.id);
            if (currentTask != null &&
                currentTask.downloadedBytes > videoBytesSoFar) {
              videoBytesSoFar = currentTask.downloadedBytes;
            }
            pushCombinedProgress();
          }

          Future<void> runVideo() async {
            final liveVideoTask = _host.findTaskById(task.id);
            final liveAudioSize = liveVideoTask?.audioSize ?? task.audioSize;
            final liveHasAudio = liveVideoTask != null &&
                !liveVideoTask.isTorrent &&
                liveVideoTask.mergedAudioUrl != null &&
                liveVideoTask.mergedAudioUrl!.isNotEmpty;
            final int liveVideoTransferSize;
            if (liveHasAudio && liveVideoTask.videoStreamSize > 0) {
              liveVideoTransferSize = liveVideoTask.videoStreamSize;
            } else if (liveHasAudio &&
                liveVideoTask.audioSize > 0 &&
                liveVideoTask.fileSize > liveVideoTask.audioSize) {
              liveVideoTransferSize =
                  liveVideoTask.fileSize - liveVideoTask.audioSize;
            } else if (liveHasAudio &&
                liveVideoTask.audioSize <= 0 &&
                liveVideoTask.fileSize > 0) {
              liveVideoTransferSize = liveVideoTask.videoStreamSize > 0
                  ? liveVideoTask.videoStreamSize
                  : liveVideoTask.fileSize;
            } else {
              liveVideoTransferSize =
                  liveVideoTask?.fileSize ?? videoTransferSize;
            }
            if (liveHasAudio) {
              debugPrint('[DMX] Parallel download: starting video stream.');
            } else {
              debugPrint('[DMX] Starting download transfer.');
            }
            final videoReferer = analysis.profile?.requiresReferer == true
                ? (analysis.profile?.refererValue ?? liveVideoTask?.url)
                : (isYoutube
                    ? liveVideoTask?.downloadPageUrl
                    : (liveVideoTask?.downloadPageUrl ??
                        (liveVideoTask != null && liveVideoTask.url.isNotEmpty
                            ? liveVideoTask.url
                            : null)));

            try {
              await _host.downloadEngine.download(
                taskId: task.id,
                url: task.url,
                tempFilePath: task.tempFilePath,
                localFilePath: task.localFilePath,
                knownFileSize: liveVideoTransferSize,
                supportsResume: task.supportsResume,
                cancelToken: videoCancelToken,
                isNameAutoGenerated: isAutoName,
                referer: videoReferer,
                getTorrentFiles: () =>
                    _host.findTaskById(task.id)?.torrentFiles ??
                    task.torrentFiles,
                torrentId: torrentId,
                cookies: cookieString,
                oauthToken: YoutubeService.oauthToken,
                authUsername: task.authUsername,
                authPassword: task.authPassword,
                customHeaders: task.customHeaders,
                mirrorUrls: liveVideoTask?.mirrorUrls ?? task.mirrorUrls,
                adaptiveThreads: _host.providerSettingsProvider.adaptiveThreads,
                speedLimitKbps: task.speedLimitKbps,
                ytStreamKind: (liveHasAudio && !HlsDashDownloader.isHlsOrDashUrl(task.url))
                    ? YtStreamKind.video
                    : null,
                mergedAudioUrl: HlsDashDownloader.isHlsOrDashUrl(task.url)
                    ? task.mergedAudioUrl
                    : null,
                ytCounterpartSize: liveAudioSize,
                ytCounterpartDownloadedBytes: audioBytesSoFar,
                metadataTimeoutSeconds: _host
                    .providerSettingsProvider.torrentMetadataTimeoutSeconds,
                onProgress: (progress) {
                  if (progress.torrentId != null) {
                    _host.providerTorrentIds[task.id] = progress.torrentId!;
                  }
                  // TTFB tracking: record ms until first byte
                  if (ttfbTimestamp == null && progress.downloadedBytes > 0) {
                    ttfbTimestamp = DateTime.now().millisecondsSinceEpoch;
                    _host.downloadMetrics[task.id]?.timeToFirstByteMs =
                        ttfbTimestamp! - task.createdAt.millisecondsSinceEpoch;
                  }
                  final current = _host.findTaskById(task.id);
                  if (current == null ||
                      current.status != DownloadStatus.downloading) {
                    return;
                  }
                  videoBytesSoFar = progress.downloadedBytes;
                  if (progress.fileSize > 0) {
                    videoSizeSoFar = progress.fileSize;
                  }
                  final idx =
                      _host.providerTasks.indexWhere((t) => t.id == task.id);
                  if (idx != -1) {
                    final prevTask = _host.providerTasks[idx];
                    final nextFileSize = progress.fileSize > 0
                        ? (prevTask.hasMergedAudio && prevTask.audioSize > 0
                            ? progress.fileSize + prevTask.audioSize
                            : progress.fileSize)
                        : prevTask.fileSize;
                    _host.providerTasks[idx] = prevTask.copyWith(
                      videoStreamSize: progress.fileSize > 0
                          ? progress.fileSize
                          : prevTask.videoStreamSize,
                      fileSize: nextFileSize,
                      downloadedBytes: progress.downloadedBytes,
                      torrentFiles: progress.torrentFiles ??
                          prevTask.torrentFiles,
                      torrentId: progress.torrentId ?? prevTask.torrentId,
                    );
                    _host.updateProgressTask(_host.providerTasks[idx]);
                  }

                  final isCellularOrSlow = _host.networkMonitor.isCellular;
                  final speedThresholdBytes =
                      isCellularOrSlow ? 40 * 1024 : 80 * 1024;
                  final isLargeFile = task.fileSize > 50 * 1024 * 1024;

                  if (isYoutube &&
                      progress.downloadedBytes > 1024 * 1024 &&
                      progress.speed > 0 &&
                      progress.speed < speedThresholdBytes &&
                      isLargeFile) {
                    final lowSpeedCount =
                        (_host.ytLowSpeedCounts[task.id] ?? 0) + 1;
                    _host.ytLowSpeedCounts[task.id] = lowSpeedCount;
                    Logger.root.warning(
                      'Suspiciously low YouTube download speed (${(progress.speed / 1024).toStringAsFixed(1)} KB/s) for video ${task.id} (sample $lowSpeedCount/15). '
                      'The stream URL may be throttled due to n-parameter descrambling.',
                    );
                    if (lowSpeedCount >= 15 &&
                        !(_host.ytThrottlingRefreshing[task.id] ?? false)) {
                      _host.ytThrottlingRefreshing[task.id] = true;
                      _host.ytLowSpeedCounts[task.id] = 0;
                      Logger.root.info(
                        'Persistent YouTube throttling detected for ${task.id}. Attempting automatic stream refresh...',
                      );
                      Future.microtask(() async {
                        const maxRefreshAttempts = 3;
                        final attempts = (_ytRefreshAttempts[task.id] ?? 0) + 1;
                        _ytRefreshAttempts[task.id] = attempts;
                        try {
                          final pageUrl = task.downloadPageUrl ?? task.url;
                          final fresh = await YoutubeService.getFreshStreams(
                            pageUrl,
                            preferredType: task.youtubePreferredType,
                          );
                          if (fresh != null && fresh['url'] != null) {
                            _ytRefreshAttempts.remove(task.id);
                            _host.ytLowSpeedCounts.remove(task.id);
                            await _host.updateTaskUrlAndResume(
                              task.id,
                              fresh['url']!,
                              newAudioUrl: fresh['audioUrl'],
                            );
                          } else if (attempts < maxRefreshAttempts) {
                            debugPrint(
                              '[DMX] YT refresh attempt $attempts returned null, will retry',
                            );
                          } else {
                            debugPrint(
                              '[DMX] YT refresh exhausted $maxRefreshAttempts attempts',
                            );
                            _ytRefreshAttempts.remove(task.id);
                            final idx = _host.providerTasks
                                .indexWhere((x) => x.id == task.id);
                            if (idx != -1) {
                              _host.providerTasks[idx] =
                                  _host.providerTasks[idx].copyWith(
                                statusMessage:
                                    'Possible throttling — download may be slow. Consider retrying.',
                              );
                            }
                          }
                        } catch (err) {
                          debugPrint(
                            '[DMX] YT refresh attempt $attempts failed: $err',
                          );
                          if (attempts >= maxRefreshAttempts) {
                            _ytRefreshAttempts.remove(task.id);
                          }
                        } finally {
                          _host.ytThrottlingRefreshing[task.id] = false;
                        }
                      });
                    }
                  } else if (isYoutube &&
                      progress.speed >= speedThresholdBytes) {
                    _host.ytLowSpeedCounts[task.id] = 0;
                  }

                  final speedQueue =
                      _host.speedHistories[task.id] ??= Queue<double>();
                  speedQueue.add(progress.speed);
                  if (speedQueue.length > 20) speedQueue.removeFirst();

                  final index = _host.providerTasks.indexWhere(
                    (t) => t.id == task.id,
                  );
                  if (index == -1) return;
                  final base = _host.providerTasks[index];

                  final newFileName = isAutoName && progress.fileName != null
                      ? progress.fileName!
                      : base.fileName;
                  final newLocalPath = newFileName != base.fileName
                      ? p.join(
                          p.dirname(base.localFilePath),
                          safeFileName(newFileName),
                        )
                      : base.localFilePath;
                  final newTempPath = newFileName != base.fileName
                      ? _host.downloadEngine.buildTempFilePath(
                          p.dirname(base.localFilePath),
                          newFileName,
                        )
                      : base.tempFilePath;
                  final newCategory =
                      newFileName != base.fileName && base.category == 'Other'
                          ? categoryFromFileName(newFileName)
                          : base.category;

                  List<Map<String, dynamic>>? diskVerifiedFiles;
                  // B4: Only use disk scan as initial seed data BEFORE the engine has
                  // reported actual per-file progress. Once the engine reports real
                  // per-file bytes (progressEstimated == false OR downloadedBytes > 0),
                  // disk scans are suppressed permanently — pre-allocated torrent files
                  // report full size on disk and would overwrite accurate piece-level
                  // accounting with imprecise file sizes.
                  // The engineHasActualPerFileProgress flag is the single source of truth
                  // for this gate; never run disk scan after it becomes true.
                  // FIX(4): Treat "has data" as "real bytes OR an explicit estimate" so disk scans don't clobber engine data
                  final engineHasActualPerFileProgress =
                      progress.torrentFiles != null &&
                          progress.torrentFiles!.isNotEmpty &&
                          progress.torrentFiles!.any(
                            (f) =>
                                f['progressEstimated'] == false ||
                                ((f['downloadedBytes'] as int?) ?? 0) > 0,
                          );
                  if (task.isTorrent &&
                      !engineHasActualPerFileProgress &&
                      progress.torrentFiles != null &&
                      progress.torrentFiles!.isNotEmpty) {
                    final nowMs = DateTime.now().millisecondsSinceEpoch;
                    if (nowMs - (_host.lastTorrentFileDiskSync[task.id] ?? 0) >=
                        4000) {
                      _host.lastTorrentFileDiskSync[task.id] = nowMs;
                      try {
                        final scan = _host.scanExistingTorrentData(
                          current.localFilePath,
                          progress.torrentFiles,
                        );
                        diskVerifiedFiles = scan.files;
                      } catch (e) {
                        debugPrint(
                            '[DMX] Disk-verify torrent files failed: $e');
                      }
                    }
                  }

                  var resolvedFiles =
                      diskVerifiedFiles ?? progress.torrentFiles;
                  // FIX-02: Force selected files to full length when torrent is completed or 100%
                  if (resolvedFiles != null &&
                      (base.status == DownloadStatus.completed ||
                          (base.fileSize > 0 &&
                              progress.downloadedBytes >= base.fileSize))) {
                    resolvedFiles = resolvedFiles.map((f) {
                      final copy = Map<String, dynamic>.from(f);
                      if (isTorrentFileSelected(copy)) {
                        copy['downloadedBytes'] =
                            (copy['length'] as num?)?.toInt() ??
                                (copy['size'] as num?)?.toInt() ??
                                0;
                        copy['progress'] = 1.0;
                        copy['isComplete'] = true;
                        copy['progressEstimated'] = false;
                      } else {
                        copy['downloadedBytes'] = 0;
                        copy['progress'] = 0.0;
                        copy['isComplete'] = false;
                        copy['progressEstimated'] = false;
                      }
                      return copy;
                    }).toList();
                  }

                  pushCombinedProgress(
                    chunkDetailsOverride: progress.chunkDetails,
                    supportsResumeOverride: progress.supportsResume,
                    torrentFilesOverride: resolvedFiles,
                    fileNameOverride: newFileName,
                    localFilePathOverride: newLocalPath,
                    tempFilePathOverride: newTempPath,
                    categoryOverride: newCategory,
                    statusMessageOverride: progress.statusMessage,
                    cycleStateOverride: progress.cycleState,
                  );

                  if (base.isTorrent &&
                      progress.torrentId != null &&
                      progress.torrentId! >= 0 &&
                      _host.providerTorrentIds[task.id] != progress.torrentId) {
                    _host.providerTorrentIds[task.id] = progress.torrentId!;
                  }

                  // When the torrent metadata name update changes localFilePath,
                  // persist it to the database immediately so _finalizeDownload
                  // can locate the file without relying on throttled saves.
                  if (newLocalPath != base.localFilePath) {
                    unawaited(_host.providerDatabaseService
                        .saveTask(
                          _host.providerTasks[index],
                        )
                        .catchError((e) => debugPrint(
                            '[DMX] saveTask failed on localPath change: $e')));
                  }
                },
                speedLimitBytesPerSecond: () {
                  final current = _host.findTaskById(task.id);
                  if (current != null && current.speedLimitKbps > 0) {
                    return current.speedLimitKbps * 125;
                  }
                  return _host.effectiveSpeedLimit();
                },
                activeDownloadCount: () => _host.downloadingTasksCount,
                threadCount: streamThreadCount,
                customUserAgent: _host.providerSettingsProvider.customUserAgent,
              );
            } on DioException catch (e) {
              final msg = e.message ?? '';

              // HTML response = expired stream → re-resolve once
              if (msg.contains('HTML_INSTEAD_OF_MEDIA') && isYoutube) {
                debugPrint(
                    '[DMX] Stream expired for ${task.id}, re-resolving...');
                final pageUrl = task.downloadPageUrl ?? task.url;
                final fresh = await YoutubeService.getFreshStreams(pageUrl,
                    preferredType: task.youtubePreferredType);

                if (fresh != null && fresh['url'] != null) {
                  final freshUrl = fresh['url'] as String;
                  // BUG2: guard the mid-download URL swap with the same
                  // identity check as the 403/410 refresh path below. The
                  // old code appended the new stream onto the previous
                  // format's bytes (supportsResume:true, no reset) which
                  // corrupts the output when the itag/mime/clen changed.
                  if (!youtubeMimeCompatible(task.url, freshUrl)) {
                    rethrow;
                  }
                  final identityChanged =
                      DownloadProvider.youtubeStreamIdentityChanged(
                          task.url, freshUrl);
                  if (identityChanged) {
                    debugPrint(
                        '[DMX] BUG2: stream identity changed mid-download for ${task.id}; resetting video progress');
                    for (final path in [
                      task.tempFilePath,
                      StateStore.pathFor(task.tempFilePath, taskId: task.id),
                      '${StateStore.pathFor(task.tempFilePath, taskId: task.id)}.tmp',
                      '${task.tempFilePath}.dmxstate',
                      '${task.tempFilePath}.dmxstate.tmp',
                      '${task.tempFilePath}.journal',
                    ]) {
                      try {
                        final f = File(path);
                        if (await f.exists()) await f.delete();
                      } catch (err) {
                        debugPrint('[DMX] BUG2 cleanup failed for $path: $err');
                      }
                    }
                    videoBytesSoFar = 0;
                    videoSizeSoFar = 0;
                    task = task.copyWith(
                      url: freshUrl,
                      downloadedBytes: 0,
                      clearChunkDetails: true,
                      videoStreamSize: 0,
                    );
                  } else {
                    videoBytesSoFar = 0;
                    videoSizeSoFar = 0;
                    task = task.copyWith(url: freshUrl);
                  }
                  await _host.setTaskState(task);

                  await _host.downloadEngine.download(
                    taskId: task.id,
                    url: task.url,
                    tempFilePath: task.tempFilePath,
                    localFilePath: task.localFilePath,
                    knownFileSize: liveVideoTransferSize,
                    supportsResume: true,
                    cancelToken: videoCancelToken,
                    cookies: cookieString,
                    oauthToken: YoutubeService.oauthToken,
                    authUsername: task.authUsername,
                    authPassword: task.authPassword,
                    customHeaders: task.customHeaders,
                    threadCount: streamThreadCount,
                    adaptiveThreads:
                        _host.providerSettingsProvider.adaptiveThreads,
                    speedLimitKbps: task.speedLimitKbps,
                    ytStreamKind: YtStreamKind.video,
                    ytCounterpartSize: liveAudioSize,
                    ytCounterpartDownloadedBytes: audioBytesSoFar,
                    onProgress: (progress) {
                      final current = _host.findTaskById(task.id);
                      if (current == null ||
                          current.status != DownloadStatus.downloading) {
                        return;
                      }
                      videoBytesSoFar = progress.downloadedBytes;
                      videoSpeedNow = progress.speed;
                      if (progress.fileSize > 0) {
                        videoSizeSoFar = progress.fileSize;
                      }
                      pushCombinedProgress(
                        statusMessageOverride: progress.statusMessage,
                      );
                    },
                    speedLimitBytesPerSecond: () {
                      final current = _host.findTaskById(task.id);
                      if (current != null && current.speedLimitKbps > 0) {
                        return current.speedLimitKbps * 125;
                      }
                      return _host.effectiveSpeedLimit();
                    },
                    activeDownloadCount: () => _host.downloadingTasksCount,
                  );
                } else {
                  rethrow;
                }
              } else {
                rethrow;
              }
            }
          }

          final videoFuture = runVideo();
          final audioFuture = runAudio();
          try {
            await Future.wait([
              videoFuture.catchError((e) {
                if (!audioCancelToken.isCancelled) {
                  try {
                    audioCancelToken.cancel('peer_stream_error:$e');
                  } catch (_) {}
                }
                throw e;
              }),
              audioFuture.catchError((e) {
                if (!videoCancelToken.isCancelled) {
                  try {
                    videoCancelToken.cancel('peer_stream_error:$e');
                  } catch (_) {}
                }
                throw e;
              }),
            ]);
          } catch (e) {
            // Await both futures to completely settle before teardown
            await Future.wait([
              videoFuture.catchError((_) {}),
              audioFuture.catchError((_) {}),
            ]);
            // FIX-P0-02: Clean up whichever stream completed successfully or handle partial failure
            if (e is! DioException || e.type != DioExceptionType.cancel) {
              final videoFile = File(task.tempFilePath);
              final audioFile = File('${task.tempFilePath}.audio');
              final videoExists = await videoFile.exists();
              final audioExists = await audioFile.exists();
              if (!videoExists && !audioExists) {
                // Both failed — nothing to clean
              }
              // Do NOT delete partial files here; merge-retry logic handles them
            }

            if (e is DioException) {
              // FIX-3: Sync the last known audio byte count into the task model
              // so a pause / cancel doesn't lose audio progress.
              if (hasAudio && audioBytesSoFar > 0) {
                final syncIdx =
                    _host.providerTasks.indexWhere((x) => x.id == task.id);
                if (syncIdx != -1) {
                  final syncTask = _host.providerTasks[syncIdx];
                  final syncSize =
                      syncTask.audioSize > 0 ? syncTask.audioSize : 0;
                  _host.providerTasks[syncIdx] = syncTask.copyWith(
                    audioDownloadedBytes: audioBytesSoFar,
                    audioProgress: syncSize > 0
                        ? (audioBytesSoFar / syncSize).clamp(0.0, 1.0)
                        : syncTask.audioProgress,
                  );
                  await _host.setTaskState(_host.providerTasks[syncIdx]);
                }
              }
              if (e.type == DioExceptionType.cancel) {
                return;
              }
              // FIX F-3: If video completed but audio failed, mark for merge retry
              final videoFile = File(task.tempFilePath);
              final audioFile = File('${task.tempFilePath}.audio');
              final videoExists = await videoFile.exists();
              final audioExists = await audioFile.exists();
              if (videoExists && audioExists) {
                final vLen = await actualDownloadedBytes(task.tempFilePath,
                    threadCount: streamThreadCount, taskId: task.id);
                final aLen = await actualDownloadedBytes(
                    '${task.tempFilePath}.audio',
                    threadCount: max(1, task.audioThreadCount),
                    taskId: task.id);
                if (vLen > 0 && aLen > 0) {
                  final current = _host.findTaskById(task.id);
                  if (current != null) {
                    await _host.setTaskState(current.copyWith(
                      statusMessage: 'MERGE_FAILED',
                      errorMessage:
                          'Audio download failed but both files exist. '
                          'Tap retry to attempt merge.',
                    ));
                  }
                  return; // Don't rethrow – let retry handle merge
                }
              }
              // FIX-AUDIO-ONLY: video done, audio missing → keep video, retry audio only
              if (videoExists && !audioExists && hasAudio) {
                final vLen = await actualDownloadedBytes(task.tempFilePath,
                    threadCount: streamThreadCount, taskId: task.id);
                if (vLen > 0) {
                  final current = _host.findTaskById(task.id);
                  if (current != null) {
                    await _host.setTaskState(current.copyWith(
                      statusMessage: 'AUDIO_RETRY',
                      errorMessage:
                          'Video complete. Audio stream failed — retry will fetch audio only.',
                      audioProgress: 0.0,
                      audioDownloadedBytes: 0,
                    ));
                  }
                  return; // preserve video .dmxstate; retry re-downloads audio
                }
              }
            }
            rethrow;
          }

          // FIX-MERGE-3: Add cancellation check between Future.wait and merge in _executeDownload
          final alreadyFinalizedPlainHttp = !hasAudio &&
              !task.isTorrent &&
              task.localFilePath.isNotEmpty &&
              !await File(task.tempFilePath).exists() &&
              await File(task.localFilePath).exists();
          if (cancelToken.isCancelled && !alreadyFinalizedPlainHttp) {
            debugPrint(
                '[DMX] _executeDownload: cancelled after Future.wait, skipping merge');
            return;
          }

          if (hasAudio) {
            // Task 1: Verify both files exist on disk before merging
            final vFile = File(task.tempFilePath);
            final aFile = File(effectiveAudioPath);
            if (!await vFile.exists() || !await aFile.exists()) {
              debugPrint('[DMX] Cannot merge: files missing on disk');
              return;
            }

            // H-3 FIX: Check status before starting merge
            final preMergeCheck = _host.findTaskById(task.id);
            if (preMergeCheck == null ||
                preMergeCheck.status != DownloadStatus.downloading) {
              debugPrint(
                  '[DMX] H-3: Task paused/deleted before merge, skipping merge');
              return;
            }
            // FIX-AUDIT-4: Check merge result. If merge failed, do NOT proceed to finalize.
            // FIX-YT-1: Set merging status before merge in normal download path
            DownloadStateMachine(
              taskId: preMergeCheck.id,
              initialState:
                  DownloadStateMachine.fromStatus(preMergeCheck.status),
            ).transition(DomainDownloadState.merging);
            final mergeOk = await _mergeAudioVideo(task.id, effectiveAudioPath,
                notificationId: notificationId);

            // ADD THIS CHECK:
            if (cancelToken.isCancelled) {
              debugPrint('[DMX] Cancelled during merge, aborting finalize');
              return;
            }

            if (!mergeOk) {
              final current = _host.findTaskById(task.id);
              if (current != null &&
                  (current.status == DownloadStatus.downloading ||
                      current.status == DownloadStatus.merging)) {
                await _host.setTaskState(current.copyWith(
                  status: DownloadStatus.failed,
                  statusMessage: 'MERGE_FAILED', // FIX-B2
                  errorMessage:
                      '${DownloadStatusMessages.ffmpegMergeFailed} Video saved without audio. Tap retry to re-attempt merge.',
                ));
              }
              return; // Do NOT call _finalizeDownload
            }

            // FIX-MERGE-6: Add a status re-check after _mergeAudioVideo succeeds but before calling _finalizeDownload
            final postMergeTask = _host.findTaskById(task.id);
            if (postMergeTask == null ||
                (postMergeTask.status != DownloadStatus.downloading &&
                    postMergeTask.status != DownloadStatus.merging)) {
              debugPrint(
                  '[DMX] Skipping finalize: task state changed during merge');
              return;
            }
          }

          await _finalizeDownload(task.id, notificationId);
          return;
        } catch (error) {
          if (!videoCancelToken.isCancelled) {
            try {
              videoCancelToken.cancel('download_error:$error');
            } catch (_) {}
          }
          if (!audioCancelToken.isCancelled) {
            try {
              audioCancelToken.cancel('download_error:$error');
            } catch (_) {}
          }

          final isYoutubeDownload = (task.downloadPageUrl != null &&
                  YoutubeService.extractVideoId(task.downloadPageUrl!) !=
                      null) ||
              task.url.contains('.googlevideo.com/') ||
              task.youtubeQualityPreset != null;
          bool shouldRefreshYoutube = false;
          if (isYoutubeDownload) {
            final errStr = error.toString();
            final msg = error is DioException ? error.message ?? '' : '';
            final statusCode =
                error is DioException ? error.response?.statusCode : null;
            final htmlError = errStr.contains('HTML instead of media') ||
                msg.contains('HTML instead of media');

            if (htmlError) {
              try {
                final pageUrl = (task.downloadPageUrl != null &&
                        task.downloadPageUrl!.isNotEmpty)
                    ? task.downloadPageUrl!
                    : task.url;
                final fresh = await YoutubeService.refreshStreamUrl(
                  pageUrl,
                  task.url,
                );
                final refreshedUrl = fresh?['url']?.toString();
                if (refreshedUrl != null && refreshedUrl.isNotEmpty) {
                  final refreshedAudioUrl = fresh?['audioUrl']?.toString();
                  final audioChanged = refreshedAudioUrl != null &&
                      refreshedAudioUrl != task.mergedAudioUrl;
                  task = task.copyWith(
                    url: refreshedUrl,
                    mergedAudioUrl: refreshedAudioUrl ?? task.mergedAudioUrl,
                    audioProgress: audioChanged ? 0.0 : task.audioProgress,
                  );
                  final idx = _host.providerTasks.indexWhere(
                    (x) => x.id == task.id,
                  );
                  if (idx != -1) {
                    _host.providerTasks[idx] =
                        _host.providerTasks[idx].copyWith(
                      url: refreshedUrl,
                      mergedAudioUrl: refreshedAudioUrl ?? task.mergedAudioUrl,
                      audioProgress: audioChanged ? 0.0 : task.audioProgress,
                    );
                    await _host.providerDatabaseService.saveTask(
                      _host.providerTasks[idx],
                    );
                  }
                  await _host.setTaskState(task);
                  continue;
                }
              } catch (e) {
                debugPrint('[DMX] HTML refresh retry failed: $e');
              }
            }

            if (statusCode == 403 ||
                statusCode == 410 ||
                errStr.contains('403') ||
                errStr.contains('410') ||
                errStr.contains('Forbidden')) {
              shouldRefreshYoutube = true;
            }
          }
          if (shouldRefreshYoutube) {
            final ytMaxRetries = maxRetries > 0 ? maxRetries : 3;
            if (attempt > ytMaxRetries) {
              rethrow;
            }
            try {
              YoutubeService.resetClient();
              final pageUrl = (task.downloadPageUrl != null &&
                      task.downloadPageUrl!.isNotEmpty)
                  ? task.downloadPageUrl!
                  : task.url;
              Map<String, dynamic>? newUrlInfo;
              if (hasAudio) {
                final freshStreams = await YoutubeService.getFreshStreams(
                  pageUrl,
                  preferredType: task.youtubePreferredType,
                );
                if (freshStreams != null && freshStreams['url'] != null) {
                  newUrlInfo = {
                    'url': freshStreams['url'],
                    'audioUrl': freshStreams['audioUrl'],
                  };
                }
              } else {
                newUrlInfo = await _refreshYoutubeStreamUrlSafe(
                  pageUrl,
                  task.url,
                );
              }
              if (newUrlInfo != null && newUrlInfo['url'] != null) {
                final refreshedUrl = newUrlInfo['url'] as String;
                final refreshedAudioUrl = newUrlInfo['audioUrl'] as String?;
                if (!youtubeMimeCompatible(task.url, refreshedUrl)) {
                  rethrow;
                }
                // Full identity check: itag / mime / clen — not just top-level mime.
                final identityChanged =
                    DownloadProvider.youtubeStreamIdentityChanged(
                        task.url, refreshedUrl);
                final audioIdentityChanged = refreshedAudioUrl != null &&
                    task.mergedAudioUrl != null &&
                    DownloadProvider.youtubeStreamIdentityChanged(
                        task.mergedAudioUrl!, refreshedAudioUrl);
                if (identityChanged || audioIdentityChanged) {
                  debugPrint(
                      '[DMX] FIX-3: Stream identity changed during inline '
                      'refresh (${task.id}, video=$identityChanged, audio=$audioIdentityChanged).');
                  final pathsToClean = <String>[
                    if (identityChanged) ...[
                      task.tempFilePath,
                      StateStore.pathFor(task.tempFilePath, taskId: task.id),
                      StateStore.journalPathFor(task.tempFilePath, taskId: task.id),
                      '${StateStore.pathFor(task.tempFilePath, taskId: task.id)}.tmp',
                      '${task.tempFilePath}.dmxstate',
                      '${task.tempFilePath}.dmxstate.tmp',
                      '${task.tempFilePath}.journal',
                    ],
                    if (audioIdentityChanged) ...[
                      '${task.tempFilePath}.audio',
                      StateStore.pathFor('${task.tempFilePath}.audio',
                          taskId: task.id),
                      StateStore.journalPathFor('${task.tempFilePath}.audio',
                          taskId: task.id),
                      '${StateStore.pathFor('${task.tempFilePath}.audio', taskId: task.id)}.tmp',
                      '${task.tempFilePath}.audio.dmxstate',
                      '${task.tempFilePath}.audio.journal',
                      '${task.tempFilePath}.audio.itag',
                      '${task.tempFilePath}.audio.dmxdone',
                    ],
                  ];
                  for (final path in pathsToClean) {
                    try {
                      final f = File(path);
                      if (await f.exists()) await f.delete();
                    } catch (e) {
                      debugPrint('[DMX] FIX-3 cleanup failed for $path: $e');
                    }
                  }
                  if (identityChanged) {
                    videoBytesSoFar = 0;
                    videoSizeSoFar = 0;
                  }
                  if (audioIdentityChanged) {
                    audioBytesSoFar = 0;
                    audioDone = false;
                  }
                  task = task.copyWith(
                    url: refreshedUrl,
                    mergedAudioUrl: refreshedAudioUrl ?? task.mergedAudioUrl,
                    downloadedBytes: 0,
                    clearChunkDetails: true,
                    audioProgress: 0.0,
                    audioDownloadedBytes: 0,
                    videoStreamSize: 0,
                  );
                } else {
                  task = task.copyWith(
                    url: refreshedUrl,
                    mergedAudioUrl: refreshedAudioUrl ?? task.mergedAudioUrl,
                  );
                }
                final idx =
                    _host.providerTasks.indexWhere((x) => x.id == task.id);
                if (idx != -1) {
                  _host.providerTasks[idx] = _host.providerTasks[idx].copyWith(
                    url: task.url,
                    mergedAudioUrl: task.mergedAudioUrl,
                    downloadedBytes: task.downloadedBytes,
                    audioProgress: task.audioProgress,
                    audioDownloadedBytes: task.audioDownloadedBytes,
                  );
                  await _host.providerDatabaseService
                      .saveTask(_host.providerTasks[idx]);
                }
                await _host.setTaskState(task);
                continue;
              }
            } catch (e, st) {
              LoggingService.logger('DownloadOrchestrator')
                  .warning('Operation failed', e, st);
            }
          }
          // FIX I-1: Cancel progress notification on failure / merge failure
          _host.notifications.cancelForTask(task.id);
          _ytRefreshAttempts.remove(task.id);
          rethrow;
        }
      }
    } finally {
      await cancelSub.cancel();
    }
  }

  Future<void> _startTaskBody(DownloadTask task) async {
    try {
      // C-1 FIX: Re-check live status before starting
      final liveTask = _host.findTaskById(task.id);
      if (liveTask == null || liveTask.status != DownloadStatus.queued) {
        return; // Task was paused/deleted between pumpQueue filter and here
      }

      // FIX R-2: Re-check YouTube URL freshness right before engine start
      if (task.youtubeQualityPreset != null &&
          task.downloadPageUrl != null &&
          task.downloadPageUrl!.isNotEmpty) {
        try {
          final fresh = await YoutubeService.getFreshStreams(
            task.downloadPageUrl!,
            preferredType: task.youtubePreferredType,
          );
          if (fresh != null &&
              fresh['url'] != null &&
              fresh['url'] != task.url) {
            debugPrint('[DMX] R-2: Refreshing stale YouTube URL before start');
            final newUrl = fresh['url'] as String;
            final identityChanged =
                DownloadProvider.youtubeStreamIdentityChanged(task.url, newUrl);
            if (identityChanged) {
              for (final path in [
                task.tempFilePath,
                StateStore.pathFor(task.tempFilePath, taskId: task.id),
                '${task.tempFilePath}.dmxstate',
                '${task.tempFilePath}.journal',
                '${task.tempFilePath}.audio',
                StateStore.pathFor('${task.tempFilePath}.audio',
                    taskId: task.id),
                '${task.tempFilePath}.audio.dmxstate',
                '${task.tempFilePath}.audio.journal',
              ]) {
                try {
                  final f = File(path);
                  if (await f.exists()) await f.delete();
                } catch (e, st) {
                  LoggingService.logger('DownloadOrchestrator')
                      .warning('Operation failed', e, st);
                }
              }
              task = task.copyWith(
                url: newUrl,
                downloadedBytes: 0,
                clearChunkDetails: true,
                audioProgress: 0.0,
                audioDownloadedBytes: 0,
              );
            } else {
              task = task.copyWith(url: newUrl);
            }
            if (fresh['audioUrl'] != null) {
              task = task.copyWith(mergedAudioUrl: fresh['audioUrl']);
            }
            await _host.setTaskState(task);
          }
        } catch (e) {
          debugPrint('[DMX] R-2: Pre-start YouTube refresh failed: $e');
        }
      }

      // FIX-AUDIT-03: Reset one-shot restart flag on every fresh start attempt
      _host.resumeRejectionRestarts.remove(task.id);

      // Clean up stale torrent IDs for tasks that no longer exist
      _host.providerTorrentIds.removeWhere(
        (id, _) => !_host.providerTasks.any((t) => t.id == id),
      );

      // Apply global connection cap override from queue pump (runtime-only, never mutates stored task)
      final runtimeThreadCount =
          _host.effectiveThreadOverrides.remove(task.id) ?? task.threadCount;

      final hasWifiOrEthernet = _host.networkMonitor.hasWifiOrEthernet;
      if (_host.providerSettingsProvider.wifiOnly && !hasWifiOrEthernet) {
        _host.networkMonitor.markWifiWaiting(task.id);
        await _host.setTaskState(
          task.copyWith(
            status: DownloadStatus.paused,
            errorMessage: DownloadStatusMessages.waitingWifi,
          ),
        );
        return;
      }

      if (_host.providerSettingsProvider.pauseOnCellular &&
          _host.networkMonitor.isCellular) {
        _host.networkMonitor.markWifiWaiting(task.id);
        await _host.setTaskState(
          task.copyWith(
            status: DownloadStatus.paused,
            errorMessage: DownloadStatusMessages.waitingWifi,
          ),
        );
        return;
      }

      if (_host.providerSettingsProvider.downloadOnlyWhileCharging &&
          !PowerMonitor.isCharging) {
        await _host.setTaskState(
          task.copyWith(
            status: DownloadStatus.paused,
            errorMessage: DownloadStatusMessages.waitingCharging,
          ),
        );
        return;
      }

      if (_host.downloadingTasksCount == 0) {
        BackgroundService.start();
        // Prompt for battery optimization exemption once per app install
        if (!_host.providerSettingsProvider.batteryOptimizationPrompted) {
          _host.providerSettingsProvider.setBatteryOptimizationPrompted(true);
          PermissionService().requestBatteryOptimizationExemption();
        }
      }
      _host.notifications.updateBackgroundNotification();
      _host.providerStartWidgetTimer();
      _host.updateTelemetryWidget();

      var resolved = await _resolveStreamUrl(task);
      if (resolved == null) {
        // A retry may be scheduled (BUG1) or resolution failed permanently.
        await failTaskIfNoRetryScheduled(task.id);
        return;
      }
      // BUG8: resolution succeeded — clear the resolution-phase retry budget
      // so a later resolution failure starts from a fresh budget. (The
      // budget is kept across resolution RETRIES and cleared on exhaustion
      // inside _resolveStreamUrl.)
      _streamResolveRetries.remove(task.id);
      // FIX-YT-ITAG: if the resolved stream URL carries a different itag
      // (format/quality changed), the previously downloaded bytes belong to
      // the old format and are invalid.  Reset progress so the engine
      // starts cleanly instead of appending mismatched bytes.
      final oldItag = Uri.tryParse(task.url)?.queryParameters['itag'];
      final newItag = Uri.tryParse(resolved.url)?.queryParameters['itag'];
      final itagChanged =
          oldItag != null && newItag != null && oldItag != newItag;
      if (itagChanged && resolved.downloadedBytes > 0) {
        resolved = resolved.copyWith(
          downloadedBytes: 0,
          clearChunkDetails: true,
          audioProgress: 0.0,
          audioDownloadedBytes: 0,
          clearError: true,
        );
      }
      task = resolved;
      final cookieString = _resolvedTaskCookies.remove(task.id) ?? '';

      final cancelToken = CancelToken();
      _host.cancelTokens[task.id] = cancelToken;
      final earlyReturnCompleter = Completer<void>();
      _host.activeFutures[task.id] = earlyReturnCompleter.future;
      // Guard: if a concurrent cancel/pause fired during the async gap above,
      // the task status will no longer be 'queued'. Re-check the live status
      // Instead of using a stale cancellation gate,
      // we rely on cancel token removal to gate resumes.
      final latestBeforeStart = _host.findTaskById(task.id);
      if (latestBeforeStart == null ||
          latestBeforeStart.status != DownloadStatus.queued) {
        earlyReturnCompleter.complete();
        _host.activeFutures.remove(task.id);
        _host.cancelTokens.remove(task.id);
        return;
      }

      // Validate resume state before starting any torrent or engine calls
      task = await validateResumeState(latestBeforeStart,
          threadCount: runtimeThreadCount);

      if (task.hasMergedAudio && task.tempFilePath.isNotEmpty) {
        final audioPath = '${task.tempFilePath}.audio';
        final audioFile = File(audioPath);
        if (await audioFile.exists()) {
          final actualAudioBytes = await actualDownloadedBytes(
            audioPath,
            threadCount: max(1, task.audioThreadCount),
            taskId: task.id,
          );
          final recordedAudioBytes = task.audioSize > 0
              ? (task.audioProgress * task.audioSize).round()
              : task.audioDownloadedBytes;

          if (actualAudioBytes < recordedAudioBytes) {
            debugPrint(
              '[DMX] Audio desync detected: recorded=$recordedAudioBytes, '
              'actual=$actualAudioBytes. Resetting audio progress.',
            );
            task = task.copyWith(
              audioProgress: 0.0,
              audioDownloadedBytes: 0,
            );
            for (final path in [
              audioPath,
              StateStore.pathFor(audioPath, taskId: task.id),
              '${StateStore.pathFor(audioPath, taskId: task.id)}.tmp',
              '$audioPath.dmxstate',
              '$audioPath.dmxstate.tmp',
              '$audioPath.journal',
            ]) {
              try {
                final f = File(path);
                if (await f.exists()) await f.delete();
              } catch (e, st) {
                LoggingService.logger('DownloadOrchestrator')
                    .warning('Operation failed', e, st);
              }
            }
            await _host.setTaskState(task);
          }
        } else if (task.audioProgress > 0) {
          task = task.copyWith(audioProgress: 0.0, audioDownloadedBytes: 0);
          await _host.setTaskState(task);
        }
      }

      // BUG-20: Recover from interrupted merge checkpoint
      if (task.hasMergedAudio && task.tempFilePath.isNotEmpty) {
        final mergeCheckpoint = File('${task.tempFilePath}.merge_checkpoint');
        if (await mergeCheckpoint.exists()) {
          try {
            final content = await mergeCheckpoint.readAsString();
            final data = jsonDecode(content) as Map<String, dynamic>;
            final mergedPath = data['merged'] as String?;
            if (mergedPath != null) {
              final mergedFile = File(mergedPath);
              if (await mergedFile.exists()) {
                final len = await mergedFile.length();
                if (task.fileSize > 0 && len >= (task.fileSize * 0.9).round()) {
                  // Merged file was completed right before crash/interruption
                  debugPrint(
                      '[DMX] BUG-20: Found complete merged output from checkpoint, finalizing.');
                  await mergedFile.rename(task.localFilePath);
                  await mergeCheckpoint.delete();
                  await _finalizeDownload(
                      task.id, _host.notifications.idFor(task.id));
                  earlyReturnCompleter.complete();
                  return;
                } else {
                  // Incomplete/corrupt merge output, clean it up before re-merging
                  await mergedFile.delete();
                }
              }
            }
          } catch (e) {
            debugPrint('[DMX] BUG-20: Error recovering merge checkpoint: $e');
          } finally {
            try {
              if (await mergeCheckpoint.exists()) {
                await mergeCheckpoint.delete();
              }
            } catch (_) {}
          }
        }
      }

      // FIX(04): Skip re-download if both streams complete — jump straight to merge
      if (task.hasMergedAudio && task.tempFilePath.isNotEmpty) {
        final videoFile = File(task.tempFilePath);
        final audioFile = File('${task.tempFilePath}.audio');
        if (await videoFile.exists() && await audioFile.exists()) {
          final vLen = await actualDownloadedBytes(
            task.tempFilePath,
            threadCount: task.threadCount,
            taskId: task.id,
          );
          final aLen = await actualDownloadedBytes(
            audioFile.path,
            threadCount: max(1, task.audioThreadCount),
            taskId: task.id,
          );
          final expectedV = task.fileSize - task.audioSize;
          final expectedA = task.audioSize;
          if (vLen > 0 &&
              aLen > 0 &&
              (expectedV <= 0 || vLen >= expectedV) &&
              (expectedA <= 0 || aLen >= expectedA)) {
            debugPrint(
                '[DMX] FIX(04): Both video and audio streams complete. Skipping download, executing merge.');
            final notificationId = _host.notifications.idFor(task.id);
            // BUG9-MERGE: the task is still `queued` here (the FIX(04) block
            // runs before the downloading commit below). _mergeAudioVideo's
            // status guard bails out for a queued task, so both the merge and
            // the failure bookkeeping below silently no-oped, stranding the
            // task in `queued` and restarting it forever. Commit `downloading`
            // (with a merging status message, mirroring the FIX YT-2/YT-6
            // resume-merge path above) so the merge can actually run.
            await _host.setTaskState(task.copyWith(
              status: DownloadStatus.downloading,
              statusMessage: DownloadStatusMessages.merging,
              cycleState: CycleState.merging,
              clearError: true,
            ));
            DownloadStateMachine(
              taskId: task.id,
              initialState: DownloadStateMachine.fromStatus(task.status),
            ).transition(DomainDownloadState.downloading);
            final merged = await _mergeAudioVideo(task.id, audioFile.path);
            if (_host.cancelTokens[task.id]?.isCancelled == true) return;
            if (merged) {
              await _finalizeDownload(task.id, notificationId);
            } else {
              DownloadStateMachine(
                taskId: task.id,
                initialState: DomainDownloadState.downloading,
              ).transition(DomainDownloadState.failed, reason: 'Merge failed.');
              // BUG9-MERGE: commit the terminal failure with the canonical
              // merge-failed message (previously only the errorMessage was
              // written while the status stayed `queued` — a zombie task).
              final failedTask = _host.findTaskById(task.id) ?? task;
              await _host.setTaskState(failedTask.copyWith(
                status: DownloadStatus.failed,
                statusMessage: DownloadStatusMessages.ffmpegMergeFailed,
                errorMessage:
                    '${DownloadStatusMessages.ffmpegMergeFailed} Both streams are complete — tap retry to re-attempt the merge.',
                speed: 0,
                clearEta: true,
              ));
            }
            earlyReturnCompleter.complete();
            _host.activeFutures.remove(task.id);
            _host.cancelTokens.remove(task.id);
            return;
          }
        }
      }

      int? torrentId;
      if (task.isTorrent) {
        try {
          final existingTorrentId = _host.providerTorrentIds[task.id];
          if (existingTorrentId != null) {
            // Only reuse the handle if the native session still owns the
            // torrent. A magnet paused before metadata was fetched is REMOVED
            // from the session by the cancel handler, and `getFiles()` never
            // throws for a dead handle — it returns [] — so the old code
            // silently reused a dead id and resume hung until the 45s
            // metadata timeout, then failed.
            if (_isTorrentAlive(existingTorrentId)) {
              // FIX-D6: If the native torrent handle exists but is in an error/stalled
              // state, remove it and re-add so the retry actually starts fresh.
              final latestStats =
                  _host.providerLatestTorrentStats[existingTorrentId];
              if (latestStats != null &&
                  latestStats.stateLabel.toLowerCase().contains('error')) {
                debugPrint(
                  '[DMX] FIX-D6: Torrent $existingTorrentId is in error state. '
                  'Removing and re-adding for clean retry.',
                );
                try {
                  TorrentService.pauseTorrent(existingTorrentId);
                  TorrentService.removeTorrent(existingTorrentId,
                      deleteFiles: false);
                } catch (e, st) {
                  LoggingService.logger('DownloadOrchestrator')
                      .warning('Operation failed', e, st);
                }
                _host.providerTorrentIds.remove(task.id);
                torrentId = null;
              } else {
                torrentId = existingTorrentId;
                // Guard: Only resume the torrent if the current task status is still downloading/active,
                // and it was not paused.
                final currentTaskState = _host.findTaskById(task.id);
                if (currentTaskState != null &&
                    currentTaskState.status != DownloadStatus.paused) {
                  // Wake the session early so torrentUpdates starts emitting while
                  // the engine waits for metadata; a paused torrent can otherwise
                  // stay silent and stall the metadata wait.
                  TorrentService.resumeTorrent(existingTorrentId);
                } else {
                  debugPrint(
                      '[DMX] Skipping early resume for torrent $existingTorrentId because task state is ${currentTaskState?.status}');
                }
              }
            } else {
              _host.providerTorrentIds.remove(task.id);
            }
          }
          if (torrentId == null) {
            final saveDir = task.savePath;
            // FIX-H3: Ensure save directory exists before passing it to the
            // native engine. Some platforms fail silently when the dir is missing.
            try {
              final dir = Directory(saveDir);
              if (!await dir.exists()) {
                await dir.create(recursive: true);
              }
            } catch (e) {
              debugPrint('[DMX] Failed to create torrent save directory: $e');
            }
            final existingTid = _host.providerTorrentIds[task.id];
            if (existingTid != null &&
                TorrentService.isTorrentAlive(existingTid)) {
              torrentId = existingTid;
            } else {
              if (!task.url.startsWith('magnet:')) {
                String? filePath = task.url;
                if (task.url.startsWith('file://')) {
                  filePath = Uri.parse(task.url).toFilePath();
                } else if (task.url.startsWith('http://') ||
                    task.url.startsWith('https://')) {
                  final cached =
                      await TorrentResumeStore.getTorrentFile(task.url);
                  filePath = cached?.path;
                  if (filePath == null) {
                    final tempDir = await getTemporaryDirectory();
                    final localTorrentFile =
                        File('${tempDir.path}/torrent_${task.id}.torrent');
                    if (!await localTorrentFile.exists()) {
                      try {
                        final torrentHeaders = <String, String>{
                          if (task.customHeaders != null)
                            ...task.customHeaders!,
                        };
                        final hasReferer = torrentHeaders.keys
                            .any((k) => k.toLowerCase() == 'referer');
                        if (!hasReferer &&
                            task.downloadPageUrl != null &&
                            task.downloadPageUrl!.trim().isNotEmpty) {
                          torrentHeaders['Referer'] =
                              task.downloadPageUrl!.trim();
                        }
                        final dio = Dio();
                        final response = await dio.get<List<int>>(
                          task.url,
                          options: Options(
                            responseType: ResponseType.bytes,
                            receiveTimeout: const Duration(seconds: 30),
                            headers: torrentHeaders.isEmpty
                                ? null
                                : torrentHeaders,
                          ),
                        );
                        final data = response.data;
                        // Reject HTML/Cloudflare challenge pages before writing
                        // or poisoning TorrentResumeStore (valid .torrent files
                        // start with ASCII 'd' = 0x64, bencoded dictionary).
                        if (data != null &&
                            data.length >= 10 &&
                            data.length <= 10 * 1024 * 1024 &&
                            data[0] == 0x64) {
                          await localTorrentFile.writeAsBytes(data);
                          await TorrentResumeStore.saveTorrentFile(
                              task.url, data);
                        }
                      } catch (_) {}
                    }
                    if (await localTorrentFile.exists()) {
                      filePath = localTorrentFile.path;
                    }
                  }
                }
                if (filePath != null && await File(filePath).exists()) {
                  final bytes = await File(filePath).readAsBytes();
                  final meta =
                      await compute(BencodeDecoder.parseTorrentBytes, bytes);
                  if (meta != null) {
                    final parsedHash = TorrentResumeStore.normalizeInfoHash(
                      (meta['infoHashV1'] as String?) ??
                          (meta['infoHash'] as String?) ??
                          (meta['infoHashV2'] as String?),
                    );
                    if (parsedHash != null && parsedHash.isNotEmpty) {
                      await TorrentResumeStore.registerInfoHash(
                        task.url,
                        parsedHash,
                      );
                    }

                    final existingRows = (task.torrentFiles != null &&
                            task.torrentFiles!.isNotEmpty)
                        ? task.torrentFiles!
                        : (await TorrentResumeStore.loadFilesForSource(
                              task.url,
                              infoHash: parsedHash ?? task.infoHash,
                            ) ??
                            const <Map<String, dynamic>>[]);

                    String normName(String n) =>
                        n.toLowerCase().replaceAll('\\', '/').trim();
                    String stripRoot(String k) {
                      final slash = k.indexOf('/');
                      return (slash >= 0 && slash < k.length - 1)
                          ? k.substring(slash + 1)
                          : k;
                    }

                    final existingByName = <String, Map<String, dynamic>>{};
                    final existingByRel = <String, Map<String, dynamic>>{};
                    for (final row in existingRows) {
                      final n = row['name'];
                      if (n is String && n.isNotEmpty) {
                        final nk = normName(n);
                        existingByName[nk] = row;
                        existingByRel.putIfAbsent(stripRoot(nk), () => row);
                      }
                    }

                    final rawMetaFiles = (meta['files'] as List? ?? []);
                    final resolvedFiles = <Map<String, dynamic>>[];
                    for (var i = 0; i < rawMetaFiles.length; i++) {
                      final map = rawMetaFiles[i] as Map;
                      final name = map['name'] as String? ?? '';
                      final nk = normName(name);
                      final old = existingByName[nk] ??
                          existingByRel[nk] ??
                          existingByName[stripRoot(nk)] ??
                          existingByRel[stripRoot(nk)] ??
                          (i < existingRows.length &&
                                  existingRows.length == rawMetaFiles.length
                              ? existingRows[i]
                              : null);
                      final len = (map['length'] as num?)?.toInt() ??
                          (old?['length'] as num?)?.toInt() ??
                          0;
                      final selected = (old?['selected'] as bool?) ?? true;
                      final priority = (old?['priority'] as num?)?.toInt() ??
                          (selected ? 4 : 0);
                      final dl =
                          (old?['downloadedBytes'] as num?)?.toInt() ?? 0;
                      final clampedDl = len > 0 ? dl.clamp(0, len) : dl;
                      resolvedFiles.add({
                        if (old != null) ...old,
                        'name': name,
                        'length': len,
                        'size': len,
                        'lengthKnown': len > 0,
                        'selected': selected,
                        'priority': priority,
                        'downloadedBytes': clampedDl,
                        'isComplete': (old?['isComplete'] as bool?) ??
                            (len > 0 && clampedDl >= len),
                      });
                    }

                    final selectedSize = resolvedFiles.fold<int>(0, (sum, f) {
                      final sel = (f['selected'] as bool?) != false &&
                          ((f['priority'] as num?)?.toInt() ?? 4) > 0;
                      if (!sel) return sum;
                      return sum + ((f['length'] as num?)?.toInt() ?? 0);
                    });
                    final resolvedSize = resolvedFiles.isNotEmpty
                        ? selectedSize
                        : (meta['length'] as int? ?? task.fileSize);

                    task = task.copyWith(
                      fileName: meta['name'] as String? ?? task.fileName,
                      fileSize: resolvedSize > 0 ? resolvedSize : task.fileSize,
                      torrentFiles: resolvedFiles.isNotEmpty
                          ? resolvedFiles
                          : task.torrentFiles,
                      infoHash: parsedHash ?? task.infoHash,
                    );
                    await _host.setTaskState(task);
                  }
                }
              }
              // TorrentDownloadHandler manages add-time resume data injection
            }
            if (torrentId != null) {
              if (torrentId < 0) {
                throw Exception('Torrent engine rejected the torrent.');
              }
              _host.providerTorrentIds[task.id] = torrentId;
            }

            // C-2 FIX: Set downloading immediately so UI reflects state
            // BUG4: a policy pause may have landed while the torrent was
            // being added — do not commit downloading over it.
            if (_pauseLandedDuringStart(task, cancelToken)) {
              await _abortStartAfterPolicyPause(task, earlyReturnCompleter);
              return;
            }
            await _host.setTaskState(task.copyWith(
              torrentId: torrentId,
              status: DownloadStatus.downloading,
              statusMessage: torrentId == null
                  ? 'Acquiring torrent file...'
                  : 'Connecting to peers...',
            ));
          }
        } catch (e) {
          // FIX(08): Remove native torrent session handle on failure to prevent memory/connection leaks
          final tid = _host.providerTorrentIds[task.id];
          if (tid != null) {
            try {
              TorrentService.pauseTorrent(tid);
              TorrentService.removeTorrent(tid, deleteFiles: false);
            } catch (te) {
              debugPrint('[FIX-08] Failed to cleanup torrent: $te');
            }
            _host.providerTorrentIds.remove(task.id);
          }
          _host.cancelTokens.remove(task.id);
          _host.activeFutures.remove(task.id);
          await _host.setTaskState(
            task.copyWith(
              status: DownloadStatus.failed,
              errorMessage: 'Failed to initialize torrent: $e',
            ),
          );
          _host.pumpQueue();
          _host.updateTelemetryWidget();
          return;
        }
      }

      // Disk space pre-check for torrents: when the total size is known (from
      // the task or the torrent file list), fail fast with a clear message
      // instead of starting a download that will error mid-way.
      if (task.isTorrent) {
        int totalTorrentSize = task.fileSize;
        if (totalTorrentSize <= 0 && (task.torrentFiles?.isNotEmpty ?? false)) {
          totalTorrentSize = task.torrentFiles!.fold<int>(0, (sum, f) {
            final size = (f['length'] as num?)?.toInt() ??
                (f['size'] as num?)?.toInt() ??
                0;
            return sum + size;
          });
        }

        if (totalTorrentSize > 0) {
          final hasSpace = await _host.downloadEngine.hasEnoughDiskSpace(
            task.savePath,
            totalTorrentSize,
          );
          if (!hasSpace) {
            _host.cancelTokens.remove(task.id);
            _host.activeFutures.remove(task.id);
            await _host.setTaskState(
              task.copyWith(
                status: DownloadStatus.failed,
                errorMessage: 'Not enough storage space for torrent files.',
              ),
            );
            _host.notifications.showFailed(
              notificationId: _host.notifications.idFor(task.id),
              title: task.fileName,
              error: 'Not enough storage space for torrent files.',
            );
            _host.pumpQueue();
            _host.updateTelemetryWidget();
            return;
          }
        }
      }

      // Fire-and-await so the queued→downloading transition is committed
      // before the first progress callback fires.
      // For torrents: update the file metadata list, but do NOT use the disk
      // scan to set downloadedBytes — libtorrent pre-allocates files to their
      // FIX-14: On resume, reset per-file downloadedBytes to 0 so the engine
      // re-reports accurate values. The engine's first progress tick will
      // overwrite with real data.
      List<Map<String, dynamic>>? verifiedTorrentFiles;
      if (task.torrentFiles != null && task.torrentFiles!.isNotEmpty) {
        if (torrentId != null) {
          try {
            // Feed the lengths we already trust so a file whose size the engine
            // cannot report still gets a denominator (a 0 from the engine means
            // unknown, not empty).
            final knownSizes = <int, int>{};
            for (var i = 0; i < task.torrentFiles!.length; i++) {
              final len =
                  (task.torrentFiles![i]['length'] as num?)?.toInt() ?? 0;
              if (len > 0) knownSizes[i] = len;
            }
            final accurateFiles = await TorrentService.getAccurateFileProgress(
              torrentId,
              task.savePath,
              knownSizes: knownSizes,
            );
            if (accurateFiles.isNotEmpty) {
              final accurateByIndex = {
                for (final af in accurateFiles) af.index: af
              };
              final accurateByName = {
                for (final af in accurateFiles) af.name: af
              };
              verifiedTorrentFiles = task.torrentFiles!.map((f) {
                final idx = f['index'] as int?;
                final accurate = (idx != null ? accurateByIndex[idx] : null) ??
                    accurateByName[f['name'] as String? ?? ''];
                if (accurate != null) {
                  // `isEstimated` means the engine could not report this file's
                  // bytes, so `downloadedBytes` is 0 as a placeholder rather than
                  // as a measurement. Writing that 0 through with
                  // `progressEstimated: false` would assert the file is empty and
                  // discard the count this task already carries — a torrent that
                  // was half finished would restart from 0 B on every resume.
                  // Keep the stored figure and pass the flag along instead.
                  if (accurate.isEstimated) {
                    return <String, dynamic>{
                      ...f,
                      'progressEstimated': true,
                    };
                  }
                  return <String, dynamic>{
                    ...f,
                    'downloadedBytes': accurate.downloadedBytes,
                    'progressEstimated': false,
                  };
                }
                final copy = Map<String, dynamic>.from(f);
                if (copy['progressEstimated'] == true) {
                  copy['downloadedBytes'] = 0;
                }
                return copy;
              }).toList();
            }
          } catch (e, st) {
            LoggingService.logger('DownloadOrchestrator')
                .warning('Operation failed', e, st);
          }
        }
        verifiedTorrentFiles ??= task.torrentFiles!.map((f) {
          final copy = Map<String, dynamic>.from(f);
          if (copy['progressEstimated'] == true) {
            copy['downloadedBytes'] = 0;
          }
          return copy;
        }).toList();
      } else {
        verifiedTorrentFiles = task.torrentFiles;
      }

      // Recompute aggregate from verified per-file data so the task-level
      // total can never exceed the sum of its files.
      //
      // Rows flagged `progressEstimated` hold no measurement, so a list made up
      // entirely of them sums to zero. That zero is not a byte count, and
      // persisting it would report a part-finished torrent as starting from
      // nothing every time it resumes — fall back to the stored total instead.
      int? summedTotalDownloaded;
      if (verifiedTorrentFiles != null && verifiedTorrentFiles.isNotEmpty) {
        int sum = 0;
        bool anyMeasured = false;
        for (final f in verifiedTorrentFiles) {
          if (!isTorrentFileSelected(f)) continue;
          if (f['progressEstimated'] != true) anyMeasured = true;
          final bytes = (f['downloadedBytes'] as num?)?.toInt() ?? 0;
          if (bytes > 0) sum += bytes;
        }
        // Only trust a total of zero when at least one row actually measured it.
        if (anyMeasured || sum > 0) summedTotalDownloaded = sum;
      }
      final int realTotalDownloaded =
          summedTotalDownloaded ?? task.downloadedBytes;

      // BUG4: re-check immediately before the downloading commit — a
      // NetworkMonitor / wifi-only / charging / user pause can land during
      // the long async gap above; committing `downloading` would override it.
      if (_pauseLandedDuringStart(task, cancelToken)) {
        await _abortStartAfterPolicyPause(task, earlyReturnCompleter);
        return;
      }

      if (!task.isTorrent && task.fileSize > 0) {
        final remainingBytes = task.fileSize - realTotalDownloaded;
        if (remainingBytes > 0) {
          final hasSpace = await _host.downloadEngine.hasEnoughDiskSpace(
            task.savePath,
            remainingBytes,
          );
          if (!hasSpace) {
            _host.cancelTokens.remove(task.id);
            _host.activeFutures.remove(task.id);
            await _host.setTaskState(
              task.copyWith(
                status: DownloadStatus.failed,
                errorMessage: 'Not enough storage space on disk.',
              ),
            );
            _host.notifications.showFailed(
              notificationId: _host.notifications.idFor(task.id),
              title: task.fileName,
              error: 'Not enough storage space on disk.',
            );
            earlyReturnCompleter.complete();
            return;
          }
        }
      }

      task = task.copyWith(
        status: DownloadStatus.downloading,
        downloadedBytes: realTotalDownloaded,
        clearError: true,
        clearStatusMessage: true,
        clearCompletedAt: true,
        torrentFiles: verifiedTorrentFiles,
      );
      await _host.setTaskState(task);

      // Wire DownloadMetrics for this task
      _host.downloadMetrics[task.id] = DownloadMetrics(
          taskId: task.id, url: task.url)
        ..requestedThreads = runtimeThreadCount
        ..resumed = realTotalDownloaded > 0
        ..resumeBytesSaved = realTotalDownloaded > 0 ? realTotalDownloaded : 0;

      final notificationId = _host.notifications.idFor(task.id);
      // Torrents always reconcile: the guessed name (magnet `dn`) may differ from
      // the real torrent name reported after metadata, and the task's paths must
      // point at the folder libtorrent actually uses so resume stays consistent.
      final baseFileName = task.fileName
          .replaceFirst(RegExp(r'(?:_\d+|\s\(\d+\))(?=\.[^.]+$|$)'), '');
      final urlFileName = fileNameFromUrl(task.url);
      final isAutoName = task.isTorrent ||
          task.fileName == 'torrent_download.zip' ||
          task.fileName.isEmpty ||
          task.fileName == urlFileName ||
          baseFileName == urlFileName ||
          task.fileName.startsWith('download_');

      final hasAudio = !task.isTorrent &&
          task.mergedAudioUrl != null &&
          task.mergedAudioUrl!.isNotEmpty;
      final audioTempPath = hasAudio ? '${task.tempFilePath}.audio' : null;

      // FIX-INTEL: Re-analyze URL to get site intelligence results
      final analysis = SiteIntelligenceService().analyzeUrl(task.url);
      debugPrint(
          '[DMX] Starting task download: ${analysis.siteType.name} (${analysis.profile?.displayName ?? task.url})');

      // Detect YouTube early so we can skip CDN HEAD probes that trigger 429s.
      final isYoutube = task.downloadPageUrl != null &&
          (task.downloadPageUrl!.contains('youtube.com/') ||
              task.downloadPageUrl!.contains('youtu.be/'));

      // Skip proactive YouTube stream refresh; start directly with stored stream URL.

      // Ensure audioSize is properly set for combined downloads.
      // Skip for YouTube — googlevideo.com CDN URLs 429 on extra HEAD requests
      // and the audio size is already provided by the stream resolution step.
      if (hasAudio &&
          task.audioSize <= 0 &&
          task.mergedAudioUrl != null &&
          !isYoutube) {
        try {
          final meta = await _host.downloadEngine.resolveMetadata(
            url: task.mergedAudioUrl!,
            customUserAgent: _host.providerSettingsProvider.customUserAgent,
            cookies: cookieString,
            oauthToken: YoutubeService.oauthToken,
            referer: task.downloadPageUrl,
          );
          if (meta.fileSize > 0) {
            final idx = _host.providerTasks.indexWhere((t) => t.id == task.id);
            if (idx != -1) {
              _host.providerTasks[idx] = _host.providerTasks[idx].copyWith(
                audioSize: meta.fileSize,
              );
              task = _host.providerTasks[idx];
            }
          }
        } catch (e) {
          debugPrint('[DMX] Failed to resolve audio size: $e');
        }
      }

      // Recalculate video transfer size with correct audio size.
      // When sizes were set from stream info: videoTransferSize = fileSize - audioSize.
      // When only total fileSize is known (no sub-sizes from backend): use fileSize directly
      // and rely on the engine's own probe to determine actual video segment size.
      int videoTransferSize;
      if (hasAudio && task.audioSize > 0 && task.fileSize > task.audioSize) {
        videoTransferSize = task.fileSize - task.audioSize;
      } else if (hasAudio && task.audioSize > 0 && task.fileSize > 0) {
        videoTransferSize = (task.fileSize - task.audioSize).clamp(
          0,
          task.fileSize,
        );
      } else if (hasAudio && task.audioSize <= 0) {
        videoTransferSize = 0;
        debugPrint(
          '[FIX-AUDIT-06] audioSize unknown for ${task.id}, '
          'deferring video size to engine probe',
        );
      } else {
        videoTransferSize = task.fileSize;
      }
      // FIX-01: Clamp videoTransferSize to prevent negative values
      if (videoTransferSize < 0) videoTransferSize = 0;

      // If the video transfer size is still unknown and this is NOT a YouTube
      // download, probe the video URL via HEAD so the engine can activate
      // multi-threaded mode. We skip this for YouTube because googlevideo.com
      // CDN URLs 429 easily and every extra HEAD wastes a signed URL's limited
      // window — the engine's single-thread fallback handles them fine.
      if (hasAudio && videoTransferSize <= 0 && !isYoutube) {
        try {
          final videoMeta = await _host.downloadEngine.resolveMetadata(
            url: task.url,
            customUserAgent: _host.providerSettingsProvider.customUserAgent,
            cookies: cookieString,
            oauthToken: YoutubeService.oauthToken,
            referer: task.downloadPageUrl,
          );
          if (videoMeta.fileSize > 0) {
            videoTransferSize = videoMeta.fileSize;
            debugPrint(
              '[DMX] Resolved video transfer size via HEAD probe: $videoTransferSize bytes',
            );
            if (task.fileSize == 0) {
              final newTotal = hasAudio && task.audioSize > 0
                  ? videoTransferSize + task.audioSize
                  : videoTransferSize;
              task = task.copyWith(fileSize: newTotal);
              await _host.setTaskState(task);
            }
          }
        } catch (e) {
          debugPrint('[DMX] Failed to resolve video transfer size: $e');
        }
      }

      // FIX-10: Guard against zero/negative video transfer size
      if (videoTransferSize <= 0 && task.fileSize > 0) {
        videoTransferSize = task.fileSize;
      }
      if (videoTransferSize < 0) videoTransferSize = 0; // FIX-10

      // FIX H-1: When new server omits Content-Length AND the resource
      // host or path changed, the old progress cannot be trusted.
      if (!task.isTorrent &&
          videoTransferSize <= 0 &&
          task.downloadedBytes > 0) {
        final cleanUrl = task.url.trim();
        final oldUri = Uri.tryParse(task.url);
        final newUri = Uri.tryParse(cleanUrl);
        final hostChanged = oldUri?.host != newUri?.host;
        final pathChanged = oldUri?.path != newUri?.path;
        if (hostChanged || pathChanged) {
          debugPrint(
            '[DMX] H-1 FIX: Resource changed and size unknown. Resetting progress.',
          );
          task = task.copyWith(
            downloadedBytes: 0,
            clearChunkDetails: true,
            clearError: true,
            clearStatusMessage: true,
          );
          await _host.setTaskState(task);
          // Also delete stale state sidecars so old ETag cannot corrupt resume
          for (final p in [
            StateStore.pathFor(task.tempFilePath, taskId: task.id),
            '${StateStore.pathFor(task.tempFilePath, taskId: task.id)}.tmp',
            '${task.tempFilePath}.dmxstate',
            '${task.tempFilePath}.dmxstate.tmp',
          ]) {
            try {
              final f = File(p);
              if (await f.exists()) await f.delete();
            } catch (e, st) {
              LoggingService.logger('DownloadOrchestrator')
                  .warning('Operation failed', e, st);
            }
          }
        }
      }

      // Validate resume state before starting
      task = await validateResumeState(
        task,
        threadCount: runtimeThreadCount,
        knownFileSize: videoTransferSize > 0 ? videoTransferSize : null,
      );

      // ═══ FIX YT-2/YT-6: Detect interrupted merge and resume merge-only ═══
      if (!task.isTorrent &&
          task.mergedAudioUrl != null &&
          task.mergedAudioUrl!.isNotEmpty) {
        final videoFile = File(task.tempFilePath);
        final audioFile = File('${task.tempFilePath}.audio');

        if (await videoFile.exists() && await audioFile.exists()) {
          final videoLen = await actualDownloadedBytes(
            task.tempFilePath,
            threadCount: task.threadCount,
            taskId: task.id,
          );
          final audioLen = await actualDownloadedBytes(
            audioFile.path,
            threadCount: max(1, task.audioThreadCount),
            taskId: task.id,
          );

          if (videoLen > 1024 && audioLen > 1024) {
            // FIX(YT2): Don't treat unknown-size audio as complete
            final audioComplete = task.audioProgress >= 1.0 ||
                (audioLen > 0 &&
                    task.audioSize > 0 &&
                    audioLen >= task.audioSize);

            if (videoTransferSize <= 0) {
              debugPrint(
                '[DMX] B5: Skipping merge-only path — video size unknown. '
                'Falling through to normal download path.',
              );
            } else {
              final videoComplete = task.fileSize > 0 &&
                  (videoLen >=
                      (task.fileSize - task.audioSize).clamp(0, task.fileSize));

              if (audioComplete && videoComplete) {
                debugPrint(
                    '[DMX] YT-6 FIX: Both streams complete, resuming merge-only');
                await _host.setTaskState(task.copyWith(
                  status: DownloadStatus.downloading,
                  statusMessage: DownloadStatusMessages.merging,
                  cycleState: CycleState.merging,
                ));

                final merged = await _mergeAudioVideo(task.id, audioFile.path);
                if (_host.cancelTokens[task.id]?.isCancelled == true) return;
                if (merged) {
                  await _finalizeDownload(
                      task.id, _host.notifications.idFor(task.id));
                } else {
                  await _host.setTaskState(task.copyWith(
                    status: DownloadStatus.failed,
                    errorMessage: DownloadStatusMessages.ffmpegMergeFailed,
                  ));
                }
                // Early exit before _executeDownload: release the placeholder
                // cancel token / active future so pause & retry don't hang on
                // a never-completing future or treat the task as in-flight.
                if (!earlyReturnCompleter.isCompleted) {
                  earlyReturnCompleter.complete();
                }
                _host.activeFutures.remove(task.id);
                _host.cancelTokens.remove(task.id);
                return;
              }
            }
          }
        }
      }
      // ═══ END FIX YT-2/YT-6 ═══

      // H-1 FIX: Check if task was paused/deleted during async gap
      final preStartCheck = _host.findTaskById(task.id);
      if (preStartCheck == null ||
          (preStartCheck.status != DownloadStatus.downloading &&
              preStartCheck.status != DownloadStatus.queued)) {
        // Release the placeholder so pause/retry never await a future that
        // can never complete, and a restarted task isn't blocked by a stale
        // cancel token.
        if (!earlyReturnCompleter.isCompleted) {
          earlyReturnCompleter.complete();
        }
        _host.activeFutures.remove(task.id);
        _host.cancelTokens.remove(task.id);
        return;
      }
      // FIX H-3: Zero downloadedBytes in task model immediately when supportsResume is false
      if (!task.isTorrent && !task.supportsResume && task.downloadedBytes > 0) {
        task = task.copyWith(
          downloadedBytes: 0,
          clearChunkDetails: true,
        );
        await _host.setTaskState(task);
        // FIX H-S1: Delete the stale temp file and state sidecars so the
        // engine starts fresh instead of reconciling against old bytes.
        for (final p in [
          task.tempFilePath,
          StateStore.pathFor(task.tempFilePath, taskId: task.id),
          '${StateStore.pathFor(task.tempFilePath, taskId: task.id)}.tmp',
          '${task.tempFilePath}.dmxstate',
          '${task.tempFilePath}.dmxstate.tmp',
          '${task.tempFilePath}.journal',
        ]) {
          try {
            final f = File(p);
            if (await f.exists()) await f.delete();
          } catch (e, st) {
            LoggingService.logger('DownloadOrchestrator')
                .warning('Operation failed', e, st);
          }
        }
      }

      late final Future<void> guardedFuture;
      guardedFuture = _executeDownload(
        task,
        runtimeThreadCount,
        cookieString,
        notificationId,
        isAutoName,
        hasAudio,
        audioTempPath,
        isYoutube,
        videoTransferSize,
        torrentId,
        cancelToken,
      ).then((_) async {
        // FIX-MERGE-2: Remove the duplicate merge/finalize from the .then() callback
        debugPrint('[DMX] _executeDownload completed for ${task.id}');
      }).catchError((Object error, StackTrace stackTrace) async {
        final realError = error;
        // BUG9: the handler below awaits calls that can themselves throw
        // (setTaskState / startOverTask / mirror failover). If it threw, the
        // task used to be stranded `queued` with no retry timer. Track a
        // legitimate requeue (the pump is debounced, so queued-without-timer
        // is legal right after) and guarantee a resolution at the end.
        var handlerRequeuedTask = false;
        var expiredLinkUnresolved = false;
        try {
          // ERR-RESILIENCE-1.1: Classify every download-pipeline failure once so
          // retry decisions, diagnostics and recovery hints stay consistent.
          final classification = ErrorTaxonomy.classify(realError);
          final recoveryAction = classification.recoveryAction;
          _recordDownloadFailure(task.id, realError);
          final errStr = error.toString();
          final is416RangeError = (realError is DioException &&
                  realError.response?.statusCode == 416) ||
              errStr.contains('416');
          final isResumeRejection =
              errStr.contains('Server rejected resume: expected HTTP 206.') ||
                  is416RangeError;
          final recordedBytes = _host.findTaskById(task.id)?.downloadedBytes ??
              task.downloadedBytes;
          final diskBytes = isResumeRejection && !task.isTorrent
              ? await actualDownloadedBytes(
                  task.tempFilePath,
                  threadCount: task.threadCount,
                  taskId: task.id,
                )
              : 0;
          if (isResumeRejection &&
              !is416RangeError &&
              diskBytes == 0 &&
              recordedBytes == 0) {
            final alreadyRestarted =
                _host.resumeRejectionRestarts[task.id] ?? false;
            if (!alreadyRestarted) {
              _host.resumeRejectionRestarts[task.id] = true;
              debugPrint(
                  '[DMX] Server rejected HTTP 206/416 resume. Performing a full restart from byte 0 for task: ${task.id}');
              _host.notifications.cancelNotification(notificationId);
              handlerRequeuedTask = true;
              await _host.startOverTask(
                task.id,
                task.url,
                fromError: true,
                deleteTempFiles: true,
              );
              return;
            }
          }

          debugPrint('================= DOWNLOAD ERROR =================');
          debugPrint('Task ID: ${task.id}');
          debugPrint('URL: ${task.url}');
          debugPrint('Error: $realError');
          if (realError is DioException) {
            debugPrint('DioException Type: ${realError.type}');
            debugPrint('DioException Message: ${realError.message}');
            debugPrint(
              'DioException Response: ${realError.response?.data}',
            );
            debugPrint(
              'DioException Status: ${realError.response?.statusCode}',
            );
            // A DioExceptionType.unknown carries the real cause in `.error`
            // (often a SocketException / HandshakeException / FileSystemException).
            // Without this, "DioException [unknown]: null" is undiagnosable.
            final underlying = realError.error;
            if (underlying != null) {
              debugPrint(
                  'DioException Cause: ${underlying.runtimeType}: $underlying');
              if (underlying is FileSystemException) {
                debugPrint(
                    'DioException Cause OSError: ${underlying.osError} path=${underlying.path}');
              }
            }
          }
          if (realError is FileSystemException) {
            debugPrint(
                'FileSystemException OSError: ${realError.osError} path=${realError.path}');
          }
          debugPrint('Stacktrace: $stackTrace');
          debugPrint('==================================================');

          if (task.isTorrent) {
            final tid = _host.providerTorrentIds[task.id];
            if (tid != null && TorrentService.isTorrentAlive(tid)) {
              // For retryable/transient errors keep the handle (just pause)
              // so the next attempt resumes instantly without re-adding.
              final transientFailure = isRetryableError(realError);
              try {
                TorrentService.pauseTorrent(tid);
                if (!transientFailure) {
                  TorrentService.removeTorrent(tid, deleteFiles: false);
                  _host.providerTorrentIds.remove(task.id);
                }
              } catch (e, st) {
                LoggingService.logger('DownloadOrchestrator')
                    .warning('Operation failed', e, st);
                _host.providerTorrentIds.remove(task.id);
              }
            }
          }

          if (!cancelToken.isCancelled) {
            try {
              cancelToken.cancel('Task failed, cleaning up in-flight requests');
            } catch (e, st) {
              LoggingService.logger('DownloadOrchestrator')
                  .warning('Operation failed', e, st);
            }
          }

          await _host.flushPendingProgress(task.id);
          final current = _host.findTaskById(task.id);
          if (current == null) return;
          final isUserCancelled = (realError is DioException &&
              realError.type == DioExceptionType.cancel);
          final isCancelledOrPaused = isUserCancelled ||
              current.status == DownloadStatus.paused ||
              current.status == DownloadStatus.completed ||
              current.pausedByUser;

          if (isCancelledOrPaused) {
            _host.retryCounts.remove(task.id);
            _host.retryTimers.remove(task.id)?.cancel();
            if (current.status == DownloadStatus.downloading) {
              // BUG10: classify the cancel reason — only user-initiated pauses
              // may set pausedByUser. Network-driven cancels (network_lost /
              // wifi_only_pause) must stay auto-resumable: when the engine
              // unwind exceeds the NetworkMonitor's 5s window, this handler is
              // what publishes the paused state, and a pausedByUser:true here
              // would make _resumeFromNetworkDisconnect skip it forever.
              final outcome = cancelPauseOutcome(
                cancelReasonOf(realError, cancelToken),
                alreadyUserPaused: current.pausedByUser,
              );
              // Keep the wifi-only resume set in sync when this handler is what
              // publishes a policy pause (the engine unwind exceeded the
              // monitor's 5s window).
              if (outcome.waitingMessage ==
                  DownloadStatusMessages.waitingWifi) {
                _host.networkMonitor.markWifiWaiting(task.id);
              }
              await _host.setTaskState(
                current.copyWith(
                  status: DownloadStatus.paused,
                  pausedByUser: outcome.isUserPause,
                  pauseReason: outcome.isUserPause
                      ? PauseReason.user
                      : PauseReason.networkLost,
                  errorMessage: outcome.waitingMessage ?? current.errorMessage,
                  speed: 0,
                  clearEta: true,
                ),
              );
            }
            _host.notifications.cancelNotification(notificationId);
            return;
          }

          if (realError is DioException &&
              realError.type == DioExceptionType.cancel) {
            _host.retryCounts.remove(task.id);
            if (current.status == DownloadStatus.downloading) {
              await _host.setTaskState(
                current.copyWith(speed: 0, clearEta: true),
              );
            }
            _host.notifications.cancelNotification(notificationId);
            return;
          }

          // Audio sidecar intentionally preserved on failure.
          // Retry / resume can continue from the existing .audio + .audio.dmxstate.

          // BUG5: Expired-URL recovery used to exist only for YouTube. The
          // engine now throws UrlExpiredException for generic hosts too
          // (410 Gone, or 401/403 with expiry hints), and isRetryableError
          // returns false for those statuses — so the link was never
          // refreshed. For non-YouTube tasks with mirrors, fail over to the
          // next mirror; otherwise fall through to the permanent-failure path
          // with a clear refresh-URL hint.
          final isExpiredUrlError = realError is UrlExpiredException;
          if (isExpiredUrlError && !_isYouTubeTask(task)) {
            final mirrorUrl = _nextMirrorUrl(current);
            if (mirrorUrl != null) {
              debugPrint(
                  '[DMX] BUG5: URL expired for ${task.id}; failing over to mirror');
              _host.notifications.cancelNotification(notificationId);
              handlerRequeuedTask = true;
              await _host.updateTaskUrlAndResume(task.id, mirrorUrl);
              return;
            }
            final refreshPageUrl = current.downloadPageUrl ??
                current.customHeaders?['Referer'] ??
                current.customHeaders?['referer'];
            if (ExpiredUrlRefresher.isValidRefreshPageUrl(refreshPageUrl) &&
                _autoRefreshAttempted.add(task.id)) {
              debugPrint(
                  '[DMX] Attempting one-shot headless refresh for ${task.id}');
              final refreshed = await ExpiredUrlRefresher.instance.refresh(
                pageUrl: refreshPageUrl!,
                expiredUrl: current.url,
                expectedFileName: current.fileName,
                expectedFileSize: current.fileSize,
                userAgent: current.customHeaders?['User-Agent'],
                verifyIdentity: true,
              );
              if (refreshed != null && refreshed.url.isNotEmpty) {
                final mergedHeaders = <String, String>{
                  ...?current.customHeaders,
                  ...refreshed.headers,
                };
                _host.notifications.cancelNotification(notificationId);
                handlerRequeuedTask = true;
                await _host.updateTaskUrlAndResume(
                  task.id,
                  refreshed.url,
                  customHeaders: mergedHeaders.isEmpty ? null : mergedHeaders,
                );
                return;
              }
            }
            expiredLinkUnresolved = true;
          }

          // ERR-RESILIENCE-1.1: Retry policy derived from the taxonomy.
          // refreshUrl is transient for YouTube (URL rotation) and permanent
          // for generic auth failures — gate it on the existing task-aware check.
          // BUG5: a UrlExpiredException on a YouTube task keeps the specialized
          // re-queue path (the pre-start R-2 refresh resolves a fresh URL).
          final actionRetryable = recoveryAction == RecoveryAction.retrySame ||
              recoveryAction == RecoveryAction.retryWithDelay ||
              (recoveryAction == RecoveryAction.refreshUrl &&
                  (_isYouTubeTask(task) &&
                      (isExpiredUrlError || _isYouTubeStreamError(realError))));
          final isRetryable = actionRetryable || isRetryableError(realError);
          final maxRetries =
              _host.providerSettingsProvider.autoRetryEnabled && isRetryable
                  ? _host.providerSettingsProvider.maxRetries
                  : 0;
          final currentRetry = _host.retryCounts[task.id] ?? 0;

          if (currentRetry < maxRetries) {
            _host.retryCounts[task.id] = currentRetry + 1;
            // BUG7: exponential backoff with a hard cap instead of a flat
            // retryDelaySeconds between every attempt.
            final delaySeconds = retryBackoffSeconds(
                _host.providerSettingsProvider.retryDelaySeconds, currentRetry);
            debugPrint(
              'Transient error for task ${task.id}. Retrying (${currentRetry + 1}/$maxRetries) in $delaySeconds seconds...',
            );

            await _host.setTaskState(
              current.copyWith(
                status: DownloadStatus.queued,
                speed: 0,
                errorMessage:
                    'Retrying in $delaySeconds seconds: ${errorMessage(realError)}',
              ),
            );

            _host.retryTimers[task.id]?.cancel();
            _host.retryTimers[task.id] = Timer(
              Duration(seconds: delaySeconds),
              () {
                _host.retryTimers.remove(task.id);
                if (_host.providerDisposed) return;
                final checkedTask = _host.findTaskById(task.id);
                if (checkedTask != null &&
                    checkedTask.status == DownloadStatus.queued) {
                  _host.pumpQueue();
                }
              },
            );
            return;
          }

          final wasExhausted =
              isRetryable && currentRetry >= maxRetries && maxRetries > 0;
          _host.retryCounts.remove(task.id);

          // FIX-INTEL: Record failure outcome
          SiteIntelligenceService().recordOutcome(task.url, false);

          final errLower = realError.toString().toLowerCase();
          final isIntegrityMismatch =
              realError is FileChangedOnServerException ||
                  errLower.contains('file changed on server') ||
                  errLower.contains('filechangedonserver');

          // Preserve partial data and .dmxstate for expired links, exhausted retries,
          // and recoverable errors so manual retry or link update can resume without data loss.
          // Only wipe files if server content changed (integrity failure).
          final shouldPreserveParts = !isIntegrityMismatch;

          if (!shouldPreserveParts) {
            for (final path in [
              current.tempFilePath,
              StateStore.pathFor(current.tempFilePath, taskId: current.id),
              '${current.tempFilePath}.dmxstate',
              '${current.tempFilePath}.journal',
              '${current.tempFilePath}.audio',
              StateStore.pathFor('${current.tempFilePath}.audio',
                  taskId: current.id),
              '${current.tempFilePath}.audio.dmxstate',
              '${current.tempFilePath}.audio.journal',
            ]) {
              try {
                final f = File(path);
                if (await f.exists()) await f.delete();
              } catch (e, st) {
                LoggingService.logger('DownloadOrchestrator')
                    .warning('Operation failed', e, st);
              }
            }
          }

          // Preserve partial temp files if failure is retryable or link expired so manual retry can resume
          try {
            await _host.cleanupPartFiles(current,
                preserveParts: shouldPreserveParts);
            await cleanupTempFiles(current, preserveParts: shouldPreserveParts);
          } catch (e) {
            debugPrint(
              'Failed to clean up temp files on error: $e',
            );
          }
          // BUG5: a non-refreshable expired/blocked link must tell the user what to do
          // instead of staying stuck on "Refreshing link…" or surfacing a raw Dio/HTTP error.
          final failureMessage = expiredLinkUnresolved
              ? (current.downloadPageUrl != null &&
                      current.downloadPageUrl!.isNotEmpty
                  ? 'Link expired or blocked — open source page to refresh URL. '
                      '(${errorMessage(realError)})'
                  : 'Link expired or blocked — update the download URL and try again. '
                      '(${errorMessage(realError)})')
              : wasExhausted
                  ? 'Download failed after $maxRetries retries. Please check your network and try again.'
                  : errorMessage(realError);
          await _host.setTaskState(
            current.copyWith(
              status: DownloadStatus.failed,
              cycleState: CycleState.failed,
              pauseReason:
                  expiredLinkUnresolved ? PauseReason.urlExpired : null,
              speed: 0,
              clearEta: true,
              clearStatusMessage: true,
              // ERR-RESILIENCE-1.2: Propagate a FailureCategory + recovery hint
              // on every permanent failure so the UI can offer a context-aware
              // retry/recovery path.
              failureCategory: RecoveryHints.fromError(realError),
              recoveryHint: RecoveryHints.hintFor(
                RecoveryHints.fromError(realError),
              ),
              errorMessage: failureMessage,
            ),
          );
          if (wasExhausted) {
            _host.notifications.showFailed(
              notificationId: notificationId,
              title: task.fileName,
              error:
                  'Download failed after $maxRetries retries. Please check your network and try again.',
            );
            DiagnosticService.instance.record(
              'download_engine',
              'Download failed after $maxRetries retries. Error: ${errorMessage(realError)}',
              error: realError,
            );
          } else {
            _host.notifications.showFailed(
              notificationId: notificationId,
              title: task.fileName,
              error: failureMessage,
            );
          }
          // FIX-2.1: Clean up per-task state on permanent failure
          if (!isRetryable || wasExhausted) {
            _cleanupTaskState(task.id);
          }
        } catch (handlerError, handlerStack) {
          // BUG9: the handler itself must never throw asynchronously — that
          // used to leave the task queued with no timer and leak an
          // unhandled async error.
          LoggingService.logger('DownloadOrchestrator').severe(
              'BUG9: download error handler failed for ${task.id}',
              handlerError,
              handlerStack);
        } finally {
          // BUG9: guarantee a `queued` task ends up either failed or queued
          // WITH a retry timer. The requeue paths (start-over, mirror
          // failover) pump the queue with a debounce, so they are exempt.
          try {
            final live = _host.findTaskById(task.id);
            if (!handlerRequeuedTask &&
                live != null &&
                live.status == DownloadStatus.queued &&
                !_host.retryTimers.containsKey(task.id) &&
                !isTaskPendingStart(task.id) &&
                !_host.providerDisposed) {
              Timer(const Duration(seconds: 2), () {
                unawaited(_failQueuedTaskWithoutTimer(task.id));
              });
            }
          } catch (e) {
            debugPrint(
                '[DMX] BUG9: resolution guarantee check failed for ${task.id}: $e');
          }
        }
      }).whenComplete(() {
        _host.cancelTokens.remove(task.id);
        _lastAudioStateSaveMs.remove(task.id);
        _pushScheduled.remove(task.id);
        if (identical(_host.activeFutures[task.id], guardedFuture)) {
          _host.activeFutures.remove(task.id);
        }
        // Don't pumpQueue here if this task was set to queued (retry
        // scheduled by catchError). The retry timer will restart it after
        // the configured delay — immediate pumpQueue would defeat the delay
        // and create a fast fail loop.
        final status = _host.findTaskById(task.id)?.status;
        if (status != DownloadStatus.queued) {
          _host.pumpQueue();
        }
        if (_host.activeOrSeedingCount == 0) {
          BackgroundService.stop();
          _host.providerStopWidgetTimer();
        } else {
          _host.notifications.updateBackgroundNotification();
        }
        _host.updateTelemetryWidget();
        if (!earlyReturnCompleter.isCompleted) {
          earlyReturnCompleter.complete();
        }
      });
      _host.activeFutures[task.id] = guardedFuture;
    } catch (e, st) {
      // FIX-1: _startTaskBody must never leave a task stuck in queued or leak
      // the _startingTaskIds entry. Any unhandled exception (disk full, resolve
      // failure) marks the task failed and frees the concurrency slot.
      debugPrint('[DMX] _startTaskBody unexpected error for ${task.id}: $e');
      debugPrint('[DMX] _startTaskBody stack: $st');
      _recordDownloadFailure(task.id, e);
      // Unregister the placeholder cancel token / active future so a retry of
      // this task is not blocked by stale state after an unexpected failure.
      _host.activeFutures.remove(task.id);
      _host.cancelTokens.remove(task.id);
      final live = _host.findTaskById(task.id);
      if (live != null && live.status == DownloadStatus.queued) {
        await _host.setTaskState(live.copyWith(
          status: DownloadStatus.failed,
          errorMessage: 'Start failed: $e',
          speed: 0,
          clearEta: true,
        ));
      }
      _host.pumpQueue();
    }
  }

  /// A torrent handle is reusable only while the native session still owns
  /// it. Stats map first (cheap), then a live file query as fallback.
  bool _isTorrentAlive(int id) {
    if (_host.providerLatestTorrentStats.containsKey(id)) return true;
    try {
      return TorrentService.isTorrentAlive(id);
    } catch (e, st) {
      Logger(
        'download_orchestrator',
      ).warning('[download_orchestrator] operation failed', e, st);
      return false;
    }
  }

  // FIX #4: Prevent YouTube refresh from swapping video/audio MIME type.
  /// Whether the MIME types of old and new YouTube stream URLs are compatible.
  @visibleForTesting
  bool youtubeMimeCompatible(String oldUrl, String newUrl) {
    final oldMime = Uri.tryParse(
      oldUrl,
    )?.queryParameters['mime']?.split('/').first;
    final newMime = Uri.tryParse(
      newUrl,
    )?.queryParameters['mime']?.split('/').first;
    if (oldMime == null || newMime == null) return true;
    return oldMime == newMime;
  }

  @visibleForTesting
  bool youtubeStreamRequiresMuxing(String? streamType) {
    final normalized = (streamType ?? '').toLowerCase().trim();
    return normalized == 'video_only' || normalized == 'video';
  }

  bool shouldRejectResolvedYoutubeUrl(String? resolvedUrl) {
    if (resolvedUrl == null || resolvedUrl.trim().isEmpty) return true;
    return isYouTubePageUrl(resolvedUrl);
  }

  Future<Map<String, dynamic>?> _refreshYoutubeStreamUrlSafe(
    String pageUrl,
    String oldStreamUrl,
  ) async {
    final refreshed = await YoutubeService.refreshStreamUrl(
      pageUrl,
      oldStreamUrl,
    );
    if (refreshed == null || refreshed.isEmpty) return refreshed;

    final refreshedUrl = refreshed['url'] as String?;
    if (refreshedUrl != null &&
        !youtubeMimeCompatible(oldStreamUrl, refreshedUrl)) {
      throw Exception(
        'YouTube stream type changed during URL refresh. Please re-add the download.',
      );
    }

    return refreshed;
  }

  /// Returns a user-friendly error message for the given [error].
  @visibleForTesting
  String errorMessage(Object error) {
    if (error is InsufficientStorageException) {
      return error.message;
    }
    if (error is DownloadIntegrityException) {
      return 'Download integrity check failed: ${error.message}';
    }
    if (error is IsolateSpawnTimeoutException) {
      return error.message;
    }
    if (error is DioException) {
      final statusCode = error.response?.statusCode;
      if (statusCode != null) {
        return switch (statusCode) {
          403 => '403 Forbidden: Access denied. (Raw: ${error.message})',
          401 =>
            '401 Unauthorized: Authentication is required. (Raw: ${error.message})',
          404 =>
            '404 Not Found: The file was not found. (Raw: ${error.message})',
          410 =>
            '410 Gone: The file has been permanently removed. (Raw: ${error.message})',
          416 =>
            '416 Range Not Satisfiable: Invalid byte range. (Raw: ${error.message})',
          500 => '500 Internal Server Error. (Raw: ${error.message})',
          503 =>
            '503 Service Unavailable: Server is overloaded. (Raw: ${error.message})',
          _ =>
            'HTTP Error $statusCode: ${error.message ?? "Server returned invalid response."}',
        };
      }
      return 'Dio Error: ${error.message ?? error.type.name}';
    }
    return 'Error: ${error.toString()}';
  }

  /// Whether [error] is transient and the download should be retried.
  @visibleForTesting
  bool isRetryableError(Object error) {
    final msg = error.toString().toLowerCase();
    if (error is InsufficientStorageException) {
      return false; // Retrying won't free up disk space.
    }
    // BUG7: disk-full / I-O / permission failures and expired links don't
    // heal by retrying — the taxonomy maps them to showSettings /
    // refreshUrl recovery paths instead of blind re-attempts.
    if (error is FileSystemException ||
        error is PositionalFileWriterException) {
      return false;
    }
    if (error is UrlExpiredException) {
      return false;
    }
    if (msg.contains('permission denied') ||
        msg.contains('access is denied') ||
        msg.contains('errno = 13')) {
      return false;
    }
    if (error is DownloadIntegrityException ||
        msg.contains('file changed on server') ||
        msg.contains('filechangedonserver')) {
      return false;
    }
    if (msg.contains('merge') ||
        msg.contains('ffmpeg') ||
        msg.contains('file missing') ||
        msg.contains('video file missing') ||
        msg.contains('audio file missing') ||
        msg.contains('output file missing') ||
        msg.contains('temporary download file missing') ||
        (msg.contains('not found') &&
            !msg.contains('stream') &&
            !msg.contains('youtube') &&
            !msg.contains('mirror'))) {
      return false;
    }
    // FIX-10: YouTube stream expiry and bot detection are transient
    if (msg.contains('html_instead_of_media') ||
        msg.contains('html instead of media') ||
        msg.contains('sign in to confirm') ||
        msg.contains('bot')) {
      return true;
    }
    if (error is DioException) {
      if (error.type == DioExceptionType.cancel) {
        return false;
      }
      // Torrent handle truly gone — silently re-queuing would restart from
      // scratch (magnet re-added, metadata cleared). Let the user retry manually.
      final errMsg = (error.error ?? error.message ?? '').toString();
      if (errMsg.contains('Torrent handle lost')) {
        return false;
      }
      final statusCode = error.response?.statusCode;
      if (statusCode != null) {
        if (statusCode == 400 ||
            statusCode == 401 ||
            statusCode == 403 ||
            statusCode == 404 ||
            statusCode == 410 ||
            statusCode == 416) {
          // A generic 403/410 (auth/access denied) must NOT be retried. The
          // YouTube-only case (expired stream URL) is handled by
          // _isYouTubeStreamError at the task-aware call sites below.
          return false;
        }
      }
    }

    return true;
  }

  /// True for 403/410 HTTP errors that usually mean an expired YouTube
  /// stream URL or a bot-check page, or backend cold-start errors.
  /// Only meaningful for YouTube tasks.
  static bool _isYouTubeStreamError(Object error) {
    if (error is DioException) {
      final statusCode = error.response?.statusCode;
      if (statusCode == 403 ||
          statusCode == 410 ||
          statusCode == 404 ||
          (statusCode != null && statusCode >= 500)) {
        return true;
      }
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('html_instead_of_media') ||
        msg.contains('html instead of media') ||
        msg.contains('sign in to confirm') ||
        msg.contains('bot') ||
        msg.contains('stream') ||
        msg.contains('backend') ||
        msg.contains('cannot reach') ||
        msg.contains('failed to load youtube');
  }

  /// Whether [task] belongs to a YouTube download. Used to scope the
  /// expired-stream retry (403/410) to YouTube tasks only.
  static bool _isYouTubeTask(DownloadTask task) {
    if (task.youtubeQualityPreset != null) return true;
    final url = '${task.url} ${task.downloadPageUrl ?? ''}'.toLowerCase();
    return url.contains('youtube.com') || url.contains('youtu.be');
  }

  /// BUG5: Next usable mirror URL for expired-link failover — the first
  /// mirror that is non-empty and differs from the failing URL, or null when
  /// no failover target remains.
  static String? _nextMirrorUrl(DownloadTask task) {
    for (final mirror in task.mirrorUrls ?? const <String>[]) {
      if (mirror.isNotEmpty && mirror != task.url) return mirror;
    }
    return null;
  }

  /// BUG10: Extracts the human-readable cancel reason from a cancel error /
  /// token (e.g. 'paused:user', 'network_lost', 'wifi_only_pause').
  @visibleForTesting
  static String? cancelReasonOf(Object error, CancelToken cancelToken) {
    String? describe(Object? o) {
      if (o == null) return null;
      final s = o.toString();
      return s.trim().isEmpty ? null : s;
    }

    if (error is DioException) {
      final direct = describe(error.error) ?? describe(error.message);
      if (direct != null) return direct;
    }
    final cancelError = cancelToken.cancelError;
    if (cancelError is DioException) {
      return describe(cancelError.error) ?? describe(cancelError.message);
    }
    return null;
  }

  /// BUG10: Maps a cancel reason to the pause outcome the error handler
  /// should publish. Only user-initiated reasons produce a user pause;
  /// network-driven reasons get the matching waiting status message so the
  /// task auto-resumes when connectivity returns.
  @visibleForTesting
  static ({bool isUserPause, String? waitingMessage}) cancelPauseOutcome(
    String? cancelMessage, {
    bool alreadyUserPaused = false,
  }) {
    if (alreadyUserPaused) {
      return (isUserPause: true, waitingMessage: null);
    }
    final raw = cancelMessage != null && cancelMessage.startsWith('paused:')
        ? cancelMessage.substring('paused:'.length)
        : cancelMessage;
    final reason = PauseReason.fromName(raw, fallback: PauseReason.unknown);
    if (reason == PauseReason.user) {
      return (isUserPause: true, waitingMessage: null);
    }
    if (raw == 'wifi_only_pause') {
      return (
        isUserPause: false,
        waitingMessage: DownloadStatusMessages.waitingWifi,
      );
    }
    if (reason == PauseReason.networkLost || raw == 'network_lost') {
      return (
        isUserPause: false,
        waitingMessage: DownloadStatusMessages.waitingNetwork,
      );
    }
    return (isUserPause: false, waitingMessage: null);
  }

  /// BUG7: Exponential backoff for auto-retry scheduling — the base
  /// `retryDelaySeconds` doubles per attempt and caps at 5 minutes so a
  /// flapping download cannot hammer its source every few seconds.
  @visibleForTesting
  static int retryBackoffSeconds(int baseSeconds, int retryIndex) {
    if (baseSeconds <= 0) return 0;
    final shifted = baseSeconds * (1 << retryIndex.clamp(0, 12));
    return shifted > _maxRetryBackoffSeconds
        ? _maxRetryBackoffSeconds
        : shifted;
  }

  static const int _maxRetryBackoffSeconds = 300;

  /// BUG9: Terminal resolution for a task stranded `queued` with no retry
  /// timer and no pending start — the tail guarantee of the download error
  /// handler (invoked from a short grace timer so a debounced queue pump can
  /// still pick the task up).
  Future<void> _failQueuedTaskWithoutTimer(String taskId) async {
    try {
      if (_host.providerDisposed) return;
      final live = _host.findTaskById(taskId);
      if (live == null || live.status != DownloadStatus.queued) return;
      if (_host.retryTimers.containsKey(taskId) || isTaskPendingStart(taskId)) {
        return;
      }
      await _host.setTaskState(live.copyWith(
        status: DownloadStatus.failed,
        speed: 0,
        clearEta: true,
        errorMessage: 'Download failed. Tap retry to start again.',
      ));
    } catch (e) {
      debugPrint('[DMX] BUG9: queued-task resolution failed for $taskId: $e');
    }
  }

  /// Maps common file extensions to MIME types for MediaStore insertion.
  static String _mimeTypeFromExtension(String ext) {
    switch (ext.toLowerCase()) {
      case '.mp4':
        return 'video/mp4';
      case '.mkv':
        return 'video/x-matroska';
      case '.webm':
        return 'video/webm';
      case '.avi':
        return 'video/x-msvideo';
      case '.mov':
        return 'video/quicktime';
      case '.mp3':
        return 'audio/mpeg';
      case '.m4a':
        return 'audio/mp4';
      case '.ogg':
      case '.opus':
        return 'audio/ogg';
      case '.wav':
        return 'audio/wav';
      case '.flac':
        return 'audio/flac';
      case '.pdf':
        return 'application/pdf';
      case '.zip':
        return 'application/zip';
      case '.jpg':
      case '.jpeg':
        return 'image/jpeg';
      case '.png':
        return 'image/png';
      case '.gif':
        return 'image/gif';
      case '.webp':
        return 'image/webp';
      case '.doc':
        return 'application/msword';
      case '.docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case '.apk':
        return 'application/vnd.android.package-archive';
      default:
        return 'application/octet-stream';
    }
  }

  /// Cleans up temporary download artifacts (.dmxpart, .dmxstate, .journal, .audio)
  /// for a task when a non-retryable failure occurs.
  Future<void> cleanupTempFiles(
    DownloadTask task, {
    bool preserveParts = false,
  }) async {
    final List<File> sidecars = [
      File('${task.tempFilePath}.journal'), // always safe to delete
      File('${task.tempFilePath}.audio.journal'), // M1: always safe to delete
      File(
          '${task.tempFilePath}.dmxdone'), // H1: completion marker, safe to delete
    ];

    if (!preserveParts) {
      sidecars.add(File(task.tempFilePath));
      sidecars
          .add(File(StateStore.pathFor(task.tempFilePath, taskId: task.id)));
      sidecars.add(File('${task.tempFilePath}.dmxstate'));
      if (task.mergedAudioUrl != null && task.mergedAudioUrl!.isNotEmpty) {
        sidecars.add(File('${task.tempFilePath}.audio'));
        sidecars.add(File(
            StateStore.pathFor('${task.tempFilePath}.audio', taskId: task.id)));
        sidecars.add(File('${task.tempFilePath}.audio.dmxstate'));
      }
    }

    for (final f in sidecars) {
      try {
        if (await f.exists()) await f.delete();
      } catch (e, st) {
        Logger('download_orchestrator').warning(
          '[download_orchestrator] cleanupTempFiles failed for ${f.path}',
          e,
          st,
        );
      }
    }
  }

  Future<void> cleanupHttpArtifacts(
    DownloadTask task, {
    bool preserveParts = false,
  }) async {
    try {
      if (!preserveParts) {
        // Full cleanup: delete the main temp file
        final tempFile = File(task.tempFilePath);
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
        // Delete per-thread part files
        for (int i = 0; i < task.threadCount; i++) {
          final partFile = File('${task.tempFilePath}.part$i');
          if (await partFile.exists()) {
            await partFile.delete();
          }
        }
      }

      // Sidecars: always delete journal (transient crash marker).
      // When preserving, keep .dmxstate / .audio / .audio.dmxstate / .merged
      final sidecars = <File>[
        File('${task.tempFilePath}.journal'), // always safe to delete
        File('${task.tempFilePath}.audio.journal'), // M1: always safe to delete
      ];

      if (!preserveParts) {
        sidecars.addAll([
          File(StateStore.pathFor(task.tempFilePath, taskId: task.id)),
          File('${task.tempFilePath}.dmxstate'),
          File('${task.tempFilePath}.audio'),
          File(StateStore.pathFor('${task.tempFilePath}.audio',
              taskId: task.id)),
          File('${task.tempFilePath}.audio.dmxstate'),
          File('${task.tempFilePath}.merged'),
        ]);
      }

      for (final f in sidecars) {
        if (await f.exists()) {
          await f.delete();
        }
      }
    } catch (e) {
      debugPrint('Failed to clean up HTTP artifacts for ${task.id}: $e');
    }
  }

  Future<void> cleanupAllArtifacts(
    DownloadTask task, {
    bool preserveParts = false,
  }) async {
    final isTorrent =
        task.torrentFiles != null && task.torrentFiles!.isNotEmpty;
    if (isTorrent) {
      await cleanupTorrentArtifacts(task);
    } else {
      await cleanupHttpArtifacts(task, preserveParts: preserveParts);
    }
  }

  Future<void> cleanupTorrentArtifacts(DownloadTask task) async {
    if (task.tempFilePath.trim().isEmpty) return;
    try {
      final sidecars = [
        File(StateStore.pathFor(task.tempFilePath, taskId: task.id)),
        File('${task.tempFilePath}.dmxstate'),
        File('${task.tempFilePath}.journal'),
        File('${task.tempFilePath}.torrent'),
      ];
      for (final f in sidecars) {
        if (await f.exists()) {
          await f.delete();
        }
      }
    } catch (e) {
      debugPrint('Failed to clean up Torrent artifacts for ${task.id}: $e');
    }
  }

  Future<void> cleanupPartFiles(
    DownloadTask task, {
    bool preserveParts = false,
  }) async {
    await cleanupAllArtifacts(task, preserveParts: preserveParts);
  }

  /// Reads actual downloaded bytes from a .dmxstate sidecar file.
  /// Returns 0 if the file doesn't exist or is corrupted.
  static Future<int> _readDmxStateBytes(
    String tempFilePath, {
    int threadCount = 1,
    String? taskId,
  }) async {
    return actualDownloadedBytes(tempFilePath,
        threadCount: threadCount, taskId: taskId);
  }

  /// Converts persisted [ChunkState] entries into UI [ChunkDetail] snapshots.
  static List<ChunkDetail> chunkDetailsFromTransferChunks(
    List<ChunkState> chunks,
  ) {
    return chunks.asMap().entries.map((e) {
      final c = e.value;
      final rawRatio = c.ratio;
      final safeRatio =
          (rawRatio.isNaN || rawRatio.isInfinite || rawRatio < 0.0)
              ? 0.0
              : rawRatio.clamp(0.0, 1.0);
      return ChunkDetail(
        index: e.key,
        start: c.start,
        end: c.end,
        downloaded: c.downloaded,
        size: c.size,
        ratio: safeRatio,
      );
    }).toList();
  }

  /// FIX-9: Normalizes a chunk list so its sum equals `downloadedBytes /
  /// fileSize * chunks.length`. Adaptive thread redistribution can otherwise
  /// drift the per-chunk percentages, producing inconsistent bar segments.
  // FIX-B6: Normalize chunks without distorting 100%-complete chunks
  static List<double> normalizeChunks(
    List<double> chunks,
    int fileSize,
    int downloadedBytes,
  ) {
    if (fileSize <= 0 || chunks.isEmpty) return chunks;
    // FIX-09: Sanitize NaN/Infinity chunks before normalizing.
    final safeChunks = chunks.map((c) {
      if (c.isNaN || c.isInfinite) return 0.0;
      return c.clamp(0.0, 1.0);
    }).toList();
    final targetSum =
        (downloadedBytes / fileSize).clamp(0.0, 1.0) * safeChunks.length;
    // Lock completed chunks
    final locked = safeChunks.map((c) => c >= 0.999 ? 1.0 : c).toList();
    final lockedSum =
        locked.where((c) => c >= 1.0).fold<double>(0.0, (s, c) => s + c);
    final remainingTarget =
        (targetSum - lockedSum).clamp(0.0, locked.length - lockedSum);
    final unlocked = locked.where((c) => c < 1.0).toList();
    final unlockedSum = unlocked.fold<double>(0.0, (s, c) => s + c);
    if (unlockedSum <= 0) return locked;
    final scale = remainingTarget / unlockedSum;
    int ui = 0;
    return locked.map((c) {
      if (c >= 1.0) return 1.0;
      final scaled = (unlocked[ui++] * scale).clamp(0.0, 1.0);
      return scaled;
    }).toList();
  }

  // FIX-AUDIT-A1: Audio state persistence helper
  final Map<String, int> _lastAudioStateSaveMs = {};
}
