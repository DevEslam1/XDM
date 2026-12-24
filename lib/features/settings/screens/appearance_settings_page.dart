import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../core/utils/responsive.dart';
import '../models/settings_search_entry.dart';
import '../provider/settings_provider.dart';
import '../widgets/settings_highlight_target.dart';
import '../widgets/settings_section_header.dart';
import '../widgets/settings_tiles.dart';

class AppearanceSettingsPage extends StatelessWidget with HapticHelper {
  const AppearanceSettingsPage({super.key});

  static Future<void> _pickTimeStatic(
    BuildContext context,
    String currentTime,
    ValueChanged<String> onSelect,
  ) async {
    final parts = currentTime.split(':');
    final initialHour = parts.length == 2 ? (int.tryParse(parts[0]) ?? 23) : 23;
    final initialMinute = parts.length == 2 ? (int.tryParse(parts[1]) ?? 0) : 0;

    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: initialHour, minute: initialMinute),
    );

    if (picked != null) {
      final h = picked.hour.toString().padLeft(2, '0');
      final m = picked.minute.toString().padLeft(2, '0');
      onSelect('$h:$m');
    }
  }

  static List<SettingSearchEntry> searchEntries(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
    final catTitle = isRtl ? 'عام والمظهر' : 'General & Appearance';

    return [
      SettingSearchEntry(
        id: 'appearance.theme_mode',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: isRtl ? 'وضع المظهر' : 'Theme Mode',
        subtitle: isRtl
            ? 'فاتح / داكن / أسود (AMOLED) / تتبع النظام'
            : 'Light / Dark / AMOLED / Follow System',
        keywords: const [
          'theme',
          'dark',
          'light',
          'amoled',
          'black',
          'mode',
          'system',
          'color',
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<String>(
            accentColor: accent,
            title: isRtl ? 'وضع المظهر' : 'Theme Mode',
            subtitle: isRtl
                ? 'فاتح / داكن / أسود (AMOLED) / تتبع النظام'
                : 'Light / Dark / AMOLED / Follow System',
            value: s.themeMode,
            items: const ['light', 'dark', 'amoled', 'system'],
            itemLabels: const {
              'light': 'LIGHT',
              'dark': 'DARK',
              'amoled': 'AMOLED',
              'system': 'SYSTEM',
            },
            onChanged: (val) {
              if (val != null) s.setThemeMode(val);
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'appearance.classic_ui',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: L10n.of(context, 'settings_classic_ui'),
        subtitle: L10n.of(context, 'settings_classic_ui_sub'),
        keywords: const ['classic', 'glass', 'ui', 'mode', 'blur'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: L10n.of(ctx, 'settings_classic_ui'),
            subtitle: s.batterySaverMode
                ? (isRtl
                    ? 'مفعل إجبارياً بسبب موفر البطارية'
                    : 'Forced ON by Battery Saver mode')
                : L10n.of(ctx, 'settings_classic_ui_sub'),
            value: s.classicUi,
            batterySaverOverride: s.batterySaverMode,
            onChanged: (val) => s.setClassicUi(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'appearance.neon_glow',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: isRtl ? 'تأثيرات التوهج النيون' : 'Neon Glow Effects',
        subtitle: isRtl
            ? 'تمكين التوهج الملون حول الأزرار والبطاقات'
            : 'Enable glowing neon accents on interactive buttons and panels',
        keywords: const ['glow', 'neon', 'effect', 'visual'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl ? 'تأثيرات التوهج النيون' : 'Neon Glow Effects',
            subtitle: isRtl
                ? 'تمكين التوهج الملون حول الأزرار والبطاقات'
                : 'Enable glowing neon accents on interactive buttons and panels',
            value: s.enableGlow,
            onChanged: (val) => s.setEnableGlow(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'appearance.grid_opacity',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: isRtl ? 'شفافية شبكة الخلفية' : 'Background Grid Opacity',
        subtitle: isRtl
            ? 'تعديل وضوح شبكة الخلفية'
            : 'Adjust background grid opacity',
        keywords: const ['grid', 'opacity', 'background', 'visual'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SliderTile(
            accentColor: accent,
            title: isRtl ? 'شفافية شبكة الخلفية' : 'Background Grid Opacity',
            subtitle: '${s.gridOpacity.round()}%',
            value: s.gridOpacity,
            min: 0,
            max: 40,
            divisions: 40,
            onChanged: (val) => s.setGridOpacity(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'appearance.reduce_visuals',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: isRtl ? 'تقليل المؤثرات البصرية' : 'Reduce Visual Effects',
        subtitle: isRtl
            ? 'تعطيل الخلفيات المتحركة لتوفير الأداء'
            : 'Disable animated grid lines and background blur for max performance',
        keywords: const [
          'reduce',
          'visual',
          'animation',
          'blur',
          'performance'
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl ? 'تقليل المؤثرات البصرية' : 'Reduce Visual Effects',
            subtitle: isRtl
                ? 'تعطيل الخلفيات المتحركة لتوفير الأداء'
                : 'Disable animated grid lines and background blur for max performance',
            value: s.reduceVisuals,
            onChanged: (val) => s.setReduceVisuals(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'appearance.language',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: L10n.of(context, 'settings_language'),
        subtitle: L10n.of(context, 'settings_language_sub'),
        keywords: const [
          'language',
          'locale',
          'arabic',
          'english',
          'rtl',
          'translation'
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<String>(
            accentColor: accent,
            title: L10n.of(ctx, 'settings_language'),
            subtitle: L10n.of(ctx, 'settings_language_sub'),
            value: s.languageCode,
            items: L10n.supportedLanguageCodes,
            itemLabels: const {
              'en': 'ENGLISH',
              'ar': 'العربية',
              'de': 'DEUTSCH',
              'es': 'ESPAÑOL',
              'fr': 'FRANÇAIS',
            },
            onChanged: (val) {
              if (val != null) s.setLanguageCode(val);
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'appearance.global_notifications',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: isRtl ? 'إشعارات النظام العامة' : 'Global Notifications',
        subtitle: isRtl
            ? 'إظهار شريط التقدم والتنبيهات عند اكتمال التحميل'
            : 'Show system progress bars and alerts when downloads complete',
        keywords: const ['notification', 'alert', 'tray', 'progress'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl ? 'إشعارات النظام العامة' : 'Global Notifications',
            subtitle: isRtl
                ? 'إظهار شريط التقدم والتنبيهات عند اكتمال التحميل'
                : 'Show system progress bars and alerts when downloads complete',
            value: s.notificationsEnabled,
            onChanged: (val) async {
              s.setNotificationsEnabled(val);
              if (!val) {
                await NotificationService().cancelAll();
              }
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'appearance.completion_chime',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: isRtl ? 'صوت التنبيه عند الإكمال' : 'Completion Chime',
        subtitle: isRtl
            ? 'تشغيل نغمة عند الانتهاء من تحميل الملف'
            : 'Play notification chime when a file finishes downloading',
        keywords: const ['sound', 'chime', 'audio', 'notification', 'complete'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl ? 'صوت التنبيه عند الإكمال' : 'Completion Chime',
            subtitle: isRtl
                ? 'تشغيل نغمة عند الانتهاء من تحميل الملف'
                : 'Play notification chime when a file finishes downloading',
            value: s.soundNotification,
            onChanged: (val) => s.setSoundNotification(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'appearance.haptics',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: L10n.of(context, 'settings_haptics'),
        subtitle: L10n.of(context, 'settings_haptics_sub'),
        keywords: const [
          'haptic',
          'haptics',
          'vibration',
          'vibrate',
          'feedback'
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: L10n.of(ctx, 'settings_haptics'),
            subtitle: L10n.of(ctx, 'settings_haptics_sub'),
            value: s.vibration,
            onChanged: (val) => s.setVibration(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'appearance.quiet_hours',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: isRtl ? 'تفعيل ساعات الهدوء' : 'Enable Quiet Hours',
        subtitle: isRtl
            ? 'كتم أصوات الإشعارات تلقائياً خلال الفترة المحددة'
            : 'Mute sounds and alert chimes during scheduled sleeping hours',
        keywords: const [
          'quiet',
          'hours',
          'mute',
          'silent',
          'sleep',
          'night',
          'dnd'
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl ? 'تفعيل ساعات الهدوء' : 'Enable Quiet Hours',
            subtitle: isRtl
                ? 'كتم أصوات الإشعارات تلقائياً خلال الفترة المحددة'
                : 'Mute sounds and alert chimes during scheduled sleeping hours',
            value: s.quietHoursEnabled,
            onChanged: (val) => s.setQuietHoursEnabled(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'appearance.quiet_hours_start',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: isRtl ? 'وقت البدء' : 'Quiet Hours Start',
        subtitle:
            isRtl ? 'بداية فترة ساعات الهدوء' : 'Start time for Quiet Hours',
        keywords: const ['quiet', 'hours', 'start', 'time', 'sleep'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => ActionSettingTile(
            accentColor: accent,
            title: isRtl ? 'وقت البدء' : 'Quiet Hours Start',
            subtitle: 'Starts at ${s.quietHoursStart}',
            buttonText: s.quietHoursStart,
            onTap: () => _pickTimeStatic(
              ctx,
              s.quietHoursStart,
              (val) => s.setQuietHoursStart(val),
            ),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'appearance.quiet_hours_end',
        categoryTitle: catTitle,
        categoryIndex: 0,
        title: isRtl ? 'وقت الانتهاء' : 'Quiet Hours End',
        subtitle:
            isRtl ? 'نهاية فترة ساعات الهدوء' : 'End time for Quiet Hours',
        keywords: const ['quiet', 'hours', 'end', 'time', 'sleep'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => ActionSettingTile(
            accentColor: accent,
            title: isRtl ? 'وقت الانتهاء' : 'Quiet Hours End',
            subtitle: 'Ends at ${s.quietHoursEnd}',
            buttonText: s.quietHoursEnd,
            onTap: () => _pickTimeStatic(
              ctx,
              s.quietHoursEnd,
              (val) => s.setQuietHoursEnd(val),
            ),
          ),
        ),
      ),
    ];
  }

  Future<void> _pickTime(
    BuildContext context,
    String currentTime,
    ValueChanged<String> onSelect,
  ) async {
    final parts = currentTime.split(':');
    final initialHour = parts.length == 2 ? (int.tryParse(parts[0]) ?? 23) : 23;
    final initialMinute = parts.length == 2 ? (int.tryParse(parts[1]) ?? 0) : 0;

    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: initialHour, minute: initialMinute),
    );

    if (picked != null) {
      final h = picked.hour.toString().padLeft(2, '0');
      final m = picked.minute.toString().padLeft(2, '0');
      onSelect('$h:$m');
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;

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
            title: isRtl ? 'المظهر والواجهة' : 'Theme & Display',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              DropdownTile<String>(
                accentColor: accent,
                title: isRtl ? 'وضع المظهر' : 'Theme Mode',
                subtitle: isRtl
                    ? 'فاتح / داكن / أسود (AMOLED) / تتبع النظام'
                    : 'Light / Dark / AMOLED / Follow System',
                value: settings.themeMode,
                items: const ['light', 'dark', 'amoled', 'system'],
                itemLabels: const {
                  'light': 'LIGHT',
                  'dark': 'DARK',
                  'amoled': 'AMOLED',
                  'system': 'SYSTEM',
                },
                onChanged: (val) {
                  if (val != null) {
                    settings.setThemeMode(val);
                    triggerHaptic(settings);
                  }
                },
              ),
              SwitchTile(
                accentColor: accent,
                title: L10n.of(context, 'settings_classic_ui'),
                subtitle: settings.batterySaverMode
                    ? (isRtl
                        ? 'مفعل إجبارياً بسبب موفر البطارية'
                        : 'Forced ON by Battery Saver mode')
                    : L10n.of(context, 'settings_classic_ui_sub'),
                value: settings.classicUi,
                batterySaverOverride: settings.batterySaverMode,
                onChanged: (val) {
                  settings.setClassicUi(val);
                  triggerHaptic(settings);
                },
              ),
              SwitchTile(
                accentColor: accent,
                title: isRtl ? 'تأثيرات التوهج النيون' : 'Neon Glow Effects',
                subtitle: isRtl
                    ? 'تمكين التوهج الملون حول الأزرار والبطاقات'
                    : 'Enable glowing neon accents on interactive buttons and panels',
                value: settings.enableGlow,
                onChanged: (val) {
                  settings.setEnableGlow(val);
                  triggerHaptic(settings);
                },
              ),
              SliderTile(
                accentColor: accent,
                title:
                    isRtl ? 'شفافية شبكة الخلفية' : 'Background Grid Opacity',
                subtitle: '${settings.gridOpacity.round()}%',
                value: settings.gridOpacity,
                min: 0,
                max: 40,
                divisions: 40,
                onChanged: (val) {
                  settings.setGridOpacity(val);
                },
              ),
              SwitchTile(
                accentColor: accent,
                title:
                    isRtl ? 'تقليل المؤثرات البصرية' : 'Reduce Visual Effects',
                subtitle: isRtl
                    ? 'تعطيل الخلفيات المتحركة لتوفير الأداء'
                    : 'Disable animated grid lines and background blur for max performance',
                value: settings.reduceVisuals,
                onChanged: (val) {
                  settings.setReduceVisuals(val);
                  triggerHaptic(settings);
                },
              ),
              DropdownTile<String>(
                accentColor: accent,
                title: L10n.of(context, 'settings_language'),
                subtitle: L10n.of(context, 'settings_language_sub'),
                value: settings.languageCode,
                items: L10n.supportedLanguageCodes,
                itemLabels: const {
                  'en': 'ENGLISH',
                  'ar': 'العربية',
                  'de': 'DEUTSCH',
                  'es': 'ESPAÑOL',
                  'fr': 'FRANÇAIS',
                },
                onChanged: (val) {
                  if (val != null) {
                    settings.setLanguageCode(val);
                    triggerHaptic(settings);
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 16),
          SettingsSectionHeader(
            title: isRtl ? 'التنبيهات والاهتزاز' : 'Alerts & Feedback',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              SwitchTile(
                accentColor: accent,
                title: isRtl ? 'إشعارات النظام العامة' : 'Global Notifications',
                subtitle: isRtl
                    ? 'إظهار شريط التقدم والتنبيهات عند اكتمال التحميل'
                    : 'Show system progress bars and alerts when downloads complete',
                value: settings.notificationsEnabled,
                onChanged: (val) async {
                  settings.setNotificationsEnabled(val);
                  triggerHaptic(settings);
                  if (!val) {
                    await NotificationService().cancelAll();
                  }
                },
              ),
              SwitchTile(
                accentColor: accent,
                title: isRtl ? 'صوت التنبيه عند الإكمال' : 'Completion Chime',
                subtitle: isRtl
                    ? 'تشغيل نغمة عند الانتهاء من تحميل الملف'
                    : 'Play notification chime when a file finishes downloading',
                value: settings.soundNotification,
                onChanged: (val) {
                  settings.setSoundNotification(val);
                  triggerHaptic(settings);
                },
              ),
              SwitchTile(
                accentColor: accent,
                title: L10n.of(context, 'settings_haptics'),
                subtitle: L10n.of(context, 'settings_haptics_sub'),
                value: settings.vibration,
                onChanged: (val) {
                  settings.setVibration(val);
                  triggerHaptic(settings);
                },
              ),
            ],
          ),
          const SizedBox(height: 16),
          SettingsSectionHeader(
            title: isRtl ? 'ساعات الهدوء (Quiet Hours)' : 'Quiet Hours',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              SettingsHighlightTarget(
                settingId: 'appearance.quiet_hours',
                child: SwitchTile(
                  accentColor: accent,
                  title: isRtl ? 'تفعيل ساعات الهدوء' : 'Enable Quiet Hours',
                  subtitle: isRtl
                      ? 'كتم أصوات الإشعارات تلقائياً خلال الفترة المحددة'
                      : 'Mute sounds and alert chimes during scheduled sleeping hours',
                  value: settings.quietHoursEnabled,
                  onChanged: (val) {
                    settings.setQuietHoursEnabled(val);
                    triggerHaptic(settings);
                  },
                ),
              ),
              if (settings.quietHoursEnabled) ...[
                ActionSettingTile(
                  accentColor: accent,
                  title: isRtl ? 'وقت البدء' : 'Quiet Hours Start',
                  subtitle: 'Starts at ${settings.quietHoursStart}',
                  buttonText: settings.quietHoursStart,
                  onTap: () => _pickTime(
                    context,
                    settings.quietHoursStart,
                    (val) => settings.setQuietHoursStart(val),
                  ),
                ),
                ActionSettingTile(
                  accentColor: accent,
                  title: isRtl ? 'وقت الانتهاء' : 'Quiet Hours End',
                  subtitle: 'Ends at ${settings.quietHoursEnd}',
                  buttonText: settings.quietHoursEnd,
                  onTap: () => _pickTime(
                    context,
                    settings.quietHoursEnd,
                    (val) => settings.setQuietHoursEnd(val),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
