import 'package:dmx/features/browser/services/ad_blocker_service.dart';
import 'package:dmx/features/browser/services/browser_detector.dart';
import 'package:dmx/features/browser/services/download_interceptor.dart';
import 'package:dmx/features/browser/services/page_intent_classifier.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AdBlockerService.buildBlockedResponse (anti-adblock bait surrogate)', () {
    test('returns 200 2x2 transparent PNG for Google simgad bait without extension', () {
      final resp = AdBlockerService.buildBlockedResponse(
        'https://tpc.googlesyndication.com/simgad/14285719283746501234',
      );
      expect(resp.statusCode, 200);
      expect(resp.contentType, 'image/png');
      expect(resp.data, isNotNull);
      expect(resp.data!.length, 68);
      // Verify PNG magic signature
      expect(resp.data!.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    });

    test('returns 200 2x2 transparent PNG when Accept header starts with image/', () {
      final resp = AdBlockerService.buildBlockedResponse(
        'https://ad.example.net/pixel/beacon',
        requestHeaders: {'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8'},
      );
      expect(resp.statusCode, 200);
      expect(resp.contentType, 'image/png');
      expect(resp.data, AdBlockerService.transparent2x2PngBytes);
    });

    test('returns 200 image/svg+xml for blocked SVG ad assets', () {
      final resp = AdBlockerService.buildBlockedResponse(
        'https://ads.example.net/banner.svg',
      );
      expect(resp.statusCode, 200);
      expect(resp.contentType, 'image/svg+xml');
      expect(String.fromCharCodes(resp.data!), contains('<svg'));
    });

    test('returns 200 empty JS/CSS and 403 for non-image tracking requests', () {
      final js = AdBlockerService.buildBlockedResponse('https://ads.example.net/tag.js');
      expect(js.statusCode, 200);
      expect(js.contentType, 'application/javascript');

      final css = AdBlockerService.buildBlockedResponse('https://ads.example.net/ad.css');
      expect(css.statusCode, 200);
      expect(css.contentType, 'text/css');

      final xhr = AdBlockerService.buildBlockedResponse('https://ads.example.net/collect');
      expect(xhr.statusCode, 403);
      expect(xhr.contentType, 'text/plain');
    });
  });

  group('APK portal download flow (a2zapk & Android package formats)', () {
    test('treats a2zapk HTML landing and /dload/ pages as normal pages, not downloads', () {
      expect(
        BrowserDetector.detect('https://a2zapk.io/1278298-capcut-video-editor/'),
        isNull,
      );
      expect(
        BrowserDetector.detect('https://a2zapk.dev/dload/1278298/'),
        isNull,
      );
      expect(
        BrowserDetector.detect('https://a2zapk.dev/dload/1278298/file/'),
        isNull,
      );
      expect(
        BrowserDetector.detect('https://a2zapk.dev/dload/1278298/file/?download=1'),
        isNull,
      );
    });

    test('detects direct APK, XAPK, APKS, APKM, and OBB binaries with high confidence', () {
      final apk = BrowserDetector.detect(
        'https://dl.a2zapk.dev/files/CapCut%2020.7.0%20(Premium).apk',
      );
      expect(apk, isNotNull);
      expect(apk!.kind, DetectedMediaKind.executable);
      expect(apk.confidence, DetectionConfidence.high);

      for (final ext in ['.xapk', '.apks', '.apkm']) {
        final d = BrowserDetector.detect('https://cdn.example.com/pkg/app$ext');
        expect(d, isNotNull, reason: 'Expected $ext to be detected');
        expect(d!.kind, DetectedMediaKind.executable);
        expect(d.confidence, DetectionConfidence.high);
        expect(BrowserDetector.isAutoDownloadable('https://cdn.example.com/pkg/app$ext'), isTrue);
      }

      final obb = BrowserDetector.detect(
        'https://cdn.example.com/obb/main.100.com.game.obb',
      );
      expect(obb, isNotNull);
      expect(obb!.kind, DetectedMediaKind.archive);
      expect(obb.confidence, DetectionConfidence.high);
      expect(BrowserDetector.isAutoDownloadable('https://cdn.example.com/obb/main.100.com.game.obb'), isTrue);
    });

    test('AdBlockerService.isLikelyDownloadUrl protects /dload/ and Android package extensions', () {
      expect(AdBlockerService.isLikelyDownloadUrl('https://a2zapk.dev/dload/1278298/file/'), isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://cdn.example.com/app.xapk'), isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://cdn.example.com/app.apks'), isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://cdn.example.com/app.apkm'), isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://cdn.example.com/main.obb'), isTrue);
    });

    test('PageIntentClassifier allows cross-domain APK portal & mirror clicks and intercepts direct APK', () {
      final classifier = PageIntentClassifier.instance;
      final nav = classifier.classifyWithContext(
        currentUrl: 'https://a2zapk.io/1278298-capcut/',
        targetUrl: 'https://a2zapk.dev/dload/1278298/',
        isUserInitiated: true,
        isFromClick: true,
      );
      expect(nav.action, PageAction.openSameTab);

      final dl = classifier.classifyWithContext(
        currentUrl: 'https://a2zapk.dev/dload/1278298/file/',
        targetUrl: 'https://dl.a2zapk.dev/files/CapCut%2020.7.0.apk',
        isUserInitiated: true,
        isFromClick: true,
      );
      expect(dl.action, PageAction.directDownload);
    });

    test('DownloadInterceptor sanitizes raw spaces in APK download URLs', () {
      const rawUrl = 'https://dl.a2zapk.dev/files/CapCut 20.7.0 (Premium) (Arm64-v8a).apk';
      expect(DownloadInterceptor.isSupportedDownloadScheme(rawUrl), isTrue);
      expect(
        DownloadInterceptor.sanitizeDownloadUrl(rawUrl),
        'https://dl.a2zapk.dev/files/CapCut%2020.7.0%20(Premium)%20(Arm64-v8a).apk',
      );
    });
  });
}
