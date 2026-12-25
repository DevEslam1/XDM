import 'package:dmx/core/services/bandwidth_governor.dart';
import 'package:dmx/core/services/power_automation_coordinator.dart';
import 'package:dmx/core/services/remote_api_service.dart';
import 'package:dmx/core/services/rss/rss_feed_service.dart';
import 'package:dmx/core/services/speed_profile_scheduler.dart';
import 'package:dmx/core/services/torrent/torrent_stream_manager.dart';
import 'package:dmx/features/settings/screens/remote_control_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    RemoteApiService.stop();
    RemoteApiService.enabled = false;
  });

  tearDown(() {
    RemoteApiService.stop();
    RemoteApiService.enabled = false;
  });

  test('PowerAutomationCoordinator applies speed profiles and restores fallback',
      () async {
    final scheduler = SpeedProfileScheduler();
    await scheduler.saveProfiles(const [
      SpeedProfile(
        id: 'work',
        name: 'Work Hours',
        startTime: '09:00',
        endTime: '17:00',
        daysOfWeek: {1, 2, 3, 4, 5},
        downloadLimitBps: 500 * 1024,
        uploadLimitBps: 100 * 1024,
      ),
    ]);

    final appliedTorrent = <(int, int)>[];
    final coordinator = PowerAutomationCoordinator(
      getFallbackDownloadBps: () => 2 * 1024 * 1024,
      getFallbackUploadBps: () => 256 * 1024,
      onEnqueueDownload: ({required url, name, savePath, category}) async {},
      speedScheduler: scheduler,
      governor: BandwidthGovernor(),
      applyTorrentLimits: (dl, ul) => appliedTorrent.add((dl, ul)),
    );

    // Monday 10:00 -> active profile wins
    final active = await coordinator.applySpeedProfilesNow(
      now: DateTime(2026, 12, 21, 10, 0),
    );
    expect(active?.activeProfile?.id, 'work');
    expect(active?.downloadLimitBps, 500 * 1024);
    expect(appliedTorrent.last, (500 * 1024, 100 * 1024));

    // Monday 20:00 -> restores fallback
    final fallback = await coordinator.applySpeedProfilesNow(
      now: DateTime(2026, 12, 21, 20, 0),
    );
    expect(fallback?.activeProfile, isNull);
    expect(fallback?.downloadLimitBps, 2 * 1024 * 1024);
    expect(appliedTorrent.last, (2 * 1024 * 1024, 256 * 1024));
    coordinator.dispose();
  });

  test('PowerAutomationCoordinator polls RSS and deduplicates matched items',
      () async {
    final rss = RssFeedService();
    await rss.saveRules(const [
      RssAutoDownloadRule(
        id: 'r1',
        name: 'Linux ISOs',
        feedUrl: 'https://feeds.example.com/linux.xml',
        includeRegex: r'Ubuntu.*24\.04',
        savePath: '/downloads/iso',
      ),
    ]);

    const sampleXml = '''<?xml version="1.0"?>
<rss version="2.0"><channel>
  <item>
    <title>Ubuntu 24.04 LTS Desktop</title>
    <guid>iso-1</guid>
    <enclosure url="magnet:?xt=urn:btih:1111111111111111111111111111111111111111" length="5000000000" type="application/x-bittorrent"/>
  </item>
  <item>
    <title>Fedora 41 Workstation</title>
    <guid>iso-2</guid>
    <enclosure url="magnet:?xt=urn:btih:2222222222222222222222222222222222222222" length="2000000000" type="application/x-bittorrent"/>
  </item>
</channel></rss>''';

    final enqueued = <Map<String, String?>>[];
    final coordinator = PowerAutomationCoordinator(
      getFallbackDownloadBps: () => 0,
      getFallbackUploadBps: () => 0,
      rssService: rss,
      feedFetcher: (_) async => sampleXml,
      onEnqueueDownload: ({required url, name, savePath, category}) async {
        enqueued.add({'url': url, 'name': name, 'savePath': savePath});
      },
    );

    final firstCount = await coordinator.pollRssNow();
    expect(firstCount, 1);
    expect(enqueued.length, 1);
    expect(enqueued.first['name'], 'Ubuntu 24.04 LTS Desktop');
    expect(enqueued.first['savePath'], '/downloads/iso');

    // Second poll skips already-seen GUID
    final secondCount = await coordinator.pollRssNow();
    expect(secondCount, 0);
    expect(enqueued.length, 1);
    coordinator.dispose();
  });

  test('TorrentStreamManager detects streamable media extensions', () {
    expect(TorrentStreamManager.isStreamableMedia('movie.mkv'), isTrue);
    expect(TorrentStreamManager.isStreamableMedia('CLIP.MP4'), isTrue);
    expect(TorrentStreamManager.isStreamableMedia('track.flac'), isTrue);
    expect(TorrentStreamManager.isStreamableMedia('archive.zip'), isFalse);
    expect(TorrentStreamManager.isStreamableMedia('readme.txt'), isFalse);
  });

  testWidgets('RemoteControlScreen renders controls cleanly', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: RemoteControlScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Remote Web UI'), findsOneWidget);
    expect(find.text('STOPPED'), findsOneWidget);
    expect(find.text('Enable Remote Web UI'), findsOneWidget);
    expect(find.text('Allow Wi-Fi / LAN Access'), findsOneWidget);
  });
}
