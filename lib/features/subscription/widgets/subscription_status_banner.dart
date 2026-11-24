import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/intl_formatters.dart';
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
    final statusLabel = L10n.of(context, 'subscription_status_active');
    final expiryText = provider.expiresAt != null
        ? '${L10n.of(context, 'subscription_expires')} ${formatLocalizedDateTime(context, provider.expiresAt!)}'
        : null;

    return Semantics(
      container: true,
      label: expiryText != null ? '$statusLabel. $expiryText' : statusLabel,
      child: DmxCardShell(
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
              ExcludeSemantics(
                child: Container(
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
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      statusLabel,
                      style: TextStyle(
                        fontFamily: AppTheme.fontDisplay,
                        fontWeight: FontWeight.w700,
                        color: accent,
                        fontSize: DmxTokens.textLg,
                      ),
                    ),
                    if (expiryText != null)
                      Text(
                        expiryText,
                        style: TextStyle(
                          fontFamily: AppTheme.fontBody,
                          color: textSecondary,
                          fontSize: DmxTokens.textSm,
                        ),
                      ),
                  ],
                ),
              ),
              ExcludeSemantics(
                child: Icon(
                  Icons.check_circle_rounded,
                  color: accent,
                  size: DmxTokens.iconMd,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGracePeriodBanner(BuildContext context, bool isDark) {
    final amber = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final expiredLabel = L10n.of(context, 'subscription_status_expired');
    final graceLabel = L10n.of(context, 'subscription_grace_period');
    final expiryText = provider.expiresAt != null
        ? '${L10n.of(context, 'subscription_expires')} ${formatLocalizedDateTime(context, provider.expiresAt!)}'
        : null;

    return Semantics(
      container: true,
      label: expiryText != null
          ? '$expiredLabel. $graceLabel. $expiryText'
          : '$expiredLabel. $graceLabel',
      child: DmxCardShell(
        accent: amber,
        radius: DmxTokens.radiusMd,
        child: Container(
          padding: const EdgeInsets.all(DmxTokens.spaceLg),
          color: amber.withValues(alpha: isDark ? 0.10 : 0.08),
          child: Row(
            children: [
              ExcludeSemantics(
                child: Icon(
                  Icons.warning_amber_rounded,
                  color: amber,
                  size: DmxTokens.iconLg,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      expiredLabel,
                      style: TextStyle(
                        fontFamily: AppTheme.fontDisplay,
                        fontWeight: FontWeight.w700,
                        color: amber,
                        fontSize: DmxTokens.textLg,
                      ),
                    ),
                    Text(
                      graceLabel,
                      style: TextStyle(
                        fontFamily: AppTheme.fontBody,
                        color: textSecondary,
                        fontSize: DmxTokens.textSm,
                      ),
                    ),
                    if (expiryText != null)
                      Text(
                        expiryText,
                        style: TextStyle(
                          fontFamily: AppTheme.fontBody,
                          color: textSecondary,
                          fontSize: DmxTokens.textXs,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFreeBanner(BuildContext context, bool isDark) {
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final textMuted = AppTheme.textMutedOf(isDark);
    final freeTitle = L10n.of(context, 'subscription_free_tier');
    final freeDesc = L10n.of(context, 'subscription_free_description');

    return Semantics(
      container: true,
      label: '$freeTitle. $freeDesc',
      child: DmxCardShell(
        radius: DmxTokens.radiusMd,
        showRail: false,
        child: Padding(
          padding: const EdgeInsets.all(DmxTokens.spaceLg),
          child: Row(
            children: [
              ExcludeSemantics(
                child: Container(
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
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      freeTitle,
                      style: TextStyle(
                        fontFamily: AppTheme.fontDisplay,
                        fontWeight: FontWeight.w700,
                        fontSize: DmxTokens.textLg,
                        color: textPrimary,
                      ),
                    ),
                    Text(
                      freeDesc,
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
      ),
    );
  }
}
