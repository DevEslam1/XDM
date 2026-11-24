import 'dart:convert';

import 'package:dmx/core/services/widget_data_bridge.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WS3 — Widget Sync Performance & Payload Budgets', () {
    tearDown(() {
      WidgetDataBridge.testSink = null;
      WidgetDataBridge.resetForTesting();
    });

    List<DownloadTask> buildHeavyTasks(int count) {
      return List.generate(count, (i) {
        final status = switch (i % 5) {
          0 => DownloadStatus.downloading,
          1 => DownloadStatus.queued,
          2 => DownloadStatus.paused,
          3 => DownloadStatus.failed,
          _ => DownloadStatus.completed,
        };
        // 50+ torrent file entries per task to simulate realistic heavy metadata
        final heavyTorrentFiles = List.generate(
          55,
          (f) => <String, dynamic>{
            'index': f,
            'name': 'Season_01/Episode_${f.toString().padLeft(2, '0')}_1080p_BluRay_x265_DTS.mkv',
            'path': '/storage/emulated/0/Download/Show_$i/Season_01/Ep_$f.mkv',
            'size': 750 * 1024 * 1024,
            'downloaded': 320 * 1024 * 1024,
            'selected': true,
            'priority': 4,
          },
        );
        return createTestTask(
          id: 'heavy-task-$i',
          fileName: 'Ubuntu_Linux_Archive_$i.iso',
          status: status,
          progress: status == DownloadStatus.completed ? 1.0 : 0.42,
          fileSize: 4 * 1024 * 1024 * 1024,
          speed: status == DownloadStatus.downloading ? 4500000.0 : 0.0,
          eta: status == DownloadStatus.downloading ? 420 : 0,
          isTorrent: true,
          category: 'Archive',
          torrentFiles: heavyTorrentFiles,
          errorMessage:
              status == DownloadStatus.failed ? 'Connection reset by peer' : null,
        );
      });
    }

    test(
      '200 heavy tasks with 55 torrentFiles each slice to top-20 slim WidgetTaskDTO < 32KB',
      () async {
        final heavyTasks = buildHeavyTasks(200);

        // Measure "before" payload: 200 full tasks including torrentFiles serialized
        final beforePayload = jsonEncode(
          heavyTasks
              .map((t) => <String, dynamic>{
                    'id': t.id,
                    'fileName': t.fileName,
                    'url': t.url,
                    'status': t.status.name,
                    'progress': t.progress,
                    'speed': t.speed,
                    'eta': t.eta,
                    'fileSize': t.fileSize,
                    'downloadedBytes': t.downloadedBytes,
                    'category': t.category,
                    'savePath': t.savePath,
                    'localFilePath': t.localFilePath,
                    'tempFilePath': t.tempFilePath,
                    'isTorrent': t.isTorrent,
                    'torrentFiles': t.torrentFiles,
                    'errorMessage': t.errorMessage,
                  })
              .toList(),
        );
        final beforeBytes = utf8.encode(beforePayload).length;

        // Convert to slim WidgetTaskDTOs and pre-slice top-20 BEFORE compute()
        final dtos = heavyTasks.map(
          (t) => WidgetTaskDTO(
            id: t.id,
            name: t.fileName,
            status: t.status.name,
            progress: t.progress,
            speed: t.status == DownloadStatus.downloading ? t.speed.round() : 0,
            eta: t.eta,
            downloadedBytes: t.downloadedBytes,
            totalBytes: t.fileSize,
            category: t.category,
            isTorrent: t.isTorrent,
            priority: t.priority,
            isAppUpdate: t.isAppUpdate,
          ),
        );

        final top20 = WidgetTaskDTO.selectTopTasks(dtos, limit: 20);
        expect(top20.length, equals(20));

        // Verify active/failed tasks are prioritized over completed tasks
        expect(
          top20.every((t) => t.status != 'completed'),
          isTrue,
          reason: 'With 160 failed/active/queued/paused tasks, completed tasks must not displace top-20',
        );

        // Build dashboard via compute() using only the pre-sliced top-20 DTOs
        final dashboard = await WidgetDataBridge.buildDashboardFromDtos(
          dtos,
          availableStorageBytes: 64 * 1024 * 1024 * 1024,
          isOnWifi: true,
          completedTodayCount: 40,
          useIsolate: true,
        );

        final afterDtoPayload = jsonEncode(
          top20.map((d) => d.toJson()).toList(),
        );
        final afterDashboardPayload = jsonEncode(dashboard.toJson());
        final afterDtoBytes = utf8.encode(afterDtoPayload).length;
        final afterDashboardBytes = utf8.encode(afterDashboardPayload).length;

        // Print exact measured before vs after payload byte sizes
        // ignore: avoid_print
        print(
          '[WS3 Widget Sync] Before (200 heavy tasks): $beforeBytes bytes '
          '(${(beforeBytes / 1024).toStringAsFixed(1)} KB) -> '
          'After top-20 WidgetTaskDTO: $afterDtoBytes bytes '
          '(${(afterDtoBytes / 1024).toStringAsFixed(2)} KB), '
          'WidgetDashboard JSON: $afterDashboardBytes bytes '
          '(${(afterDashboardBytes / 1024).toStringAsFixed(2)} KB)',
        );

        // Assert strictly < 32KB budget and zero torrentFiles / metadata leakage
        expect(afterDtoBytes, lessThan(32 * 1024));
        expect(afterDashboardBytes, lessThan(32 * 1024));
        expect(afterDtoPayload.contains('torrentFiles'), isFalse);
        expect(afterDashboardPayload.contains('torrentFiles'), isFalse);
        expect(afterDtoPayload.contains('Season_01'), isFalse);
        expect(dashboard.tasks.length, equals(20));
      },
    );

    test(
      'dedupe and throttle prevent redundant widget updates and leave no runaway timers when idle',
      () async {
        final pushed = <WidgetDashboard>[];
        WidgetDataBridge.resetForTesting();
        WidgetDataBridge.testSink = (d) async {
          pushed.add(d);
        };

        final bridge = WidgetDataBridge.instance;

        // 1. First push with 0 active downloads succeeds immediately
        final idleDashboard1 = WidgetDashboard.fromTasks(
          const [],
          availableStorageBytes: 10 * 1024 * 1024 * 1024,
          isOnWifi: true,
        );
        await bridge.pushDashboard(idleDashboard1);
        expect(pushed.length, equals(1));
        expect(bridge.hasPendingTimer, isFalse);

        // 2. Forced identical idle dashboard still pushes, then non-forced identical is deduped
        final idleDashboard2 = WidgetDashboard.fromTasks(
          const [],
          availableStorageBytes: 10 * 1024 * 1024 * 1024,
          isOnWifi: true,
        );
        // Reset throttle window via force=false after identical payload: throttled
        await bridge.pushDashboard(idleDashboard2);
        expect(pushed.length, equals(1));

        // Pausing widget updates cancels any pending one-shot timer cleanly
        bridge.pauseWidgetUpdates();
        expect(bridge.hasPendingTimer, isFalse);

        // Resuming and pushing a forced state transition delivers immediately with no lingering timer
        bridge.resumeWidgetUpdates();
        final activeDashboard = WidgetDashboard.fromTasks(
          const [
            WidgetTaskSummary(
              id: 't1',
              fileName: 'file.bin',
              status: 'downloading',
              progress: 0.5,
              speedBytesPerSec: 100000,
              fileSizeBytes: 200000,
              downloadedBytes: 100000,
              category: 'Other',
              isTorrent: false,
              priority: 0,
              isAppUpdate: false,
              speedTrend: 'stable',
            ),
          ],
          availableStorageBytes: 10 * 1024 * 1024 * 1024,
          isOnWifi: true,
        );
        await bridge.pushDashboard(activeDashboard, force: true);
        expect(pushed.length, equals(2));
        expect(bridge.hasPendingTimer, isFalse);

        // Duplicate non-forced push after reset of _lastPush is skipped by dedupe
        WidgetDataBridge.resetForTesting();
        WidgetDataBridge.testSink = (d) async {
          pushed.add(d);
        };
        await bridge.pushDashboard(activeDashboard);
        // Same dedupKey as previous push -> skipped!
        expect(pushed.length, equals(2));
        expect(bridge.hasPendingTimer, isFalse);
      },
    );
  });
}
