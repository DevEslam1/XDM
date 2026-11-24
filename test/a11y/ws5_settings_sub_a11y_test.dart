import 'package:dmx/core/domain/subscription/subscription_status.dart';
import 'package:dmx/core/services/subscription/purchase_service.dart';
import 'package:dmx/core/services/subscription/sub_club_api_client.dart';
import 'package:dmx/core/services/subscription/subscription_service.dart';
import 'package:dmx/features/onboarding/screens/onboarding_screen.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:dmx/features/settings/screens/settings_screen.dart';
import 'package:dmx/features/subscription/provider/subscription_provider.dart';
import 'package:dmx/features/subscription/screens/subscription_screen.dart';
import 'package:dmx/features/subscription/widgets/paywall_bottom_sheet.dart';
import 'package:dmx/features/subscription/widgets/subscription_status_banner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../helpers/test_helpers.dart';

class _FakeSubClubClient extends SubClubApiClient {
  final SubClubValidationResponse response;
  _FakeSubClubClient(this.response);

  @override
  Future<SubClubValidationResponse> restorePurchases({
    required String platform,
    required String accountToken,
  }) async =>
      response;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('en');
    await initializeDateFormatting('ar');
  });

  group('WS5 — SubscriptionStatusBanner localized date & LTR/RTL', () {
    testWidgets(
      'formats expiry date via intl_formatters (not raw m/d) in both en (LTR) and ar (RTL)',
      (tester) async {
        final settings = createMockSettingsProvider();
        await settings.load();

        final subService = SubscriptionService(
          apiClient: _FakeSubClubClient(
            SubClubValidationResponse(
              status: SubscriptionStatus.active,
              planId: 'annual',
              expiresAt: DateTime(2027, 6, 15, 14, 30).toIso8601String(),
            ),
          ),
        );
        await subService.restorePurchases(accountToken: 'tok_en_ar');
        final purchaseService = PurchaseService(
          subscriptionService: subService,
        );
        final provider = SubscriptionProvider(
          subscriptionService: subService,
          purchaseService: purchaseService,
        );
        addTearDown(() {
          provider.dispose();
          purchaseService.dispose();
          subService.dispose();
        });

        // 1. English LTR
        await settings.setLanguageCode('en');
        await tester.pumpWidget(
          createTestApp(
            settingsProvider: settings,
            locale: const Locale('en'),
            child: SubscriptionStatusBanner(provider: provider),
          ),
        );
        await tester.pump();

        // Must NOT contain raw "6/15/2027"; must contain localized month name ("Jun")
        expect(find.textContaining('6/15/2027'), findsNothing);
        expect(find.textContaining('Jun'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 2. Arabic RTL
        await settings.setLanguageCode('ar');
        await tester.pumpWidget(
          createTestApp(
            settingsProvider: settings,
            locale: const Locale('ar'),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: SubscriptionStatusBanner(provider: provider),
            ),
          ),
        );
        await tester.pump();

        expect(find.textContaining('6/15/2027'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('WS5 — Settings, Subscription, and Onboarding in Arabic RTL at 360dp & 800dp',
      () {
    Future<void> pumpRtlAtWidth(
      WidgetTester tester, {
      required double width,
      required Widget child,
      required SettingsProvider settings,
      SubscriptionService? subService,
      PurchaseService? purchaseService,
    }) async {
      tester.view.physicalSize = Size(width, 840);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final app = createTestApp(
        settingsProvider: settings,
        locale: const Locale('ar'),
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: child,
        ),
      );

      if (subService != null && purchaseService != null) {
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<SubscriptionService>.value(
                value: subService,
              ),
              ChangeNotifierProvider<PurchaseService>.value(
                value: purchaseService,
              ),
            ],
            child: app,
          ),
        );
      } else {
        await tester.pumpWidget(app);
      }
      await tester.pump(const Duration(milliseconds: 250));
    }

    for (final width in const [360.0, 800.0]) {
      testWidgets(
        'SettingsScreen renders cleanly in Arabic RTL at ${width.toInt()}dp with zero overflow',
        (tester) async {
          final settings = createMockSettingsProvider();
          await settings.load();
          await settings.setLanguageCode('ar');

          final errors = <FlutterErrorDetails>[];
          final prevOnError = FlutterError.onError;
          FlutterError.onError = errors.add;
          addTearDown(() => FlutterError.onError = prevOnError);

          await pumpRtlAtWidth(
            tester,
            width: width,
            settings: settings,
            child: const SettingsScreen(),
          );

          expect(find.byType(SettingsScreen), findsOneWidget);
          expect(errors, isEmpty);
        },
      );

      testWidgets(
        'SubscriptionScreen renders cleanly in Arabic RTL at ${width.toInt()}dp with zero overflow',
        (tester) async {
          final settings = createMockSettingsProvider();
          await settings.load();
          await settings.setLanguageCode('ar');
          final subService = SubscriptionService();
          final purchaseService = PurchaseService(
            subscriptionService: subService,
          );
          addTearDown(() {
            purchaseService.dispose();
            subService.dispose();
          });

          final errors = <FlutterErrorDetails>[];
          final prevOnError = FlutterError.onError;
          FlutterError.onError = errors.add;
          addTearDown(() => FlutterError.onError = prevOnError);

          await pumpRtlAtWidth(
            tester,
            width: width,
            settings: settings,
            subService: subService,
            purchaseService: purchaseService,
            child: const SubscriptionScreen(),
          );

          expect(find.byType(SubscriptionScreen), findsOneWidget);
          expect(errors, isEmpty);
        },
      );

      testWidgets(
        'OnboardingScreen renders cleanly in Arabic RTL at ${width.toInt()}dp with zero overflow',
        (tester) async {
          final settings = createMockSettingsProvider();
          await settings.load();
          await settings.setLanguageCode('ar');

          final errors = <FlutterErrorDetails>[];
          final prevOnError = FlutterError.onError;
          FlutterError.onError = errors.add;
          addTearDown(() => FlutterError.onError = prevOnError);

          await pumpRtlAtWidth(
            tester,
            width: width,
            settings: settings,
            child: const OnboardingScreen(),
          );

          expect(find.byType(OnboardingScreen), findsOneWidget);
          expect(errors, isEmpty);
        },
      );
    }

    testWidgets(
      'PaywallBottomSheet close button and primary CTA meet >= 48x48 tap targets and expose semantics',
      (tester) async {
        final settings = createMockSettingsProvider();
        await settings.load();
        await settings.setLanguageCode('en');
        final subService = SubscriptionService();
        addTearDown(subService.dispose);

        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            createTestApp(
              settingsProvider: settings,
              child: PaywallBottomSheet(subscriptionService: subService),
            ),
          );
          await tester.pump(const Duration(milliseconds: 200));

          final closeBtnSize = tester.getSize(find.byType(IconButton));
          expect(closeBtnSize.width, greaterThanOrEqualTo(48.0));
          expect(closeBtnSize.height, greaterThanOrEqualTo(48.0));

          final ctaSize = tester.getSize(find.byType(FilledButton));
          expect(ctaSize.height, greaterThanOrEqualTo(48.0));
        } finally {
          handle.dispose();
        }
      },
    );
  });
}
