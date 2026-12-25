import 'dart:io';

import 'package:dmx/core/services/retry_interceptor.dart';
import 'package:dmx/features/browser/models/browser_tab.dart';
import 'package:dmx/features/browser/services/media_sniffer.dart';
import 'package:dmx/features/browser/services/page_intent_classifier.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ProfessionalRetryInterceptor.parseRetryAfter', () {
    test('parses integer delta-seconds and clamps to 1..60s', () {
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter('5'),
        const Duration(seconds: 5),
      );
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter('0'),
        const Duration(seconds: 1),
      );
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter('999'),
        const Duration(seconds: 60),
      );
    });

    test('parses HTTP-date relative to now and clamps to 1..60s', () {
      final now = DateTime.utc(2026, 12, 25, 12, 0, 0);
      final target = now.add(const Duration(seconds: 18));
      final formatted = HttpDate.format(target);
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter(formatted, now: now),
        const Duration(seconds: 18),
      );

      final farFuture = HttpDate.format(now.add(const Duration(minutes: 10)));
      expect(
        ProfessionalRetryInterceptor.parseRetryAfter(farFuture, now: now),
        const Duration(seconds: 60),
      );
    });

    test('returns null for empty or invalid values', () {
      expect(ProfessionalRetryInterceptor.parseRetryAfter(null), isNull);
      expect(ProfessionalRetryInterceptor.parseRetryAfter('   '), isNull);
      expect(ProfessionalRetryInterceptor.parseRetryAfter('not-a-date'), isNull);
    });
  });

  group('PageIntentClassifier host-based file-host allowlist', () {
    final classifier = PageIntentClassifier.instance;

    test('does not allow ad domain that embeds a file-host name in path', () {
      final result = classifier.classifyWithContext(
        currentUrl: 'https://example.com/page',
        targetUrl: 'https://doubleclick.net/redirect?to=mediafire.com/file.zip',
        isUserInitiated: true,
        isFromClick: true,
      );
      expect(result.intent, PageIntent.adPage);
    });

    test('allows legitimate file-host domain on user gesture', () {
      final result = classifier.classifyWithContext(
        currentUrl: 'https://example.com/page',
        targetUrl: 'https://download.mediafire.com/abc123/archive.7z',
        isUserInitiated: true,
        isFromClick: true,
      );
      expect(result.intent, isNot(PageIntent.adPage));
    });
  });

  group('MediaSniffer pruneStale & cap hygiene', () {
    test('scanPageMedia with pruneStale: false preserves other tabs media', () async {
      final tabA = BrowserTab(id: 'tab-a', url: 'https://site-a.example/watch');
      final tabB = BrowserTab(id: 'tab-b', url: 'https://site-b.example/watch');
      final sniffer = MediaSniffer(
        isActive: () => true,
        containsTab: (_) => true,
        isSnifferEnabled: () => true,
      );

      sniffer.detectedMediaSources[tabA.id] = [
        {'src': 'https://cdn.example/video-a.m3u8', 'type': 'hls'},
      ];

      await sniffer.scanPageMedia(
        tabB,
        tabs: [tabB],
        pruneStale: false,
      );

      expect(sniffer.detectedMediaSources.containsKey(tabA.id), isTrue);
      sniffer.dispose();
      tabA.dispose();
      tabB.dispose();
    });
  });
}
