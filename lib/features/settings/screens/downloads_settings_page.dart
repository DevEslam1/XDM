import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/constants.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../core/utils/responsive.dart';
import '../models/settings_search_entry.dart';
import '../provider/settings_provider.dart';
import '../widgets/browser_extensions_sheet.dart';
import '../widgets/settings_section_header.dart';
import '../widgets/settings_tiles.dart';
import 'domain_rules_screen.dart';

class DownloadsSettingsPage extends StatelessWidget with HapticHelper {
  const DownloadsSettingsPage({super.key});

  /// Gates incomplete/unwired settings out of production UI until implemented.
  static const bool kShowExperimentalSettings = false;

  static List<SettingSearchEntry> searchEntries(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final catTitle = isRtl ? 'التحميلات' : 'Downloads';

    return [
      SettingSearchEntry(
        id: 'downloads.auto_resume',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title: L10n.of(context, 'settings_auto_resume'),
        subtitle: L10n.of(context, 'settings_auto_resume_sub'),
        keywords: const ['auto', 'resume', 'start', 'reconnect', 'download'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: L10n.of(ctx, 'settings_auto_resume'),
            subtitle: L10n.of(ctx, 'settings_auto_resume_sub'),
            value: s.autoStart,
            onChanged: (val) => s.setAutoStart(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'downloads.max_channels',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title: L10n.of(context, 'settings_max_channels'),
        subtitle: L10n.of(context, 'settings_max_channels_sub'),
        keywords: const [
          'max',
          'concurrent',
          'downloads',
          'channels',
          'parallel'
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<int>(
            accentColor: accent,
            title: L10n.of(ctx, 'settings_max_channels'),
            subtitle: s.batterySaverMode
                ? (isRtl
                    ? 'محدود بـ ${s.maxDownloads} بسبب موفر البطارية'
                    : 'Limited to ${s.maxDownloads} by Battery Saver')
                : L10n.of(ctx, 'settings_max_channels_sub'),
            value: s.maxDownloads,
            items: const [1, 2, 3, 5, 8],
            batterySaverOverride: s.batterySaverMode,
            onChanged: s.batterySaverMode
                ? null
                : (val) {
                    if (val != null) s.setMaxDownloads(val);
                  },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'downloads.default_threads',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title: L10n.of(context, 'settings_default_threads'),
        subtitle: L10n.of(context, 'settings_default_threads_sub'),
        keywords: const ['threads', 'segments', 'connections', 'parallel'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<int>(
            accentColor: accent,
            title: L10n.of(ctx, 'settings_default_threads'),
            subtitle: s.batterySaverMode
                ? (isRtl
                    ? 'محدود بـ ${s.effectiveDefaultThreadCount} بسبب موفر البطارية'
                    : 'Limited to ${s.effectiveDefaultThreadCount} by Battery Saver')
                : L10n.of(ctx, 'settings_default_threads_sub'),
            value: s.defaultThreadCount,
            items: kAvailableThreadOptions,
            batterySaverOverride: s.batterySaverMode,
            onChanged: s.batterySaverMode
                ? null
                : (val) {
                    if (val != null) s.setDefaultThreadCount(val);
                  },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'downloads.adaptive_threads',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title: L10n.of(context, 'settings_adaptive_threads'),
        subtitle: L10n.of(context, 'settings_adaptive_threads_sub'),
        keywords: const ['adaptive', 'threads', 'dynamic', 'speed'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: L10n.of(ctx, 'settings_adaptive_threads'),
            subtitle: L10n.of(ctx, 'settings_adaptive_threads_sub'),
            value: s.adaptiveThreads,
            onChanged: (val) => s.setAdaptiveThreads(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'downloads.speed_limit',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title: L10n.of(context, 'settings_speed_limit'),
        subtitle: L10n.of(context, 'settings_speed_limit_sub'),
        keywords: const ['speed', 'limit', 'bandwidth', 'throttle', 'mb'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SliderTile(
            accentColor: accent,
            title: L10n.of(ctx, 'settings_speed_limit'),
            subtitle: s.speedLimitMb == 0
                ? (isRtl ? 'غير محدود' : 'Unlimited (0 MB/s)')
                : '${s.speedLimitMb.toStringAsFixed(1)} MB/s',
            value: s.speedLimitMb,
            min: 0,
            max: 100,
            divisions: 200,
            onChanged: (val) => s.setSpeedLimit(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'downloads.auto_verify_checksum',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title: L10n.of(context, 'settings_auto_verify_checksum'),
        subtitle: L10n.of(context, 'settings_auto_verify_checksum_sub'),
        keywords: const [
          'checksum',
          'hash',
          'sha256',
          'md5',
          'verify',
          'integrity'
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: L10n.of(ctx, 'settings_auto_verify_checksum'),
            subtitle: L10n.of(ctx, 'settings_auto_verify_checksum_sub'),
            value: s.autoVerifyChecksum,
            onChanged: (val) => s.setAutoVerifyChecksum(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'downloads.resume_integrity_check',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title: isRtl ? 'فحص سلامة الاستئناف' : 'Resume Integrity Check',
        subtitle: isRtl
            ? 'أخذ عينات 64 كيلو بايت للتأكد من عدم تغير الملف على السيرفر'
            : 'Spot-check 64KB samples at start/mid/end before resuming',
        keywords: const ['resume', 'integrity', 'verify', 'sample', 'corrupt'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl ? 'فحص سلامة الاستئناف' : 'Resume Integrity Check',
            subtitle: isRtl
                ? 'أخذ عينات 64 كيلو بايت للتأكد من عدم تغير الملف على السيرفر'
                : 'Spot-check 64KB samples at start/mid/end before resuming',
            value: s.resumeIntegrityCheck,
            onChanged: (val) => s.setResumeIntegrityCheck(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'downloads.auto_retry',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title:
            isRtl ? 'إعادة المحاولة التلقائية' : 'Auto-retry Failed Downloads',
        subtitle: isRtl
            ? 'إعادة محاولة التحميلات الفاشلة تلقائياً بزيادة زمنية'
            : 'Automatically retry failed HTTP connections with exponential backoff',
        keywords: const ['retry', 'retries', 'auto', 'failed', 'backoff'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl
                ? 'إعادة المحاولة التلقائية'
                : 'Auto-retry Failed Downloads',
            subtitle: isRtl
                ? 'إعادة محاولة التحميلات الفاشلة تلقائياً بزيادة زمنية'
                : 'Automatically retry failed HTTP connections with exponential backoff',
            value: s.autoRetryEnabled,
            onChanged: (val) => s.setAutoRetryEnabled(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'downloads.max_retries',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title: isRtl ? 'أقصى عدد لمحاولات الإعادة' : 'Max Retry Attempts',
        subtitle:
            isRtl ? 'عدد محاولات إعادة التحميل' : 'Maximum retry attempts',
        keywords: const ['retry', 'retries', 'attempts', 'max'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<int>(
            accentColor: accent,
            title: isRtl ? 'أقصى عدد لمحاولات الإعادة' : 'Max Retry Attempts',
            subtitle: '${s.maxRetries} attempts',
            value: s.maxRetries,
            items: const [1, 2, 3, 5, 10],
            onChanged: (val) {
              if (val != null) s.setMaxRetries(val);
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'downloads.retry_delay',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title: isRtl ? 'تأخير إعادة المحاولة' : 'Retry Delay',
        subtitle: isRtl ? 'المدة بين محاولات الإعادة' : 'Delay between retries',
        keywords: const ['retry', 'delay', 'backoff', 'seconds'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<int>(
            accentColor: accent,
            title: isRtl ? 'تأخير إعادة المحاولة' : 'Retry Delay',
            subtitle: '${s.retryDelaySeconds} seconds',
            value: s.retryDelaySeconds,
            items: const [5, 10, 30, 60],
            itemLabels: const {5: '5s', 10: '10s', 30: '30s', 60: '60s'},
            onChanged: (val) {
              if (val != null) s.setRetryDelaySeconds(val);
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'downloads.default_folder',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title: isRtl ? 'مجلد التحميل الافتراضي' : 'Default Download Folder',
        subtitle: isRtl
            ? 'مسار حفظ الملفات المحملة'
            : 'Custom download save directory',
        keywords: const ['folder', 'path', 'directory', 'storage', 'save'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => PathPickerTile(
            accentColor: accent,
            title: isRtl ? 'مجلد التحميل الافتراضي' : 'Default Download Folder',
            subtitle: s.customDownloadPath?.isNotEmpty == true
                ? s.customDownloadPath!
                : (isRtl
                    ? 'تلقائي (Downloads/XDM)'
                    : 'Default (Downloads/XDM)'),
            onTap: () async {
              final uri = await FilePicker.pickDirectory();
              final result = uri == null
                  ? null
                  : (uri.scheme == 'file' ? uri.toFilePath() : uri.toString());
              if (result != null && result.isNotEmpty) {
                await s.setCustomDownloadPath(result);
              }
            },
            onClear: s.customDownloadPath != null
                ? () => s.setCustomDownloadPath(null)
                : null,
          ),
        ),
      ),
      if (kShowExperimentalSettings) ...[
        SettingSearchEntry(
          id: 'downloads.category_subfolders',
          categoryTitle: catTitle,
          categoryIndex: 1,
          title: isRtl ? 'مجلدات فرعية حسب التصنيف' : 'Category Subfolders',
          subtitle: isRtl
              ? 'حفظ الملفات تلقائياً في مجلدات فرعية (Videos, Music, Documents...)'
              : 'Automatically organize completed files into subfolders by category',
          keywords: const [
            'category',
            'subfolder',
            'folder',
            'organize',
            'storage'
          ],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => SwitchTile(
              accentColor: accent,
              title: isRtl ? 'مجلدات فرعية حسب التصنيف' : 'Category Subfolders',
              subtitle: isRtl
                  ? 'حفظ الملفات تلقائياً في مجلدات فرعية (Videos, Music, Documents...)'
                  : 'Automatically organize completed files into subfolders by category',
              value: s.categoryFolders,
              onChanged: (val) => s.setCategoryFolders(val),
            ),
          ),
        ),
        SettingSearchEntry(
          id: 'downloads.auto_cleanup_logs',
          categoryTitle: catTitle,
          categoryIndex: 1,
          title: isRtl ? 'التنظيف التلقائي للسجلات' : 'Auto-cleanup Logs',
          subtitle: isRtl
              ? 'حذف السجلات القديمة تلقائياً'
              : 'Automatically clean old history logs',
          keywords: const ['cleanup', 'logs', 'history', 'retention', 'days'],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => DropdownTile<int>(
              accentColor: accent,
              title: isRtl ? 'التنظيف التلقائي للسجلات' : 'Auto-cleanup Logs',
              subtitle: s.cleanupDays == 0
                  ? (isRtl ? 'معطل' : 'Disabled (0 days)')
                  : '${s.cleanupDays} days',
              value: s.cleanupDays,
              items: const [0, 7, 30],
              itemLabels: const {0: 'DISABLED', 7: '7 DAYS', 30: '30 DAYS'},
              onChanged: (val) {
                if (val != null) s.setCleanupDays(val);
              },
            ),
          ),
        ),
        SettingSearchEntry(
          id: 'downloads.max_concurrent_files_per_torrent',
          categoryTitle: catTitle,
          categoryIndex: 1,
          title: isRtl
              ? 'أقصى ملفات متزامنة لكل تورنت'
              : 'Max Concurrent Files Per Torrent',
          subtitle: isRtl
              ? 'حد الملفات المتزامنة في التورنت'
              : 'Concurrent file limit per torrent',
          keywords: const ['concurrent', 'files', 'torrent', 'storage'],
          accentColor: accent,
          builder: (ctx) => Consumer<SettingsProvider>(
            builder: (ctx, s, _) => DropdownTile<int>(
              accentColor: accent,
              title: isRtl
                  ? 'أقصى ملفات متزامنة لكل تورنت'
                  : 'Max Concurrent Files Per Torrent',
              subtitle: s.maxConcurrentFilesPerTorrent == 0
                  ? (isRtl ? 'غير محدود' : 'Unlimited (0)')
                  : '${s.maxConcurrentFilesPerTorrent} files',
              value: s.maxConcurrentFilesPerTorrent,
              items: const [0, 1, 2, 3, 5, 10],
              onChanged: (val) {
                if (val != null) s.setMaxConcurrentFilesPerTorrent(val);
              },
            ),
          ),
        ),
      ],
      SettingSearchEntry(
        id: 'downloads.browser_plugins',
        categoryTitle: catTitle,
        categoryIndex: 1,
        title: isRtl
            ? 'ملحقات المتصفح (Firefox & Safari)'
            : 'Browser Plugins (Firefox & Safari)',
        subtitle: isRtl
            ? 'إلغاء تنزيلات المتصفح تلقائياً وتحويلها إلى XDM'
            : 'Auto-intercept & redirect downloads from Firefox Android & Safari iOS to XDM',
        keywords: const [
          'firefox',
          'safari',
          'browser',
          'extension',
          'plugin',
          'intercept',
          'redirect',
          'chrome',
        ],
        accentColor: accent,
        builder: (ctx) => ActionTile(
          accentColor: accent,
          icon: Icons.extension_rounded,
          title: isRtl
              ? 'إعداد ملحقات المتصفح (Firefox & Safari)'
              : 'Browser Plugins (Firefox & Safari)',
          subtitle: isRtl
              ? 'إلغاء تنزيلات المتصفح تلقائياً وتحويلها إلى XDM'
              : 'Auto-intercept & redirect downloads from Firefox Android & Safari iOS to XDM',
          onTap: () => BrowserExtensionsSheet.show(ctx),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsetsDirectional.only(
        start: 12.0,
        end: 12.0,
        top: 16.0,
        bottom: isTablet(context) ? 108.0 : 88.0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsSectionHeader(
            title: isRtl ? 'محرك التحميل والسرعة' : 'Engine & Concurrency',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              SwitchTile(
                accentColor: accent,
                title: L10n.of(context, 'settings_auto_resume'),
                subtitle: L10n.of(context, 'settings_auto_resume_sub'),
                value: settings.autoStart,
                onChanged: (val) {
                  settings.setAutoStart(val);
                  triggerHaptic(settings);
                },
              ),
              DropdownTile<int>(
                accentColor: accent,
                title: L10n.of(context, 'settings_max_channels'),
                subtitle: settings.batterySaverMode
                    ? (isRtl
                        ? 'محدود بـ ${settings.maxDownloads} بسبب موفر البطارية'
                        : 'Limited to ${settings.maxDownloads} by Battery Saver')
                    : L10n.of(context, 'settings_max_channels_sub'),
                value: settings.maxDownloads,
                items: const [1, 2, 3, 5, 8],
                batterySaverOverride: settings.batterySaverMode,
                onChanged: settings.batterySaverMode
                    ? null
                    : (val) {
                        if (val != null) {
                          settings.setMaxDownloads(val);
                          triggerHaptic(settings);
                        }
                      },
              ),
              DropdownTile<int>(
                accentColor: accent,
                title: L10n.of(context, 'settings_default_threads'),
                subtitle: settings.batterySaverMode
                    ? (isRtl
                        ? 'محدود بـ ${settings.effectiveDefaultThreadCount} بسبب موفر البطارية'
                        : 'Limited to ${settings.effectiveDefaultThreadCount} by Battery Saver')
                    : L10n.of(context, 'settings_default_threads_sub'),
                value: settings.defaultThreadCount,
                items: kAvailableThreadOptions,
                batterySaverOverride: settings.batterySaverMode,
                onChanged: settings.batterySaverMode
                    ? null
                    : (val) {
                        if (val != null) {
                          settings.setDefaultThreadCount(val);
                          triggerHaptic(settings);
                        }
                      },
              ),
              SwitchTile(
                accentColor: accent,
                title: L10n.of(context, 'settings_adaptive_threads'),
                subtitle: L10n.of(context, 'settings_adaptive_threads_sub'),
                value: settings.adaptiveThreads,
                onChanged: (val) {
                  settings.setAdaptiveThreads(val);
                  triggerHaptic(settings);
                },
              ),
              SliderTile(
                accentColor: accent,
                title: L10n.of(context, 'settings_speed_limit'),
                subtitle: settings.speedLimitMb == 0
                    ? (isRtl ? 'غير محدود' : 'Unlimited (0 MB/s)')
                    : '${settings.speedLimitMb.toStringAsFixed(1)} MB/s',
                value: settings.speedLimitMb,
                min: 0,
                max: 100,
                divisions: 200,
                onChanged: (val) {
                  settings.setSpeedLimit(val);
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          SettingsSectionHeader(
            title:
                isRtl ? 'سلامة الملفات وإعادة المحاولة' : 'Integrity & Retries',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              SwitchTile(
                accentColor: accent,
                title: L10n.of(context, 'settings_auto_verify_checksum'),
                subtitle: L10n.of(context, 'settings_auto_verify_checksum_sub'),
                value: settings.autoVerifyChecksum,
                onChanged: (val) {
                  settings.setAutoVerifyChecksum(val);
                  triggerHaptic(settings);
                },
              ),
              SwitchTile(
                accentColor: accent,
                title: isRtl ? 'فحص سلامة الاستئناف' : 'Resume Integrity Check',
                subtitle: isRtl
                    ? 'أخذ عينات 64 كيلو بايت للتأكد من عدم تغير الملف على السيرفر'
                    : 'Spot-check 64KB samples at start/mid/end before resuming',
                value: settings.resumeIntegrityCheck,
                onChanged: (val) {
                  settings.setResumeIntegrityCheck(val);
                  triggerHaptic(settings);
                },
              ),
              SwitchTile(
                accentColor: accent,
                title: isRtl
                    ? 'إعادة المحاولة التلقائية'
                    : 'Auto-retry Failed Downloads',
                subtitle: isRtl
                    ? 'إعادة محاولة التحميلات الفاشلة تلقائياً بزيادة زمنية'
                    : 'Automatically retry failed HTTP connections with exponential backoff',
                value: settings.autoRetryEnabled,
                onChanged: (val) {
                  settings.setAutoRetryEnabled(val);
                  triggerHaptic(settings);
                },
              ),
              DropdownTile<int>(
                accentColor: accent,
                title:
                    isRtl ? 'أقصى عدد لمحاولات الإعادة' : 'Max Retry Attempts',
                subtitle: '${settings.maxRetries} attempts',
                value: settings.maxRetries,
                items: const [1, 2, 3, 5, 10],
                onChanged: (val) {
                  if (val != null) {
                    settings.setMaxRetries(val);
                    triggerHaptic(settings);
                  }
                },
              ),
              DropdownTile<int>(
                accentColor: accent,
                title: isRtl ? 'تأخير إعادة المحاولة' : 'Retry Delay',
                subtitle: '${settings.retryDelaySeconds} seconds',
                value: settings.retryDelaySeconds,
                items: const [5, 10, 30, 60],
                itemLabels: const {
                  5: '5s',
                  10: '10s',
                  30: '30s',
                  60: '60s',
                },
                onChanged: (val) {
                  if (val != null) {
                    settings.setRetryDelaySeconds(val);
                    triggerHaptic(settings);
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          SettingsSectionHeader(
            title: isRtl ? 'المجلدات والتنظيف' : 'Storage & Files',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              PathPickerTile(
                accentColor: accent,
                title: isRtl
                    ? 'مجلد التحميل الافتراضي'
                    : 'Default Download Folder',
                subtitle: settings.customDownloadPath?.isNotEmpty == true
                    ? settings.customDownloadPath!
                    : (isRtl
                        ? 'تلقائي (Downloads/XDM)'
                        : 'Default (Downloads/XDM)'),
                onTap: () async {
                  triggerHaptic(settings);
                  final uri = await FilePicker.pickDirectory();
                  final result = uri == null
                      ? null
                      : (uri.scheme == 'file'
                          ? uri.toFilePath()
                          : uri.toString());
                  if (result != null && result.isNotEmpty) {
                    await settings.setCustomDownloadPath(result);
                  }
                },
                onClear: settings.customDownloadPath != null
                    ? () {
                        settings.setCustomDownloadPath(null);
                        triggerHaptic(settings);
                      }
                    : null,
              ),
              if (kShowExperimentalSettings) ...[
                SwitchTile(
                  accentColor: accent,
                  title:
                      isRtl ? 'مجلدات فرعية حسب التصنيف' : 'Category Subfolders',
                  subtitle: isRtl
                      ? 'حفظ الملفات تلقائياً في مجلدات فرعية (Videos, Music, Documents...)'
                      : 'Automatically organize completed files into subfolders by category',
                  value: settings.categoryFolders,
                  onChanged: (val) {
                    settings.setCategoryFolders(val);
                    triggerHaptic(settings);
                  },
                ),
                DropdownTile<int>(
                  accentColor: accent,
                  title: isRtl ? 'التنظيف التلقائي للسجلات' : 'Auto-cleanup Logs',
                  subtitle: settings.cleanupDays == 0
                      ? (isRtl ? 'معطل' : 'Disabled (0 days)')
                      : '${settings.cleanupDays} days',
                  value: settings.cleanupDays,
                  items: const [0, 7, 30],
                  itemLabels: const {
                    0: 'DISABLED',
                    7: '7 DAYS',
                    30: '30 DAYS',
                  },
                  onChanged: (val) {
                    if (val != null) {
                      settings.setCleanupDays(val);
                      triggerHaptic(settings);
                    }
                  },
                ),
                DropdownTile<int>(
                  accentColor: accent,
                  title: isRtl
                      ? 'أقصى ملفات متزامنة لكل تورنت'
                      : 'Max Concurrent Files Per Torrent',
                  subtitle: settings.maxConcurrentFilesPerTorrent == 0
                      ? (isRtl ? 'غير محدود' : 'Unlimited (0)')
                      : '${settings.maxConcurrentFilesPerTorrent} files',
                  value: settings.maxConcurrentFilesPerTorrent,
                  items: const [0, 1, 2, 3, 5, 10],
                  onChanged: (val) {
                    if (val != null) {
                      settings.setMaxConcurrentFilesPerTorrent(val);
                      triggerHaptic(settings);
                    }
                  },
                ),
              ],
            ],
          ),
          const SizedBox(height: 16),
          SettingsSectionHeader(
            title: isRtl
                ? 'ملحقات المتصفح والتكامل'
                : 'Browser Plugins & Interception',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              ActionTile(
                accentColor: accent,
                icon: Icons.extension_rounded,
                title: isRtl
                    ? 'إعداد ملحقات المتصفح (Firefox & Safari)'
                    : 'Browser Plugins (Firefox & Safari)',
                subtitle: isRtl
                    ? 'إلغاء تنزيلات المتصفح تلقائياً وتحويلها إلى XDM'
                    : 'Auto-intercept & redirect downloads from Firefox Android & Safari iOS to XDM',
                onTap: () {
                  triggerHaptic(settings);
                  BrowserExtensionsSheet.show(context);
                },
              ),
              ActionTile(
                accentColor: accent,
                icon: Icons.rule_folder_rounded,
                title: isRtl
                    ? 'قواعد الدومين وفك الضغط التلقائي'
                    : 'Domain Rules & Auto-Unarchive',
                subtitle: isRtl
                    ? 'تخصيص مجلد الحفظ والسرعة وفك الضغط لكل موقع'
                    : 'Custom save folder, threads, speed cap & auto-extract per host',
                onTap: () {
                  triggerHaptic(settings);
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const DomainRulesScreen(),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
