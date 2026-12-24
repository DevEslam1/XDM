import 'package:dmx/core/services/engine/torrent_download_handler.dart';
import 'package:dmx/core/services/engine/torrent_file_normalizer.dart';
import 'package:dmx/core/services/torrent/native_torrent_pump.dart';
import 'package:dmx/core/utils/file_utils.dart';
import 'package:dmx/features/details/widgets/torrent_files_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('TorrentFileSpeedTracker (multi-file per-file speed)', () {
    test('computes distinct EMA-smoothed speeds per file and zeroes skipped/paused', () {
      final tracker = TorrentFileSpeedTracker();
      const torrentId = 42;
      const priorities = [4, 4, 4, 0]; // File 3 is skipped

      // Tick 0: baseline at t=10s
      final t0 = tracker.update(
        torrentId,
        [10 * 1024 * 1024, 1 * 1024 * 1024, 5 * 1024 * 1024, 0],
        isPaused: false,
        filePriorities: priorities,
        nowUs: 10 * 1000000,
      );
      expect(t0, [0.0, 0.0, 0.0, 0.0]);

      // Tick 1: t=11s (+1.0s)
      // File 0: +2 MB -> 2 MB/s
      // File 1: +256 KB -> 256 KB/s
      // File 2: +0 -> 0 B/s (complete / idle)
      // File 3: +64 KB boundary leak while priority==0 -> MUST be 0.0
      final t1 = tracker.update(
        torrentId,
        [
          12 * 1024 * 1024,
          1 * 1024 * 1024 + 256 * 1024,
          5 * 1024 * 1024,
          64 * 1024,
        ],
        isPaused: false,
        filePriorities: priorities,
        nowUs: 11 * 1000000,
      );
      expect(t1[0], closeTo(2 * 1024 * 1024, 1.0));
      expect(t1[1], closeTo(256 * 1024, 1.0));
      expect(t1[2], 0.0);
      expect(t1[3], 0.0);

      // Tick 2: t=12s (+1.0s)
      // File 0 slows to +1 MB/s -> EMA = 0.35*1MB + 0.65*2MB = 1.65 MB/s
      // File 1 speeds up to +512 KB/s -> EMA = 0.35*512KB + 0.65*256KB = 345.6 KB/s
      final t2 = tracker.update(
        torrentId,
        [
          13 * 1024 * 1024,
          1 * 1024 * 1024 + 768 * 1024,
          5 * 1024 * 1024,
          64 * 1024,
        ],
        isPaused: false,
        filePriorities: priorities,
        nowUs: 12 * 1000000,
      );
      expect(t2[0], closeTo(1.65 * 1024 * 1024, 10.0));
      expect(t2[1], closeTo(345.6 * 1024, 10.0));
      expect(t2[2], 0.0);
      expect(t2[3], 0.0);

      // Tick 3: paused -> all speeds drop to 0.0 immediately
      final t3 = tracker.update(
        torrentId,
        [
          13 * 1024 * 1024,
          1 * 1024 * 1024 + 768 * 1024,
          5 * 1024 * 1024,
          64 * 1024,
        ],
        isPaused: true,
        filePriorities: priorities,
        nowUs: 13 * 1000000,
      );
      expect(t3, [0.0, 0.0, 0.0, 0.0]);

      tracker.remove(torrentId);
    });
  });

  group('Change detection & normalization for per-file speed', () {
    test('TorrentFileNormalizer preserves active speed and zeroes completed/skipped', () {
      final result = TorrentFileNormalizer.normalizeTorrentFileList([
        {
          'name': 'Season1/ep01.mkv',
          'length': 100 * 1024 * 1024,
          'downloadedBytes': 80 * 1024 * 1024,
          'speed': 1.5 * 1024 * 1024,
          'selected': true,
          'priority': 4,
          'progressEstimated': false,
        },
        {
          'name': 'Season1/ep02.mkv',
          'length': 100 * 1024 * 1024,
          'downloadedBytes': 100 * 1024 * 1024,
          'speed': 500 * 1024.0,
          'selected': true,
          'priority': 4,
          'progressEstimated': false,
        },
        {
          'name': 'Season1/bonus.mkv',
          'length': 50 * 1024 * 1024,
          'downloadedBytes': 1024 * 1024,
          'speed': 200 * 1024.0,
          'selected': false,
          'priority': 0,
          'progressEstimated': false,
        },
      ]);

      expect(result.normalizedFiles[0]['speed'], closeTo(1.5 * 1024 * 1024, 1.0));
      expect(result.normalizedFiles[0]['progress'], closeTo(0.8, 0.0001));
      expect(result.normalizedFiles[1]['isComplete'], isTrue);
      expect(result.normalizedFiles[1]['speed'], 0.0);
      expect(result.normalizedFiles[2]['downloadedBytes'], 0);
      expect(result.normalizedFiles[2]['speed'], 0.0);
    });

    test('TorrentFileSnapshot and computeFileListHash detect speed-only changes', () {
      final filesA = [
        {
          'name': 'movie.mkv',
          'length': 1000000,
          'downloadedBytes': 500000,
          'speed': 100000.0,
          'selected': true,
          'priority': 4,
          'isComplete': false,
          'progressEstimated': false,
        },
      ];
      final filesB = [
        {
          'name': 'movie.mkv',
          'length': 1000000,
          'downloadedBytes': 500000,
          'speed': 450000.0,
          'selected': true,
          'priority': 4,
          'isComplete': false,
          'progressEstimated': false,
        },
      ];

      final snapA = TorrentFileSnapshot(filesA);
      final snapB = TorrentFileSnapshot(filesB);
      expect(snapA == snapB, isFalse);
      expect(
        TorrentFileNormalizer.computeFileListHash(filesA),
        isNot(TorrentFileNormalizer.computeFileListHash(filesB)),
      );
    });
  });

  group('TorrentFilesPanel multi-file Details UI', () {
    testWidgets('renders distinct per-file percentages, per-file speeds, and folder aggregate speed',
        (tester) async {
      const double speedA = 1.5 * 1024 * 1024; // 1.5 MB/s
      const double speedB = 420 * 1024.0; // 420 KB/s
      const double folderSpeed = speedA + speedB;

      final multiFiles = <Map<String, dynamic>>[
        {
          'name': 'Bundle/video.mkv',
          'length': 100 * 1024 * 1024,
          'downloadedBytes': 80 * 1024 * 1024,
          'progress': 0.80,
          'speed': speedA,
          'selected': true,
          'priority': 4,
          'isComplete': false,
          'progressEstimated': false,
        },
        {
          'name': 'Bundle/audio.flac',
          'length': 40 * 1024 * 1024,
          'downloadedBytes': 10 * 1024 * 1024,
          'progress': 0.25,
          'speed': speedB,
          'selected': true,
          'priority': 4,
          'isComplete': false,
          'progressEstimated': false,
        },
        {
          'name': 'Bundle/readme.txt',
          'length': 1024 * 1024,
          'downloadedBytes': 1024 * 1024,
          'progress': 1.0,
          'speed': 0.0,
          'selected': true,
          'priority': 4,
          'isComplete': true,
          'progressEstimated': false,
        },
        {
          'name': 'Bundle/extras.zip',
          'length': 50 * 1024 * 1024,
          'downloadedBytes': 0,
          'progress': 0.0,
          'speed': 0.0,
          'selected': false,
          'priority': 0,
          'isComplete': false,
          'progressEstimated': false,
        },
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: TorrentFilesPanel(
                torrentFiles: multiFiles,
                isDark: true,
                isRtl: false,
                isDownloading: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Distinct per-file percentages
      expect(find.text('80.0%'), findsOneWidget);
      expect(find.text('25.0%'), findsOneWidget);
      expect(find.text('100.0%'), findsOneWidget);
      expect(find.text('Skipped'), findsOneWidget);

      // Distinct per-file speeds + aggregated folder speed
      expect(find.text('${formatBytes(speedA)}/s'), findsOneWidget);
      expect(find.text('${formatBytes(speedB)}/s'), findsOneWidget);
      expect(find.text('${formatBytes(folderSpeed)}/s'), findsOneWidget);

      // When paused (isDownloading: false), speeds are hidden
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: TorrentFilesPanel(
                torrentFiles: multiFiles,
                isDark: true,
                isRtl: false,
                isDownloading: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('${formatBytes(speedA)}/s'), findsNothing);
      expect(find.text('${formatBytes(speedB)}/s'), findsNothing);
      expect(find.text('${formatBytes(folderSpeed)}/s'), findsNothing);
      // Percentages still visible when paused
      expect(find.text('80.0%'), findsOneWidget);
      expect(find.text('25.0%'), findsOneWidget);
      expect(find.text('100.0%'), findsOneWidget);
    });
  });
}
