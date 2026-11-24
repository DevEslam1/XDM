import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/domain/subscription/subscription_plan.dart';
import '../../../core/services/subscription/subscription_service.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/dmx_bottom_sheet.dart';
import '../../settings/provider/settings_provider.dart';
import '../provider/subscription_provider.dart';
import '../screens/subscription_screen.dart';

/// Bottom sheet shown when a free user attempts a premium-only action.
///
/// Displays the upgrade CTA with plan options and pricing.
class PaywallBottomSheet extends StatefulWidget {
  final SubscriptionService subscriptionService;
  final SubscriptionProvider? subscriptionProvider;
  final String? featureName;
  final VoidCallback? onDismiss;

  const PaywallBottomSheet({
    super.key,
    required this.subscriptionService,
    this.subscriptionProvider,
    this.featureName,
    this.onDismiss,
  });

  static Future<void> show(
    BuildContext context, {
    String? featureName,
    VoidCallback? onDismiss,
    SubscriptionProvider? subscriptionProvider,
  }) {
    SubscriptionProvider? resolvedProvider = subscriptionProvider;
    if (resolvedProvider == null) {
      try {
        resolvedProvider = context.read<SubscriptionProvider>();
      } on ProviderNotFoundException {
        resolvedProvider = null;
      }
    }
    return showDmxModalBottomSheet<void>(
      context: context,
      builder: (_) => PaywallBottomSheet(
        subscriptionService: context.read<SubscriptionService>(),
        subscriptionProvider: resolvedProvider,
        featureName: featureName,
        onDismiss: onDismiss,
      ),
    );
  }

  @override
  State<PaywallBottomSheet> createState() => _PaywallBottomSheetState();
}

class _PaywallBottomSheetState extends State<PaywallBottomSheet> {
  SubscriptionPlan _selectedPlan = SubscriptionPlan.annual;
  bool _purchaseSucceeded = false;

  SubscriptionProvider? _resolveProvider(BuildContext context) {
    if (widget.subscriptionProvider != null) {
      return widget.subscriptionProvider;
    }
    try {
      return context.watch<SubscriptionProvider>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = _resolveProvider(context);
    if (widget.subscriptionProvider != null) {
      return ListenableBuilder(
        listenable: widget.subscriptionProvider!,
        builder: (context, _) => _buildContent(context, provider),
      );
    }
    return _buildContent(context, provider);
  }

  Widget _buildContent(
    BuildContext context,
    SubscriptionProvider? provider,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final textMuted = AppTheme.textMutedOf(isDark);
    final isPurchasing = provider?.isPurchasing ?? false;

    final highlights = isRtl
        ? const [
            (Icons.bolt_rounded, 'تنزيل متعدد المسارات بأقصى سرعة'),
            (Icons.block_rounded, 'تجربة نظيفة بدون إعلانات'),
            (Icons.hub_rounded, 'أدوات التورنت والوسائط المتقدمة'),
          ]
        : const [
            (Icons.bolt_rounded, 'Max-speed multi-segment acceleration'),
            (Icons.block_rounded, 'Clean, ad-free downloading experience'),
            (Icons.hub_rounded, 'Advanced torrent, playlist & cloud tools'),
          ];

    return DmxSheetContainer(
      scrollable: true,
      showDragHandle: true,
      showHeaderDivider: false,
      isDark: isDark,
      accentColor: accent,
      padding: const EdgeInsetsDirectional.fromSTEB(
        DmxTokens.sheetHorizontalPadding,
        4,
        DmxTokens.sheetHorizontalPadding,
        16,
      ),
      footer: _buildFooter(context, provider, isDark, accent, textMuted),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top dismiss button row + centered hero emblem
          Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      accent.withValues(alpha: isDark ? 0.22 : 0.16),
                      accent.withValues(alpha: isDark ? 0.06 : 0.04),
                    ],
                  ),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: accent.withValues(alpha: isDark ? 0.35 : 0.28),
                    width: 1,
                  ),
                ),
                child: Icon(
                  Icons.diamond_rounded,
                  color: accent,
                  size: 32,
                ),
              ),
              PositionedDirectional(
                top: 0,
                end: 0,
                child: IconButton(
                  onPressed: () {
                    widget.onDismiss?.call();
                    Navigator.of(context).maybePop();
                  },
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  icon: Icon(Icons.close_rounded, size: 20, color: textMuted),
                  style: IconButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    backgroundColor: isDark
                        ? AppTheme.surfaceRaised.withValues(alpha: 0.7)
                        : AppTheme.lightBgSunken.withValues(alpha: 0.9),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // Title
          Text(
            widget.featureName != null
                ? L10n.of(context, 'subscription_unlock_feature')
                : L10n.of(context, 'subscription_go_premium'),
            style: TextStyle(
              fontFamily: AppTheme.fontDisplay,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
              color: textPrimary,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),

          if (widget.featureName != null && widget.featureName!.isNotEmpty) ...[
            Center(
              child: Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: isDark ? 0.14 : 0.10),
                  borderRadius: BorderRadius.circular(DmxTokens.radiusFull),
                  border: Border.all(
                    color: accent.withValues(alpha: 0.3),
                    width: 0.8,
                  ),
                ),
                child: Text(
                  widget.featureName!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AppTheme.fontDisplay,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: accent,
                  ),
                ),
              ),
            ),
          ],

          Text(
            L10n.of(context, 'subscription_paywall_subtitle'),
            style: TextStyle(
              fontFamily: AppTheme.fontBody,
              fontSize: 13,
              height: 1.4,
              color: textSecondary,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),

          // Value highlights
          DmxSheetSection(
            isDark: isDark,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(
              children: [
                for (var i = 0; i < highlights.length; i++) ...[
                  if (i > 0) const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(highlights[i].$1, size: 16, color: accent),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          highlights[i].$2,
                          style: TextStyle(
                            fontFamily: AppTheme.fontBody,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Plan selection
          ...SubscriptionPlan.all.map(
            (plan) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _buildPlanOption(
                context,
                plan,
                isDark,
                accent,
                isPurchasing: isPurchasing,
                provider: provider,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(
    BuildContext context,
    SubscriptionProvider? provider,
    bool isDark,
    Color accent,
    Color textMuted,
  ) {
    final dividerColor = AppTheme.hairlineBorder(isDark);
    final isPurchasing = provider?.isPurchasing ?? false;
    final error = provider?.error;
    final isSuccess = _purchaseSucceeded || (provider?.isPremium ?? false);
    final green = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final red = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: 1, thickness: 0.8, color: dividerColor),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 12, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (error != null && error.isNotEmpty) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: red.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                    border: Border.all(
                      color: red.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline, color: red, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          error,
                          style: TextStyle(
                            fontFamily: AppTheme.fontBody,
                            fontSize: 12,
                            color: red,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (isSuccess) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: green.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(DmxTokens.radiusSm),
                    border: Border.all(
                      color: green.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.check_circle_outline, color: green, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          L10n.of(context, 'subscription_welcome_premium'),
                          style: TextStyle(
                            fontFamily: AppTheme.fontBody,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: green,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              FilledButton(
                onPressed:
                    isPurchasing ? null : () => _subscribe(context, provider),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 50),
                  backgroundColor: accent,
                  foregroundColor: AppTheme.inkOn(accent),
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                  ),
                ),
                child: isPurchasing
                    ? SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppTheme.inkOn(accent),
                        ),
                      )
                    : Text(
                        L10n.of(context, 'subscription_subscribe_now'),
                        style: const TextStyle(
                          fontFamily: AppTheme.fontDisplay,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          letterSpacing: 0.2,
                        ),
                      ),
              ),
              const SizedBox(height: 10),
              Text(
                L10n.of(context, 'subscription_terms'),
                style: TextStyle(
                  fontFamily: AppTheme.fontBody,
                  fontSize: 11,
                  height: 1.35,
                  color: textMuted,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPlanOption(
    BuildContext context,
    SubscriptionPlan plan,
    bool isDark,
    Color accent, {
    required bool isPurchasing,
    required SubscriptionProvider? provider,
  }) {
    final isSelected = _selectedPlan.id == plan.id;
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final textMuted = AppTheme.textMutedOf(isDark);
    final amber = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
    final unselectedBorder = AppTheme.hairlineBorder(isDark);

    return GestureDetector(
      onTap: isPurchasing
          ? null
          : () {
              HapticHelper.selectionClick(SettingsProvider.instance);
              setState(() {
                _selectedPlan = plan;
                _purchaseSucceeded = false;
              });
              provider?.clearError();
              provider?.selectPlan(plan);
            },
      child: AnimatedContainer(
        duration: DmxMotion.effectiveDuration(context, DmxMotion.fast),
        curve: DmxMotion.standard,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          color: isSelected
              ? accent.withValues(alpha: isDark ? 0.12 : 0.08)
              : AppTheme.surfaceColor(isDark, elevated: false),
          borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
          border: Border.all(
            color: isSelected ? accent : unselectedBorder,
            width: isSelected ? 1.8 : 0.8,
          ),
        ),
        child: Row(
          children: [
            // Radio indicator
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: isSelected ? accent : textMuted,
                  width: 2,
                ),
                color: isSelected ? accent : Colors.transparent,
              ),
              child: isSelected
                  ? Center(
                      child: Icon(
                        Icons.check_rounded,
                        size: 13,
                        color: AppTheme.inkOn(accent),
                      ),
                    )
                  : null,
            ),
            const SizedBox(width: 12),

            // Plan info
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          plan.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AppTheme.fontDisplay,
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: textPrimary,
                          ),
                        ),
                      ),
                      if (plan.isPopular) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color:
                                amber.withValues(alpha: isDark ? 0.18 : 0.14),
                            borderRadius:
                                BorderRadius.circular(DmxTokens.radiusSm),
                            border: Border.all(
                              color: amber.withValues(alpha: 0.35),
                              width: 0.8,
                            ),
                          ),
                          child: Text(
                            'POPULAR',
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
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    plan.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppTheme.fontBody,
                      fontSize: 12,
                      color: textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),

            // Price
            Text(
              '${plan.price}${plan.period}',
              style: AppTheme.dataStyle(
                isDark: isDark,
                size: 15,
                color: isSelected ? accent : textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _subscribe(
    BuildContext context,
    SubscriptionProvider? provider,
  ) async {
    HapticHelper.mediumImpact(SettingsProvider.instance);
    if (provider != null) {
      if (provider.isPurchasing) return;
      provider.selectPlan(_selectedPlan);
      final success = await provider.purchaseSelectedPlan();
      if (!mounted || !context.mounted) return;
      if (success) {
        setState(() => _purchaseSucceeded = true);
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(L10n.of(context, 'subscription_welcome_premium')),
            backgroundColor: AppTheme.neonGreen,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        );
        final navigator = Navigator.of(context);
        if (navigator.canPop()) {
          navigator.pop();
        }
      }
      return;
    }

    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    }
    await navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const SubscriptionScreen(),
      ),
    );
  }
}
