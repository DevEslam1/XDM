import 'package:dmx/core/app_theme.dart';
import 'package:dmx/features/onboarding/screens/onboarding_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WS2 — Onboarding motion, PageView.builder, and particles', () {
    test(
      'OnboardingFloatingParticlesPainter.shouldRepaint returns false for delta < 0.02 and true for >= 0.02',
      () {
        final base = OnboardingFloatingParticlesPainter(
          progress: 0.20,
          color: AppTheme.neonBlue,
          isDark: true,
        );
        final tinyDelta = OnboardingFloatingParticlesPainter(
          progress: 0.219,
          color: AppTheme.neonBlue,
          isDark: true,
        );
        final exactThreshold = OnboardingFloatingParticlesPainter(
          progress: 0.22,
          color: AppTheme.neonBlue,
          isDark: true,
        );
        final largerDelta = OnboardingFloatingParticlesPainter(
          progress: 0.25,
          color: AppTheme.neonBlue,
          isDark: true,
        );
        final colorChanged = OnboardingFloatingParticlesPainter(
          progress: 0.20,
          color: AppTheme.neonGreen,
          isDark: true,
        );

        expect(tinyDelta.shouldRepaint(base), isFalse);
        expect(exactThreshold.shouldRepaint(base), isTrue);
        expect(largerDelta.shouldRepaint(base), isTrue);
        expect(colorChanged.shouldRepaint(base), isTrue);
      },
    );

    testWidgets(
      'uses PageView.builder, gates TickerMode to active page, and disposes previous page on switch',
      (tester) async {
        final settings = createMockSettingsProvider();
        await settings.load();
        await settings.setReduceVisuals(false);
        await settings.setBatterySaverMode(false);
        await settings.setEnableGlow(true);

        await tester.pumpWidget(
          createTestApp(
            settingsProvider: settings,
            child: const OnboardingScreen(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        // Verify PageView uses SliverChildBuilderDelegate (PageView.builder)
        final pageView = tester.widget<PageView>(find.byType(PageView));
        expect(pageView.childrenDelegate, isA<SliverChildBuilderDelegate>());

        // Verify only the active page has enabled TickerMode inside PageView
        final tickerModesPage0 = tester
            .widgetList<TickerMode>(
              find.descendant(
                of: find.byType(PageView),
                matching: find.byType(TickerMode),
              ),
            )
            .toList();
        expect(tickerModesPage0.where((t) => t.enabled).length, equals(1));

        // Verify page 0 is mounted and page 1 graphic is not yet built
        expect(find.text('PERSONALIZE'), findsOneWidget);
        expect(find.text('MULTI-THREADED ENGINE'), findsNothing);

        // Advance to page 1 (Speedometer)
        await tester.tap(find.text('Next'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text('MULTI-THREADED ENGINE'), findsOneWidget);
        // Page 0 was disposed by PageView.builder when leaving viewport
        expect(find.text('PERSONALIZE'), findsNothing);

        // Advance to page 2 (Platform grid) — page 1 Speedometer controllers disposed
        await tester.tap(find.text('Next'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text('YOUTUBE & BEYOND'), findsOneWidget);
        expect(find.text('MULTI-THREADED ENGINE'), findsNothing);

        final tickerModesPage2 = tester
            .widgetList<TickerMode>(
              find.descendant(
                of: find.byType(PageView),
                matching: find.byType(TickerMode),
              ),
            )
            .toList();
        expect(tickerModesPage2.where((t) => t.enabled).length, equals(1));
      },
    );

    testWidgets(
      'reduce-motion disables looping particle layer and page tickers cleanly',
      (tester) async {
        final settings = createMockSettingsProvider();
        await settings.load();
        await settings.setReduceVisuals(false);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: createTestApp(
              settingsProvider: settings,
              child: const OnboardingScreen(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        // Particle CustomPaint layer is not mounted when reduce-motion is active
        final particlePaints = tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .where((cp) => cp.painter is OnboardingFloatingParticlesPainter);
        expect(particlePaints, isEmpty);

        // Page TickerMode is disabled under reduce-motion
        final tickerModes = tester
            .widgetList<TickerMode>(
              find.descendant(
                of: find.byType(PageView),
                matching: find.byType(TickerMode),
              ),
            )
            .toList();
        expect(tickerModes, isNotEmpty);
        expect(tickerModes.every((t) => !t.enabled), isTrue);

        // Next button still advances instantaneously without hanging
        await tester.tap(find.text('Next'));
        await tester.pump();
        expect(find.text('MULTI-THREADED ENGINE'), findsOneWidget);
      },
    );
  });
}
