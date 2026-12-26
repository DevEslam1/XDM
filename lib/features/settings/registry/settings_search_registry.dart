import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/localization.dart';
import '../../browser/screens/browser_settings_screen.dart';
import '../models/settings_search_entry.dart';
import '../screens/advanced_settings_page.dart';
import '../screens/android_power_screen.dart';
import '../screens/appearance_settings_page.dart';
import '../screens/backup_restore_screen.dart';
import '../screens/domain_rules_screen.dart';
import '../screens/downloads_settings_page.dart';
import '../screens/network_settings_page.dart';
import '../screens/power_settings_page.dart';
import '../screens/remote_control_screen.dart';
import '../screens/rss_rules_screen.dart';
import '../screens/speed_profiles_screen.dart';
import '../screens/torrent_settings_page.dart';

/// Auto-derived search registry aggregating every settings page's live entries.
class SettingsSearchRegistry {
  const SettingsSearchRegistry._();

  static Widget _subScreenTile({
    required BuildContext context,
    required IconData icon,
    required Color accentColor,
    required String title,
    required String subtitle,
    required WidgetBuilder pageBuilder,
  }) {
    return ListTile(
      leading: Icon(icon, color: accentColor),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () {
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: pageBuilder),
        );
      },
    );
  }

  static List<SettingSearchEntry> _subScreenEntries(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);
    final accentBlue = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final accentPurple =
        isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    final accentOrange =
        isDark ? AppTheme.neonOrange : AppTheme.lightNeonOrange;
    final accentGreen = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;

    final advCat = isRtl ? 'متقدم' : 'Advanced';
    final netCat = isRtl ? 'الشبكة' : 'Network';
    final powCat = isRtl ? 'الأداء والموارد' : 'Performance & Resources';

    return [
      SettingSearchEntry(
        id: 'subscreen.browser_settings',
        categoryTitle: netCat,
        categoryIndex: 2,
        title: isRtl ? 'إعدادات المتصفح' : 'Browser Settings',
        subtitle: isRtl
            ? 'مانع الإعلانات ومحرك البحث والخصوصية'
            : 'Ad blocker, search engine, privacy & tracking protection',
        keywords: const [
          'browser',
          'adblock',
          'search engine',
          'privacy',
          'cookies',
          'user agent',
          'المتصفح',
        ],
        accentColor: accentBlue,
        builder: (ctx) => _subScreenTile(
          context: ctx,
          icon: Icons.public_rounded,
          accentColor: accentBlue,
          title: isRtl ? 'إعدادات المتصفح' : 'Browser Settings',
          subtitle: isRtl
              ? 'مانع الإعلانات ومحرك البحث والخصوصية'
              : 'Ad blocker, search engine, privacy & tracking protection',
          pageBuilder: (_) => const BrowserSettingsScreen(),
        ),
      ),
      SettingSearchEntry(
        id: 'subscreen.android_power',
        categoryTitle: powCat,
        categoryIndex: 5,
        title: isRtl ? 'حماية الحرارة والبطارية' : 'Android Thermal & Power Guard',
        subtitle: isRtl
            ? 'إيقاف تلقائي عند سخونة البطارية أو انخفاض الشحن'
            : 'Thermal guard, charge-only mode, min battery & auto media scan',
        keywords: const [
          'thermal',
          'temperature',
          'battery',
          'charge only',
          'media scan',
          'autostart',
          'الحرارة',
          'البطارية',
        ],
        accentColor: accentOrange,
        builder: (ctx) => _subScreenTile(
          context: ctx,
          icon: Icons.thermostat_rounded,
          accentColor: accentOrange,
          title: isRtl ? 'حماية الحرارة والبطارية' : 'Android Thermal & Power Guard',
          subtitle: isRtl
              ? 'إيقاف تلقائي عند سخونة البطارية أو انخفاض الشحن'
              : 'Thermal guard, charge-only mode, min battery & auto media scan',
          pageBuilder: (_) => const AndroidPowerScreen(),
        ),
      ),
      SettingSearchEntry(
        id: 'subscreen.backup_restore',
        categoryTitle: advCat,
        categoryIndex: 4,
        title: isRtl ? 'النسخ الاحتياطي والاستعادة' : 'Backup & Restore',
        subtitle: isRtl
            ? 'تصدير واستيراد الإعدادات والمهام (مع تشفير AES-256)'
            : 'Export & import settings, rules, and tasks with AES-256 encryption',
        keywords: const [
          'backup',
          'restore',
          'export',
          'import',
          'encrypt',
          'aes',
          'النسخ الاحتياطي',
        ],
        accentColor: accentPurple,
        builder: (ctx) => _subScreenTile(
          context: ctx,
          icon: Icons.backup_rounded,
          accentColor: accentPurple,
          title: isRtl ? 'النسخ الاحتياطي والاستعادة' : 'Backup & Restore',
          subtitle: isRtl
              ? 'تصدير واستيراد الإعدادات والمهام (مع تشفير AES-256)'
              : 'Export & import settings, rules, and tasks with AES-256 encryption',
          pageBuilder: (_) => const BackupRestoreScreen(),
        ),
      ),
      SettingSearchEntry(
        id: 'subscreen.domain_rules',
        categoryTitle: netCat,
        categoryIndex: 2,
        title: isRtl ? 'قواعد النطاقات' : 'Domain Rules',
        subtitle: isRtl
            ? 'إعدادات مخصصة لكل موقع (السرعة، الخيوط، البروكسي، الترويسات)'
            : 'Per-domain connections, speed caps, headers & proxy overrides',
        keywords: const [
          'domain',
          'rules',
          'host',
          'per-site',
          'wildcard',
          'قواعد النطاقات',
        ],
        accentColor: accentBlue,
        builder: (ctx) => _subScreenTile(
          context: ctx,
          icon: Icons.dns_rounded,
          accentColor: accentBlue,
          title: isRtl ? 'قواعد النطاقات' : 'Domain Rules',
          subtitle: isRtl
              ? 'إعدادات مخصصة لكل موقع (السرعة، الخيوط، البروكسي، الترويسات)'
              : 'Per-domain connections, speed caps, headers & proxy overrides',
          pageBuilder: (_) => const DomainRulesScreen(),
        ),
      ),
      SettingSearchEntry(
        id: 'subscreen.remote_control',
        categoryTitle: advCat,
        categoryIndex: 4,
        title: isRtl ? 'التحكم عن بُعد (Remote Web UI)' : 'Remote Control & Web UI',
        subtitle: isRtl
            ? 'تشغيل لوحة التحكم المحلية والوصول عبر الشبكة (LAN)'
            : 'Embedded HTTP API, LAN access, bearer token & web dashboard',
        keywords: const [
          'remote',
          'web ui',
          'api',
          'lan',
          'token',
          'dashboard',
          'التحكم عن بعد',
        ],
        accentColor: accentGreen,
        builder: (ctx) => _subScreenTile(
          context: ctx,
          icon: Icons.router_rounded,
          accentColor: accentGreen,
          title: isRtl ? 'التحكم عن بُعد (Remote Web UI)' : 'Remote Control & Web UI',
          subtitle: isRtl
              ? 'تشغيل لوحة التحكم المحلية والوصول عبر الشبكة (LAN)'
              : 'Embedded HTTP API, LAN access, bearer token & web dashboard',
          pageBuilder: (_) => const RemoteControlScreen(),
        ),
      ),
      SettingSearchEntry(
        id: 'subscreen.rss_rules',
        categoryTitle: advCat,
        categoryIndex: 4,
        title: isRtl ? 'قواعد RSS التلقائية' : 'RSS Auto-Download Rules',
        subtitle: isRtl
            ? 'متابعة خلاصات RSS وتحميل الحلقات والتحديثات تلقائياً'
            : 'Subscribe to RSS/Atom feeds with regex & size filters',
        keywords: const [
          'rss',
          'atom',
          'feed',
          'auto download',
          'regex',
          'خلاصات',
        ],
        accentColor: accentPurple,
        builder: (ctx) => _subScreenTile(
          context: ctx,
          icon: Icons.rss_feed_rounded,
          accentColor: accentPurple,
          title: isRtl ? 'قواعد RSS التلقائية' : 'RSS Auto-Download Rules',
          subtitle: isRtl
              ? 'متابعة خلاصات RSS وتحميل الحلقات والتحديثات تلقائياً'
              : 'Subscribe to RSS/Atom feeds with regex & size filters',
          pageBuilder: (_) => const RssRulesScreen(),
        ),
      ),
      SettingSearchEntry(
        id: 'subscreen.speed_profiles',
        categoryTitle: powCat,
        categoryIndex: 5,
        title: isRtl ? 'جداول حدود السرعة' : 'Speed Profiles & Scheduler',
        subtitle: isRtl
            ? 'تحديد سرعة التحميل والرفع حسب الوقت والأيام'
            : 'Time-of-day bandwidth schedules for download & upload caps',
        keywords: const [
          'speed',
          'profile',
          'schedule',
          'bandwidth',
          'throttle',
          'حدود السرعة',
        ],
        accentColor: accentOrange,
        builder: (ctx) => _subScreenTile(
          context: ctx,
          icon: Icons.speed_rounded,
          accentColor: accentOrange,
          title: isRtl ? 'جداول حدود السرعة' : 'Speed Profiles & Scheduler',
          subtitle: isRtl
              ? 'تحديد سرعة التحميل والرفع حسب الوقت والأيام'
              : 'Time-of-day bandwidth schedules for download & upload caps',
          pageBuilder: (_) => const SpeedProfilesScreen(),
        ),
      ),
    ];
  }

  static List<SettingSearchEntry> entries(BuildContext context) {
    return [
      ...AppearanceSettingsPage.searchEntries(context),
      ...DownloadsSettingsPage.searchEntries(context),
      ...NetworkSettingsPage.searchEntries(context),
      ...TorrentSettingsPage.searchEntries(context),
      ...AdvancedSettingsPage.searchEntries(context),
      ...PowerSettingsPage.searchEntries(context),
      ..._subScreenEntries(context),
    ];
  }
}
