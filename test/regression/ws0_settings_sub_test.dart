import 'package:dmx/core/domain/subscription/subscription_plan.dart';
import 'package:dmx/core/domain/torrent_models.dart' show ProxyType;
import 'package:dmx/core/services/subscription/purchase_service.dart';
import 'package:dmx/core/services/subscription/subscription_service.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:dmx/features/settings/registry/settings_search_registry.dart';
import 'package:dmx/features/settings/screens/settings_screen.dart';
import 'package:dmx/features/settings/widgets/settings_tiles.dart';
import 'package:dmx/features/subscription/provider/subscription_provider.dart';
import 'package:dmx/features/subscription/screens/subscription_screen.dart';
import 'package:dmx/features/subscription/widgets/paywall_bottom_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../helpers/test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('D4 — PaywallBottomSheet navigation and purchase states', () {
    late SubscriptionService subscriptionService;
    late PurchaseService purchaseService;
    late SubscriptionProvider subscriptionProvider;
    late SettingsProvider settings;

    setUp(() {
      settings = createMockSettingsProvider();
      subscriptionService = SubscriptionService();
      purchaseService = PurchaseService(
        subscriptionService: subscriptionService,
        platformPurchaseInitiator: (_) async => true,
      );
      subscriptionProvider = SubscriptionProvider(
        subscriptionService: subscriptionService,
        purchaseService: purchaseService,
      );
    });

    tearDown(() {
      subscriptionProvider.dispose();
      purchaseService.dispose();
      subscriptionService.dispose();
    });

    testWidgets(
      'navigates to SubscriptionScreen via MaterialPageRoute without named /subscription route',
      (tester) async {
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<SubscriptionService>.value(
                value: subscriptionService,
              ),
              ChangeNotifierProvider<PurchaseService>.value(
                value: purchaseService,
              ),
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ],
            child: MaterialApp(
              theme: ThemeData.dark(),
              // Deliberately NO '/subscription' named route registered.
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () => PaywallBottomSheet.show(
                        context,
                        featureName: 'Multi-segment boost',
                      ),
                      child: const Text('Open Paywall'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Paywall'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.byType(PaywallBottomSheet), findsOneWidget);

        await tester.tap(find.text('Subscribe Now'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.byType(SubscriptionScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'drives loading, error, and success states from SubscriptionProvider',
      (tester) async {
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<SubscriptionService>.value(
                value: subscriptionService,
              ),
              ChangeNotifierProvider<SubscriptionProvider>.value(
                value: subscriptionProvider,
              ),
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ],
            child: MaterialApp(
              theme: ThemeData.dark(),
              home: Scaffold(
                body: PaywallBottomSheet(
                  subscriptionService: subscriptionService,
                  subscriptionProvider: subscriptionProvider,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        // 1. Tap Subscribe Now -> enters loading state (isPurchasing == true)
        await tester.tap(find.text('Subscribe Now'));
        await tester.pump();

        expect(subscriptionProvider.isPurchasing, isTrue);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        final loadingBtn =
            tester.widget<FilledButton>(find.byType(FilledButton));
        expect(loadingBtn.onPressed, isNull);

        // 2. Platform returns error -> exits loading and renders error banner
        purchaseService.completePurchase(
          productId: SubscriptionPlan.annual.productId,
          success: false,
          error: 'Payment declined by issuer',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(subscriptionProvider.isPurchasing, isFalse);
        expect(subscriptionProvider.error, 'Payment declined by issuer');
        expect(find.text('Payment declined by issuer'), findsOneWidget);
        expect(find.byIcon(Icons.error_outline), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);

        // 3. Retry and complete successfully -> displays success state
        await tester.tap(find.text('Subscribe Now'));
        await tester.pump();
        expect(subscriptionProvider.isPurchasing, isTrue);

        purchaseService.completePurchase(
          productId: SubscriptionPlan.annual.productId,
          success: true,
          receipt: 'valid_receipt_token_123',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(subscriptionProvider.isPurchasing, isFalse);
        expect(subscriptionProvider.error, isNull);
        expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
        expect(find.text('Payment declined by issuer'), findsNothing);
      },
    );
  });

  group('D6 — SettingsScreen full live search registry', () {
    Future<void> enterSearchQuery(WidgetTester tester, String query) async {
      final textField = find.byType(TextField).first;
      await tester.enterText(textField, query);
      // Wait past the 300ms search debounce.
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets(
      'registry covers all 6 categories with unique IDs',
      (tester) async {
        final settings = createMockSettingsProvider();
        late List<String> ids;
        late Set<int> categories;

        await tester.pumpWidget(
          createTestApp(
            settingsProvider: settings,
            child: Builder(
              builder: (context) {
                final entries = SettingsSearchRegistry.entries(context);
                ids = entries.map((e) => e.id).toList();
                categories = entries.map((e) => e.categoryIndex).toSet();
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(ids.length, greaterThanOrEqualTo(40));
        expect(ids.toSet().length, equals(ids.length));
        expect(categories, containsAll([0, 1, 2, 3, 4, 5]));
      },
    );

    testWidgets(
      'searching proxy, dht, quiet, and socks returns live tappable results',
      (tester) async {
        final settings = createMockSettingsProvider();
        await settings.setEnableDht(true);
        await settings.setQuietHoursEnabled(false);
        await settings.setProxySettings(
          host: '127.0.0.1',
          port: 1080,
          type: ProxyType.none,
        );

        await tester.pumpWidget(
          createTestApp(
            settingsProvider: settings,
            child: const SettingsScreen(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        // 1. "proxy" -> Proxy Type dropdown
        await enterSearchQuery(tester, 'proxy');
        expect(find.text('Proxy Type'), findsOneWidget);
        expect(find.byType(DropdownTile<ProxyType>), findsOneWidget);

        // Live provider update reflects immediately in search results
        await settings.setProxySettings(
          host: '127.0.0.1',
          port: 1080,
          type: ProxyType.socks5,
        );
        await tester.pump(const Duration(milliseconds: 100));
        final proxyDropdown = tester.widget<DropdownTile<ProxyType>>(
          find.byType(DropdownTile<ProxyType>),
        );
        expect(proxyDropdown.value, ProxyType.socks5);

        // 2. "socks" -> Proxy Type dropdown mentioning SOCKS5
        await enterSearchQuery(tester, 'socks');
        expect(find.text('Proxy Type'), findsOneWidget);
        expect(find.byType(DropdownTile<ProxyType>), findsOneWidget);

        // 3. "dht" -> Enable DHT switch, tappable & live-updating
        await enterSearchQuery(tester, 'dht');
        expect(
          find.text('Enable DHT (Distributed Hash Table)'),
          findsOneWidget,
        );
        final dhtSwitchFinder = find.descendant(
          of: find.byType(SwitchTile),
          matching: find.byType(Switch),
        );
        expect(tester.widget<Switch>(dhtSwitchFinder.first).value, isTrue);

        // Tap the search result switch directly
        await tester.tap(dhtSwitchFinder.first);
        await tester.pump(const Duration(milliseconds: 150));
        expect(settings.enableDht, isFalse);
        expect(tester.widget<Switch>(dhtSwitchFinder.first).value, isFalse);

        // External provider update reflects live without re-searching
        await settings.setEnableDht(true);
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.widget<Switch>(dhtSwitchFinder.first).value, isTrue);

        // 4. "quiet" -> Enable Quiet Hours switch, tappable & live-updating
        await enterSearchQuery(tester, 'quiet');
        expect(find.text('Enable Quiet Hours'), findsOneWidget);
        final quietSwitchFinder = find.descendant(
          of: find.byType(SwitchTile),
          matching: find.byType(Switch),
        );
        expect(tester.widget<Switch>(quietSwitchFinder.first).value, isFalse);

        await tester.tap(quietSwitchFinder.first);
        await tester.pump(const Duration(milliseconds: 150));
        expect(settings.quietHoursEnabled, isTrue);
        expect(tester.widget<Switch>(quietSwitchFinder.first).value, isTrue);
      },
    );
  });

  group('D9 — DropdownTile assert-safety for out-of-range/unknown values', () {
    testWidgets(
      'renders int DropdownTile with out-of-range stored value without assertion error',
      (tester) async {
        int? selected = 4; // Not in [1, 2, 3, 5, 8]
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: Column(
                children: [
                  DropdownTile<int>(
                    title: 'Max Downloads',
                    subtitle: 'Concurrent downloads',
                    value: selected,
                    items: const [1, 2, 3, 5, 8],
                    accentColor: Colors.cyan,
                    onChanged: (val) => selected = val,
                  ),
                  DropdownTile<int>(
                    title: 'Retry Delay',
                    subtitle: 'Seconds',
                    value: 99, // Not in [5, 10, 30, 60]
                    items: const [5, 10, 30, 60],
                    itemLabels: const {5: '5s', 10: '10s', 30: '30s', 60: '60s'},
                    accentColor: Colors.blue,
                    onChanged: (_) {},
                  ),
                  DropdownTile<int>(
                    title: 'Max Seeding Time',
                    subtitle: 'Minutes',
                    value: 45, // Not in [0, 15, 30, 60, 120, 240, 1440]
                    items: const [0, 15, 30, 60, 120, 240, 1440],
                    accentColor: Colors.green,
                    onChanged: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('4'), findsOneWidget);
        expect(find.text('99'), findsOneWidget);
        expect(find.text('45'), findsOneWidget);
      },
    );

    testWidgets(
      'renders String DropdownTile with unknown value and duplicate items safely',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: DropdownTile<String>(
                title: 'Theme Mode',
                subtitle: 'Appearance',
                value: 'legacy_neon',
                items: const ['light', 'dark', 'dark', 'amoled', 'system'],
                itemLabels: const {
                  'light': 'LIGHT',
                  'dark': 'DARK',
                  'amoled': 'AMOLED',
                  'system': 'SYSTEM',
                },
                accentColor: Colors.amber,
                onChanged: (_) {},
              ),
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('legacy_neon'), findsOneWidget);
      },
    );
  });
}
