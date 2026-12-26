import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_design.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/dmx_bottom_sheet.dart';
import '../../../shared/widgets/themed_snackbar.dart';
import '../../settings/provider/settings_provider.dart';
import '../models/download_task.dart';
import '../provider/download_provider.dart';

/// Modal bottom sheet allowing users to perform bulk actions on selected tasks.
enum BatchAction { pause, resume, delete, changeCategory }

class BatchOperationsSheet extends StatefulWidget {
  final List<String> selectedTaskIds;
  final BatchAction? initialAction;
  final VoidCallback? onCompleted;

  const BatchOperationsSheet({
    super.key,
    required this.selectedTaskIds,
    this.initialAction,
    this.onCompleted,
  });

  static Future<void> show(
    BuildContext context, {
    required List<String> selectedTaskIds,
    BatchAction? initialAction,
    VoidCallback? onCompleted,
  }) {
    return showDmxModalBottomSheet<void>(
      context: context,
      builder: (ctx) => BatchOperationsSheet(
        selectedTaskIds: selectedTaskIds,
        initialAction: initialAction,
        onCompleted: onCompleted,
      ),
    );
  }

  @override
  State<BatchOperationsSheet> createState() => _BatchOperationsSheetState();
}

class _BatchOperationsSheetState extends State<BatchOperationsSheet> {
  bool _deleteFiles = false;
  bool _isSubmitting = false;
  String? _errorMessage;
  Future<void> Function()? _lastFailedAction;

  Future<void> _runBatchAction({
    required Future<void> Function() action,
    required String successMessage,
    required bool isDark,
    bool destructive = false,
  }) async {
    if (_isSubmitting) return;
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });
    final navigator = Navigator.of(context);
    final settings = context.read<SettingsProvider>();
    try {
      if (destructive) {
        HapticHelper.heavyImpact(settings);
      } else {
        HapticHelper.mediumImpact(settings);
      }
      await action();
      if (!mounted) return;
      ThemedSnackbar.success(context, successMessage, isDarkMode: isDark);
      navigator.pop();
      widget.onCompleted?.call();
    } catch (e) {
      debugPrint('[BatchOperations] Action failed: $e');
      if (mounted) {
        setState(() {
          _errorMessage = e.toString().replaceFirst('Exception: ', '');
          _lastFailedAction = () => _runBatchAction(
                action: action,
                successMessage: successMessage,
                isDark: isDark,
                destructive: destructive,
              );
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.selectedTaskIds.isEmpty) {
      return const SizedBox.shrink();
    }

    final isDark = context.select<SettingsProvider, bool>((s) => s.isDarkMode);
    final provider = context.read<DownloadProvider>();
    final count = widget.selectedTaskIds.length;

    final selectedIdSet = widget.selectedTaskIds.toSet();
    int activeCount = 0;
    int pausedCount = 0;
    int failedCount = 0;
    for (final task in provider.tasks) {
      if (!selectedIdSet.contains(task.id)) continue;
      if (task.status == DownloadStatus.downloading ||
          task.status == DownloadStatus.queued) {
        activeCount++;
      } else if (task.status == DownloadStatus.paused) {
        pausedCount++;
      } else if (task.status == DownloadStatus.failed) {
        failedCount++;
      }
    }

    final summaryParts = <String>[
      if (activeCount > 0) '$activeCount active',
      if (pausedCount > 0) '$pausedCount paused',
      if (failedCount > 0) '$failedCount failed',
    ];
    final subtitle = summaryParts.isNotEmpty
        ? summaryParts.join(' · ')
        : '$count items ready for batch action';

    final accent = AppTheme.accent(isDark);
    final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final amberClr = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
    final blueClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final redClr = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);

    final showResume = widget.initialAction == null ||
        widget.initialAction == BatchAction.resume;
    final showPause = widget.initialAction == null ||
        widget.initialAction == BatchAction.pause;
    final showCategory = widget.initialAction == null ||
        widget.initialAction == BatchAction.changeCategory;
    final showDelete = widget.initialAction == null ||
        widget.initialAction == BatchAction.delete;

    final resumableCount = pausedCount + failedCount;

    return DmxSheetContainer(
      isDark: isDark,
      accentColor: widget.initialAction == BatchAction.delete ? redClr : accent,
      scrollable: true,
      header: DmxSheetHeader(
        title: L10n.of(context, 'selected_count', args: {'count': count}),
        subtitle: subtitle,
        icon: Icons.checklist_rtl_rounded,
        accentColor:
            widget.initialAction == BatchAction.delete ? redClr : accent,
        isDark: isDark,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_isSubmitting) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
              child: LinearProgressIndicator(
                key: const ValueKey('batch_ops_loading_indicator'),
                minHeight: 3,
                color: accent,
                backgroundColor: accent.withValues(alpha: 0.16),
              ),
            ),
            const SizedBox(height: DmxTokens.spaceSm),
          ],
          if (_errorMessage != null) ...[
            Container(
              key: const ValueKey('batch_ops_error_banner'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: redClr.withValues(alpha: isDark ? 0.14 : 0.08),
                borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                border: Border.all(
                  color: redClr.withValues(alpha: 0.35),
                  width: DmxTokens.borderThin,
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.error_outline_rounded, color: redClr, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _errorMessage!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: AppTheme.fontBody,
                        fontSize: 12,
                        color: textPrimary,
                      ),
                    ),
                  ),
                  if (_lastFailedAction != null) ...[
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: _isSubmitting ? null : _lastFailedAction,
                      child: Text(
                        L10n.of(context, 'retry_btn'),
                        style: TextStyle(
                          fontFamily: AppTheme.fontDisplay,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: redClr,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: DmxTokens.spaceSm),
          ],
          AbsorbPointer(
            absorbing: _isSubmitting,
            child: Opacity(
              opacity: _isSubmitting ? 0.6 : 1.0,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showResume || showPause || showCategory)
                    DmxSheetSection(
                      isDark: isDark,
                      padding: const EdgeInsets.all(6),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (showResume)
                            _BatchActionTile(
                              icon: Icons.play_arrow_rounded,
                              color: greenClr,
                              title: L10n.of(context, 'resume_selected'),
                              badge:
                                  resumableCount > 0 ? '$resumableCount' : null,
                              isDark: isDark,
                              onTap: () {
                                final resumableIds =
                                    widget.selectedTaskIds.where((id) {
                                  final matches =
                                      provider.tasks.where((t) => t.id == id);
                                  if (matches.isEmpty) return false;
                                  final status = matches.first.status;
                                  return status == DownloadStatus.paused ||
                                      status == DownloadStatus.failed;
                                }).toList();
                                if (resumableIds.isEmpty) return;
                                _runBatchAction(
                                  action: () => provider
                                      .resumeMultipleTasks(resumableIds),
                                  successMessage:
                                      'Resumed ${resumableIds.length} downloads',
                                  isDark: isDark,
                                );
                              },
                            ),
                          if (showPause)
                            _BatchActionTile(
                              icon: Icons.pause_rounded,
                              color: amberClr,
                              title: L10n.of(context, 'pause_selected'),
                              badge: activeCount > 0 ? '$activeCount' : null,
                              isDark: isDark,
                              onTap: () {
                                final pausableIds =
                                    widget.selectedTaskIds.where((id) {
                                  final matches =
                                      provider.tasks.where((t) => t.id == id);
                                  if (matches.isEmpty) return false;
                                  final status = matches.first.status;
                                  return status == DownloadStatus.downloading ||
                                      status == DownloadStatus.queued ||
                                      status == DownloadStatus.merging;
                                }).toList();
                                if (pausableIds.isEmpty) return;
                                _runBatchAction(
                                  action: () =>
                                      provider.pauseMultipleTasks(pausableIds),
                                  successMessage:
                                      'Paused ${pausableIds.length} downloads',
                                  isDark: isDark,
                                );
                              },
                            ),
                          if (showCategory)
                            _BatchActionTile(
                              icon: Icons.category_rounded,
                              color: blueClr,
                              title: L10n.of(context, 'change_category'),
                              isDark: isDark,
                              onTap: () async {
                                final category =
                                    await _showCategorySheet(context, isDark);
                                if (!mounted || category == null) return;
                                await _runBatchAction(
                                  action: () =>
                                      provider.changeCategoryForMultipleTasks(
                                    widget.selectedTaskIds,
                                    category,
                                  ),
                                  successMessage:
                                      'Moved $count items to $category',
                                  isDark: isDark,
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                  if (showDelete) ...[
                    if (showResume || showPause || showCategory)
                      const SizedBox(height: DmxTokens.spaceMd),
                    DmxSheetSection(
                      isDark: isDark,
                      accentColor: redClr,
                      padding: const EdgeInsets.all(6),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CheckboxListTile(
                            value: _deleteFiles,
                            dense: true,
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 10),
                            shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(DmxTokens.radiusMd),
                            ),
                            title: Text(
                              L10n.of(context, 'delete_files_disk'),
                              style: TextStyle(
                                color: textPrimary,
                                fontFamily: AppTheme.fontBody,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            subtitle: Text(
                              _deleteFiles
                                  ? L10n.of(context, 'batch_delete_files_sub')
                                  : L10n.of(context, 'batch_delete_entries_sub'),
                              style: TextStyle(
                                color: textSecondary,
                                fontFamily: AppTheme.fontBody,
                                fontSize: 11,
                              ),
                            ),
                            controlAffinity: ListTileControlAffinity.leading,
                            activeColor: redClr,
                            onChanged: (val) {
                              setState(() => _deleteFiles = val ?? false);
                            },
                          ),
                          const SizedBox(height: 4),
                          _BatchActionTile(
                            icon: Icons.delete_forever_rounded,
                            color: redClr,
                            title: L10n.of(
                              context,
                              'delete_downloads_count',
                              args: {'count': count},
                            ),
                            destructive: true,
                            isDark: isDark,
                            onTap: () async {
                              final confirm = await _showDeleteConfirmDialog(
                                  context, count);
                              if (!mounted || confirm != true) return;
                              await _runBatchAction(
                                action: () => provider.deleteMultipleTasks(
                                  widget.selectedTaskIds,
                                  deleteFiles: _deleteFiles,
                                ),
                                successMessage: 'Deleted $count downloads',
                                isDark: isDark,
                                destructive: true,
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<String?> _showCategorySheet(BuildContext context, bool isDark) {
    const categories = [
      ('Video', Icons.movie_outlined),
      ('Audio', Icons.audiotrack_outlined),
      ('Document', Icons.description_outlined),
      ('Archive', Icons.folder_zip_outlined),
      ('APK', Icons.android_outlined),
      ('Other', Icons.insert_drive_file_outlined),
    ];
    final accent = AppTheme.accent(isDark);

    return showDmxModalBottomSheet<String>(
      context: context,
      builder: (ctx) => DmxSheetContainer(
        isDark: isDark,
        accentColor: accent,
        scrollable: true,
        header: DmxSheetHeader(
          title: L10n.of(ctx, 'select_category'),
          icon: Icons.category_rounded,
          accentColor: accent,
          isDark: isDark,
        ),
        child: DmxSheetSection(
          isDark: isDark,
          padding: const EdgeInsets.all(6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: categories.map((entry) {
              final (cat, icon) = entry;
              return _BatchActionTile(
                icon: icon,
                color: accent,
                title: L10n.translateCategory(ctx, cat),
                isDark: isDark,
                onTap: () => Navigator.of(ctx).pop(cat),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }

  Future<bool?> _showDeleteConfirmDialog(BuildContext context, int count) {
    return DmxConfirmDialog.show(
      context,
      title: count == 1
          ? L10n.of(context, 'delete_download_single')
          : L10n.of(context, 'delete_downloads_count', args: {'count': count}),
      message: _deleteFiles
          ? L10n.of(context, 'delete_files_label')
          : L10n.of(context, 'delete_desc'),
      confirmLabel: L10n.of(context, 'delete_btn'),
      cancelLabel: L10n.of(context, 'cancel_btn'),
      isDestructive: true,
    );
  }
}

class _BatchActionTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String? badge;
  final bool destructive;
  final bool isDark;
  final VoidCallback onTap;

  const _BatchActionTile({
    required this.icon,
    required this.color,
    required this.title,
    this.badge,
    this.destructive = false,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
      ),
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: color.withValues(alpha: isDark ? 0.15 : 0.11),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, size: 19, color: color),
      ),
      title: Text(
        title,
        style: TextStyle(
          color: destructive ? color : textPrimary,
          fontFamily: AppTheme.fontDisplay,
          fontSize: 13.5,
          fontWeight: destructive ? FontWeight.w700 : FontWeight.w600,
        ),
      ),
      trailing: badge != null
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: color.withValues(alpha: isDark ? 0.16 : 0.12),
                borderRadius: BorderRadius.circular(DmxTokens.radiusFull),
              ),
              child: Text(
                badge!,
                style: TextStyle(
                  color: color,
                  fontFamily: AppTheme.fontDisplay,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            )
          : Icon(
              L10n.isRtl(context)
                  ? Icons.chevron_left_rounded
                  : Icons.chevron_right_rounded,
              size: 18,
              color: destructive
                  ? color.withValues(alpha: 0.7)
                  : AppTheme.textMutedOf(isDark),
            ),
      onTap: onTap,
    );
  }
}
