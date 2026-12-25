import 'dart:async';
import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dmx/shared/mixins/pausable_loop_animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/app_theme.dart';
import '../../../core/domain/download_data_status.dart';
import '../../../core/domain/torrent_models.dart';
import '../../../core/services/device_tier.dart';
import '../../../core/services/download_engine.dart';
import '../../../core/services/performance_monitor.dart';
import '../../../core/services/power_monitor.dart';
import '../../../core/services/protocol_cache.dart';
import '../../../core/services/undo_service.dart';
import '../../../core/services/youtube_service.dart';
import '../../../core/utils/file_opener.dart';
import '../../../core/utils/file_utils.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/intl_formatters.dart';
import '../../../core/utils/localization.dart';
import '../../../core/utils/responsive.dart';
import '../../../core/utils/torrent_id_resolver.dart';
import '../../../shared/accessibility/xdm_semantics.dart';
import '../../../shared/design/dmx_design.dart';
import '../../../shared/design/dmx_semantics.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/dmx_bottom_sheet.dart';
import '../../../shared/widgets/themed_snackbar.dart';
import '../../details/screens/details_screen.dart';
import '../../downloads/models/download_task.dart';
import '../../downloads/provider/download_provider.dart';
import '../../settings/provider/settings_provider.dart';
import 'channel_progress_painter.dart';
import 'download_completion_sweep.dart';
import 'filter_chips_bar.dart';
import 'torrent_piece_map_strip.dart';

/// Quantized value-object equality gate for [DownloadCard].
///
/// Compares ONLY display-relevant fields with quantized thresholds so
/// sub-threshold ticks (`<= 0.5%` progress, `<= 1 KB/s` speed, `< 64 KB`
/// downloaded bytes) or ticks on unrelated tasks never rebuild the card subtree.
@immutable
class DownloadCardSnapshot {
  final DownloadTask task;
  final String id;
  final DownloadStatus status;
  final int progressBucket;
  final int speedBucket;
  final String? errorMessage;
  final String? statusMessage;
  final int fileSize;
  final int downloadedBucket;
  final String fileName;
  final String category;
  final bool isTorrent;
  final bool seedingEnabled;
  final bool isSelected;
  final bool isSelectionMode;

  const DownloadCardSnapshot._({
    required this.task,
    required this.id,
    required this.status,
    required this.progressBucket,
    required this.speedBucket,
    required this.errorMessage,
    required this.statusMessage,
    required this.fileSize,
    required this.downloadedBucket,
    required this.fileName,
    required this.category,
    required this.isTorrent,
    required this.seedingEnabled,
    required this.isSelected,
    required this.isSelectionMode,
  });

  factory DownloadCardSnapshot.fromTask(
    DownloadTask task, {
    required bool isSelected,
    required bool isSelectionMode,
  }) {
    final effectiveProgress =
        (task.isTorrent ? task.torrentOverallPercent : task.progress)
            .clamp(0.0, 1.0);
    return DownloadCardSnapshot._(
      task: task,
      id: task.id,
      status: task.status,
      progressBucket: (effectiveProgress * 200).floor(),
      speedBucket: (task.speed / 1024.0).floor(),
      errorMessage: task.errorMessage,
      statusMessage: task.statusMessage,
      fileSize: task.fileSize,
      downloadedBucket: task.downloadedBytes ~/ 65536,
      fileName: task.fileName,
      category: task.category,
      isTorrent: task.isTorrent,
      seedingEnabled: task.seedingEnabled,
      isSelected: isSelected,
      isSelectionMode: isSelectionMode,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DownloadCardSnapshot &&
        other.id == id &&
        other.status == status &&
        other.progressBucket == progressBucket &&
        other.speedBucket == speedBucket &&
        other.errorMessage == errorMessage &&
        other.statusMessage == statusMessage &&
        other.fileSize == fileSize &&
        other.downloadedBucket == downloadedBucket &&
        other.fileName == fileName &&
        other.category == category &&
        other.isTorrent == isTorrent &&
        other.seedingEnabled == seedingEnabled &&
        other.isSelected == isSelected &&
        other.isSelectionMode == isSelectionMode;
  }

  @override
  int get hashCode => Object.hash(
        id,
        status,
        progressBucket,
        speedBucket,
        errorMessage,
        statusMessage,
        fileSize,
        downloadedBucket,
        fileName,
        category,
        isTorrent,
        seedingEnabled,
        isSelected,
        isSelectionMode,
      );
}

/// Adaptive download card. Detects the download kind and renders a
/// purpose-built variant:
///   • Torrent / magnet  -> _TorrentCard  (seeds/peers, per-file %, seeding)
///   • Media / playlist  -> _MediaCard    (quality badge, audio track, merge)
///   • Single file       -> _FileCard     (chunked multi-thread progress)
///
/// Every variant exposes the same telemetry strip:
///   DOWNLOADED / TOTAL SIZE / ELAPSED / TIME REMAINING / SPEED
/// plus a chunked progress bar and the total percentage readout.
class DownloadCard extends StatefulWidget {
  final DownloadTask task;
  final bool compact;
  final bool showDragHandle;
  final int? index;

  @visibleForTesting
  final VoidCallback? onBuildForTesting;

  const DownloadCard({
    super.key,
    required this.task,
    this.compact = false,
    this.showDragHandle = false,
    this.index,
    this.onBuildForTesting,
  });

  @override
  State<DownloadCard> createState() => _DownloadCardState();
}

class _DownloadCardState extends State<DownloadCard>
    with AutomaticKeepAliveClientMixin, HapticHelper {
  @override
  bool get wantKeepAlive {
    // FIX H-1: Only keep cards alive while they have live data to preserve.
    // Completed, failed, and paused tasks can remount cheaply on scroll.
    // Keeping ALL cards alive causes massive memory waste with large download lists.
    final status = widget.task.status;
    return status == DownloadStatus.downloading ||
        status == DownloadStatus.merging;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // Performance Optimization: Granular quantized select scoped strictly to
    // this specific task ID so ticks on other downloads or sub-threshold
    // deltas (<= 0.5% progress, <= 1 KB/s speed, < 64 KB bytes) never rebuild.
    final snapshot = context.select<DownloadProvider, DownloadCardSnapshot>(
      (p) {
        final live = p.findTaskById(widget.task.id) ?? widget.task;
        return DownloadCardSnapshot.fromTask(
          live,
          isSelected: p.selectedTaskIds.contains(live.id),
          isSelectionMode: p.isSelectionMode,
        );
      },
    );
    widget.onBuildForTesting?.call();
    final task = snapshot.task;
    final compact = widget.compact;
    final isSelectionMode = snapshot.isSelectionMode;
    final isSelected = snapshot.isSelected;
    final provider = context.read<DownloadProvider>();

    final statusLabel = L10n.translateStatusName(context, task.status);
    final effectiveProgress =
        task.isTorrent ? task.torrentOverallPercent : task.progress;
    // Quantize to 5% steps so TalkBack/VoiceOver is not flooded per tick.
    final semanticPercent =
        ((effectiveProgress * 100).clamp(0, 100) / 5).round() * 5;
    final semanticLabel = '${task.fileName}, status: $statusLabel, '
        '$semanticPercent% downloaded, '
        '${task.speedFormatted}';

    final isDarkSwipe = Theme.of(context).brightness == Brightness.dark;
    final swipeGreen =
        isDarkSwipe ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final swipeRed = isDarkSwipe ? AppTheme.neonRed : AppTheme.lightNeonRed;

    final Widget cardWidget = Semantics(
      label: semanticLabel,
      selected: isSelected,
      child: task.isTorrent
            ? _TorrentCard(
                task: task,
                compact: compact,
                isSelected: isSelected,
                isSelectionMode: isSelectionMode,
              )
            : (task.youtubeQualityPreset != null || task.mergedAudioUrl != null)
                ? _MediaCard(
                    task: task,
                    compact: compact,
                    isSelected: isSelected,
                    isSelectionMode: isSelectionMode,
                  )
                : _FileCard(
                    task: task,
                    compact: compact,
                    isSelected: isSelected,
                    isSelectionMode: isSelectionMode,
                  ),
    );

    bool? pendingDeleteFiles;

    final Widget interactiveCard = isSelectionMode
        ? cardWidget
        : Dismissible(
            key: ValueKey('dismiss_${task.id}'),
            direction: DismissDirection.horizontal,
            background: Container(
              alignment: AlignmentDirectional.centerStart,
              padding: const EdgeInsetsDirectional.only(start: 20),
              decoration: BoxDecoration(
                color: swipeGreen.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(DmxTokens.radiusLg),
              ),
              child: Icon(
                task.status == DownloadStatus.paused
                    ? Icons.play_arrow_rounded
                    : (task.status == DownloadStatus.failed
                        ? Icons.refresh_rounded
                        : Icons.folder_open_rounded),
                color: swipeGreen,
              ),
            ),
            secondaryBackground: Container(
              alignment: AlignmentDirectional.centerEnd,
              padding: const EdgeInsetsDirectional.only(end: 20),
              decoration: BoxDecoration(
                color: swipeRed.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(DmxTokens.radiusLg),
              ),
              child: Icon(Icons.delete_outline_rounded, color: swipeRed),
            ),
            confirmDismiss: (direction) async {
              runHaptic(context.read<SettingsProvider>());
              if (direction == DismissDirection.startToEnd) {
                if (task.status == DownloadStatus.paused) {
                  provider.resumeTask(task.id);
                } else if (task.status == DownloadStatus.failed) {
                  provider.retryTask(task.id);
                } else if (task.status == DownloadStatus.completed) {
                  openFile(context, task.localFilePath,
                      context.read<SettingsProvider>());
                }
                return false;
              } else {
                // Completed downloads → confirm immediately and commit-then-undo
                // in onDismissed so the Dismissible leaves the tree cleanly and
                // deletes are never lost if the app closes within the undo window.
                if (task.status == DownloadStatus.completed) {
                  return true;
                }

                // Active / paused / queued / merging / failed → ask the user,
                // because a partial file may be on disk.
                final settings = context.read<SettingsProvider>();
                final deleteFiles = await showDeleteConfirmationDialog(
                  context,
                  task,
                  settings,
                );

                // User cancelled → snap the card back.
                if (deleteFiles == null) return false;

                // User confirmed → record selection and let onDismissed execute deletion
                pendingDeleteFiles = deleteFiles;
                return true;
              }
            },
            onDismissed: (direction) {
              if (direction != DismissDirection.endToStart) return;
              if (task.status == DownloadStatus.completed) {
                final taskCopy = task;
                final isDarkMode = context.read<SettingsProvider>().isDarkMode;
                unawaited(provider.deleteTask(taskCopy.id, deleteFiles: false));
                unawaited(
                  UndoService.instance.execute(
                    context: context,
                    message: '${taskCopy.fileName} deleted',
                    isDarkMode: isDarkMode,
                    alreadyCommitted: true,
                    action: () async {},
                    undo: () async {
                      await provider.restoreTask(taskCopy);
                    },
                  ),
                );
              } else {
                provider.deleteTask(
                  task.id,
                  deleteFiles: pendingDeleteFiles ?? false,
                );
              }
            },
            child: cardWidget,
          );

    final Widget wrappedCard = Hero(
      tag: 'download_card_${task.id}',
      createRectTween: (begin, end) => RectTween(begin: begin, end: end),
      child: interactiveCard,
    );

    final Widget sizedCard = wrappedCard;

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: semanticLabel,
      hint: L10n.of(context, 'double_tap_details_hint'),
      child: sizedCard,
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Shared helpers
// ────────────────────────────────────────────────────────────────────────────

Color _statusColor(DownloadStatus status, bool isDark) {
  return DmxSemantics.statusColorForDark(status, isDark);
}

Color getEffectiveCardAccent(
  DownloadTask task,
  DownloadProvider provider,
  bool isDark, {
  Color? filterColor,
}) {
  if (filterColor != null) return filterColor;
  final hasCategoryFilter = provider.categoryFilters.isNotEmpty;
  final hasStatusFilter = provider.statusFilter != 'All';
  if (hasCategoryFilter || hasStatusFilter) {
    return getActiveFilterColor(provider, isDark);
  }
  return _statusColor(task.status, isDark);
}

IconData _categoryIcon(String category) {
  // FIX(H-20): Normalize empty category to "Auto" for consistent display.
  final c = category.isEmpty ? 'Auto' : category;
  return switch (c) {
    'Video' => Icons.movie_outlined,
    'Audio' => Icons.audiotrack_outlined,
    'Document' => Icons.description_outlined,
    'Archive' => Icons.folder_zip_outlined,
    'APK' => Icons.android_outlined,
    'Auto' => Icons.auto_awesome_outlined,
    _ => Icons.insert_drive_file_outlined,
  };
}

bool _isSeeding(DownloadTask task) =>
    task.status == DownloadStatus.completed &&
    task.isTorrent &&
    task.seedingEnabled;

// ────────────────────────────────────────────────────────────────────────────
// Card shell — status accent rail + tinted panel
// ────────────────────────────────────────────────────────────────────────────

class _CardShell extends StatelessWidget {
  final Widget child;
  final Color? accent;
  final bool isDark;
  final bool isSelected;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const _CardShell({
    required this.child,
    this.accent,
    required this.isDark,
    this.isSelected = false,
    this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveAccent = accent ?? AppTheme.accent(isDark);
    return Semantics(
        container: true,
        selected: isSelected,
        label: L10n.of(context, 'details_title'),
        hint: 'Double tap to view details',
        child: AnimatedContainer(
          duration: AppTheme.motionFast,
          curve: AppTheme.motionCurve,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(17),
            border: isSelected
                ? Border.all(
                    color: effectiveAccent,
                    width: 1.6,
                  )
                : Border.all(color: Colors.transparent, width: 1.6),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: effectiveAccent.withValues(
                        alpha: isDark ? 0.22 : 0.14,
                      ),
                      blurRadius: 14,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          child: DmxCardShell(
            accent: effectiveAccent,
            radius: 16,
            showRail: true,
            onTap: onTap,
            onLongPress: onLongPress,
            child: isSelected
                ? DecoratedBox(
                    decoration: BoxDecoration(
                      color: effectiveAccent.withValues(
                        alpha: isDark ? 0.10 : 0.06,
                      ),
                    ),
                    child: child,
                  )
                : child,
          ),
        ),
      );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Status chip — pulses while downloading / seeding
// ────────────────────────────────────────────────────────────────────────────

// FIX P0-1: StatusChipPulseDriver — Replace Timer.periodic with efficient Ticker & stopAll
class StatusChipPulseDriver with WidgetsBindingObserver {
  StreamSubscription? _screenSub;

  StatusChipPulseDriver._internal() {
    WidgetsBinding.instance.addObserver(this);
    _screenSub = PowerMonitor.screenStateStream.listen((screenOn) {
      if (!screenOn) {
        _stop();
      } else if (_refCount > 0 && !DownloadEngine.isInBackground) {
        _start();
      }
    });
  }

  static final StatusChipPulseDriver instance =
      StatusChipPulseDriver._internal();
  factory StatusChipPulseDriver() => instance;

  static void stopAll() {
    instance._stop();
  }

  final ValueNotifier<double> value = ValueNotifier<double>(0.7);
  // FIX-3.7: Switch from Ticker to Timer.periodic(50ms) to reduce CPU overhead
  Timer? _timer;
  int _refCount = 0;
  int _visibleChips = 0;
  int get visibleChips => _visibleChips;
  double _current = 0.4;
  bool _increasing = true;

  void incrementVisibleChips() {
    _visibleChips++;
  }

  void decrementVisibleChips() {
    _visibleChips = (_visibleChips - 1).clamp(0, 999999);
    if (_visibleChips == 0) {
      _stop();
    }
  }

  void addRef() {
    _refCount++;
    if (_timer == null || !_timer!.isActive) {
      _start();
    }
  }

  void removeRef() {
    _refCount = (_refCount - 1).clamp(0, 999999);
    if (_refCount == 0) {
      _stop();
    }
  }

  void stop() {
    _stop();
  }

  void restartIfActive() {
    if (_refCount > 0 &&
        !PowerMonitor.screenOff &&
        !DownloadEngine.isInBackground &&
        !PerformanceMonitor.shouldReduceMotion) {
      _start();
    }
  }

  void _start() {
    if (PowerMonitor.screenOff ||
        PowerMonitor.isLowEndDevice ||
        PowerMonitor.batterySaverMode != BatterySaverMode.off ||
        DownloadEngine.isInBackground ||
        PerformanceMonitor.shouldReduceMotion ||
        _refCount <= 0) {
      return;
    }
    _stop();
    // 80ms cadence (~12.5 Hz) with proportional 0.048 step keeps the breathing
    // opacity transition visually smooth while cutting CPU timer wakeups ~38%.
    _timer = Timer.periodic(const Duration(milliseconds: 80), (_) {
      if (PowerMonitor.screenOff ||
          PowerMonitor.isLowEndDevice ||
          PowerMonitor.batterySaverMode != BatterySaverMode.off ||
          DownloadEngine.isInBackground ||
          PerformanceMonitor.shouldReduceMotion ||
          _refCount <= 0) {
        _stop();
        return;
      }
      if (_increasing) {
        _current += 0.048;
        if (_current >= 1.0) {
          _current = 1.0;
          _increasing = false;
        }
      } else {
        _current -= 0.048;
        if (_current <= 0.4) {
          _current = 0.4;
          _increasing = true;
        }
      }
      if ((value.value - _current).abs() > 0.01) {
        value.value = _current;
      }
    });
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _stop();
    } else if (state == AppLifecycleState.resumed && _refCount > 0) {
      if (!PowerMonitor.screenOff && !DownloadEngine.isInBackground) {
        _start();
      }
    }
  }

  void dispose() {
    _stop();
    _screenSub?.cancel();
    _screenSub = null;
    WidgetsBinding.instance.removeObserver(this);
  }
}

typedef _StatusChipPulseDriver = StatusChipPulseDriver;

class _StatusChip extends StatefulWidget {
  final DownloadTask task;
  final bool isDark;
  final String? overrideLabel;

  const _StatusChip({
    required this.task,
    required this.isDark,
    this.overrideLabel,
  });

  @override
  State<_StatusChip> createState() => _StatusChipState();
}

class _StatusChipState extends State<_StatusChip> {
  bool _hasActiveRef = false;

  bool _shouldPulse(DownloadTask task) {
    return task.status == DownloadStatus.downloading ||
        (task.status == DownloadStatus.completed &&
            task.isTorrent &&
            task.seedingEnabled);
  }

  Timer? _syncDebounce;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPausableLoop();
  }

  @override
  void didUpdateWidget(_StatusChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.task.status != widget.task.status ||
        oldWidget.task.seedingEnabled != widget.task.seedingEnabled) {
      _syncPausableLoop();
    }
  }

  void _syncPausableLoop() => _syncPulse();

  void _syncPulse() {
    // FIX-P1-03: Debounce pulse driver reference updates during rapid scrolling/updates
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(milliseconds: 100), () {
      if (!mounted) return;
      final provider = context.read<DownloadProvider>();
      final isTabVisible =
          provider.activeTabIndex == 0 || provider.activeTabIndex == 1;
      final needsPulse = _shouldPulse(widget.task) &&
          isTabVisible &&
          modernAnimationsAllowed(context);
      if (needsPulse && !_hasActiveRef) {
        _StatusChipPulseDriver().addRef();
        _hasActiveRef = true;
      } else if (!needsPulse && _hasActiveRef) {
        _StatusChipPulseDriver().removeRef();
        _hasActiveRef = false;
      }
    });
  }

  @override
  void dispose() {
    _syncDebounce?.cancel();
    if (_hasActiveRef) {
      _StatusChipPulseDriver().removeRef();
      _hasActiveRef = false;
    }
    super.dispose();
  }

  IconData get _icon {
    final task = widget.task;
    if (_isSeeding(task)) return Icons.cloud_upload;
    if (task.status == DownloadStatus.paused &&
        task.errorMessage != null &&
        task.errorMessage!.contains('WiFi')) {
      return Icons.wifi_off_rounded;
    }
    return switch (task.status) {
      DownloadStatus.queued => Icons.hourglass_empty,
      DownloadStatus.downloading => Icons.downloading,
      DownloadStatus.paused => Icons.pause_circle,
      DownloadStatus.completed => Icons.check_circle,
      DownloadStatus.failed => Icons.error,
      DownloadStatus.merging => Icons.merge_type_rounded, // FIX-B11
    };
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final isDark = widget.isDark;
    final overrideLabel = widget.overrideLabel;
    final provider = context.read<DownloadProvider>();

    final hasCategoryFilter =
        context.select((DownloadProvider p) => p.categoryFilters.isNotEmpty);
    final hasStatusFilter =
        context.select((DownloadProvider p) => p.statusFilter != 'All');
    final filterColor = (hasCategoryFilter || hasStatusFilter)
        ? getActiveFilterColor(provider, isDark)
        : null;

    final isWifiWaiting = task.status == DownloadStatus.paused &&
        task.errorMessage != null &&
        task.errorMessage!.contains('WiFi');

    Color color;
    String label;
    if (overrideLabel != null) {
      label = overrideLabel;
      color = isWifiWaiting
          ? (isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber)
          : getEffectiveCardAccent(task, provider, isDark,
              filterColor: filterColor);
    } else if (task.status == DownloadStatus.failed &&
        task.pauseReason == PauseReason.urlExpired) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Link expired — tap to refresh';
    } else if (task.status == DownloadStatus.failed) {
      color = getEffectiveCardAccent(task, provider, isDark,
          filterColor: filterColor);
      label = L10n.translateStatusName(context, task.status);
    } else if (task.status == DownloadStatus.completed) {
      color = getEffectiveCardAccent(task, provider, isDark,
          filterColor: filterColor);
      label = L10n.translateStatusName(context, task.status);
    } else if (task.cycleState == CycleState.verifying) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Re-verifying';
    } else if (task.cycleState == CycleState.resuming) {
      color = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
      label = 'Resuming…';
    } else if (task.cycleState == CycleState.allocating) {
      color = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
      label = 'Allocating disk space…';
    } else if (task.cycleState == CycleState.starting) {
      color = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
      label = 'Starting…';
    } else if (task.cycleState == CycleState.stalled) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Stalled';
    } else if (task.cycleState == CycleState.retrying) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Retrying…';
    } else if (task.cycleState == CycleState.updatingLinks) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Refreshing link…';
    } else if (task.cycleState == CycleState.fetchingMetadata) {
      color = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
      label = 'Fetching Metadata';
    } else if (task.pauseReason == PauseReason.diskFull) {
      color = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
      label = 'Paused — disk full';
    } else if (task.pauseReason == PauseReason.urlExpired) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Link expired — tap to refresh';
    } else {
      color = isWifiWaiting
          ? (isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber)
          : getEffectiveCardAccent(task, provider, isDark,
              filterColor: filterColor);
      label = isWifiWaiting
          ? L10n.of(context, 'waiting_wifi')
          : L10n.translateStatusName(context, task.status);
    }

    final isScheduled = task.status == DownloadStatus.paused &&
        task.scheduledAt != null &&
        task.scheduledAt!.isAfter(DateTime.now());

    final isPulseActive =
        _shouldPulse(task) && modernAnimationsAllowed(context);
    final isFetchingMeta = task.cycleState == CycleState.fetchingMetadata;

    Widget buildChipContainer(double pulseVal) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: isDark ? 0.12 : 0.09),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: color.withValues(alpha: (isDark ? 0.38 : 0.30) * pulseVal),
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isFetchingMeta || isPulseActive) ...[
              Container(
                width: 6,
                height: 6,
                margin: const EdgeInsetsDirectional.only(end: 5),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: pulseVal.clamp(0.45, 1.0)),
                  shape: BoxShape.circle,
                ),
              ),
            ] else ...[
              Icon(_icon, size: 12, color: color),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontFamily: AppTheme.fontDisplay,
                  fontSize: responsiveFontSize(context, 10.5),
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.15,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final Widget chipContent = isPulseActive
        ? ValueListenableBuilder<double>(
            valueListenable: _StatusChipPulseDriver().value,
            builder: (context, pulseVal, _) => buildChipContainer(pulseVal),
          )
        : buildChipContainer(1.0);

    final Widget semanticChip = Semantics(
      label: 'Status: $label',
      excludeSemantics: true,
      child: chipContent,
    );

    return RepaintBoundary(
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          semanticChip,
          if (isScheduled)
            Tooltip(
              message: formatLocalizedDateTime(context, task.scheduledAt!),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: AppTheme.chipDecoration(
                  color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                  isDark: isDark,
                  radius: 20,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.schedule_rounded,
                      size: 11,
                      color:
                          isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      formatLocalizedTime(context, task.scheduledAt!),
                      style: TextStyle(
                        fontSize: responsiveFontSize(context, 10),
                        fontFamily: AppTheme.fontDisplay,
                        color: isDark
                            ? AppTheme.neonAmber
                            : AppTheme.lightNeonAmber,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _QueuedSubtext extends StatelessWidget {
  final DownloadTask task;
  final bool isDark;

  const _QueuedSubtext({required this.task, required this.isDark});

  @override
  Widget build(BuildContext context) {
    if (task.status != DownloadStatus.queued) return const SizedBox.shrink();
    final activeCount =
        context.select((DownloadProvider p) => p.downloadingTasksCount);
    // FIX-P3: select() the single setting instead of watching the whole provider.
    final maxCount = context.select((SettingsProvider s) => s.maxDownloads);
    final effectiveMax = maxCount <= 0 ? 1 : maxCount;

    final text = L10n.of(
      context,
      'waiting_for_slot',
      args: {
        'active': activeCount,
        'max': effectiveMax,
      },
    );

    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Text(
        text,
        style: TextStyle(
          fontSize: responsiveFontSize(context, 9.5),
          color: isDark ? AppTheme.textMuted : AppTheme.lightTextMuted,
        ),
      ),
    );
  }
}

class _TelemetryStrip extends StatelessWidget {
  final DownloadTask task;
  final bool isDark;
  final Color accent;
  final double seedingUploadSpeed;

  const _TelemetryStrip({
    required this.task,
    required this.isDark,
    required this.accent,
    this.seedingUploadSpeed = 0,
  });

  @override
  Widget build(BuildContext context) {
    final seeding = _isSeeding(task);
    final isCompleted = task.status == DownloadStatus.completed && !seeding;
    final isDownloading = task.status == DownloadStatus.downloading || seeding;
    final mutedClr = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
    final secClr =
        isDark ? AppTheme.textSecondary : AppTheme.lightTextSecondary;

    final String protoLabel;
    final Color badgeClr;
    if (task.isTorrent) {
      protoLabel = 'P2P';
      badgeClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    } else if (YoutubeService.isYoutubeUrl(task.url) || task.hasMergedAudio) {
      protoLabel = 'DASH';
      badgeClr = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
    } else {
      // FIX(M-4): Show "—" when protocol not yet measured instead of
      // fabricating "H1.1". H3 branch removed — no code path ever records it.
      final proto = ProtocolCache.get(task.url);
      protoLabel = switch (proto) {
        ProtocolSupport.http2 => 'H2',
        ProtocolSupport.http11 => 'H1.1',
        _ => '—',
      };
      badgeClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    }

    final protoBadge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: badgeClr.withValues(alpha: isDark ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: badgeClr.withValues(alpha: isDark ? 0.25 : 0.20),
          width: 0.6,
        ),
      ),
      child: Text(
        protoLabel,
        style: TextStyle(
          fontSize: responsiveFontSize(context, 9.5),
          fontWeight: FontWeight.w700,
          fontFamily: AppTheme.fontDisplay,
          letterSpacing: 0.4,
          color: badgeClr,
        ),
      ),
    );

    final effectiveSeedingSpeed = seedingUploadSpeed > 0
        ? seedingUploadSpeed
        : (seeding
            ? context.read<DownloadProvider>().getTorrentUploadSpeed(task.id)
            : 0.0);

    final stripBg =
        AppTheme.textPrimaryOf(isDark).withValues(alpha: isDark ? 0.03 : 0.025);

    // Completed downloads: clean single metadata line
    if (isCompleted) {
      return RepaintBoundary(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: stripBg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Icon(Icons.sd_storage_outlined, size: 13, color: mutedClr),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  task.sizeFormatted,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.dataStyle(
                    isDark: isDark,
                    size: 11.5,
                    weight: FontWeight.w600,
                    color: secClr,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              protoBadge,
            ],
          ),
        ),
      );
    }

    // Active downloading or seeding: 2-row live telemetry with sparkline
    if (isDownloading) {
      // FIX-UI-05: Show correct speed for seeding torrents
      final speedText = seeding
          ? '${formatBytes(effectiveSeedingSpeed)}/s'
          : task.speedFormatted;
      final etaText = seeding ? 'SEEDING' : task.etaFormatted;

      return RepaintBoundary(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: stripBg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Icon(
                          seeding ? Icons.upload_rounded : Icons.speed_rounded,
                          size: 13,
                          color: accent,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            speedText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.dataStyle(
                              isDark: isDark,
                              size: 12,
                              weight: FontWeight.w700,
                              color: accent,
                            ).copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Icon(Icons.schedule_rounded, size: 13, color: mutedClr),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            etaText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.dataStyle(
                              isDark: isDark,
                              size: 11.5,
                              color: secClr,
                            ).copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Builder(
                    builder: (context) {
                      final provider = context.read<DownloadProvider>();
                      final history = provider.getSpeedHistory(task.id);
                      if (history.length >= 2) {
                        final screenW = MediaQuery.sizeOf(context).width;
                        final sparkWidth = screenW < 340
                            ? 42.0
                            : (screenW < 400 ? 56.0 : 72.0);
                        return Padding(
                          padding: const EdgeInsetsDirectional.only(start: 8),
                          child: _CardSparklineGraph(
                            history: history,
                            color: accent,
                            width: sparkWidth,
                          ),
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Row(
                children: [
                  Icon(Icons.sd_storage_outlined, size: 13, color: mutedClr),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      sizeProgressLabel(
                        received: task.combinedDownloadedBytes,
                        total: task.combinedTotalSize,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.dataStyle(
                        isDark: isDark,
                        size: 11,
                        color: secClr,
                      ).copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  protoBadge,
                ],
              ),
            ],
          ),
        ),
      );
    }

    // Only show live throughput / active-stage text in the strip; static
    // statuses (Paused / Queued / Failed) are already shown in the badge above.
    final String? speedText = switch (task.status) {
      DownloadStatus.downloading => task.speedFormatted,
      DownloadStatus.completed =>
        seeding ? '${formatBytes(effectiveSeedingSpeed)}/s' : null,
      DownloadStatus.merging => 'Merging…',
      DownloadStatus.queued ||
      DownloadStatus.paused ||
      DownloadStatus.failed =>
        null,
    };

    return RepaintBoundary(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: stripBg,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Icon(Icons.sd_storage_outlined, size: 13, color: mutedClr),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                task.downloadedBytes > 0
                    ? '${task.downloadedSizeFormatted} / ${task.sizeFormatted}'
                    : task.sizeFormatted,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.dataStyle(
                  isDark: isDark,
                  size: 11.5,
                  weight: FontWeight.w600,
                  color: secClr,
                ).copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            if (speedText != null) ...[
              const SizedBox(width: 8),
              Text(
                speedText,
                style: AppTheme.dataStyle(
                  isDark: isDark,
                  size: 11,
                  weight: FontWeight.w600,
                  color: mutedClr,
                ),
              ),
            ],
            const SizedBox(width: 8),
            protoBadge,
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Progress — chunked bar + total percentage readout
// ────────────────────────────────────────────────────────────────────────────

class _ChunkedProgressBar extends StatelessWidget {
  final DownloadTask task;
  final bool isDark;
  final Color color;

  const _ChunkedProgressBar({
    required this.task,
    required this.isDark,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    if (task.hasUnknownSize || task.isIndeterminate) {
      final isActivelyRunning = task.status == DownloadStatus.downloading ||
          task.status == DownloadStatus.merging;
      final trackColor = color.withValues(alpha: isDark ? 0.14 : 0.12);
      return ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          height: 8,
          child: LinearProgressIndicator(
            value: isActivelyRunning ? null : task.progress.clamp(0.0, 1.0),
            backgroundColor: trackColor,
            valueColor: AlwaysStoppedAnimation<Color>(color),
            minHeight: 8,
          ),
        ),
      );
    }
    final chunks = task.sanitizedChunks;
    final Widget bar;
    if (task.isTorrent || chunks.length <= 1 || task.hasMergedAudio) {
      final provider = context.read<DownloadProvider>();
      bar = RepaintBoundary(
        child: IsolatedProgressBar(
          progress: provider.progressNotifier(task.id),
          isDark: isDark,
          isTorrent: task.isTorrent,
          height: 8,
          chunkFingerprint: Object.hashAll(chunks),
          // Use the card's status accent so the bar is always consistent:
          // red for paused, green for completed, violet for downloading, etc.
          color: color,
        ),
      );
    } else {
      // FIX(UI4): Isolate multi-chunk bar repaints with memoized CustomPainter
      bar = RepaintBoundary(
        child: Selector<DownloadProvider, List<double>>(
          selector: (_, p) {
            final t = p.taskById(task.id);
            return t?.sanitizedChunks ?? [];
          },
          shouldRebuild: (prev, next) => !listEquals(prev, next),
          builder: (_, liveChunks, __) {
            final activeChunks = liveChunks.isNotEmpty ? liveChunks : chunks;
            return RepaintBoundary(
              child: SizedBox(
                height: 8,
                child: CustomPaint(
                  painter: _ChunkPainter(
                    chunks: activeChunks,
                    isDark: isDark,
                    color: color,
                  ),
                  size: const Size(double.infinity, 8),
                ),
              ),
            );
          },
        ),
      );
    }

    return XdmSemantics.progress(
      label: 'Download progress',
      value: task.progress,
      child: bar,
    );
  }
}

class _ChunkPainter extends CustomPainter {
  final List<double> chunks;
  final bool isDark;
  final Color color;
  final int chunksHash;

  _ChunkPainter({
    required this.chunks,
    required this.isDark,
    required this.color,
  }) : chunksHash = Object.hashAll(chunks);

  @override
  void paint(Canvas canvas, Size size) {
    if (chunks.isEmpty || size.width <= 0 || size.height <= 0) return;
    final gap = chunks.length > 12 ? 1.5 : 2.5;
    final totalSpacing = (chunks.length - 1) * gap;
    final chunkWidth = ((size.width - totalSpacing) / chunks.length).clamp(
      1.0,
      size.width,
    );
    final radius =
        Radius.circular((size.height / 2).clamp(1.5, chunkWidth / 2));
    final trackPaint = Paint()
      ..color =
          AppTheme.textPrimaryOf(isDark).withValues(alpha: isDark ? 0.08 : 0.07)
      ..style = PaintingStyle.fill;
    final completePaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    for (int i = 0; i < chunks.length; i++) {
      final left = i * (chunkWidth + gap);
      final raw = chunks[i];
      final p = raw.isNaN ? 0.0 : raw.clamp(0.0, 1.0);
      final rrect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, 0, chunkWidth, size.height),
        radius,
      );
      canvas.drawRRect(rrect, trackPaint);
      if (p > 0) {
        final fillWidth = chunkWidth * p;
        final fillRect = Rect.fromLTWH(left, 0, fillWidth, size.height);
        final fillRRect = RRect.fromRectAndRadius(fillRect, radius);
        if (p >= 0.999) {
          canvas.drawRRect(fillRRect, completePaint);
        } else {
          final activePaint = Paint()
            ..shader = LinearGradient(
              colors: [color.withValues(alpha: 0.72), color],
            ).createShader(fillRect)
            ..style = PaintingStyle.fill;
          canvas.drawRRect(fillRRect, activePaint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ChunkPainter oldDelegate) {
    return oldDelegate.chunksHash != chunksHash ||
        oldDelegate.isDark != isDark ||
        oldDelegate.color != color;
  }
}

class _ProgressRow extends StatelessWidget {
  final DownloadTask task;
  final bool isDark;
  final Color color;

  const _ProgressRow({
    required this.task,
    required this.isDark,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final isDownloading = task.status == DownloadStatus.downloading;
    final showIndeterminate =
        (task.hasUnknownSize || task.isIndeterminate) && isDownloading;

    return RepaintBoundary(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Semantics(
                  excludeSemantics: true,
                  label: 'Progress',
                  value: showIndeterminate
                      ? formatBytes(task.downloadedBytes)
                      : '${(task.progress.clamp(0.0, 1.0) * 100 / 5).round() * 5}%',
                  child: RepaintBoundary(
                    child: SizedBox(
                      width: double.infinity,
                      height: 6.0,
                      child: DownloadCompletionSweep(
                        status: task.status,
                        isDark: isDark,
                        child: showIndeterminate
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  minHeight: 6.0,
                                  color: color,
                                  backgroundColor:
                                      color.withValues(alpha: 0.15),
                                ),
                              )
                            : _ChunkedProgressBar(
                                task: task, isDark: isDark, color: color),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              // Total percentage or byte count readout
              SizedBox(
                width: showIndeterminate ? 80 : 48,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(
                    showIndeterminate
                        ? formatBytes(task.downloadedBytes)
                        : task.progressPercentString,
                    textAlign: TextAlign.end,
                    style: AppTheme.dataStyle(
                      isDark: isDark,
                      size: showIndeterminate ? 11 : 13,
                      weight: FontWeight.w800,
                      color: color,
                    ),
                  ),
                ),
              ),
            ],
          ),
          // FIX(05): Audio progress indicator for YouTube downloads with separate audio track
          if (task.hasMergedAudio) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(Icons.audiotrack,
                    size: 12, color: color.withValues(alpha: 0.8)),
                const SizedBox(width: 4),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: task.audioProgress.clamp(0.0, 1.0),
                      minHeight: 3.0,
                      color: color.withValues(alpha: 0.7),
                      backgroundColor: color.withValues(alpha: 0.15),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  task.audioProgressPercentString,
                  style: AppTheme.microLabel(
                    isDark: isDark,
                    size: 9,
                    color: color,
                  ),
                ),
              ],
            ),
          ],
          // FIX(09 & FIX-17): Display partial size indicator when video size unknown
          if (task.isTotalSizePartial) ...[
            const SizedBox(height: 2),
            Text(
              'Video size unknown',
              style: AppTheme.microLabel(isDark: isDark, color: color, size: 9),
            ),
          ],
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Control cluster — pause / resume / retry / open / delete
// (torrent pause & resume go through the same provider calls; the provider
//  now validates the native torrent handle so resume actually re-attaches)
// ────────────────────────────────────────────────────────────────────────────

class _ControlButton extends StatefulWidget {
  final IconData icon;
  final Color color;
  final VoidCallback? onPressed;
  final String tooltip;
  final bool filled;
  final bool isLoading;
  final bool compact;

  const _ControlButton({
    super.key,
    required this.icon,
    required this.color,
    required this.onPressed,
    required this.tooltip,
    this.filled = false,
    this.isLoading = false,
    this.compact = false,
  });

  @override
  State<_ControlButton> createState() => _ControlButtonState();
}

class _ControlButtonState extends State<_ControlButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final btnSize = widget.compact ? 34.0 : 38.0;
    const hitSize = 48.0;
    return Semantics(
      button: true,
      label: widget.tooltip,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: hitSize, minHeight: 48),
        child: Center(
          child: Tooltip(
            message: widget.tooltip,
            child: GestureDetector(
              onTapDown: widget.isLoading || widget.onPressed == null
                  ? null
                  : (_) => setState(() => _pressed = true),
              onTapUp: widget.isLoading || widget.onPressed == null
                  ? null
                  : (_) => setState(() => _pressed = false),
              onTapCancel: () => setState(() => _pressed = false),
              onTap: widget.isLoading
                  ? null
                  : () {
                      HapticFeedback.lightImpact();
                      widget.onPressed?.call();
                    },
              child: AnimatedScale(
                scale: _pressed ? 0.88 : 1.0,
                duration: AppTheme.motionFast,
                curve: AppTheme.motionSpring,
                child: AnimatedContainer(
                  duration: AppTheme.motionBase,
                  width: btnSize,
                  height: btnSize,
                  decoration: BoxDecoration(
                    color: widget.filled
                        ? widget.color
                        : widget.color.withValues(alpha: 0.11),
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(
                      color: widget.color
                          .withValues(alpha: widget.filled ? 0 : 0.24),
                      width: 0.8,
                    ),
                  ),
                  child: Center(
                    child: widget.isLoading
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                widget.filled
                                    ? AppTheme.inkOn(widget.color)
                                    : widget.color,
                              ),
                            ),
                          )
                        : AnimatedSwitcher(
                            duration: const Duration(milliseconds: 220),
                            switchInCurve: Curves.easeOutBack,
                            switchOutCurve: Curves.easeIn,
                            transitionBuilder: (child, anim) => ScaleTransition(
                              scale: Tween<double>(begin: 0.8, end: 1.0)
                                  .animate(anim),
                              child:
                                  FadeTransition(opacity: anim, child: child),
                            ),
                            child: Icon(
                              widget.icon,
                              key: ValueKey(widget.icon),
                              size: widget.compact ? 17 : 18,
                              color: widget.filled
                                  ? AppTheme.inkOn(widget.color)
                                  : widget.color,
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ControlCluster extends StatelessWidget with HapticHelper {
  final DownloadTask task;

  const _ControlCluster({required this.task});

  @override
  Widget build(BuildContext context) {
    final provider = context.read<DownloadProvider>();
    final settings = context.read<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final accent = getEffectiveCardAccent(task, provider, isDark);
    final isPending = context
        .select((DownloadProvider p) => p.isTaskOperationPending(task.id));
    final isRtl = L10n.isRtl(context);

    final isSmallScreen = MediaQuery.sizeOf(context).width < 360;
    Widget actionBtn;

    if (isPending) {
      actionBtn = _ControlButton(
        key: ValueKey('pending_${task.id}'),
        icon: task.status == DownloadStatus.downloading
            ? Icons.pause_rounded
            : Icons.play_arrow_rounded,
        color: accent,
        filled: true,
        isLoading: true,
        compact: isSmallScreen,
        tooltip: isRtl ? 'جاري المعالجة...' : 'Processing...',
        onPressed: null,
      );
    } else if (task.status == DownloadStatus.downloading) {
      actionBtn = _ControlButton(
        key: ValueKey('pause_${task.id}'),
        icon: Icons.pause_rounded,
        color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
        compact: isSmallScreen,
        tooltip: L10n.of(context, 'pause_btn'),
        onPressed: () {
          triggerHaptic(settings);
          provider.pauseTask(task.id);
        },
      );
    } else if (task.status == DownloadStatus.paused ||
        task.status == DownloadStatus.queued) {
      actionBtn = _ControlButton(
        key: ValueKey('resume_${task.id}'),
        icon: Icons.play_arrow_rounded,
        color: accent,
        filled: true,
        compact: isSmallScreen,
        tooltip: task.status == DownloadStatus.queued
            ? L10n.of(context, 'start_btn')
            : L10n.of(context, 'resume_btn'),
        onPressed: () {
          triggerHaptic(settings);
          provider.resumeTask(task.id);
        },
      );
    } else if (task.status == DownloadStatus.failed) {
      actionBtn = _ControlButton(
        key: ValueKey('retry_${task.id}'),
        icon: Icons.refresh_rounded,
        color: accent,
        filled: true,
        compact: isSmallScreen,
        tooltip: L10n.of(context, 'retry_label'),
        onPressed: () {
          triggerHaptic(settings);
          provider.retryTask(task.id);
        },
      );
    } else if (task.status == DownloadStatus.merging) {
      actionBtn = Row(
        key: ValueKey('merging_${task.id}'),
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation<Color>(accent),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            'Merging…',
            style: TextStyle(color: accent, fontSize: 11.5),
          ),
        ],
      );
    } else if (task.status == DownloadStatus.completed) {
      actionBtn = _ControlButton(
        key: ValueKey('open_${task.id}'),
        icon: Icons.folder_open_rounded,
        color: accent,
        filled: true,
        compact: isSmallScreen,
        tooltip: L10n.of(context, 'open_file_btn'),
        onPressed: () async {
          triggerHaptic(settings);
          final path = task.localFilePath;
          final fileExists = path.isNotEmpty &&
              (await File(path).exists() || await Directory(path).exists());
          if (!fileExists) {
            await provider.markCompletedFileMissing(task.id);
            if (context.mounted) {
              ThemedSnackbar.show(
                context,
                message: L10n.of(context, 'file_missing_msg'),
                color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                icon: Icons.error_outline,
                isDarkMode: isDark,
              );
            }
            return;
          }
          if (context.mounted) {
            openFile(context, task.localFilePath, settings);
          }
        },
      );
    } else {
      actionBtn = const SizedBox.shrink();
    }

    return RepaintBoundary(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            switchInCurve: Curves.easeOutBack,
            switchOutCurve: Curves.easeIn,
            transitionBuilder: (Widget child, Animation<double> animation) {
              return ScaleTransition(
                scale: animation,
                child: FadeTransition(
                  opacity: animation,
                  child: child,
                ),
              );
            },
            child: actionBtn,
          ),
          const SizedBox(width: 4),
          _ControlButton(
            icon: Icons.more_vert_rounded,
            color: AppTheme.textSecondaryOf(isDark),
            compact: isSmallScreen,
            tooltip: L10n.of(context, 'options_btn'),
            onPressed: () => _showAdvancedControls(context, task, settings),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Status message / error rows
// ────────────────────────────────────────────────────────────────────────────

IconData _statusMessageIcon(String? message) {
  if (message == null) return Icons.info_outline_rounded;
  final m = message.toLowerCase();
  if (m.contains('wifi')) return Icons.wifi_off_rounded;
  if (m.contains('network') || m.contains('waiting')) {
    return Icons.signal_wifi_bad_rounded;
  }
  if (m.contains('merg')) return Icons.merge_type_rounded;
  if (m.contains('forbidden') || m.contains('403')) return Icons.block_rounded;
  if (m.contains('retry') || m.contains('retrying')) {
    return Icons.refresh_rounded;
  }
  if (m.contains('schedul')) return Icons.schedule_rounded;
  if (m.contains('paused') || m.contains('orphan')) {
    return Icons.pause_circle_outline_rounded;
  }
  if (m.contains('error') || m.contains('fail')) {
    return Icons.error_outline_rounded;
  }
  return Icons.info_outline_rounded;
}

class _NoticeRow extends StatelessWidget {
  final String text;
  final Color color;
  final IconData icon;
  final bool isDark;

  const _NoticeRow({
    required this.text,
    required this.color,
    required this.icon,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.25), width: 0.8),
      ),
      child: Row(
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: AppTheme.dataStyle(
                isDark: isDark,
                size: 10,
                weight: FontWeight.w600,
                color: color,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// Recovery-suggestion row shown under a failed card's error message.
class _RecoveryHintRow extends StatelessWidget {
  final String text;
  final bool isDark;

  const _RecoveryHintRow({required this.text, required this.isDark});

  @override
  Widget build(BuildContext context) {
    final hintColor = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Icon(
            Icons.lightbulb_outline,
            size: 12,
            color: hintColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: AppTheme.dataStyle(
                isDark: isDark,
                size: 10,
                weight: FontWeight.w500,
                color: hintColor,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Variant 1 — Single file
// ────────────────────────────────────────────────────────────────────────────

class _FileCard extends StatelessWidget with HapticHelper {
  final DownloadTask task;
  final bool compact;
  final bool isSelected;
  final bool isSelectionMode;

  const _FileCard({
    required this.task,
    required this.compact,
    this.isSelected = false,
    this.isSelectionMode = false,
  });

  @override
  Widget build(BuildContext context) {
    final settings = context.read<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final provider = context.read<DownloadProvider>();
    final statusColor = getEffectiveCardAccent(task, provider, isDark);
    final mutedClr = AppTheme.textMutedOf(isDark);

    final isSmallScreen = MediaQuery.sizeOf(context).width < 360;
    final horizPadding = isSmallScreen ? 10.0 : (compact ? 12.0 : 14.0);
    final vertPadding = isSmallScreen ? 10.0 : (compact ? 10.0 : 13.0);
    final itemGap = isSmallScreen ? 8.0 : 12.0;

    return _CardShell(
      accent: statusColor,
      isDark: isDark,
      isSelected: isSelected,
      onTap: () {
        triggerHaptic(settings);
        if (isSelectionMode) {
          provider.toggleTaskSelection(task.id);
          return;
        }
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => DetailsScreen(taskId: task.id)),
        );
      },
      onLongPress: () => _showAdvancedControls(context, task, settings),
      child: ClipRect(
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: horizPadding,
            vertical: vertPadding,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnimatedContainer(
                    duration: AppTheme.motionFast,
                    width: compact ? 38 : 42,
                    height: compact ? 38 : 42,
                    decoration: BoxDecoration(
                      color: isSelected
                          ? statusColor
                          : statusColor.withValues(
                              alpha: isDark ? 0.12 : 0.09,
                            ),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: statusColor.withValues(
                          alpha: isSelected ? 1.0 : (isDark ? 0.24 : 0.20),
                        ),
                        width: 0.9,
                      ),
                    ),
                    child: Icon(
                      isSelected
                          ? Icons.check_rounded
                          : _categoryIcon(task.category),
                      color: isSelected
                          ? AppTheme.inkOn(statusColor)
                          : statusColor,
                      size: compact ? 18 : 20,
                    ),
                  ),
                  SizedBox(width: itemGap),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Tooltip(
                                message: task.fileName.trim().isEmpty
                                    ? 'Untitled'
                                    : task.fileName,
                                child: Text(
                                  task.fileName.trim().isEmpty
                                      ? 'Untitled'
                                      : task.fileName,
                                  textDirection: TextDirection.ltr,
                                  style: AppTheme.dataStyle(
                                    isDark: isDark,
                                    size: compact ? 13 : 14,
                                    weight: FontWeight.w700,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            if (task.siteDisplayName != null) ...[
                              const SizedBox(width: 4),
                              _SiteBadge(
                                name: task.siteDisplayName!,
                                isDark: isDark,
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 5),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _StatusChip(task: task, isDark: isDark),
                            Text(
                              L10n.translateCategory(
                                context,
                                task.category,
                              ).toUpperCase(),
                              style: AppTheme.microLabel(
                                isDark: isDark,
                                size: 8.5,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  _ControlCluster(task: task),
                ],
              ),
              const SizedBox(height: 8),
              _TelemetryStrip(task: task, isDark: isDark, accent: statusColor),
              const SizedBox(height: 8),
              _ProgressRow(task: task, isDark: isDark, color: statusColor),
              if (task.statusMessage != null &&
                  task.statusMessage!.isNotEmpty &&
                  task.status != DownloadStatus.completed)
                _NoticeRow(
                  text: task.statusMessage!,
                  color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                  icon: _statusMessageIcon(task.statusMessage),
                  isDark: isDark,
                ),
              if (task.status == DownloadStatus.failed &&
                  task.errorMessage != null)
                _NoticeRow(
                  text: task.errorMessage!,
                  color: statusColor,
                  icon: Icons.error_outline,
                  isDark: isDark,
                ),
              if (task.status == DownloadStatus.failed &&
                  task.recoveryHint != null &&
                  task.recoveryHint!.isNotEmpty)
                _RecoveryHintRow(text: task.recoveryHint!, isDark: isDark),
              if (task.pauseReason == PauseReason.urlExpired &&
                  task.downloadPageUrl != null &&
                  task.downloadPageUrl!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        foregroundColor:
                            isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                      ),
                      icon: const Icon(Icons.open_in_browser_rounded, size: 15),
                      label: Text(
                        L10n.isRtl(context)
                            ? 'فتح صفحة المصدر'
                            : 'Open source page',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onPressed: () {
                        final uri = Uri.tryParse(task.downloadPageUrl!);
                        if (uri != null &&
                            (uri.scheme == 'http' || uri.scheme == 'https')) {
                          unawaited(
                            launchUrl(uri, mode: LaunchMode.externalApplication),
                          );
                        }
                      },
                    ),
                  ),
                ),
              if (task.status == DownloadStatus.downloading)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text(
                      '${task.threadCount} CH',
                      style: AppTheme.microLabel(
                        isDark: isDark,
                        color: mutedClr,
                        size: 8.5,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Variant 2 — Media (single video / audio / playlist item)
// ────────────────────────────────────────────────────────────────────────────

class _MediaCard extends StatelessWidget with HapticHelper {
  final DownloadTask task;
  final bool compact;
  final bool isSelected;
  final bool isSelectionMode;

  const _MediaCard({
    required this.task,
    required this.compact,
    this.isSelected = false,
    this.isSelectionMode = false,
  });

  String get _qualityLabel {
    final preset = task.youtubeQualityPreset ?? '';
    if (preset == 'audio_only') return 'AUDIO';
    if (preset == 'best_combined' || preset == 'best') return 'BEST';
    if (preset == 'best_muxed') return 'MP4';
    return preset.toUpperCase();
  }

  bool get _hasAudioTrack =>
      task.mergedAudioUrl != null && task.mergedAudioUrl!.isNotEmpty;

  bool get _isAudioOnly => task.youtubeQualityPreset == 'audio_only';

  @override
  Widget build(BuildContext context) {
    final settings = context.read<SettingsProvider>();
    final isDark = context.select<SettingsProvider, bool>((s) => s.isDarkMode);
    final provider = context.read<DownloadProvider>();
    final statusColor = getEffectiveCardAccent(task, provider, isDark);
    final mutedClr = AppTheme.textMutedOf(isDark);
    final qualityColor = _isAudioOnly
        ? (isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen)
        : (isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan);

    final isSmallScreen = MediaQuery.sizeOf(context).width < 360;
    final horizPadding = isSmallScreen ? 10.0 : (compact ? 12.0 : 14.0);
    final vertPadding = isSmallScreen ? 10.0 : (compact ? 10.0 : 13.0);
    final itemGap = isSmallScreen ? 8.0 : 12.0;

    return _CardShell(
      accent: statusColor,
      isDark: isDark,
      isSelected: isSelected,
      onTap: () {
        triggerHaptic(settings);
        if (isSelectionMode) {
          provider.toggleTaskSelection(task.id);
          return;
        }
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => DetailsScreen(taskId: task.id)),
        );
      },
      onLongPress: () => _showAdvancedControls(context, task, settings),
      child: ClipRect(
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: horizPadding,
            vertical: vertPadding,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: compact ? 44 : 52,
                    height: compact ? 34 : 40,
                    decoration: BoxDecoration(
                      color: isSelected
                          ? statusColor
                          : statusColor.withValues(
                              alpha: isDark ? 0.12 : 0.09,
                            ),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: statusColor.withValues(
                          alpha: isSelected ? 1.0 : (isDark ? 0.24 : 0.20),
                        ),
                        width: 0.9,
                      ),
                      image: !isSelected &&
                              task.thumbnailUrl != null &&
                              task.thumbnailUrl!.trim().isNotEmpty
                          ? DecorationImage(
                              image: CachedNetworkImageProvider(
                                task.thumbnailUrl!.trim().startsWith('//')
                                    ? 'https:${task.thumbnailUrl!.trim()}'
                                    : task.thumbnailUrl!.trim(),
                                maxWidth: 144,
                                maxHeight: 144,
                              ),
                              fit: BoxFit.cover,
                              onError: (context, error) {
                                // Fallback to icon if image fails to load
                              },
                            )
                          : null,
                    ),
                    child: isSelected
                        ? Icon(
                            Icons.check_rounded,
                            color: AppTheme.inkOn(statusColor),
                            size: 20,
                          )
                        : (task.thumbnailUrl != null &&
                                task.thumbnailUrl!.trim().isNotEmpty
                            ? null
                            : Icon(
                                _isAudioOnly
                                    ? Icons.audiotrack_rounded
                                    : Icons.play_arrow_rounded,
                                color: statusColor,
                                size: compact ? 18 : 22,
                              )),
                  ),
                  SizedBox(width: itemGap),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Tooltip(
                                message: task.fileName.trim().isEmpty
                                    ? 'Untitled Media'
                                    : task.fileName,
                                child: Text(
                                  task.fileName.trim().isEmpty
                                      ? 'Untitled Media'
                                      : task.fileName,
                                  textDirection: TextDirection.ltr,
                                  style: AppTheme.dataStyle(
                                    isDark: isDark,
                                    size: compact ? 13 : 14,
                                    weight: FontWeight.w700,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            if (task.siteDisplayName != null) ...[
                              const SizedBox(width: 4),
                              _SiteBadge(
                                name: task.siteDisplayName!,
                                isDark: isDark,
                              ),
                            ],
                          ],
                        ),
                        SizedBox(height: compact ? 2 : 3),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _StatusChip(task: task, isDark: isDark),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: qualityColor.withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(7),
                                border: Border.all(
                                  color: qualityColor.withValues(alpha: 0.3),
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                _qualityLabel,
                                style: AppTheme.microLabel(
                                  isDark: isDark,
                                  color: qualityColor,
                                  size: 8,
                                ),
                              ),
                            ),
                            if (_hasAudioTrack && !_isAudioOnly)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: mutedClr.withValues(alpha: 0.10),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.audio_file_rounded,
                                      size: 11,
                                      color: mutedClr,
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      'A/V',
                                      style: AppTheme.microLabel(
                                        isDark: isDark,
                                        size: 8,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                        _QueuedSubtext(task: task, isDark: isDark),
                      ],
                    ),
                  ),
                  _ControlCluster(task: task),
                ],
              ),
              SizedBox(height: compact ? 2 : 4),
              _TelemetryStrip(task: task, isDark: isDark, accent: statusColor),
              SizedBox(height: compact ? 2 : 4),
              _ProgressRow(task: task, isDark: isDark, color: statusColor),
              if (task.statusMessage != null &&
                  task.statusMessage!.isNotEmpty &&
                  task.status != DownloadStatus.completed)
                _NoticeRow(
                  text: task.statusMessage!,
                  color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                  icon: _statusMessageIcon(task.statusMessage),
                  isDark: isDark,
                ),
              if (task.status == DownloadStatus.failed &&
                  task.errorMessage != null)
                _NoticeRow(
                  text: task.errorMessage!,
                  color: statusColor,
                  icon: Icons.error_outline,
                  isDark: isDark,
                ),
              if (task.status == DownloadStatus.failed &&
                  task.recoveryHint != null &&
                  task.recoveryHint!.isNotEmpty)
                _RecoveryHintRow(text: task.recoveryHint!, isDark: isDark),
              if (task.pauseReason == PauseReason.urlExpired &&
                  task.downloadPageUrl != null &&
                  task.downloadPageUrl!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        foregroundColor:
                            isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                      ),
                      icon: const Icon(Icons.open_in_browser_rounded, size: 15),
                      label: Text(
                        L10n.isRtl(context)
                            ? 'فتح صفحة المصدر'
                            : 'Open source page',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onPressed: () {
                        final uri = Uri.tryParse(task.downloadPageUrl!);
                        if (uri != null &&
                            (uri.scheme == 'http' || uri.scheme == 'https')) {
                          unawaited(
                            launchUrl(uri, mode: LaunchMode.externalApplication),
                          );
                        }
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Variant 3 — Torrent / magnet
// ────────────────────────────────────────────────────────────────────────────

class _TorrentCard extends StatefulWidget {
  final DownloadTask task;
  final bool compact;
  final bool isSelected;
  final bool isSelectionMode;

  const _TorrentCard({
    required this.task,
    required this.compact,
    this.isSelected = false,
    this.isSelectionMode = false,
  });

  @override
  State<_TorrentCard> createState() => _TorrentCardState();
}

class _TorrentCardState extends State<_TorrentCard> with HapticHelper {
  @override
  Widget build(BuildContext context) {
    final settings = context.read<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final provider = context.read<DownloadProvider>();
    final currentTask = context.select<DownloadProvider, DownloadTask>(
        (p) => p.findTaskById(widget.task.id) ?? widget.task);
    final statusColor = getEffectiveCardAccent(currentTask, provider, isDark);
    final mutedClr = AppTheme.textMutedOf(isDark);
    final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    final isMagnet = currentTask.url.startsWith('magnet:');
    final seeding = _isSeeding(currentTask);

    final stats = context
        .select<DownloadProvider, ({int seeds, int peers, double uploadSpeed})>(
      (p) => (
        seeds: p.getTorrentSeeds(currentTask.id),
        peers: p.getTorrentPeers(currentTask.id),
        uploadSpeed: p.getTorrentUploadSpeed(currentTask.id),
      ),
    );

    final fileCount = currentTask.torrentFiles?.length ?? 0;
    final selectedCount = currentTask.torrentFiles
            ?.where((f) => isTorrentFileSelected(f))
            .length ??
        0;

    final isSmallScreen = MediaQuery.sizeOf(context).width < 360;
    final horizPadding = isSmallScreen ? 10.0 : (widget.compact ? 12.0 : 14.0);
    final vertPadding = isSmallScreen ? 10.0 : (widget.compact ? 10.0 : 13.0);
    final itemGap = isSmallScreen ? 8.0 : 12.0;

    return _CardShell(
      accent: statusColor,
      isDark: isDark,
      isSelected: widget.isSelected,
      onTap: () {
        triggerHaptic(settings);
        if (widget.isSelectionMode) {
          provider.toggleTaskSelection(currentTask.id);
          return;
        }
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => DetailsScreen(taskId: currentTask.id),
          ),
        );
      },
      onLongPress: () => _showAdvancedControls(context, currentTask, settings),
      child: ClipRect(
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: horizPadding,
            vertical: vertPadding,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnimatedContainer(
                    duration: AppTheme.motionFast,
                    width: widget.compact ? 38 : 42,
                    height: widget.compact ? 38 : 42,
                    decoration: BoxDecoration(
                      color: widget.isSelected
                          ? statusColor
                          : statusColor.withValues(
                              alpha: isDark ? 0.12 : 0.09,
                            ),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: statusColor.withValues(
                          alpha:
                              widget.isSelected ? 1.0 : (isDark ? 0.24 : 0.20),
                        ),
                        width: 0.9,
                      ),
                    ),
                    child: Icon(
                      widget.isSelected
                          ? Icons.check_rounded
                          : (isMagnet
                              ? Icons.link_rounded
                              : Icons.cloud_download_rounded),
                      color: widget.isSelected
                          ? AppTheme.inkOn(statusColor)
                          : statusColor,
                      size: widget.compact ? 18 : 20,
                    ),
                  ),
                  SizedBox(width: itemGap),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Tooltip(
                                message: currentTask.fileName,
                                child: Text(
                                  currentTask.fileName,
                                  textDirection: TextDirection.ltr,
                                  style: AppTheme.dataStyle(
                                    isDark: isDark,
                                    size: widget.compact ? 13 : 14,
                                    weight: FontWeight.w700,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            if (currentTask.siteDisplayName != null) ...[
                              const SizedBox(width: 4),
                              _SiteBadge(
                                name: currentTask.siteDisplayName!,
                                isDark: isDark,
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 5),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            // FIX-UI-04: Show "Fetching metadata…" for magnets with fileSize == 0 and 0 downloaded bytes
                            _StatusChip(
                              task: currentTask,
                              isDark: isDark,
                              overrideLabel: (currentTask.isTorrent &&
                                      (currentTask.torrentFiles?.isEmpty ??
                                          true) &&
                                      currentTask.resolvedFileSize == 0 &&
                                      currentTask.downloadedBytes == 0 &&
                                      currentTask.status ==
                                          DownloadStatus.downloading)
                                  ? (isRtl
                                      ? 'جاري جلب البيانات…'
                                      : 'Fetching metadata…')
                                  : (seeding
                                      ? (isRtl ? 'مشاركة' : 'SEEDING')
                                      : null),
                            ),

                            _PeerChip(
                              icon: Icons.arrow_upward_rounded,
                              label: seedsLabel(
                                connected: stats.seeds,
                              ),
                              color: greenClr,
                              isDark: isDark,
                            ),
                            _PeerChip(
                              icon: Icons.arrow_downward_rounded,
                              label: peersLabel(
                                connected: stats.peers,
                              ),
                              color: violetClr,
                              isDark: isDark,
                            ),
                            if (fileCount > 0)
                              _PeerChip(
                                icon: Icons.folder_outlined,
                                label: '$selectedCount/$fileCount',
                                color: mutedClr,
                                isDark: isDark,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Column(children: [_ControlCluster(task: currentTask)]),
                ],
              ),
              const SizedBox(height: 8),
              // Telemetry: downloaded / total / elapsed / remain / speed
              _TelemetryStrip(
                task: currentTask,
                isDark: isDark,
                accent: statusColor,
                seedingUploadSpeed: stats.uploadSpeed,
              ),
              const SizedBox(height: 8),
              // Total progress + total percentage
              Builder(builder: (context) {
                final files = currentTask.torrentFiles ?? [];
                final isChecking = currentTask.statusMessage
                        ?.toLowerCase()
                        .contains('checking') ==
                    true; // FIX-B10: case-insensitive
                final displayFiles = files.map((f) {
                  final selected = isTorrentFileSelected(f);
                  final length = (f['length'] as num?)?.toInt() ?? 0;
                  final rawDownloaded =
                      (f['downloadedBytes'] as num?)?.toInt() ?? 0;
                  // -1 = engine has no data; keep 0 but mark as estimated
                  final downloaded = rawDownloaded < 0 ? 0 : rawDownloaded;
                  final isEstimated =
                      (f['progressEstimated'] as bool?) ?? false;
                  final effectiveDownloaded = isChecking
                      ? downloaded
                      : (currentTask.status == DownloadStatus.completed &&
                              selected
                          ? length
                          : downloaded);
                  return {
                    ...f,
                    'downloadedBytes': effectiveDownloaded,
                    'progressEstimated': isEstimated,
                  };
                }).toList();
                final selectedFiles = displayFiles
                    .where((f) => isTorrentFileSelected(f))
                    .toList();
                final totalLen = selectedFiles.fold<int>(
                  0,
                  (s, f) {
                    final len = (f['length'] as num?)?.toInt() ?? 0;
                    return s + (len < 0 ? 0 : len);
                  },
                );
                final totalDl = selectedFiles.fold<int>(
                  0,
                  (s, f) {
                    final dl = (f['downloadedBytes'] as num?)?.toInt() ?? 0;
                    return s + (dl < 0 ? 0 : dl);
                  },
                );
                // FIX-CLAMP: guard against totalDl > totalLen (stale per-file data)
                // Fall back to the provider's known totalFileBytes when the local
                // file list is empty (e.g. first tick after a session restore).
                final hasTorrentFiles = currentTask.torrentFiles != null &&
                    currentTask.torrentFiles!.isNotEmpty;
                final effectiveTotalLen = totalLen > 0
                    ? totalLen
                    : (!hasTorrentFiles && currentTask.fileSize > 0
                        ? currentTask.fileSize
                        : 0);
                final overallProgress =
                    (effectiveTotalLen > 0 || currentTask.fileSize > 0)
                        ? currentTask.torrentOverallPercent
                        : -1.0;
                final pctLabel = overallProgress < 0
                    ? (totalDl > 0 ? formatBytes(totalDl.toDouble()) : '0.0%')
                    : '${(overallProgress * 100).toStringAsFixed(1)}%';
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: overallProgress < 0
                                ? const SizedBox(
                                    height: 8,
                                    child:
                                        LinearProgressIndicator(minHeight: 8),
                                  )
                                : Stack(
                                    children: [
                                      Container(
                                        height: 8,
                                        decoration: AppTheme.progressTrack(
                                          isDark: isDark,
                                        ),
                                      ),
                                      AnimatedFractionallySizedBox(
                                        widthFactor:
                                            overallProgress.clamp(0.0, 1.0),
                                        duration:
                                            const Duration(milliseconds: 400),
                                        curve: Curves.easeOut,
                                        child: Container(
                                          height: 8,
                                          decoration: BoxDecoration(
                                            color: statusColor,
                                            borderRadius:
                                                BorderRadius.circular(4),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 48,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerEnd,
                            child: Text(
                              pctLabel,
                              textAlign: TextAlign.end,
                              style: AppTheme.dataStyle(
                                isDark: isDark,
                                size: 13,
                                weight: FontWeight.w800,
                                color: statusColor,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                );
              }),
              if (currentTask.isTorrent) ...[
                const SizedBox(height: 6),
                TorrentPieceMapStrip(
                  chunks: currentTask.sanitizedChunks,
                  fallbackProgress: currentTask.progress,
                  color: statusColor,
                  isDark: isDark,
                ),
              ],
              // Per-file percentages (isolated rebuild via dedicated StatefulWidget)
              if (fileCount > 0 ||
                  (isMagnet &&
                      currentTask.status == DownloadStatus.downloading)) ...[
                const SizedBox(height: 12),
                _TorrentFileListSection(
                  task: currentTask,
                  isDark: isDark,
                  accent: statusColor,
                ),
              ],
              // Seeding toggle once completed
              if (currentTask.status == DownloadStatus.completed) ...[
                const SizedBox(height: 10),
                Divider(
                  color: isDark
                      ? AppTheme.borderSubtle
                      : AppTheme.lightBorderSubtle,
                  height: 1,
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(
                      Icons.cloud_upload_outlined,
                      size: 14,
                      color: violetClr,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            isRtl ? 'مشاركة التورنت' : 'Seed this torrent',
                            style: AppTheme.dataStyle(
                              isDark: isDark,
                              size: 11,
                              weight: FontWeight.w600,
                            ),
                          ),
                          if (currentTask.seedingEnabled)
                            Text(
                              'Ratio: ${currentTask.seedingRatio.toStringAsFixed(2)}',
                              style: AppTheme.dataStyle(
                                isDark: isDark,
                                size: 10,
                                color: violetClr,
                                weight: FontWeight.w700,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Switch(
                      value: currentTask.seedingEnabled,
                      onChanged: (val) {
                        triggerHaptic(settings);
                        context.read<DownloadProvider>().updateTaskSeeding(
                              currentTask.id,
                              enabled: val,
                            );
                      },
                      activeThumbColor: violetClr,
                    ),
                  ],
                ),
              ],
              if (currentTask.status == DownloadStatus.failed &&
                  currentTask.errorMessage != null)
                _NoticeRow(
                  text: currentTask.errorMessage!,
                  color: statusColor,
                  icon: Icons.error_outline,
                  isDark: isDark,
                ),
              if (currentTask.status == DownloadStatus.failed &&
                  currentTask.recoveryHint != null &&
                  currentTask.recoveryHint!.isNotEmpty)
                _RecoveryHintRow(
                  text: currentTask.recoveryHint!,
                  isDark: isDark,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// FIX(R4): Isolated rebuild section for torrent file list
class _TorrentFileListSection extends StatefulWidget {
  final DownloadTask task;
  final bool isDark;
  final Color accent;

  const _TorrentFileListSection({
    required this.task,
    required this.isDark,
    required this.accent,
  });

  @override
  State<_TorrentFileListSection> createState() =>
      _TorrentFileListSectionState();
}

class _TorrentFileListSectionState extends State<_TorrentFileListSection>
    with HapticHelper {
  bool _showAllFiles = false;
  static const int _collapsedFileCount = 4;

  @override
  Widget build(BuildContext context) {
    // FIX-H6: Wrap torrent file list in Selector to get live per-file percentages
    return Selector<DownloadProvider, List<Map<String, dynamic>>?>(
      selector: (_, p) =>
          p.taskById(widget.task.id)?.torrentFiles ?? widget.task.torrentFiles,
      shouldRebuild: (prev, next) {
        if (identical(prev, next)) return false;
        if (prev == null || next == null) return prev != next;
        if (prev.length != next.length) return true;
        for (int i = 0; i < prev.length; i++) {
          final p = prev[i];
          final n = next[i];
          if (p['downloadedBytes'] != n['downloadedBytes'] ||
              p['progressEstimated'] != n['progressEstimated'] ||
              p['progress'] != n['progress'] ||
              p['selected'] != n['selected'] ||
              p['length'] != n['length'] ||
              p['name'] != n['name']) {
            return true;
          }
        }
        return false;
      },
      builder: (context, dynamicTorrentFiles, _) {
        try {
          final liveTask =
              context.read<DownloadProvider>().taskById(widget.task.id) ??
                  widget.task;
          final files = dynamicTorrentFiles ?? liveTask.torrentFiles ?? [];
          if (files.isEmpty) {
            if (liveTask.status == DownloadStatus.downloading) {
              final isRtl = L10n.isRtl(context);
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: widget.accent,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        isRtl
                            ? 'جاري جلب ملفات وبيانات التورنت…'
                            : 'Fetching torrent files & metadata…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.microLabel(
                          isDark: widget.isDark,
                          color: widget.accent,
                          size: 11,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }
            return const SizedBox.shrink();
          }

          final isChecking = liveTask.statusMessage?.contains('checking') ==
                  true ||
              liveTask.statusMessage?.contains('Checking') == true; // FIX-B10
          final displayFiles = files.map((f) {
            final selected = isTorrentFileSelected(f);
            final length = (f['length'] as num?)?.toInt() ?? 0;
            final rawBytes = (f['downloadedBytes'] as num?)?.toInt() ?? 0;
            // During a recheck the engine may report 0 temporarily;
            // keep the last known value so the bar doesn't flicker to 0.
            final downloaded = !selected
                ? 0
                : (isChecking
                    ? (length > 0
                        ? rawBytes.clamp(0, length)
                        : (rawBytes < 0 ? 0 : rawBytes))
                    : (length > 0 ? rawBytes.clamp(0, length) : 0));
            final resolvedBytes =
                (liveTask.status == DownloadStatus.completed && selected)
                    ? length
                    : (selected ? downloaded : 0);

            return {...f, 'downloadedBytes': resolvedBytes};
          }).toList();

          final visible = _showAllFiles
              ? displayFiles
              : displayFiles.take(_collapsedFileCount).toList();
          final hiddenCount = displayFiles.length - visible.length;
          final mutedClr =
              widget.isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'FILES • ${files.where((f) => isTorrentFileSelected(f)).length}/${files.length}',
                  style: AppTheme.microLabel(isDark: widget.isDark, size: 8),
                ),
              ),
              ...visible.asMap().entries.map(
                    (entry) => _TorrentFileRow(
                      key: ValueKey(
                        'torrent_file_row_${entry.key}_${entry.value['name'] ?? ''}',
                      ),
                      file: entry.value,
                      isDark: widget.isDark,
                      accent: widget.accent,
                      isChecking: isChecking, // FIX-B10
                    ),
                  ),
              if (hiddenCount > 0 || _showAllFiles)
                GestureDetector(
                  onTap: () {
                    triggerHaptic(context.read<SettingsProvider>());
                    setState(() => _showAllFiles = !_showAllFiles);
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _showAllFiles
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 14,
                          color: mutedClr,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _showAllFiles
                              ? 'SHOW LESS'
                              : '+$hiddenCount MORE FILE${hiddenCount == 1 ? '' : 'S'}',
                          style: AppTheme.microLabel(
                            isDark: widget.isDark,
                            color: mutedClr,
                            size: 8.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        } catch (e) {
          return Padding(
            padding: const EdgeInsetsDirectional.only(start: 12, bottom: 8),
            child: Text(
              'Corrupted torrent file list',
              style: AppTheme.microLabel(
                isDark: widget.isDark,
                color: widget.isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
              ),
            ),
          );
        }
      },
    );
  }
}

class _PeerChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool isDark;

  const _PeerChip({
    required this.icon,
    required this.label,
    required this.color,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: color.withValues(alpha: 0.25), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: AppTheme.dataStyle(isDark: isDark, color: color, size: 9),
          ),
        ],
      ),
    );
  }
}

/// One torrent file row: name, individual progress bar, per-file percentage,
/// and file size. Bytes come from the provider's disk-verified per-file
/// tracking (`downloadedBytes` inside `task.torrentFiles`).
class _TorrentFileRow extends StatelessWidget {
  final Map<String, dynamic> file;
  final bool isDark;
  final Color accent;
  final bool isChecking; // FIX-B10

  const _TorrentFileRow({
    super.key,
    required this.file,
    required this.isDark,
    required this.accent,
    this.isChecking = false, // FIX-B10
  });

  @override
  Widget build(BuildContext context) {
    final nameRaw = file['name'] as String?;
    // FIX-T-LEN: reject entries with a missing/invalid length before any
    // fraction math so a zero or negative length can never yield NaN %.
    final rawLen = (file['length'] as num?)?.toInt() ?? 0;
    if (file.isEmpty || nameRaw == null || rawLen < 0) {
      final mutedClr = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
      return Padding(
        padding: const EdgeInsetsDirectional.only(start: 12, bottom: 8),
        child: Text(
          'Unknown file',
          style:
              AppTheme.microLabel(isDark: isDark, color: mutedClr, size: 8.5),
        ),
      );
    }
    final selected = isTorrentFileSelected(file);
    final length = (file['length'] as num?)?.toInt() ?? 0;
    final safeLength = length < 0 ? 0 : length;
    // A length of 0 is only real when the source vouched for it; otherwise the
    // total is unknown and must not be rendered as "0 B".
    final lengthKnown = safeLength > 0 || file['lengthKnown'] == true;
    final rawBytes = (file['downloadedBytes'] as num?)?.toInt() ?? 0;
    // -1 means "engine has no progress data" — fall back to 0 but keep
    // the estimated flag so the UI can show a hint instead of a hard 0.
    final hasEngineData = rawBytes >= 0;
    final downloaded = !selected
        ? 0
        : (hasEngineData
            ? (safeLength > 0 ? rawBytes.clamp(0, safeLength) : 0)
            : 0);
    final p = (selected && safeLength > 0)
        ? (downloaded / safeLength).clamp(0.0, 1.0)
        : 0.0;
    final done = selected && p >= 1.0;
    final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final mutedClr = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
    final name = (file['name'] as String? ?? '').replaceAll('+', ' ');

    final isEstimated = file['progressEstimated'] == true;
    final textClr = isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary;
    // FIX(T-2): Show indeterminate indicator when downloadedBytes == 0 and selected
    final hadNoData = (file['_hadNoData'] as bool?) ?? false;
    final showIndeterminate =
        (downloaded == 0 || hadNoData) && isEstimated && selected && !done;
    final progressText = !selected
        ? '-'
        : (showIndeterminate
            ? '…'
            : (!hasEngineData && !isEstimated
                ? '…'
                : (isEstimated
                    ? '≈${(p * 100).toStringAsFixed(0)}%'
                    : '${(p * 100).toStringAsFixed(0)}%')));

    // FIX(M-4): Render unselected torrent files with reduced opacity
    return Opacity(
      opacity: selected ? 1.0 : 0.45,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 12, bottom: 8),
        child: Row(
          children: [
            Icon(
              done
                  ? Icons.check_circle_rounded
                  : selected
                      ? Icons.insert_drive_file_rounded
                      : Icons.block_rounded,
              size: 13,
              color: done ? greenClr : (selected ? accent : mutedClr),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: AppTheme.dataStyle(
                      isDark: isDark,
                      size: 10.5,
                      weight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  // Progress bar — indeterminate while the engine is rechecking
                  // so a stale estimate is never rendered as a fixed percentage.
                  ClipRRect(
                    borderRadius: BorderRadius.circular(1),
                    child: isChecking
                        ? const SizedBox(
                            height: 2,
                            child: LinearProgressIndicator(minHeight: 2),
                          )
                        : Stack(
                            children: [
                              Container(
                                height: 2,
                                decoration: AppTheme.progressTrack(
                                  isDark: isDark,
                                  radius: 1,
                                ),
                              ),
                              AnimatedFractionallySizedBox(
                                widthFactor: p.clamp(0.0, 1.0),
                                duration: const Duration(milliseconds: 300),
                                curve: Curves.easeOut,
                                child: Container(
                                  height: 2,
                                  decoration: BoxDecoration(
                                    color: isEstimated
                                        ? (done ? greenClr : accent)
                                            .withValues(alpha: 0.45)
                                        : (done ? greenClr : accent),
                                    borderRadius: BorderRadius.circular(1),
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            // ── FIX-9: Show estimated indicator ──
            // Per-file percentage
            SizedBox(
              width: 44,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (isEstimated)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 2),
                      child: Tooltip(
                        message: isEstimated
                            ? 'Estimated — waiting for engine data'
                            : 'Confirmed by engine',
                        child: Icon(
                          Icons.help_outline,
                          size: 9,
                          color: mutedClr,
                        ),
                      ),
                    ),
                  if (isChecking)
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: mutedClr,
                      ),
                    ) // FIX-B10
                  else
                    Text(
                      progressText,
                      textAlign: TextAlign.end,
                      style: AppTheme.dataStyle(
                        isDark: isDark,
                        size: 10,
                        weight: FontWeight.w800,
                        color: done
                            ? greenClr
                            : isEstimated
                                ? textClr.withValues(alpha: 0.6)
                                : accent,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 96),
              child: Text(
                !selected
                    ? (lengthKnown ? formatBytes(length.toDouble()) : '—')
                    : (rawBytes <= 0 && !done
                        ? '… / ${lengthKnown ? formatBytes(length.toDouble()) : '—'}'
                        : '${formatBytes(downloaded.toDouble())} / ${lengthKnown ? formatBytes(length.toDouble()) : '—'}'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: AppTheme.dataStyle(
                  isDark: isDark,
                  size: 9,
                  weight: FontWeight.w500,
                  color: mutedClr,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Playlist group card — groups playlist videos into one card
// ────────────────────────────────────────────────────────────────────────────

class PlaylistGroupCard extends StatefulWidget {
  final String playlistId;
  final String title;
  final List<DownloadTask> items;

  const PlaylistGroupCard({
    super.key,
    required this.playlistId,
    required this.title,
    required this.items,
  });

  @override
  State<PlaylistGroupCard> createState() => _PlaylistGroupCardState();
}

class _PlaylistGroupCardState extends State<PlaylistGroupCard>
    with HapticHelper {
  bool _expanded = false;

  int get _completedCount =>
      widget.items.where((t) => t.status == DownloadStatus.completed).length;

  double get _overallProgress {
    // FIX-UI-01: Guard against zero/negative totals and clamp the
    // numerator so the bar never exceeds 100%.
    final total = widget.items.fold<int>(
        0, (s, t) => s + (t.resolvedFileSize > 0 ? t.resolvedFileSize : 0));
    if (total <= 0) return 0.0;
    final done = widget.items.fold<int>(
        0,
        (s, t) =>
            s +
            t.displayDownloadedBytes
                .clamp(0, t.resolvedFileSize > 0 ? t.resolvedFileSize : 0));
    return (done / total).clamp(0.0, 1.0);
  }

  bool get _anyDownloading =>
      widget.items.any((t) => t.status == DownloadStatus.downloading);

  bool get _allDone =>
      widget.items.isNotEmpty && _completedCount == widget.items.length;

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final settings = context.read<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final provider = context.read<DownloadProvider>();
    final accent = _allDone
        ? (isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen)
        : (isDark ? AppTheme.neonRed : AppTheme.lightNeonRed);
    final mutedClr = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;

    return _CardShell(
      accent: accent,
      isDark: isDark,
      onTap: () {
        triggerHaptic(settings);
        setState(() => _expanded = !_expanded);
      },
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: accent.withValues(alpha: 0.15),
                      width: 0.8,
                    ),
                  ),
                  child: Icon(
                    Icons.queue_music_rounded,
                    color: accent,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.title,
                        style: AppTheme.dataStyle(
                          isDark: isDark,
                          size: 14,
                          weight: FontWeight.w700,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: accent.withValues(alpha: 0.28),
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              isRtl
                                  ? 'قائمة تشغيل • ${widget.items.length} فيديو'
                                  : 'PLAYLIST • ${widget.items.length} VIDEOS',
                              style: AppTheme.microLabel(
                                isDark: isDark,
                                color: accent,
                                size: 8,
                              ),
                            ),
                          ),
                          Text(
                            '$_completedCount/${widget.items.length}',
                            style: AppTheme.dataStyle(
                              isDark: isDark,
                              size: 11,
                              color: mutedClr,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (_anyDownloading)
                  _ControlButton(
                    icon: Icons.pause_rounded,
                    color:
                        isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                    tooltip: isRtl ? 'إيقاف الكل' : 'Pause all',
                    onPressed: () {
                      triggerHaptic(settings);
                      for (final t in widget.items) {
                        if (t.status == DownloadStatus.downloading) {
                          provider.pauseTask(t.id);
                        }
                      }
                    },
                  )
                else if (!_allDone)
                  _ControlButton(
                    icon: Icons.play_arrow_rounded,
                    color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
                    filled: true,
                    tooltip: isRtl ? 'استئناف الكل' : 'Resume all',
                    onPressed: () {
                      triggerHaptic(settings);
                      for (final t in widget.items) {
                        if (t.status == DownloadStatus.paused ||
                            t.status == DownloadStatus.queued) {
                          provider.resumeTask(t.id);
                        }
                      }
                    },
                  ),
                const SizedBox(width: 6),
                AnimatedRotation(
                  turns: _expanded ? 0.5 : 0,
                  duration: AppTheme.motionBase,
                  child: Icon(
                    Icons.keyboard_arrow_up_rounded,
                    size: 20,
                    color: mutedClr,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            // Aggregate progress + total percentage
            Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Stack(
                      children: [
                        Container(
                          height: 6,
                          decoration: AppTheme.progressTrack(isDark: isDark),
                        ),
                        AnimatedFractionallySizedBox(
                          widthFactor: _overallProgress,
                          duration: const Duration(milliseconds: 400),
                          curve: AppTheme.motionCurve,
                          child: Container(
                            height: 6,
                            decoration: AppTheme.progressFill(accent),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  '${(_overallProgress * 100).toStringAsFixed(1)}%',
                  style: AppTheme.dataStyle(
                    isDark: isDark,
                    size: 15,
                    weight: FontWeight.w800,
                    color: accent,
                  ),
                ),
              ],
            ),
            AnimatedCrossFade(
              firstChild: const SizedBox(width: double.infinity),
              secondChild: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(
                  children: [
                    Divider(
                      color: isDark
                          ? AppTheme.borderSubtle
                          : AppTheme.lightBorderSubtle,
                      height: 1,
                    ),
                    const SizedBox(height: 10),
                    ...widget.items.map(
                      (t) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _MediaCard(task: t, compact: true),
                      ),
                    ),
                  ],
                ),
              ),
              crossFadeState: _expanded
                  ? CrossFadeState.showSecond
                  : CrossFadeState.showFirst,
              duration: AppTheme.motionBase,
              firstCurve: AppTheme.motionCurve,
              secondCurve: AppTheme.motionCurve,
              sizeCurve: AppTheme.motionCurve,
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Advanced Controls (Long Press)
// ────────────────────────────────────────────────────────────────────────────

void _showAdvancedControls(
  BuildContext context,
  DownloadTask task,
  SettingsProvider settings,
) {
  final isDark = settings.isDarkMode;
  final provider = context.read<DownloadProvider>();
  final accent = getEffectiveCardAccent(task, provider, isDark);
  final textClr = AppTheme.textPrimaryOf(isDark);
  final redClr = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
  final blueClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
  final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
  final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
  final amberClr = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
  final displayTitle =
      task.fileName.trim().isEmpty ? 'Untitled' : task.fileName;

  Widget buildActionTile({
    required IconData icon,
    required Color iconColor,
    required String label,
    required VoidCallback onTap,
    bool destructive = false,
  }) {
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      leading: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: iconColor.withValues(alpha: isDark ? 0.14 : 0.10),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, size: 18, color: iconColor),
      ),
      title: Text(
        label,
        style: TextStyle(
          color: destructive ? redClr : textClr,
          fontFamily: AppTheme.fontDisplay,
          fontSize: 13.5,
          fontWeight: destructive ? FontWeight.w700 : FontWeight.w600,
        ),
      ),
      onTap: onTap,
    );
  }

  showDmxModalBottomSheet<void>(
    context: context,
    builder: (sheetCtx) {
      return DmxSheetContainer(
        isDark: isDark,
        accentColor: accent,
        scrollable: true,
        header: DmxSheetHeader(
          title: displayTitle,
          subtitle: L10n.translateStatusName(sheetCtx, task.status),
          icon: task.isTorrent
              ? Icons.grain_rounded
              : _categoryIcon(task.category),
          accentColor: accent,
          isDark: isDark,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DmxSheetSection(
              isDark: isDark,
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  buildActionTile(
                    icon: task.status == DownloadStatus.paused
                        ? Icons.play_arrow_rounded
                        : Icons.pause_rounded,
                    iconColor: accent,
                    label: task.status == DownloadStatus.paused
                        ? 'Resume'
                        : 'Pause',
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      if (task.status == DownloadStatus.paused) {
                        provider.resumeTask(task.id);
                      } else {
                        provider.pauseTask(task.id);
                      }
                    },
                  ),
                  buildActionTile(
                    icon: Icons.copy_rounded,
                    iconColor: blueClr,
                    label: 'Copy Download Link',
                    onTap: () async {
                      Navigator.pop(sheetCtx);
                      await Clipboard.setData(ClipboardData(text: task.url));
                      if (context.mounted) {
                        ThemedSnackbar.show(
                          context,
                          message: 'Link copied',
                          color: greenClr,
                          icon: Icons.check,
                        );
                      }
                    },
                  ),
                  buildActionTile(
                    icon: Icons.link_rounded,
                    iconColor: violetClr,
                    label: 'Update Download Link',
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _showUpdateLinkDialog(context, task, provider);
                    },
                  ),
                  buildActionTile(
                    icon: Icons.folder_open_rounded,
                    iconColor: greenClr,
                    label: L10n.of(sheetCtx, 'open_file_btn'),
                    onTap: () async {
                      Navigator.pop(sheetCtx);
                      if (task.localFilePath.isNotEmpty &&
                          !_openingTaskIds.contains(task.id)) {
                        _openingTaskIds.add(task.id);
                        try {
                          await openFile(context, task.localFilePath, settings);
                        } finally {
                          _openingTaskIds.remove(task.id);
                        }
                      }
                    },
                  ),
                  if (task.isTorrent)
                    buildActionTile(
                      icon: Icons.info_outline_rounded,
                      iconColor: amberClr,
                      label: L10n.of(sheetCtx, 'properties'),
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        _showTorrentProperties(context, task, settings);
                      },
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            DmxSheetSection(
              isDark: isDark,
              accentColor: redClr,
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
              child: buildActionTile(
                icon: Icons.delete_outline_rounded,
                iconColor: redClr,
                label: L10n.of(sheetCtx, 'delete_btn'),
                destructive: true,
                onTap: () {
                  Navigator.pop(sheetCtx);
                  _confirmDelete(context, task, provider);
                },
              ),
            ),
          ],
        ),
      );
    },
  );
}

void _showUpdateLinkDialog(
  BuildContext context,
  DownloadTask task,
  DownloadProvider provider,
) {
  final urlController = TextEditingController(text: task.url);
  final hasAudio =
      task.mergedAudioUrl != null && task.mergedAudioUrl!.isNotEmpty;
  final audioUrlController =
      hasAudio ? TextEditingController(text: task.mergedAudioUrl) : null;

  showDialog(
    context: context,
    builder: (dialogCtx) => DmxDialog(
      title: L10n.of(dialogCtx, 'update_link'),
      icon: Icons.link_rounded,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DmxTextField(
            controller: urlController,
            hintText:
                hasAudio ? 'Video URL' : L10n.of(dialogCtx, 'enter_new_url'),
            autofocus: true,
          ),
          if (hasAudio && audioUrlController != null) ...[
            const SizedBox(height: 12),
            DmxTextField(
              controller: audioUrlController,
              hintText: 'Audio Stream URL (Optional)',
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogCtx),
          child: Text(
            L10n.of(dialogCtx, 'cancel_btn'),
            style: const TextStyle(fontFamily: AppTheme.fontDisplay),
          ),
        ),
        const SizedBox(width: 8),
        DmxButton.filled(
          label: L10n.of(dialogCtx, 'update_btn'),
          onPressed: () async {
            Navigator.pop(dialogCtx);
            final newUrl = urlController.text.trim();
            final newAudio = audioUrlController?.text.trim();
            await provider.updateTaskUrlAndResume(
              task.id,
              newUrl,
              newAudioUrl:
                  (newAudio != null && newAudio.isNotEmpty) ? newAudio : null,
            );
          },
        ),
      ],
    ),
  ).then((_) {
    urlController.dispose();
    audioUrlController?.dispose();
  });
}

// ────────────────────────────────────────────────────────────────────────────
// Torrent Properties Sheet
// ────────────────────────────────────────────────────────────────────────────

void _showTorrentProperties(
  BuildContext context,
  DownloadTask task,
  SettingsProvider settings,
) {
  final isDark = settings.isDarkMode;
  final provider = context.read<DownloadProvider>();
  final isRtl = L10n.isRtl(context);
  final textClr = isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary;
  final secClr = isDark ? AppTheme.textSecondary : AppTheme.lightTextSecondary;
  final mutedClr = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
  final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
  final blueClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
  final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
  final amberClr = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;

  // Resolve live torrent stats.
  final torrentId =
      TorrentIdResolver.resolve(task, providerMap: provider.providerTorrentIds);
  final TorrentUpdateInfo? stats =
      torrentId != null ? provider.providerLatestTorrentStats[torrentId] : null;

  final dlSpeed = task.speed;
  final ulSpeed =
      task.isTorrent ? provider.getTorrentUploadSpeed(task.id) : 0.0;
  final seeds = provider.getTorrentSeeds(task.id);
  final peers = provider.getTorrentPeers(task.id);

  showDmxModalBottomSheet<void>(
    context: context,
    builder: (sheetCtx) {
      return DmxSheetContainer(
        isDark: isDark,
        accentColor: amberClr,
        maxHeightFraction: 0.78,
        scrollable: true,
        header: DmxSheetHeader(
          title: isRtl ? 'خصائص التورنت' : 'Torrent Properties',
          subtitle: task.fileName,
          icon: Icons.info_outline_rounded,
          accentColor: amberClr,
          isDark: isDark,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DmxSheetSection(
              title: isRtl ? 'المعلومات الأساسية' : 'BASIC INFO',
              accentColor: blueClr,
              isDark: isDark,
              child: Column(
                children: [
                  _propRow(
                    isRtl ? 'الاسم' : 'Name',
                    task.fileName,
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'المسار' : 'Save Path',
                    task.savePath,
                    textClr,
                    secClr,
                    isRtl,
                    mono: true,
                  ),
                  _propRow(
                    isRtl ? 'الحجم الكلي' : 'Total Size',
                    formatBytes(task.resolvedFileSize),
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'تم تحميل' : 'Downloaded',
                    formatBytes(task.displayDownloadedBytes),
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'الفئة' : 'Category',
                    task.category.isEmpty ? 'Auto' : task.category,
                    textClr,
                    secClr,
                    isRtl,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            DmxSheetSection(
              title: isRtl ? 'معلومات النقل' : 'TRANSFER INFO',
              accentColor: greenClr,
              isDark: isDark,
              child: Column(
                children: [
                  _propRow(
                    isRtl ? 'سرعة التحميل' : 'Download Speed',
                    '${formatBytes(dlSpeed)}/s',
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'سرعة الرفع' : 'Upload Speed',
                    '${formatBytes(ulSpeed)}/s',
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'المزرعون' : 'Seeds',
                    stats != null ? '${stats.numSeeds}' : '$seeds',
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'الأقران' : 'Peers',
                    stats != null ? '${stats.numPeers}' : '$peers',
                    textClr,
                    secClr,
                    isRtl,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            DmxSheetSection(
              title: isRtl ? 'المعلومات التقنية' : 'TECHNICAL INFO',
              accentColor: violetClr,
              isDark: isDark,
              child: stats != null
                  ? Column(
                      children: [
                        if (stats.piecesTotal > 0)
                          _propRow(
                            isRtl ? 'القطع (تقديري)' : 'Pieces (est.)',
                            '~${stats.piecesHave} / ${stats.piecesTotal}',
                            textClr,
                            secClr,
                            isRtl,
                          ),
                        if (stats.currentTracker.isNotEmpty)
                          _propRow(
                            isRtl ? 'المُتتبع' : 'Current Tracker',
                            stats.currentTracker,
                            textClr,
                            secClr,
                            isRtl,
                            mono: true,
                          ),
                        if (stats.nextAnnounceSeconds > 0)
                          _propRow(
                            isRtl ? 'الإعلان التالي' : 'Next Announce',
                            '${stats.nextAnnounceSeconds}s',
                            textClr,
                            secClr,
                            isRtl,
                          ),
                      ],
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        isRtl
                            ? 'لا توجد بيانات مباشرة (التورنت غير نشط)'
                            : 'No live data available (torrent is not active)',
                        style: TextStyle(color: mutedClr, fontSize: 12),
                      ),
                    ),
            ),
          ],
        ),
      );
    },
  );
}

Widget _propRow(
  String label,
  String value,
  Color textClr,
  Color secClr,
  bool isRtl, {
  bool mono = false,
}) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: 100,
            maxWidth: isRtl ? 155 : 130,
          ),
          child: Text(label, style: TextStyle(color: secClr, fontSize: 12)),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              color: textClr,
              fontSize: 12,
              fontFamily: mono ? 'monospace' : null,
            ),
            textAlign: isRtl ? TextAlign.right : TextAlign.left,
          ),
        ),
      ],
    ),
  );
}

final Set<String> _openingTaskIds = {};

void _confirmDelete(
  BuildContext context,
  DownloadTask task,
  DownloadProvider provider,
) async {
  final settings = context.read<SettingsProvider>();
  // Reuse the shared dialog (with the "also delete files from disk"
  // checkbox) instead of a bare Cancel/Delete confirm — otherwise deleting
  // from this menu silently never removed files on disk, unlike the card's
  // own delete button.
  final deleteFiles = await showDeleteConfirmationDialog(
    context,
    task,
    settings,
  );
  if (deleteFiles != null) {
    unawaited(provider.deleteTask(task.id, deleteFiles: deleteFiles));
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Delete confirmation (shared)
// ────────────────────────────────────────────────────────────────────────────

Future<bool?> showDeleteConfirmationDialog(
  BuildContext context,
  DownloadTask task,
  SettingsProvider settings,
) {
  final isDark = settings.isDarkMode;
  final isRtl = L10n.isRtl(context);
  bool deleteFiles = false;
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (BuildContext context) {
      return StatefulBuilder(
        builder: (context, setState) {
          return Directionality(
            textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
            child: AlertDialog(
              backgroundColor:
                  (isDark ? AppTheme.surface : AppTheme.lightSurface)
                      .withValues(alpha: 0.95),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(
                  color: isDark
                      ? AppTheme.borderStrong
                      : AppTheme.lightBorderStrong,
                  width: 0.8,
                ),
              ),
              title: Text(
                L10n.of(context, 'delete_title'),
                style: TextStyle(
                  color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isRtl
                        ? 'هل أنت متأكد من حذف "${task.fileName}" من القائمة؟'
                        : 'Remove "${task.fileName}" from the list?',
                    style: TextStyle(
                      color: isDark
                          ? AppTheme.textSecondary
                          : AppTheme.lightTextSecondary,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      SizedBox(
                        width: 22,
                        height: 22,
                        child: Checkbox(
                          value: deleteFiles,
                          activeColor:
                              isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                          onChanged: (val) =>
                              setState(() => deleteFiles = val ?? false),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: GestureDetector(
                          onTap: () =>
                              setState(() => deleteFiles = !deleteFiles),
                          child: Text(
                            L10n.of(context, 'delete_files_label'),
                            style: TextStyle(
                              color: isDark
                                  ? AppTheme.textPrimary
                                  : AppTheme.lightTextPrimary,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              actions: [
                TextButton(
                  child: Text(
                    L10n.of(context, 'cancel_btn'),
                    style: TextStyle(
                      color: isDark
                          ? AppTheme.textSecondary
                          : AppTheme.lightTextSecondary,
                    ),
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                ),
                TextButton(
                  child: Text(
                    L10n.of(context, 'delete_btn'),
                    style: TextStyle(
                      color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  onPressed: () => Navigator.of(
                    context,
                  ).pop({'confirmed': true, 'deleteFiles': deleteFiles}),
                ),
              ],
            ),
          );
        },
      );
    },
  ).then((result) {
    if (result != null && result['confirmed'] == true) {
      return result['deleteFiles'] as bool;
    }
    return null;
  });
}

class _CardSparklineGraph extends StatelessWidget {
  final List<double> history;
  final Color color;
  final double width;

  const _CardSparklineGraph({
    required this.history,
    required this.color,
    this.width = 80.0,
  });

  @override
  Widget build(BuildContext context) {
    if (PerformanceMonitor.shouldReduceMotion ||
        MediaQuery.disableAnimationsOf(context)) {
      return SizedBox(height: 24, width: width);
    }
    return RepaintBoundary(
      child: SizedBox(
        height: 24,
        width: width,
        child: ExcludeSemantics(
          child: CustomPaint(
            painter: _SparklinePainter(history, color),
          ),
        ),
      ),
    );
  }
}

class _SparklinePainter extends CustomPainter {
  final List<double> history;
  final Color color;

  _SparklinePainter(this.history, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (history.length < 2) return;
    final maxSpeed = history.reduce((a, b) => a > b ? a : b);
    if (maxSpeed <= 0) return;

    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path();
    final fillPath = Path();
    final stepX = size.width / (history.length - 1);

    for (int i = 0; i < history.length; i++) {
      final x = i * stepX;
      final y = size.height - ((history[i] / maxSpeed) * (size.height - 4) + 2);
      if (i == 0) {
        path.moveTo(x, y);
        fillPath.moveTo(x, size.height);
        fillPath.lineTo(x, y);
      } else {
        path.lineTo(x, y);
        fillPath.lineTo(x, y);
      }
    }
    fillPath.lineTo(size.width, size.height);
    fillPath.close();

    if (!DeviceTierService.current.isLowEnd) {
      final areaPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color.withValues(alpha: 0.22),
            color.withValues(alpha: 0.0),
          ],
        ).createShader(Offset.zero & size)
        ..style = PaintingStyle.fill;
      canvas.drawPath(fillPath, areaPaint);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) {
    if (oldDelegate.color != color) return true;
    return !listEquals(oldDelegate.history, history);
  }
}

class _SiteBadge extends StatelessWidget {
  final String name;
  final bool isDark;

  const _SiteBadge({required this.name, required this.isDark});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: AppTheme.textPrimaryOf(isDark)
            .withValues(alpha: isDark ? 0.08 : 0.05),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: AppTheme.hairlineBorder(isDark),
          width: 0.5,
        ),
      ),
      child: Text(
        name.toUpperCase(),
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          letterSpacing: 0.5,
          color: AppTheme.textSecondaryOf(isDark),
        ),
      ),
    );
  }
}
