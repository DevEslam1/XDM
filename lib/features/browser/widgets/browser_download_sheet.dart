import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/file_utils.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../core/utils/url_utils.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/mixins/pausable_loop_animation.dart';
import '../../../shared/widgets/dmx_bottom_sheet.dart';
import '../../../shared/widgets/themed_snackbar.dart';
import '../../downloads/models/download_task.dart';
import '../../downloads/provider/download_provider.dart';
import '../../settings/provider/settings_provider.dart';
import '../services/browser_detector.dart';
import '../services/download_interceptor.dart';
import '../services/fingerprint_manager.dart';
import '../services/long_press_parser.dart';

/// Detected-media and download capture bottom sheet shown when the browser
/// sniffer or long-press parser locks onto a downloadable resource.
class BrowserDownloadSheet extends StatefulWidget {
  final String url;
  final String? type;
  final String? text;
  final String? suggestedName;
  final VoidCallback? onQuality;
  final String? downloadPageUrl;
  final VoidCallback? onOpen;
  final VoidCallback? onOpenInBackground;
  final VoidCallback? onOpenInNewTab;
  final VoidCallback? onOpenInIncognito;
  final List<MediaSourceItem> sources;
  final Future<ContentCheckResult> Function(String url, {String? referer})? onProbe;

  const BrowserDownloadSheet({
    super.key,
    required this.url,
    this.type,
    this.text,
    this.suggestedName,
    this.onQuality,
    this.downloadPageUrl,
    this.onOpen,
    this.onOpenInBackground,
    this.onOpenInNewTab,
    this.onOpenInIncognito,
    this.sources = const [],
    this.onProbe,
  });

  static Future<void> show(
    BuildContext context,
    String url, {
    String? type,
    String? text,
    String? suggestedName,
    VoidCallback? onQuality,
    String? downloadPageUrl,
    VoidCallback? onOpen,
    VoidCallback? onOpenInBackground,
    VoidCallback? onOpenInNewTab,
    VoidCallback? onOpenInIncognito,
    List<MediaSourceItem> sources = const [],
    Future<ContentCheckResult> Function(String url, {String? referer})? onProbe,
  }) {
    final settings = Provider.of<SettingsProvider>(context, listen: false);
    HapticHelper.triggerHaptic(settings);
    return showDmxModalBottomSheet<void>(
      context: context,
      builder: (context) => BrowserDownloadSheet(
        url: url,
        type: type,
        text: text,
        suggestedName: suggestedName,
        onQuality: onQuality,
        downloadPageUrl: downloadPageUrl,
        onOpen: onOpen,
        onOpenInBackground: onOpenInBackground,
        onOpenInNewTab: onOpenInNewTab,
        onOpenInIncognito: onOpenInIncognito,
        sources: sources,
        onProbe: onProbe,
      ),
    );
  }

  @override
  State<BrowserDownloadSheet> createState() => _BrowserDownloadSheetState();
}

class _BrowserDownloadSheetState extends State<BrowserDownloadSheet>
    with
        SingleTickerProviderStateMixin,
        HapticHelper,
        WidgetsBindingObserver,
        PausableLoopAnimation<BrowserDownloadSheet> {
  bool _isSubmitting = false;
  String? _submitError;
  bool _isProbing = false;
  ContentCheckResult? _probeResult;

  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  );

  @override
  AnimationController get loopController => _pulse;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) startPausableLoop();
    });
    _startMetadataProbe();
  }

  Future<void> _startMetadataProbe() async {
    final prober = widget.onProbe;
    final target = _primaryUrl;
    if (prober == null || target.isEmpty) return;
    final uri = Uri.tryParse(target);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return;
    setState(() => _isProbing = true);
    try {
      final res = await prober(target, referer: widget.downloadPageUrl);
      if (!mounted) return;
      setState(() {
        _probeResult = res;
        _isProbing = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isProbing = false);
    }
  }

  bool get _isWebPage => _probeResult?.isHtmlPage == true;

  int get _resolvedSize => _probeResult?.contentLength ?? 0;

  @override
  void dispose() {
    stopPausableLoop();
    _pulse.dispose();
    super.dispose();
  }

  void _safePop(BuildContext ctx) {
    if (!ctx.mounted) return;
    final nav = Navigator.maybeOf(ctx);
    if (nav != null && nav.canPop()) {
      nav.pop();
    }
  }

  String get _primaryUrl {
    final trimmed = widget.url.trim();
    if (trimmed.isNotEmpty) return trimmed;
    for (final s in widget.sources) {
      if (s.url.trim().isNotEmpty) return s.url.trim();
    }
    return '';
  }

  DetectedMediaKind get _kind {
    final probe = _probeResult;
    if (probe != null && !probe.isInconclusive && probe.contentType.isNotEmpty) {
      final probedKind = BrowserDetector.detectFromContentType(probe.contentType);
      if (probedKind != null && probedKind != DetectedMediaKind.unknown) {
        return probedKind;
      }
    }
    return BrowserDetector.detect(_primaryUrl)?.kind ?? DetectedMediaKind.unknown;
  }

  IconData get _icon {
    if (_isWebPage) return Icons.public_rounded;
    switch (widget.type) {
      case 'video':
        return Icons.movie_outlined;
      case 'audio':
        return Icons.audiotrack_outlined;
      case 'image':
        return Icons.image_outlined;
      default:
        switch (_kind) {
          case DetectedMediaKind.video:
            return Icons.movie_outlined;
          case DetectedMediaKind.audio:
            return Icons.audiotrack_outlined;
          case DetectedMediaKind.image:
            return Icons.image_outlined;
          case DetectedMediaKind.archive:
            return Icons.folder_zip_outlined;
          case DetectedMediaKind.document:
            return Icons.description_outlined;
          case DetectedMediaKind.torrent:
          case DetectedMediaKind.magnet:
            return Icons.link_rounded;
          default:
            return Icons.insert_drive_file_outlined;
        }
    }
  }

  String _kindLabel() {
    if (_isWebPage) return 'WEB PAGE';
    switch (widget.type) {
      case 'video':
        return 'VIDEO';
      case 'audio':
        return 'AUDIO';
      case 'image':
        return 'IMAGE';
    }
    switch (_kind) {
      case DetectedMediaKind.video:
        return 'VIDEO';
      case DetectedMediaKind.audio:
        return 'AUDIO';
      case DetectedMediaKind.image:
        return 'IMAGE';
      case DetectedMediaKind.document:
        return 'DOCUMENT';
      case DetectedMediaKind.archive:
        return 'ARCHIVE';
      case DetectedMediaKind.executable:
        return 'EXECUTABLE';
      case DetectedMediaKind.torrent:
        return 'TORRENT';
      case DetectedMediaKind.magnet:
        return 'MAGNET';
      default:
        return 'FILE';
    }
  }

  Color _accentColor(bool isDark) {
    if (_isWebPage) {
      return isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
    }
    switch (widget.type) {
      case 'video':
        return isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
      case 'audio':
        return isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
      case 'image':
        return isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      default:
        switch (_kind) {
          case DetectedMediaKind.video:
            return isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
          case DetectedMediaKind.audio:
            return isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
          case DetectedMediaKind.image:
            return isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
          default:
            return isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
        }
    }
  }

  void _copyUrl(BuildContext context, SettingsProvider settings, String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return;
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = _accentColor(isDark);
    Clipboard.setData(ClipboardData(text: trimmed));
    HapticHelper.triggerHaptic(settings);
    ThemedSnackbar.show(
      context,
      message: isRtl ? 'تم نسخ الرابط' : 'Link copied',
      color: accent,
      icon: Icons.copy_rounded,
      isDarkMode: isDark,
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isAmoled = settings.isAmoledMode;
    final isRtl = L10n.isRtl(context);
    final accent = _accentColor(isDark);
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final textMuted = AppTheme.textMutedOf(isDark);

    final effectiveUrl = _primaryUrl;
    final detected = BrowserDetector.detect(effectiveUrl);
    final probedName = _probeResult?.suggestedFileName;
    final displayName = (probedName != null && probedName.isNotEmpty)
        ? probedName
        : ((widget.suggestedName?.trim().isNotEmpty ?? false)
            ? widget.suggestedName!.trim()
            : (effectiveUrl.isNotEmpty
                ? (detected?.suggestedFileName ?? fileNameFromUrl(effectiveUrl))
                : (isRtl ? 'ملف غير معروف' : 'Unknown file')));
    final host = Uri.tryParse(effectiveUrl)?.host ?? '';
    final ext = p.extension(displayName).replaceFirst('.', '').toUpperCase();

    final hasNavActions = widget.onOpen != null ||
        widget.onOpenInBackground != null ||
        widget.onOpenInNewTab != null ||
        widget.onOpenInIncognito != null;

    return Directionality(
      textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
      child: DmxSheetContainer(
        scrollable: true,
        isDark: isDark,
        isAmoled: isAmoled,
        accentColor: accent,
        header: DmxSheetHeader(
          isDark: isDark,
          accentColor: accent,
          title: _isWebPage
              ? (isRtl ? 'تم اكتشاف صفحة ويب' : 'Web page detected')
              : (isRtl ? 'التحميل جاهز' : 'Download ready'),
          onClose: () {
            HapticHelper.triggerHaptic(settings);
            _safePop(context);
          },
          leading: AnimatedBuilder(
            animation: _pulse,
            builder: (context, child) => Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: isDark ? 0.14 : 0.10),
                borderRadius: BorderRadius.circular(DmxTokens.badgeRadius),
                border: Border.all(
                  color: accent.withValues(
                    alpha: 0.25 + _pulse.value * 0.25,
                  ),
                  width: DmxTokens.borderHairline,
                ),
                boxShadow: settings.enableGlow
                    ? [
                        BoxShadow(
                          color: accent.withValues(alpha: 0.16),
                          blurRadius: 10,
                        ),
                      ]
                    : null,
              ),
              child: Icon(_icon, color: accent, size: 20),
            ),
          ),
          trailing: _TypePill(
            label: _kindLabel(),
            accent: accent,
            isDark: isDark,
            pulse: _pulse,
          ),
        ),
        footer:
            _buildFooter(context, settings, isDark, isAmoled, isRtl, accent),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_submitError != null) ...[
              Container(
                key: const Key('browser_download_inline_error'),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: (isDark ? AppTheme.neonRed : AppTheme.lightNeonRed)
                      .withValues(alpha: isDark ? 0.14 : 0.09),
                  borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                  border: Border.all(
                    color: (isDark ? AppTheme.neonRed : AppTheme.lightNeonRed)
                        .withValues(alpha: 0.4),
                    width: DmxTokens.borderThin,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 16,
                      color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _submitError!,
                        style: TextStyle(
                          fontFamily: AppTheme.fontBody,
                          color: textPrimary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    TextButton(
                      key: const Key('browser_download_retry_btn'),
                      onPressed: _isSubmitting
                          ? null
                          : () => _startDownload(context, settings),
                      child: Text(
                        isRtl ? 'إعادة المحاولة' : 'Retry',
                        style: TextStyle(
                          fontFamily: AppTheme.fontDisplay,
                          color:
                              isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
            if (_isWebPage) ...[
              Container(
                key: const Key('browser_download_webpage_banner'),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: isDark ? 0.14 : 0.10),
                  borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                  border: Border.all(
                    color: accent.withValues(alpha: 0.45),
                    width: DmxTokens.borderThin,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(Icons.public_rounded, size: 18, color: accent),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        isRtl
                            ? 'الرابط ده صفحة ويب وليس ملف تحميل مباشر.'
                            : 'This link returned a web page, not a direct file.',
                        style: TextStyle(
                          fontFamily: AppTheme.fontBody,
                          color: textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
            // Detected file readout card
            DmxSheetSection(
              isDark: isDark,
              isAmoled: isAmoled,
              elevated: true,
              accentColor: accent,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Text(
                          displayName,
                          style: TextStyle(
                            fontFamily: AppTheme.fontDisplay,
                            color: textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            height: 1.3,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (effectiveUrl.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Semantics(
                          button: true,
                          label: isRtl ? 'نسخ الرابط' : 'Copy URL',
                          child: Tooltip(
                            message: isRtl ? 'نسخ الرابط' : 'Copy URL',
                            child: InkWell(
                              onTap: () =>
                                  _copyUrl(context, settings, effectiveUrl),
                              borderRadius:
                                  BorderRadius.circular(DmxTokens.radiusSm),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: DmxTokens.touchTargetMin,
                                  minHeight: DmxTokens.touchTargetMin,
                                ),
                                child: Center(
                                  child: Container(
                                    width: 36,
                                    height: 36,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: AppTheme.panelBg(
                                        isDark,
                                        isAmoled: isAmoled,
                                      ),
                                      borderRadius: BorderRadius.circular(
                                          DmxTokens.radiusSm),
                                      border: Border.all(
                                        color: AppTheme.hairlineBorder(
                                          isDark,
                                          isAmoled: isAmoled,
                                        ),
                                        width: DmxTokens.borderThin,
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.copy_rounded,
                                      size: 16,
                                      color: textSecondary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if ((widget.text ?? '').isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      widget.text!,
                      style: TextStyle(
                        fontFamily: AppTheme.fontBody,
                        color: textSecondary,
                        fontSize: 12,
                        height: 1.35,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (host.isNotEmpty)
                        _MetaPill(
                          icon: Icons.language_rounded,
                          label: host,
                          isDark: isDark,
                          isAmoled: isAmoled,
                        ),
                      if (ext.isNotEmpty && ext.length <= 6)
                        _MetaPill(
                          label: ext,
                          accent: accent,
                          isDark: isDark,
                          isAmoled: isAmoled,
                        ),
                      _MetaPill(
                        icon: Icons.data_usage_rounded,
                        label: effectiveUrl.startsWith('magnet:')
                            ? 'Magnet URI'
                            : (_isProbing
                                ? (isRtl ? 'جاري التحقق...' : 'Checking...')
                                : (_resolvedSize > 0
                                    ? formatBytes(_resolvedSize)
                                    : (isRtl ? 'الحجم: غير معروف' : 'Size: Unknown'))),
                        isDark: isDark,
                        isAmoled: isAmoled,
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // Multi-source list (when long-press parser returns variants)
            if (widget.sources.isNotEmpty) ...[
              const SizedBox(height: DmxTokens.sheetSectionGap),
              DmxSheetSection(
                title: isRtl ? 'المصادر' : 'SOURCES',
                isDark: isDark,
                isAmoled: isAmoled,
                padding: const EdgeInsets.all(8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < widget.sources.length; i++) ...[
                      if (i > 0)
                        Divider(
                          height: 1,
                          thickness: DmxTokens.borderThin,
                          color: AppTheme.hairlineBorder(
                            isDark,
                            isAmoled: isAmoled,
                          ),
                        ),
                      _SourceTile(
                        source: widget.sources[i],
                        accent: accent,
                        isDark: isDark,
                        isAmoled: isAmoled,
                        isRtl: isRtl,
                        onTap: () => _startDownload(
                          context,
                          settings,
                          source: widget.sources[i],
                        ),
                        onCopy: () => _copyUrl(
                          context,
                          settings,
                          widget.sources[i].url,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],

            // Link Navigation Actions
            if (hasNavActions) ...[
              const SizedBox(height: DmxTokens.sheetSectionGap),
              DmxSheetSection(
                title: isRtl ? 'خيارات التصفح' : 'NAVIGATION',
                isDark: isDark,
                isAmoled: isAmoled,
                padding: const EdgeInsets.all(10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.onOpen != null ||
                        widget.onOpenInBackground != null) ...[
                      Row(
                        children: [
                          if (widget.onOpen != null)
                            Expanded(
                              child: _NavActionButton(
                                icon: Icons.open_in_browser_rounded,
                                label: isRtl ? 'فتح' : 'OPEN',
                                isDark: isDark,
                                isAmoled: isAmoled,
                                accent: accent,
                                onTap: () {
                                  HapticHelper.triggerHaptic(settings);
                                  _safePop(context);
                                  widget.onOpen!();
                                },
                              ),
                            ),
                          if (widget.onOpen != null &&
                              widget.onOpenInBackground != null)
                            const SizedBox(width: 8),
                          if (widget.onOpenInBackground != null)
                            Expanded(
                              child: _NavActionButton(
                                icon: Icons.tab_unselected_rounded,
                                label: isRtl ? 'فتح في الخلفية' : 'OPEN IN BG',
                                isDark: isDark,
                                isAmoled: isAmoled,
                                accent: accent,
                                onTap: () {
                                  HapticHelper.triggerHaptic(settings);
                                  _safePop(context);
                                  widget.onOpenInBackground!();
                                },
                              ),
                            ),
                        ],
                      ),
                      if (widget.onOpenInNewTab != null ||
                          widget.onOpenInIncognito != null)
                        const SizedBox(height: 8),
                    ],
                    if (widget.onOpenInNewTab != null ||
                        widget.onOpenInIncognito != null)
                      Row(
                        children: [
                          if (widget.onOpenInNewTab != null)
                            Expanded(
                              child: _NavActionButton(
                                icon: Icons.tab_rounded,
                                label: isRtl
                                    ? 'فتح في علامة تبويب جديدة'
                                    : 'OPEN IN NEW TAB',
                                isDark: isDark,
                                isAmoled: isAmoled,
                                accent: accent,
                                onTap: () {
                                  HapticHelper.triggerHaptic(settings);
                                  _safePop(context);
                                  widget.onOpenInNewTab!();
                                },
                              ),
                            ),
                          if (widget.onOpenInNewTab != null &&
                              widget.onOpenInIncognito != null)
                            const SizedBox(width: 8),
                          if (widget.onOpenInIncognito != null)
                            Expanded(
                              child: _NavActionButton(
                                icon: Icons.visibility_off_rounded,
                                label: isRtl
                                    ? 'فتح في التصفح الخفي'
                                    : 'OPEN IN INCOGNITO',
                                isDark: isDark,
                                isAmoled: isAmoled,
                                accent: accent,
                                onTap: () {
                                  HapticHelper.triggerHaptic(settings);
                                  _safePop(context);
                                  widget.onOpenInIncognito!();
                                },
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ],

            if (_primaryUrl.isEmpty) ...[
              const SizedBox(height: 12),
              Text(
                isRtl
                    ? 'لم يتم العثور على رابط صالح للتحميل'
                    : 'No downloadable URL detected.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: AppTheme.fontBody,
                  fontSize: 12,
                  color: textMuted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFooter(
    BuildContext context,
    SettingsProvider settings,
    bool isDark,
    bool isAmoled,
    bool isRtl,
    Color accent,
  ) {
    final canDownload = _primaryUrl.isNotEmpty;

    if (_isWebPage && widget.onOpen != null) {
      return DmxSheetActionBar(
        isDark: isDark,
        isAmoled: isAmoled,
        secondaryLabel: isRtl ? 'تحميل على أي حال' : 'DOWNLOAD ANYWAY',
        onSecondary: canDownload && !_isSubmitting
            ? () => _startDownload(context, settings)
            : null,
        primaryLabel: isRtl ? 'فتح كصفحة ويب' : 'OPEN PAGE',
        primaryIcon: Icons.open_in_browser_rounded,
        primaryColor: accent,
        primaryLoading: _isSubmitting,
        onPrimary: () {
          HapticHelper.triggerHaptic(settings);
          _safePop(context);
          widget.onOpen!();
        },
      );
    }

    if (widget.onQuality == null) {
      return DmxSheetActionBar(
        isDark: isDark,
        isAmoled: isAmoled,
        secondaryLabel: isRtl ? 'إغلاق' : 'DISMISS',
        onSecondary: () {
          HapticHelper.triggerHaptic(settings);
          _safePop(context);
        },
        primaryLabel: isRtl ? 'تحميل' : 'DOWNLOAD',
        primaryIcon: Icons.download_rounded,
        primaryColor: accent,
        primaryLoading: _isSubmitting,
        onPrimary: canDownload ? () => _startDownload(context, settings) : null,
      );
    }

    final borderClr = AppTheme.hairlineBorder(
      isDark,
      isAmoled: isAmoled,
      strong: true,
    );
    final primaryFg = AppTheme.inkOn(accent);

    return DmxSheetActionBar(
      isDark: isDark,
      isAmoled: isAmoled,
      children: [
        Expanded(
          child: OutlinedButton(
            onPressed: () {
              HapticHelper.triggerHaptic(settings);
              _safePop(context);
            },
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 48),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              foregroundColor: AppTheme.textPrimaryOf(isDark),
              side: BorderSide(color: borderClr, width: 1.0),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
              ),
            ),
            child: Text(
              isRtl ? 'إغلاق' : 'DISMISS',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: AppTheme.fontDisplay,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        Expanded(
          child: OutlinedButton(
            onPressed: () {
              HapticHelper.triggerHaptic(settings);
              _safePop(context);
              widget.onQuality!();
            },
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 48),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              foregroundColor: accent,
              backgroundColor: accent.withValues(alpha: isDark ? 0.10 : 0.08),
              side: BorderSide(color: accent.withValues(alpha: 0.4), width: 1),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
              ),
            ),
            child: Text(
              isRtl ? 'الجودة' : 'QUALITY',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: AppTheme.fontDisplay,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        Expanded(
          flex: widget.type == 'video' ? 1 : 2,
          child: FilledButton(
            onPressed: (_isSubmitting || !canDownload)
                ? null
                : () => _startDownload(context, settings),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 48),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              backgroundColor: accent,
              foregroundColor: primaryFg,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
              ),
            ),
            child: _isSubmitting
                ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(primaryFg),
                    ),
                  )
                : Text(
                    isRtl ? 'تحميل' : 'DOWNLOAD',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: AppTheme.fontDisplay,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  Future<void> _startDownload(
    BuildContext context,
    SettingsProvider settingsProvider, {
    MediaSourceItem? source,
  }) async {
    if (_isSubmitting) return;

    final targetUrl = (source?.url ?? _primaryUrl).trim();
    if (targetUrl.isEmpty) return;

    setState(() {
      _isSubmitting = true;
      _submitError = null;
    });
    var shouldDismiss = false;

    try {
      final downloadProvider = Provider.of<DownloadProvider>(
        context,
        listen: false,
      );
      final isRtl = L10n.isRtl(context);
      final isDark = settingsProvider.isDarkMode;
      final targetType = source?.type ?? widget.type;

      // 1. Deduplicate by URL
      final existing =
          downloadProvider.tasks.where((t) => t.url == targetUrl).toList();
      if (existing.isNotEmpty) {
        final task = existing.first;
        if (task.status == DownloadStatus.completed) {
          ThemedSnackbar.show(
            context,
            message: isRtl
                ? 'هذا التنزيل مكتمل بالفعل'
                : 'This download is already completed.',
            color: AppTheme.neonGreen,
            icon: Icons.check_circle_outline,
            isDarkMode: isDark,
          );
        } else if (task.status == DownloadStatus.downloading ||
            task.status == DownloadStatus.queued) {
          ThemedSnackbar.show(
            context,
            message: isRtl
                ? 'هذا التنزيل قيد التشغيل بالفعل'
                : 'This download is already in progress.',
            color: AppTheme.neonBlue,
            icon: Icons.info_outline,
            isDarkMode: isDark,
          );
        } else {
          downloadProvider.resumeTask(task.id);
          ThemedSnackbar.show(
            context,
            message: isRtl ? 'تم استئناف التنزيل' : 'Download resumed.',
            color: AppTheme.neonBlue,
            icon: Icons.play_arrow,
            isDarkMode: isDark,
          );
        }
        shouldDismiss = true;
        return;
      }

      // 2. Resolve filename (ensure extension matches source when picking variant)
      final probedName = source == null ? _probeResult?.suggestedFileName : null;
      String finalFileName = (probedName != null && probedName.isNotEmpty)
          ? probedName
          : (widget.suggestedName ?? '').trim();
      if (finalFileName.isEmpty) {
        finalFileName = targetUrl.startsWith('magnet:')
            ? (parseMagnetUrl(targetUrl)['name'] ?? 'Torrent Download')
            : fileNameFromUrl(targetUrl);
      } else if (source != null && p.extension(finalFileName).isEmpty) {
        final sourceExt = p.extension(fileNameFromUrl(targetUrl));
        if (sourceExt.isNotEmpty) {
          finalFileName = '$finalFileName$sourceExt';
        }
      }

      // 3. Deduplicate name
      String numbered = finalFileName;
      final ext = p.extension(finalFileName);
      final base = p.basenameWithoutExtension(finalFileName);
      var counter = 1;
      final existingNames =
          downloadProvider.tasks.map((t) => t.fileName.toLowerCase()).toSet();
      while (existingNames.contains(numbered.toLowerCase())) {
        numbered = '${base}_$counter$ext';
        counter++;
      }
      finalFileName = numbered;

      // 4. Category
      String category;
      if (targetType == 'video') {
        category = 'Video';
      } else if (targetType == 'audio') {
        category = 'Audio';
      } else if (targetType == 'image') {
        category = 'Image';
      } else {
        category = categoryFromFileName(finalFileName);
      }

      // 5. Build authenticated request headers (Cookie, Referer, Origin, User-Agent)
      final customHeaders = <String, String>{};
      final refPage = widget.downloadPageUrl?.trim() ?? '';
      final refUri = refPage.isNotEmpty ? Uri.tryParse(refPage) : null;
      if (refPage.isNotEmpty) {
        customHeaders['Referer'] = refPage;
        if (refUri != null &&
            (refUri.scheme == 'http' || refUri.scheme == 'https') &&
            refUri.host.isNotEmpty) {
          customHeaders['Origin'] = refUri.origin;
        }
      }
      final ua = settingsProvider.desktopMode
          ? FingerprintManager.desktopUserAgent
          : (settingsProvider.customUserAgent.isNotEmpty
              ? settingsProvider.customUserAgent
              : FingerprintManager.mobileUserAgent);
      customHeaders['User-Agent'] = ua;

      final targetUri = Uri.tryParse(targetUrl);
      if (targetUri != null &&
          (targetUri.scheme == 'http' || targetUri.scheme == 'https')) {
        try {
          final cookieMap = <String, String>{};
          final cookies = await CookieManager.instance().getCookies(
            url: WebUri(targetUrl),
          );
          for (final c in cookies) {
            if (c.name.isNotEmpty) {
              cookieMap[c.name] = '${c.value}';
            }
          }
          if (refUri != null &&
              (refUri.scheme == 'http' || refUri.scheme == 'https') &&
              refUri.host.isNotEmpty &&
              isSameSiteHost(targetUri.host, refUri.host)) {
            final refCookies = await CookieManager.instance().getCookies(
              url: WebUri(refPage),
            );
            for (final c in refCookies) {
              if (c.name.isNotEmpty && !cookieMap.containsKey(c.name)) {
                cookieMap[c.name] = '${c.value}';
              }
            }
          }
          final lowerTargetHost = targetUri.host.toLowerCase();
          if ((lowerTargetHost == 'gofile.io' ||
                  lowerTargetHost.endsWith('.gofile.io')) &&
              !cookieMap.containsKey('accountToken')) {
            final rootCookies = await CookieManager.instance().getCookies(
              url: WebUri('https://gofile.io/'),
            );
            for (final c in rootCookies) {
              if (c.name.isNotEmpty && !cookieMap.containsKey(c.name)) {
                cookieMap[c.name] = '${c.value}';
              }
            }
          }
          if (cookieMap.isNotEmpty) {
            customHeaders['Cookie'] = cookieMap.entries
                .map((e) => '${e.key}=${e.value}')
                .join('; ');
          }
        } catch (_) {}
      }

      // 6. Fire
      await downloadProvider.addDownload(
        name: finalFileName,
        url: targetUrl,
        size: source == null ? _resolvedSize : 0,
        category: category,
        savePath: '',
        downloadPageUrl: widget.downloadPageUrl,
        customHeaders: customHeaders.isEmpty ? null : customHeaders,
      );
      if (context.mounted) {
        if (downloadProvider.lastError != null) {
          setState(() => _submitError = downloadProvider.lastError);
          ThemedSnackbar.show(
            context,
            message: downloadProvider.lastError!,
            color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
            icon: Icons.error_outline,
            isDarkMode: isDark,
          );
        } else {
          if (HapticHelper.isSupported && settingsProvider.vibration) {
            HapticFeedback.mediumImpact();
          }
          ThemedSnackbar.show(
            context,
            message: isRtl
                ? 'تم بدء التنزيل: $finalFileName'
                : 'Started downloading: $finalFileName',
            color: isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
            icon: Icons.file_download_done_rounded,
            isDarkMode: isDark,
          );
          shouldDismiss = true;
        }
      }
    } catch (e) {
      if (mounted) {
        setState(
            () => _submitError = e.toString().replaceFirst('Exception: ', ''));
      }
      if (context.mounted) {
        ThemedSnackbar.show(
          context,
          message: e.toString(),
          color: settingsProvider.isDarkMode
              ? AppTheme.neonRed
              : AppTheme.lightNeonRed,
          icon: Icons.error_outline,
          isDarkMode: settingsProvider.isDarkMode,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
      if (shouldDismiss && context.mounted) {
        _safePop(context);
      }
    }
  }
}

class _TypePill extends StatelessWidget {
  final String label;
  final Color accent;
  final bool isDark;
  final Animation<double> pulse;

  const _TypePill({
    required this.label,
    required this.accent,
    required this.isDark,
    required this.pulse,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(DmxTokens.radiusFull),
        border: Border.all(
          color: accent.withValues(alpha: isDark ? 0.30 : 0.24),
          width: DmxTokens.borderThin,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedBuilder(
            animation: pulse,
            builder: (context, child) => Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: accent.withValues(
                  alpha: (0.55 + pulse.value * 0.45).clamp(0.0, 1.0),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontFamily: AppTheme.fontDisplay,
              fontSize: DmxTokens.textXs,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.7,
              color: accent,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaPill extends StatelessWidget {
  final IconData? icon;
  final String label;
  final Color? accent;
  final bool isDark;
  final bool isAmoled;

  const _MetaPill({
    this.icon,
    required this.label,
    this.accent,
    required this.isDark,
    required this.isAmoled,
  });

  @override
  Widget build(BuildContext context) {
    final fg = accent ?? AppTheme.textSecondaryOf(isDark);
    final bg = accent != null
        ? accent!.withValues(alpha: isDark ? 0.14 : 0.10)
        : AppTheme.panelBg(isDark, isAmoled: isAmoled);
    final border = accent != null
        ? accent!.withValues(alpha: isDark ? 0.28 : 0.22)
        : AppTheme.hairlineBorder(isDark, isAmoled: isAmoled);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
        border: Border.all(color: border, width: DmxTokens.borderThin),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AppTheme.fontBody,
                fontSize: DmxTokens.textXs,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NavActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isDark;
  final bool isAmoled;
  final Color accent;
  final VoidCallback onTap;

  const _NavActionButton({
    required this.icon,
    required this.label,
    required this.isDark,
    required this.isAmoled,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
          child: Ink(
            height: DmxTokens.touchTargetMin,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: AppTheme.surfaceColor(isDark, isAmoled: isAmoled),
              borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
              border: Border.all(
                color: AppTheme.hairlineBorder(isDark, isAmoled: isAmoled),
                width: DmxTokens.borderThin,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 15, color: accent),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppTheme.fontDisplay,
                      fontWeight: FontWeight.w700,
                      fontSize: DmxTokens.textXs,
                      letterSpacing: 0.4,
                      color: textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One downloadable source tile in the multi-source long-press sheet.
class _SourceTile extends StatelessWidget {
  final MediaSourceItem source;
  final Color accent;
  final bool isDark;
  final bool isAmoled;
  final bool isRtl;
  final VoidCallback onTap;
  final VoidCallback onCopy;

  const _SourceTile({
    required this.source,
    required this.accent,
    required this.isDark,
    required this.isAmoled,
    required this.isRtl,
    required this.onTap,
    required this.onCopy,
  });

  IconData _sourceIcon() {
    switch (source.type) {
      case 'video':
        return Icons.movie_outlined;
      case 'audio':
        return Icons.audiotrack_outlined;
      case 'image':
        return Icons.image_outlined;
      default:
        return Icons.link_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textMuted = AppTheme.textMutedOf(isDark);
    final host = Uri.tryParse(source.url)?.host ?? '';

    return Semantics(
      button: true,
      label: source.label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: DmxTokens.touchTargetMin,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: isDark ? 0.14 : 0.10),
                      borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                    ),
                    child: Icon(_sourceIcon(), color: accent, size: 16),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          source.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AppTheme.fontDisplay,
                            color: textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (host.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            host,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: AppTheme.fontBody,
                              color: textMuted,
                              fontSize: DmxTokens.textXs,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: onCopy,
                    tooltip: isRtl ? 'نسخ الرابط' : 'Copy URL',
                    icon: Icon(Icons.copy_rounded, size: 16, color: textMuted),
                    constraints: const BoxConstraints(
                      minWidth: DmxTokens.touchTargetMin,
                      minHeight: DmxTokens.touchTargetMin,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                  const SizedBox(width: 2),
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: isDark ? 0.14 : 0.10),
                      borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                    ),
                    child:
                        Icon(Icons.download_rounded, color: accent, size: 16),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
