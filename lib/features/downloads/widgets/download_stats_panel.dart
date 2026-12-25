import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../../core/app_theme.dart';
import '../../../../core/utils/file_utils.dart';
import '../../../../core/utils/haptic_helper.dart';
import '../../../../core/utils/localization.dart';
import '../../../../shared/design/dmx_design.dart';
import '../../../../shared/design/dmx_tokens.dart';
import '../../settings/provider/settings_provider.dart';
import '../provider/download_provider.dart';
import 'filter_chips_bar.dart';

class DownloadStatsPanel extends StatelessWidget with HapticHelper {
  const DownloadStatsPanel({super.key});

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Selector<SettingsProvider,
          ({bool isDark, bool isAmoled, bool classicUi})>(
        selector: (_, settings) => (
          isDark: settings.isDarkMode,
          isAmoled: settings.isAmoledMode,
          classicUi: settings.classicUi,
        ),
        builder: (context, settingsState, _) {
          final isDark = settingsState.isDark;
          final isAmoled = settingsState.isAmoled;
          final violetClr =
              isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
          final greenClr =
              isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
          final redClr = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
          final amberClr =
              isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
          final secClr =
              isDark ? AppTheme.textSecondary : AppTheme.lightTextSecondary;
          final mutedClr =
              isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
          final dividerClr = AppTheme.hairlineBorder(
            isDark,
            isAmoled: isAmoled,
          ).withValues(alpha: 0.65);

          return Selector<DownloadProvider, _StatsData>(
            selector: (_, p) => _StatsData(
              speed: p.currentDownloadSpeedFormatted,
              active: p.downloadingTasksCount,
              queued: p.queuedTasksCount,
              completed: p.completedTasksCount,
              failed: p.failedTasksCount,
              paused: p.pausedTasksCount,
              totalBytes: p.totalDownloadedBytes,
              hasActive:
                  p.downloadingTasksCount > 0 || p.queuedTasksCount > 0,
              statusFilter: p.statusFilter,
              accent: getActiveFilterColor(p, isDark),
            ),
            builder: (context, data, _) {
              final accentClr = data.accent;
              final statusColor = data.hasActive ? greenClr : mutedClr;
              final statusLabel = data.hasActive
                  ? L10n.of(context, 'stats_active_short')
                  : 'IDLE';

              void toggleFilter(String target) {
                triggerHaptic(context.read<SettingsProvider>());
                final p = context.read<DownloadProvider>();
                p.setStatusFilter(
                  p.statusFilter == target ? 'All' : target,
                );
              }

              return DmxCardShell(
                accent: data.hasActive ? accentClr : null,
                showRail: false,
                radius: DmxTokens.radiusXl,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Top telemetry row: Aggregate speed + Total data + Action
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: DmxTokens.spaceSm,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      L10n.of(context, 'stats_total_speed')
                                          .toUpperCase(),
                                      style: TextStyle(
                                        color: mutedClr,
                                        fontFamily: AppTheme.fontDisplay,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        letterSpacing: 0.7,
                                      ),
                                    ),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 5,
                                          height: 5,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: statusColor.withValues(
                                              alpha: data.hasActive ? 1.0 : 0.6,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 5),
                                        Text(
                                          statusLabel.toUpperCase(),
                                          style: TextStyle(
                                            color: statusColor,
                                            fontFamily: AppTheme.fontDisplay,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                            letterSpacing: 0.4,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.baseline,
                                  textBaseline: TextBaseline.alphabetic,
                                  children: [
                                    Flexible(
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        child: Text(
                                          data.speed,
                                          style: Theme.of(context)
                                              .textTheme
                                              .displayMedium
                                              ?.copyWith(
                                            fontSize: 22,
                                            fontWeight: FontWeight.w800,
                                            color: data.hasActive
                                                ? accentClr
                                                : AppTheme.textPrimaryOf(
                                                    isDark,
                                                  ),
                                            letterSpacing: -0.4,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (data.totalBytes > 0) ...[
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          formatBytes(
                                            data.totalBytes.toDouble(),
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTheme.dataStyle(
                                            isDark: isDark,
                                            size: 11,
                                            weight: FontWeight.w600,
                                            color: secClr,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: DmxTokens.spaceMd),
                          _ToggleAllActionButton(
                            hasActive: data.hasActive,
                            activeColor: redClr,
                            idleColor: greenClr,
                            isDark: isDark,
                            onTap: () {
                              triggerHaptic(context.read<SettingsProvider>());
                              context
                                  .read<DownloadProvider>()
                                  .toggleStartStopAll();
                            },
                          ),
                        ],
                      ),

                      const SizedBox(height: 12),
                      Divider(color: dividerClr, height: 1.0),
                      const SizedBox(height: 8),

                      // Clean borderless 4-column telemetry strip
                      Row(
                        children: [
                          Expanded(
                            child: _MetricTile(
                              title: L10n.of(context, 'stats_active_short'),
                              value: '${data.active}',
                              color: accentClr,
                              isDark: isDark,
                              isSelected: data.statusFilter == 'Downloading',
                              onTap: () => toggleFilter('Downloading'),
                            ),
                          ),
                          _MetricDivider(color: dividerClr),
                          Expanded(
                            child: _MetricTile(
                              title: L10n.of(context, 'stats_queued_short'),
                              value: '${data.queued}',
                              color: violetClr,
                              isDark: isDark,
                              isSelected: data.statusFilter == 'Queued',
                              onTap: () => toggleFilter('Queued'),
                            ),
                          ),
                          _MetricDivider(color: dividerClr),
                          Expanded(
                            child: _MetricTile(
                              title: L10n.of(context, 'stats_paused_short'),
                              value: '${data.paused}',
                              color: amberClr,
                              isDark: isDark,
                              isSelected: data.statusFilter == 'Paused',
                              onTap: () => toggleFilter('Paused'),
                            ),
                          ),
                          _MetricDivider(color: dividerClr),
                          Expanded(
                            child: _MetricTile(
                              title: L10n.of(context, 'stats_failed_short'),
                              value: '${data.failed}',
                              color: redClr,
                              isDark: isDark,
                              isSelected: data.statusFilter == 'Failed',
                              onTap: () => toggleFilter('Failed'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _ToggleAllActionButton extends StatelessWidget {
  final bool hasActive;
  final Color activeColor;
  final Color idleColor;
  final bool isDark;
  final VoidCallback onTap;

  const _ToggleAllActionButton({
    required this.hasActive,
    required this.activeColor,
    required this.idleColor,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = hasActive ? activeColor : idleColor;
    final label = hasActive
        ? L10n.of(context, 'pause_all_btn')
        : L10n.of(context, 'resume_all_btn');

    return Semantics(
      button: true,
      label: label,
      child: Tooltip(
        message: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Container(
              width: DmxTokens.touchTargetMin,
              height: DmxTokens.touchTargetMin,
              decoration: BoxDecoration(
                color: color.withValues(alpha: isDark ? 0.14 : 0.11),
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(
                hasActive ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: color,
                size: 22,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MetricDivider extends StatelessWidget {
  final Color color;
  const _MetricDivider({required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 24,
      margin: const EdgeInsets.symmetric(horizontal: 2),
      color: color,
    );
  }
}

class _MetricTile extends StatelessWidget {
  final String title;
  final String value;
  final Color color;
  final bool isDark;
  final bool isSelected;
  final VoidCallback? onTap;

  const _MetricTile({
    required this.title,
    required this.value,
    required this.color,
    required this.isDark,
    this.isSelected = false,
    this.onTap,
  });

  String _formatLabel(String raw) {
    if (raw.length > 1 &&
        raw == raw.toUpperCase() &&
        raw != raw.toLowerCase()) {
      return raw[0].toUpperCase() + raw.substring(1).toLowerCase();
    }
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final isZero = value == '0';
    final primaryClr =
        isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary;
    final mutedClr = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
    final labelClr =
        isDark ? AppTheme.textSecondary : AppTheme.lightTextSecondary;
    final displayTitle = _formatLabel(title);

    final tileBg = isSelected
        ? color.withValues(alpha: isDark ? 0.16 : 0.12)
        : Colors.transparent;

    return Semantics(
      button: onTap != null,
      selected: isSelected,
      container: true,
      label: '$displayTitle: $value',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
          child: AnimatedContainer(
            duration: AppTheme.motionFast,
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            decoration: BoxDecoration(
              color: tileBg,
              borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isZero && !isSelected
                            ? mutedClr.withValues(alpha: 0.40)
                            : color,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          value,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            fontFamily: AppTheme.fontDisplay,
                            color: isSelected
                                ? color
                                : (isZero ? mutedClr : primaryClr),
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  displayTitle,
                  style: TextStyle(
                    color: isSelected ? color : (isZero ? mutedClr : labelClr),
                    fontSize: 11,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    fontFamily: AppTheme.fontBody,
                  ),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StatsData {
  final String speed;
  final int active;
  final int queued;
  final int completed;
  final int failed;
  final int paused;
  final int totalBytes;
  final bool hasActive;
  final String statusFilter;
  final Color accent;

  const _StatsData({
    required this.speed,
    required this.active,
    required this.queued,
    required this.completed,
    required this.failed,
    required this.paused,
    required this.totalBytes,
    required this.hasActive,
    required this.statusFilter,
    required this.accent,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _StatsData &&
          runtimeType == other.runtimeType &&
          speed == other.speed &&
          active == other.active &&
          queued == other.queued &&
          completed == other.completed &&
          failed == other.failed &&
          paused == other.paused &&
          totalBytes == other.totalBytes &&
          hasActive == other.hasActive &&
          statusFilter == other.statusFilter &&
          accent == other.accent;

  @override
  int get hashCode => Object.hash(
        speed,
        active,
        queued,
        completed,
        failed,
        paused,
        totalBytes,
        hasActive,
        statusFilter,
        accent,
      );
}
