import 'dart:async';

import 'package:dmx/core/services/clipboard_service.dart';
import 'package:dmx/core/services/widget_deep_link.dart';
import 'package:dmx/core/utils/url_utils.dart';
import 'package:dmx/features/details/widgets/torrent_files_panel.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:dmx/features/downloads/provider/download_provider.dart';
import 'package:dmx/features/downloads/widgets/batch_operations_sheet.dart';
import 'package:dmx/features/downloads/widgets/download_card.dart';
import 'package:dmx/features/home/widgets/clipboard_prompt_sheet.dart';
import 'package:dmx/features/home/widgets/home_section_header.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_services.dart';
import '../helpers/test_helpers.dart';

class _FlakyBatchDownloadProvider extends DownloadProvider {
  int pauseAttempts = 0;
  bool failFirstPause = true;
  Completer<void>? pauseGate;

  _FlakyBatchDownloadProvider({
    required super.databaseService,
    required super.settingsProvider,
    required super.downloadEngine,
    required super.permissionService,
  }) : super(enableBackgroundTimers: false);

  @override
  Future<void> pauseMultipleTasks(List<String> ids) async {
    pauseAttempts++;
    if (pauseGate != null && !pauseGate!.isCompleted) {
      await pauseGate!.future;
    }
    if (failFirstPause && pauseAttempts == 1) {
      throw Exception('Engine busy — try again');
    }
    for (final id in ids) {
      final t = findTaskById(id);
      if (t != null) {
        await updateTask(t.copyWith(status: DownloadStatus.paused));
      }
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    setupTestPluginMocks();
    SharedPreferences.setMockInitialValues({
      'isDarkMode': true,
      'reduceVisuals': false,
      'vibration': false,
      'clipboard_monitoring_enabled': true,
    });
    await SettingsProvider.instance.load();
    ClipboardService.bypassSecureStorage = true;
    ClipboardService().resetForTesting();
  });

  group('WS4 Flow Completeness — Home & Downloads Walkthroughs', () {
    testWidgets('Flow 4: Magnet add/parse flow renders torrent card cleanly',
        (tester) async {
      const magnet =
          'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=Ubuntu+24.04+LTS';
      expect(isMagnetUrl(magnet), isTrue);
      final parsed = parseMagnetUrl(magnet);
      expect(parsed['name'], contains('Ubuntu'));

      final provider = createMockDownloadProvider();
      final task = createTestTask(
        id: 'magnet-1',
        fileName: parsed['name'] ?? 'Ubuntu 24.04 LTS',
        url: magnet,
        isTorrent: true,
        status: DownloadStatus.downloading,
        progress: 0.25,
      );
      await provider.addTask(task);

      await tester.pumpWidget(
        createTestApp(
          child: DownloadCard(task: task),
          downloadProvider: provider,
          settingsProvider: SettingsProvider.instance,
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.textContaining('Ubuntu'), findsOneWidget);
    });

    testWidgets('Flow 5: Torrent file-select and priority change callbacks',
        (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      int? toggledIndex;
      bool? toggledSelected;
      int? priorityIndex;
      int? newPriority;

      await tester.pumpWidget(
        createTestApp(
          child: SingleChildScrollView(
            child: TorrentFilesPanel(
              torrentFiles: const [
                {
                  'name': 'episode_01.mkv',
                  'length': 1024000,
                  'downloadedBytes': 256000,
                  'selected': true,
                  'priority': 4,
                  'lengthKnown': true,
                },
              ],
              isDark: true,
              isRtl: false,
              isDownloading: true,
              onFileToggle: (idx, sel) {
                toggledIndex = idx;
                toggledSelected = sel;
              },
              onPriorityChanged: (idx, prio) {
                priorityIndex = idx;
                newPriority = prio;
              },
            ),
          ),
          settingsProvider: SettingsProvider.instance,
        ),
      );
      await tester.pump();

      // Toggle file selection checkbox.
      await tester.tap(find.byType(Checkbox).first);
      await tester.pump();
      expect(toggledIndex, 0);
      expect(toggledSelected, isFalse);

      // Open priority menu and pick High priority.
      await tester.tap(find.text('Normal'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('High Priority'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(priorityIndex, 0);
      expect(newPriority, 7);
    });

    testWidgets('Flow 6: Pause -> Resume -> Retry transitions on DownloadCard',
        (tester) async {
      final task = createTestTask(
        id: 'flow6-task',
        status: DownloadStatus.downloading,
        downloadedBytes: 50000,
      );
      final provider = createMockDownloadProvider();
      await provider.addTask(task);

      await tester.pumpWidget(
        createTestApp(
          child: DownloadCard(task: task),
          downloadProvider: provider,
          settingsProvider: SettingsProvider.instance,
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      // Pause
      await tester.tap(find.byKey(const ValueKey('pause_flow6-task')));
      for (var i = 0; i < 8; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(provider.findTaskById('flow6-task')!.status, DownloadStatus.paused);

      // Resume
      await tester.tap(find.byKey(const ValueKey('resume_flow6-task')));
      for (var i = 0; i < 8; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(provider.findTaskById('flow6-task')!.status, DownloadStatus.queued);

      // Simulate failure -> Retry
      await provider.updateTask(
        provider.findTaskById('flow6-task')!.copyWith(
              status: DownloadStatus.failed,
              errorMessage: 'Connection reset',
            ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('retry_flow6-task')));
      for (var i = 0; i < 8; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        provider.findTaskById('flow6-task')!.status,
        isNot(DownloadStatus.failed),
      );

      // Dispose provider and advance FakeAsync past the 3s SsrfGuard timeout
      // timer spawned by pumpQueue() so no pending timers remain at teardown.
      provider.dispose();
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('Flow 7: Clear/delete history + Undo restores full snapshot',
        (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final provider = createMockDownloadProvider();
      await provider.addTask(createTestTask(
        id: 'f7-done',
        fileName: 'report.pdf',
        status: DownloadStatus.completed,
        progress: 1.0,
      ));
      await provider.addTask(createTestTask(
        id: 'f7-fail',
        fileName: 'corrupt.zip',
        status: DownloadStatus.failed,
      ));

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

      expect(find.text('Clear Download History (2)'), findsOneWidget);
      await tester.tap(find.text('CLEAR ALL'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(provider.tasks, isEmpty);
      expect(find.text('UNDO'), findsOneWidget);

      final undoBtn = tester.widget<TextButton>(
        find.ancestor(of: find.text('UNDO'), matching: find.byType(TextButton)),
      );
      undoBtn.onPressed!();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(seconds: 6));

      expect(provider.tasks.map((t) => t.id).toSet(), {'f7-done', 'f7-fail'});
    });

    testWidgets(
      'Flow 8: BatchOperationsSheet shows loading, inline error with Retry, and succeeds on retry',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final provider = _FlakyBatchDownloadProvider(
          databaseService: FakeDatabaseService(),
          settingsProvider: SettingsProvider.instance,
          downloadEngine: FakeDownloadEngine(),
          permissionService: FakePermissionService(),
        );
        addTearDown(provider.dispose);

        await provider.addTask(createTestTask(
          id: 'b1',
          status: DownloadStatus.downloading,
        ));
        await provider.addTask(createTestTask(
          id: 'b2',
          status: DownloadStatus.downloading,
        ));

        provider.pauseGate = Completer<void>();
        var completedCalled = false;

        await tester.pumpWidget(
          createTestApp(
            child: BatchOperationsSheet(
              selectedTaskIds: const ['b1', 'b2'],
              initialAction: BatchAction.pause,
              onCompleted: () => completedCalled = true,
            ),
            downloadProvider: provider,
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        // 1. Tap Pause Selected -> loading indicator appears.
        await tester.tap(find.text('Pause Selected'));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('batch_ops_loading_indicator')),
          findsOneWidget,
        );

        // 2. Release first attempt -> fails -> loading resets + inline error with Retry appears.
        provider.pauseGate!.complete();
        provider.pauseGate = null;
        await tester.pump(const Duration(milliseconds: 200));

        expect(
          find.byKey(const ValueKey('batch_ops_loading_indicator')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('batch_ops_error_banner')),
          findsOneWidget,
        );
        expect(find.textContaining('Engine busy'), findsOneWidget);

        // 3. Tap Retry -> succeeds, tasks paused, completion callback fired.
        await tester.tap(find.text('RETRY'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(provider.pauseAttempts, 2);
        expect(completedCalled, isTrue);
        expect(provider.findTaskById('b1')!.status, DownloadStatus.paused);
        expect(provider.findTaskById('b2')!.status, DownloadStatus.paused);
        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'Flow 11: Widget deep link pause_all shows confirm sheet when >3 active; single-task pause is instant',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final navKey = GlobalKey<NavigatorState>();
        WidgetDeepLinkHandler.navigatorKey = navKey;
        addTearDown(() => WidgetDeepLinkHandler.navigatorKey = null);

        final provider = createMockDownloadProvider();
        for (var i = 0; i < 4; i++) {
          await provider.addTask(createTestTask(
            id: 'dl-$i',
            status: DownloadStatus.downloading,
          ));
        }

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<DownloadProvider>.value(value: provider),
              ChangeNotifierProvider<SettingsProvider>.value(
                value: SettingsProvider.instance,
              ),
            ],
            child: MaterialApp(
              navigatorKey: navKey,
              theme: ThemeData.dark(),
              home: const Scaffold(body: SizedBox.shrink()),
            ),
          ),
        );
        await tester.pump();

        // > 3 active tasks -> dmx://pause_all must open confirm sheet stating exact count (4).
        WidgetDeepLinkHandler.handleUrl('dmx://pause_all');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text('Pause 4 Downloads?'), findsOneWidget);
        // Cancel first -> tasks remain downloading.
        await tester.tap(find.text('Cancel'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          provider.tasks.where((t) => t.status == DownloadStatus.downloading).length,
          4,
        );

        // Single-task deep link dmx://pause/dl-0 is instant (no confirm sheet).
        WidgetDeepLinkHandler.handleUrl('dmx://pause/dl-0');
        for (var i = 0; i < 8; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Pause 4 Downloads?'), findsNothing);
        expect(provider.findTaskById('dl-0')!.status, DownloadStatus.paused);
      },
    );

    testWidgets(
      'Clipboard prompt: Not now persists dismissed URL hash and session toggle suppresses prompts',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const url1 = 'https://example.com/files/archive-v1.zip';
        const url2 = 'https://example.com/files/archive-v2.zip';

        late BuildContext hostCtx;
        await tester.pumpWidget(
          createTestApp(
            child: Builder(builder: (ctx) {
              hostCtx = ctx;
              return const SizedBox.shrink();
            }),
            settingsProvider: SettingsProvider.instance,
          ),
        );
        await tester.pump();

        // 1. Show prompt for url1 and tap "Not now".
        unawaited(ClipboardPromptSheet.show(hostCtx, url: url1));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text('Not now'), findsOneWidget);
        expect(find.text("Don't ask again this session"), findsOneWidget);

        await tester.tap(find.text('Not now'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // URL hash persisted in SharedPreferences; same URL will NOT re-prompt.
        expect(await ClipboardService().isUrlDismissed(url1), isTrue);
        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getString(ClipboardService.dismissedHashPrefKey),
          ClipboardService.hashUrl(url1),
        );

        await ClipboardPromptSheet.show(hostCtx, url: url1);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Not now'), findsNothing);

        // 2. Show prompt for url2, check "Don't ask again this session", and dismiss.
        unawaited(ClipboardPromptSheet.show(hostCtx, url: url2));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        await tester.tap(
          find.byKey(const ValueKey('clipboard_suppress_session_checkbox')),
        );
        await tester.pump();
        await tester.tap(find.text('Not now'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(ClipboardService().isSuppressedForSession, isTrue);

        // New URL url3 is suppressed for the rest of the session.
        await ClipboardPromptSheet.show(
          hostCtx,
          url: 'https://example.com/files/archive-v3.zip',
        );
        await tester.pump();
        expect(find.text('Not now'), findsNothing);
      },
    );
  });
}
