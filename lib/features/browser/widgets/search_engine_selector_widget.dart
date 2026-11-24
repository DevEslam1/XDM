import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../settings/provider/settings_provider.dart';
import '../services/search_engine_config.dart';

/// Reusable styled search engine selector pill widget (U3).
class SearchEngineSelectorWidget extends StatelessWidget {
  final SettingsProvider settings;
  final bool isDark;
  final bool isRtl;

  const SearchEngineSelectorWidget({
    super.key,
    required this.settings,
    required this.isDark,
    required this.isRtl,
  });

  @override
  Widget build(BuildContext context) {
    final accentColor = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final isAmoled = isDark && settings.isAmoledMode;
    final highContrast = MediaQuery.highContrastOf(context);
    final currentEngine = SearchEngineConfig.isValid(settings.searchEngine)
        ? settings.searchEngine
        : SearchEngineConfig.engines.first.name;
    final labelText = isRtl ? 'محرك البحث:' : 'Search engine:';

    return Semantics(
      label: '$labelText $currentEngine',
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: DmxTokens.touchTargetMin),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          decoration: BoxDecoration(
            color: AppTheme.surfaceColor(isDark, isAmoled: isAmoled)
                .withValues(alpha: isAmoled ? 0.92 : 0.68),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: highContrast
                  ? (isDark ? AppTheme.hcBorderDark : AppTheme.hcBorderLight)
                  : AppTheme.hairlineBorder(
                      isDark,
                      isAmoled: isAmoled,
                      strong: true,
                    ),
              width: highContrast ? 1.4 : 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.travel_explore_rounded,
                size: 16,
                color: AppTheme.textSecondaryOf(isDark),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  labelText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textSecondaryOf(isDark),
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: currentEngine,
                  dropdownColor:
                      AppTheme.surfaceColor(isDark, isAmoled: isAmoled),
                  borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                  menuMaxHeight: 260,
                  style: TextStyle(
                    color: accentColor,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                  icon: Icon(
                    Icons.arrow_drop_down_rounded,
                    color: accentColor,
                    size: 18,
                  ),
                  items: SearchEngineConfig.engines.map((e) {
                    return DropdownMenuItem<String>(
                      value: e.name,
                      child: Text(e.name),
                    );
                  }).toList(),
                  onChanged: (val) {
                    if (val != null && val != settings.searchEngine) {
                      HapticHelper.triggerHaptic(settings);
                      settings.setSearchEngine(val);
                    }
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
