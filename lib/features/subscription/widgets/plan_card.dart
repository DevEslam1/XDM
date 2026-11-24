import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';
import '../../../core/domain/subscription/subscription_plan.dart';
import '../../../shared/design/dmx_design.dart';
import '../../../shared/design/dmx_tokens.dart';

/// Card widget displaying a subscription plan option, built on [DmxCardShell].
class PlanCard extends StatelessWidget {
  final SubscriptionPlan plan;
  final bool isSelected;
  final VoidCallback onSelect;

  const PlanCard({
    super.key,
    required this.plan,
    required this.isSelected,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    final amber = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final textMuted = AppTheme.textMutedOf(isDark);

    final animDuration = DmxMotion.effectiveDuration(context, DmxMotion.fast);

    return Semantics(
      button: true,
      selected: isSelected,
      label: '${plan.displayName}, ${plan.price}${plan.period}',
      child: DmxCardShell(
        accent: isSelected ? accent : null,
        radius: DmxTokens.radiusMd,
        showRail: isSelected,
        onTap: onSelect,
        child: AnimatedContainer(
          duration: animDuration,
          curve: DmxMotion.standard,
          padding: const EdgeInsets.all(DmxTokens.spaceLg),
          color: isSelected
              ? accent.withValues(alpha: isDark ? 0.10 : 0.06)
              : Colors.transparent,
          child: Row(
            children: [
              // Selection indicator
              AnimatedContainer(
                duration: animDuration,
                curve: DmxMotion.standard,
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: isSelected ? accent : textMuted,
                    width: DmxTokens.borderThick,
                  ),
                  color: isSelected ? accent : Colors.transparent,
                ),
                child: isSelected
                    ? Icon(
                        Icons.check_rounded,
                        size: 14,
                        color: AppTheme.inkOn(accent),
                      )
                    : null,
              ),
              const SizedBox(width: 14),

              // Plan info
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          plan.displayName,
                          style: TextStyle(
                            fontFamily: AppTheme.fontDisplay,
                            fontSize: DmxTokens.textLg,
                            fontWeight: FontWeight.w700,
                            color: textPrimary,
                          ),
                        ),
                        if (plan.isPopular)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: amber.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(
                                DmxTokens.radiusSm,
                              ),
                              border: Border.all(
                                color: amber.withValues(alpha: 0.35),
                                width: DmxTokens.borderThin,
                              ),
                            ),
                            child: Text(
                              'BEST VALUE',
                              style: TextStyle(
                                fontFamily: AppTheme.fontDisplay,
                                fontSize: DmxTokens.textXs,
                                fontWeight: FontWeight.w700,
                                color: amber,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      plan.description,
                      style: TextStyle(
                        fontFamily: AppTheme.fontBody,
                        fontSize: DmxTokens.textSm,
                        color: textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),

              // Price
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    plan.price,
                    style: TextStyle(
                      fontFamily: AppTheme.fontDisplay,
                      fontSize: DmxTokens.textXl,
                      fontWeight: FontWeight.w700,
                      color: isSelected ? accent : textPrimary,
                    ),
                  ),
                  if (plan.period.isNotEmpty)
                    Text(
                      plan.period,
                      style: TextStyle(
                        fontFamily: AppTheme.fontBody,
                        fontSize: DmxTokens.textXs,
                        color: textSecondary,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
