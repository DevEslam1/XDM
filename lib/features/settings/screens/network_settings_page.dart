import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/dio_client_pool.dart';
import '../../../core/services/torrent_service.dart';
import '../../../core/services/xdm_backend_client.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../core/utils/responsive.dart';
import '../../../features/browser/services/ad_blocker_service.dart';
import '../../../features/browser/services/adblock_filter_updater.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/neon_glow_button.dart';
import '../../../shared/widgets/themed_snackbar.dart';
import '../models/settings_search_entry.dart';
import '../provider/settings_provider.dart';
import '../widgets/settings_highlight_target.dart';
import '../widgets/settings_section_header.dart';
import '../widgets/settings_tiles.dart';

class NetworkSettingsPage extends StatefulWidget {
  /// Optional async hook invoked when applying proxy & SSL settings,
  /// allowing tests to deterministically exercise loading/error/retry/success.
  final Future<void> Function(SettingsProvider settings)? onApplyProxy;

  const NetworkSettingsPage({super.key, this.onApplyProxy});

  /// Mirrors the persisted httpsOnly + proxy settings into [DioNetworkPolicy].
  static void syncPolicyFromSettings(SettingsProvider settings) {
    DioNetworkPolicy.instance.update(
      httpsOnly: settings.httpsOnly,
      enableProxy: settings.enableProxy,
      proxyType: ProxyType.fromString(settings.proxyType),
      proxyHost: settings.proxyHost,
      proxyPort: settings.proxyPort,
      proxyUsername: settings.proxyUsername ?? '',
      proxyPassword: settings.proxyPassword ?? '',
    );
  }

  static List<SettingSearchEntry> searchEntries(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    final catTitle = isRtl ? 'الشبكة والأمان' : 'Network & Security';

    return [
      SettingSearchEntry(
        id: 'network.wifi_only',
        categoryTitle: catTitle,
        categoryIndex: 2,
        title: L10n.of(context, 'settings_wifi_only'),
        subtitle: L10n.of(context, 'settings_wifi_only_sub'),
        keywords: const [
          'wifi',
          'wi-fi',
          'cellular',
          'mobile',
          'data',
          'network'
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: L10n.of(ctx, 'settings_wifi_only'),
            subtitle: L10n.of(ctx, 'settings_wifi_only_sub'),
            value: s.wifiOnly,
            onChanged: (val) => s.setWifiOnly(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'network.https_only',
        categoryTitle: catTitle,
        categoryIndex: 2,
        title: L10n.of(context, 'settings_https_only'),
        subtitle: L10n.of(context, 'settings_https_only_sub'),
        keywords: const ['https', 'ssl', 'tls', 'security', 'encrypt', 'http'],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: L10n.of(ctx, 'settings_https_only'),
            subtitle: L10n.of(ctx, 'settings_https_only_sub'),
            value: s.httpsOnly,
            onChanged: (val) {
              s.setHttpsOnly(val);
              syncPolicyFromSettings(s);
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'network.anti_fingerprinting',
        categoryTitle: catTitle,
        categoryIndex: 2,
        title: isRtl
            ? 'حماية ضد تتبع البصمة الرقمية'
            : 'Anti-Fingerprinting Protection',
        subtitle: isRtl
            ? 'إخفاء بصمات الأتمتة navigator.webdriver في المتصفح'
            : 'Obscure navigator.webdriver & WebView signatures to prevent bot detection',
        keywords: const [
          'fingerprint',
          'privacy',
          'webdriver',
          'bot',
          'tracking'
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => SwitchTile(
            accentColor: accent,
            title: isRtl
                ? 'حماية ضد تتبع البصمة الرقمية'
                : 'Anti-Fingerprinting Protection',
            subtitle: isRtl
                ? 'إخفاء بصمات الأتمتة navigator.webdriver في المتصفح'
                : 'Obscure navigator.webdriver & WebView signatures to prevent bot detection',
            value: s.antiFingerprinting,
            onChanged: (val) => s.setAntiFingerprinting(val),
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'network.proxy_type',
        categoryTitle: catTitle,
        categoryIndex: 2,
        title: isRtl ? 'نوع الوكيل' : 'Proxy Type',
        subtitle: isRtl
            ? 'HTTP يُطبّق على التنزيلات؛ SOCKS5 للتورنت'
            : 'HTTP applies to downloads; SOCKS5 is torrent-only',
        keywords: const [
          'proxy',
          'socks',
          'socks5',
          'http',
          'host',
          'port',
          'tunnel',
          'vpn',
          'network',
        ],
        accentColor: accent,
        builder: (ctx) => Consumer<SettingsProvider>(
          builder: (ctx, s, _) => DropdownTile<ProxyType>(
            accentColor: accent,
            title: isRtl ? 'نوع الوكيل' : 'Proxy Type',
            subtitle: isRtl
                ? 'HTTP يُطبّق على التنزيلات؛ SOCKS5 للتورنت'
                : 'HTTP applies to downloads; SOCKS5 is torrent-only',
            value: ProxyType.fromString(s.proxyType),
            items: ProxyType.values,
            itemLabels: {
              for (final t in ProxyType.values) t: t.displayName,
            },
            onChanged: (val) {
              if (val != null) {
                s.setProxySettings(
                  host: s.proxyHost,
                  port: s.proxyPort,
                  type: val,
                  username: s.proxyUsername,
                  password: s.proxyPassword,
                );
                syncPolicyFromSettings(s);
                TorrentService.reconfigureSession();
              }
            },
          ),
        ),
      ),
      SettingSearchEntry(
        id: 'network.adblock',
        categoryTitle: catTitle,
        categoryIndex: 2,
        title: L10n.of(context, 'settings_enable_adblock'),
        subtitle: L10n.of(context, 'settings_enable_adblock_sub'),
        keywords: const [
          'adblock',
          'ad',
          'block',
          'hosts',
          'filter',
          'easylist',
          'tracking',
          'update',
        ],
        accentColor: accent,
        builder: (ctx) => StatefulBuilder(
          builder: (context, setState) => SwitchTile(
            accentColor: accent,
            title: L10n.of(context, 'settings_enable_adblock'),
            subtitle: L10n.of(context, 'settings_enable_adblock_sub'),
            value: AdBlockerService.instance.isEnabled,
            onChanged: (val) async {
              await AdBlockerService.instance.setEnabled(val);
              setState(() {});
            },
          ),
        ),
      ),
    ];
  }

  @override
  State<NetworkSettingsPage> createState() => _NetworkSettingsPageState();
}

class _NetworkSettingsPageState extends State<NetworkSettingsPage>
    with HapticHelper {
  late final TextEditingController _backendUrlController;
  // Task 2: proxy configuration controllers.
  late final TextEditingController _proxyHostController;
  late final TextEditingController _proxyPortController;
  late final TextEditingController _proxyUsernameController;
  late final TextEditingController _proxyPasswordController;
  // FIX-5: State variable for testing backend health
  bool _testingBackend = false;
  bool _updatingAdblock = false;
  bool _applyingProxy = false;
  String? _proxyApplyError;
  String? _proxyApplySuccess;
  DateTime? _lastAdblockUpdateTime;

  Future<void> _applyProxyAndSsl(
    SettingsProvider settings, {
    required bool isRtl,
  }) async {
    if (_applyingProxy) return;
    setState(() {
      _applyingProxy = true;
      _proxyApplyError = null;
      _proxyApplySuccess = null;
    });
    try {
      final type = ProxyType.fromString(settings.proxyType);
      final host = _proxyHostController.text.trim();
      final portText = _proxyPortController.text.trim();
      final port = int.tryParse(portText);
      if (type != ProxyType.none) {
        if (host.isEmpty) {
          throw const FormatException('Proxy host is required');
        }
        if (port == null || port < 1 || port > 65535) {
          throw const FormatException('Proxy port must be between 1 and 65535');
        }
      }
      _updateProxy(settings, host: host, port: port ?? settings.proxyPort);
      _syncPolicyFromSettings(settings);
      if (widget.onApplyProxy != null) {
        await widget.onApplyProxy!(settings);
      }
      if (!mounted) return;
      setState(() {
        _proxyApplySuccess = isRtl
            ? 'تم تطبيق إعدادات الوكيل بنجاح'
            : 'Proxy settings applied';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _proxyApplyError = e.toString().replaceFirst('FormatException: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _applyingProxy = false);
      }
    }
  }

  void _loadLastAdblockUpdateTime() async {
    final dt = await AdBlockFilterUpdater().getLastUpdateTime();
    if (mounted) {
      setState(() {
        _lastAdblockUpdateTime = dt;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    final settings = Provider.of<SettingsProvider>(context, listen: false);
    _backendUrlController = TextEditingController(text: settings.backendUrl);
    _proxyHostController = TextEditingController(text: settings.proxyHost);
    _proxyPortController =
        TextEditingController(text: settings.proxyPort.toString());
    _proxyUsernameController =
        TextEditingController(text: settings.proxyUsername ?? '');
    _proxyPasswordController =
        TextEditingController(text: settings.proxyPassword ?? '');
    // Push saved policy into the main-isolate DioNetworkPolicy on page load so
    // pooled HTTP clients honor httpsOnly + the HTTP proxy even before the user
    // touches a control here. (Full coverage needs an app-startup seam in
    // main.dart / settings load, which is out of this file's lane.)
    _syncPolicyFromSettings(settings);
    _loadLastAdblockUpdateTime();
  }

  @override
  void dispose() {
    _backendUrlController.dispose();
    _proxyHostController.dispose();
    _proxyPortController.dispose();
    _proxyUsernameController.dispose();
    _proxyPasswordController.dispose();
    super.dispose();
  }

  /// Mirrors the persisted httpsOnly + proxy settings into [DioNetworkPolicy]
  /// (main-isolate state read by [DioClientPool] at request time).
  void _syncPolicyFromSettings(SettingsProvider settings) {
    DioNetworkPolicy.instance.update(
      httpsOnly: settings.httpsOnly,
      enableProxy: settings.enableProxy,
      proxyType: ProxyType.fromString(settings.proxyType),
      proxyHost: settings.proxyHost,
      proxyPort: settings.proxyPort,
      proxyUsername: settings.proxyUsername ?? '',
      proxyPassword: settings.proxyPassword ?? '',
    );
  }

  /// Persists a proxy configuration change and mirrors it into
  /// [DioNetworkPolicy] for the HTTP download path. Credentials are always read
  /// from the controllers so no field is lost when another one changes. Only
  /// [ProxyType.http] is honored by dart:io's HttpClient; SOCKS5 stays
  /// torrent-only (routed natively by libtorrent).
  void _updateProxy(
    SettingsProvider settings, {
    ProxyType? type,
    String? host,
    int? port,
  }) {
    final newType = type ?? ProxyType.fromString(settings.proxyType);
    final newHost = host ?? _proxyHostController.text.trim();
    final newPort = port ??
        int.tryParse(_proxyPortController.text.trim()) ??
        settings.proxyPort;
    final newUser = _proxyUsernameController.text.trim();
    final newPass = _proxyPasswordController.text;
    settings.setProxySettings(
      host: newHost,
      port: newPort,
      type: newType,
      username: newUser.isEmpty ? null : newUser,
      password: newPass.isEmpty ? null : newPass,
    );
    DioNetworkPolicy.instance.update(
      enableProxy: newType != ProxyType.none && newHost.isNotEmpty,
      proxyType: newType,
      proxyHost: newHost,
      proxyPort: newPort,
      proxyUsername: newUser,
      proxyPassword: newPass,
    );
    TorrentService.reconfigureSession();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;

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
          // FIX-5: Extraction Backend Server Section & Test Button
          SettingsSectionHeader(
            title: isRtl
                ? 'خادم الاستخراج الخادمي (Backend)'
                : 'Extraction Backend Server',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              TextFieldTile(
                accentColor: accent,
                title: isRtl ? 'عنوان الخادم الخلفي' : 'Backend URL',
                subtitle:
                    'e.g. https://xdm-backend-fallback.europe-west1.run.app',
                controller: _backendUrlController,
                onChanged: (val) => settings.setBackendUrl(val),
                onSubmitted: (val) => settings.setBackendUrl(val),
              ),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16.0, vertical: 4.0),
                child: Row(
                  children: [
                    Expanded(
                      child: NeonGlowButton(
                        isFilled: false,
                        color: accent,
                        text: _testingBackend
                            ? (isRtl ? 'جاري الاختبار...' : 'TESTING...')
                            : (isRtl ? 'اختبار اتصال الخادم' : 'TEST BACKEND'),
                        onPressed: _testingBackend
                            ? null
                            : () async {
                                setState(() => _testingBackend = true);
                                bool healthy = false;
                                try {
                                  final res = await XdmBackendClient().health();
                                  healthy = res.isNotEmpty;
                                } catch (_) {
                                  healthy = false;
                                }
                                if (!mounted || !context.mounted) return;
                                setState(() => _testingBackend = false);
                                ThemedSnackbar.show(
                                  context,
                                  message: healthy
                                      ? (isRtl
                                          ? 'الخادم يعمل بنجاح!'
                                          : 'Backend is reachable!')
                                      : (isRtl
                                          ? 'فشل الاتصال بالخادم'
                                          : 'Backend unreachable'),
                                  color: healthy
                                      ? AppTheme.neonGreen
                                      : AppTheme.neonRed,
                                  icon: healthy
                                      ? Icons.check_circle_outline
                                      : Icons.error_outline,
                                  isDarkMode: isDark,
                                );
                              },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SettingsSectionHeader(
            title: isRtl ? 'قيود الشبكة' : 'Connectivity Restrictions',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              SwitchTile(
                accentColor: accent,
                title: L10n.of(context, 'settings_wifi_only'),
                subtitle: L10n.of(context, 'settings_wifi_only_sub'),
                value: settings.wifiOnly,
                onChanged: (val) {
                  settings.setWifiOnly(val);
                  triggerHaptic(settings);
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          SettingsSectionHeader(
            title: isRtl ? 'الأمان والخصوصية' : 'Security & Privacy',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              SwitchTile(
                accentColor: accent,
                title: L10n.of(context, 'settings_https_only'),
                subtitle: L10n.of(context, 'settings_https_only_sub'),
                value: settings.httpsOnly,
                onChanged: (val) {
                  settings.setHttpsOnly(val);
                  // Task 3: mirror into the request-time policy so pooled Dio
                  // clients actually refuse insecure http:// requests. Re-push
                  // the full snapshot (not a bare httpsOnly update) so proxy
                  // fields stay intact.
                  _syncPolicyFromSettings(settings);
                  triggerHaptic(settings);
                },
              ),
              SwitchTile(
                accentColor: accent,
                title: isRtl
                    ? 'حماية ضد تتبع البصمة الرقمية'
                    : 'Anti-Fingerprinting Protection',
                subtitle: isRtl
                    ? 'إخفاء بصمات الأتمتة navigator.webdriver في المتصفح'
                    : 'Obscure navigator.webdriver & WebView signatures to prevent bot detection',
                value: settings.antiFingerprinting,
                onChanged: (val) {
                  settings.setAntiFingerprinting(val);
                  triggerHaptic(settings);
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Task 2: HTTP/SOCKS proxy configuration. HTTP proxies are applied to
          // regular downloads via DioNetworkPolicy -> DioClientPool; SOCKS5 is
          // routed natively by libtorrent for torrents only.
          SettingsSectionHeader(
            title: isRtl ? 'الخادم الوكيل (Proxy)' : 'Proxy',
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              SettingsHighlightTarget(
                settingId: 'network.proxy_type',
                child: DropdownTile<ProxyType>(
                  accentColor: accent,
                  title: isRtl ? 'نوع الوكيل' : 'Proxy Type',
                  subtitle: isRtl
                      ? 'HTTP يُطبّق على التنزيلات؛ SOCKS5 للتورنت'
                      : 'HTTP applies to downloads; SOCKS5 is torrent-only',
                  value: ProxyType.fromString(settings.proxyType),
                  items: ProxyType.values,
                  itemLabels: {
                    for (final t in ProxyType.values) t: t.displayName,
                  },
                  onChanged: (val) {
                    if (val != null) _updateProxy(settings, type: val);
                  },
                ),
              ),
              if (ProxyType.fromString(settings.proxyType) == ProxyType.socks5)
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 10),
                  child: Text(
                    isRtl
                        ? 'ملاحظة: تنزيلات HTTP/HTTPS العادية لا تمر عبر SOCKS5 — يُستخدم للتورنت فقط.'
                        : 'Note: regular HTTP/HTTPS downloads do not route through SOCKS5 — it is applied to torrents only.',
                    style: TextStyle(
                      fontFamily: AppTheme.fontBody,
                      fontSize: 11,
                      height: 1.3,
                      color:
                          isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                    ),
                  ),
                ),
              TextFieldTile(
                accentColor: accent,
                title: isRtl ? 'المضيف' : 'Host',
                subtitle: isRtl ? 'مثال: 127.0.0.1' : 'e.g. 127.0.0.1',
                controller: _proxyHostController,
                onChanged: (_) => _updateProxy(settings),
                onSubmitted: (_) => _updateProxy(settings),
              ),
              TextFieldTile(
                accentColor: accent,
                title: isRtl ? 'المنفذ' : 'Port',
                subtitle: isRtl ? 'مثال: 1080' : 'e.g. 1080',
                controller: _proxyPortController,
                keyboardType: TextInputType.number,
                onChanged: (_) => _updateProxy(settings),
                onSubmitted: (_) => _updateProxy(settings),
              ),
              TextFieldTile(
                accentColor: accent,
                title: isRtl ? 'اسم المستخدم (اختياري)' : 'Username (optional)',
                subtitle: isRtl ? 'مصادقة الوكيل' : 'Proxy authentication',
                controller: _proxyUsernameController,
                onChanged: (_) => _updateProxy(settings),
                onSubmitted: (_) => _updateProxy(settings),
              ),
              TextFieldTile(
                accentColor: accent,
                title: isRtl ? 'كلمة المرور (اختياري)' : 'Password (optional)',
                subtitle: isRtl ? 'مصادقة الوكيل' : 'Proxy authentication',
                controller: _proxyPasswordController,
                obscureText: true,
                onChanged: (_) => _updateProxy(settings),
                onSubmitted: (_) => _updateProxy(settings),
              ),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_proxyApplyError != null) ...[
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: (isDark
                                  ? AppTheme.neonRed
                                  : AppTheme.lightNeonRed)
                              .withValues(alpha: 0.10),
                          borderRadius:
                              BorderRadius.circular(DmxTokens.radiusSm),
                          border: Border.all(
                            color: (isDark
                                    ? AppTheme.neonRed
                                    : AppTheme.lightNeonRed)
                                .withValues(alpha: 0.35),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline,
                              size: 18,
                              color: isDark
                                  ? AppTheme.neonRed
                                  : AppTheme.lightNeonRed,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _proxyApplyError!,
                                style: TextStyle(
                                  fontFamily: AppTheme.fontBody,
                                  fontSize: DmxTokens.textSm,
                                  color: isDark
                                      ? AppTheme.neonRed
                                      : AppTheme.lightNeonRed,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: _applyingProxy
                                  ? null
                                  : () => _applyProxyAndSsl(
                                        settings,
                                        isRtl: isRtl,
                                      ),
                              child: Text(
                                isRtl ? 'إعادة المحاولة' : 'Retry',
                                style: TextStyle(
                                  fontFamily: AppTheme.fontDisplay,
                                  fontSize: DmxTokens.textSm,
                                  fontWeight: FontWeight.w700,
                                  color: isDark
                                      ? AppTheme.neonRed
                                      : AppTheme.lightNeonRed,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (_proxyApplySuccess != null) ...[
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: (isDark
                                  ? AppTheme.neonGreen
                                  : AppTheme.lightNeonGreen)
                              .withValues(alpha: 0.10),
                          borderRadius:
                              BorderRadius.circular(DmxTokens.radiusSm),
                          border: Border.all(
                            color: (isDark
                                    ? AppTheme.neonGreen
                                    : AppTheme.lightNeonGreen)
                                .withValues(alpha: 0.35),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.check_circle_outline,
                              size: 18,
                              color: isDark
                                  ? AppTheme.neonGreen
                                  : AppTheme.lightNeonGreen,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _proxyApplySuccess!,
                                style: TextStyle(
                                  fontFamily: AppTheme.fontBody,
                                  fontSize: DmxTokens.textSm,
                                  fontWeight: FontWeight.w600,
                                  color: isDark
                                      ? AppTheme.neonGreen
                                      : AppTheme.lightNeonGreen,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    NeonGlowButton(
                      isFilled: false,
                      color: accent,
                      text: _applyingProxy
                          ? (isRtl ? 'جاري التطبيق...' : 'APPLYING...')
                          : (isRtl
                              ? 'تطبيق إعدادات الوكيل'
                              : 'APPLY PROXY'),
                      onPressed: _applyingProxy
                          ? null
                          : () => _applyProxyAndSsl(settings, isRtl: isRtl),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // AdBlocker & Host Filters Section
          SettingsSectionHeader(
            title: L10n.of(context, 'settings_adblock_title'),
            accentColor: accent,
            isDark: isDark,
          ),
          SettingsSectionGroup(
            accentColor: accent,
            children: [
              SwitchTile(
                accentColor: accent,
                title: L10n.of(context, 'settings_enable_adblock'),
                subtitle: L10n.of(context, 'settings_enable_adblock_sub'),
                value: AdBlockerService.instance.isEnabled,
                onChanged: (val) async {
                  await AdBlockerService.instance.setEnabled(val);
                  triggerHaptic(settings);
                  if (mounted) setState(() {});
                },
              ),
              if (AdBlockerService.instance.isEnabled) ...[
                ListTile(
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  title: Text(
                    L10n.of(context, 'settings_adblock_rules'),
                    style: TextStyle(
                      fontFamily: AppTheme.fontDisplay,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: isDark
                          ? AppTheme.textPrimary
                          : AppTheme.lightTextPrimary,
                    ),
                  ),
                  subtitle: Text(
                    '${AdBlockerService.instance.ruleCount} ${isRtl ? 'قاعدة نشطة محملة' : 'active blocklist rules loaded'}'
                    '${_lastAdblockUpdateTime != null ? '\n${isRtl ? 'آخر تحديث:' : 'Last updated:'} ${_lastAdblockUpdateTime!.toLocal().toString().split('.')[0]}' : ''}',
                    style: TextStyle(
                      fontFamily: AppTheme.fontDisplay,
                      fontSize: 12,
                      color: isDark
                          ? AppTheme.textSecondary
                          : AppTheme.lightTextSecondary,
                    ),
                  ),
                  trailing: Icon(
                    Icons.security_outlined,
                    color: accent,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(12.0),
                  child: NeonGlowButton(
                    isFilled: false,
                    color: accent,
                    text: _updatingAdblock
                        ? L10n.of(context, 'settings_updating_adblock_hosts')
                        : L10n.of(context, 'settings_update_adblock_hosts'),
                    onPressed: _updatingAdblock
                        ? null
                        : () async {
                            setState(() => _updatingAdblock = true);
                            ThemedSnackbar.show(
                              context,
                              message: L10n.of(
                                  context, 'settings_adblock_updating_msg'),
                              color: accent,
                              isDarkMode: isDark,
                              icon: Icons.sync,
                            );
                            bool updated = false;
                            try {
                              updated = await AdBlockerService.instance
                                  .updateFilters(force: true);
                              if (context.mounted) {
                                ScaffoldMessenger.of(context)
                                    .hideCurrentSnackBar();
                                ThemedSnackbar.show(
                                  context,
                                  message: updated
                                      ? L10n.of(context,
                                          'settings_adblock_success_msg')
                                      : L10n.of(context,
                                          'settings_adblock_failed_msg'),
                                  color: updated
                                      ? AppTheme.neonGreen
                                      : AppTheme.neonRed,
                                  icon: updated
                                      ? Icons.check_circle_outline
                                      : Icons.error_outline,
                                  isDarkMode: isDark,
                                );
                              }
                            } catch (e) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context)
                                    .hideCurrentSnackBar();
                                ThemedSnackbar.show(
                                  context,
                                  message: L10n.of(
                                      context, 'settings_adblock_failed_msg'),
                                  color: AppTheme.neonRed,
                                  icon: Icons.error_outline,
                                  isDarkMode: isDark,
                                );
                              }
                            } finally {
                              if (mounted) {
                                _loadLastAdblockUpdateTime();
                                setState(() => _updatingAdblock = false);
                              }
                            }
                          },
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
