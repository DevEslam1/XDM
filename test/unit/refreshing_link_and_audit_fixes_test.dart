import 'package:dmx/core/services/database/app_database.dart';
import 'package:dmx/core/services/database/repositories/task_companion_converter.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:dmx/features/downloads/widgets/download_card.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_helpers.dart';

void main() {
  group('Refreshing link stuck-state regression fixes', () {
    testWidgets(
      'DownloadCard never shows "Refreshing link…" when task is already failed',
      (tester) async {
        final failedExpired = createTestTask(
          id: 'liteapks-403',
          fileName: 'Alight Motion v5.0.280 (Premium).apk',
          url:
              'https://download.liteapks.dev/Alight%20Motion/Alight%20Motion%20v5.0.280%20(Premium).apk?token=TVRjNU9ERTFPVEl3TVE9PQ%3D%3D',
          status: DownloadStatus.failed,
          errorMessage: 'Link expired or blocked',
        ).copyWith(
          cycleState: CycleState.updatingLinks,
          pauseReason: PauseReason.urlExpired,
        );

        await tester.pumpWidget(createTestApp(
          child: DownloadCard(task: failedExpired),
        ));
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.text('Refreshing link…'), findsNothing);
        expect(find.text('Link expired — tap to refresh'), findsOneWidget);
      },
    );

    test(
      'TaskCompanionConverter.isInterruptedActiveRow returns false for failed rows even with updatingLinks cycleState',
      () {
        final now = DateTime.now().millisecondsSinceEpoch;
        final row = DbDownloadTask(
          id: 'failed-updating',
          url: 'https://download.liteapks.dev/test.apk?token=abc',
          fileName: 'test.apk',
          savePath: '/tmp',
          localFilePath: '/tmp/test.apk',
          tempFilePath: '/tmp/test.apk.part',
          fileSize: 0,
          downloadedBytes: 0,
          status: DownloadStatus.failed.name,
          category: 'Apps',
          createdAt: now,
          updatedAt: now,
          threadCount: 4,
          speed: 0,
          priority: 0,
          queueOrder: 0,
          supportsResume: false,
          speedLimitKbps: 0,
          isCancelled: false,
          pausedByUser: false,
          videoStreamSize: 0,
          audioSize: 0,
          audioDownloadedBytes: 0,
          audioProgress: 0,
          uploadedBytes: 0,
          seedingEnabled: false,
          seedingLimited: false,
          seedingLimitKbps: 0,
          isAppUpdate: false,
          cycleState: CycleState.updatingLinks.name,
        );

        expect(TaskCompanionConverter.isInterruptedActiveRow(row), isFalse);
      },
    );

    test('Unknown-size magnet torrent displays em-dash instead of 0.0%', () {
      final magnet = createTestTask(
        id: 'magnet-meta',
        url: 'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
        category: 'Torrent',
        fileSize: 0,
        downloadedBytes: 0,
        status: DownloadStatus.downloading,
      );

      expect(magnet.progressPercentString, '—');
    });

    test('SettingsProvider retryDelaySeconds default matches 10s', () {
      final settings = SettingsProvider();
      expect(settings.retryDelaySeconds, 10);
    });
  });
}
