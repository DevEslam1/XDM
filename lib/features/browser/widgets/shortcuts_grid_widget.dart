import 'package:dmx/core/app_theme.dart';
import 'package:dmx/core/utils/haptic_helper.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:dmx/shared/design/dmx_tokens.dart';
import 'package:material_ui/material_ui.dart';

class ShortcutsGridWidget extends StatelessWidget {
  final List<Map<String, String>> customShortcuts;
  final bool isDark;
  final bool isRtl;
  final SettingsProvider settings;
  final VoidCallback onOpenBookmarks;
  final VoidCallback onOpenHistory;
  final VoidCallback onOpenScripts;
  final VoidCallback? onAddShortcut;
  final Function(Map<String, String>) onRemoveShortcut;
  final Function(String url) onNavigate;

  const ShortcutsGridWidget({
    super.key,
    required this.customShortcuts,
    required this.isDark,
    required this.isRtl,
    required this.settings,
    required this.onOpenBookmarks,
    required this.onOpenHistory,
    required this.onOpenScripts,
    this.onAddShortcut,
    required this.onRemoveShortcut,
    required this.onNavigate,
  });

  String _extractShortHost(String url) {
    if (url.isEmpty) return '';
    final uri = Uri.tryParse(url);
    var host = uri?.host ?? '';
    if (host.startsWith('www.')) host = host.substring(4);
    return host;
  }

  Widget _buildShortcutCard(
    BuildContext context, {
    required String title,
    required String url,
    required IconData icon,
    required Color color,
    String? subtitle,
    String? longPressHint,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
  }) {
    final isAmoled = isDark && settings.isAmoledMode;
    final highContrast = MediaQuery.highContrastOf(context);
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textMuted = AppTheme.textMutedOf(isDark);

    final effectiveTap = onTap ??
        (url.trim().isNotEmpty
            ? () {
                HapticHelper.triggerHaptic(settings);
                onNavigate(url.trim());
              }
            : null);

    return Semantics(
      button: true,
      label: subtitle != null && subtitle.isNotEmpty
          ? '$title, $subtitle'
          : title,
      onLongPressHint: longPressHint,
      child: Tooltip(
        message: longPressHint != null ? '$title ($longPressHint)' : title,
        child: Material(
          color: AppTheme.surfaceColor(isDark, isAmoled: isAmoled),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: highContrast
                  ? (isDark ? AppTheme.hcBorderDark : AppTheme.hcBorderLight)
                  : AppTheme.hairlineBorder(
                      isDark,
                      isAmoled: isAmoled,
                      strong: true,
                    ),
              width: highContrast ? 1.4 : 1.0,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: effectiveTap != null
                ? () {
                    if (onTap != null) HapticHelper.triggerHaptic(settings);
                    effectiveTap();
                  }
                : null,
            onLongPress: onLongPress != null
                ? () {
                    HapticHelper.triggerHaptic(settings);
                    onLongPress();
                  }
                : null,
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: DmxTokens.touchTargetMin,
              ),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(icon, size: 20, color: color),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: textPrimary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (subtitle != null && subtitle.isNotEmpty)
                            Text(
                              subtitle,
                              style: TextStyle(
                                fontSize: 11,
                                color: textMuted,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final crossAxisCount = screenWidth >= 840
        ? 4
        : screenWidth > 600
            ? 3
            : (screenWidth < 300 ? 1 : 2);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final cardHeight = (58.0 * textScale.clamp(1.0, 1.35)).roundToDouble();

    // Deduplicate custom shortcuts by normalized URL while preserving order
    final seenUrls = <String>{};
    final validCustomShortcuts = <Map<String, String>>[];
    for (final sc in customShortcuts) {
      final rawUrl = (sc['url'] ?? '').trim();
      if (rawUrl.isEmpty) continue;
      final key = rawUrl.toLowerCase();
      if (seenUrls.add(key)) {
        validCustomShortcuts.add(sc);
      }
    }

    return GridView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: crossAxisCount,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        mainAxisExtent: cardHeight,
      ),
      children: [
        _buildShortcutCard(
          context,
          title: isRtl ? 'العلامات' : 'Bookmarks',
          url: '',
          icon: Icons.bookmark_rounded,
          color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
          onTap: onOpenBookmarks,
        ),
        _buildShortcutCard(
          context,
          title: isRtl ? 'السجل' : 'History',
          url: '',
          icon: Icons.history_rounded,
          color: isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet,
          onTap: onOpenHistory,
        ),
        _buildShortcutCard(
          context,
          title: isRtl ? 'السكريبتات' : 'Scripts',
          url: '',
          icon: Icons.code_rounded,
          color: isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
          onTap: onOpenScripts,
        ),
        if (onAddShortcut != null)
          _buildShortcutCard(
            context,
            title: isRtl ? 'إضافة اختصار' : 'Add Shortcut',
            url: '',
            icon: Icons.add_rounded,
            color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
            onTap: onAddShortcut,
          ),
        ...validCustomShortcuts.map((sc) {
          final url = (sc['url'] ?? '').trim();
          final title = (sc['title'] ?? '').trim();
          final shortHost = _extractShortHost(url);
          return _buildShortcutCard(
            context,
            title: title.isNotEmpty
                ? title
                : (shortHost.isNotEmpty ? shortHost : 'Shortcut'),
            subtitle: shortHost.isNotEmpty && shortHost != title
                ? shortHost
                : null,
            url: url,
            icon: Icons.link_rounded,
            color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
            longPressHint:
                isRtl ? 'اضغط مطولاً للحذف' : 'Long-press to remove',
            onLongPress: () => onRemoveShortcut(sc),
          );
        }),
      ],
    );
  }
}
