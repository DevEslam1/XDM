import 'package:dmx/core/services/site_intelligence/site_intelligence_service.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/file_utils.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/intl_formatters.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_design.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/themed_snackbar.dart';
import '../../downloads/models/download_task.dart';
import '../../downloads/provider/download_provider.dart';
import '../../settings/provider/settings_provider.dart';
import 'details_sheets.dart';

/// Structured HTTP/network/file metadata card, checksum verification entry point,
/// site reliability summary, and transfer performance metrics.
class DetailsMetadataCard extends StatelessWidget with HapticHelper {
  final DownloadTask task;
  final DownloadProvider provider;

  const DetailsMetadataCard({
    super.key,
    required this.task,
    required this.provider,
  });

  String _translateErrorMessage(BuildContext context, String err) {
    if (!L10n.isRtl(context)) return err;
    if (err.contains('Waiting for WiFi')) return 'في انتظار اتصال الواي فاي';
    if (err.contains('Transfer cancelled')) return 'تم إلغاء النقل';
    return err;
  }

  @override
  Widget build(BuildContext context) {
    final settings = Provider.of<SettingsProvider>(context);
    final isDark = settings.isDarkMode;
    final isAmoled = settings.isAmoledMode;
    final isRtl = L10n.isRtl(context);

    final blueClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final redClr = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final borderClr = AppTheme.hairlineBorder(isDark, isAmoled: isAmoled);

    final reliability = SiteIntelligenceService.instance
        .getReliability(Uri.tryParse(task.url)?.host ?? '');
    final metrics = provider.getMetrics(task.id);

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
                Container(
                  width: 3,
                  height: 12,
                  decoration: BoxDecoration(
                    color: blueClr,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    L10n.of(context, 'details_metadata'),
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
            const SizedBox(height: 14),
            if (task.siteDisplayName != null)
              _DetailsMetaRow(
                label: isRtl ? 'الموقع' : 'SITE',
                value:
                    '${task.siteDisplayName} (${task.siteType?.replaceAll(RegExp(r'(?=[A-Z])'), ' ').toUpperCase() ?? "UNKNOWN"})',
                isDark: isDark,
                isAmoled: isAmoled,
              ),
            if (task.contentHint != null)
              _DetailsMetaRow(
                label: isRtl ? 'نوع المحتوى' : 'CONTENT HINT',
                value: task.contentHint!
                    .replaceAll(RegExp(r'(?=[A-Z])'), ' ')
                    .toUpperCase(),
                isDark: isDark,
                isAmoled: isAmoled,
              ),
            _DetailsMetaRow(
              label: L10n.of(context, 'details_filename'),
              value: task.fileName,
              isDark: isDark,
              isAmoled: isAmoled,
            ),
            _DetailsMetaRow(
              label: L10n.of(context, 'details_url'),
              value: task.url,
              isDark: isDark,
              isAmoled: isAmoled,
              isUrl: true,
              onCopy: () {
                Clipboard.setData(ClipboardData(text: task.url));
                ThemedSnackbar.show(
                  context,
                  message: isRtl ? 'تم نسخ الرابط' : 'URL copied to clipboard',
                  color: greenClr,
                  icon: Icons.check_circle_outline,
                  isDarkMode: isDark,
                );
              },
              onEdit: () => showDetailsUpdateUrlDialog(
                context: context,
                task: task,
                provider: provider,
                settings: settings,
              ),
            ),
            if (task.mirrorUrls != null && task.mirrorUrls!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.panelBg(isDark, isAmoled: isAmoled),
                    borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                    border: Border.all(
                      color: borderClr,
                      width: DmxTokens.borderThin,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isRtl ? 'رابط المرآة النشط' : 'ACTIVE MIRROR',
                        style: AppTheme.microLabel(isDark: isDark),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              task.url,
                              style: TextStyle(
                                fontFamily: AppTheme.fontBody,
                                fontSize: 12,
                                color: AppTheme.textPrimaryOf(isDark),
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Tooltip(
                            message: task.mirrorUrls!.join('\n'),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: blueClr.withValues(
                                    alpha: isDark ? 0.14 : 0.10),
                                borderRadius:
                                    BorderRadius.circular(DmxTokens.radiusFull),
                                border: Border.all(
                                  color: blueClr.withValues(
                                      alpha: isDark ? 0.30 : 0.24),
                                  width: DmxTokens.borderThin,
                                ),
                              ),
                              child: Text(
                                '${task.mirrorUrls!.length} mirrors',
                                style: AppTheme.dataStyle(
                                  isDark: isDark,
                                  size: 11,
                                  color: blueClr,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            if (task.downloadPageUrl != null &&
                task.downloadPageUrl!.isNotEmpty)
              _DetailsMetaRow(
                label: isRtl ? 'صفحة التنزيل الأصلية' : 'ORIGIN DOWNLOAD PAGE',
                value: task.downloadPageUrl!,
                isDark: isDark,
                isAmoled: isAmoled,
                isUrl: true,
                onCopy: () {
                  Clipboard.setData(ClipboardData(text: task.downloadPageUrl!));
                  ThemedSnackbar.show(
                    context,
                    message: isRtl
                        ? 'تم نسخ رابط الصفحة'
                        : 'Page URL copied to clipboard',
                    color: greenClr,
                    icon: Icons.check_circle_outline,
                    isDarkMode: isDark,
                  );
                },
                onOpen: () {
                  provider.openUrlInBrowser(task.downloadPageUrl!);
                  Navigator.pop(context);
                },
              ),
            _DetailsMetaRow(
              label: L10n.of(context, 'details_path'),
              value: task.savePath,
              isDark: isDark,
              isAmoled: isAmoled,
              isUrl: true,
            ),
            _DetailsMetaRow(
              label: L10n.of(context, 'details_local_file'),
              value: task.localFilePath,
              isDark: isDark,
              isAmoled: isAmoled,
              isUrl: true,
            ),
            // Responsive 2x2 summary grid for core file telemetry
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final stackSingle = constraints.maxWidth < 290;
                  final cells = [
                    _MetaGridTile(
                      label: L10n.of(context, 'details_size'),
                      value: task.sizeFormatted,
                      isDark: isDark,
                      isAmoled: isAmoled,
                    ),
                    _MetaGridTile(
                      label: L10n.of(context, 'details_transferred'),
                      value: task.downloadedSizeFormatted,
                      isDark: isDark,
                      isAmoled: isAmoled,
                    ),
                    _MetaGridTile(
                      label: L10n.of(context, 'details_category'),
                      value: L10n.translateCategory(context, task.category)
                          .toUpperCase(),
                      isDark: isDark,
                      isAmoled: isAmoled,
                    ),
                    _MetaGridTile(
                      label: isRtl ? 'الوقت المنقضي' : 'ELAPSED TIME',
                      value: task.elapsedFormatted,
                      isDark: isDark,
                      isAmoled: isAmoled,
                    ),
                  ];

                  if (stackSingle) {
                    return Column(
                      children: [
                        for (var i = 0; i < cells.length; i++) ...[
                          if (i > 0) const SizedBox(height: 8),
                          cells[i],
                        ],
                      ],
                    );
                  }

                  return Column(
                    children: [
                      Row(
                        children: [
                          Expanded(child: cells[0]),
                          const SizedBox(width: 8),
                          Expanded(child: cells[1]),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(child: cells[2]),
                          const SizedBox(width: 8),
                          Expanded(child: cells[3]),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
            if (task.statusMessage != null && task.statusMessage!.isNotEmpty)
              _DetailsMetaRow(
                label: L10n.of(context, 'details_status'),
                value: task.statusMessage!,
                isDark: isDark,
                isAmoled: isAmoled,
              ),
            if (task.errorMessage != null)
              _DetailsMetaRow(
                label: L10n.of(context, 'details_error'),
                value: _translateErrorMessage(context, task.errorMessage!),
                isDark: isDark,
                isAmoled: isAmoled,
                accentValueColor: redClr,
                onCopy: () {
                  Clipboard.setData(ClipboardData(text: task.errorMessage!));
                  ThemedSnackbar.show(
                    context,
                    message: isRtl
                        ? 'تم نسخ رسالة الخطأ'
                        : 'Error message copied to clipboard',
                    color: greenClr,
                    icon: Icons.check_circle_outline,
                    isDarkMode: isDark,
                  );
                },
              ),
            if (task.isTorrent)
              _DetailsMetaRow(
                label: isRtl ? 'بروتوكول التورنت' : 'BITTORRENT PROTOCOL',
                value: (task.url.contains('urn:btih') &&
                        task.url.contains('urn:btmh'))
                    ? 'BitTorrent Hybrid (v1 + v2 / BEP 52)'
                    : task.url.contains('urn:btmh')
                        ? 'BitTorrent v2 (BEP 52)'
                        : 'BitTorrent v1 (BEP 3 / Legacy)',
                isDark: isDark,
                isAmoled: isAmoled,
              ),
            if (task.mergedAudioUrl != null &&
                task.mergedAudioUrl!.isNotEmpty) ...[
              _DetailsMetaRow(
                label: isRtl ? 'رابط الصوت' : 'AUDIO URL',
                value: task.mergedAudioUrl!,
                isDark: isDark,
                isAmoled: isAmoled,
                isUrl: true,
                onCopy: () {
                  Clipboard.setData(ClipboardData(text: task.mergedAudioUrl!));
                  ThemedSnackbar.show(
                    context,
                    message: isRtl
                        ? 'تم نسخ رابط الصوت'
                        : 'Audio URL copied to clipboard',
                    color: greenClr,
                    icon: Icons.check_circle_outline,
                    isDarkMode: isDark,
                  );
                },
              ),
              if (task.audioSize > 0)
                _DetailsMetaRow(
                  label: isRtl ? 'حجم الصوت' : 'AUDIO SIZE',
                  value: task.audioSizeFormatted,
                  isDark: isDark,
                  isAmoled: isAmoled,
                ),
            ],
            if (task.status == DownloadStatus.completed &&
                task.completedAt != null)
              _DetailsMetaRow(
                label: isRtl ? 'وقت الاكتمال' : 'COMPLETION TIME',
                value: formatLocalizedDateTime(context, task.completedAt!),
                isDark: isDark,
                isAmoled: isAmoled,
              ),
            if (task.expectedSha256 != null && task.expectedSha256!.isNotEmpty)
              _DetailsMetaRow(
                label: isRtl ? 'المجموع الاختباري' : 'CHECKSUM (SHA-256)',
                value:
                    '${task.expectedSha256!.substring(0, task.expectedSha256!.length > 16 ? 16 : task.expectedSha256!.length)}...',
                isDark: isDark,
                isAmoled: isAmoled,
                onCopy: () {
                  Clipboard.setData(ClipboardData(text: task.expectedSha256!));
                  ThemedSnackbar.show(
                    context,
                    message: isRtl
                        ? 'تم نسخ المجموع الاختباري'
                        : 'Checksum copied to clipboard',
                    color: greenClr,
                    icon: Icons.check_circle_outline,
                    isDarkMode: isDark,
                  );
                },
              ),
            if (task.status == DownloadStatus.completed)
              _DetailsMetaRow(
                label: isRtl ? 'التحقق من التكامل' : 'INTEGRITY VERIFICATION',
                value: isRtl
                    ? 'فحص المجموع الاختباري (SHA-256)'
                    : 'Verify SHA-256 Checksum',
                isDark: isDark,
                isAmoled: isAmoled,
                highlightContainer: true,
                onOpen: () => showDetailsChecksumSheet(context, task),
              ),
            _DetailsMetaRow(
              label: L10n.of(context, 'details_established'),
              value: formatLocalizedDateTime(context, task.createdAt),
              isDark: isDark,
              isAmoled: isAmoled,
              isLast: reliability == null && metrics == null,
            ),
            if (reliability != null) ...[
              Divider(height: 20, thickness: 0.8, color: borderClr),
              Text(
                isRtl ? 'موثوقية الموقع' : 'SITE RELIABILITY',
                style: AppTheme.microLabel(
                  isDark: isDark,
                  color: textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              _DetailsMetaRow(
                label: isRtl ? 'نسبة النجاح' : 'Success Rate',
                value:
                    '${reliability.score}% (${reliability.successes}/${reliability.totalAttempts} attempts)',
                isDark: isDark,
                isAmoled: isAmoled,
                isLast: reliability.averageSpeedMbps <= 0 && metrics == null,
              ),
              if (reliability.averageSpeedMbps > 0)
                _DetailsMetaRow(
                  label: isRtl ? 'متوسط السرعة' : 'Avg Speed',
                  value:
                      '${reliability.averageSpeedMbps.toStringAsFixed(1)} Mbps',
                  isDark: isDark,
                  isAmoled: isAmoled,
                  isLast: metrics == null,
                ),
            ],
            if (metrics != null) ...[
              Divider(height: 20, thickness: 0.8, color: borderClr),
              Text(
                'PERFORMANCE',
                style: AppTheme.microLabel(
                  isDark: isDark,
                  color: textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              _DetailsMetaRow(
                label: 'Peak Speed',
                value: '${formatBytes(metrics.peakSpeedBps.toDouble())}/s',
                isDark: isDark,
                isAmoled: isAmoled,
              ),
              _DetailsMetaRow(
                label: 'TTFB',
                value:
                    '${formatLocalizedNumber(context, metrics.timeToFirstByteMs)}ms',
                isDark: isDark,
                isAmoled: isAmoled,
                isLast: !metrics.resumed && !metrics.checksumVerified,
              ),
              if (metrics.resumed)
                _DetailsMetaRow(
                  label: 'Resumed',
                  value:
                      '${formatBytes(metrics.resumeBytesSaved.toDouble())} saved',
                  isDark: isDark,
                  isAmoled: isAmoled,
                  isLast: !metrics.checksumVerified,
                ),
              if (metrics.checksumVerified)
                _DetailsMetaRow(
                  label: 'Checksum',
                  value: metrics.checksumPassed ? 'PASS ✓' : 'FAIL ✗',
                  isDark: isDark,
                  isAmoled: isAmoled,
                  accentValueColor: metrics.checksumPassed ? greenClr : redClr,
                  isLast: true,
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MetaGridTile extends StatelessWidget {
  final String label;
  final String value;
  final bool isDark;
  final bool isAmoled;

  const _MetaGridTile({
    required this.label,
    required this.value,
    required this.isDark,
    required this.isAmoled,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.microLabel(isDark: isDark),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.dataStyle(
              isDark: isDark,
              size: 12.5,
              weight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailsMetaRow extends StatelessWidget {
  final String label;
  final String value;
  final bool isDark;
  final bool isAmoled;
  final bool isUrl;
  final bool isLast;
  final bool highlightContainer;
  final Color? accentValueColor;
  final VoidCallback? onCopy;
  final VoidCallback? onEdit;
  final VoidCallback? onOpen;

  const _DetailsMetaRow({
    required this.label,
    required this.value,
    required this.isDark,
    required this.isAmoled,
    this.isUrl = false,
    this.isLast = false,
    this.highlightContainer = false,
    this.accentValueColor,
    this.onCopy,
    this.onEdit,
    this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    final blueClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;

    final Widget rowContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTheme.microLabel(
            isDark: isDark,
            color:
                highlightContainer ? violetClr : AppTheme.textMutedOf(isDark),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: SelectableText(
                value,
                style: isUrl
                    ? TextStyle(
                        fontFamily: AppTheme.fontBody,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color:
                            accentValueColor ?? AppTheme.textPrimaryOf(isDark),
                      )
                    : AppTheme.dataStyle(
                        isDark: isDark,
                        size: 12.5,
                        weight: FontWeight.w700,
                        color: accentValueColor,
                      ),
                maxLines: isUrl ? 2 : 1,
              ),
            ),
            if (onEdit != null) ...[
              const SizedBox(width: 6),
              _MetaIconAction(
                icon: Icons.edit_outlined,
                tooltip: '${L10n.of(context, 'meta_edit_action')}: $label',
                color: blueClr,
                isDark: isDark,
                onTap: onEdit!,
              ),
            ],
            if (onCopy != null) ...[
              const SizedBox(width: 6),
              _MetaIconAction(
                icon: Icons.copy_rounded,
                tooltip: '${L10n.of(context, 'meta_copy_action')}: $label',
                color: greenClr,
                isDark: isDark,
                onTap: onCopy!,
              ),
            ],
            if (onOpen != null) ...[
              const SizedBox(width: 6),
              _MetaIconAction(
                icon: Icons.open_in_new_rounded,
                tooltip: '${L10n.of(context, 'meta_open_action')}: $label',
                color: violetClr,
                isDark: isDark,
                onTap: onOpen!,
              ),
            ],
          ],
        ),
      ],
    );

    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 12.0),
      child: highlightContainer
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: violetClr.withValues(alpha: isDark ? 0.09 : 0.06),
                borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                border: Border.all(
                  color: violetClr.withValues(alpha: isDark ? 0.28 : 0.22),
                  width: DmxTokens.borderThin,
                ),
              ),
              child: rowContent,
            )
          : rowContent,
    );
  }
}

class _MetaIconAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color color;
  final bool isDark;
  final VoidCallback onTap;

  const _MetaIconAction({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Center(
              child: Container(
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                alignment: Alignment.center,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: isDark ? 0.12 : 0.09),
                  borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                  border: Border.all(
                    color: color.withValues(alpha: isDark ? 0.28 : 0.22),
                    width: DmxTokens.borderThin,
                  ),
                ),
                child: Icon(icon, size: 15, color: color),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
