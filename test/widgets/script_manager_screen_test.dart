import 'package:code_text_field/code_text_field.dart';
import 'package:dmx/core/services/user_script_manager.dart';
import 'package:dmx/features/browser/screens/script_manager_screen.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_helpers.dart';

UserScript _script({
  String id = 's1',
  String name = 'My Script',
  String urlPattern = '*://*.example.com/*',
  String code = 'console.log(1);',
  bool isCss = false,
  bool enabled = true,
}) {
  return UserScript(
    id: id,
    name: name,
    urlPattern: urlPattern,
    code: code,
    isCss: isCss,
    enabled: enabled,
    permissions: const {ScriptPermission.domRead, ScriptPermission.domWrite},
  );
}

void main() {
  setUp(() {
    setupTestPluginMocks();
    UserScriptManager.resetInstance();
    SharedPreferences.setMockInitialValues({'isDarkMode': true});
  });

  Future<SettingsProvider> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final settings = createMockSettingsProvider();
    await settings.load();

    await tester.pumpWidget(createTestApp(
      child: const ScriptManagerScreen(),
      settingsProvider: settings,
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    return settings;
  }

  testWidgets('shows empty state when no scripts', (tester) async {
    await pumpScreen(tester);

    expect(find.byType(ScriptManagerScreen), findsOneWidget);
    expect(find.text('No scripts yet'), findsOneWidget);
    expect(find.text('New Script'), findsOneWidget);
  });

  testWidgets('renders script card and toggles it', (tester) async {
    await pumpScreen(tester);
    await UserScriptManager.instance.add(_script());
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('My Script'), findsOneWidget);

    await tester.tap(find.byType(Switch).first);
    await tester.pump(const Duration(milliseconds: 100));

    expect(UserScriptManager.instance.scripts.first.enabled, isFalse);
  });

  testWidgets('deleting a script asks for confirmation and supports undo',
      (tester) async {
    await pumpScreen(tester);
    await UserScriptManager.instance.add(_script(name: 'Doomed'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Doomed'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('Are you sure'), findsOneWidget);

    await tester.tap(find.text('CONFIRM'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(UserScriptManager.instance.scripts, isEmpty);

    await tester.tap(find.text('UNDO'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(UserScriptManager.instance.scripts, hasLength(1));
  });

  testWidgets('search filters the script list and clears immediately',
      (tester) async {
    await pumpScreen(tester);
    await UserScriptManager.instance.add(_script(name: 'Alpha', id: 'a'));
    await UserScriptManager.instance
        .add(_script(name: 'Beta', id: 'b', urlPattern: '*://beta.com/*'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Beta'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'alpha');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Beta'), findsNothing);

    await tester.tap(find.byIcon(Icons.clear_rounded));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Beta'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('css script renders palette icon', (tester) async {
    await pumpScreen(tester);
    await UserScriptManager.instance
        .add(_script(name: 'Style', isCss: true, enabled: false));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byIcon(Icons.palette_outlined), findsWidgets);
    expect(find.text('OFF'), findsOneWidget);
  });

  testWidgets(
      'script editor opens without layout exception, parses ==UserScript== metadata, and keeps code on error',
      (tester) async {
    await pumpScreen(tester);

    await tester.tap(find.text('New Script'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Zero IntrinsicWidth layout exception on CodeField!
    expect(tester.takeException(), isNull);

    final codeField = tester.widget<CodeField>(find.byType(CodeField));
    codeField.controller.text = '''
// ==UserScript==
// @name         Auto Meta Script
// @match        *://*.example.org/*
// ==/UserScript==
eval("forbidden()");
''';
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('SAVE'));
    await tester.pump(const Duration(milliseconds: 200));

    // Security error is displayed inline AND dialog stays open preserving code!
    expect(find.byType(CodeField), findsOneWidget);
    expect(find.textContaining('prohibited'), findsOneWidget);
    expect(codeField.controller.text, contains('Auto Meta Script'));

    // Fix code to safe JS and save -> succeeds and closes dialog
    codeField.controller.text = '''
// ==UserScript==
// @name         Auto Meta Script
// @match        *://*.example.org/*
// ==/UserScript==
console.log("safe");
''';
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('SAVE'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(UserScriptManager.instance.scripts, hasLength(1));
    expect(
      UserScriptManager.instance.scripts.first.name,
      equals('Auto Meta Script'),
    );
    expect(
      UserScriptManager.instance.scripts.first.urlPattern,
      equals('*://*.example.org/*'),
    );
  });

  test('validateUrlPattern and parseUserScriptMetadata handle edge cases', () {
    expect(ScriptManagerScreen.validateUrlPattern(''), isNotNull);
    expect(ScriptManagerScreen.validateUrlPattern('has space.com'), isNotNull);
    expect(
      ScriptManagerScreen.validateUrlPattern('javascript:alert(1)'),
      isNotNull,
    );
    expect(
      ScriptManagerScreen.validateUrlPattern('*://*.example.com/*'),
      isNull,
    );

    final unclosed = ScriptManagerScreen.parseUserScriptMetadata(
      '// ==UserScript==\n// @name Broken',
    );
    expect(unclosed.error, isNotNull);
  });
}
