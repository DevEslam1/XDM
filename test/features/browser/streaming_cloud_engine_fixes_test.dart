import 'package:dio/dio.dart';
import 'package:dmx/core/services/site_intelligence/site_registry.dart';
import 'package:dmx/core/utils/url_utils.dart';
import 'package:dmx/features/browser/services/browser_detector.dart';
import 'package:dmx/features/browser/services/media_sniffer.dart';
import 'package:dmx/features/browser/services/page_intent_classifier.dart';
import 'package:dmx/features/browser/services/script_injector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('URL & Engine helpers', () {
    test('isSameSiteHost allows same-site subdomains and blocks cross-site',
        () {
      expect(isSameSiteHost('gofile.io', 'store1.gofile.io'), isTrue);
      expect(isSameSiteHost('archive.org', 'ia801.archive.org'), isTrue);
      expect(isSameSiteHost('uploadrar.com', 's12.uploadrar.com'), isTrue);
      expect(isSameSiteHost('cdn.example.co.uk', 'www.example.co.uk'), isTrue);

      expect(
        isSameSiteHost('github.com', 'objects.githubusercontent.com'),
        isFalse,
      );
      expect(isSameSiteHost('a.co.uk', 'b.co.uk'), isFalse);
      expect(isSameSiteHost('', 'example.com'), isFalse);
    });

    test('fileNameFromContentDisposition handles RFC 5987 lang tags & traversal',
        () {
      final rfc5987 = Headers.fromMap({
        'content-disposition': [
          "attachment; filename*=UTF-8'en'Arabic%20Movie%201080p.mp4"
        ],
      });
      expect(
        fileNameFromContentDisposition(rfc5987),
        'Arabic Movie 1080p.mp4',
      );

      final traversal = Headers.fromMap({
        'content-disposition': ['attachment; filename="../../etc/payload.apk"'],
      });
      expect(fileNameFromContentDisposition(traversal), 'payload.apk');
    });
  });

  group('MediaSniffer iframe pageUrl & manifest ranking', () {
    test('preserves iframe pageUrl and prevents variant/ad m3u8 hijack', () {
      final sniffer = MediaSniffer(
        isActive: () => true,
        isSnifferEnabled: () => true,
        containsTab: (_) => true,
        onStateChanged: () {},
      );

      sniffer.recordDetectedMedia(
        'tab-1',
        url: 'https://cdn.filemoon.sx/hls/video123/master.m3u8',
        mime: 'application/x-mpegURL',
        label: 'Adaptive Stream',
        pageTitle: 'Movie Embed',
        pageUrl: 'https://filemoon.sx/e/abc123',
      );

      // Variant/chunklist loaded after master must NOT overwrite primary URL
      sniffer.recordDetectedMedia(
        'tab-1',
        url: 'https://cdn.filemoon.sx/hls/video123/chunklist_480p.m3u8',
        mime: 'application/x-mpegURL',
        label: 'Adaptive Stream',
        pageUrl: 'https://filemoon.sx/e/abc123',
      );

      // Ad manifest must NOT overwrite primary URL
      sniffer.recordDetectedMedia(
        'tab-1',
        url: 'https://doubleclick.net/ads/preroll.m3u8',
        mime: 'application/x-mpegURL',
        label: 'Adaptive Stream',
      );

      expect(
        sniffer.detectedDownloadUrls['tab-1'],
        'https://cdn.filemoon.sx/hls/video123/master.m3u8',
      );
      final sources = sniffer.detectedMediaSources['tab-1']!;
      expect(sources.first['pageUrl'], 'https://filemoon.sx/e/abc123');
      expect(
        MediaSniffer.scoreMediaCandidate(
            'https://cdn.filemoon.sx/hls/video123/master.m3u8'),
        greaterThan(
          MediaSniffer.scoreMediaCandidate(
              'https://cdn.filemoon.sx/hls/video123/chunklist_480p.m3u8'),
        ),
      );
    });
  });

  group('Embed domains & Cloud storage coverage', () {
    test('ScriptInjector covers modern embed hosts and extensionless fetch',
        () {
      expect(ScriptInjector.kMediaDomains, contains('ds2play.com'));
      expect(ScriptInjector.kMediaDomains, contains('filemoon'));
      expect(ScriptInjector.kMediaDomains, contains('voe'));
      expect(ScriptInjector.kMediaDomains, contains('vidmoly'));
      expect(ScriptInjector.kMediaDomains, contains('x.com'));
      expect(
        ScriptInjector.kMediaSnifferEarlyJs,
        contains("res.headers.get('content-type')"),
      );
    });

    test('SiteRegistry registers all major cloud storage & transfer domains',
        () {
      for (final host in [
        'drive.usercontent.google.com',
        'dl.dropboxusercontent.com',
        '1drv.ms',
        'sharepoint.com',
        'wetransfer.com',
        'we.tl',
        'box.com',
      ]) {
        expect(
          SiteRegistry.registry[host],
          isNotNull,
          reason: '$host should be registered in SiteRegistry',
        );
      }
    });

    test('OneDrive / SharePoint viewer links are guarded unless download=1',
        () {
      expect(
        BrowserDetector.isKnownLandingOrViewerPage(
          Uri.parse('https://1drv.ms/u/s!AbcDef123'),
        ),
        isTrue,
      );
      expect(
        BrowserDetector.isKnownLandingOrViewerPage(
          Uri.parse('https://contoso-my.sharepoint.com/:u:/g/personal/doc.zip'),
        ),
        isTrue,
      );
      expect(
        BrowserDetector.isKnownLandingOrViewerPage(
          Uri.parse(
              'https://contoso-my.sharepoint.com/:u:/g/personal/doc.zip?download=1'),
        ),
        isFalse,
      );
    });

    test('PageIntentClassifier allows user-clicked cloud storage links', () {
      final classifier = PageIntentClassifier.instance;
      for (final url in [
        'https://drive.usercontent.google.com/download?id=123&export=download',
        'https://dl.dropboxusercontent.com/scl/fi/abc/file.zip',
        'https://1drv.ms/u/s!Abc123',
        'https://we.tl/t-abcdef1234',
        'https://app.box.com/s/abcdef1234',
      ]) {
        final res = classifier.classifyWithContext(
          currentUrl: 'https://example-forum.org/thread/1',
          targetUrl: url,
          isUserInitiated: true,
          isFromClick: true,
        );
        expect(
          res.action,
          anyOf(PageAction.openSameTab, PageAction.directDownload),
          reason: 'Expected $url to be allowed as legitimate cloud host',
        );
      }
    });
  });
}
