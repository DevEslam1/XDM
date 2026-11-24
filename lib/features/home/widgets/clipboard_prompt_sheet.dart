import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/clipboard_service.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/dmx_bottom_sheet.dart';
import '../../add_download/widgets/add_download_dialog.dart';
import '../../settings/provider/settings_provider.dart';

/// Bottom sheet prompt shown when a downloadable URL is detected on the clipboard.
///
/// Offers:
/// - Primary `"Download"` action
/// - Secondary `"Not now"` action (persists URL hash so it is never re-prompted)
/// - Per-session `"Don't ask again this session"` toggle
class ClipboardPromptSheet extends StatefulWidget {
  final String url;
  final VoidCallback? onDownload;

  const ClipboardPromptSheet({
    super.key,
    required this.url,
    this.onDownload,
  });

  static Future<void> show(
    BuildContext context, {
    required String url,
    VoidCallback? onDownload,
  }) async {
    if (ClipboardService().isSuppressedForSession) return;
    if (await ClipboardService().isUrlDismissed(url)) return;
    if (!context.mounted) return;
    await showDmxModalBottomSheet<void>(
      context: context,
      builder: (_) => ClipboardPromptSheet(
        url: url,
        onDownload: onDownload,
      ),
    );
  }

  @override
  State<ClipboardPromptSheet> createState() => _ClipboardPromptSheetState();
}

class _ClipboardPromptSheetState extends State<ClipboardPromptSheet> {
  bool _suppressSession = false;

  String _safePreview(String url) {
    var preview = url;
    try {
      final uri = Uri.parse(url);
      if (uri.userInfo.isNotEmpty) {
        preview = uri.replace(userInfo: '').toString();
      }
    } catch (_) {}
    return preview.length > 64 ? '${preview.substring(0, 64)}…' : preview;
  }

  Future<void> _handleNotNow() async {
    final settings = context.read<SettingsProvider>();
    HapticHelper.lightImpact(settings);
    if (_suppressSession) {
      ClipboardService().suppressForSession(true);
    }
    await ClipboardService().dismissUrl(widget.url);
    if (mounted) Navigator.of(context).pop();
  }

  void _handleDownload() {
    final settings = context.read<SettingsProvider>();
    HapticHelper.mediumImpact(settings);
    if (_suppressSession) {
      ClipboardService().suppressForSession(true);
    }
    Navigator.of(context).pop();
    if (widget.onDownload != null) {
      widget.onDownload!();
    } else {
      AddDownloadDialog.show(context, prefilledUrl: widget.url);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isAmoled = settings.isAmoledMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);

    return DmxSheetContainer(
      isDark: isDark,
      isAmoled: isAmoled,
      accentColor: accent,
      header: DmxSheetHeader(
        title: L10n.of(context, 'clipboard_link_detected'),
        icon: Icons.content_paste_go_rounded,
        accentColor: accent,
        isDark: isDark,
      ),
      footer: DmxSheetActionBar(
        isDark: isDark,
        isAmoled: isAmoled,
        secondaryLabel: isRtl ? 'ليس الآن' : 'Not now',
        onSecondary: _handleNotNow,
        primaryLabel: L10n.of(context, 'download_action'),
        primaryIcon: Icons.download_rounded,
        onPrimary: _handleDownload,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DmxSheetSection(
            isDark: isDark,
            isAmoled: isAmoled,
            accentColor: accent,
            child: Text(
              _safePreview(widget.url),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: AppTheme.fontBody,
                fontSize: 13,
                color: textPrimary,
              ),
            ),
          ),
          const SizedBox(height: DmxTokens.spaceSm),
          CheckboxListTile(
            key: const ValueKey('clipboard_suppress_session_checkbox'),
            value: _suppressSession,
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: accent,
            title: Text(
              isRtl
                  ? 'عدم السؤال مجدداً في هذه الجلسة'
                  : "Don't ask again this session",
              style: TextStyle(
                fontFamily: AppTheme.fontBody,
                fontSize: 13,
                color: textSecondary,
              ),
            ),
            onChanged: (val) {
              setState(() => _suppressSession = val ?? false);
            },
          ),
        ],
      ),
    );
  }
}
