import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:dmx/core/services/mirror/mirror_selector.dart';
import 'package:dmx/core/services/torrent/fake_torrent_native.dart';
import 'package:dmx/core/services/torrent_service_ffi.dart';
import 'package:dmx/core/services/tracker_manager.dart';
import 'package:dmx/features/details/widgets/torrent_files_panel.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:dmx/features/downloads/provider/mixins/download_queue_mixin.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Direct HTTP & BitTorrent Engine Enhancements', () {
    test('adaptive write buffer scales 256KB -> 512KB -> 1MB -> 2MB with hysteresis', () {
      const kb256 = 256 * 1024;
      const kb512 = 512 * 1024;
      const mb1 = 1024 * 1024;
      const mb2 = 2 * 1024 * 1024;

      expect(
        HttpTransferJob.computeAdaptiveWriteBufferBytes(1 * 1024 * 1024),
        kb256,
      );
      expect(
        HttpTransferJob.computeAdaptiveWriteBufferBytes(12 * 1024 * 1024),
        kb512,
      );
      expect(
        HttpTransferJob.computeAdaptiveWriteBufferBytes(35 * 1024 * 1024),
        mb1,
      );
      expect(
        HttpTransferJob.computeAdaptiveWriteBufferBytes(75 * 1024 * 1024),
        mb2,
      );
      // Downward hysteresis holds 2MB at 50 MB/s and drops to 1MB at 35 MB/s
      expect(
        HttpTransferJob.computeAdaptiveWriteBufferBytes(
          50 * 1024 * 1024,
          currentBytes: mb2,
        ),
        mb2,
      );
      expect(
        HttpTransferJob.computeAdaptiveWriteBufferBytes(
          35 * 1024 * 1024,
          currentBytes: mb2,
        ),
        mb1,
      );
    });

    test('MirrorParallelEngine.selectMirrorForChunk stripes across fast mirrors and skips slow ones', () async {
      final urls = [
        'https://fast1.example.com/file.bin',
        'https://fast2.example.com/file.bin',
        'https://slow.example.com/file.bin',
      ];
      final engine = MirrorParallelEngine(urls);
      addTearDown(engine.dispose);

      // Initially stripes across all 3 mirrors
      expect(engine.selectMirrorForChunk(0), urls[0]);
      expect(engine.selectMirrorForChunk(1), urls[1]);
      expect(engine.selectMirrorForChunk(2), urls[2]);

      // Report speeds: fast1 & fast2 at 20 MB/s, slow at 500 KB/s (< 33% of avg)
      engine.reportMirrorSpeed(urls[0], 20 * 1024 * 1024);
      engine.reportMirrorSpeed(urls[1], 20 * 1024 * 1024);
      engine.reportMirrorSpeed(urls[2], 500 * 1024);

      final selected = <String>{
        for (var i = 0; i < 6; i++) engine.selectMirrorForChunk(i)!,
      };
      expect(selected, containsAll([urls[0], urls[1]]));
      expect(selected, isNot(contains(urls[2])));
    });

    test('DownloadQueueMixin.countEffectiveActiveDownloads ignores stalled torrents after grace period', () {
      final now = DateTime(2026, 12, 25, 12, 0, 0);
      DownloadTask makeTask({
        required String id,
        required String url,
        required String fileName,
        required double speed,
        required DateTime time,
      }) =>
          DownloadTask(
            id: id,
            url: url,
            fileName: fileName,
            savePath: '/tmp/$fileName',
            localFilePath: '/tmp/$fileName',
            tempFilePath: '/tmp/$fileName.tmp',
            fileSize: 100 * 1024 * 1024,
            downloadedBytes: 0,
            category: 'General',
            threadCount: 4,
            status: DownloadStatus.downloading,
            speed: speed,
            createdAt: time,
            updatedAt: time,
          );

      final tasks = <DownloadTask>[
        makeTask(
          id: 'http-1',
          url: 'https://example.com/a.zip',
          fileName: 'a.zip',
          speed: 0,
          time: now.subtract(const Duration(minutes: 10)),
        ),
        makeTask(
          id: 'tor-stalled',
          url: 'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
          fileName: 'dead.mkv',
          speed: 0,
          time: now.subtract(const Duration(minutes: 5)),
        ),
        makeTask(
          id: 'tor-fresh',
          url: 'magnet:?xt=urn:btih:abcdef0123456789abcdef0123456789abcdef01',
          fileName: 'fresh.mkv',
          speed: 0,
          time: now.subtract(const Duration(seconds: 30)),
        ),
        makeTask(
          id: 'tor-fast',
          url: 'magnet:?xt=urn:btih:fedcba9876543210fedcba9876543210fedcba98',
          fileName: 'fast.mkv',
          speed: 500 * 1024,
          time: now.subtract(const Duration(minutes: 10)),
        ),
      ];

      expect(
        DownloadQueueMixin.countEffectiveActiveDownloads(tasks, now: now),
        3,
      );
    });

    test('TorrentService.prioritizeFirstAndLastPieces schedules leading and trailing deadlines', () {
      final fakeNative = FakeTorrentNative();
      TorrentService.setNativeForTesting(fakeNative);

      final smallEdges = TorrentService.computeEdgePieceIndices(4);
      expect(smallEdges.leading, [0]);
      expect(smallEdges.trailing, [3]);

      final largeEdges = TorrentService.computeEdgePieceIndices(200);
      expect(largeEdges.leading, [0, 1, 2, 3]);
      expect(largeEdges.trailing, [196, 197, 198, 199]);

      final scheduled = TorrentService.prioritizeFirstAndLastPieces(
        7,
        totalPieces: 200,
      );
      expect(scheduled, 8);
      final deadlines = fakeNative.pieceDeadlines[7]!;
      expect(deadlines[0], 100);
      expect(deadlines[3], 250);
      expect(deadlines[196], 200);
      expect(deadlines[199], 350);
    });

    test('TrackerManager.refreshPublicTrackers validates, caches, and merges dynamic trackers', () async {
      SharedPreferences.setMockInitialValues({});
      TrackerManager.resetDynamicTrackersForTesting();
      addTearDown(TrackerManager.resetDynamicTrackersForTesting);

      var fetchCount = 0;
      Future<String> mockFetcher(Uri _) async {
        fetchCount++;
        return '''
# Comment line
udp://fresh1.tracker.org:1337/announce
https://fresh2.tracker.org:443/announce
ftp://invalid.tracker.org/announce
not-a-url
udp://fresh1.tracker.org:1337/announce
''';
      }

      final t0 = DateTime(2026, 12, 25, 12, 0);
      final added = await TrackerManager.refreshPublicTrackers(
        fetcher: mockFetcher,
        now: t0,
      );
      expect(added, 2);
      expect(fetchCount, 1);
      expect(
        TrackerManager.effectiveDefaultTrackers,
        containsAll([
          'udp://fresh1.tracker.org:1337/announce',
          'https://fresh2.tracker.org:443/announce',
        ]),
      );

      // Second call within TTL uses cache without re-fetching
      final cachedCount = await TrackerManager.refreshPublicTrackers(
        fetcher: mockFetcher,
        now: t0.add(const Duration(days: 2)),
      );
      expect(cachedCount, 2);
      expect(fetchCount, 1);

      // Call after TTL refreshes from network
      await TrackerManager.refreshPublicTrackers(
        fetcher: mockFetcher,
        now: t0.add(const Duration(days: 8)),
      );
      expect(fetchCount, 2);
    });

    testWidgets('TorrentFilesPanel category filter chips filter by extension', (tester) async {
      final settings = SettingsProvider();

      final files = <Map<String, dynamic>>[
        {'name': 'movie.mkv', 'length': 1024 * 1024 * 500, 'selected': true},
        {'name': 'soundtrack.flac', 'length': 1024 * 1024 * 40, 'selected': true},
        {'name': 'extras.zip', 'length': 1024 * 1024 * 100, 'selected': true},
        {'name': 'readme.pdf', 'length': 1024 * 500, 'selected': true},
        {'name': 'checksum.sha256', 'length': 1024, 'selected': true},
      ];

      await tester.pumpWidget(
        ChangeNotifierProvider<SettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: TorrentFilesPanel(
                  torrentFiles: files,
                  isDark: true,
                  isRtl: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('movie.mkv'), findsOneWidget);
      expect(find.text('extras.zip'), findsOneWidget);

      await tester.tap(find.text('Video'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('movie.mkv'), findsOneWidget);
      expect(find.text('extras.zip'), findsNothing);
      expect(find.text('soundtrack.flac'), findsNothing);

      await tester.tap(find.text('Archives'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('extras.zip'), findsOneWidget);
      expect(find.text('movie.mkv'), findsNothing);

      await tester.tap(find.text('All'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('movie.mkv'), findsOneWidget);
      expect(find.text('extras.zip'), findsOneWidget);
    });
  });
}
