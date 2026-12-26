part of 'download_card.dart';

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
    final isDark = context.select<SettingsProvider, bool>((s) => s.isDarkMode);
    final provider = context.read<DownloadProvider>();
    final statusColor = getEffectiveCardAccent(task, provider, isDark);
    final mutedClr = AppTheme.textMutedOf(isDark);

    final isSmallScreen = MediaQuery.sizeOf(context).width < 360;
    final horizPadding = isSmallScreen ? 10.0 : (compact ? 12.0 : 14.0);
    final vertPadding = isSmallScreen ? 9.0 : (compact ? 8.0 : 11.0);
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
            mainAxisSize: MainAxisSize.min,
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
              if (task.status != DownloadStatus.downloading &&
                  task.status != DownloadStatus.completed &&
                  task.pauseReason == PauseReason.urlExpired &&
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
                      icon: const Icon(Icons.refresh_rounded, size: 15),
                      label: Text(
                        L10n.isRtl(context)
                            ? 'تحديث رابط التحميل'
                            : 'Refresh download link',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onPressed: () {
                        context.read<DownloadProvider>().startLinkRefresh(
                              taskId: task.id,
                              fileName: task.fileName,
                              pageUrl: task.downloadPageUrl!,
                            );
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

