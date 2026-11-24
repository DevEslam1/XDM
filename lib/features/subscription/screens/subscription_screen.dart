import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/di/injection.dart';
import '../../../core/domain/subscription/subscription_plan.dart';
import '../../../core/services/subscription/purchase_service.dart';
import '../../../core/services/subscription/subscription_service.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/dmx_bottom_sheet.dart';
import '../../settings/provider/settings_provider.dart';
import '../provider/subscription_provider.dart';
import '../widgets/feature_comparison_table.dart';
import '../widgets/plan_card.dart';
import '../widgets/subscription_status_banner.dart';

/// Main subscription management screen.
class SubscriptionScreen extends StatelessWidget {
  const SubscriptionScreen({super.key});

  T? _maybeRead<T>(BuildContext context) {
    try {
      return context.read<T>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final existingProvider = _maybeRead<SubscriptionProvider>(context);
    if (existingProvider != null) {
      return ChangeNotifierProvider<SubscriptionProvider>.value(
        value: existingProvider,
        child: const _SubscriptionView(),
      );
    }

    return ChangeNotifierProvider(
      create: (ctx) {
        final subService = getIt.isRegistered<SubscriptionService>()
            ? inject<SubscriptionService>()
            : (_maybeRead<SubscriptionService>(ctx) ?? SubscriptionService());
        final purchaseService = getIt.isRegistered<PurchaseService>()
            ? inject<PurchaseService>()
            : (_maybeRead<PurchaseService>(ctx) ??
                PurchaseService(subscriptionService: subService));
        return SubscriptionProvider(
          subscriptionService: subService,
          purchaseService: purchaseService,
        );
      },
      child: const _SubscriptionView(),
    );
  }
}

class _SubscriptionView extends StatelessWidget {
  const _SubscriptionView();

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<SubscriptionProvider>();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    final red = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);

    return Scaffold(
      backgroundColor: isDark ? AppTheme.background : AppTheme.lightBackground,
      appBar: AppBar(
        title: Text(
          L10n.of(context, 'subscription_title'),
          style: TextStyle(
            fontFamily: AppTheme.fontDisplay,
            fontWeight: FontWeight.w700,
            color: textPrimary,
          ),
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          if (provider.isPremium)
            TextButton(
              onPressed: () => _showManageSubscription(context),
              child: Text(
                L10n.of(context, 'subscription_manage'),
                style: TextStyle(
                  fontFamily: AppTheme.fontDisplay,
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
              ),
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(DmxTokens.spaceXl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Status banner
            SubscriptionStatusBanner(provider: provider),
            const SizedBox(height: DmxTokens.space2xl),

            // Plan cards
            if (provider.isFree) ...[
              Text(
                L10n.of(context, 'subscription_choose_plan'),
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontFamily: AppTheme.fontDisplay,
                      fontWeight: FontWeight.w700,
                      color: textPrimary,
                    ),
              ),
              const SizedBox(height: DmxTokens.spaceLg),
              ...SubscriptionPlan.all.map((plan) => Padding(
                    padding: const EdgeInsets.only(bottom: DmxTokens.spaceMd),
                    child: PlanCard(
                      plan: plan,
                      isSelected: provider.selectedPlan?.id == plan.id,
                      onSelect: () {
                        HapticHelper.selectionClick(SettingsProvider.instance);
                        provider.selectPlan(plan);
                      },
                    ),
                  )),
              const SizedBox(height: DmxTokens.spaceLg),

              // Purchase button
              if (provider.selectedPlan != null)
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: provider.isPurchasing
                        ? null
                        : () => _purchase(context, provider),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: AppTheme.inkOn(accent),
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                      ),
                    ),
                    child: provider.isPurchasing
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SizedBox(
                                height: 18,
                                width: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppTheme.inkOn(accent),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                provider.purchaseState ==
                                        PurchaseLifecycleState.verifying
                                    ? 'Verifying receipt...'
                                    : 'Processing purchase...',
                                style: const TextStyle(
                                  fontFamily: AppTheme.fontDisplay,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15,
                                ),
                              ),
                            ],
                          )
                        : Text(
                            L10n.of(context, 'subscription_subscribe'),
                            style: const TextStyle(
                              fontFamily: AppTheme.fontDisplay,
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                            ),
                          ),
                  ),
                ),

              // Error display with inline Retry
              if (provider.error != null &&
                  provider.restoreEmptyMessage == null)
                Padding(
                  padding: const EdgeInsets.only(top: DmxTokens.spaceMd),
                  child: Container(
                    padding: const EdgeInsets.all(DmxTokens.spaceMd),
                    decoration: BoxDecoration(
                      color: red.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                      border: Border.all(
                        color: red.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.error_outline, color: red, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            provider.error!,
                            style: TextStyle(
                              fontFamily: AppTheme.fontBody,
                              color: red,
                              fontSize: DmxTokens.textMd,
                            ),
                          ),
                        ),
                        if (provider.selectedPlan != null &&
                            !provider.isPurchasing)
                          TextButton(
                            onPressed: () => _purchase(context, provider),
                            child: Text(
                              'Retry',
                              style: TextStyle(
                                fontFamily: AppTheme.fontDisplay,
                                fontWeight: FontWeight.w700,
                                color: red,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

              // Restore purchases empty-state notice
              if (provider.restoreEmptyMessage != null)
                Padding(
                  padding: const EdgeInsets.only(top: DmxTokens.spaceMd),
                  child: Container(
                    padding: const EdgeInsets.all(DmxTokens.spaceMd),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                      border: Border.all(
                        color: accent.withValues(alpha: 0.28),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.info_outline_rounded,
                            color: accent, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            provider.restoreEmptyMessage!,
                            style: TextStyle(
                              fontFamily: AppTheme.fontBody,
                              color: textPrimary,
                              fontSize: DmxTokens.textSm,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              const SizedBox(height: DmxTokens.spaceXl),

              // Restore purchases
              Center(
                child: TextButton(
                  onPressed: provider.isRestoring
                      ? null
                      : () => _restore(context, provider),
                  child: provider.isRestoring
                      ? SizedBox(
                          height: 16,
                          width: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: accent,
                          ),
                        )
                      : Text(
                          L10n.of(context, 'subscription_restore'),
                          style: TextStyle(
                            fontFamily: AppTheme.fontBody,
                            color: textSecondary,
                          ),
                        ),
                ),
              ),
            ],

            // Feature comparison
            const SizedBox(height: DmxTokens.space2xl),
            const FeatureComparisonTable(),
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }

  Future<void> _purchase(
      BuildContext context, SubscriptionProvider provider) async {
    HapticHelper.mediumImpact(SettingsProvider.instance);
    final success = await provider.purchaseSelectedPlan();
    if (success && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(L10n.of(context, 'subscription_welcome_premium')),
          backgroundColor: AppTheme.neonGreen,
          behavior: SnackBarBehavior.floating,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      );
    }
  }

  Future<void> _restore(
      BuildContext context, SubscriptionProvider provider) async {
    final success = await provider.restorePurchases();
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(success
              ? L10n.of(context, 'subscription_restore_success')
              : L10n.of(context, 'subscription_restore_failed')),
          backgroundColor: success ? AppTheme.neonGreen : AppTheme.neonRed,
          behavior: SnackBarBehavior.floating,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      );
    }
  }

  void _showManageSubscription(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);

    showDmxModalBottomSheet<void>(
      context: context,
      builder: (_) => DmxSheetContainer(
        isDark: isDark,
        accentColor: accent,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: DmxTokens.spaceMd),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                L10n.of(context, 'subscription_manage'),
                style: TextStyle(
                  fontFamily: AppTheme.fontDisplay,
                  fontSize: DmxTokens.textXl,
                  fontWeight: FontWeight.w700,
                  color: textPrimary,
                ),
              ),
              const SizedBox(height: DmxTokens.spaceMd),
              Text(
                L10n.of(context, 'subscription_manage_description'),
                style: TextStyle(
                  fontFamily: AppTheme.fontBody,
                  fontSize: DmxTokens.textMd,
                  color: textSecondary,
                ),
              ),
              const SizedBox(height: DmxTokens.spaceXl),
            ],
          ),
        ),
      ),
    );
  }
}
