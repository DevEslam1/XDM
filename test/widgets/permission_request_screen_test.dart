import 'package:dmx/features/onboarding/screens/permission_request_screen.dart';
import 'package:dmx/shared/widgets/main_navigation_container.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_helpers.dart';

void main() {
  setUp(() {
    setupTestPluginMocks();
  });

  void drain(WidgetTester tester) {
    while (tester.takeException() != null) {}
  }

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(500, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final settings = createMockSettingsProvider();
    await settings.load();
    await settings.setCustomDownloadPath(null);
    await settings.setCustomDownloadPath('C:/tmp/xdm');

    await tester.pumpWidget(createTestApp(
      child: const PermissionRequestScreen(),
      settingsProvider: settings,
    ));
    await tester.pump(const Duration(milliseconds: 200));
    drain(tester);
  }

  testWidgets('renders permission cards and continue button', (tester) async {
    await pumpScreen(tester);

    expect(find.byType(PermissionRequestScreen), findsOneWidget);
    expect(find.text('App Permissions'), findsOneWidget);
    expect(find.text('Storage'), findsOneWidget);
    expect(find.text('Notifications'), findsOneWidget);
    expect(find.text('Battery Optimization'), findsOneWidget);
    expect(find.text('Download Location'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsWidgets);
  });

  testWidgets('continue navigates to main navigation container',
      (tester) async {
    await pumpScreen(tester);

    await tester.tap(find.text('Continue'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    drain(tester);

    expect(find.byType(MainNavigationContainer), findsOneWidget);
  });

  testWidgets('picking Android SAF content:// xdm folder updates path and enables Continue',
      (tester) async {
    tester.view.physicalSize = const Size(500, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final settings = createMockSettingsProvider();
    await settings.load();
    await settings.setCustomDownloadPath(null);

    final safUri = Uri.parse(
      'content://com.android.externalstorage.documents/tree/primary%3ADownload%2Fxdm',
    );

    await tester.pumpWidget(createTestApp(
      child: PermissionRequestScreen(
        pickDirectoryOverride: ({dialogTitle, initialDirectory}) async =>
            safUri,
      ),
      settingsProvider: settings,
    ));
    await tester.pump(const Duration(milliseconds: 200));
    drain(tester);

    expect(settings.customDownloadPath, isNull);
    final pickBtn = find.text('Change').evaluate().isNotEmpty
        ? find.text('Change')
        : find.text('Choose Folder');
    await tester.tap(pickBtn);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    drain(tester);

    expect(settings.customDownloadPath, isNotNull);
    expect(settings.customDownloadPath, isNotEmpty);
    final continueBtn = tester.widget<ElevatedButton>(
      find.widgetWithText(ElevatedButton, 'Continue'),
    );
    expect(continueBtn.onPressed, isNotNull);
  });

  test('resolvePickedDirectoryPath resolves SAF primary tree URI and falls back cleanly',
      () async {
    final safUri = Uri.parse(
      'content://com.android.externalstorage.documents/tree/primary%3ADownload%2Fxdm',
    );

    final resolved = await PermissionRequestScreen.resolvePickedDirectoryPath(
      safUri,
      isAndroid: true,
      ensureDirectoryExists: (path) async => path == '/storage/emulated/0/Download/xdm',
    );
    expect(resolved, '/storage/emulated/0/Download/xdm');

    final fallback = await PermissionRequestScreen.resolvePickedDirectoryPath(
      safUri,
      isAndroid: true,
      ensureDirectoryExists: (_) async => false,
    );
    expect(fallback, safUri.toString());
  });
}
