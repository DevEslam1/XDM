import 'dart:io';

import 'package:dmx/core/app_theme.dart';
import 'package:dmx/core/services/performance_monitor.dart';
import 'package:dmx/features/details/widgets/details_hero_card.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:dmx/features/downloads/widgets/download_completion_sweep.dart';
import 'package:dmx/features/downloads/widgets/torrent_piece_map_strip.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:dmx/shared/design/dmx_motion.dart';
import 'package:dmx/shared/widgets/main_navigation_container.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_helpers.dart';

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

  setUp(() async {
    setupTestPluginMocks();
    SharedPreferences.setMockInitialValues({
      'isDarkMode': true,
      'reduceVisuals': false,
      'vibration': false,
    });
    await SettingsProvider.instance.load();
    await SettingsProvider.instance.setReduceVisuals(false);
  });

  group('WS2 Motion Language — Tokens & Reduce-Motion', () {
    test('DmxMotion defines canonical durations, curves, and capped stagger',
        () {
      expect(DmxMotion.instant, const Duration(milliseconds: 90));
      expect(DmxMotion.fast, const Duration(milliseconds: 140));
      expect(DmxMotion.base, const Duration(milliseconds: 220));
      expect(DmxMotion.slow, const Duration(milliseconds: 340));
      expect(DmxMotion.reveal, const Duration(milliseconds: 480));
      expect(DmxMotion.staggerInterval, const Duration(milliseconds: 60));
      expect(DmxMotion.staggerMaxSteps, 6);
      expect(DmxMotion.staggerDelay(0), Duration.zero);
      expect(DmxMotion.staggerDelay(3), const Duration(milliseconds: 180));
      expect(DmxMotion.staggerDelay(20), const Duration(milliseconds: 360));
      expect(DmxMotion.standard, const Cubic(0.2, 0.0, 0.0, 1.0));
      expect(DmxMotion.decelerate, const Cubic(0.0, 0.0, 0.0, 1.0));
      expect(DmxMotion.spring, isNot(Curves.elasticOut));
    });

    testWidgets(
      'DmxMotion.shouldReduceMotion honors MediaQuery, reduceVisuals, and PerformanceMonitor',
      (tester) async {
        late BuildContext normalCtx;
        await tester.pumpWidget(
          createTestApp(
            child: Builder(builder: (ctx) {
              normalCtx = ctx;
              return const SizedBox.shrink();
            }),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        expect(DmxMotion.shouldReduceMotion(normalCtx), isFalse);
        expect(
          DmxMotion.effectiveDuration(normalCtx, DmxMotion.base),
          DmxMotion.base,
        );

        // 1. SettingsProvider.reduceVisuals
        await SettingsProvider.instance.setReduceVisuals(true);
        expect(DmxMotion.shouldReduceMotion(normalCtx), isTrue);
        expect(
          DmxMotion.effectiveDuration(normalCtx, DmxMotion.base),
          Duration.zero,
        );
        await SettingsProvider.instance.setReduceVisuals(false);
        expect(PerformanceMonitor.shouldReduceMotion, isFalse);

        // 2. OS disableAnimations
        late BuildContext disabledAnimCtx;
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Builder(builder: (ctx) {
              disabledAnimCtx = ctx;
              return const SizedBox.shrink();
            }),
          ),
        );
        expect(DmxMotion.shouldReduceMotion(disabledAnimCtx), isTrue);
        expect(
          DmxMotion.effectiveDuration(disabledAnimCtx, DmxMotion.base),
          Duration.zero,
        );
      },
    );

    test('zero AmbientProgress references remain in lib/', () {
      final violations = <String>[];
      for (final file in _allLibDartFiles()) {
        final content = file.readAsStringSync();
        if (content.contains('AmbientProgress')) {
          violations.add(file.path.replaceAll('\\', '/'));
        }
      }
      expect(violations, isEmpty,
          reason: 'AmbientProgress still referenced in: $violations');
    });

    test('zero Curves.elasticOut usages in lib/ outside themed_snackbar.dart',
        () {
      final violations = <String>[];
      for (final file in _allLibDartFiles()) {
        final relPath = file.path.replaceAll('\\', '/');
        if (relPath.endsWith('themed_snackbar.dart')) continue;
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final codeOnly = lines[i].split('//').first;
          if (codeOnly.contains('elasticOut')) {
            violations.add('$relPath:${i + 1}: ${lines[i].trim()}');
          }
        }
      }
      expect(violations, isEmpty,
          reason: 'Curves.elasticOut found on functional UI: $violations');
    });
  });

  group('WS2 Motion Language — Signature Moments', () {
    testWidgets(
      'TorrentPieceMapStrip normalizes 64–256 cells, wraps in RepaintBoundary + ExcludeSemantics, and repaints via ValueListenable',
      (tester) async {
        expect(
          TorrentPieceMapStrip.normalizeCells(const [], fallbackProgress: 0.5)
              .length,
          64,
        );
        expect(
          TorrentPieceMapStrip.normalizeCells(List.filled(512, 1.0)).length,
          256,
        );
        expect(
          TorrentPieceMapStrip.normalizeCells(List.filled(128, 0.5)).length,
          128,
        );

        final notifier = ValueNotifier<List<double>>(List.filled(64, 0.5));
        addTearDown(notifier.dispose);
        final painterA = TorrentPieceMapPainter(
          cells: notifier,
          color: AppTheme.neonBlue,
          isDark: true,
        );
        final painterSame = TorrentPieceMapPainter(
          cells: notifier,
          color: AppTheme.neonBlue,
          isDark: true,
        );
        final painterDiffColor = TorrentPieceMapPainter(
          cells: notifier,
          color: AppTheme.neonGreen,
          isDark: true,
        );
        expect(painterA.shouldRepaint(painterSame), isFalse);
        expect(painterA.shouldRepaint(painterDiffColor), isTrue);

        await tester.pumpWidget(
          createTestApp(
            child: const TorrentPieceMapStrip(
              chunks: [1.0, 0.5, 0.0, 1.0],
              fallbackProgress: 0.5,
              color: AppTheme.neonBlue,
              isDark: true,
            ),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump();

        expect(find.byType(TorrentPieceMapStrip), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(TorrentPieceMapStrip),
            matching: find.byType(ExcludeSemantics),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(TorrentPieceMapStrip),
            matching: find.byType(RepaintBoundary),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'DetailsHeroCard animates progress ring with 400ms decelerate tween, tabular speed crossfade, and instant reduce-motion',
      (tester) async {
        final pulse = AnimationController(
          vsync: const TestVSync(),
          duration: const Duration(milliseconds: 1200),
        );
        addTearDown(pulse.dispose);

        final task = createTestTask(
          id: 'hero-1',
          fileName: 'debian.iso',
          status: DownloadStatus.downloading,
          progress: 0.45,
          speed: 2048000,
        );

        await tester.pumpWidget(
          createTestApp(
            child: DetailsHeroCard(
              task: task,
              statusColor: AppTheme.neonBlue,
              speedText: '2.0 MB/s',
              etaText: '12s remaining',
              pulse: pulse,
            ),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump();

        final tweenWidget = tester.widget<TweenAnimationBuilder<double>>(
          find.byKey(const ValueKey('details_hero_ring_tween')),
        );
        expect(tweenWidget.duration, const Duration(milliseconds: 400));
        expect(tweenWidget.curve, DmxMotion.decelerate);

        final speedTextWidget = tester.widget<Text>(find.text('2.0 MB/s'));
        expect(
          speedTextWidget.style?.fontFeatures,
          contains(const FontFeature.tabularFigures()),
        );
        expect(
          find.ancestor(
            of: find.text('2.0 MB/s'),
            matching: find.byType(AnimatedSwitcher),
          ),
          findsOneWidget,
        );

        // Under reduce-motion, duration drops to Duration.zero.
        await SettingsProvider.instance.setReduceVisuals(true);
        await tester.pumpWidget(
          createTestApp(
            child: DetailsHeroCard(
              task: task.copyWith(downloadedBytes: 80000000),
              statusColor: AppTheme.neonBlue,
              speedText: '3.5 MB/s',
              etaText: '6s remaining',
              pulse: pulse,
            ),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump();

        final reducedTween = tester.widget<TweenAnimationBuilder<double>>(
          find.byKey(const ValueKey('details_hero_ring_tween')),
        );
        expect(reducedTween.duration, Duration.zero);
        await SettingsProvider.instance.setReduceVisuals(false);
      },
    );

    testWidgets(
      'DownloadCompletionSweep plays 600ms green sweep on completion and skips animation under reduce-motion',
      (tester) async {
        // 1. Normal motion: transition downloading -> completed triggers sweep bar.
        await tester.pumpWidget(
          createTestApp(
            child: const DownloadCompletionSweep(
              status: DownloadStatus.downloading,
              isDark: true,
              child: SizedBox(height: 6, width: 200),
            ),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('download_completion_sweep_bar')),
          findsNothing,
        );

        await tester.pumpWidget(
          createTestApp(
            child: const DownloadCompletionSweep(
              status: DownloadStatus.completed,
              isDark: true,
              child: SizedBox(height: 6, width: 200),
            ),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const ValueKey('download_completion_sweep_bar')),
          findsOneWidget,
        );

        // After 600ms, the one-shot sweep finishes and removes itself.
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.byKey(const ValueKey('download_completion_sweep_bar')),
          findsNothing,
        );

        // 2. Reduce-motion: transition downloading -> completed skips sweep instantly.
        await SettingsProvider.instance.setReduceVisuals(true);
        await tester.pumpWidget(
          createTestApp(
            child: const DownloadCompletionSweep(
              status: DownloadStatus.downloading,
              isDark: true,
              child: SizedBox(height: 6, width: 200),
            ),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump();

        await tester.pumpWidget(
          createTestApp(
            child: const DownloadCompletionSweep(
              status: DownloadStatus.completed,
              isDark: true,
              child: SizedBox(height: 6, width: 200),
            ),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.byKey(const ValueKey('download_completion_sweep_bar')),
          findsNothing,
        );
        await SettingsProvider.instance.setReduceVisuals(false);
      },
    );

    testWidgets(
      'MainNavigationContainer dock uses 120ms icon crossfade AnimatedSwitcher',
      (tester) async {
        tester.view.physicalSize = const Size(430, 932);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          createTestApp(
            child: const MainNavigationContainer(),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        final switcherFinder =
            find.byKey(const ValueKey<String>('dock_icon_switcher_0'));
        expect(switcherFinder, findsOneWidget);
        final switcher = tester.widget<AnimatedSwitcher>(switcherFinder);
        expect(switcher.duration, const Duration(milliseconds: 120));
      },
    );
  });
}
