import 'package:dmx/features/browser/models/browser_tab.dart';
import 'package:dmx/features/browser/screens/browser_screen.dart';
import 'package:dmx/features/browser/services/adblock_filter_updater.dart';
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

  Finder urlBarField() => find.descendant(
        of: find.byType(SmartUrlBar),
        matching: find.byType(TextField),
      );

  Future<void> openTabSwitcherAndAddTab(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('browser_tab_counter_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    drain(tester);

    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    drain(tester);
  }

  Future<void> switchTabViaSwitcher(WidgetTester tester, int tabIndex) async {
    await tester.tap(find.byKey(const Key('browser_tab_counter_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    drain(tester);

    final cards = find.byType(Dismissible);
    expect(cards.evaluate().length, greaterThan(tabIndex));
    await tester.tap(cards.at(tabIndex));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    drain(tester);
  }

  group('WS0 D8 — per-tab homeReturnUrl', () {
    test('BrowserTab stores homeReturnUrl independently per tab', () {
      final tabA = BrowserTab(id: 'a', url: 'https://alpha.example.com');
      final tabB = BrowserTab(id: 'b', url: '');

      expect(tabA.homeReturnUrl, isNull);
      expect(tabB.homeReturnUrl, isNull);

      tabA.homeReturnUrl = 'https://alpha.example.com';
      expect(tabA.homeReturnUrl, 'https://alpha.example.com');
      expect(tabB.homeReturnUrl, isNull);
    });

    testWidgets(
        'tab A back-to-home does not leak forward URL into tab B and still restores on tab A',
        (tester) async {
      await pumpBrowser(tester);

      // 1. Navigate tab A to alpha.example.com.
      await tester.enterText(urlBarField(), 'alpha.example.com');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 400));
      drain(tester);
      expect(find.text('https://alpha.example.com'), findsWidgets);

      // 2. Back on tab A sends tab A to Home with a per-tab homeReturnUrl.
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 400));
      drain(tester);

      // 3. Create & switch to tab B (a fresh Home tab).
      await openTabSwitcherAndAddTab(tester);
      expect(find.text('2'), findsWidgets);

      // 4. Forward button on tab B must be disabled and MUST NOT restore tab A's URL.
      final forwardButtonB = tester.widget<IconButton>(
        find.ancestor(
          of: find.byIcon(Icons.arrow_forward_ios),
          matching: find.byType(IconButton),
        ),
      );
      expect(forwardButtonB.onPressed, isNull);

      await tester.tap(find.byIcon(Icons.arrow_forward_ios));
      await tester.pump(const Duration(milliseconds: 300));
      drain(tester);
      expect(find.text('https://alpha.example.com'), findsNothing);

      // 5. Switch back to tab A -> forward must still be enabled and restore tab A's URL.
      await switchTabViaSwitcher(tester, 0);

      final forwardButtonA = tester.widget<IconButton>(
        find.ancestor(
          of: find.byIcon(Icons.arrow_forward_ios),
          matching: find.byType(IconButton),
        ),
      );
      expect(forwardButtonA.onPressed, isNotNull);

      await tester.tap(find.byIcon(Icons.arrow_forward_ios));
      await tester.pump(const Duration(milliseconds: 400));
      drain(tester);
      expect(find.text('https://alpha.example.com'), findsWidgets);
    });
  });

  group('WS0 D10 — no LRU mutation inside build', () {
    testWidgets(
        'build does not mutate LRU order while tab creation and tab switching update it',
        (tester) async {
      final settings = await pumpBrowser(tester);
      final state =
          tester.state(find.byType(BrowserScreen)) as BrowserScreenDebugState;

      // Initial startup tab is tracked in LRU order after restore.
      final initialTabIds = state.debugTabIds;
      expect(initialTabIds, hasLength(1));
      final tabA = initialTabIds[0];
      expect(state.debugLruTabIds, equals([tabA]));

      // Creating tab B updates LRU order with B at index 0.
      await openTabSwitcherAndAddTab(tester);
      final afterBTabIds = state.debugTabIds;
      expect(afterBTabIds, hasLength(2));
      final tabB = afterBTabIds[1];
      expect(state.debugLruTabIds, equals([tabB, tabA]));

      // Creating tab C updates LRU order with C at index 0.
      await openTabSwitcherAndAddTab(tester);
      final afterCTabIds = state.debugTabIds;
      expect(afterCTabIds, hasLength(3));
      final tabC = afterCTabIds[2];
      expect(state.debugLruTabIds, equals([tabC, tabB, tabA]));

      // Switching to tab A updates LRU order with A at index 0.
      await switchTabViaSwitcher(tester, 0);
      expect(state.debugLruTabIds, equals([tabA, tabC, tabB]));

      // Seed a sentinel LRU order where the active tab (tabA) is NOT at index 0.
      // If build() still called _updateLruOrder(), the next rebuild would move
      // tabA back to index 0.
      state.debugReplaceLruTabIds(<String>[tabB, tabC]);
      expect(state.debugLruTabIds, equals([tabB, tabC]));

      // Trigger multiple rebuilds of BrowserScreen via SettingsProvider changes
      // (no tab switch or tab creation).
      await settings.setDesktopMode(true);
      await tester.pump();
      await settings.setDesktopMode(false);
      await tester.pump();
      drain(tester);

      // build() MUST NOT have mutated LRU order.
      expect(state.debugLruTabIds, equals([tabB, tabC]));

      // Switching to tab C MUST invoke _updateLruOrder() and move tabC to index 0.
      await switchTabViaSwitcher(tester, 2);
      expect(state.debugLruTabIds, equals([tabC, tabB]));
    });
  });
}
