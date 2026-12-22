import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:dmx/core/services/logging_service.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/download_engine.dart';
import '../../../core/services/power_monitor.dart';
import '../../../core/services/tick_manager.dart';
import '../../../core/services/torrent_service.dart';
import '../../../core/services/tracker_manager.dart';
import '../../../core/utils/constants.dart';
import '../../../core/utils/file_utils.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../core/utils/torrent_id_resolver.dart';
import '../../../shared/design/dmx_design.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/themed_snackbar.dart';
import '../../downloads/models/download_task.dart';
import '../../downloads/provider/download_provider.dart';
import '../../settings/provider/settings_provider.dart';
import 'details_sheets.dart';
import 'peer_panel.dart';
import 'torrent_advanced_settings_sheet.dart';
import 'torrent_files_panel.dart';
import 'torrent_health_indicator.dart';
import 'torrent_stats_dashboard.dart';
import 'tracker_panel.dart';

const int detailsNativeFilesCacheMaxEntries = 32;

final Map<int, List<TorrentFileItem>> _detailsNativeFilesCache = {};
final Map<int, DateTime> _detailsNativeFilesCacheAt = {};

@visibleForTesting
int get detailsNativeFilesCacheLength => _detailsNativeFilesCache.length;

@visibleForTesting
bool detailsNativeFilesCacheContains(int torrentId) =>
    _detailsNativeFilesCache.containsKey(torrentId);

@visibleForTesting
void clearDetailsNativeFilesCache() {
  _detailsNativeFilesCache.clear();
  _detailsNativeFilesCacheAt.clear();
}

/// Cached fallback for native torrent file queries (max 1 query per 10s per torrentId,
/// strictly capped at [detailsNativeFilesCacheMaxEntries] = 32 with FIFO/oldest eviction).
List<TorrentFileItem> cachedDetailsNativeFiles(
  int torrentId, {
  @visibleForTesting List<TorrentFileItem> Function(int)? fetcher,
  @visibleForTesting DateTime? nowOverride,
}) {
  final now = nowOverride ?? DateTime.now();
  final fetchedAt = _detailsNativeFilesCacheAt[torrentId];
  final cached = _detailsNativeFilesCache[torrentId];
  if (cached != null &&
      fetchedAt != null &&
      now.difference(fetchedAt) < const Duration(seconds: 10)) {
    return cached;
  }
  final fresh = (fetcher ?? TorrentService.getFiles)(torrentId);
  _detailsNativeFilesCache[torrentId] = fresh;
  _detailsNativeFilesCacheAt[torrentId] = now;
  if (_detailsNativeFilesCache.length > detailsNativeFilesCacheMaxEntries) {
    final staleIds = _detailsNativeFilesCacheAt.entries
        .where(
            (entry) => now.difference(entry.value) > const Duration(minutes: 2))
        .map((entry) => entry.key)
        .toList();
    for (final staleId in staleIds) {
      _detailsNativeFilesCache.remove(staleId);
      _detailsNativeFilesCacheAt.remove(staleId);
    }
    while (
        _detailsNativeFilesCache.length > detailsNativeFilesCacheMaxEntries) {
      final oldest = _detailsNativeFilesCacheAt.entries
          .reduce((a, b) => !b.value.isBefore(a.value) ? a : b);
      _detailsNativeFilesCache.remove(oldest.key);
      _detailsNativeFilesCacheAt.remove(oldest.key);
    }
  }
  return fresh;
}

/// Multi-connection HTTP channels & YouTube dual-stream progress card.
class DetailsChannelsPanel extends StatelessWidget with HapticHelper {
  final DownloadTask task;
  final DownloadProvider provider;
  final Color statusColor;

  const DetailsChannelsPanel({
    super.key,
    required this.task,
    required this.provider,
    required this.statusColor,
  });

  void _changeThreadCount(BuildContext context, int newCount) {
    final settings = Provider.of<SettingsProvider>(context, listen: false);
    if (task.threadCount == newCount) return;

    if (task.downloadedBytes > 0) {
      showDetailsThreadResetDialog(
        context: context,
        settings: settings,
        onConfirmReset: () => provider.updateTaskThreadCount(task.id, newCount),
      );
    } else {
      provider.updateTaskThreadCount(task.id, newCount);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = Provider.of<SettingsProvider>(context);
    final isDark = settings.isDarkMode;
    final isAmoled = settings.isAmoledMode;
    final isBatterySaver = settings.batterySaverMode;
    final isRtl = L10n.isRtl(context);

    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final mutedClr = AppTheme.textMutedOf(isDark);
    final borderClr = AppTheme.hairlineBorder(isDark, isAmoled: isAmoled);
    final trackBg = isDark
        ? (isAmoled ? AppTheme.amoledBorder : AppTheme.borderSubtle)
        : AppTheme.lightBgSunken;

    final isDualYoutube = task.hasMergedAudio || task.audioSize > 0;

    final audioDl = task.audioDownloadedBytes > 0
        ? task.audioDownloadedBytes
        : (task.ytCounterpartDownloadedBytes ?? 0);
    final audioSize = task.audioSize;
    final audioProgress = audioSize > 0
        ? (audioDl / audioSize).clamp(0.0, 1.0)
        : task.audioProgressPercent;

    final videoSize = task.videoStreamSize > 0
        ? task.videoStreamSize
        : (task.fileSize > task.audioSize && task.audioSize > 0
            ? task.fileSize - task.audioSize
            : (task.audioSize <= 0 ? task.fileSize : 0));
    final rawVideoDl = (task.fileSize > 0 &&
            task.downloadedBytes >= task.fileSize &&
            audioDl > 0 &&
            task.downloadedBytes > audioDl)
        ? math.max(0, task.downloadedBytes - audioDl)
        : task.downloadedBytes;
    final videoDl = videoSize > 0 ? rawVideoDl.clamp(0, videoSize) : rawVideoDl;
    final videoProgress =
        videoSize > 0 ? (videoDl / videoSize).clamp(0.0, 1.0) : 0.0;

    final activeChunks = task.sanitizedChunks;
    final completedChannels = activeChunks.where((c) => c >= 1.0).length;

    return DmxCardShell(
      accent: statusColor,
      radius: DmxTokens.radiusLg,
      showRail: false,
      child: Padding(
        padding: const EdgeInsets.all(DmxTokens.spaceLg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isDualYoutube) ...[
              Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color:
                          statusColor.withValues(alpha: isDark ? 0.14 : 0.10),
                      borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                    ),
                    child: Icon(
                      Icons.video_collection_outlined,
                      color: statusColor,
                      size: 15,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isRtl
                          ? 'مسارات يوتيوب (فيديو + صوت)'
                          : 'YOUTUBE DUAL STREAMS',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.microLabel(
                        isDark: isDark,
                        color: textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _StreamProgressBar(
                label: isRtl ? 'فيديو' : 'VIDEO',
                icon: Icons.videocam_outlined,
                downloaded: videoDl,
                total: videoSize,
                progress: videoProgress,
                accentColor:
                    isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
                trackBg: trackBg,
                isDark: isDark,
                isRtl: isRtl,
                mutedClr: mutedClr,
              ),
              const SizedBox(height: 10),
              _StreamProgressBar(
                label: isRtl ? 'صوت' : 'AUDIO',
                icon: Icons.audiotrack_outlined,
                downloaded: audioDl,
                total: audioSize,
                progress: audioProgress,
                accentColor:
                    isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
                trackBg: trackBg,
                isDark: isDark,
                isRtl: isRtl,
                mutedClr: mutedClr,
              ),
              const SizedBox(height: 14),
              Divider(height: 1, thickness: 0.8, color: borderClr),
              const SizedBox(height: 14),
            ],
            Row(
              children: [
                Container(
                  width: 3,
                  height: 12,
                  decoration: BoxDecoration(
                    color: statusColor,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    L10n.of(context, 'details_channels'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.microLabel(
                      isDark: isDark,
                      color: textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: isDark ? 0.14 : 0.10),
                    borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                    border: Border.all(
                      color:
                          statusColor.withValues(alpha: isDark ? 0.28 : 0.22),
                      width: DmxTokens.borderThin,
                    ),
                  ),
                  child: Text(
                    '$completedChannels/${activeChunks.length} ${isRtl ? 'قنوات' : 'CH'}',
                    style: AppTheme.dataStyle(
                      isDark: isDark,
                      size: 11,
                      color: statusColor,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: AppTheme.panelBg(isDark, isAmoled: isAmoled),
                borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                border:
                    Border.all(color: borderClr, width: DmxTokens.borderThin),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      isRtl ? 'تعديل خيوط الاتصال' : 'ADJUST THREADS',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.microLabel(
                        isDark: isDark,
                        color: textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _ChannelStepButton(
                    icon: Icons.remove_rounded,
                    label: L10n.of(context, 'channels_decrease_action'),
                    color: statusColor,
                    isDark: isDark,
                    onPressed: isBatterySaver
                        ? null
                        : () {
                            const list = kAvailableThreadOptions;
                            final curIdx = list.indexOf(task.threadCount);
                            if (curIdx > 0) {
                              triggerHaptic(settings);
                              _changeThreadCount(context, list[curIdx - 1]);
                            }
                          },
                  ),
                  Container(
                    constraints: const BoxConstraints(minWidth: 34),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Text(
                      '${task.threadCount}',
                      style: AppTheme.dataStyle(
                        isDark: isDark,
                        size: 14,
                        weight: FontWeight.w800,
                        color: statusColor,
                      ),
                    ),
                  ),
                  _ChannelStepButton(
                    icon: Icons.add_rounded,
                    label: L10n.of(context, 'channels_increase_action'),
                    color: statusColor,
                    isDark: isDark,
                    onPressed: isBatterySaver
                        ? null
                        : () {
                            const list = kAvailableThreadOptions;
                            final curIdx = list.indexOf(task.threadCount);
                            if (curIdx != -1 && curIdx < list.length - 1) {
                              triggerHaptic(settings);
                              _changeThreadCount(context, list[curIdx + 1]);
                            }
                          },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Column(
              children: List.generate(activeChunks.length, (index) {
                final chunkProgress = activeChunks[index].clamp(0.0, 1.0);
                final isDone = chunkProgress >= 1.0;

                return Padding(
                  padding: EdgeInsets.only(
                    bottom: index == activeChunks.length - 1 ? 0 : 9.0,
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 44,
                        child: Text(
                          isRtl ? 'ق${index + 1}' : 'CH ${index + 1}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.dataStyle(
                            isDark: isDark,
                            size: 11,
                            weight: FontWeight.w600,
                            color: mutedClr,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: ClipRRect(
                          borderRadius:
                              BorderRadius.circular(DmxTokens.radiusFull),
                          child: SizedBox(
                            height: DmxTokens.progressHeightMd,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                ColoredBox(color: trackBg),
                                FractionallySizedBox(
                                  alignment: AlignmentDirectional.centerStart,
                                  widthFactor: chunkProgress,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: statusColor,
                                      borderRadius: BorderRadius.circular(
                                        DmxTokens.radiusFull,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 40,
                        child: Text(
                          '${(chunkProgress * 100).toStringAsFixed(0)}%',
                          textAlign: isRtl ? TextAlign.left : TextAlign.right,
                          maxLines: 1,
                          style: AppTheme.dataStyle(
                            isDark: isDark,
                            size: 11,
                            weight: isDone ? FontWeight.w700 : FontWeight.w600,
                            color: (task.status == DownloadStatus.downloading ||
                                    isDone)
                                ? statusColor
                                : mutedClr,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ),
          ],
        ),
      ),
    );
  }
}

class _StreamProgressBar extends StatelessWidget {
  final String label;
  final IconData icon;
  final int downloaded;
  final int total;
  final double progress;
  final Color accentColor;
  final Color trackBg;
  final bool isDark;
  final bool isRtl;
  final Color mutedClr;

  const _StreamProgressBar({
    required this.label,
    required this.icon,
    required this.downloaded,
    required this.total,
    required this.progress,
    required this.accentColor,
    required this.trackBg,
    required this.isDark,
    required this.isRtl,
    required this.mutedClr,
  });

  @override
  Widget build(BuildContext context) {
    final percentStr = '${(progress * 100).toStringAsFixed(1)}%';
    final bytesStr = total > 0
        ? '${formatBytes(downloaded)} / ${formatBytes(total)}'
        : (downloaded > 0 ? formatBytes(downloaded) : '—');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 13, color: accentColor),
            const SizedBox(width: 5),
            Text(
              label,
              style: AppTheme.microLabel(
                isDark: isDark,
                color: accentColor,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                bytesStr,
                textAlign: isRtl ? TextAlign.left : TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.dataStyle(
                  isDark: isDark,
                  size: 11,
                  weight: FontWeight.w600,
                  color: mutedClr,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(DmxTokens.radiusFull),
                child: SizedBox(
                  height: DmxTokens.progressHeightMd,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(color: trackBg),
                      FractionallySizedBox(
                        alignment: AlignmentDirectional.centerStart,
                        widthFactor: progress.clamp(0.0, 1.0),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: accentColor,
                            borderRadius:
                                BorderRadius.circular(DmxTokens.radiusFull),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 46,
              child: Text(
                percentStr,
                textAlign: isRtl ? TextAlign.left : TextAlign.right,
                maxLines: 1,
                style: AppTheme.dataStyle(
                  isDark: isDark,
                  size: 11,
                  color: progress > 0 ? accentColor : mutedClr,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ChannelStepButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool isDark;
  final VoidCallback? onPressed;

  const _ChannelStepButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.isDark,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final disabled = onPressed == null;
    final resolvedColor = disabled ? AppTheme.disabledIcon(isDark) : color;

    return Semantics(
      button: true,
      enabled: !disabled,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: DmxTokens.touchTargetMin,
              minHeight: DmxTokens.touchTargetMin,
            ),
            child: Center(
              child: Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: disabled
                      ? AppTheme.disabledSurface(isDark)
                      : color.withValues(alpha: isDark ? 0.14 : 0.10),
                  borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                  border: Border.all(
                    color: disabled
                        ? AppTheme.hairlineBorder(isDark)
                        : color.withValues(alpha: isDark ? 0.30 : 0.24),
                    width: DmxTokens.borderThin,
                  ),
                ),
                child: Icon(icon, size: 16, color: resolvedColor),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Live transfer speed telemetry chart (DL + optional torrent UL).
class DetailsSpeedGraphPanel extends StatefulWidget {
  final DownloadTask task;
  final DownloadProvider provider;

  const DetailsSpeedGraphPanel({
    super.key,
    required this.task,
    required this.provider,
  });

  @override
  State<DetailsSpeedGraphPanel> createState() => _DetailsSpeedGraphPanelState();
}

class _DetailsSpeedGraphPanelState extends State<DetailsSpeedGraphPanel> {
  DateTime _lastUpdateTime = DateTime.fromMillisecondsSinceEpoch(0);
  List<FlSpot> _cachedDownloadSpots = const [];
  List<FlSpot> _cachedUploadSpots = const [];
  int _cachedMaxLen = 1;
  late final String _tickId = 'details_graph_${identityHashCode(this)}';

  @override
  void initState() {
    super.initState();
    _updateSpotsIfNeeded();
    TickManager.instance.registerTick(
      id: _tickId,
      interval: const Duration(seconds: 1),
      priority: TickPriority.normal,
      callback: (_) {
        if (!mounted) {
          TickManager.instance.unregisterTick(_tickId);
          return;
        }
        if (!PowerMonitor.screenOff && DownloadEngine.appInForeground) {
          setState(() {
            _updateSpotsIfNeeded(force: true);
          });
        }
      },
    );
  }

  @override
  void dispose() {
    TickManager.instance.unregisterTick(_tickId);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant DetailsSpeedGraphPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.task.speed != widget.task.speed ||
        oldWidget.task.status != widget.task.status) {
      _updateSpotsIfNeeded();
    }
  }

  void _updateSpotsIfNeeded({bool force = false}) {
    final now = DateTime.now();
    if (force ||
        now.difference(_lastUpdateTime) >= const Duration(milliseconds: 900) ||
        _cachedDownloadSpots.isEmpty) {
      _lastUpdateTime = now;
      final speedHistory = widget.provider.getSpeedHistory(widget.task.id);
      final uploadHistory =
          widget.provider.getUploadSpeedHistory(widget.task.id);
      final len = math.max(speedHistory.length, uploadHistory.length);

      List<FlSpot> align(List<double> h) => [
            for (var i = 0; i < h.length; i++)
              FlSpot((len - h.length + i).toDouble(), h[i]),
          ];

      var dlSpots = align(speedHistory);
      var ulSpots = align(uploadHistory);
      if (len == 1) {
        dlSpots = [
          FlSpot(0, speedHistory.isNotEmpty ? speedHistory[0] : 0),
          FlSpot(1, speedHistory.isNotEmpty ? speedHistory[0] : 0),
        ];
        ulSpots = [
          FlSpot(0, uploadHistory.isNotEmpty ? uploadHistory[0] : 0),
          FlSpot(1, uploadHistory.isNotEmpty ? uploadHistory[0] : 0),
        ];
      }

      _cachedDownloadSpots = dlSpots;
      _cachedUploadSpots = ulSpots;
      _cachedMaxLen = math.max(len, 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = Provider.of<SettingsProvider>(context);
    final isDark = settings.isDarkMode;
    final isAmoled = settings.isAmoledMode;
    final isRtl = L10n.isRtl(context);

    final primaryClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final mutedClr = AppTheme.textMutedOf(isDark);
    final borderClr = AppTheme.hairlineBorder(isDark, isAmoled: isAmoled);

    final isDownloading = widget.task.status == DownloadStatus.downloading;
    final isSeeding = widget.task.status == DownloadStatus.completed &&
        widget.task.isTorrent &&
        widget.task.seedingEnabled;

    final showUploadSpeed =
        widget.task.isTorrent && (isDownloading || isSeeding);
    final uploadSpeed = showUploadSpeed
        ? widget.provider.getTorrentUploadSpeed(widget.task.id)
        : 0.0;

    final downloadSpots = _cachedDownloadSpots;
    final uploadSpots = _cachedUploadSpots;
    final maxLen = _cachedMaxLen;

    return DmxCardShell(
      radius: DmxTokens.radiusLg,
      showRail: false,
      child: Padding(
        padding: const EdgeInsets.all(DmxTokens.spaceLg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 3,
                      height: 12,
                      decoration: BoxDecoration(
                        color: primaryClr,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        isRtl ? 'مخطط السرعة' : 'TRANSFER SPEED CHART',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.microLabel(
                          isDark: isDark,
                          color: textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _TelemetryRatePill(
                      label:
                          '${isRtl ? 'تحميل' : 'DL'}: ${formatBytes(widget.task.speed)}/s',
                      color: primaryClr,
                      isDark: isDark,
                    ),
                    if (showUploadSpeed)
                      _TelemetryRatePill(
                        label:
                            '${isRtl ? 'رفع' : 'UL'}: ${formatBytes(uploadSpeed)}/s',
                        color: violetClr,
                        isDark: isDark,
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 14),
            if ((!isDownloading && !isSeeding) || downloadSpots.isEmpty)
              Container(
                height: 124,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: AppTheme.panelBg(isDark, isAmoled: isAmoled),
                  borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                  border: Border.all(
                    color: borderClr,
                    width: DmxTokens.borderThin,
                  ),
                ),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      (isDownloading || isSeeding)
                          ? Icons.show_chart_rounded
                          : Icons.pause_circle_outline_rounded,
                      size: 16,
                      color: mutedClr,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        (isDownloading || isSeeding)
                            ? (isRtl
                                ? 'جاري تجميع البيانات...'
                                : 'AWAITING SPEED DATA...')
                            : (isRtl
                                ? 'محرك التنزيل غير نشط'
                                : 'TRANSFER ENGINE INACTIVE'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.microLabel(
                          isDark: isDark,
                          color: mutedClr,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else
              Container(
                height: 136,
                padding: const EdgeInsets.fromLTRB(8, 12, 10, 6),
                decoration: BoxDecoration(
                  color: AppTheme.panelBg(isDark, isAmoled: isAmoled),
                  borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                  border: Border.all(
                    color: borderClr,
                    width: DmxTokens.borderThin,
                  ),
                ),
                child: LineChart(
                  LineChartData(
                    gridData: FlGridData(
                      show: true,
                      drawVerticalLine: false,
                      getDrawingHorizontalLine: (_) => FlLine(
                        color: borderClr.withValues(alpha: 0.6),
                        strokeWidth: 0.6,
                        dashArray: const [4, 4],
                      ),
                    ),
                    titlesData: FlTitlesData(
                      show: true,
                      topTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false),
                      ),
                      bottomTitles: AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: 20,
                          interval: math.max(1.0, (maxLen / 4).floorToDouble()),
                          getTitlesWidget: (value, meta) {
                            final idx = value.toInt();
                            if (idx < 0 || idx >= maxLen) {
                              return const SizedBox.shrink();
                            }
                            final secAgo = maxLen - 1 - idx;
                            return Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                '${secAgo}s',
                                style: AppTheme.dataStyle(
                                  isDark: isDark,
                                  size: 11,
                                  weight: FontWeight.w500,
                                  color: mutedClr,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      rightTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false),
                      ),
                      leftTitles: const AxisTitles(
                        sideTitles: SideTitles(showTitles: false),
                      ),
                    ),
                    borderData: FlBorderData(show: false),
                    lineTouchData: LineTouchData(
                      enabled: true,
                      touchTooltipData: LineTouchTooltipData(
                        getTooltipColor: (_) => AppTheme.surfaceColor(
                          isDark,
                          isAmoled: isAmoled,
                          elevated: true,
                        ),
                        getTooltipItems: (touchedSpots) {
                          return touchedSpots.map((spot) {
                            final isDl = spot.barIndex == 0;
                            return LineTooltipItem(
                              '${isDl ? 'DL: ' : 'UL: '}${formatBytes(spot.y)}/s',
                              AppTheme.dataStyle(
                                isDark: isDark,
                                size: 11,
                                color: isDl ? primaryClr : violetClr,
                              ),
                            );
                          }).toList();
                        },
                      ),
                    ),
                    minX: 0,
                    maxX: maxLen > 1 ? maxLen.toDouble() - 1 : 1.0,
                    lineBarsData: [
                      LineChartBarData(
                        spots: downloadSpots,
                        isCurved: true,
                        preventCurveOverShooting: true,
                        color: primaryClr,
                        barWidth: 2.2,
                        isStrokeCapRound: true,
                        dotData: const FlDotData(show: false),
                        belowBarData: BarAreaData(
                          show: true,
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              primaryClr.withValues(
                                  alpha: isDark ? 0.22 : 0.16),
                              primaryClr.withValues(alpha: 0.0),
                            ],
                          ),
                        ),
                      ),
                      if (showUploadSpeed && uploadSpots.isNotEmpty)
                        LineChartBarData(
                          spots: uploadSpots,
                          isCurved: true,
                          preventCurveOverShooting: true,
                          color: violetClr,
                          barWidth: 2.0,
                          isStrokeCapRound: true,
                          dotData: const FlDotData(show: false),
                          belowBarData: BarAreaData(
                            show: true,
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                violetClr.withValues(
                                    alpha: isDark ? 0.16 : 0.12),
                                violetClr.withValues(alpha: 0.0),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TelemetryRatePill extends StatelessWidget {
  final String label;
  final Color color;
  final bool isDark;

  const _TelemetryRatePill({
    required this.label,
    required this.color,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(DmxTokens.radiusFull),
        border: Border.all(
          color: color.withValues(alpha: isDark ? 0.28 : 0.22),
          width: DmxTokens.borderThin,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: AppTheme.dataStyle(
              isDark: isDark,
              size: 11,
              weight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// Bandwidth throttling & torrent seeding controls card.
class DetailsBandwidthPanel extends StatefulWidget with HapticHelper {
  final DownloadTask task;
  final DownloadProvider provider;

  const DetailsBandwidthPanel({
    super.key,
    required this.task,
    required this.provider,
  });

  @override
  State<DetailsBandwidthPanel> createState() => _DetailsBandwidthPanelState();
}

class _DetailsBandwidthPanelState extends State<DetailsBandwidthPanel>
    with HapticHelper {
  int _lastSpeedLimitKbps = 500;

  DownloadTask get task => widget.task;
  DownloadProvider get provider => widget.provider;

  @override
  void initState() {
    super.initState();
    if (task.speedLimitKbps > 0) {
      _lastSpeedLimitKbps = task.speedLimitKbps;
    }
  }

  @override
  void didUpdateWidget(covariant DetailsBandwidthPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.task.speedLimitKbps > 0) {
      _lastSpeedLimitKbps = widget.task.speedLimitKbps;
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = Provider.of<SettingsProvider>(context);
    final isDark = settings.isDarkMode;
    final isAmoled = settings.isAmoledMode;
    final isRtl = L10n.isRtl(context);

    final blueClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final mutedClr = AppTheme.textMutedOf(isDark);
    final borderClr = AppTheme.hairlineBorder(isDark, isAmoled: isAmoled);
    final hasLimit = task.speedLimitKbps > 0;

    return DmxCardShell(
      radius: DmxTokens.radiusLg,
      showRail: false,
      child: Padding(
        padding: const EdgeInsets.all(DmxTokens.spaceLg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.speed_rounded, color: blueClr, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isRtl ? 'التحكم في سرعة التحميل' : 'BANDWIDTH CONTROLS',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.microLabel(
                      isDark: isDark,
                      color: textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.panelBg(isDark, isAmoled: isAmoled),
                borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                border:
                    Border.all(color: borderClr, width: DmxTokens.borderThin),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isRtl ? 'حد التحميل الأقصى' : 'SPEED LIMIT',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.microLabel(
                                isDark: isDark,
                                color: mutedClr,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              hasLimit
                                  ? '${task.speedLimitKbps} kbps (${(task.speedLimitKbps / 8).toStringAsFixed(1)} KB/s)'
                                  : (isRtl ? 'غير محدود' : 'UNLIMITED'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.dataStyle(
                                isDark: isDark,
                                size: 12.5,
                                color: hasLimit ? blueClr : mutedClr,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Switch(
                        value: hasLimit,
                        activeThumbColor: blueClr,
                        onChanged: (val) {
                          triggerHaptic(settings);
                          if (val) {
                            provider.updateTaskSpeedLimit(
                                task.id, _lastSpeedLimitKbps);
                          } else {
                            provider.updateTaskSpeedLimit(task.id, 0);
                          }
                        },
                      ),
                    ],
                  ),
                  if (hasLimit) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _BandwidthStepButton(
                            label: '-100 kbps',
                            accentColor: blueClr,
                            isDark: isDark,
                            onPressed: task.speedLimitKbps <= 100
                                ? null
                                : () {
                                    triggerHaptic(settings);
                                    final newVal = task.speedLimitKbps - 100;
                                    _lastSpeedLimitKbps = newVal;
                                    provider.updateTaskSpeedLimit(
                                        task.id, newVal);
                                  },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _BandwidthStepButton(
                            label: '+100 kbps',
                            accentColor: blueClr,
                            isDark: isDark,
                            onPressed: () {
                              triggerHaptic(settings);
                              final newVal = task.speedLimitKbps + 100;
                              _lastSpeedLimitKbps = newVal;
                              provider.updateTaskSpeedLimit(task.id, newVal);
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            if (task.isTorrent) ...[
              const SizedBox(height: 16),
              Divider(color: borderClr, height: 1, thickness: 0.8),
              const SizedBox(height: 14),
              Row(
                children: [
                  Icon(Icons.cloud_upload_outlined, color: violetClr, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isRtl ? 'مشاركة التورنت (Seeding)' : 'TORRENT SEEDING',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.microLabel(
                        isDark: isDark,
                        color: textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppTheme.panelBg(isDark, isAmoled: isAmoled),
                  borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                  border:
                      Border.all(color: borderClr, width: DmxTokens.borderThin),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isRtl ? 'تفعيل المشاركة' : 'SEEDING',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.microLabel(
                                  isDark: isDark,
                                  color: mutedClr,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                task.seedingEnabled
                                    ? (isRtl
                                        ? 'نشط عند الاكتمال'
                                        : 'ACTIVE ON COMPLETE')
                                    : (isRtl ? 'غير نشط' : 'DISABLED'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.dataStyle(
                                  isDark: isDark,
                                  size: 12.5,
                                  color: task.seedingEnabled
                                      ? violetClr
                                      : mutedClr,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Switch(
                          value: task.seedingEnabled,
                          activeThumbColor: violetClr,
                          onChanged: (val) {
                            triggerHaptic(settings);
                            provider.updateTaskSeeding(task.id, enabled: val);
                          },
                        ),
                      ],
                    ),
                    if (task.seedingEnabled) ...[
                      const SizedBox(height: 8),
                      Divider(color: borderClr, height: 1, thickness: 0.8),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  isRtl ? 'تقييد سرعة الرفع' : 'LIMIT UPLOAD',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.microLabel(
                                    isDark: isDark,
                                    color: mutedClr,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  task.seedingLimited
                                      ? '${task.seedingLimitKbps} KB/s'
                                      : (isRtl ? 'غير محدود' : 'UNLIMITED'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.dataStyle(
                                    isDark: isDark,
                                    size: 12.5,
                                    color: task.seedingLimited
                                        ? violetClr
                                        : mutedClr,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Switch(
                            value: task.seedingLimited,
                            activeThumbColor: violetClr,
                            onChanged: (val) {
                              triggerHaptic(settings);
                              provider.updateTaskSeeding(task.id, limited: val);
                            },
                          ),
                        ],
                      ),
                      if (task.seedingLimited) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: _BandwidthStepButton(
                                label: '-100 kbps',
                                accentColor: violetClr,
                                isDark: isDark,
                                onPressed: task.seedingLimitKbps <= 100
                                    ? null
                                    : () {
                                        triggerHaptic(settings);
                                        provider.updateTaskSeeding(
                                          task.id,
                                          limitKbps:
                                              task.seedingLimitKbps - 100,
                                        );
                                      },
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: _BandwidthStepButton(
                                label: '+100 kbps',
                                accentColor: violetClr,
                                isDark: isDark,
                                onPressed: () {
                                  triggerHaptic(settings);
                                  provider.updateTaskSeeding(
                                    task.id,
                                    limitKbps: task.seedingLimitKbps + 100,
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BandwidthStepButton extends StatelessWidget {
  final String label;
  final Color accentColor;
  final bool isDark;
  final VoidCallback? onPressed;

  const _BandwidthStepButton({
    required this.label,
    required this.accentColor,
    required this.isDark,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 40),
        foregroundColor: accentColor,
        disabledForegroundColor: AppTheme.disabledText(isDark),
        side: BorderSide(
          color: onPressed == null
              ? AppTheme.hairlineBorder(isDark)
              : accentColor.withValues(alpha: isDark ? 0.35 : 0.28),
          width: DmxTokens.borderThin,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
      onPressed: onPressed,
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontFamily: AppTheme.fontDisplay,
          fontWeight: FontWeight.w700,
          fontSize: 12,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

/// Torrent swarm status, lifetime stats dashboard, trackers & peers panel host.
class DetailsTorrentStatsPanel extends StatefulWidget {
  final DownloadTask task;
  final DownloadProvider provider;

  const DetailsTorrentStatsPanel({
    super.key,
    required this.task,
    required this.provider,
  });

  @override
  State<DetailsTorrentStatsPanel> createState() =>
      _DetailsTorrentStatsPanelState();
}

class _DetailsTorrentStatsPanelState extends State<DetailsTorrentStatsPanel> {
  bool _showTrackers = false;
  bool _showPeers = false;
  late final TrackerManager _trackerManager;
  List<PeerInfo> _livePeers = const [];
  Timer? _peersTimer;

  DownloadTask get task => widget.task;
  DownloadProvider get provider => widget.provider;

  int? get _resolvedTorrentId => TorrentIdResolver.resolve(
        widget.task,
        providerMap: widget.provider.providerTorrentIds,
      );

  @override
  void initState() {
    super.initState();
    _trackerManager = TrackerManager();
    final tid = _resolvedTorrentId ?? widget.task.torrentId ?? 0;
    if (tid > 0 && TorrentService.trackersSupported) {
      for (final nativeTr in TorrentService.getTrackers(tid)) {
        if (nativeTr.url.isNotEmpty) {
          _trackerManager.addTracker(tid, nativeTr.url, tier: nativeTr.tier);
        }
      }
    }
    if (widget.task.url.startsWith('magnet:')) {
      final uri = Uri.tryParse(widget.task.url);
      final trs = uri?.queryParametersAll['tr'] ?? [];
      for (final tr in trs) {
        if (tr.isNotEmpty) {
          _trackerManager.addTracker(tid, tr);
        }
      }
    }
    _trackerManager.autoAddDefaultsIfSparse(tid);
  }

  Future<void> _refreshPeers() async {
    final tid = _resolvedTorrentId;
    if (tid == null || !_showPeers || !mounted) return;
    try {
      final raw = await TorrentService.getPeers(tid);
      if (!mounted || !_showPeers) return;
      final mapped = raw
          .map(
            (p) => PeerInfo(
              ip: p.ip,
              port: p.port,
              client: p.client.isNotEmpty ? p.client : 'Unknown',
              country: '',
              progress: p.isSeed ? 1.0 : p.progress.clamp(0.0, 1.0),
              downloadSpeed: p.downloadSpeed.round(),
              uploadSpeed: p.uploadSpeed.round(),
              isSeed: p.isSeed,
              isEncrypted: p.isEncrypted,
              isOutgoing: p.isOutgoing,
              flags: [
                if (p.isSeed) 'S',
                if (p.isEncrypted) 'E',
                if (p.isOutgoing) 'O',
              ].join(),
            ),
          )
          .toList(growable: false);
      setState(() => _livePeers = mapped);
    } catch (_) {}
  }

  void _togglePeers() {
    setState(() => _showPeers = !_showPeers);
    _peersTimer?.cancel();
    _peersTimer = null;
    if (_showPeers) {
      unawaited(_refreshPeers());
      _peersTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(_refreshPeers()),
      );
    }
  }

  @override
  void dispose() {
    _peersTimer?.cancel();
    _trackerManager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = Provider.of<SettingsProvider>(context);
    final isDark = settings.isDarkMode;
    final isAmoled = settings.isAmoledMode;
    final isRtl = L10n.isRtl(context);

    final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final blueClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    final amberClr = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
    final cyanClr = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final mutedClr = AppTheme.textMutedOf(isDark);

    final swarm = provider.getTorrentSwarm(task.id);
    final seeds = swarm.connectedSeeds;
    final peers = swarm.connectedPeers;

    final isActive = task.status == DownloadStatus.downloading;
    final isSeeding = task.status == DownloadStatus.completed &&
        task.isTorrent &&
        task.seedingEnabled;

    final dlSpeed = task.speed;
    final ulSpeed =
        task.isTorrent ? provider.getTorrentUploadSpeed(task.id) : 0.0;

    final torrentId = TorrentIdResolver.resolve(
      task,
      providerMap: provider.providerTorrentIds,
    );
    final stats = torrentId != null
        ? provider.providerLatestTorrentStats[torrentId]
        : null;

    return DmxCardShell(
      accent: violetClr,
      radius: DmxTokens.radiusLg,
      showRail: false,
      child: Padding(
        padding: const EdgeInsets.all(DmxTokens.spaceLg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 3,
                  height: 12,
                  decoration: BoxDecoration(
                    color: violetClr,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isRtl ? 'حالة اتصال التورنت' : 'TORRENT CONNECTION STATUS',
                    style: AppTheme.microLabel(
                      isDark: isDark,
                      color: textSecondary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                TorrentHealthIndicator(
                  seeds: seeds,
                  peers: peers,
                  availability: swarm.availability > 0
                      ? swarm.availability
                      : (stats?.distributedCopies ?? 1.0),
                  distributedCopies: swarm.availability > 0
                      ? swarm.availability
                      : (stats?.distributedCopies ?? 1.0),
                  downloadRate: dlSpeed,
                  isDark: isDark,
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (isActive || isSeeding) ...[
              Row(
                children: [
                  if (isActive)
                    Expanded(
                      child: _SwarmStatCell(
                        icon: Icons.download_rounded,
                        color: blueClr,
                        label: isRtl ? 'تحميل' : 'DOWN',
                        value: '${formatBytes(dlSpeed)}/s',
                        isDark: isDark,
                        isAmoled: isAmoled,
                      ),
                    ),
                  if (isActive) const SizedBox(width: 8),
                  Expanded(
                    child: _SwarmStatCell(
                      icon: Icons.upload_rounded,
                      color: violetClr,
                      label: isRtl ? 'رفع' : 'UP',
                      value: '${formatBytes(ulSpeed)}/s',
                      isDark: isDark,
                      isAmoled: isAmoled,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            if (isActive &&
                (task.resolvedFileSize > 0 || task.downloadedBytes > 0)) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(DmxTokens.radiusFull),
                child: LinearProgressIndicator(
                  value: task.torrentOverallPercent.clamp(0.0, 1.0),
                  minHeight: DmxTokens.progressHeightMd,
                  backgroundColor: isDark
                      ? (isAmoled
                          ? AppTheme.amoledBorder
                          : AppTheme.borderSubtle)
                      : AppTheme.lightBgSunken,
                  valueColor: AlwaysStoppedAnimation<Color>(blueClr),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${(task.torrentOverallPercent * 100).toStringAsFixed(1)}%',
                    style: AppTheme.dataStyle(
                      isDark: isDark,
                      size: 11.5,
                      color: blueClr,
                    ),
                  ),
                  if (task.totalPieces != null && task.totalPieces! > 0)
                    Flexible(
                      child: Text(
                        TorrentService.fileProgressSupported
                            ? '${task.completedPieces ?? 0}/${task.totalPieces} pieces'
                            : '~${task.completedPieces ?? 0}/${task.totalPieces} pieces (est.)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.dataStyle(
                          isDark: isDark,
                          size: 11,
                          weight: FontWeight.w500,
                          color: mutedClr,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            Row(
              children: [
                Expanded(
                  child: _SwarmStatCell(
                    icon: Icons.upload_outlined,
                    color: greenClr,
                    label: isRtl ? 'المصادر' : 'SEEDS',
                    value: '$seeds',
                    isDark: isDark,
                    isAmoled: isAmoled,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _SwarmStatCell(
                    icon: Icons.people_outline,
                    color: amberClr,
                    label: isRtl ? 'النظراء' : 'PEERS',
                    value: '$peers',
                    isDark: isDark,
                    isAmoled: isAmoled,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _SwarmStatCell(
                    icon: Icons.storage_outlined,
                    color: mutedClr,
                    label: isRtl ? 'المنقول' : 'XFER',
                    value: (stats != null && stats.totalDone > 0)
                        ? formatBytes(stats.totalDone)
                        : task.downloadedSizeFormatted,
                    isDark: isDark,
                    isAmoled: isAmoled,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TorrentStatsDashboard(
              task: task,
              stats: stats,
              isDark: isDark,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () =>
                        setState(() => _showTrackers = !_showTrackers),
                    icon: Icon(
                      _showTrackers ? Icons.expand_less : Icons.add_link,
                      size: 15,
                      color: amberClr,
                    ),
                    label: Text(
                      _showTrackers
                          ? (isRtl ? 'إخفاء المتتبعات' : 'Hide Trackers')
                          : (isRtl ? 'إدارة المتتبعات' : 'Trackers Panel'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AppTheme.fontDisplay,
                        fontWeight: FontWeight.w600,
                        fontSize: 11.5,
                        color: amberClr,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 42),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      side: BorderSide(
                        color: amberClr.withValues(alpha: isDark ? 0.34 : 0.28),
                        width: DmxTokens.borderThin,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _togglePeers,
                    icon: Icon(
                      _showPeers
                          ? Icons.expand_less
                          : Icons.people_alt_outlined,
                      size: 15,
                      color: blueClr,
                    ),
                    label: Text(
                      _showPeers
                          ? (isRtl ? 'إخفاء الأقران' : 'Hide Peers')
                          : (isRtl ? 'تفاصيل الأقران' : 'Peers Panel'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AppTheme.fontDisplay,
                        fontWeight: FontWeight.w600,
                        fontSize: 11.5,
                        color: blueClr,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 42),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      side: BorderSide(
                        color: blueClr.withValues(alpha: isDark ? 0.34 : 0.28),
                        width: DmxTokens.borderThin,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (torrentId != null) ...[
              if (TorrentService.webSeedsSupported ||
                  TorrentService.proxySupported ||
                  TorrentService.sslSupported) ...[
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () =>
                        TorrentAdvancedSettingsSheet.show(context, torrentId),
                    icon: Icon(Icons.tune_rounded, size: 15, color: cyanClr),
                    label: Text(
                      isRtl
                          ? 'إعدادات متقدمة (Web Seeds / Proxy / SSL)'
                          : 'Advanced Controls (Web Seeds / Proxy / SSL)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AppTheme.fontDisplay,
                        fontWeight: FontWeight.w600,
                        fontSize: 11.5,
                        color: cyanClr,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 42),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      side: BorderSide(
                        color: cyanClr.withValues(alpha: isDark ? 0.34 : 0.28),
                        width: DmxTokens.borderThin,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                      ),
                    ),
                  ),
                ),
              ],
              if (_showTrackers) ...[
                const SizedBox(height: 12),
                TrackerPanel(
                  torrentId: torrentId,
                  trackerManager: _trackerManager,
                ),
              ],
              if (_showPeers) ...[
                const SizedBox(height: 12),
                PeerPanel(
                  torrentId: torrentId,
                  isDark: isDark,
                  peers: _livePeers,
                  swarm: swarm,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _SwarmStatCell extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String value;
  final bool isDark;
  final bool isAmoled;

  const _SwarmStatCell({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
    required this.isDark,
    required this.isAmoled,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: AppTheme.panelBg(isDark, isAmoled: isAmoled),
        borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
        border: Border.all(
          color: AppTheme.hairlineBorder(isDark, isAmoled: isAmoled),
          width: DmxTokens.borderThin,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 13, color: color),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.microLabel(
                    isDark: isDark,
                    color: AppTheme.textMutedOf(isDark),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              value,
              maxLines: 1,
              style: AppTheme.dataStyle(
                isDark: isDark,
                size: 13,
                weight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Selector-backed wrapper connecting [TorrentFilesPanel] with disk-verified
/// file state, cached native fallback, and safe single-file deletion.
class DetailsTorrentFilesSection extends StatelessWidget with HapticHelper {
  final DownloadTask task;
  final DownloadProvider provider;
  final SettingsProvider settings;

  const DetailsTorrentFilesSection({
    super.key,
    required this.task,
    required this.provider,
    required this.settings,
  });

  Future<void> _deleteSingleTorrentFile(
    BuildContext context,
    int fileIndex,
    String fileName,
  ) async {
    final isDark = settings.isDarkMode;
    final isAmoled = settings.isAmoledMode;
    final isRtl = L10n.isRtl(context);
    final redClr = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;

    final confirm = await showDetailsDeleteTorrentFileSheet(
      context: context,
      fileName: fileName,
      isDark: isDark,
      isAmoled: isAmoled,
    );
    if (confirm != true) return;

    try {
      final relPath = task.torrentFiles![fileIndex]['name'] as String? ?? '';
      if (relPath.isNotEmpty) {
        final normalizedSave = p.normalize(p.absolute(task.savePath));
        final fullPath = p.normalize(p.absolute(task.savePath, relPath));
        if (!p.isWithin(normalizedSave, fullPath) &&
            !p.equals(fullPath, normalizedSave)) {
          debugPrint(
            '[Security] _deleteSingleTorrentFile: blocked path traversal '
            'attempt. relPath="$relPath", resolved="$fullPath", '
            'savePath="$normalizedSave"',
          );
          if (context.mounted) {
            final isRtlLocal = L10n.isRtl(context);
            ThemedSnackbar.show(
              context,
              message: isRtlLocal
                  ? 'مسار الملف غير صالح — رُفض الحذف'
                  : 'Invalid file path — deletion rejected',
              color: redClr,
              icon: Icons.warning_amber_rounded,
              isDarkMode: isDark,
            );
          }
          return;
        }
        final file = File(fullPath);
        if (await file.exists()) {
          await file.delete();
        }
      }
      final updatedFiles = List<Map<String, dynamic>>.from(task.torrentFiles!);
      updatedFiles[fileIndex] = {
        ...updatedFiles[fileIndex],
        'selected': false,
        'priority': 0,
        'downloadedBytes': 0,
      };
      await provider.updateTorrentTaskFiles(task.id, updatedFiles);
      if (context.mounted) {
        ThemedSnackbar.show(
          context,
          message: isRtl ? 'تم حذف الملف' : 'File deleted from disk',
          color: redClr,
          icon: Icons.delete_forever_outlined,
          isDarkMode: isDark,
        );
      }
    } catch (e) {
      debugPrint('Failed to delete single torrent file: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Selector<DownloadProvider, List<Map<String, dynamic>>?>(
      selector: (_, p) =>
          p.taskById(task.id)?.torrentFiles ?? task.torrentFiles,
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
              p['priority'] != n['priority'] ||
              p['length'] != n['length'] ||
              p['name'] != n['name'] ||
              p['isComplete'] != n['isComplete']) {
            return true;
          }
        }
        return false;
      },
      builder: (context, dynamicTorrentFiles, _) {
        final currentTask = provider.taskById(task.id) ?? task;
        if (!currentTask.isTorrent) {
          return const SizedBox.shrink();
        }
        final List<Map<String, dynamic>> files =
            List<Map<String, dynamic>>.from(
          dynamicTorrentFiles ?? currentTask.torrentFiles ?? const [],
        );
        final bool hasNoRealLengths = files.isEmpty ||
            files.every((f) =>
                ((f['length'] as num?)?.toInt() ??
                    (f['size'] as num?)?.toInt() ??
                    0) <=
                0);
        if (hasNoRealLengths) {
          final tid = task.torrentId ??
              TorrentIdResolver.resolve(
                task,
                providerMap: provider.providerTorrentIds,
              );
          if (tid != null) {
            try {
              final nativeFiles = cachedDetailsNativeFiles(tid);
              if (nativeFiles.isNotEmpty) {
                files
                  ..clear()
                  ..addAll(
                    nativeFiles.map((f) {
                      final dl =
                          f.safeDownloadedBytes < 0 ? 0 : f.safeDownloadedBytes;
                      return <String, dynamic>{
                        'name': f.name,
                        'length': f.size,
                        'downloadedBytes': dl,
                        'selected': f.selected,
                        'priority': f.priority,
                        'progress':
                            f.size > 0 ? (dl / f.size).clamp(0.0, 1.0) : 0.0,
                        'isComplete': f.size > 0 && dl >= f.size,
                        'progressEstimated': false,
                      };
                    }),
                  );
              }
            } catch (_) {}
          }
        }

        final isDark = settings.isDarkMode;
        final isRtl = L10n.isRtl(context);
        final isDownloading = currentTask.status == DownloadStatus.downloading;

        return TorrentFilesPanel(
          torrentFiles: files,
          isDark: isDark,
          isRtl: isRtl,
          isDownloading: isDownloading,
          cycleState: currentTask.cycleState,
          onSelectAll: () {
            triggerHaptic(settings);
            final updatedFiles = List<Map<String, dynamic>>.from(files);
            for (var i = 0; i < updatedFiles.length; i++) {
              final current = updatedFiles[i];
              final length = (current['length'] as num?)?.toInt() ?? 0;
              final wasSelected = isTorrentFileSelected(current);
              final currentDl =
                  (current['downloadedBytes'] as num?)?.toInt() ?? 0;
              final isComplete = wasSelected &&
                  length > 0 &&
                  currentDl >= length &&
                  current['isComplete'] == true;
              updatedFiles[i] = {
                ...current,
                'selected': true,
                'priority': 4,
                if (!isComplete) ...{
                  'downloadedBytes':
                      (wasSelected && currentDl > 0) ? currentDl : 0,
                  'progress': (wasSelected && length > 0 && currentDl > 0)
                      ? (currentDl / length).clamp(0.0, 1.0)
                      : 0.0,
                  'isComplete': false,
                  'progressEstimated': false,
                },
              };
            }
            unawaited(
              provider
                  .updateTorrentTaskFiles(currentTask.id, updatedFiles)
                  .catchError((e) {
                LoggingService.logger('DetailsScreen').warning(
                  '[DetailsScreen] selecting all torrent files failed',
                  e,
                );
              }),
            );
          },
          onDeselectAll: () {
            triggerHaptic(settings);
            final updatedFiles = List<Map<String, dynamic>>.from(files);
            for (var i = 0; i < updatedFiles.length; i++) {
              updatedFiles[i] = {
                ...updatedFiles[i],
                'selected': false,
                'priority': 0,
                'downloadedBytes': 0,
                'progress': 0.0,
                'isComplete': false,
                'progressEstimated': false,
              };
            }
            unawaited(
              provider
                  .updateTorrentTaskFiles(currentTask.id, updatedFiles)
                  .catchError((e) {
                LoggingService.logger('DetailsScreen').warning(
                  '[DetailsScreen] deselecting all torrent files failed',
                  e,
                );
              }),
            );
          },
          onFileToggle: (index, val) {
            triggerHaptic(settings);
            final updatedFiles = List<Map<String, dynamic>>.from(files);
            final current = files[index];
            final length = (current['length'] as num?)?.toInt() ?? 0;
            final wasSelected = isTorrentFileSelected(current);
            final currentDl =
                (current['downloadedBytes'] as num?)?.toInt() ?? 0;
            final isComplete = val &&
                wasSelected &&
                length > 0 &&
                currentDl >= length &&
                current['isComplete'] == true;
            updatedFiles[index] = {
              ...current,
              'selected': val,
              'priority': val ? 4 : 0,
              if (!val) ...{
                'downloadedBytes': 0,
                'progress': 0.0,
                'isComplete': false,
                'progressEstimated': false,
              } else if (!isComplete) ...{
                'downloadedBytes':
                    (wasSelected && currentDl > 0) ? currentDl : 0,
                'progress': (wasSelected && length > 0 && currentDl > 0)
                    ? (currentDl / length).clamp(0.0, 1.0)
                    : 0.0,
                'isComplete': false,
                'progressEstimated': false,
              },
            };
            provider.updateTorrentTaskFiles(currentTask.id, updatedFiles);
          },
          onPriorityChanged: (index, newPriority) {
            triggerHaptic(settings);
            final updatedFiles = List<Map<String, dynamic>>.from(files);
            updatedFiles[index] = {
              ...files[index],
              'priority': newPriority,
            };
            provider.updateTorrentTaskFiles(currentTask.id, updatedFiles);
          },
          onDeleteFile: (index, name) {
            triggerHaptic(settings);
            _deleteSingleTorrentFile(context, index, name);
          },
        );
      },
    );
  }
}
