import 'dart:async';
import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dmx/shared/mixins/pausable_loop_animation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/app_theme.dart';
import '../../../core/domain/download_data_status.dart';
import '../../../core/services/device_tier.dart';
import '../../../core/services/download_engine.dart';
import '../../../core/services/performance_monitor.dart';
import '../../../core/services/power_monitor.dart';
import '../../../core/services/protocol_cache.dart';
import '../../../core/services/torrent/torrent_stream_manager.dart';
import '../../../core/services/torrent_service.dart';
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

part 'download_card_widgets.dart';
part 'download_card_file.dart';
part 'download_card_media.dart';
part 'download_card_torrent.dart';
part 'download_card_dialogs.dart';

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

