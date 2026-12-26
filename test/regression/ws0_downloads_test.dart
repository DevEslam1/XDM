import 'package:battery_plus/battery_plus.dart';
import 'package:dmx/core/services/download_engine.dart';
import 'package:dmx/core/services/power_monitor.dart';
import 'package:dmx/features/add_download/widgets/add_download_dialog.dart';
import 'package:dmx/features/add_download/widgets/youtube_playlist_sheet.dart';
import 'package:dmx/features/details/widgets/torrent_files_panel.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:dmx/features/downloads/provider/download_provider.dart';
import 'package:dmx/features/history/screens/history_screen.dart';
import 'package:dmx/features/home/widgets/home_section_header.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:dmx/shared/widgets/dmx_backdrop_filter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_services.dart';
import '../helpers/test_helpers.dart';

class _ThrowingAddDownloadProvider extends DownloadProvider {
  int addAttempts = 0;

  _ThrowingAddDownloadProvider({
    required super.databaseService,
    required super.settingsProvider,
    required super.downloadEngine,
    required super.permissionService,
  }) : super(enableBackgroundTimers: false);

  @override
  Future<String?> addDownload({
    String url = '',
    String? name,
    String? category,
    int? size,
    int? threadCount,
    int? speedLimitKbps,
    DateTime? scheduledAt,
    List<Map<String, dynamic>>? torrentFiles,
    String? downloadPageUrl,
    String? mergedAudioUrl,
    int audioSize = 0,
    String? youtubeQualityPreset,
    int? torrentId,
    bool isAppUpdate = false,
    String? playlistId,
    String? playlistTitle,
    String? thumbnailUrl,
    String? savePath,
    String? customId,
    String? authUsername,
    String? authPassword,
    Map<String, String>? customHeaders,
    int? speedLimitKbps,
    String? expectedSha256,
    List<String>? mirrorUrls,
    String? siteType,
    String? siteDisplayName,
    String? contentHint,
  }) async {
    addAttempts++;
    throw Exception('Simulated add failure #$addAttempts');
  }
}

class _RecordingBatchDownloadProvider extends DownloadProvider {
  final List<DownloadTask> recordedBatchTasks = [];
  final List<String> recordedAddedUrls = [];

  _RecordingBatchDownloadProvider({
    required super.databaseService,
    required super.settingsProvider,
    required super.downloadEngine,
    required super.permissionService,
  }) : super(enableBackgroundTimers: false);

  @override
  Future<String?> addDownload({
    String url = '',
    String? name,
    String? category,
    int? size,
    int? threadCount,
    int? speedLimitKbps,
    DateTime? scheduledAt,
    List<Map<String, dynamic>>? torrentFiles,
    String? downloadPageUrl,
    String? mergedAudioUrl,
    int audioSize = 0,
    String? youtubeQualityPreset,
    int? torrentId,
    bool isAppUpdate = false,
    String? playlistId,
    String? playlistTitle,
    String? thumbnailUrl,
    String? savePath,
    String? customId,
    String? authUsername,
    String? authPassword,
    Map<String, String>? customHeaders,
    int? speedLimitKbps,
    String? expectedSha256,
    List<String>? mirrorUrls,
    String? siteType,
    String? siteDisplayName,
    String? contentHint,
  }) async {
    recordedAddedUrls.add(url);
    final id = customId ?? 'rec-${recordedAddedUrls.length}';
    recordedBatchTasks.add(
      createTestTask(id: id, url: url, fileName: name ?? 'video.mp4'),
    );
    return id;
  }

  @override
  Future<List<String>> addBatchDownloads({
    List<DownloadAddSpec>? specs,
    List<DownloadTask>? tasks,
    String? savePath,
  }) async {
    if (tasks != null) {
      recordedBatchTasks.addAll(tasks);
      return tasks.map((t) => t.id).toList();
    }
    return const [];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    setupTestPluginMocks();
    SharedPreferences.setMockInitialValues({
      'isDarkMode': true,
      'classicUi': false,
      'reduceVisuals': false,
      'defaultThreadCount': 4,
    });
    await SettingsProvider.instance.load();
    await SettingsProvider.instance.setClassicUi(false);
    await SettingsProvider.instance.setReduceVisuals(false);
  });

  group('WS0 Downloads Regression Tests', () {
    testWidgets(
      'D1: bulk paste of 3 URLs whose adds all throw re-enables submit button',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await SettingsProvider.instance
            .setCustomDownloadPath('/storage/emulated/0/Download');

        final provider = _ThrowingAddDownloadProvider(
          databaseService: FakeDatabaseService(),
          settingsProvider: SettingsProvider.instance,
          downloadEngine: FakeDownloadEngine(),
          permissionService: FakePermissionService(),
        );
        addTearDown(provider.dispose);

        await tester.pumpWidget(
          createTestApp(
            child: const AddDownloadDialog(prefilledName: 'batch.zip'),
            downloadProvider: provider,
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        // Paste 3 direct URLs into the URL input field (first TextFormField).
        final urlField = find.byType(TextFormField).first;
        await tester.enterText(
          urlField,
          'https://example.com/file1.zip\n'
          'https://example.com/file2.zip\n'
          'https://example.com/file3.zip',
        );
        await tester.pump(const Duration(milliseconds: 350));

        final submitFinder = find.byWidgetPredicate(
          (w) => w is FilledButton,
        );
        expect(submitFinder, findsOneWidget);
        expect(tester.widget<FilledButton>(submitFinder).onPressed, isNotNull);

        await tester.tap(submitFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(provider.addAttempts, 3);
        // Submit button must be re-enabled even though all 3 adds threw.
        expect(tester.widget<FilledButton>(submitFinder).onPressed, isNotNull);
        expect(find.text('Adding...'), findsNothing);
        // Let snackbars settle so no timers remain pending.
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'D2: YoutubePlaylistSheet normalizes selected=true on fetch and pagination so UI, count, and batch agree',
      (tester) async {
        // Unit verification of normalization helper.
        final normalized = YoutubePlaylistSheet.normalizeVideos([
          {'id': 'v1', 'title': 'Video 1'},
          {'id': 'v2', 'title': 'Video 2', 'selected': null},
          {'id': 'v3', 'title': 'Video 3', 'selected': false},
        ]);
        expect(normalized[0]['selected'], isTrue);
        expect(normalized[1]['selected'], isTrue);
        expect(normalized[2]['selected'], isFalse);

        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final provider = _RecordingBatchDownloadProvider(
          databaseService: FakeDatabaseService(),
          settingsProvider: SettingsProvider.instance,
          downloadEngine: FakeDownloadEngine(),
          permissionService: FakePermissionService(),
        );
        await SettingsProvider.instance
            .setCustomDownloadPath('/storage/emulated/0/Download');

        var fetchCount = 0;
        Future<Map<String, dynamic>?> fakeFetcher(
          String url, {
          dynamic pageToken,
          int pageSize = 50,
        }) async {
          fetchCount++;
          if (pageToken == null) {
            return {
              'info': {'title': 'Test Playlist', 'videoCount': 5},
              'videos': [
                {'id': 'id1', 'title': 'Episode 1', 'duration': 60},
                {'id': 'id2', 'title': 'Episode 2', 'duration': 120},
                {'id': 'id3', 'title': 'Episode 3', 'duration': 180},
              ],
              'nextPageToken': 'page_2',
            };
          }
          return {
            'info': {'title': 'Test Playlist', 'videoCount': 5},
            'videos': [
              {'id': 'id4', 'title': 'Episode 4', 'duration': 90},
              {'id': 'id5', 'title': 'Episode 5', 'duration': 150},
            ],
            'nextPageToken': null,
          };
        }

        await tester.pumpWidget(
          createTestApp(
            child: YoutubePlaylistSheet(
              playlistUrl: 'https://www.youtube.com/playlist?list=PLtest123',
              fetchPlaylistDetails: fakeFetcher,
              batchItemDelay: Duration.zero,
            ),
            downloadProvider: provider,
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(fetchCount, 1);
        // All 3 rows must be checked AND the count button must say 3 VIDEOS.
        final checkboxes = tester.widgetList<Checkbox>(find.byType(Checkbox));
        expect(checkboxes.length, 3);
        expect(checkboxes.every((cb) => cb.value == true), isTrue);
        expect(find.text('DOWNLOAD 3 VIDEOS'), findsOneWidget);

        // Trigger pagination (_loadMoreVideos) by dragging the ListView.
        await tester.drag(find.byType(ListView), const Offset(0, -400));
        await tester.pump(const Duration(milliseconds: 300));

        expect(fetchCount, 2);
        expect(find.text('DOWNLOAD 5 VIDEOS'), findsOneWidget);

        // Tap batch download and verify all 5 videos are enqueued.
        await tester.tap(find.text('DOWNLOAD 5 VIDEOS'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(provider.recordedBatchTasks.length, 5);
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'D3: DmxBackdropFilter never wraps sheet content in ImageFiltered even when sigma > 10',
      (tester) async {
        DmxBackdropFilter.resetActiveCount();
        DmxBackdropFilter.disabled = false;
        DownloadEngine.appInForeground = true;
        PowerMonitor.screenOff = false;
        PowerMonitor.isLowEndDevice = false;
        PowerMonitor.setBatteryForTesting(
          level: 100,
          state: BatteryState.charging,
        );
        PowerMonitor.setThermalForTesting(ThermalStatus.none);
        addTearDown(() {
          DmxBackdropFilter.resetActiveCount();
          DmxBackdropFilter.disabled = false;
        });

        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: SettingsProvider.instance,
            child: const MaterialApp(
              home: Scaffold(
                body: DmxBackdropFilter(
                  sigmaX: 16.0,
                  sigmaY: 16.0,
                  child: Text('Sheet Content'),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Sheet Content'), findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('Sheet Content'),
            matching: find.byType(ImageFiltered),
          ),
          findsNothing,
        );
        expect(
          find.ancestor(
            of: find.text('Sheet Content'),
            matching: find.byType(BackdropFilter),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'D5: TorrentFilesPanel preserves file row Element identity across downloadedBytes updates',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        List<Map<String, dynamic>> buildFiles(int downloaded) => [
              {
                'name': 'movie.mkv',
                'length': 1000,
                'downloadedBytes': downloaded,
                'selected': true,
                'lengthKnown': true,
              },
            ];

        await tester.pumpWidget(
          createTestApp(
            child: SingleChildScrollView(
              child: TorrentFilesPanel(
                torrentFiles: buildFiles(100),
                isDark: true,
                isRtl: false,
                isDownloading: true,
              ),
            ),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump();

        final rowFinder = find.byKey(const ValueKey('torrent_file_0_movie.mkv'));
        expect(rowFinder, findsOneWidget);
        final elementBefore = tester.element(rowFinder);

        // Update downloadedBytes across two ticks and verify the same Element is reused.
        await tester.pumpWidget(
          createTestApp(
            child: SingleChildScrollView(
              child: TorrentFilesPanel(
                torrentFiles: buildFiles(500),
                isDark: true,
                isRtl: false,
                isDownloading: true,
              ),
            ),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump();

        final elementMid = tester.element(rowFinder);
        expect(identical(elementBefore, elementMid), isTrue);

        await tester.pumpWidget(
          createTestApp(
            child: SingleChildScrollView(
              child: TorrentFilesPanel(
                torrentFiles: buildFiles(1000),
                isDark: true,
                isRtl: false,
                isDownloading: true,
              ),
            ),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump();

        final elementAfter = tester.element(rowFinder);
        expect(identical(elementBefore, elementAfter), isTrue);
      },
    );

    testWidgets(
      'D7: HomeSectionHeader clears full completed/failed set with exact count and restores via UndoService',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final provider = createMockDownloadProvider();
        await provider.addTask(createTestTask(
          id: 'active-1',
          fileName: 'active.iso',
          status: DownloadStatus.downloading,
          category: 'Archive',
        ));
        await provider.addTask(createTestTask(
          id: 'done-1',
          fileName: 'video.mp4',
          status: DownloadStatus.completed,
          progress: 1.0,
          category: 'Video',
        ));
        await provider.addTask(createTestTask(
          id: 'done-2',
          fileName: 'notes.pdf',
          status: DownloadStatus.completed,
          progress: 1.0,
          category: 'Document',
        ));
        await provider.addTask(createTestTask(
          id: 'fail-1',
          fileName: 'broken.zip',
          status: DownloadStatus.failed,
          category: 'Archive',
        ));

        // Filter to 'video' only so filteredTasks contains only 1 completed task,
        // while the full completed/failed set has 3 tasks.
        provider.setSearchQuery('video');

        await tester.pumpWidget(
          createTestApp(
            child: const HomeSectionHeader(
              selectedTab: 1,
              isDark: true,
              isAmoled: false,
              isRtl: false,
            ),
            downloadProvider: provider,
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        await tester.tap(find.byIcon(Icons.delete_sweep_outlined));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // Confirm sheet must show the FULL completed/failed count (3), not filtered (1).
        expect(find.text('Clear Download History (3)'), findsOneWidget);

        await tester.tap(find.text('CLEAR ALL'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // All 3 completed/failed tasks removed; active task untouched.
        expect(provider.tasks.map((t) => t.id).toList(), ['active-1']);

        // Undo snackbar must appear and restore the full snapshot.
        expect(find.text('UNDO'), findsOneWidget);
        final undoButton = tester.widget<TextButton>(
          find.ancestor(
            of: find.text('UNDO'),
            matching: find.byType(TextButton),
          ),
        );
        undoButton.onPressed!();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(seconds: 6));

        expect(
          provider.tasks.map((t) => t.id).toSet(),
          {'active-1', 'done-1', 'done-2', 'fail-1'},
        );
      },
    );

    testWidgets(
      'D7: HistoryScreen clears full completed/failed set with exact count and restores via UndoService',
      (tester) async {
        tester.view.physicalSize = const Size(700, 2000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final provider = createMockDownloadProvider();
        await provider.addTask(createTestTask(
          id: 'active-1',
          fileName: 'active.iso',
          status: DownloadStatus.downloading,
        ));
        await provider.addTask(createTestTask(
          id: 'done-1',
          fileName: 'ubuntu.iso',
          status: DownloadStatus.completed,
          progress: 1.0,
        ));
        await provider.addTask(createTestTask(
          id: 'done-2',
          fileName: 'fedora.iso',
          status: DownloadStatus.completed,
          progress: 1.0,
        ));
        await provider.addTask(createTestTask(
          id: 'fail-1',
          fileName: 'broken.zip',
          status: DownloadStatus.failed,
        ));
        await provider.addTask(createTestTask(
          id: 'fail-2',
          fileName: 'corrupt.tar',
          status: DownloadStatus.failed,
        ));

        await tester.pumpWidget(
          createTestApp(
            child: const HistoryScreen(),
            downloadProvider: provider,
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));

        // Narrow the search to 1 item; clear must still target all 4 completed/failed items.
        await tester.enterText(find.byType(TextField), 'ubuntu');
        await tester.pump(const Duration(milliseconds: 400));

        await tester.tap(find.byIcon(Icons.delete_sweep_outlined));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text('Clear Download History (4)'), findsOneWidget);

        await tester.tap(find.text('CLEAR ALL'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(provider.tasks.map((t) => t.id).toList(), ['active-1']);

        expect(find.text('UNDO'), findsOneWidget);
        final undoButton = tester.widget<TextButton>(
          find.ancestor(
            of: find.text('UNDO'),
            matching: find.byType(TextButton),
          ),
        );
        undoButton.onPressed!();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(seconds: 6));

        expect(
          provider.tasks.map((t) => t.id).toSet(),
          {'active-1', 'done-1', 'done-2', 'fail-1', 'fail-2'},
        );
      },
    );
  });
}
