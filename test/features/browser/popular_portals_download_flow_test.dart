import 'package:dmx/core/services/redirect_guard.dart';
import 'package:dmx/core/services/site_intelligence/site_registry.dart';
import 'package:dmx/core/utils/url_utils.dart';
import 'package:dmx/features/browser/services/ad_blocker_service.dart';
import 'package:dmx/features/browser/services/adblock_filter_updater.dart';
import 'package:dmx/features/browser/services/browser_detector.dart';
import 'package:dmx/features/browser/services/download_interceptor.dart';
import 'package:dmx/features/browser/services/filter_line_parser.dart';
import 'package:dmx/features/browser/services/page_intent_classifier.dart';
import 'package:dmx/features/browser/services/script_injector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
  });

  group('Popular torrent portals (YTS, Nyaa, TPB, TorrentGalaxy, FitGirl)', () {
    test('detects extensionless YTS and torrent cache mirror URLs as torrents', () {
      const urls = [
        'https://yts.mx/torrent/download/ABCDEF0123456789ABCDEF0123456789ABCDEF01',
        'https://yts.lt/torrent/download/ABCDEF0123456789ABCDEF0123456789ABCDEF01',
        'https://torrage.info/torrent.php?h=ABCDEF0123456789ABCDEF0123456789ABCDEF01',
        'https://btcache.me/torrent/ABCDEF0123456789ABCDEF0123456789ABCDEF01',
        'https://watercache.nanobytes.org/get/ABCDEF0123456789ABCDEF0123456789ABCDEF01/Movie',
        'https://zoink.ch/torrent/ABCDEF0123456789ABCDEF0123456789ABCDEF01.torrent',
        'https://torcache.net/torrent/ABCDEF0123456789ABCDEF0123456789ABCDEF01.torrent',
      ];
      for (final url in urls) {
        final detected = BrowserDetector.detect(url);
        expect(detected, isNotNull, reason: 'Should detect $url');
        expect(detected!.kind, DetectedMediaKind.torrent, reason: url);
        expect(detected.confidence, DetectionConfidence.high, reason: url);
        expect(AdBlockerService.isLikelyDownloadUrl(url), isTrue, reason: url);
      }
    });

    test('UrlValidator accepts tracker-heavy FitGirl/YTS magnet URIs > 2048 chars', () {
      final trackers = List.generate(
        40,
        (i) => '&tr=udp%3A%2F%2Ftracker$i.opentrackr.org%3A1337%2Fannounce',
      ).join();
      final longMagnet =
          'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=FitGirl+Repack$trackers';
      expect(longMagnet.length, greaterThan(UrlValidator.maxUrlLength));
      expect(UrlValidator.isValid(longMagnet), isTrue);
      // Regular HTTP URLs still respect the 2048 cap.
      final longHttp = 'https://example.com/${'a' * 2100}';
      expect(UrlValidator.isValid(longHttp), isFalse);
    });

    test('AdBlockerService antiDetectJs and dynamicDomainsJson include active popunder networks', () {
      final adBlocker = AdBlockerService.instance;
      adBlocker.setEnabled(true);
      expect(adBlocker.antiDetectJs, contains('realsrv.com'));
      expect(adBlocker.antiDetectJs, contains('exosrv.com'));
      expect(adBlocker.antiDetectJs, contains('monetag.com'));
      expect(adBlocker.dynamicDomainsJson, contains('realsrv.com'));
      expect(adBlocker.dynamicDomainsJson, contains('profitablecpmrate.com'));
      expect(
        adBlocker.shouldBlockUrl('https://cdn.monetag.com/tag.min.js'),
        isTrue,
      );
      expect(
        adBlocker.shouldBlockUrl('https://a.exosrv.com/pop.js'),
        isTrue,
      );
      expect(ScriptInjector.kWindowOpenDefuserJs, contains('__xdmDynamicAdDomains'));
    });

    test('SiteRegistry includes YTS, Nyaa, TPB API, Ext.to, Knaben, and FitGirl mirrors', () {
      for (final domain in [
        'yts.lt',
        'nyaa.land',
        'apibay.org',
        'ext.to',
        'knaben.org',
        'fuckingfast.co',
        'datanodes.to',
        'multiup.io',
        'rutor.info',
      ]) {
        expect(SiteRegistry.registry.containsKey(domain), isTrue, reason: domain);
      }
    });
  });

  group('Direct file-hosters (MediaFire, Gofile, Pixeldrain, Buzzheavier, 1Fichier, SourceForge)', () {
    test('FilterLineParser protects buzzheavier.com and 1fichier.com from global adblock rules', () {
      final result = FilterLineParser.parse([
        '||buzzheavier.com^',
        '||1fichier.com^',
        '||apkpure.net^',
        '||uptodown.net^',
        '||bad-popunder.example^',
      ], FilterType.ads);
      expect(result.blocked.contains('buzzheavier.com'), isFalse);
      expect(result.blocked.contains('1fichier.com'), isFalse);
      expect(result.blocked.contains('apkpure.net'), isFalse);
      expect(result.blocked.contains('uptodown.net'), isFalse);
      expect(result.blocked.contains('bad-popunder.example'), isTrue);
    });

    test('ContentCheckResult.suggestedFileName decodes %20 and strips path traversal', () {
      const check = ContentCheckResult(
        finalUrl: 'https://download1234.mediafire.com/abc/My%20Archive.zip',
        contentType: 'application/zip',
        contentDisposition: 'attachment; filename="../My%20Archive%20(1).zip"',
      );
      expect(check.suggestedFileName, 'My Archive (1).zip');
    });

    test('RedirectGuard allows single SourceForge mirror failover retry without loop-block', () async {
      final guard = RedirectGuard();
      const sfUrl = 'https://downloads.sourceforge.net/project/demo/app.zip';
      final first = await guard.evaluate(
        tabId: 'sf_tab',
        navigatingTo: sfUrl,
        hasGesture: false,
      );
      expect(first.decision, isNot(RedirectDecision.block));
      final retry = await guard.evaluate(
        tabId: 'sf_tab',
        navigatingTo: sfUrl,
        hasGesture: false,
      );
      expect(retry.decision, isNot(RedirectDecision.block));
      // A third identical hit still trips loop-guard.
      final third = await guard.evaluate(
        tabId: 'sf_tab',
        navigatingTo: sfUrl,
        hasGesture: false,
      );
      expect(third.decision, RedirectDecision.block);
    });

    test('SiteRegistry configures Gofile, Pixeldrain, Buzzheavier, and 1Fichier properly', () {
      expect(SiteRegistry.registry['gofile.io']?.requiresCookies, isTrue);
      expect(SiteRegistry.registry['1fichier.com']?.requiresCookies, isTrue);
      expect(SiteRegistry.registry['pixeldrain.com'], isNotNull);
      expect(SiteRegistry.registry['buzzheavier.com'], isNotNull);
    });
  });

  group('APK, software & shortlink portals (APKMirror, APKPure, Uptodown, Softpedia, FileCR)', () {
    test('AdBlockerService protects APKPure /b/APK/, /b/XAPK/ and Uptodown /dwn/ endpoints', () {
      expect(
        AdBlockerService.isLikelyDownloadUrl(
          'https://d.apkpure.com/b/APK/com.example.app?version=latest',
        ),
        isTrue,
      );
      expect(
        AdBlockerService.isLikelyDownloadUrl(
          'https://d.apkpure.com/b/XAPK/com.example.game?version=latest',
        ),
        isTrue,
      );
      expect(
        AdBlockerService.isLikelyDownloadUrl(
          'https://dw.uptodown.net/dwn/abc123opaqueToken',
        ),
        isTrue,
      );
    });

    test('BrowserDetector treats Softpedia .shtml as webpage and FileCrypt .dlc as archive', () {
      expect(
        BrowserDetector.detect('https://www.softpedia.com/get/System/App.shtml'),
        isNull,
      );
      final dlc = BrowserDetector.detect('https://filecrypt.cc/container/demo.dlc');
      expect(dlc, isNotNull);
      expect(dlc!.kind, DetectedMediaKind.archive);
    });

    test('PageIntentClassifier allows cross-site clicks to APKPure.net, Uptodown.net, and FitGirl mirrors', () {
      final classifier = PageIntentClassifier.instance;
      for (final target in [
        'https://d.apkpure.com/b/APK/com.demo.app?version=latest',
        'https://dw.uptodown.net/dwn/token123',
        'https://buzzheavier.com/abc123',
        'https://fuckingfast.co/dl/part1',
      ]) {
        final res = classifier.classifyWithContext(
          currentUrl: 'https://fitgirl-repacks.site/game/',
          targetUrl: target,
          isUserInitiated: true,
          isFromClick: true,
        );
        expect(res.intent, isNot(PageIntent.adPage), reason: target);
      }
    });
  });
}
