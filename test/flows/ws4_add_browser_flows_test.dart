import 'dart:async';

import 'package:dmx/features/add_download/widgets/add_download_dialog.dart';
import 'package:dmx/features/add_download/widgets/youtube_playlist_sheet.dart';
import 'package:dmx/features/browser/widgets/browser_download_sheet.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:dmx/features/downloads/provider/download_provider.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_services.dart';
import '../helpers/test_helpers.dart';

DownloadTask _sampleTask({
  required String id,
  String fileName = 'file.bin',
  String url = 'https://example.com/file.bin',
}) {
  final now = DateTime.now();
  return DownloadTask(
    id: id,
    fileName: fileName,
    url: url,
    fileSize: 0,
    downloadedBytes: 0,
    speed: 0,
    category: 'Other',
    status: DownloadStatus.queued,
    savePath: 'D:/Downloads',
    localFilePath: 'D:/Downloads/$fileName',
    tempFilePath: 'D:/Downloads/.tmp_$fileName',
    threadCount: 4,
    createdAt: now,
    updatedAt: now,
  );
}

class _ScriptedDownloadProvider extends DownloadProvider {
  _ScriptedDownloadProvider({
    required super.settingsProvider,
    this.onAddDownload,
    List<DownloadTask>? initialTasks,
  }) : super(
          databaseService: FakeDatabaseService(),
          downloadEngine: FakeDownloadEngine(),
          permissionService: FakePermissionService(),
          enableBackgroundTimers: false,
        ) {
    if (initialTasks != null) {
      _scriptedTasks.addAll(initialTasks);
    }
  }

  final Future<void> Function(String url, String name, int attempt)?
      onAddDownload;
  final List<DownloadTask> _scriptedTasks = [];
  final List<String> addedUrls = [];
  int attempts = 0;
  String? _scriptedLastError;

  @override
  List<DownloadTask> get tasks => List.unmodifiable(_scriptedTasks);

  @override
  String? get lastError => _scriptedLastError;

  @override
  Future<String?> addDownload({
    String url = '',
    String? name,
    int? size,
    String? category,
    String? savePath,
    int? threadCount,
    int? speedLimitKbps,
    DateTime? scheduledAt,
    String? downloadPageUrl,
    String? youtubeQualityPreset,
    int? torrentId,
    String? mergedAudioUrl,
    int audioSize = 0,
    String? thumbnailUrl,
    List<Map<String, dynamic>>? torrentFiles,
    String? authUsername,
    String? authPassword,
    Map<String, String>? customHeaders,
    int? speedLimitKbps,
    String? customId,
    String? expectedSha256,
    bool isAppUpdate = false,
    List<String>? mirrorUrls,
    String? playlistId,
    String? playlistTitle,
    String? siteDisplayName,
    String? siteType,
    String? contentHint,
  }) async {
    attempts++;
    _scriptedLastError = null;
    final resolvedName = name ?? 'file_$attempts.bin';
    if (onAddDownload != null) {
      await onAddDownload!(url, resolvedName, attempts);
    }
    if (_scriptedLastError == null) {
      addedUrls.add(url);
      _scriptedTasks.add(_sampleTask(
        id: 'task_$attempts',
        fileName: resolvedName,
        url: url,
      ));
      notifyListeners();
      return 'task_$attempts';
    }
    notifyListeners();
    return null;
  }
}

void main() {
  Future<SettingsProvider> initSettings() async {
    final settings = createMockSettingsProvider();
    await settings.load();
    settings.customDownloadPath = 'D:/Downloads';
    return settings;
  }

  void drain(WidgetTester tester) {
    while (tester.takeException() != null) {}
  }

  group('WS4 Flow 1 — AddDownloadDialog single download (loading -> error+retry -> success)', () {
    testWidgets('shows loading, surfaces inline error with Retry, and succeeds on retry',
        (tester) async {
      tester.view.physicalSize = const Size(1080, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final settings = await initSettings();
      final firstAttemptCompleter = Completer<void>();
      final provider = _ScriptedDownloadProvider(
        settingsProvider: settings,
        onAddDownload: (url, name, attempt) async {
          if (attempt == 1) {
            await firstAttemptCompleter.future;
            throw Exception('Network timeout');
          }
        },
      );

      await tester.pumpWidget(createTestApp(
        downloadProvider: provider,
        settingsProvider: settings,
        child: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () {
                  showDialog<void>(
                    context: ctx,
                    builder: (_) => const AddDownloadDialog(
                      prefilledUrl: 'https://example.com/single-file.zip',
                      prefilledName: 'single-file.zip',
                    ),
                  );
                },
                child: const Text('OPEN'),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('OPEN'));
      await tester.pumpAndSettle();
      drain(tester);

      // Tap Add CTA -> enters loading state ("Adding...").
      await tester.tap(find.byIcon(Icons.download_rounded).last);
      await tester.pump();
      expect(find.text('Adding...'), findsOneWidget);

      // Fail attempt 1 -> resets loading in finally and shows inline error + Retry.
      firstAttemptCompleter.complete();
      await tester.pumpAndSettle();
      drain(tester);

      expect(find.byKey(const Key('add_download_inline_error')), findsOneWidget);
      expect(find.textContaining('Network timeout'), findsWidgets);
      expect(find.byKey(const Key('add_download_retry_btn')), findsOneWidget);

      // Tap Retry -> attempt 2 succeeds and closes the dialog.
      await tester.tap(find.byKey(const Key('add_download_retry_btn')));
      await tester.pumpAndSettle();
      drain(tester);

      expect(provider.attempts, equals(2));
      expect(provider.addedUrls, contains('https://example.com/single-file.zip'));
      expect(find.byType(AddDownloadDialog), findsNothing);
    });
  });

  group('WS4 Flow 2 — AddDownloadDialog bulk partial failure + retry', () {
    testWidgets('reports partial failure inline, keeps failed URL, and retries cleanly',
        (tester) async {
      tester.view.physicalSize = const Size(1080, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final settings = await initSettings();
      var secondUrlFailedOnce = false;
      final provider = _ScriptedDownloadProvider(
        settingsProvider: settings,
        onAddDownload: (url, name, attempt) async {
          if (url.endsWith('/b.bin') && !secondUrlFailedOnce) {
            secondUrlFailedOnce = true;
            throw Exception('Server 503');
          }
        },
      );

      await tester.pumpWidget(createTestApp(
        downloadProvider: provider,
        settingsProvider: settings,
        child: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () {
                  showDialog<void>(
                    context: ctx,
                    builder: (_) => const AddDownloadDialog(),
                  );
                },
                child: const Text('OPEN_BULK'),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('OPEN_BULK'));
      await tester.pumpAndSettle();
      drain(tester);

      // Enter 2 bulk URLs and a base file name so form validation passes.
      await tester.enterText(
        find.byType(TextFormField).first,
        'https://example.com/a.bin\nhttps://example.com/b.bin',
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.enterText(find.byType(TextFormField).at(1), 'batch');
      await tester.pump(const Duration(milliseconds: 200));

      // Submit bulk batch -> a.bin succeeds, b.bin fails.
      await tester.tap(find.text('Add'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(const Duration(milliseconds: 800));
      drain(tester);

      expect(provider.addedUrls, equals(['https://example.com/a.bin']));
      expect(find.byKey(const Key('add_download_inline_error')), findsOneWidget);
      expect(find.textContaining('1 added, 1 failed'), findsWidgets);
      expect(find.byKey(const Key('add_download_retry_btn')), findsOneWidget);

      // Tap Retry -> retries only the failed URL (b.bin) and succeeds.
      await tester.tap(find.byKey(const Key('add_download_retry_btn')));
      await tester.pumpAndSettle();
      drain(tester);

      expect(
        provider.addedUrls,
        equals(['https://example.com/a.bin', 'https://example.com/b.bin']),
      );
      expect(find.byType(AddDownloadDialog), findsNothing);
    });
  });

  group('WS4 Flow 3 — YoutubePlaylistSheet n/total progress, cancel & summary', () {
    testWidgets('shows live n/total progress, cancels mid-batch, and reports summary',
        (tester) async {
      tester.view.physicalSize = const Size(1080, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final settings = await initSettings();
      final provider = _ScriptedDownloadProvider(settingsProvider: settings);

      await tester.pumpWidget(createTestApp(
        downloadProvider: provider,
        settingsProvider: settings,
        child: Scaffold(
          body: YoutubePlaylistSheet(
            playlistUrl: 'https://www.youtube.com/playlist?list=PL_WS4',
            batchItemDelay: const Duration(milliseconds: 200),
            fetchPlaylistDetails: (url, {pageToken, pageSize = 50}) async => {
              'info': {'title': 'WS4 Mix', 'author': 'DMX'},
              'videos': [
                {'id': 'vid1', 'title': 'Track 1'},
                {'id': 'vid2', 'title': 'Track 2'},
                {'id': 'vid3', 'title': 'Track 3'},
                {'id': 'vid4', 'title': 'Track 4'},
              ],
            },
          ),
        ),
      ));
      await tester.pumpAndSettle();
      drain(tester);

      // Start batch download.
      await tester.tap(find.text('DOWNLOAD 4 VIDEOS'));
      await tester.pump(const Duration(milliseconds: 50));

      // Live progress indicator & Cancel button must be visible.
      expect(find.byKey(const Key('playlist_batch_progress')), findsOneWidget);
      expect(find.text('1 / 4'), findsOneWidget);
      expect(find.byKey(const Key('playlist_batch_cancel_btn')), findsOneWidget);

      // Cancel mid-batch before remaining items are enqueued.
      await tester.tap(find.byKey(const Key('playlist_batch_cancel_btn')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      drain(tester);

      // Only 1 item was added, loading reset, and unified summary is displayed.
      expect(provider.addedUrls.length, equals(1));
      expect(find.byKey(const Key('playlist_batch_cancel_btn')), findsNothing);
      expect(find.byKey(const Key('playlist_batch_summary')), findsOneWidget);
      expect(find.text('Cancelled: 1 added, 0 skipped, 0 failed'), findsWidgets);
    });

    testWidgets('reports unified added/skipped/failed summary on mixed batch',
        (tester) async {
      tester.view.physicalSize = const Size(1080, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final settings = await initSettings();
      final provider = _ScriptedDownloadProvider(
        settingsProvider: settings,
        initialTasks: [
          _sampleTask(
            id: 'existing',
            url: 'https://www.youtube.com/watch?v=dup1',
          ),
        ],
        onAddDownload: (url, name, attempt) async {
          if (url.contains('bad1')) {
            throw Exception('403 Forbidden');
          }
        },
      );

      await tester.pumpWidget(createTestApp(
        downloadProvider: provider,
        settingsProvider: settings,
        child: Scaffold(
          body: YoutubePlaylistSheet(
            playlistUrl: 'https://www.youtube.com/playlist?list=PL_MIXED',
            batchItemDelay: Duration.zero,
            fetchPlaylistDetails: (url, {pageToken, pageSize = 50}) async => {
              'info': {'title': 'Mixed', 'author': 'DMX'},
              'videos': [
                {'id': 'ok1', 'title': 'Good Video'},
                {'id': 'dup1', 'title': 'Duplicate Video'},
                {'id': 'bad1', 'title': 'Broken Video'},
              ],
            },
          ),
        ),
      ));
      await tester.pumpAndSettle();
      drain(tester);

      await tester.tap(find.text('DOWNLOAD 3 VIDEOS'));
      await tester.pumpAndSettle();
      drain(tester);

      expect(find.byKey(const Key('playlist_batch_summary')), findsOneWidget);
      expect(find.text('1 added, 1 skipped, 1 failed'), findsWidgets);
    });
  });

  group('WS4 Flow 12 — BrowserDownloadSheet intercept enqueue + error/retry', () {
    testWidgets('surfaces inline error on enqueue failure and succeeds on retry',
        (tester) async {
      tester.view.physicalSize = const Size(1080, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final settings = await initSettings();
      final provider = _ScriptedDownloadProvider(
        settingsProvider: settings,
        onAddDownload: (url, name, attempt) async {
          if (attempt == 1) {
            throw Exception('Disk full');
          }
        },
      );

      await tester.pumpWidget(createTestApp(
        downloadProvider: provider,
        settingsProvider: settings,
        child: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () {
                  showModalBottomSheet<void>(
                    context: ctx,
                    isScrollControlled: true,
                    builder: (_) => const BrowserDownloadSheet(
                      url: 'https://cdn.example.com/archive.zip',
                      suggestedName: 'archive.zip',
                      type: 'file',
                    ),
                  );
                },
                child: const Text('INTERCEPT'),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('INTERCEPT'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      drain(tester);

      expect(find.text('Download ready'), findsOneWidget);

      // Tap DOWNLOAD -> fails on attempt 1 -> shows inline error + Retry.
      await tester.tap(find.text('DOWNLOAD'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      drain(tester);

      expect(find.byKey(const Key('browser_download_inline_error')), findsOneWidget);
      expect(find.textContaining('Disk full'), findsWidgets);
      expect(find.byKey(const Key('browser_download_retry_btn')), findsOneWidget);

      // Tap Retry -> succeeds on attempt 2 and dismisses sheet.
      await tester.tap(find.byKey(const Key('browser_download_retry_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      drain(tester);

      expect(provider.attempts, equals(2));
      expect(provider.addedUrls, contains('https://cdn.example.com/archive.zip'));
      expect(find.byType(BrowserDownloadSheet), findsNothing);
    });
  });
}
