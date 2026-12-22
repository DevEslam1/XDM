import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../../../../core/services/database_service.dart';
import '../../../../core/services/logging_service.dart';
import '../../../../core/services/retry_engine.dart';
import '../../../../core/services/torrent_resume_store.dart';
import '../../../../core/services/torrent_service.dart';
import '../../../../core/utils/file_utils.dart';
import '../../../../core/utils/torrent_id_resolver.dart';
import '../../../../features/settings/provider/settings_provider.dart';
import '../../models/download_task.dart';

/// Thrown when the native torrent engine rejects an add (returns -1).
class TorrentAddRejectedException implements Exception {
  const TorrentAddRejectedException();
  @override
  String toString() =>
      'TorrentAddRejectedException: torrent engine rejected the torrent';
}

/// Mixin that encapsulates torrent-specific orchestration: seeding lifecycle,
/// per-file progress distribution, upload limit management, and torrent stats
/// queries.
///
/// Requires the host class to expose:
///  - `List<DownloadTask> get providerTasks`
///  - `Map<String, int> get providerTorrentIds`
///  - `Map<int, TorrentUpdateInfo> get providerLatestTorrentStats`
///  - `SettingsProvider get providerSettingsProvider`
///  - `DownloadTask? findTaskById(String id)`
///  - `DatabaseService get providerDatabaseService`
///  - `void providerNotifyListeners()`
///  - `void providerStartWidgetTimer()`
mixin DownloadTorrentMixin {
  // ---------------------------------------------------------------------------
  // Abstract contract — must be provided by the host class
  // ---------------------------------------------------------------------------
  List<DownloadTask> get providerTasks;
  Map<String, int> get providerTorrentIds;
  Map<int, TorrentUpdateInfo> get providerLatestTorrentStats;
  SettingsProvider get providerSettingsProvider;
  DownloadTask? findTaskById(String id);
  void updateProgressTask(DownloadTask updated);
  DatabaseService get providerDatabaseService;
  void providerNotifyListeners();
  void providerStartWidgetTimer();
  set filteredTasksDirty(bool value);

  /// Whether the device is currently on Wi-Fi / ethernet (used by the seeding
  /// ratio policy's "seed only on Wi-Fi" rule).
  bool get providerIsOnWifi;

  /// Whether the device is currently charging (used by the seeding ratio
  /// policy's "seed only when charging" rule).
  bool get providerIsCharging;

  // ---------------------------------------------------------------------------
  // Seeding lifecycle
  // ---------------------------------------------------------------------------
  Future<void> startSeedingTorrent(DownloadTask task) async {
    // B3: Check whether a live native handle already exists before adding.
    //     If the Dart map has an entry AND the native session still has the
    //     torrent alive, just resume it — no duplicate handle created.
    if (providerTorrentIds.containsKey(task.id)) {
      final existingId = providerTorrentIds[task.id]!;
      if (TorrentService.isTorrentAlive(existingId)) {
        // FIX-02: check for error state before resuming
        final latestStats = providerLatestTorrentStats[existingId];
        if (latestStats != null &&
            latestStats.stateLabel.toLowerCase().contains('error')) {
          debugPrint(
            '[DMX] Torrent $existingId is in error state. '
            'Removing and re-adding for clean retry.',
          );
          try {
            TorrentService.pauseTorrent(existingId);
            TorrentService.removeTorrent(existingId, deleteFiles: false);
          } catch (e, st) {
            LoggingService.logger('DownloadTorrentMixin').warning(
                'Failed to remove stale error torrent $existingId', e, st);
          }
          providerTorrentIds.remove(task.id);
          // Fall through to the add-new-handle path below
        } else {
          TorrentService.resumeTorrent(existingId);
          return;
        }
      }
      // Stale map entry: the native session no longer knows this ID.
      // Remove it so the add below creates a fresh handle cleanly.
      providerTorrentIds.remove(task.id);
    }
    try {
      final saveDir = task.savePath;
      List<int>? resumeBytes;
      try {
        final stored =
            await TorrentResumeStore.loadResumeDataForSource(task.url);
        if (stored != null && stored.isNotEmpty) {
          resumeBytes = stored.toList();
        }
      } catch (_) {}

      // ERR-RESILIENCE-2.1/5.1: Centralized retry for the native add
      // operation. A rejected handle (torrentId < 0) or a transient native
      // error is retried once after a short backoff before the task is failed.
      final torrentId = await RetryEngine(
        maxRetries: 1,
        baseDelay: const Duration(seconds: 2),
        backoffMultiplier: 2.0,
        maxDelay: const Duration(seconds: 4),
      ).execute(
        () async {
          if (task.url.startsWith('magnet:')) {
            final id = TorrentService.addMagnet(task.url, saveDir,
                resumeData: resumeBytes);
            if (id < 0) throw const TorrentAddRejectedException();
            return id;
          }
          String filePath = task.url;
          if (task.url.startsWith('file://')) {
            filePath = Uri.parse(task.url).toFilePath();
          } else if (filePath.startsWith('http://') ||
              filePath.startsWith('https://')) {
            final cached = await TorrentResumeStore.getTorrentFile(task.url);
            if (cached != null && await cached.exists()) {
              filePath = cached.path;
            }
          }
          final id = TorrentService.addTorrentFile(
            filePath,
            saveDir,
            sourceKey: task.url,
            resumeData: resumeBytes,
          );
          if (id < 0) throw const TorrentAddRejectedException();
          return id;
        },
        onRetry: (error, attempt, delay) {
          debugPrint(
            '[DMX] Torrent add rejected for ${task.id}, retrying in ${delay.inMilliseconds}ms',
          );
        },
      );
      providerTorrentIds[task.id] = torrentId;
      final tIdx = providerTasks.indexWhere((t) => t.id == task.id);
      if (tIdx != -1) {
        providerTasks[tIdx] =
            providerTasks[tIdx].copyWith(torrentId: torrentId);
      }
      TorrentService.resumeTorrent(torrentId);

      if (task.torrentFiles != null && task.torrentFiles!.isNotEmpty) {
        final fileCount = TorrentService.getFileCount(torrentId);
        if (fileCount == task.torrentFiles!.length) {
          final priorities = task.torrentFiles!.map((f) {
            final selected = isTorrentFileSelected(f);
            if (!selected) return 0;
            return f['priority'] as int? ?? 4;
          }).toList();
          TorrentService.setFilePriorities(torrentId, priorities);
        } else {
          debugPrint(
            'Skipping file priorities for ${task.id}: stored file count '
            '(${task.torrentFiles!.length}) does not match torrent ($fileCount).',
          );
        }
      }
    } catch (e, st) {
      // BUG9: a swallowed seeding restart used to be completely silent —
      // log it at severe and surface a one-line status on the task.
      LoggingService.logger('DownloadTorrentMixin')
          .severe('Failed to restart seeding for task ${task.id}', e, st);
      debugPrint('Failed to restart seeding for task ${task.id}: $e');
      try {
        final tIdx = providerTasks.indexWhere((t) => t.id == task.id);
        if (tIdx != -1) {
          final marked = providerTasks[tIdx]
              .copyWith(statusMessage: 'Seeding resume failed');
          providerTasks[tIdx] = marked;
          await providerDatabaseService.saveTask(marked);
          providerNotifyListeners();
        }
      } catch (inner) {
        debugPrint('[DMX] BUG9: failed to surface seeding error: $inner');
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Upload speed aggregates
  // ---------------------------------------------------------------------------
  double get currentUploadSpeed {
    return providerTasks
        .where(
          (task) =>
              task.status == DownloadStatus.completed &&
              task.isTorrent &&
              task.seedingEnabled,
        )
        .fold(0.0, (sum, task) => sum + task.speed);
  }

  String get currentUploadSpeedFormatted =>
      '${formatBytes(currentUploadSpeed)}/s';

  int get seedingTasksCount => providerTasks
      .where(
        (task) =>
            task.status == DownloadStatus.completed &&
            task.isTorrent &&
            task.seedingEnabled,
      )
      .length;

  // ---------------------------------------------------------------------------
  // Torrent stats queries — delegates to TorrentService / latest stats
  // ---------------------------------------------------------------------------

  /// Last swarm snapshot seen for a task, keyed by task id. The native status
  /// stream omits quiet torrents from some ticks and drops a torrent entirely
  /// once its handle goes away, so the last known counts are retained to keep
  /// the details screen from falling back to a bare `0`.
  static final Map<String, TorrentSwarmSnapshot> _lastSwarmByTask = {};

  /// Resolves the live swarm snapshot for [taskId], falling back to the last
  /// snapshot observed for that task when the torrent is no longer reachable in
  /// the current session.
  TorrentSwarmSnapshot getTorrentSwarm(String taskId) {
    final task = findTaskById(taskId);
    if (task == null) return TorrentSwarmSnapshot.empty;

    // A native binary that does not match the FFI bindings decodes the status
    // struct as unrelated memory, so its swarm counters are noise rather than
    // data. Report nothing instead of inventing peers.
    if (!TorrentService.bridgeCompatible) return TorrentSwarmSnapshot.empty;

    final torrentId =
        TorrentIdResolver.resolve(task, providerMap: providerTorrentIds);
    final stat =
        torrentId != null ? providerLatestTorrentStats[torrentId] : null;
    if (stat != null) {
      final complete = stat.numComplete;
      final incomplete = stat.numIncomplete;
      final snapshot = TorrentSwarmSnapshot(
        connectedSeeds: stat.numSeeds < 0 ? 0 : stat.numSeeds,
        connectedPeers: stat.numPeers < 0 ? 0 : stat.numPeers,
        // numComplete / numIncomplete are tracker-scrape swarm totals; they stay
        // null (or negative) until a scrape lands, which is a different thing
        // from a swarm that really holds zero peers.
        swarmSeeds: (complete == null || complete < 0) ? null : complete,
        swarmPeers: (incomplete == null || incomplete < 0) ? null : incomplete,
        availability:
            stat.distributedCopies.isFinite && stat.distributedCopies > 0
                ? stat.distributedCopies
                : 0.0,
      );
      if (!snapshot.isEmpty) {
        _lastSwarmByTask[taskId] = snapshot;
        return snapshot;
      }
      // An all-zero live tick carries less information than the last real one,
      // so a single quiet tick during startup or teardown does not blank the UI.
      return _lastSwarmByTask[taskId] ?? snapshot;
    }
    return _lastSwarmByTask[taskId] ?? TorrentSwarmSnapshot.empty;
  }

  int getTorrentSeeds(String taskId) => getTorrentSwarm(taskId).connectedSeeds;

  int getTorrentPeers(String taskId) => getTorrentSwarm(taskId).connectedPeers;

  /// Drops the retained swarm snapshot for [taskId]. Called when a task is
  /// deleted so the cache cannot outlive the task it describes.
  void forgetTorrentSwarm(String taskId) => _lastSwarmByTask.remove(taskId);

  double getTorrentUploadSpeed(String taskId) {
    final task = findTaskById(taskId);
    if (task == null) {
      return 0.0;
    }
    if (task.status == DownloadStatus.completed && !task.seedingEnabled) {
      return 0.0;
    }
    final torrentId =
        TorrentIdResolver.resolve(task, providerMap: providerTorrentIds);
    if (torrentId != null) {
      final stat = providerLatestTorrentStats[torrentId];
      if (stat != null) {
        return stat.uploadRate.toDouble();
      }
    }
    return 0.0;
  }

  String getSeedingSummary(String taskId) {
    final task = findTaskById(taskId);
    if (task == null) return '';
    final torrentId =
        TorrentIdResolver.resolve(task, providerMap: providerTorrentIds);
    final stat =
        torrentId != null ? providerLatestTorrentStats[torrentId] : null;
    final totalUploaded = stat?.totalPayloadUpload ?? task.uploadedBytes;
    final totalDownloaded = stat?.totalPayloadDownload ?? task.downloadedBytes;
    final ratio = totalDownloaded > 0 ? (totalUploaded / totalDownloaded) : 0.0;
    final seedingDuration = task.completedAt != null
        ? DateTime.now().difference(task.completedAt!)
        : Duration.zero;
    final minutes = seedingDuration.inMinutes;
    final hours = seedingDuration.inHours;
    final timeStr = hours > 0
        ? '${hours}h ${seedingDuration.inMinutes.remainder(60)}m'
        : '${minutes}m';
    return 'Ratio ${ratio.toStringAsFixed(2)} • $timeStr seeded';
  }

  // ---------------------------------------------------------------------------
  // Torrent file progress — native getFileProgress provides exact per-file bytes
  // ---------------------------------------------------------------------------
  // FIX(8): Mark completed files with true progress (not estimated)
  // FIX(8): Mark completed files with true progress (not estimated)
  List<Map<String, dynamic>> markTorrentFilesCompleted(
    List<Map<String, dynamic>> files,
  ) {
    return files.map((f) {
      final copy = Map<String, dynamic>.from(f);
      if (isTorrentFileSelected(copy)) {
        copy['downloadedBytes'] = (copy['length'] as num?)?.toInt() ?? 0;
        copy['progress'] = 1.0;
        copy['isComplete'] = true;
        copy['progressEstimated'] = false;
      } else {
        copy['downloadedBytes'] = 0;
        copy['progress'] = 0.0;
        copy['isComplete'] = false;
        copy['progressEstimated'] = false;
      }

      copy['speed'] = 0.0;
      return copy;
    }).toList();
  }

  // ---------------------------------------------------------------------------
  // Upload limit management
  // ---------------------------------------------------------------------------

  Future<List<int>> getTorrentFileActualBytes(String taskId) async {
    final task = findTaskById(taskId);
    if (task == null || task.torrentFiles == null) return [];

    final torrentId = providerTorrentIds[taskId];
    if (torrentId == null) {
      return task.torrentFiles!
          .map((f) => (f['downloadedBytes'] as int?) ?? 0)
          .toList();
    }

    try {
      final files = TorrentService.getFiles(torrentId);
      return files.map((f) => f.downloadedBytes).toList();
    } catch (e, st) {
      Logger(
        'download_torrent_mixin',
      ).warning('[download_torrent_mixin] operation failed', e, st);
      return task.torrentFiles!
          .map((f) => (f['downloadedBytes'] as int?) ?? 0)
          .toList();
    }
  }

  void updateActualTorrentUploadLimit() {
    if (!TorrentService.isSupported || !TorrentService.isInitialized) return;

    if (providerTorrentIds.isEmpty) {
      return;
    }

    bool anySeedingEnabled = false;
    for (final taskId in List<String>.from(providerTorrentIds.keys)) {
      final task = findTaskById(taskId);
      if (task != null && task.seedingEnabled) {
        anySeedingEnabled = true;
        break;
      }
    }

    if (anySeedingEnabled) {
      int totalTaskLimitsBytes = 0;
      bool hasSpecificTaskLimit = false;
      for (final taskId in List<String>.from(providerTorrentIds.keys)) {
        final task = findTaskById(taskId);
        if (task != null && task.seedingEnabled && task.seedingLimited) {
          final taskLimitBytes = task.seedingLimitKbps * 1024;
          if (taskLimitBytes > 0) {
            totalTaskLimitsBytes += taskLimitBytes;
            hasSpecificTaskLimit = true;
          }
        }
      }

      final globalLimitBytes =
          providerSettingsProvider.globalTorrentSeedingLimited
              ? providerSettingsProvider.globalTorrentSeedingLimitKbps * 1024
              : 0;

      // FIX: [Audit] Sum per-task limits rather than taking minimum to avoid throttling all torrents
      if (hasSpecificTaskLimit) {
        final effectiveLimit =
            (globalLimitBytes > 0 && totalTaskLimitsBytes > globalLimitBytes)
                ? globalLimitBytes
                : totalTaskLimitsBytes;
        TorrentService.setUploadLimit(effectiveLimit);
      } else if (globalLimitBytes > 0) {
        TorrentService.setUploadLimit(globalLimitBytes);
      } else {
        TorrentService.setUploadLimit(0); // Unlimited
      }
    } else {
      // BUGFIX: 0 means UNLIMITED in libtorrent, not "off". When no seeding is
      // enabled, cap uploads to ~1 KiB/s so a lingering/seed-disabled handle
      // cannot be treated as an unlimited seeder.
      TorrentService.setUploadLimit(1024);
    }
  }

  final Map<String, DateTime> _lastSeedingCheck = {};

  /// Updates the in-memory `speed` field on all seeding tasks from live
  /// torrent stats. Returns `true` if any task was modified.
  bool updateSeedingSpeeds() {
    var changed = false;
    final now = DateTime.now();
    for (var i = 0; i < providerTasks.length; i++) {
      final task = providerTasks[i];
      if (task.status == DownloadStatus.completed &&
          task.isTorrent &&
          task.seedingEnabled) {
        double speed = 0.0;
        final torrentId = providerTorrentIds[task.id];
        if (torrentId != null) {
          final torrent = providerLatestTorrentStats[torrentId];
          if (torrent != null) {
            speed = torrent.uploadRate.toDouble();
          }
        }
        providerTasks[i] = task.copyWith(speed: speed);
        updateProgressTask(providerTasks[i]);
        changed = true;

        final lastCheck = _lastSeedingCheck[task.id];
        if (lastCheck == null || now.difference(lastCheck).inSeconds >= 30) {
          _lastSeedingCheck[task.id] = now;
          if (task.seedingEnabled && task.completedAt != null) {
            final maxMinutes = TorrentService.maxSeedingTimeMinutes;
            bool shouldStopSeeding = false;

            if (maxMinutes > 0) {
              final seedingDuration = now.difference(
                task.completedAt!,
              );
              if (seedingDuration.inMinutes >= maxMinutes) {
                shouldStopSeeding = true;
              }
            }

            if (shouldStopSeeding) {
              unawaited(updateTaskSeeding(task.id, enabled: false));
              filteredTasksDirty = true;
              changed = true;
            }
          }
        }
      } else if (task.speed > 0 && task.status == DownloadStatus.completed) {
        providerTasks[i] = task.copyWith(speed: 0);
        updateProgressTask(providerTasks[i]);
        changed = true;
      }
    }
    return changed;
  }

  // ---------------------------------------------------------------------------
  // Helpers (private to mixin)
  // ---------------------------------------------------------------------------

  Future<void> updateTaskSeeding(
    String taskId, {
    bool? enabled,
    bool? limited,
    int? limitKbps,
  }) async {
    final index = providerTasks.indexWhere((t) => t.id == taskId);
    if (index == -1) return;

    final oldTask = providerTasks[index];
    final newEnabled = enabled ?? oldTask.seedingEnabled;

    providerTasks[index] = oldTask.copyWith(
      seedingEnabled: newEnabled,
      seedingLimited: limited,
      seedingLimitKbps: limitKbps,
      speed: newEnabled ? oldTask.speed : 0,
    );
    filteredTasksDirty = true;
    await providerDatabaseService.saveTask(providerTasks[index]);

    if (oldTask.isTorrent) {
      final torrentId =
          TorrentIdResolver.resolve(oldTask, providerMap: providerTorrentIds);
      if (newEnabled) {
        if (torrentId != null) {
          TorrentService.resumeTorrent(torrentId);
        } else {
          unawaited(startSeedingTorrent(providerTasks[index]));
        }
      } else {
        // Only pause the torrent session if the task has already
        // finished downloading (status == completed). Do NOT remove
        // handle or evict ID so user can resume seeding anytime.
        if (torrentId != null && oldTask.status == DownloadStatus.completed) {
          await TorrentService.pauseTorrent(torrentId);
        }
        // Snap downloadedBytes to fileSize so the Completed tab shows 100%.
        final updatedIdx = providerTasks.indexWhere((t) => t.id == taskId);
        if (updatedIdx != -1) {
          final t = providerTasks[updatedIdx];
          if (t.status == DownloadStatus.completed &&
              t.fileSize > 0 &&
              t.downloadedBytes < t.fileSize) {
            providerTasks[updatedIdx] = t.copyWith(
              downloadedBytes: t.fileSize,
              clearChunkDetails: true,
            );
            await providerDatabaseService.saveTask(providerTasks[updatedIdx]);
          }
        }
      }
    }

    updateActualTorrentUploadLimit();
    providerNotifyListeners();
    providerStartWidgetTimer();
  }

  Future<void> updateTorrentTaskFiles(
    String taskId,
    List<Map<String, dynamic>> files,
  ) async {
    final index = providerTasks.indexWhere((t) => t.id == taskId);
    if (index == -1) return;

    final task = providerTasks[index];

    // Calculate new total size and downloaded bytes of selected files
    final selectedSize = files
        .where((f) => isTorrentFileSelected(f))
        .fold(0, (sum, f) => sum + ((f['length'] as num?)?.toInt() ?? 0));
    final selectedDownloaded = files
        .where((f) => isTorrentFileSelected(f))
        .fold(0,
            (sum, f) => sum + ((f['downloadedBytes'] as num?)?.toInt() ?? 0));

    String updatedCategory = task.category;
    if (task.category == 'Other' || task.category.isEmpty) {
      final selectedFiles =
          files.where((f) => isTorrentFileSelected(f)).toList();
      final sample = selectedFiles.isNotEmpty
          ? selectedFiles.first
          : (files.isNotEmpty ? files.first : null);
      if (sample != null) {
        final fileName = (sample['name'] as String? ?? '').replaceAll('+', ' ');
        final cat = categoryFromFileName(fileName);
        if (cat != 'Other') {
          updatedCategory = cat;
        }
      }
    }

    // FIX-02: Stamp files with lastFileSyncMs timestamp for DB/UI sync tracking
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final stampedFiles =
        files.map((f) => {...f, 'lastFileSyncMs': timestamp}).toList();

    var newStatus = task.status;
    if (task.status == DownloadStatus.completed &&
        selectedDownloaded < selectedSize) {
      newStatus = DownloadStatus.paused;
    }

    final updated = task.copyWith(
      status: newStatus,
      torrentFiles: stampedFiles,
      fileSize: selectedSize > 0 ? selectedSize : task.fileSize,
      downloadedBytes: selectedDownloaded,
      category: updatedCategory,
    );

    providerTasks[index] = updated;
    filteredTasksDirty = true;
    await providerDatabaseService.saveTask(updated);

    // Propagate priority changes to the live torrent engine safely.
    final torrentId = providerTorrentIds[taskId];
    if (torrentId != null) {
      try {
        final nativeFiles = TorrentService.getFiles(torrentId);
        if (nativeFiles.length == files.length) {
          final priorities = files.map((f) {
            final selected = isTorrentFileSelected(f);
            if (!selected) return 0;
            return f['priority'] as int? ?? 4;
          }).toList();
          TorrentService.setFilePriorities(torrentId, priorities);
        }
      } catch (e) {
        debugPrint('[DownloadTorrentMixin] Failed to set file priorities: $e');
      }
    }

    providerNotifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Ratio-Based Auto-Stop & Queue Enforcement
  // ---------------------------------------------------------------------------
  void checkTorrentRatioLimits() {
    final settings = providerSettingsProvider;
    final policy = SeedingPolicy(
      maxRatio: settings.shareRatioLimit,
      maxSeedTime: Duration(minutes: settings.maxSeedingTimeMinutes),
      seedOnlyWhenCharging: settings.seedOnlyWhenCharging,
      seedOnlyOnWifi: settings.seedOnlyOnWifi,
    );

    for (final task in providerTasks) {
      if (!task.isTorrent || !task.seedingEnabled) continue;
      if (task.status != DownloadStatus.completed) continue;

      final torrentId = providerTorrentIds[task.id];
      if (torrentId == null) continue;

      final stats = providerLatestTorrentStats[torrentId];
      if (stats == null) continue;

      final seedDuration = task.completedAt != null
          ? DateTime.now().difference(task.completedAt!)
          : Duration.zero;

      final downloadedBytes = stats.totalPayloadDownload > 0
          ? stats.totalPayloadDownload
          : (task.downloadedBytes > 0 ? task.downloadedBytes : 1);
      final currentRatio = stats.totalPayloadUpload / downloadedBytes;

      final stop = policy.shouldStopSeeding(
            currentRatio: currentRatio,
            seedDuration: seedDuration,
            uploadedBytes: stats.totalPayloadUpload,
            isCharging: providerIsCharging,
            isOnWifi: providerIsOnWifi,
          ) ||
          TorrentService.shouldStopSeeding(
            progress: stats.progress,
            uploadedBytes: stats.totalPayloadUpload,
            downloadedBytes: downloadedBytes,
            shareRatioLimit: settings.shareRatioLimit,
            maxSeedingMinutes: settings.maxSeedingTimeMinutes,
            completedAt: task.completedAt,
          );

      if (stats.totalPayloadUpload >= 0 &&
          stats.totalPayloadUpload != task.uploadedBytes) {
        final idx = providerTasks.indexWhere((t) => t.id == task.id);
        if (idx != -1) {
          providerTasks[idx] = providerTasks[idx]
              .copyWith(uploadedBytes: stats.totalPayloadUpload);
        }
      }

      if (stop) {
        debugPrint(
          '[DownloadTorrentMixin] Task ${task.id} stopping seeding based on policy limits',
        );
        updateTaskSeeding(task.id, enabled: false);
      }
    }
  }

  void enforceTorrentQueue() {
    final settings = providerSettingsProvider;
    if (!settings.queueTorrents) return;

    final activeTorrents = providerTasks
        .where(
          (t) =>
              t.isTorrent &&
              (t.status == DownloadStatus.downloading ||
                  (t.status == DownloadStatus.completed && t.seedingEnabled)),
        )
        .toList();

    final activeDownloads = activeTorrents
        .where((t) => t.status == DownloadStatus.downloading)
        .length;
    final activeSeeds = activeTorrents
        .where((t) => t.status == DownloadStatus.completed && t.seedingEnabled)
        .length;

    if (activeDownloads > settings.maxActiveDownloads) {
      final toPause = activeTorrents
          .where((t) => t.status == DownloadStatus.downloading)
          .skip(settings.maxActiveDownloads);
      var pausedAny = false;
      for (final task in toPause) {
        final id = providerTorrentIds[task.id];
        if (id != null) {
          TorrentService.pauseTorrent(id);
          // Keep the DownloadTask model in sync with the engine: a queue-cap
          // pause must transition the task to paused, otherwise the UI keeps
          // showing "downloading" while nothing is transferring and a future
          // resume/pump has no consistent state to act on.
          final idx = providerTasks.indexWhere((t) => t.id == task.id);
          if (idx != -1) {
            providerTasks[idx] = providerTasks[idx].copyWith(
              status: DownloadStatus.paused,
              speed: 0,
              clearEta: true,
            );
            pausedAny = true;
            unawaited(
              providerDatabaseService
                  .saveTask(providerTasks[idx])
                  .catchError((_) {}),
            );
          }
        }
      }
      if (pausedAny) {
        filteredTasksDirty = true;
        providerNotifyListeners();
      }
    }

    if (activeSeeds > settings.maxActiveSeeds) {
      final toStopSeed = activeTorrents
          .where(
            (t) => t.status == DownloadStatus.completed && t.seedingEnabled,
          )
          .skip(settings.maxActiveSeeds);
      for (final task in toStopSeed) {
        updateTaskSeeding(task.id, enabled: false);
      }
    }

    // Enforce global maxActiveTorrents cap across both downloading & seeding
    // torrents (trimming excess seeds first, then excess downloads).
    final remainingActive = providerTasks
        .where(
          (t) =>
              t.isTorrent &&
              (t.status == DownloadStatus.downloading ||
                  (t.status == DownloadStatus.completed && t.seedingEnabled)),
        )
        .toList();
    var overflow = remainingActive.length - settings.maxActiveTorrents;
    if (overflow > 0) {
      final excessSeeds = remainingActive
          .where(
            (t) => t.status == DownloadStatus.completed && t.seedingEnabled,
          )
          .toList()
          .reversed;
      for (final task in excessSeeds) {
        if (overflow <= 0) break;
        updateTaskSeeding(task.id, enabled: false);
        overflow--;
      }
    }
    if (overflow > 0) {
      final excessDownloads = remainingActive
          .where((t) => t.status == DownloadStatus.downloading)
          .toList()
          .reversed;
      var pausedOverflow = false;
      for (final task in excessDownloads) {
        if (overflow <= 0) break;
        final id = providerTorrentIds[task.id];
        if (id != null) {
          TorrentService.pauseTorrent(id);
          final idx = providerTasks.indexWhere((t) => t.id == task.id);
          if (idx != -1) {
            final paused = providerTasks[idx].copyWith(
              status: DownloadStatus.paused,
              speed: 0,
              pausedByUser: false,
            );
            providerTasks[idx] = paused;
            unawaited(providerDatabaseService.saveTask(paused));
            pausedOverflow = true;
          }
          overflow--;
        }
      }
      if (pausedOverflow) {
        filteredTasksDirty = true;
        providerNotifyListeners();
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Advanced Torrent Controls: Web Seeds, Proxy, SSL
  // ---------------------------------------------------------------------------

  void addWebSeed(String url, int torrentId) {
    TorrentService.addWebSeed(torrentId, url);
    providerNotifyListeners();
  }

  void removeWebSeed(String url, int torrentId) {
    TorrentService.removeWebSeed(torrentId, url);
    providerNotifyListeners();
  }

  List<String> getWebSeeds(int torrentId) {
    return TorrentService.getWebSeeds(torrentId);
  }

  Future<void> applyProxySettings({
    required String host,
    required int port,
    required ProxyType type,
    String? username,
    String? password,
  }) async {
    await providerSettingsProvider.setProxySettings(
      host: host,
      port: port,
      type: type,
      username: username,
      password: password,
    );
    await TorrentService.setProxy(
      host: host,
      port: port,
      type: type,
      username: username,
      password: password,
    );
    TorrentService.reconfigureSession();
    providerNotifyListeners();
  }

  Future<void> applySslSettings({
    required String certPath,
    required String privateKeyPath,
    String? dhParamsPath,
  }) async {
    await providerSettingsProvider.setSslSettings(
      certPath: certPath,
      privateKeyPath: privateKeyPath,
      dhParamsPath: dhParamsPath,
    );
    await TorrentService.setSslCertificate(
      certPath: certPath,
      privateKeyPath: privateKeyPath,
      dhParamsPath: dhParamsPath,
    );
    TorrentService.reconfigureSession();
    providerNotifyListeners();
  }
}
