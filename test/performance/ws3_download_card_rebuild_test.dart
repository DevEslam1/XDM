import 'package:dmx/core/services/torrent_service.dart';
import 'package:dmx/features/details/widgets/details_telemetry_section.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:dmx/features/downloads/widgets/download_card.dart';
import 'package:dmx/features/home/widgets/home_task_list.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_helpers.dart';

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
    clearDetailsNativeFilesCache();
  });

  group('WS3 Performance Budgets — DownloadCard Rebuild Discipline', () {
    testWidgets(
      '3.1: 50 mounted tasks (3 active, 47 idle) rebuild <= 3 cards on active tick and 0 on sub-threshold tick',
      (tester) async {
        // Tall viewport so all 50 cards are mounted simultaneously in the Column.
        tester.view.physicalSize = const Size(480, 12000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final provider = createMockDownloadProvider();
        final tasks = <DownloadTask>[];
        for (var i = 0; i < 50; i++) {
          final isActive = i < 3;
          final task = createTestTask(
            id: 'task-$i',
            fileName: 'archive_$i.zip',
            status:
                isActive ? DownloadStatus.downloading : DownloadStatus.paused,
            fileSize: 100 * 1024 * 1024, // 100 MB
            downloadedBytes: isActive ? 10 * 1024 * 1024 : 50 * 1024 * 1024,
            speed: isActive ? 2 * 1024 * 1024.0 : 0.0,
          );
          tasks.add(task);
          await provider.addTask(task);
        }

        final buildCounts = <String, int>{};

        await tester.pumpWidget(
          createTestApp(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (final t in tasks)
                    DownloadCard(
                      key: ValueKey(t.id),
                      task: t,
                      compact: true,
                      onBuildForTesting: () {
                        buildCounts[t.id] = (buildCounts[t.id] ?? 0) + 1;
                      },
                    ),
                ],
              ),
            ),
            downloadProvider: provider,
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(buildCounts.length, 50);

        // Reset counters after initial mount.
        buildCounts.clear();

        // 1. Sub-threshold tick on the 3 active tasks: +10 KB (<64 KB, <0.5%) and +200 B/s (<1 KB/s).
        final subThresholdUpdates = <DownloadTask>[
          for (var i = 0; i < 3; i++)
            provider.findTaskById('task-$i')!.copyWith(
                  downloadedBytes: 10 * 1024 * 1024 + 10 * 1024,
                  speed: 2 * 1024 * 1024.0 + 200.0,
                ),
        ];
        await provider.updateTasksBulk(subThresholdUpdates);
        await tester.pump(const Duration(milliseconds: 300));

        final subThresholdRebuilds =
            buildCounts.values.fold<int>(0, (sum, c) => sum + c);
        debugPrint(
          '[WS3] Sub-threshold tick rebuilds (50 cards): $subThresholdRebuilds',
        );
        expect(subThresholdRebuilds, 0);

        // 2. Significant tick on the 3 active tasks: +2 MB (>0.5%) and +500 KB/s (>1 KB/s).
        buildCounts.clear();
        final activeUpdates = <DownloadTask>[
          for (var i = 0; i < 3; i++)
            provider.findTaskById('task-$i')!.copyWith(
                  downloadedBytes: 12 * 1024 * 1024,
                  speed: 2.5 * 1024 * 1024.0,
                ),
        ];
        await provider.updateTasksBulk(activeUpdates);
        await tester.pump(const Duration(milliseconds: 300));

        final activeRebuiltCards = buildCounts.keys.length;
        final totalActiveRebuilds =
            buildCounts.values.fold<int>(0, (sum, c) => sum + c);
        debugPrint(
          '[WS3] Active tick rebuilt cards (50 cards, 3 active): $activeRebuiltCards (total builds: $totalActiveRebuilds)',
        );
        expect(activeRebuiltCards, lessThanOrEqualTo(3));
        expect(activeRebuiltCards, 3);
        expect(buildCounts.keys.toSet(), {'task-0', 'task-1', 'task-2'});
      },
    );
  });

  group('WS3 Performance Budgets — Memory Hygiene (_detailsNativeFilesCache)',
      () {
    test('3.5: _detailsNativeFilesCache enforces 32-entry cap and evicts oldest',
        () {
      final baseTime = DateTime(2026, 1, 1, 12, 0, 0);

      for (var i = 0; i < 40; i++) {
        cachedDetailsNativeFiles(
          i,
          fetcher: (id) => <TorrentFileItem>[],
          nowOverride: baseTime.add(Duration(milliseconds: i)),
        );
        expect(
          detailsNativeFilesCacheLength,
          lessThanOrEqualTo(detailsNativeFilesCacheMaxEntries),
        );
      }

      expect(detailsNativeFilesCacheLength, 32);
      // Oldest 8 entries (0..7) must have been evicted.
      for (var i = 0; i < 8; i++) {
        expect(detailsNativeFilesCacheContains(i), isFalse);
      }
      // Newest 32 entries (8..39) must remain cached.
      for (var i = 8; i < 40; i++) {
        expect(detailsNativeFilesCacheContains(i), isTrue);
      }
    });
  });

  group('WS3 Performance Budgets — 100-Task HomeTaskList Scroll Timing', () {
    testWidgets('3.4: measures 100-task HomeTaskList scroll p95 build time',
        (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final provider = createMockDownloadProvider();
      for (var i = 0; i < 100; i++) {
        await provider.addTask(createTestTask(
          id: 'scroll-task-$i',
          fileName: 'dataset_part_$i.tar.gz',
          status: i < 3 ? DownloadStatus.downloading : DownloadStatus.queued,
          progress: i < 3 ? 0.35 : 0.0,
          speed: i < 3 ? 1500000.0 : 0.0,
        ));
      }

      await tester.pumpWidget(
        createTestApp(
          child: HomeTaskList(
            selectedTab: 0,
            isDark: true,
            isRtl: false,
            onAddDownload: () {},
            onClearSearch: () {},
            stagger: (_, child) => child,
          ),
          downloadProvider: provider,
          settingsProvider: SettingsProvider.instance,
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      final listFinder = find.byType(ListView);
      expect(listFinder, findsOneWidget);

      final frameTimesMs = <double>[];
      for (var step = 0; step < 20; step++) {
        final sw = Stopwatch()..start();
        await tester.drag(listFinder, const Offset(0, -320));
        await tester.pump(const Duration(milliseconds: 16));
        sw.stop();
        frameTimesMs.add(sw.elapsedMicroseconds / 1000.0);
      }

      frameTimesMs.sort();
      final p50 = frameTimesMs[(frameTimesMs.length * 0.50).floor()];
      final p95 = frameTimesMs[((frameTimesMs.length * 0.95).floor())
          .clamp(0, frameTimesMs.length - 1)];
      debugPrint(
        '[WS3] 100-task HomeTaskList scroll build timing (20 drags): '
        'p50=${p50.toStringAsFixed(2)}ms, p95=${p95.toStringAsFixed(2)}ms, '
        'max=${frameTimesMs.last.toStringAsFixed(2)}ms',
      );
      expect(frameTimesMs.length, 20);
    });
  });
}
