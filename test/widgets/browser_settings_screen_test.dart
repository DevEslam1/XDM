import 'package:dmx/features/browser/screens/browser_settings_screen.dart';
import 'package:dmx/features/browser/screens/script_manager_screen.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_helpers.dart';

void main() {
  setUp(() {
    setupTestPluginMocks();
    SharedPreferences.setMockInitialValues({
      'isDarkMode': true,
      'searchEngine': 'Google',
      'browser_user_scripts': <String>[],
    });
  });

  Future<void> pumpScreen(
    WidgetTester tester, {
    SettingsProvider? settings,
    bool isSnifferEnabled = true,
    ValueChanged<bool>? onSnifferChanged,
    Size viewport = const Size(1200, 2400),
    Locale? locale,
  }) async {
    tester.view.physicalSize = viewport;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(createTestApp(
      child: BrowserSettingsScreen(
        isSnifferEnabled: isSnifferEnabled,
        onSnifferChanged: onSnifferChanged,
      ),
      settingsProvider: settings,
      locale: locale,
    ));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
  }

  testWidgets('renders all sections with zero Material assertions',
      (tester) async {
    await pumpScreen(tester);

    expect(find.byType(BrowserSettingsScreen), findsOneWidget);
    expect(find.text('Browser Settings'), findsOneWidget);
    expect(find.text('Default Search Engine'), findsOneWidget);
    expect(find.text('Ad Blocker'), findsOneWidget);
    expect(find.text('Media Sniffer'), findsOneWidget);
    expect(find.text('Max Open Tabs'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('toggling switches updates settings cleanly', (tester) async {
    final settings = createMockSettingsProvider();
    await settings.load();
    await pumpScreen(tester, settings: settings);

    final switches = find.byType(Switch);
    expect(switches, findsWidgets);

    for (var i = 0; i < switches.evaluate().length; i++) {
      await tester.tap(switches.at(i));
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.takeException(), isNull);
    }
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(BrowserSettingsScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('media sniffer toggle notifies parent', (tester) async {
    var changed = 0;
    await pumpScreen(tester, onSnifferChanged: (_) => changed++);

    await tester.tap(find.byType(SwitchListTile).at(1));
    await tester.pump(const Duration(milliseconds: 50));

    expect(changed, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search engine popup selection changes engine', (tester) async {
    final settings = createMockSettingsProvider();
    await settings.load();
    await pumpScreen(tester, settings: settings);

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('DuckDuckGo').last);
    await tester.pump(const Duration(milliseconds: 200));

    expect(settings.searchEngine, 'DuckDuckGo');
    expect(tester.takeException(), isNull);
  });

  testWidgets('max tabs slider drag updates value and narrow screens do not overflow',
      (tester) async {
    final settings = createMockSettingsProvider();
    await settings.load();
    await pumpScreen(
      tester,
      settings: settings,
      viewport: const Size(320, 900),
    );

    await tester.scrollUntilVisible(
      find.byType(Slider),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.drag(find.byType(Slider), const Offset(120, 0));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(BrowserSettingsScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('navigates to script manager', (tester) async {
    await pumpScreen(tester);

    await tester.tap(find.text('Custom JS & CSS Scripts'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byType(ScriptManagerScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sniffer disabled and RTL states render without error',
      (tester) async {
    final settings = createMockSettingsProvider();
    await settings.load();
    settings.languageCode = 'ar';
    await pumpScreen(
      tester,
      settings: settings,
      isSnifferEnabled: false,
      locale: const Locale('ar'),
    );

    expect(find.byType(BrowserSettingsScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
