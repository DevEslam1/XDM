import 'dart:convert';

import 'package:dmx/core/services/redirect_guard.dart';
import 'package:dmx/features/browser/models/browser_tab.dart';
import 'package:dmx/features/browser/services/browser_detector.dart';
import 'package:dmx/features/browser/services/download_interceptor.dart';
import 'package:dmx/features/browser/services/page_intent_classifier.dart';
import 'package:flutter_test/flutter_test.dart';

class _ThrowingDownloadInterceptor extends DownloadInterceptor {
  _ThrowingDownloadInterceptor()
      : super(
          resolveDownloadProvider: () => throw UnimplementedError(),
          resolveActiveTab: () => null,
        );

  int verifyCalls = 0;

  @override
  Future<ContentCheckResult> verifyContentType(
    String url, {
    String? referer,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    verifyCalls++;
    throw StateError(
      'verifyContentType should not be called for high-confidence archives',
    );
  }
}

void main() {
  group('RedirectGuard user-gesture navigation', () {
    test('allows >12 user-tapped links in the same tab without hitting depth limit', () async {
      final guard = RedirectGuard();
      const tabId = 'tab-many-clicks';

      for (var i = 1; i <= 15; i++) {
        final result = await guard.evaluate(
          tabId: tabId,
          navigatingTo: 'https://example.com/page-$i',
          hasGesture: true,
        );
        expect(
          result.decision,
          RedirectDecision.ignore,
          reason: 'Click #$i should be allowed',
        );
      }
    });

    test('allows user-tapped A -> B -> A navigation without triggering loop guard', () async {
      final guard = RedirectGuard();
      const tabId = 'tab-aba';

      final r1 = await guard.evaluate(
        tabId: tabId,
        navigatingTo: 'https://example.com/home',
        hasGesture: true,
      );
      final r2 = await guard.evaluate(
        tabId: tabId,
        navigatingTo: 'https://example.com/article',
        hasGesture: true,
      );
      final r3 = await guard.evaluate(
        tabId: tabId,
        navigatingTo: 'https://example.com/home',
        hasGesture: true,
      );

      expect(r1.decision, RedirectDecision.ignore);
      expect(r2.decision, RedirectDecision.ignore);
      expect(r3.decision, RedirectDecision.ignore);
    });

    test('allows cross-host https -> http navigation while still guarding same-host downgrade', () async {
      final guard = RedirectGuard();
      const tabId = 'tab-protocol';

      await guard.evaluate(
        tabId: tabId,
        navigatingTo: 'https://site-a.example/page',
      );

      final crossHost = await guard.evaluate(
        tabId: tabId,
        navigatingTo: 'http://site-b.example/resource',
      );
      expect(crossHost.decision, RedirectDecision.ignore);

      const sameHostTab = 'tab-same-host-downgrade';
      await guard.evaluate(
        tabId: sameHostTab,
        navigatingTo: 'https://secure.example/login',
      );
      final sameHostDowngrade = await guard.evaluate(
        tabId: sameHostTab,
        navigatingTo: 'http://secure.example/login',
      );
      expect(sameHostDowngrade.decision, RedirectDecision.block);
      expect(sameHostDowngrade.strategy, 'protocol-downgrade-guard');
    });
  });

  group('PageIntentClassifier archive speed and schemes', () {
    test('allows blob:, data:, and about:srcdoc schemes while blocking javascript:', () {
      expect(PageIntentClassifier.isAllowedScheme('about:srcdoc'), isTrue);
      expect(
        PageIntentClassifier.isAllowedScheme('blob:https://example.com/1234'),
        isTrue,
      );
      expect(
        PageIntentClassifier.isAllowedScheme('data:text/html,<h1>Hi</h1>'),
        isTrue,
      );
      expect(PageIntentClassifier.isAllowedScheme('javascript:alert(1)'), isFalse);
    });

    test('returns directDownload immediately for high-confidence .zip without network probe', () async {
      final classifier = PageIntentClassifier.instance;
      final interceptor = _ThrowingDownloadInterceptor();

      final result = await classifier.classifyDirectFileAsync(
        'https://cdn.example.com/releases/archive-v1.0.zip',
        interceptor: interceptor,
      );

      expect(result, isNotNull);
      expect(result!.action, PageAction.directDownload);
      expect(interceptor.verifyCalls, 0);
    });
  });

  group('BrowserTab windowId support', () {
    test('preserves windowId and does not mark linked popup tab as home', () {
      final tab = BrowserTab(
        id: 'popup-1',
        url: 'about:blank',
        windowId: 42,
        isHome: false,
      );

      expect(tab.windowId, 42);
      expect(tab.isHome, isFalse);
    });
  });

  group('Smart file vs webpage disambiguation', () {
    test('rejects known HTML landing/viewer pages and trailing-slash routes', () {
      const webPages = [
        'https://github.com/DevEslam1/XDM',
        'https://github.com/DevEslam1/XDM/blob/main/release.zip',
        'https://gitlab.com/org/repo/-/blob/main/app.apk',
        'https://en.wikipedia.org/wiki/File:Example.png',
        'https://drive.google.com/file/d/1abcDEF/view',
        'https://www.mediafire.com/file/abc123/archive.zip/file',
        'https://sourceforge.net/projects/foo/files/app.zip/download',
        'https://apkpure.com/whatsapp/com.whatsapp/download',
        'https://x.com/home',
        'https://example.com/blog/how-to-open-file.zip/',
        'https://example.com/api/data.json',
      ];
      for (final url in webPages) {
        expect(BrowserDetector.detect(url), isNull, reason: 'Should be webpage: $url');
        expect(BrowserDetector.isAutoDownloadable(url), isFalse, reason: 'Should not auto-download: $url');
      }
    });

    test('still detects genuine direct download URLs including GitHub releases and Dropbox dl=1', () {
      expect(
        BrowserDetector.isAutoDownloadable(
          'https://github.com/DevEslam1/XDM/releases/download/v3.0.1/XDM-arm64.apk',
        ),
        isTrue,
      );
      expect(
        BrowserDetector.isAutoDownloadable(
          'https://www.dropbox.com/s/abc123/manual.pdf?dl=1',
        ),
        isTrue,
      );
      expect(
        BrowserDetector.isAutoDownloadable(
          'https://www.dropbox.com/s/abc123/manual.pdf?dl=0',
        ),
        isFalse,
      );
    });

    test('ContentCheckResult rejects HTML, JSON, XML, 404s, and sniffed HTML bodies', () {
      const htmlRes = ContentCheckResult(
        finalUrl: 'https://example.com/file.zip',
        contentType: 'text/html; charset=utf-8',
        contentDisposition: '',
      );
      expect(htmlRes.isHtmlPage, isTrue);
      expect(htmlRes.isBinaryDownload, isFalse);

      const jsonRes = ContentCheckResult(
        finalUrl: 'https://api.example.com/v1/items',
        contentType: 'application/json',
        contentDisposition: '',
      );
      expect(jsonRes.isBinaryDownload, isFalse);

      const errRes = ContentCheckResult(
        finalUrl: 'https://cdn.example.com/missing.zip',
        contentType: 'application/octet-stream',
        contentDisposition: '',
        statusCode: 404,
      );
      expect(errRes.isBinaryDownload, isFalse);

      const mislabeledHtml = ContentCheckResult(
        finalUrl: 'https://cdn.example.com/file.apk',
        contentType: 'application/octet-stream',
        contentDisposition: '',
        sniffedHtmlBody: true,
      );
      expect(mislabeledHtml.isHtmlPage, isTrue);
      expect(mislabeledHtml.isBinaryDownload, isFalse);

      expect(
        ContentCheckResult.looksLikeHtmlBytes(
          utf8.encode('  <!DOCTYPE html><html><head><title>Just a moment...</title></head></html>'),
        ),
        isTrue,
      );
      expect(
        ContentCheckResult.looksLikeHtmlBytes([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00]),
        isFalse,
      );

      const realArchive = ContentCheckResult(
        finalUrl: 'https://cdn.example.com/dl?id=99',
        contentType: 'application/zip',
        contentDisposition: "attachment; filename*=UTF-8''My%20Archive.zip",
        contentLength: 10485760,
      );
      expect(realArchive.isHtmlPage, isFalse);
      expect(realArchive.isBinaryDownload, isTrue);
      expect(realArchive.suggestedFileName, 'My Archive.zip');
    });
  });
}
