import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/neon_glow_button.dart';
import '../../../shared/widgets/themed_snackbar.dart';
import '../provider/settings_provider.dart';

/// Unified container for grouping setting tiles inside a single clean card
class SettingsSectionGroup extends StatelessWidget {
  final List<Widget> children;
  final Color? accentColor;

  const SettingsSectionGroup({
    super.key,
    required this.children,
    this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final (:classicUi, :isDark, :isAmoled, :enableGlow) = context.select<
        SettingsProvider,
        ({bool classicUi, bool isDark, bool isAmoled, bool enableGlow})>(
      (s) => (
        classicUi: s.classicUi,
        isDark: s.isDarkMode,
        isAmoled: s.isAmoledMode,
        enableGlow: s.enableGlow,
      ),
    );
    final glow = enableGlow && accentColor != null;

    final baseSurface = AppTheme.surfaceColor(isDark, isAmoled: isAmoled);
    final backgroundColor =
        classicUi ? baseSurface : baseSurface.withValues(alpha: 0.4);

    final Widget content = Material(
      color: backgroundColor,
      child: Column(
        children: List.generate(children.length, (index) {
          final child = children[index];
          if (index == children.length - 1) {
            return child;
          }
          return Column(
            children: [
              child,
              Divider(
                height: 1,
                thickness: 1,
                color: isDark
                    ? (isAmoled
                        ? AppTheme.amoledBorderSubtle
                        : AppTheme.borderSubtle)
                    : AppTheme.lightBorderSubtle,
                indent: 16,
                endIndent: 16,
              ),
            ],
          );
        }),
      ),
    );

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 4.0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: glow
              ? accentColor!.withValues(alpha: isDark ? 0.24 : 0.28)
              : (isDark
                  ? (isAmoled
                      ? AppTheme.amoledBorderSubtle
                      : AppTheme.borderSubtle)
                  : AppTheme.lightBorderSubtle),
          width: 1,
        ),
        boxShadow: AppTheme.cardShadow(
          isDark,
          glowColor: glow ? accentColor : null,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: content,
      ),
    );
  }
}

/// Standardized Switch tile
class SwitchTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color accentColor;
  final bool batterySaverOverride;

  const SwitchTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    required this.accentColor,
    this.batterySaverOverride = false,
  });

  void _showBatterySaverLockedMessage(BuildContext context) {
    final isRtl = L10n.isRtl(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    HapticHelper.lightImpact(SettingsProvider.instance);
    ThemedSnackbar.show(
      context,
      message: isRtl
          ? 'وضع توفير البطارية نشط حالياً. قم بإيقافه من علامة تبويب الأداء والطاقة لتغيير هذا الخيار.'
          : 'Battery Saver is active. Turn it off in the "Power & Perf" tab to change this option.',
      color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
      icon: Icons.battery_alert_rounded,
      isDarkMode: isDark,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);
    final disabled = onChanged == null || batterySaverOverride;

    final Widget tile = Directionality(
      textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
      child: SwitchListTile(
        value: value,
        onChanged: disabled
            ? null
            : (val) {
                HapticHelper.lightImpact(SettingsProvider.instance);
                onChanged!(val);
              },
        activeThumbColor: accentColor,
        activeTrackColor: accentColor.withValues(alpha: 0.3),
        inactiveThumbColor:
            isDark ? AppTheme.textSecondary : AppTheme.lightTextSecondary,
        inactiveTrackColor:
            isDark ? AppTheme.borderSubtle : AppTheme.lightBorderSubtle,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 6,
        ),
        title: Wrap(
          spacing: 6,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color:
                    isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary,
                fontFamily: AppTheme.fontDisplay,
                fontSize: 13.0,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
            ),
            if (batterySaverOverride) ...[
              Tooltip(
                message: 'Controlled by Battery Saver mode',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.battery_saver_rounded,
                      size: 13,
                      color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      'Battery Saver',
                      style: TextStyle(
                        fontSize: 11,
                        color:
                            isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        subtitle: Text(
          subtitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: isDark ? AppTheme.textMuted : AppTheme.lightTextMuted,
            fontFamily: AppTheme.fontBody,
            fontSize: 11.0,
            height: 1.25,
            fontWeight: FontWeight.w400,
          ),
        ),
      ),
    );

    if (batterySaverOverride) {
      return Semantics(
        enabled: false,
        hint: 'Forced ON by Battery Saver mode',
        child: GestureDetector(
          onTap: () => _showBatterySaverLockedMessage(context),
          behavior: HitTestBehavior.opaque,
          child: IgnorePointer(
            child: tile,
          ),
        ),
      );
    }
    return tile;
  }
}

/// Standardized Slider tile
class SliderTile extends StatelessWidget {
  final String title;
  final String? subtitle;
  final String? valueLabel;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final Color accentColor;
  final bool batterySaverOverride;

  const SliderTile({
    super.key,
    required this.title,
    this.subtitle,
    this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
    this.onChangeEnd,
    required this.accentColor,
    this.batterySaverOverride = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    String badgeText = valueLabel ?? '';
    String? descriptionText = subtitle;

    if (badgeText.isEmpty && subtitle != null) {
      final match = RegExp(r'^(\d+(?:\.\d+)?)\s*(.*)$').firstMatch(subtitle!);
      if (match != null) {
        badgeText = match.group(1) ?? '';
        final rest = match.group(2) ?? '';
        descriptionText = rest.isNotEmpty ? rest : null;
      } else {
        badgeText = subtitle!;
        descriptionText = null;
      }
    }

    final disabled = onChanged == null || batterySaverOverride;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isDark
                              ? AppTheme.textPrimary
                              : AppTheme.lightTextPrimary,
                          fontFamily: AppTheme.fontDisplay,
                          fontSize: 13.0,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (descriptionText != null &&
                        descriptionText.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          descriptionText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isDark
                                ? AppTheme.textMuted
                                : AppTheme.lightTextMuted,
                            fontFamily: AppTheme.fontBody,
                            fontSize: 11.0,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (badgeText.isNotEmpty) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: accentColor.withValues(alpha: 0.3),
                      width: 1,
                    ),
                  ),
                  child: Text(
                    badgeText,
                    style: TextStyle(
                      color: accentColor,
                      fontFamily: AppTheme.fontDisplay,
                      fontSize: 11.0,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 2),
          SliderTheme(
            data: SliderThemeData(
              activeTrackColor:
                  disabled ? accentColor.withValues(alpha: 0.4) : accentColor,
              inactiveTrackColor:
                  isDark ? AppTheme.borderSubtle : AppTheme.lightBorderSubtle,
              thumbColor:
                  disabled ? accentColor.withValues(alpha: 0.4) : accentColor,
              overlayColor: accentColor.withValues(alpha: 0.2),
              trackHeight: 3.0,
              thumbShape: const RoundSliderThumbShape(
                enabledThumbRadius: 6.0,
              ),
              overlayShape: const RoundSliderOverlayShape(
                overlayRadius: 14.0,
              ),
            ),
            child: Slider(
              value: value,
              min: min,
              max: max,
              divisions: divisions,
              onChanged: disabled ? null : onChanged,
              onChangeEnd: disabled ? null : onChangeEnd,
            ),
          ),
        ],
      ),
    );
  }
}

/// Standardized Dropdown tile
class DropdownTile<T> extends StatelessWidget {
  final String title;
  final String subtitle;
  final T value;
  final List<T> items;
  final Map<T, String>? itemLabels;
  final ValueChanged<T?>? onChanged;
  final Color accentColor;
  final bool batterySaverOverride;

  const DropdownTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.items,
    this.itemLabels,
    required this.onChanged,
    required this.accentColor,
    this.batterySaverOverride = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final disabled = onChanged == null || batterySaverOverride;

    // Deduplicate while preserving caller order, and always include `value`
    // so Flutter's DropdownButton never hits its single-match assertion on
    // legacy, migrated, or out-of-range persisted values.
    final effectiveItems = <T>[];
    final seen = <T>{};
    for (final item in items) {
      if (seen.add(item)) {
        effectiveItems.add(item);
      }
    }
    if (value != null && !seen.contains(value)) {
      effectiveItems.add(value);
      if (value is num) {
        effectiveItems.sort((a, b) => (a as num).compareTo(b as num));
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 10.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isDark
                              ? AppTheme.textPrimary
                              : AppTheme.lightTextPrimary,
                          fontFamily: AppTheme.fontDisplay,
                          fontSize: 13.0,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (batterySaverOverride) ...[
                      const SizedBox(width: 4),
                      const Icon(
                        Icons.battery_saver_rounded,
                        size: 13,
                        color: AppTheme.neonAmber,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color:
                        isDark ? AppTheme.textMuted : AppTheme.lightTextMuted,
                    fontFamily: AppTheme.fontBody,
                    fontSize: 11.0,
                    height: 1.2,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 130,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: accentColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: accentColor.withValues(alpha: 0.3),
                  width: 1,
                ),
              ),
              child: Theme(
                data: Theme.of(context).copyWith(
                  primaryColor: accentColor,
                  focusColor: accentColor.withValues(alpha: 0.15),
                  hoverColor: accentColor.withValues(alpha: 0.1),
                  splashColor: accentColor.withValues(alpha: 0.15),
                  highlightColor: accentColor.withValues(alpha: 0.15),
                  canvasColor: isDark
                      ? Color.alphaBlend(
                          accentColor.withValues(alpha: 0.16),
                          AppTheme.surfaceRaised,
                        )
                      : Color.alphaBlend(
                          accentColor.withValues(alpha: 0.08),
                          AppTheme.lightSurfaceRaised,
                        ),
                  colorScheme: Theme.of(context).colorScheme.copyWith(
                        primary: accentColor,
                        secondary: accentColor,
                      ),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<T>(
                    isDense: true,
                    isExpanded: true,
                    dropdownColor: isDark
                        ? Color.alphaBlend(
                            accentColor.withValues(alpha: 0.16),
                            AppTheme.surfaceRaised,
                          )
                        : Color.alphaBlend(
                            accentColor.withValues(alpha: 0.08),
                            AppTheme.lightSurfaceRaised,
                          ),
                    borderRadius: BorderRadius.circular(14),
                    elevation: 4,
                    menuMaxHeight: 250,
                    value: value,
                    icon: Icon(
                      Icons.expand_more_rounded,
                      color: accentColor,
                      size: 18,
                    ),
                    style: TextStyle(
                      color: accentColor,
                      fontFamily: AppTheme.fontDisplay,
                      fontSize: 11.0,
                      fontWeight: FontWeight.w700,
                    ),
                    selectedItemBuilder: (BuildContext context) {
                      return effectiveItems.map((item) {
                        final itemText = itemLabels != null
                            ? (itemLabels![item] ?? item.toString())
                            : item.toString();
                        return Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            itemText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: accentColor,
                              fontFamily: AppTheme.fontDisplay,
                              fontSize: 11.0,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        );
                      }).toList();
                    },
                    items: effectiveItems.map((item) {
                      final isSelected = item == value;
                      final itemText = itemLabels != null
                          ? (itemLabels![item] ?? item.toString())
                          : item.toString();
                      return DropdownMenuItem<T>(
                        value: item,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? accentColor.withValues(alpha: 0.18)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  itemText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: isSelected
                                        ? accentColor
                                        : (isDark
                                            ? AppTheme.textPrimary
                                            : AppTheme.lightTextPrimary),
                                    fontFamily: AppTheme.fontDisplay,
                                    fontWeight: isSelected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    fontSize: 11.0,
                                  ),
                                ),
                              ),
                              if (isSelected) ...[
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.check_rounded,
                                  size: 14,
                                  color: accentColor,
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                    onChanged: disabled
                        ? null
                        : (val) {
                            HapticHelper.lightImpact(SettingsProvider.instance);
                            onChanged!(val);
                          },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Standardized TextField tile
class TextFieldTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final TextEditingController controller;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Color accentColor;
  final bool obscureText;
  final TextInputType? keyboardType;

  const TextFieldTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.controller,
    this.onChanged,
    this.onSubmitted,
    required this.accentColor,
    this.obscureText = false,
    this.keyboardType,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 10.0),
      child: Row(
        children: [
          Expanded(
            flex: 4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark
                        ? AppTheme.textPrimary
                        : AppTheme.lightTextPrimary,
                    fontFamily: AppTheme.fontDisplay,
                    fontSize: 13.0,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color:
                        isDark ? AppTheme.textMuted : AppTheme.lightTextMuted,
                    fontFamily: AppTheme.fontBody,
                    fontSize: 11.0,
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 5,
            child: Container(
              constraints: const BoxConstraints(minHeight: DmxTokens.touchTargetMin),
              decoration: BoxDecoration(
                color: isDark
                    ? AppTheme.surfaceRaised
                    : AppTheme.lightSurfaceRaised,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: accentColor.withValues(alpha: 0.24),
                  width: 1,
                ),
              ),
              child: TextField(
                controller: controller,
                onChanged: onChanged,
                onSubmitted: onSubmitted,
                obscureText: obscureText,
                keyboardType: keyboardType,
                style: TextStyle(
                  color:
                      isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary,
                  fontFamily: AppTheme.fontBody,
                  fontSize: 12,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: subtitle,
                  hintStyle: TextStyle(
                    color:
                        isDark ? AppTheme.textMuted : AppTheme.lightTextMuted,
                    fontFamily: AppTheme.fontBody,
                    fontSize: 11,
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 10,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Standardized PathPicker tile
class PathPickerTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final VoidCallback? onClear;
  final Color accentColor;

  const PathPickerTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.onClear,
    required this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(
        horizontal: 16,
        vertical: 4,
      ),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary,
          fontFamily: AppTheme.fontDisplay,
          fontSize: 13.0,
          fontWeight: FontWeight.w700,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          color: isDark ? AppTheme.textMuted : AppTheme.lightTextMuted,
          fontFamily: AppTheme.fontBody,
          fontSize: 11.0,
          height: 1.2,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onClear != null)
            IconButton(
              icon: Icon(
                Icons.clear,
                color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                size: 18,
              ),
              tooltip: L10n.isRtl(context)
                  ? 'إعادة تعيين الافتراضي'
                  : 'Reset to default',
              onPressed: onClear,
            ),
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: accentColor.withValues(alpha: 0.3),
                width: 1,
              ),
            ),
            child: Icon(Icons.folder_open, size: 16, color: accentColor),
          ),
        ],
      ),
      onTap: onTap,
    );
  }
}

/// Standardized Action tile
class ActionSettingTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final String buttonText;
  final VoidCallback onTap;
  final Color accentColor;
  final bool isDestructive;

  const ActionSettingTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.buttonText,
    required this.onTap,
    required this.accentColor,
    this.isDestructive = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final color = isDestructive
        ? (isDark ? AppTheme.neonRed : AppTheme.lightNeonRed)
        : accentColor;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark
                        ? AppTheme.textPrimary
                        : AppTheme.lightTextPrimary,
                    fontFamily: AppTheme.fontDisplay,
                    fontSize: 13.0,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color:
                          isDark ? AppTheme.textMuted : AppTheme.lightTextMuted,
                      fontFamily: AppTheme.fontBody,
                      fontSize: 11.0,
                      height: 1.1,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          NeonGlowButton(
            isFilled: !isDestructive,
            color: color,
            onPressed: () {
              HapticHelper.lightImpact(SettingsProvider.instance);
              onTap();
            },
            text: buttonText,
          ),
        ],
      ),
    );
  }
}

/// Standardized Action tile with leading/trailing icon and onTap callback
class ActionTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData? icon;
  final VoidCallback onTap;
  final Color accentColor;

  const ActionTile({
    super.key,
    required this.title,
    required this.subtitle,
    this.icon,
    required this.onTap,
    required this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);

    return Directionality(
      textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
      child: ListTile(
        onTap: () {
          HapticHelper.lightImpact(SettingsProvider.instance);
          onTap();
        },
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 6,
        ),
        leading: icon != null
            ? Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: accentColor.withValues(alpha: 0.25),
                  ),
                ),
                child: Icon(icon, color: accentColor, size: 20),
              )
            : null,
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary,
            fontFamily: AppTheme.fontDisplay,
            fontSize: 13.0,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
          ),
        ),
        subtitle: Text(
          subtitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: isDark ? AppTheme.textMuted : AppTheme.lightTextMuted,
            fontFamily: AppTheme.fontBody,
            fontSize: 11.0,
            height: 1.25,
            fontWeight: FontWeight.w400,
          ),
        ),
        trailing: Icon(
          isRtl ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
          color: accentColor,
          size: 20,
        ),
      ),
    );
  }
}
