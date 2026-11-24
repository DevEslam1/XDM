import 'dart:typed_data';

import 'package:dmx/features/browser/models/browser_tab.dart';
import 'package:dmx/features/browser/screens/browser_screen.dart';
import 'package:dmx/features/browser/services/adblock_filter_updater.dart';
import 'package:dmx/features/browser/services/tab_thumbnail_cache.dart';
import 'package:dmx/features/browser/widgets/browser_home_page.dart';
import 'package:dmx/features/browser/widgets/smart_url_bar.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_helpers.dart';

void main() {
  void stopAdBlockScheduler() {
    AdBlockFilterUpdater().stopAutoUpdateScheduler();
  }

  void drain(WidgetTester tester) {
    while (tester.takeException() != null) {}
  }

  Future<SettingsProvider> pumpBrowser(
    WidgetTester tester, {
    SettingsProvider? settings,
  }) async {
    tester.view.physicalSize = const Size(1080, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final effective = settings ?? createMockSettingsProvider();
    await effective.load();
    effective.maxTabs = 16;

    await tester.pumpWidget(createTestApp(
      child: const BrowserScreen(),
      settingsProvider: effective,
    ));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    stopAdBlockScheduler();
    drain(tester);
    return effective;
  }

  group('WS3 3.3 — Browser progress & tab-switch performance', () {
    testWidgets(
        'updating activeTab.progressNotifier updates progress bar with 0 outer BrowserScreen rebuilds',
        (tester) async {
      await pumpBrowser(tester);
      final state =
          tester.state(find.byType(BrowserScreen)) as BrowserScreenDebugState;

      // Navigate active tab so it is loading and renders _ScanlineProgress + SmartUrlBar progress.
      final urlField = find.descendant(
        of: find.byType(SmartUrlBar),
        matching: find.byType(TextField),
      );
      await tester.enterText(urlField, 'https://example.com');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 350));
      drain(tester);

      final activeTab = state.debugActiveTab;
      expect(activeTab, isNotNull);
      expect(activeTab!.isLoading, isTrue);

      final buildsBefore = state.debugBuildCount;

      // Simulate 10 WebView progress ticks via progressNotifier (0.10 -> 1.00).
      for (var p = 10; p <= 100; p += 10) {
        activeTab.progress = p / 100.0;
        await tester.pump(const Duration(milliseconds: 16));
      }
      drain(tester);

      final buildsAfter = state.debugBuildCount;
      final outerRebuilds = buildsAfter - buildsBefore;
      // ignore: avoid_print
      print(
          '[WS3 Browser] 10 progress ticks -> outer BrowserScreen rebuilds: $outerRebuilds');

      expect(
        outerRebuilds,
        equals(0),
        reason:
            'Progress updates must drive ValueListenableBuilder / SmartUrlBar without calling outer BrowserScreen setState',
      );
      expect(find.byType(LinearProgressIndicator), findsWidgets);
    });

    testWidgets(
        'switching among 10 tabs completes in < 150ms and does not render inactive tab subtrees',
        (tester) async {
      await pumpBrowser(tester);
      final state =
          tester.state(find.byType(BrowserScreen)) as BrowserScreenDebugState;

      // Create 9 more tabs so we have 10 open tabs total.
      for (var i = 1; i < 10; i++) {
        state.debugOpenTab('about:blank');
      }
      await tester.pump(const Duration(milliseconds: 100));
      drain(tester);

      expect(state.debugTabIds, hasLength(10));

      // Only the single active Home tab should build BrowserHomePage; the 9
      // inactive tabs must remain const SizedBox.shrink() placeholders.
      expect(find.byType(BrowserHomePage), findsOneWidget);

      // Measure switching across all 10 tabs.
      final sw = Stopwatch()..start();
      for (var i = 0; i < 10; i++) {
        state.debugSwitchTab(i);
        await tester.pump();
      }
      sw.stop();
      drain(tester);

      final totalMs = sw.elapsedMilliseconds;
      final avgMs = totalMs / 10.0;
      // ignore: avoid_print
      print(
          '[WS3 Browser] 10-tab switch cycle: ${totalMs}ms total (${avgMs.toStringAsFixed(1)}ms/switch)');

      // After switching, still only 1 active BrowserHomePage is mounted
      // (inactive home tabs never rebuild their subtrees).
      expect(find.byType(BrowserHomePage), findsOneWidget);
      expect(
        avgMs,
        lessThan(150.0),
        reason: 'Tab switch average must stay well under 150ms',
      );
    });
  });

  group('WS3 3.5 — Browser memory hygiene (favicon 64KB cap & thumbnail LRU)', () {
    test('BrowserTabUiState caps faviconBytes at <= 64KB (65536 bytes)', () {
      expect(BrowserTabUiState.maxFaviconBytes, equals(64 * 1024));

      final tab = BrowserTab(id: 'fav-tab', url: 'https://example.com');

      // Exactly 64KB is accepted.
      final validFavicon = Uint8List(64 * 1024);
      tab.faviconBytes = validFavicon;
      expect(tab.faviconBytes, isNotNull);
      expect(tab.faviconBytesSize, equals(64 * 1024));

      // 64KB + 1 byte is rejected/dropped.
      final oversizedFavicon = Uint8List(64 * 1024 + 1);
      tab.faviconBytes = oversizedFavicon;
      expect(tab.faviconBytes, isNull);
      expect(tab.faviconBytesSize, equals(0));
    });

    test('TabThumbnailCache enforces max 8 LRU entries and drops incognito', () {
      final cache = TabThumbnailCache();
      expect(cache.maxEntries, equals(8));

      for (var i = 1; i <= 10; i++) {
        cache.put('t$i', Uint8List.fromList([i, 2, 3]), isIncognito: false);
      }
      expect(cache.length, equals(8));
      expect(cache.containsKey('t1'), isFalse);
      expect(cache.containsKey('t2'), isFalse);
      expect(cache.containsKey('t3'), isTrue);
      expect(cache.containsKey('t10'), isTrue);

      expect(
        cache.put('incog', Uint8List.fromList([9, 9, 9]), isIncognito: true),
        isFalse,
      );
      expect(cache.containsKey('incog'), isFalse);
    });
  });
}
