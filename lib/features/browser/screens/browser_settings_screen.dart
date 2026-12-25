import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/section_header.dart';
import '../../settings/provider/settings_provider.dart';
import '../services/ad_blocker_service.dart';
import '../services/search_engine_config.dart';
import 'custom_filter_lists_screen.dart';
import 'script_manager_screen.dart';

/// Browser settings screen with search-engine picker, media sniffer toggle,
/// privacy features, max tabs slider, and web rendering options.
class BrowserSettingsScreen extends StatefulWidget {
  final bool isSnifferEnabled;
  final ValueChanged<bool>? onSnifferChanged;

  const BrowserSettingsScreen({
    super.key,
    this.isSnifferEnabled = true,
    this.onSnifferChanged,
  });

  @override
  State<BrowserSettingsScreen> createState() => _BrowserSettingsScreenState();
}

class _BrowserSettingsScreenState extends State<BrowserSettingsScreen>
    with HapticHelper {
  late bool _snifferEnabled;
  final AdBlockerService _adBlocker = AdBlockerService.instance;

  @override
  void initState() {
    super.initState();
    _snifferEnabled = widget.isSnifferEnabled;
    _adBlocker.addListener(_onAdBlockerStateChanged);
  }

  @override
  void didUpdateWidget(covariant BrowserSettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isSnifferEnabled != widget.isSnifferEnabled &&
        _snifferEnabled != widget.isSnifferEnabled) {
      _snifferEnabled = widget.isSnifferEnabled;
    }
  }

  @override
  void dispose() {
    _adBlocker.removeListener(_onAdBlockerStateChanged);
    super.dispose();
  }

  void _onAdBlockerStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isAmoled = isDark && settings.isAmoledMode;
    final highContrast = MediaQuery.highContrastOf(context);
    final isRtl = L10n.isRtl(context);

    final bgClr = AppTheme.getBackground(isDark, isAmoled: isAmoled);
    final textClr = highContrast
        ? (isDark ? AppTheme.hcTextDark : AppTheme.hcTextLight)
        : AppTheme.textPrimaryOf(isDark);
    final subtitleClr = AppTheme.textSecondaryOf(isDark);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;

    final currentEngine = SearchEngineConfig.isValid(settings.searchEngine)
        ? settings.searchEngine
        : 'Google';

    return Scaffold(
      backgroundColor: bgClr,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          isRtl ? 'إعدادات المتصفح' : 'Browser Settings',
          style: TextStyle(
            color: textClr,
            fontSize: 18,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.2,
          ),
        ),
        centerTitle: false,
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          icon: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.arrow_back_rounded, color: accent, size: 20),
          ),
          onPressed: () {
            HapticHelper.triggerHaptic(settings);
            final nav = Navigator.maybeOf(context);
            if (nav != null && nav.canPop()) nav.pop();
          },
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          SectionHeader(
            title: isRtl ? 'البحث والأداء' : 'Search Engine',
            subtitle: isRtl
                ? 'اختر محرك البحث الافتراضي'
                : 'Choose your default search provider',
            icon: Icons.search_rounded,
            isDark: isDark,
            accentColor: accent,
          ),
          const SizedBox(height: 10),
          SettingsCard(
            isDark: isDark,
            isAmoled: isAmoled,
            highContrast: highContrast,
            children: [
              Material(
                type: MaterialType.transparency,
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  leading: _SettingIconBadge(
                    icon: Icons.travel_explore_rounded,
                    color: accent,
                    isDark: isDark,
                  ),
                  title: Text(
                    isRtl ? 'محرك البحث' : 'Default Search Engine',
                    style: TextStyle(
                      color: textClr,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  subtitle: Text(
                    currentEngine,
                    style: TextStyle(
                      color: accent,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                  trailing: PopupMenuButton<String>(
                    initialValue: currentEngine,
                    tooltip:
                        isRtl ? 'تغيير محرك البحث' : 'Select search engine',
                    color: AppTheme.surfaceColor(
                      isDark,
                      isAmoled: isAmoled,
                      elevated: true,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: AppTheme.hairlineBorder(
                          isDark,
                          isAmoled: isAmoled,
                          strong: true,
                        ),
                      ),
                    ),
                    onSelected: (engine) {
                      HapticHelper.triggerHaptic(settings);
                      settings.setSearchEngine(engine);
                    },
                    itemBuilder: (context) =>
                        SearchEngineConfig.engines.map((e) {
                      return PopupMenuItem<String>(
                        value: e.name,
                        child: Row(
                          children: [
                            Icon(
                              e.name == currentEngine
                                  ? Icons.radio_button_checked_rounded
                                  : Icons.radio_button_off_rounded,
                              size: 16,
                              color: e.name == currentEngine
                                  ? accent
                                  : AppTheme.textMutedOf(isDark),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              e.name,
                              style: TextStyle(
                                color: e.name == currentEngine
                                    ? textClr
                                    : subtitleClr,
                                fontWeight: e.name == currentEngine
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: DmxTokens.touchTargetMin,
                      ),
                      child: Center(
                        widthFactor: 1.0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                currentEngine,
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.arrow_drop_down_rounded,
                                color: accent,
                                size: 18,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          SectionHeader(
            title: isRtl ? 'الحماية والخصوصية' : 'Privacy & Security',
            subtitle: isRtl
                ? 'إعدادات الأمان ومنع التتبع وحفظ السجل'
                : 'Ad blocker, sniffer, history & anti-tracking',
            icon: Icons.security_rounded,
            isDark: isDark,
            accentColor: accent,
          ),
          const SizedBox(height: 10),
          SettingsCard(
            isDark: isDark,
            isAmoled: isAmoled,
            highContrast: highContrast,
            children: [
              _buildSettingsSwitch(
                context: context,
                icon: _adBlocker.isEnabled
                    ? Icons.shield_rounded
                    : Icons.shield_outlined,
                title: isRtl ? 'مانع الإعلانات' : 'Ad Blocker',
                subtitle: isRtl
                    ? 'حجب الإعلانات والنوافذ المنبثقة التلقائية'
                    : 'Block ads, popups & trackers',
                value: _adBlocker.isEnabled,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  _adBlocker.setEnabled(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: _snifferEnabled
                    ? Icons.radar_rounded
                    : Icons.radar_outlined,
                title: isRtl ? 'كاشف الوسائط' : 'Media Sniffer',
                subtitle: isRtl
                    ? 'الكشف عن الفيديوهات وملفات الصوت للتحميل'
                    : 'Detect downloadable videos & audio',
                value: _snifferEnabled,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  setState(() => _snifferEnabled = val);
                  widget.onSnifferChanged?.call(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: Icons.download_for_offline_outlined,
                title: isRtl ? 'تأكيد قبل التحميل' : 'Ask Before Downloading',
                subtitle: isRtl
                    ? 'عرض نافذة لتعديل اسم الملف والتصنيف قبل بدء التحميل'
                    : 'Show filename & category confirmation sheet before downloading',
                value: settings.askBeforeDownloading,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setAskBeforeDownloading(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: Icons.history_toggle_off_rounded,
                title: isRtl ? 'حفظ السجل' : 'Save Browsing History',
                subtitle: isRtl
                    ? 'تسجيل المواقع المزارة في السجل'
                    : 'Keep record of visited websites',
                value: settings.saveBrowserHistory,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setSaveBrowserHistory(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: Icons.lock_outline_rounded,
                title: isRtl ? 'الاتصال الآمن فقط (HTTPS)' : 'HTTPS-Only Mode',
                subtitle: isRtl
                    ? 'ترقية جميع الاتصالات إلى HTTPS المشفر'
                    : 'Upgrade insecure HTTP requests to HTTPS',
                value: settings.httpsOnly,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setHttpsOnly(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: Icons.fingerprint_rounded,
                title: isRtl ? 'مقاومة التتبع الرقمي' : 'Anti-Fingerprinting',
                subtitle: isRtl
                    ? 'حماية هوية المتصفح من التعقب'
                    : 'Shield canvas, audio & navigator fingerprinting',
                value: settings.antiFingerprinting,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setAntiFingerprinting(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: Icons.password_rounded,
                title: isRtl ? 'الملء التلقائي للنماذج' : 'Form Autofill',
                subtitle: isRtl
                    ? 'حفظ وتعبئة حقول النماذج تلقائياً (بدون كلمات المرور)'
                    : 'Save & autofill form inputs (not passwords)',
                value: settings.formAutofill,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setFormAutofill(val);
                },
              ),
            ],
          ),
          const SizedBox(height: 24),
          SectionHeader(
            title: isRtl
                ? 'علامات التبويب والموارد'
                : 'Tabs & Resource Management',
            subtitle: isRtl
                ? 'الحد الأقصى للألسنة وإدارة الذاكرة'
                : 'Maximum tabs limit and memory allocation',
            icon: Icons.tab_rounded,
            isDark: isDark,
            accentColor: accent,
          ),
          const SizedBox(height: 10),
          SettingsCard(
            isDark: isDark,
            isAmoled: isAmoled,
            highContrast: highContrast,
            children: [
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _SettingIconBadge(
                          icon: Icons.layers_rounded,
                          color: accent,
                          isDark: isDark,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            isRtl ? 'أقصى عدد للألسنة' : 'Max Open Tabs',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: textClr,
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '${settings.maxTabs}',
                            style: TextStyle(
                              color: accent,
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Slider(
                      value: settings.maxTabs.toDouble().clamp(4.0, 30.0),
                      min: 4.0,
                      max: 30.0,
                      divisions: 26,
                      label: '${settings.maxTabs}',
                      semanticFormatterCallback: (v) =>
                          isRtl ? '${v.round()} تبويب' : '${v.round()} tabs',
                      activeColor: accent,
                      inactiveColor: isDark
                          ? AppTheme.glassBorder
                          : AppTheme.lightGlassBorder,
                      onChanged: (v) {
                        HapticHelper.triggerHaptic(settings);
                        settings.maxTabs = v.round();
                      },
                    ),
                    Text(
                      isRtl
                          ? 'عند تجاوز الحد، يتم تعليق الألسنة غير النشطة لتوفير الذاكرة'
                          : 'Inactive tabs are suspended when exceeding limit to preserve RAM',
                      style: TextStyle(color: subtitleClr, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          SectionHeader(
            title: isRtl ? 'العرض والتصفح' : 'Display & Web Rendering',
            subtitle: isRtl
                ? 'تخصيص طريقة عرض الصفحات'
                : 'Customize page rendering options',
            icon: Icons.tune_rounded,
            isDark: isDark,
            accentColor: accent,
          ),
          const SizedBox(height: 10),
          SettingsCard(
            isDark: isDark,
            isAmoled: isAmoled,
            highContrast: highContrast,
            children: [
              _buildSettingsSwitch(
                context: context,
                icon: settings.desktopMode
                    ? Icons.desktop_mac_rounded
                    : Icons.smartphone_rounded,
                title: isRtl ? 'وضع سطح المكتب' : 'Desktop Mode',
                subtitle: isRtl
                    ? 'طلب نسَخ سطح المكتب من المواقع تلقائياً'
                    : 'Request desktop version of websites',
                value: settings.desktopMode,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setDesktopMode(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: Icons.zoom_in_rounded,
                title: isRtl ? 'التقريب بالأصابع' : 'Pinch to Zoom',
                subtitle: isRtl
                    ? 'السماح بالتقريب على جميع الصفحات'
                    : 'Allow zoom gesture on all web pages',
                value: settings.pinchToZoom,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setPinchToZoom(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: settings.forceDarkMode
                    ? Icons.dark_mode_rounded
                    : Icons.light_mode_outlined,
                title: L10n.of(context, 'browser_force_dark_mode'),
                subtitle: L10n.of(context, 'browser_force_dark_mode_sub'),
                value: settings.forceDarkMode,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setForceDarkMode(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: Icons.vertical_align_bottom_rounded,
                title: isRtl ? 'شريط العنوان في الأسفل' : 'Bottom Address Bar',
                subtitle: isRtl
                    ? 'نقل شريط العنوان للأسفل لتسهيل الاستخدام بيد واحدة'
                    : 'Move the address bar to the bottom for one-handed reach',
                value: settings.bottomAddressBar,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setBottomAddressBar(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: Icons.unfold_less_rounded,
                title: isRtl
                    ? 'إخفاء الشريط تلقائياً عند التمرير'
                    : 'Auto-Hide Toolbar on Scroll',
                subtitle: isRtl
                    ? 'إخفاء شريط المتصفح عند التمرير للأسفل لإظهار محتوى أكبر'
                    : 'Hide browser toolbar while scrolling down for more screen space',
                value: settings.autoHideToolbar,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setAutoHideToolbar(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: settings.blockImages
                    ? Icons.hide_image_rounded
                    : Icons.image_rounded,
                title: isRtl ? 'حظر الصور' : 'Block Images',
                subtitle: isRtl
                    ? 'توفير البيانات وعدم تحميل الصور'
                    : 'Save data by hiding web images',
                value: settings.blockImages,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setBlockImages(val);
                },
              ),
              _divider(isDark),
              _buildSettingsSwitch(
                context: context,
                icon: Icons.open_in_new_rounded,
                title: isRtl
                    ? 'فتح الروابط في التطبيقات'
                    : 'Open Links in External App',
                subtitle: isRtl
                    ? 'توجيه روابط التطبيقات المخصصة تلقائياً'
                    : 'Open app-specific URLs in external apps',
                value: settings.openLinksInApp,
                accent: accent,
                textClr: textClr,
                subtitleClr: subtitleClr,
                isDark: isDark,
                onChanged: (val) {
                  HapticHelper.triggerHaptic(settings);
                  settings.setOpenLinksInApp(val);
                },
              ),
            ],
          ),
          const SizedBox(height: 24),
          SectionHeader(
            title: isRtl ? 'أدوات المطورين والسكربتات' : 'Developer & Scripts',
            subtitle: isRtl
                ? 'إدارة السكربتات والأنماط المخصصة'
                : 'Manage custom scripts and styles',
            icon: Icons.code_rounded,
            isDark: isDark,
            accentColor: accent,
          ),
          const SizedBox(height: 10),
          SettingsCard(
            isDark: isDark,
            isAmoled: isAmoled,
            highContrast: highContrast,
            children: [
              Material(
                type: MaterialType.transparency,
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  leading: _SettingIconBadge(
                    icon: Icons.code_rounded,
                    color: accent,
                    isDark: isDark,
                  ),
                  title: Text(
                    isRtl ? 'سكربتات و CSS مخصص' : 'Custom JS & CSS Scripts',
                    style: TextStyle(
                      color: textClr,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  subtitle: Text(
                    isRtl
                        ? 'إدارة وحقن كود JavaScript/CSS مخصص للصفحات'
                        : 'Inject user scripts & styles into web pages',
                    style: TextStyle(color: subtitleClr, fontSize: 12),
                  ),
                  trailing: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      isRtl
                          ? Icons.chevron_left_rounded
                          : Icons.chevron_right_rounded,
                      color: accent,
                      size: 20,
                    ),
                  ),
                  onTap: () {
                    HapticHelper.triggerHaptic(settings);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const ScriptManagerScreen(),
                      ),
                    );
                  },
                ),
              ),
              _divider(isDark),
              Material(
                type: MaterialType.transparency,
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  leading: _SettingIconBadge(
                    icon: Icons.shield_outlined,
                    color: accent,
                    isDark: isDark,
                  ),
                  title: Text(
                    isRtl ? 'قوائم حظر الإعلانات المخصصة' : 'Custom Filter Lists',
                    style: TextStyle(
                      color: textClr,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  subtitle: Text(
                    isRtl
                        ? 'إضافة قوائم مثل EasyList العربية أو AdGuard Annoyances'
                        : 'Subscribe to EasyList Arabic, AdGuard Annoyances & custom lists',
                    style: TextStyle(color: subtitleClr, fontSize: 12),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: subtitleClr,
                  ),
                  onTap: () {
                    HapticHelper.triggerHaptic(settings);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const CustomFilterListsScreen(),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Center(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 16,
                    color: subtitleClr.withValues(alpha: 0.6),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    isRtl
                        ? 'يتم حفظ التغييرات تلقائياً'
                        : 'Changes are saved automatically',
                    style: TextStyle(
                      color: subtitleClr.withValues(alpha: 0.7),
                      fontSize: 11,
                      fontStyle: FontStyle.italic,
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

  Widget _divider(bool isDark) => Divider(
        height: 1,
        thickness: 0.5,
        indent: 56,
        endIndent: 16,
        color: isDark ? AppTheme.borderSubtle : AppTheme.lightBorderSubtle,
      );

  Widget _buildSettingsSwitch({
    required BuildContext context,
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required Color accent,
    required Color textClr,
    required Color subtitleClr,
    required bool isDark,
    required ValueChanged<bool> onChanged,
  }) {
    return Material(
      type: MaterialType.transparency,
      clipBehavior: Clip.antiAlias,
      child: SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        secondary: _SettingIconBadge(
          icon: icon,
          color: value ? accent : AppTheme.textMutedOf(isDark),
          isDark: isDark,
        ),
        title: Text(
          title,
          style: TextStyle(
            color: textClr,
            fontWeight: FontWeight.w600,
            fontSize: 14,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: TextStyle(
            color: subtitleClr,
            fontSize: 12,
          ),
        ),
        activeThumbColor: accent,
        value: value,
        onChanged: onChanged,
      ),
    );
  }
}

class SettingsCard extends StatelessWidget {
  final List<Widget> children;
  final bool isDark;
  final bool isAmoled;
  final bool highContrast;

  const SettingsCard({
    super.key,
    required this.children,
    required this.isDark,
    this.isAmoled = false,
    this.highContrast = false,
  });

  @override
  Widget build(BuildContext context) {
    final bg = isAmoled
        ? AppTheme.amoledCardBg
        : (isDark ? AppTheme.cardBg : AppTheme.lightCardBg);
    final borderClr = highContrast
        ? (isDark ? AppTheme.hcBorderDark : AppTheme.hcBorderLight)
        : (isDark
            ? AppTheme.border.withValues(alpha: 0.4)
            : AppTheme.lightBorder);

    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: borderClr, width: highContrast ? 1.4 : 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: children,
      ),
    );
  }
}

class _SettingIconBadge extends StatelessWidget {
  final IconData icon;
  final Color color;
  final bool isDark;

  const _SettingIconBadge({
    required this.icon,
    required this.color,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, color: color, size: 20),
    );
  }
}
