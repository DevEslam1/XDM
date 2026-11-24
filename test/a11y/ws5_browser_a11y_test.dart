import 'package:dmx/core/app_theme.dart';
import 'package:dmx/features/add_download/widgets/add_download_dialog.dart';
import 'package:dmx/features/browser/screens/browser_screen.dart';
import 'package:dmx/features/browser/widgets/browser_download_sheet.dart';
import 'package:dmx/features/browser/widgets/smart_url_bar.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_helpers.dart';

void main() {
  Future<SettingsProvider> initSettings({bool isDark = true}) async {
    final settings = createMockSettingsProvider();
    await settings.load();
    await settings.setReduceVisuals(true);
    return settings;
  }

  group('WS5 5.5 & 5.6 — LTR (en) & RTL (ar) at 360dp phone & 800dp tablet', () {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final size in const [Size(360, 780), Size(800, 1024)]) {
        testWidgets(
            'AddDownloadDialog renders cleanly in ${locale.languageCode} at ${size.width.toInt()}dp with zero overflow',
            (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final settings = await initSettings();
          await tester.pumpWidget(createTestApp(
            settingsProvider: settings,
            locale: locale,
            child: Directionality(
              textDirection: locale.languageCode == 'ar'
                  ? TextDirection.rtl
                  : TextDirection.ltr,
              child: const AddDownloadDialog(),
            ),
          ));
          await tester.pump(const Duration(milliseconds: 300));

          expect(tester.takeException(), isNull);
          expect(find.byType(AddDownloadDialog), findsOneWidget);
        });

        testWidgets(
            'BrowserDownloadSheet renders cleanly in ${locale.languageCode} at ${size.width.toInt()}dp with zero overflow',
            (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final settings = await initSettings();
          await tester.pumpWidget(createTestApp(
            settingsProvider: settings,
            locale: locale,
            child: Directionality(
              textDirection: locale.languageCode == 'ar'
                  ? TextDirection.rtl
                  : TextDirection.ltr,
              child: const BrowserDownloadSheet(
                url: 'https://cdn.example.com/release.apk',
                suggestedName: 'release.apk',
                type: 'file',
              ),
            ),
          ));
          await tester.pump(const Duration(milliseconds: 300));

          expect(tester.takeException(), isNull);
          expect(find.byType(BrowserDownloadSheet), findsOneWidget);
        });

        testWidgets(
            'SmartUrlBar renders cleanly in ${locale.languageCode} at ${size.width.toInt()}dp with >= 48px height',
            (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final settings = await initSettings();
          final urlC = TextEditingController(text: 'https://example.com');
          final focus = FocusNode();
          addTearDown(() {
            urlC.dispose();
            focus.dispose();
          });

          await tester.pumpWidget(createTestApp(
            settingsProvider: settings,
            locale: locale,
            child: Directionality(
              textDirection: locale.languageCode == 'ar'
                  ? TextDirection.rtl
                  : TextDirection.ltr,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SmartUrlBar(
                  controller: urlC,
                  focusNode: focus,
                  isDark: true,
                  isHttps: true,
                  onNavigate: (_) {},
                  onReload: () {},
                  onShieldPressed: () {},
                ),
              ),
            ),
          ));
          await tester.pump(const Duration(milliseconds: 200));

          expect(tester.takeException(), isNull);
          final barRect = tester.getRect(find.byType(SmartUrlBar));
          expect(barRect.height, greaterThanOrEqualTo(48.0));
        });
      }
    }
  });

  group('WS5 5.2 & 5.3 — Tap targets >= 48x48 & TalkBack/VoiceOver semantics', () {
    testWidgets(
        'BrowserDownloadSheet passes labeledTapTargetGuideline and 48x48 tap targets',
        (tester) async {
      tester.view.physicalSize = const Size(400, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final handle = tester.ensureSemantics();
      try {
        final settings = await initSettings();
        await tester.pumpWidget(createTestApp(
          settingsProvider: settings,
          child: const BrowserDownloadSheet(
            url: 'https://cdn.example.com/archive.zip',
            suggestedName: 'archive.zip',
            type: 'file',
          ),
        ));
        await tester.pump(const Duration(milliseconds: 300));

        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      } finally {
        handle.dispose();
      }
    });

    testWidgets(
        'SmartUrlBar interactive actions meet >= 48x48 and labeledTapTargetGuideline',
        (tester) async {
      tester.view.physicalSize = const Size(400, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final handle = tester.ensureSemantics();
      try {
        final settings = await initSettings();
        final urlC = TextEditingController(text: 'https://example.com');
        final focus = FocusNode();
        addTearDown(() {
          urlC.dispose();
          focus.dispose();
        });

        await tester.pumpWidget(createTestApp(
          settingsProvider: settings,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: SmartUrlBar(
              controller: urlC,
              focusNode: focus,
              isDark: true,
              isHttps: true,
              onNavigate: (_) {},
              onReload: () {},
              onShieldPressed: () {},
            ),
          ),
        ));
        await tester.pump(const Duration(milliseconds: 200));

        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      } finally {
        handle.dispose();
      }
    });

    testWidgets(
        '_ScanlineProgress exposes rounded percentage semantics and _RadarSweep excludes decorative painter noise',
        (tester) async {
      final handle = tester.ensureSemantics();
      try {
        final settings = await initSettings();
        await tester.pumpWidget(createTestApp(
          settingsProvider: settings,
          child: Column(
            children: [
              buildTestScanlineProgress(progress: 0.64, isDark: true),
              buildTestRadarSweep(color: AppTheme.neonBlue, active: true),
            ],
          ),
        ));
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.bySemanticsLabel('Page loading 64%'), findsOneWidget);
        expect(find.byType(ExcludeSemantics), findsWidgets);
      } finally {
        handle.dispose();
      }
    });
  });
}
