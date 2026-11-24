import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';
import '../../../core/domain/subscription/entitlement.dart';
import '../../../core/domain/subscription/subscription_tier.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_design.dart';
import '../../../shared/design/dmx_tokens.dart';

/// Side-by-side feature comparison table for Free vs Premium tiers.
class FeatureComparisonTable extends StatelessWidget {
  const FeatureComparisonTable({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final borderColor = AppTheme.hairlineBorder(isDark);

    const freeTier = SubscriptionTier.free;
    const premiumTier = SubscriptionTier.premium;
    final freeEntitlements = Entitlement.forTier(freeTier);
    final premiumEntitlements = Entitlement.forTier(premiumTier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          L10n.of(context, 'subscription_compare_plans'),
          style: TextStyle(
            fontFamily: AppTheme.fontDisplay,
            fontSize: DmxTokens.textLg,
            fontWeight: FontWeight.w700,
            color: textPrimary,
          ),
        ),
        const SizedBox(height: DmxTokens.spaceLg),
        DmxCardShell(
          radius: DmxTokens.radiusMd,
          showRail: false,
          child: Column(
            children: [
              // Header row
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: DmxTokens.spaceLg,
                  vertical: DmxTokens.spaceMd,
                ),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: borderColor,
                      width: DmxTokens.borderThin,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Text(
                        L10n.of(context, 'subscription_feature'),
                        style: TextStyle(
                          fontFamily: AppTheme.fontDisplay,
                          fontWeight: FontWeight.w600,
                          color: textSecondary,
                          fontSize: DmxTokens.textSm,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Center(
                        child: Text(
                          L10n.of(context, 'subscription_free'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AppTheme.fontDisplay,
                            fontWeight: FontWeight.w600,
                            color: textSecondary,
                            fontSize: DmxTokens.textXs,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Center(
                        child: Text(
                          L10n.of(context, 'subscription_premium'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AppTheme.fontDisplay,
                            fontWeight: FontWeight.w700,
                            color: accent,
                            fontSize: DmxTokens.textXs,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Feature rows
              for (int i = 0; i < freeEntitlements.length; i++)
                _buildFeatureRow(
                  context,
                  freeEntitlements[i],
                  premiumEntitlements[i],
                  isDark,
                  i < freeEntitlements.length - 1,
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFeatureRow(
    BuildContext context,
    Entitlement freeEntitlement,
    Entitlement premiumEntitlement,
    bool isDark,
    bool showBorder,
  ) {
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final borderColor = AppTheme.hairlineBorder(isDark);

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: DmxTokens.spaceLg,
        vertical: DmxTokens.spaceMd,
      ),
      decoration: showBorder
          ? BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: borderColor,
                  width: DmxTokens.borderThin,
                ),
              ),
            )
          : null,
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text(
              freeEntitlement.displayName,
              style: TextStyle(
                fontFamily: AppTheme.fontBody,
                fontSize: DmxTokens.textMd,
                color: textPrimary,
              ),
            ),
          ),
          Expanded(
            child: Center(
              child: _buildStatusIcon(freeEntitlement.isEnabled, isDark),
            ),
          ),
          Expanded(
            child: Center(
              child: _buildStatusIcon(premiumEntitlement.isEnabled, isDark),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusIcon(bool enabled, bool isDark) {
    final green = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final muted = AppTheme.textMutedOf(isDark);

    return Icon(
      enabled ? Icons.check_circle_rounded : Icons.cancel_rounded,
      size: 18,
      color: enabled ? green : muted.withValues(alpha: 0.45),
    );
  }
}
