import 'dart:math' as math;

import 'package:dmx/core/app_theme.dart';
import 'package:dmx/core/utils/localization.dart';
import 'package:dmx/features/details/screens/details_screen.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:dmx/features/downloads/provider/download_provider.dart';
import 'package:dmx/features/downloads/widgets/download_card.dart';
import 'package:dmx/features/downloads/widgets/torrent_piece_map_strip.dart';
import 'package:dmx/features/home/screens/home_screen.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:dmx/features/settings/screens/settings_screen.dart';
import 'package:dmx/features/subscription/screens/subscription_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_services.dart';
import '../helpers/test_helpers.dart';

// ── WCAG helpers ────────────────────────────────────────────────────────────

double _channel(double v) =>
    v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();

double _luminance(Color c) =>
    0.2126 * _channel(c.r) + 0.7152 * _channel(c.g) + 0.0722 * _channel(c.b);

double _contrast(Color a, Color b) {
  final la = _luminance(a);
  final lb = _luminance(b);
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

class _ThemeSpec {
  final String name;
  final List<Color> surfaces;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Map<String, Color> accents;
  final Color focusRing;

  const _ThemeSpec({
    required this.name,
    required this.surfaces,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accents,
    required this.focusRing,
  });
}

final List<_ThemeSpec> _themes = [
  _ThemeSpec(
    name: 'Light',
    surfaces: [
      AppTheme.lightBackground,
      AppTheme.lightSurface,
      AppTheme.lightCardBg,
      AppTheme.panelBg(false),
    ],
    textPrimary: AppTheme.lightTextPrimary,
    textSecondary: AppTheme.lightTextSecondary,
    textMuted: AppTheme.lightTextMuted,
    accents: {
      'blue': AppTheme.lightNeonBlue,
      'violet': AppTheme.lightNeonViolet,
      'green': AppTheme.lightNeonGreen,
      'red': AppTheme.lightNeonRed,
      'amber': AppTheme.lightNeonAmber,
      'yellow': AppTheme.lightNeonYellow,
      'cyan': AppTheme.lightNeonCyan,
      'orange': AppTheme.lightNeonOrange,
      'magenta': AppTheme.lightAccentMagenta,
    },
    focusRing: AppTheme.lightFocusRing,
  ),
  _ThemeSpec(
    name: 'Dark',
    surfaces: [
      AppTheme.background,
      AppTheme.surface,
      AppTheme.cardBg,
      AppTheme.panelBg(true),
    ],
    textPrimary: AppTheme.textPrimary,
    textSecondary: AppTheme.textSecondary,
    textMuted: AppTheme.textMuted,
    accents: {
      'blue': AppTheme.neonBlue,
      'violet': AppTheme.neonViolet,
      'green': AppTheme.neonGreen,
      'red': AppTheme.neonRed,
      'amber': AppTheme.neonAmber,
      'yellow': AppTheme.neonYellow,
      'cyan': AppTheme.neonCyan,
      'orange': AppTheme.neonOrange,
      'magenta': AppTheme.accentMagenta,
    },
    focusRing: AppTheme.focusRing,
  ),
  _ThemeSpec(
    name: 'AMOLED',
    surfaces: [
      AppTheme.amoledBackground,
      AppTheme.amoledSurface,
      AppTheme.amoledCardBg,
      AppTheme.panelBg(true, isAmoled: true),
    ],
    textPrimary: AppTheme.textPrimary,
    textSecondary: AppTheme.textSecondary,
    textMuted: AppTheme.textMuted,
    accents: {
      'blue': AppTheme.neonBlue,
      'violet': AppTheme.neonViolet,
      'green': AppTheme.neonGreen,
      'red': AppTheme.neonRed,
      'amber': AppTheme.neonAmber,
      'yellow': AppTheme.neonYellow,
      'cyan': AppTheme.neonCyan,
      'orange': AppTheme.neonOrange,
      'magenta': AppTheme.accentMagenta,
    },
    focusRing: AppTheme.focusRing,
  ),
  const _ThemeSpec(
    name: 'High-Contrast',
    surfaces: [AppTheme.hcBackgroundDark, AppTheme.hcSurfaceDark],
    textPrimary: AppTheme.hcTextDark,
    textSecondary: AppTheme.hcTextDark,
    textMuted: AppTheme.hcTextDark,
    accents: {
      'blue': AppTheme.neonBlue,
      'violet': AppTheme.neonViolet,
      'green': AppTheme.neonGreen,
      'red': AppTheme.neonRed,
      'amber': AppTheme.neonAmber,
      'yellow': AppTheme.neonYellow,
      'cyan': AppTheme.neonCyan,
      'orange': AppTheme.neonOrange,
      'magenta': AppTheme.accentMagenta,
    },
    focusRing: AppTheme.focusRing,
  ),
];

Set<String> _placeholders(String s) =>
    RegExp(r'\{[a-zA-Z0-9_]+\}').allMatches(s).map((m) => m.group(0)!).toSet();

// ── Screen pump helpers ─────────────────────────────────────────────────────

Future<DownloadProvider> _seededProvider() async {
  final provider = createMockDownloadProvider();
  await provider.addTask(createTestTask(
    id: 'ws5-active',
    fileName: 'ubuntu-24.04-desktop-amd64.iso',
    status: DownloadStatus.downloading,
    progress: 0.42,
    category: 'Archive',
  ));
  await provider.addTask(createTestTask(
    id: 'ws5-done',
    fileName: 'lecture.mp4',
    status: DownloadStatus.completed,
    progress: 1.0,
    category: 'Video',
  ));
  return provider;
}

Future<List<FlutterErrorDetails>> _pumpScreen(
  WidgetTester tester, {
  required Widget screen,
  required DownloadProvider provider,
  required Size size,
  required String lang,
  bool isDark = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  setupTestPluginMocks();
  SharedPreferences.setMockInitialValues({
    'isDarkMode': isDark,
    'classicUi': false,
    'reduceVisuals': false,
    'languageCode': lang,
  });
  final settings = SettingsProvider.instance;
  await settings.load();
  await settings.setLanguageCode(lang);

  final errors = <FlutterErrorDetails>[];
  final prev = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider.value(value: FakeDatabaseService()),
          ChangeNotifierProvider<DownloadProvider>.value(value: provider),
          ChangeNotifierProvider<SettingsProvider>.value(value: settings),
        ],
        child: MaterialApp(
          theme: isDark ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => Directionality(
            textDirection: lang == 'ar' ? TextDirection.rtl : TextDirection.ltr,
            child: child ?? const SizedBox.shrink(),
          ),
          home: screen,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
  } finally {
    FlutterError.onError = prev;
  }
  return errors
      .where((e) =>
          e.exceptionAsString().contains('overflowed') ||
          e.exceptionAsString().contains('RenderFlex'))
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ── 5.1 Contrast ──────────────────────────────────────────────────────────
  group('WS5.1 WCAG AA contrast matrix (4 themes)', () {
    for (final t in _themes) {
      test('${t.name}: text / muted / secondary >= 4.5:1 on every surface', () {
        for (final s in t.surfaces) {
          for (final entry in {
            'primary': t.textPrimary,
            'secondary': t.textSecondary,
            'muted': t.textMuted,
          }.entries) {
            final ratio = _contrast(entry.value, s);
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason:
                  '${t.name} ${entry.key} on $s = ${ratio.toStringAsFixed(2)}:1',
            );
          }
        }
      });

      test('${t.name}: accents >= 4.5:1 text and focus ring >= 3.0:1', () {
        for (final s in t.surfaces) {
          for (final entry in t.accents.entries) {
            final ratio = _contrast(entry.value, s);
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason:
                  '${t.name} accent ${entry.key} on $s = ${ratio.toStringAsFixed(2)}:1',
            );
          }
          expect(_contrast(t.focusRing, s), greaterThanOrEqualTo(3.0));
        }
      });
    }

    test('semantic error / success pairings stay >= 4.5:1', () {
      expect(
        _contrast(AppTheme.errorOnLight, AppTheme.errorBgOnLight),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(AppTheme.successOnLight, AppTheme.successBgOnLight),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(AppTheme.errorOnDark, AppTheme.surface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(AppTheme.successOnDark, AppTheme.surface),
        greaterThanOrEqualTo(4.5),
      );
    });
  });

  // ── 5.4 i18n parity ───────────────────────────────────────────────────────
  group('WS5.4 L10n parity', () {
    final all = L10n.allTranslationsForTesting;

    test('en and ar have identical key sets', () {
      final en = all['en']!.keys.toSet();
      final ar = all['ar']!.keys.toSet();
      expect(en.difference(ar), isEmpty, reason: 'missing in ar');
      expect(ar.difference(en), isEmpty, reason: 'missing in en');
    });

    test('ar placeholders match en placeholders for every key', () {
      for (final key in all['en']!.keys) {
        expect(
          _placeholders(all['ar']![key]!),
          _placeholders(all['en']![key]!),
          reason: 'placeholder mismatch for "$key"',
        );
      }
    });

    test('no half-translated locales are shipped', () {
      final en = all['en']!;
      expect(L10n.supportedLanguageCodes, containsAll(['en', 'ar']));
      for (final code in L10n.supportedLanguageCodes) {
        final table = all[code]!;
        expect(table.keys.toSet(), en.keys.toSet(),
            reason: '$code must have 100% key parity with en');
        if (code == 'en') continue;
        final identical = en.keys.where((k) => table[k] == en[k]).length;
        expect(
          identical / en.length,
          lessThan(0.25),
          reason: '$code is mostly untranslated ($identical identical to en)',
        );
        expect(table.values.where((v) => v.trim().isEmpty), isEmpty);
      }
    });
  });

  // ── 5.2 / 5.3 Semantics & tap targets ─────────────────────────────────────
  group('WS5.2/5.3 Semantics & tap targets', () {
    testWidgets('Home meets 48x48 tap targets and labeled tap targets',
        (tester) async {
      final handle = tester.ensureSemantics();
      final provider = await _seededProvider();
      addTearDown(provider.dispose);
      await _pumpScreen(
        tester,
        screen: const HomeScreen(),
        provider: provider,
        size: const Size(360, 800),
        lang: 'en',
      );
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });

    testWidgets('Details meets 48x48 tap targets and labeled tap targets',
        (tester) async {
      final handle = tester.ensureSemantics();
      final provider = await _seededProvider();
      addTearDown(provider.dispose);
      await _pumpScreen(
        tester,
        screen: const DetailsScreen(taskId: 'ws5-active'),
        provider: provider,
        size: const Size(360, 800),
        lang: 'en',
      );
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });

    testWidgets(
        'DownloadCard exposes rounded (5%) progress, not per-tick noise',
        (tester) async {
      final handle = tester.ensureSemantics();
      final a = createTestTask(
        id: 'sem-a',
        status: DownloadStatus.downloading,
        progress: 0.42,
      );
      final b = a.copyWith(downloadedBytes: (a.fileSize * 0.41).round());

      Future<String> labelFor(DownloadTask task) async {
        await tester.pumpWidget(createTestApp(child: DownloadCard(task: task)));
        await tester.pump(const Duration(milliseconds: 300));
        final node = tester.getSemantics(find.byType(DownloadCard).first);
        return node.label;
      }

      final la = await labelFor(a);
      final lb = await labelFor(b);
      final percent = RegExp(r'(\d+)% downloaded').firstMatch(la);
      expect(percent, isNotNull, reason: la);
      expect(int.parse(percent!.group(1)!) % 5, 0, reason: la);
      expect(lb, la);
      handle.dispose();
    });

    testWidgets('Status chip exposes status state via Semantics',
        (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(createTestApp(
        child: DownloadCard(
          task: createTestTask(
            id: 'sem-chip',
            status: DownloadStatus.paused,
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.bySemanticsLabel(RegExp('Status: ')), findsWidgets);
      handle.dispose();
    });

    testWidgets('decorative TorrentPieceMapStrip is excluded from semantics',
        (tester) async {
      await tester.pumpWidget(createTestApp(
        child: DownloadCard(
          task: createTestTask(
            id: 'sem-torrent',
            isTorrent: true,
            status: DownloadStatus.downloading,
            category: 'Torrent',
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 300));
      final strips = find.byType(TorrentPieceMapStrip);
      if (strips.evaluate().isNotEmpty) {
        expect(
          find.descendant(
            of: strips.first,
            matching: find.byType(ExcludeSemantics),
          ),
          findsWidgets,
        );
      }
    });
  });

  // ── 5.5 / 5.6 Multi-width + RTL render parity ─────────────────────────────
  group('WS5.6 Multi-width en/ar render parity', () {
    const sizes = <String, Size>{
      'phone-360': Size(360, 800),
      'tablet-800': Size(800, 1280),
      'desktop-1280': Size(1280, 800),
    };

    for (final entry in sizes.entries) {
      for (final lang in const ['en', 'ar']) {
        testWidgets(
          'Home, Details, Settings, Subscription: no overflow (${entry.key}, $lang)',
          (tester) async {
            final provider = await _seededProvider();
            addTearDown(provider.dispose);

            final screens = <String, Widget>{
              'Home': const HomeScreen(),
              'Details': const DetailsScreen(taskId: 'ws5-active'),
              'Settings': const SettingsScreen(),
              'Subscription': const SubscriptionScreen(),
            };
            for (final screen in screens.entries) {
              final errors = await _pumpScreen(
                tester,
                screen: screen.value,
                provider: provider,
                size: entry.value,
                lang: lang,
              );
              expect(
                errors,
                isEmpty,
                reason:
                    '${screen.key} overflow @${entry.key}/$lang: ${errors.map((e) => e.exceptionAsString()).join('\n')}',
              );
            }
          },
        );
      }
    }
  });
}
