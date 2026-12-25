import 'package:dmx/features/browser/models/browser_tab.dart';
import 'package:dmx/features/browser/services/ad_blocker_service.dart';
import 'package:dmx/features/browser/services/blob_download_bridge.dart';
import 'package:dmx/features/browser/services/download_interceptor.dart';
import 'package:dmx/features/browser/services/page_intent_classifier.dart';
import 'package:dmx/features/downloads/provider/download_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/test_helpers.dart';

class _MockDownloadProvider extends Mock implements DownloadProvider {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MockDownloadProvider mockProvider;
  late DownloadInterceptor interceptor;
  late BrowserTab activeTab;

  setUp(() {
    setupTestPluginMocks();
    SharedPreferences.setMockInitialValues({});
    mockProvider = _MockDownloadProvider();
    when(() => mockProvider.tasks).thenReturn(const []);
    when(() => mockProvider.lastError).thenReturn(null);
    when(() => mockProvider.addDownload(
          url: any(named: 'url'),
          name: any(named: 'name'),
          category: any(named: 'category'),
          size: any(named: 'size'),
          savePath: any(named: 'savePath'),
          downloadPageUrl: any(named: 'downloadPageUrl'),
          mergedAudioUrl: any(named: 'mergedAudioUrl'),
          audioSize: any(named: 'audioSize'),
          customHeaders: any(named: 'customHeaders'),
        )).thenAnswer((_) async => 'torrent-task-1');

    activeTab = BrowserTab(
      id: 'tab-made2seed',
      url: 'https://made2seed.org/movies/a-simple-wish-1997',
      title: 'A Simple Wish (1997) - Made2Seed',
    );

    interceptor = DownloadInterceptor(
      resolveDownloadProvider: () => mockProvider,
      resolveActiveTab: () => activeTab,
    );
  });

  tearDown(() {
    interceptor.dispose();
  });

  group('Torrent portal (made2seed.org) download flow', () {
    test('classifies direct .torrent links as directDownload (no orphan tab)',
        () {
      final classifier = PageIntentClassifier.instance;
      const torrentUrl =
          'https://made2seed.org/torrent/download/a-simple-wish-1997-1080p.torrent';

      final result = classifier.classify(torrentUrl);

      expect(result.intent, PageIntent.directDownload);
      expect(result.action, PageAction.directDownload);
      expect(result.detectedFileName, 'a-simple-wish-1997-1080p.torrent');
    });

    test('classifies direct .torrent links asynchronously as directDownload',
        () async {
      final classifier = PageIntentClassifier.instance;
      const torrentUrl =
          'https://made2seed.org/torrent/download/a-simple-wish-1997-1080p.torrent';

      final result = await classifier.classifyDirectFileAsync(
        torrentUrl,
        interceptor: interceptor,
        referer: activeTab.url,
      );

      expect(result, isNotNull);
      expect(result!.intent, PageIntent.directDownload);
      expect(result.action, PageAction.directDownload);
    });

    test('classifies magnet links as magnetPage', () {
      final classifier = PageIntentClassifier.instance;
      const magnetUrl =
          'magnet:?xt=urn:btih:0123456789ABCDEF0123456789ABCDEF01234567&dn=A+Simple+Wish+1997+1080p';

      final result = classifier.classify(magnetUrl);

      expect(result.intent, PageIntent.magnetPage);
    });

    test(
        'extensionless URL with application/x-bittorrent appends .torrent and starts as Torrent',
        () async {
      const url = 'https://made2seed.org/torrent/download/ABCDEF1234567890';

      final result = await interceptor.startDirectDownload(
        url,
        mimeType: 'application/x-bittorrent',
        contentLength: 42819,
        downloadPageUrl: activeTab.url,
        userAgent: 'Mozilla/5.0 TestAgent',
      );

      expect(result.status, InterceptDownloadStatus.queued);

      final captured = verify(() => mockProvider.addDownload(
            url: url,
            name: captureAny(named: 'name'),
            category: captureAny(named: 'category'),
            size: captureAny(named: 'size'),
            savePath: any(named: 'savePath'),
            downloadPageUrl: activeTab.url,
            mergedAudioUrl: any(named: 'mergedAudioUrl'),
            audioSize: any(named: 'audioSize'),
            customHeaders: captureAny(named: 'customHeaders'),
          )).captured;

      expect(captured[0], 'ABCDEF1234567890.torrent');
      expect(captured[1], 'Torrent');
      expect(captured[2], 0); // torrent tasks pass size 0 so engine resolves it
      final headers = captured[3] as Map<String, String>?;
      expect(headers, isNotNull);
      expect(headers!['Referer'], activeTab.url);
      expect(headers['User-Agent'], 'Mozilla/5.0 TestAgent');
    });

    test(
        'replaces .bin with .torrent when application/x-bittorrent MIME is received',
        () async {
      const url = 'https://made2seed.org/dl?id=42';

      final result = await interceptor.startDirectDownload(
        url,
        suggestedName: 'download.bin',
        mimeType: 'application/x-bittorrent; charset=binary',
        downloadPageUrl: activeTab.url,
      );

      expect(result.status, InterceptDownloadStatus.queued);

      final capturedName = verify(() => mockProvider.addDownload(
            url: url,
            name: captureAny(named: 'name'),
            category: 'Torrent',
            size: 0,
            savePath: any(named: 'savePath'),
            downloadPageUrl: activeTab.url,
            mergedAudioUrl: any(named: 'mergedAudioUrl'),
            audioSize: any(named: 'audioSize'),
            customHeaders: any(named: 'customHeaders'),
          )).captured.single as String;

      expect(capturedName, 'download.torrent');
    });

    test('BlobDownloadBridge maps application/x-bittorrent to .torrent', () {
      final resolved = BlobDownloadBridge.resolveFileName(
        suggestedName: 'A_Simple_Wish_1997',
        mimeType: 'application/x-bittorrent',
      );
      expect(resolved, 'A_Simple_Wish_1997.torrent');

      final fallback = BlobDownloadBridge.resolveFileName(
        mimeType: 'application/x-bittorrent; charset=utf-8',
      );
      expect(fallback.endsWith('.torrent'), isTrue);
    });
  });

  group('1337x torrent portal mirrors, popunders & click-hijack protection', () {
    test('AdBlockerService protects 1337x torrent cache mirrors', () {
      expect(
        AdBlockerService.isLikelyDownloadUrl(
          'https://itorrents.org/torrent/0123456789ABCDEF0123456789ABCDEF01234567.torrent',
        ),
        isTrue,
      );
      expect(
        AdBlockerService.isLikelyDownloadUrl(
          'https://torrage.info/torrent.php?h=0123456789ABCDEF0123456789ABCDEF01234567',
        ),
        isTrue,
      );
      expect(
        AdBlockerService.isLikelyDownloadUrl(
          'https://btcache.me/torrent/0123456789ABCDEF0123456789ABCDEF01234567',
        ),
        isTrue,
      );
    });

    test('AdBlockerService blocks active 1337x popunder & click-hijack networks',
        () {
      final adBlocker = AdBlockerService.instance;
      adBlocker.setEnabled(true);
      const pageUrl = 'https://1337x.to/torrent/1234567/sample-release/';
      for (final adUrl in [
        'https://a.realsrv.com/pop.php?idzone=123',
        'https://a.magsrv.com/ad-provider.js',
        'https://tsyndicate.com/api/v1/direct/abc',
        'https://acscdn.com/script/aclib.js',
        'https://onclickperformance.com/afu.php?zoneid=999',
        'https://highperformanceformat.com/invoke.js',
      ]) {
        expect(
          adBlocker.shouldBlockUrl(adUrl, pageUrl: pageUrl),
          isTrue,
          reason: 'Expected $adUrl to be blocked on 1337x',
        );
      }
    });

    test(
        'PageIntentClassifier allows 1337x mirror clicks and flags popunder domains',
        () {
      final classifier = PageIntentClassifier.instance;
      const pageUrl = 'https://1337x.to/torrent/1234567/sample-release/';

      final torrage = classifier.classifyWithContext(
        currentUrl: pageUrl,
        targetUrl:
            'https://torrage.info/torrent.php?h=0123456789ABCDEF0123456789ABCDEF01234567',
        isUserInitiated: true,
        isFromClick: true,
      );
      expect(torrage.intent, isNot(PageIntent.adPage));

      final btcache = classifier.classifyWithContext(
        currentUrl: pageUrl,
        targetUrl:
            'https://btcache.me/torrent/0123456789ABCDEF0123456789ABCDEF01234567',
        isUserInitiated: true,
        isFromClick: true,
      );
      expect(btcache.intent, isNot(PageIntent.adPage));

      final popunder = classifier.classify('https://a.realsrv.com/pop?z=1');
      expect(popunder.intent, PageIntent.adPage);
    });

    test('dynamicAdBlockJs includes invisible click-hijack overlay neutralizer',
        () {
      expect(
        AdBlockerService.dynamicAdBlockJs,
        contains('neutralizeClickHijackOverlays'),
      );
      expect(
        AdBlockerService.dynamicAdBlockJs,
        contains('pointer-events'),
      );
    });
  });
}
