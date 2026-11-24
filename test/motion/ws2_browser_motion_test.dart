import 'dart:typed_data';

import 'package:dmx/core/app_theme.dart';
import 'package:dmx/features/browser/screens/browser_screen.dart';
import 'package:dmx/features/browser/services/tab_thumbnail_cache.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_helpers.dart';

void main() {
  group('WS2 2.2 — browser pulse widgets respect reduce-motion', () {
    Future<SettingsProvider> loadedSettings({
      bool reduceVisuals = false,
      bool enableGlow = true,
    }) async {
      final settings = createMockSettingsProvider();
      await settings.load();
      await settings.setReduceVisuals(reduceVisuals);
      await settings.setEnableGlow(enableGlow);
      return settings;
    }

    testWidgets(
        '_RadarSweep stops ticker under MediaQuery.disableAnimations and reduceVisuals',
        (tester) async {
      final settings = await loadedSettings(reduceVisuals: false);

      await tester.pumpWidget(
        createTestApp(
          settingsProvider: settings,
          child: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: Center(
                child: buildTestRadarSweep(
                  color: AppTheme.neonBlue,
                  active: true,
                ),
              ),
            ),
          ),
        ),
      );

      // If an unchecked looping ticker were active, pumpAndSettle would throw
      // a "pumpAndSettle timed out" error.
      await tester.pumpAndSettle();
      expect(find.byType(CustomPaint), findsWidgets);

      // Also verify via SettingsProvider.reduceVisuals with normal MediaQuery.
      final reducedSettings = await loadedSettings(reduceVisuals: true);
      await tester.pumpWidget(
        createTestApp(
          settingsProvider: reducedSettings,
          child: Scaffold(
            body: Center(
              child: buildTestRadarSweep(
                color: AppTheme.neonBlue,
                active: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CustomPaint), findsWidgets);
    });

    testWidgets(
        '_SignalFab stops pulse ticker under MediaQuery.disableAnimations and reduceVisuals',
        (tester) async {
      final settings = await loadedSettings(reduceVisuals: false);

      await tester.pumpWidget(
        createTestApp(
          settingsProvider: settings,
          child: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: Center(
                child: buildTestSignalFab(
                  color: AppTheme.neonBlue,
                  icon: Icons.download_rounded,
                  label: 'Download',
                  pulse: true,
                  isDark: true,
                  onPressed: () {},
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(find.text('Download'), findsOneWidget);

      final reducedSettings = await loadedSettings(reduceVisuals: true);
      await tester.pumpWidget(
        createTestApp(
          settingsProvider: reducedSettings,
          child: Scaffold(
            body: Center(
              child: buildTestSignalFab(
                color: AppTheme.neonBlue,
                icon: Icons.download_rounded,
                label: 'Download',
                pulse: true,
                isDark: true,
                onPressed: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Download'), findsOneWidget);
    });

    testWidgets(
        '_ScanlineProgress renders static bar and stops ticker under reduce-motion',
        (tester) async {
      final settings = await loadedSettings(reduceVisuals: false);

      await tester.pumpWidget(
        createTestApp(
          settingsProvider: settings,
          child: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: Center(
                child: buildTestScanlineProgress(
                  progress: 0.55,
                  isDark: true,
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      final reducedSettings = await loadedSettings(reduceVisuals: true);
      await tester.pumpWidget(
        createTestApp(
          settingsProvider: reducedSettings,
          child: Scaffold(
            body: Center(
              child: buildTestScanlineProgress(
                progress: 0.75,
                isDark: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });
  });

  group('WS2 2.4 — TabThumbnailCache LRU & incognito isolation', () {
    Uint8List sampleBytes(int seed) => Uint8List.fromList([seed, 1, 2, 3]);

    test('enforces max 8 entries and evicts the least-recently-used entry', () {
      final cache = TabThumbnailCache();
      expect(cache.maxEntries, equals(8));

      for (var i = 1; i <= 8; i++) {
        final stored = cache.put('tab-$i', sampleBytes(i), isIncognito: false);
        expect(stored, isTrue);
      }
      expect(cache.length, equals(8));
      expect(cache.keys, equals([
        'tab-1',
        'tab-2',
        'tab-3',
        'tab-4',
        'tab-5',
        'tab-6',
        'tab-7',
        'tab-8',
      ]));

      // Touch tab-1 via get() so tab-2 becomes the oldest LRU entry.
      expect(cache.get('tab-1'), equals(sampleBytes(1)));

      // peek() must NOT mutate recency order.
      expect(cache.peek('tab-2'), equals(sampleBytes(2)));

      // Inserting a 9th entry evicts tab-2 (the oldest), keeping tab-1.
      expect(cache.put('tab-9', sampleBytes(9), isIncognito: false), isTrue);
      expect(cache.length, equals(8));
      expect(cache.containsKey('tab-2'), isFalse);
      expect(cache.containsKey('tab-1'), isTrue);
      expect(cache.containsKey('tab-9'), isTrue);
    });

    test('refuses to store or return thumbnails for incognito tabs', () {
      final cache = TabThumbnailCache();

      final stored =
          cache.put('incog-1', sampleBytes(42), isIncognito: true);
      expect(stored, isFalse);
      expect(cache.length, equals(0));
      expect(cache.containsKey('incog-1'), isFalse);
      expect(cache.get('incog-1', isIncognito: true), isNull);
      expect(cache.peek('incog-1', isIncognito: true), isNull);

      // Even if a tab ID previously had an entry, marking it incognito wipes it.
      expect(cache.put('tab-x', sampleBytes(7), isIncognito: false), isTrue);
      expect(cache.containsKey('tab-x'), isTrue);
      expect(cache.put('tab-x', sampleBytes(8), isIncognito: true), isFalse);
      expect(cache.containsKey('tab-x'), isFalse);
    });

    test('ignores empty thumbnail buffers', () {
      final cache = TabThumbnailCache();
      expect(cache.put('tab-empty', Uint8List(0), isIncognito: false), isFalse);
      expect(cache.isEmpty, isTrue);
    });
  });
}
