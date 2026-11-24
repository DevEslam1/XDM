import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_design.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../provider/subscription_provider.dart';

/// Status banner showing current subscription state, built on [DmxCardShell].
class SubscriptionStatusBanner extends StatelessWidget {
  final SubscriptionProvider provider;

  const SubscriptionStatusBanner({super.key, required this.provider});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (provider.isPremium) {
      return _buildPremiumBanner(context, isDark);
    }

    if (provider.inGracePeriod) {
      return _buildGracePeriodBanner(context, isDark);
    }

    return _buildFreeBanner(context, isDark);
  }

  Widget _buildPremiumBanner(BuildContext context, bool isDark) {
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    final textSecondary = AppTheme.textSecondaryOf(isDark);

    return DmxCardShell(
      accent: accent,
      radius: DmxTokens.radiusMd,
      child: Container(
        padding: const EdgeInsets.all(DmxTokens.spaceLg),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              accent.withValues(alpha: isDark ? 0.14 : 0.10),
              accent.withValues(alpha: isDark ? 0.04 : 0.02),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.18),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.diamond_rounded,
                color: accent,
                size: DmxTokens.iconLg,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    L10n.of(context, 'subscription_status_active'),
                    style: TextStyle(
                      fontFamily: AppTheme.fontDisplay,
                      fontWeight: FontWeight.w700,
                      color: accent,
                      fontSize: DmxTokens.textLg,
                    ),
                  ),
                  if (provider.expiresAt != null)
                    Text(
                      '${L10n.of(context, 'subscription_expires')} ${_formatDate(provider.expiresAt!)}',
                      style: TextStyle(
                        fontFamily: AppTheme.fontBody,
                        color: textSecondary,
                        fontSize: DmxTokens.textSm,
                      ),
                    ),
                ],
              ),
            ),
            Icon(
              Icons.check_circle_rounded,
              color: accent,
              size: DmxTokens.iconMd,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGracePeriodBanner(BuildContext context, bool isDark) {
    final amber = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
    final textSecondary = AppTheme.textSecondaryOf(isDark);

    return DmxCardShell(
      accent: amber,
      radius: DmxTokens.radiusMd,
      child: Container(
        padding: const EdgeInsets.all(DmxTokens.spaceLg),
        color: amber.withValues(alpha: isDark ? 0.10 : 0.08),
        child: Row(
          children: [
            Icon(
              Icons.warning_amber_rounded,
              color: amber,
              size: DmxTokens.iconLg,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    L10n.of(context, 'subscription_status_expired'),
                    style: TextStyle(
                      fontFamily: AppTheme.fontDisplay,
                      fontWeight: FontWeight.w700,
                      color: amber,
                      fontSize: DmxTokens.textLg,
                    ),
                  ),
                  Text(
                    L10n.of(context, 'subscription_grace_period'),
                    style: TextStyle(
                      fontFamily: AppTheme.fontBody,
                      color: textSecondary,
                      fontSize: DmxTokens.textSm,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFreeBanner(BuildContext context, bool isDark) {
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final textMuted = AppTheme.textMutedOf(isDark);

    return DmxCardShell(
      radius: DmxTokens.radiusMd,
      showRail: false,
      child: Padding(
        padding: const EdgeInsets.all(DmxTokens.spaceLg),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: textMuted.withValues(alpha: 0.14),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.person_outline_rounded,
                color: textSecondary,
                size: DmxTokens.iconLg,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    L10n.of(context, 'subscription_free_tier'),
                    style: TextStyle(
                      fontFamily: AppTheme.fontDisplay,
                      fontWeight: FontWeight.w700,
                      fontSize: DmxTokens.textLg,
                      color: textPrimary,
                    ),
                  ),
                  Text(
                    L10n.of(context, 'subscription_free_description'),
                    style: TextStyle(
                      fontFamily: AppTheme.fontBody,
                      color: textSecondary,
                      fontSize: DmxTokens.textSm,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatDate(DateTime date) {
    return '${date.month}/${date.day}/${date.year}';
  }
}
