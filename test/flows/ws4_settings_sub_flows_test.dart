import 'dart:async';

import 'package:dmx/core/domain/subscription/subscription_plan.dart';
import 'package:dmx/core/domain/subscription/subscription_status.dart';
import 'package:dmx/core/domain/torrent_models.dart' show ProxyType;
import 'package:dmx/core/services/subscription/purchase_service.dart';
import 'package:dmx/core/services/subscription/sub_club_api_client.dart';
import 'package:dmx/core/services/subscription/subscription_service.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:dmx/features/settings/screens/network_settings_page.dart';
import 'package:dmx/features/settings/screens/settings_screen.dart';
import 'package:dmx/features/subscription/provider/subscription_provider.dart';
import 'package:dmx/features/subscription/screens/subscription_screen.dart';
import 'package:dmx/features/subscription/widgets/subscription_status_banner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../helpers/test_helpers.dart';

class _FakeSubClubApiClient extends SubClubApiClient {
  final SubClubValidationResponse nextResponse;
  final bool restoreResult;

  _FakeSubClubApiClient({
    required this.nextResponse,
    this.restoreResult = false,
  });

  @override
  Future<SubClubValidationResponse> validateReceipt(String receipt) async {
    return nextResponse;
  }

  @override
  Future<SubClubValidationResponse> restorePurchases({
    required String platform,
    required String accountToken,
  }) async {
    if (!restoreResult) {
      return const SubClubValidationResponse(status: SubscriptionStatus.free);
    }
    return nextResponse;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Flow 9 — Settings search deep-scroll + 1.2s highlight ring', () {
    testWidgets(
      'tapping search result switches category, deep-scrolls, and flashes 1.2s highlight ring',
      (tester) async {
        final settings = createMockSettingsProvider();
        await settings.load();
        await settings.setReduceVisuals(false);

        await tester.pumpWidget(
          createTestApp(
            settingsProvider: settings,
            child: const SettingsScreen(initialSection: 'downloads'),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(settings.activeSettingsTabIndex, equals(1));

        // Search for "quiet" (lives at the bottom of Appearance, tab 0)
        await tester.enterText(find.byType(TextField).first, 'quiet');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('Enable Quiet Hours'), findsOneWidget);

        // Tap the category jump header of the search result
        await tester.tap(find.text('GENERAL & APPEARANCE').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // Switched to Appearance tab (0) and highlight ring is active
        expect(settings.activeSettingsTabIndex, equals(0));
        expect(
          find.byKey(const ValueKey('settings_highlight_appearance.quiet_hours')),
          findsOneWidget,
        );

        // After 1.2s highlight ring clears cleanly
        await tester.pump(const Duration(milliseconds: 1300));
        expect(
          find.byKey(const ValueKey('settings_highlight_appearance.quiet_hours')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'reduce-motion renders static highlight ring for 1.2s without pulse',
      (tester) async {
        final settings = createMockSettingsProvider();
        await settings.load();

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: createTestApp(
              settingsProvider: settings,
              child: const SettingsScreen(initialSection: 'downloads'),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        await tester.enterText(find.byType(TextField).first, 'dht');
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 100));

        await tester.tap(find.text('TORRENT').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(settings.activeSettingsTabIndex, equals(3));
        expect(
          find.byKey(const ValueKey('settings_highlight_torrent.enable_dht')),
          findsOneWidget,
        );

        await tester.pump(const Duration(milliseconds: 1300));
        expect(
          find.byKey(const ValueKey('settings_highlight_torrent.enable_dht')),
          findsNothing,
        );
      },
    );
  });

  group('Flow 10 — Subscription lifecycle, restore empty-state, and expiry/grace banners',
      () {
    testWidgets(
      'walks idle -> pending -> verifying -> active, plus failed + Retry and restore empty-state',
      (tester) async {
        final settings = createMockSettingsProvider();
        await settings.load();
        final subService = SubscriptionService(
          apiClient: _FakeSubClubApiClient(
            nextResponse: const SubClubValidationResponse(
              status: SubscriptionStatus.free,
            ),
            restoreResult: false,
          ),
        );
        final purchaseService = PurchaseService(
          subscriptionService: subService,
          platformPurchaseInitiator: (_) async => true,
        );
        Completer<bool>? verifyCompleter;
        final provider = SubscriptionProvider(
          subscriptionService: subService,
          purchaseService: purchaseService,
          receiptVerifier: (_) {
            verifyCompleter = Completer<bool>();
            return verifyCompleter!.future;
          },
        );
        addTearDown(() {
          provider.dispose();
          purchaseService.dispose();
          subService.dispose();
        });

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
              ChangeNotifierProvider<SubscriptionService>.value(
                value: subService,
              ),
              ChangeNotifierProvider<SubscriptionProvider>.value(
                value: provider,
              ),
            ],
            child: MaterialApp(
              theme: ThemeData.dark(),
              home: const SubscriptionScreen(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(provider.purchaseState, PurchaseLifecycleState.idle);

        // Select Annual plan
        await tester.tap(find.text('Annual'));
        await tester.pump();

        // 1. Trigger purchase -> enters pending
        await tester.tap(find.text('Subscribe'));
        await tester.pump();
        expect(provider.purchaseState, PurchaseLifecycleState.pending);
        expect(find.text('Processing purchase...'), findsOneWidget);

        // 2. Fail from store -> enters failed with inline Retry
        purchaseService.completePurchase(
          productId: SubscriptionPlan.annual.productId,
          success: false,
          error: 'Store temporarily unavailable',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(provider.purchaseState, PurchaseLifecycleState.failed);
        expect(find.text('Store temporarily unavailable'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);

        // 3. Tap Retry -> pending -> store succeeds -> verifying -> active
        await tester.ensureVisible(find.text('Retry'));
        await tester.pump();
        await tester.tap(find.text('Retry'));
        await tester.pump();
        expect(provider.purchaseState, PurchaseLifecycleState.pending);

        purchaseService.completePurchase(
          productId: SubscriptionPlan.annual.productId,
          success: true,
          receipt: 'mock_receipt_ok',
        );
        await tester.pump();
        expect(provider.purchaseState, PurchaseLifecycleState.verifying);
        expect(find.text('Verifying receipt...'), findsOneWidget);

        verifyCompleter!.complete(true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(provider.purchaseState, PurchaseLifecycleState.active);
        expect(provider.isPurchasing, isFalse);
        expect(provider.error, isNull);

        // 4. Restore purchases when none exist -> shows clear empty-state copy
        await tester.ensureVisible(find.text('Restore Purchases'));
        await tester.pump();
        await tester.tap(find.text('Restore Purchases'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(
          find.text('No active purchases were found for this account.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'renders active expiry and expired grace-period banners cleanly',
      (tester) async {
        final settings = createMockSettingsProvider();
        await settings.load();

        // Active premium with expiry date
        final premiumService = SubscriptionService(
          apiClient: _FakeSubClubApiClient(
            nextResponse: SubClubValidationResponse(
              status: SubscriptionStatus.active,
              planId: 'annual',
              expiresAt: DateTime(2027, 6, 15).toIso8601String(),
            ),
            restoreResult: true,
          ),
        );
        await premiumService.restorePurchases(accountToken: 'tok_active');

        final premiumPurchase = PurchaseService(
          subscriptionService: premiumService,
        );
        final premiumProvider = SubscriptionProvider(
          subscriptionService: premiumService,
          purchaseService: premiumPurchase,
        );

        // Expired grace-period subscription
        final graceService = SubscriptionService(
          apiClient: _FakeSubClubApiClient(
            nextResponse: SubClubValidationResponse(
              status: SubscriptionStatus.expired,
              planId: 'annual',
              expiresAt: DateTime(2026, 11, 23).toIso8601String(),
              isInGracePeriod: true,
            ),
            restoreResult: true,
          ),
        );
        await graceService.restorePurchases(accountToken: 'tok_expired');

        final gracePurchase = PurchaseService(
          subscriptionService: graceService,
        );
        final graceProvider = SubscriptionProvider(
          subscriptionService: graceService,
          purchaseService: gracePurchase,
        );

        addTearDown(() {
          premiumProvider.dispose();
          premiumPurchase.dispose();
          premiumService.dispose();
          graceProvider.dispose();
          gracePurchase.dispose();
          graceService.dispose();
        });

        await tester.pumpWidget(
          createTestApp(
            settingsProvider: settings,
            child: Column(
              children: [
                SubscriptionStatusBanner(provider: premiumProvider),
                const SizedBox(height: 12),
                SubscriptionStatusBanner(provider: graceProvider),
              ],
            ),
          ),
        );
        await tester.pump();

        expect(find.byIcon(Icons.diamond_rounded), findsOneWidget);
        expect(find.textContaining('2027'), findsOneWidget);
        expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
        expect(find.textContaining('2026'), findsOneWidget);
      },
    );
  });

  group('Task 4.1 — Proxy & SSL async apply (loading -> error + retry -> success)',
      () {
    testWidgets(
      'shows loading, resets on error with inline Retry, and succeeds on retry',
      (tester) async {
        final settings = createMockSettingsProvider();
        await settings.load();
        await settings.setProxySettings(
          host: '127.0.0.1',
          port: 1080,
          type: ProxyType.http,
        );

        var attempt = 0;
        Completer<void>? pendingApply;

        await tester.pumpWidget(
          createTestApp(
            settingsProvider: settings,
            child: NetworkSettingsPage(
              onApplyProxy: (_) {
                attempt++;
                pendingApply = Completer<void>();
                return pendingApply!.future;
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        final applyFinder = find.text('APPLY PROXY & SSL');
        await tester.ensureVisible(applyFinder);
        await tester.pump();

        // 1. Tap Apply -> enters loading state
        await tester.tap(applyFinder);
        await tester.pump();
        expect(attempt, equals(1));
        expect(find.text('APPLYING...'), findsOneWidget);

        // 2. First attempt throws -> resets loading in finally, shows inline error + Retry
        pendingApply!.completeError(Exception('Proxy handshake failed'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('APPLYING...'), findsNothing);
        expect(find.textContaining('Proxy handshake failed'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);

        // 3. Tap Retry -> enters loading -> completes with success feedback
        await tester.tap(find.text('Retry'));
        await tester.pump();
        expect(attempt, equals(2));
        expect(find.text('APPLYING...'), findsOneWidget);

        pendingApply!.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('APPLYING...'), findsNothing);
        expect(find.text('Proxy & SSL settings applied'), findsOneWidget);
        expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
      },
    );
  });
}
