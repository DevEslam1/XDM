import 'dart:io';

import 'package:dmx/core/app_theme.dart';
import 'package:dmx/features/details/screens/details_screen.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:dmx/features/downloads/provider/download_provider.dart';
import 'package:dmx/features/home/screens/home_screen.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:dmx/features/settings/screens/settings_screen.dart';
import 'package:dmx/features/subscription/screens/subscription_screen.dart';
import 'package:dmx/shared/design/dmx_semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_services.dart';
import '../helpers/test_helpers.dart';

/// Files that are allowed to define raw `Color(0x...)` or `Colors.<named>` tokens.
bool _isThemeOrTokenFile(String relativePath) {
  final normalized = relativePath.replaceAll('\\', '/');
  return normalized.contains('lib/core/app_theme.dart') ||
      normalized.startsWith('lib/core/theme/') ||
      normalized.endsWith('dmx_tokens.dart') ||
      normalized.endsWith('dmx_semantics.dart') ||
      normalized.endsWith('dmx_app_icon.dart');
}

List<File> _allLibDartFiles() {
  final libDir = Directory('lib');
  if (!libDir.existsSync()) return const [];
  return libDir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .where((f) => !f.path.endsWith('.g.dart'))
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WS1 Visual Truth — Static Audits', () {
    test(
      'no hardcoded Color(0x...) or Colors.<named> (except Colors.transparent) outside theme/token files',
      () {
        final colorPattern =
            RegExp(r'\bColor\(0x|\bColors\.(?!transparent\b)[a-zA-Z]+');
        final violations = <String>[];

        for (final file in _allLibDartFiles()) {
          final relPath = file.path.replaceAll('\\', '/');
          if (_isThemeOrTokenFile(relPath)) continue;

          final lines = file.readAsLinesSync();
          for (var i = 0; i < lines.length; i++) {
            final line = lines[i];
            final trimmed = line.trimLeft();
            if (trimmed.startsWith('//') || trimmed.startsWith('///')) {
              continue;
            }
            // Strip trailing line comments before matching.
            final codeOnly = line.split('//').first;
            if (colorPattern.hasMatch(codeOnly)) {
              violations.add('$relPath:${i + 1}: ${trimmed.trim()}');
            }
          }
        }

        expect(
          violations,
          isEmpty,
          reason:
              'Found ${violations.length} hardcoded color violation(s):\n${violations.take(40).join('\n')}',
        );
      },
    );

    test('no rendered fontSize below 11 logical px anywhere in lib/', () {
      final fontSizePattern = RegExp(r'fontSize:\s*([0-9]+(?:\.[0-9]+)?)');
      final violations = <String>[];

      for (final file in _allLibDartFiles()) {
        final relPath = file.path.replaceAll('\\', '/');
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i];
          final trimmed = line.trimLeft();
          if (trimmed.startsWith('//') || trimmed.startsWith('///')) {
            continue;
          }
          final codeOnly = line.split('//').first;
          for (final match in fontSizePattern.allMatches(codeOnly)) {
            final value = double.tryParse(match.group(1) ?? '');
            if (value != null && value < 11.0) {
              violations.add('$relPath:${i + 1}: ${trimmed.trim()}');
            }
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Found ${violations.length} fontSize < 11 violation(s):\n${violations.take(40).join('\n')}',
      );
    });
  });

  group('WS1 Visual Truth — DmxSemantics Unit Tests', () {
    testWidgets('statusColor resolves every DownloadStatus and seeding cleanly',
        (tester) async {
      late BuildContext darkCtx;
      late BuildContext lightCtx;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: Builder(builder: (ctx) {
            lightCtx = ctx;
            return Theme(
              data: ThemeData.dark(),
              child: Builder(builder: (dCtx) {
                darkCtx = dCtx;
                return const SizedBox.shrink();
              }),
            );
          }),
        ),
      );

      // Dark mode status semantics
      expect(
        DmxSemantics.statusColor(DownloadStatus.queued, darkCtx),
        AppTheme.neonViolet,
      );
      expect(
        DmxSemantics.statusColor(DownloadStatus.downloading, darkCtx),
        AppTheme.neonBlue,
      );
      expect(
        DmxSemantics.statusColor(DownloadStatus.merging, darkCtx),
        AppTheme.neonAmber,
      );
      expect(
        DmxSemantics.statusColor(DownloadStatus.paused, darkCtx),
        AppTheme.neonAmber,
      );
      expect(
        DmxSemantics.statusColor(DownloadStatus.paused, darkCtx),
        isNot(AppTheme.neonRed),
      );
      expect(
        DmxSemantics.statusColor(DownloadStatus.completed, darkCtx),
        AppTheme.neonGreen,
      );
      expect(
        DmxSemantics.statusColor(DownloadStatus.failed, darkCtx),
        AppTheme.neonRed,
      );
      expect(
        DmxSemantics.statusColor(
          DownloadStatus.completed,
          darkCtx,
          isSeeding: true,
        ),
        AppTheme.neonViolet,
      );

      // Light mode status semantics
      expect(
        DmxSemantics.statusColor(DownloadStatus.paused, lightCtx),
        AppTheme.lightNeonAmber,
      );
      expect(
        DmxSemantics.statusColor(DownloadStatus.downloading, lightCtx),
        AppTheme.lightNeonBlue,
      );
      expect(
        DmxSemantics.statusFilterColor('Paused', darkCtx),
        AppTheme.neonAmber,
      );
    });

    testWidgets('categoryColor resolves all categories including APK magenta',
        (tester) async {
      late BuildContext darkCtx;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(builder: (ctx) {
            darkCtx = ctx;
            return const SizedBox.shrink();
          }),
        ),
      );

      expect(
        DmxSemantics.categoryColor('Video', darkCtx),
        AppTheme.neonBlue,
      );
      expect(
        DmxSemantics.categoryColor('Audio', darkCtx),
        AppTheme.neonViolet,
      );
      expect(
        DmxSemantics.categoryColor('Document', darkCtx),
        AppTheme.neonGreen,
      );
      expect(
        DmxSemantics.categoryColor('Archive', darkCtx),
        AppTheme.neonAmber,
      );
      expect(
        DmxSemantics.categoryColor('APK', darkCtx),
        const Color(0xFFF15BB5),
      );
      expect(
        DmxSemantics.categoryColor('Other', darkCtx),
        AppTheme.textSecondaryOf(true),
      );
    });
  });

  group('WS1 Visual Truth — Theme & TextScale Render Matrix', () {
    final themeMatrix = <({
      String name,
      bool isDark,
      bool isAmoled,
      bool highContrast,
    })>[
      (name: 'Light', isDark: false, isAmoled: false, highContrast: false),
      (name: 'Dark', isDark: true, isAmoled: false, highContrast: false),
      (name: 'AMOLED', isDark: true, isAmoled: true, highContrast: false),
      (name: 'High-Contrast', isDark: true, isAmoled: false, highContrast: true),
    ];

    Future<DownloadProvider> buildSeededProvider() async {
      final provider = createMockDownloadProvider();
      await provider.addTask(createTestTask(
        id: 'ws1-active',
        fileName: 'ubuntu-24.04-desktop-amd64.iso',
        status: DownloadStatus.downloading,
        progress: 0.42,
        category: 'Archive',
      ));
      await provider.addTask(createTestTask(
        id: 'ws1-done',
        fileName: 'lecture.mp4',
        status: DownloadStatus.completed,
        progress: 1.0,
        category: 'Video',
      ));
      return provider;
    }

    Future<void> pumpMatrixScreen(
      WidgetTester tester, {
      required Widget screen,
      required DownloadProvider provider,
      required bool isDark,
      required bool isAmoled,
      required bool highContrast,
      required double textScale,
    }) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      setupTestPluginMocks();
      SharedPreferences.setMockInitialValues({
        'isDarkMode': isDark,
        'isAmoledMode': isAmoled,
        'classicUi': false,
        'reduceVisuals': false,
      });
      final settings = SettingsProvider.instance;
      await settings.load();

      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
      };

      try {
        final db = FakeDatabaseService();
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              Provider.value(value: db),
              ChangeNotifierProvider<DownloadProvider>.value(value: provider),
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ],
            child: MaterialApp(
              theme: isDark ? ThemeData.dark() : ThemeData.light(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(textScale),
                  highContrast: highContrast,
                ),
                child: child ?? const SizedBox.shrink(),
              ),
              home: screen,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
      } finally {
        FlutterError.onError = prevOnError;
      }

      final overflowOrFatal = errors
          .where((e) =>
              e.exceptionAsString().contains('overflowed') ||
              e.exceptionAsString().contains('RenderFlex'))
          .toList();
      expect(
        overflowOrFatal,
        isEmpty,
        reason:
            'RenderFlex overflow detected at scale=$textScale: ${overflowOrFatal.map((e) => e.exceptionAsString()).join('\n')}',
      );
    }

    for (final entry in themeMatrix) {
      for (final scale in [1.0, 2.0]) {
        testWidgets(
          'Home, Details, Settings, Subscription render cleanly (${entry.name}, scale=$scale)',
          (tester) async {
            final provider = await buildSeededProvider();
            addTearDown(provider.dispose);

            await pumpMatrixScreen(
              tester,
              screen: const HomeScreen(),
              provider: provider,
              isDark: entry.isDark,
              isAmoled: entry.isAmoled,
              highContrast: entry.highContrast,
              textScale: scale,
            );

            await pumpMatrixScreen(
              tester,
              screen: const DetailsScreen(taskId: 'ws1-active'),
              provider: provider,
              isDark: entry.isDark,
              isAmoled: entry.isAmoled,
              highContrast: entry.highContrast,
              textScale: scale,
            );

            await pumpMatrixScreen(
              tester,
              screen: const SettingsScreen(),
              provider: provider,
              isDark: entry.isDark,
              isAmoled: entry.isAmoled,
              highContrast: entry.highContrast,
              textScale: scale,
            );

            await pumpMatrixScreen(
              tester,
              screen: const SubscriptionScreen(),
              provider: provider,
              isDark: entry.isDark,
              isAmoled: entry.isAmoled,
              highContrast: entry.highContrast,
              textScale: scale,
            );
          },
        );
      }
    }
  });
}
