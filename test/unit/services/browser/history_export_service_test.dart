import 'dart:convert';
import 'package:dmx/features/browser/services/history_export_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HistoryExportService Tests [Browser 10/10]', () {
    test('formatJson serializes items with indentation and strips incognito/unsafe rows',
        () {
      final items = [
        {
          'url': 'https://example.com',
          'title': 'Example Domain',
          'visitedAt': 1700000000000,
        },
        {
          'url': 'https://secret.example.com',
          'title': 'Secret',
          'isIncognito': true,
        },
        {
          'url': 'javascript:alert(1)',
          'title': 'Evil',
        },
      ];

      final jsonStr = HistoryExportService.formatJson(items);
      final decoded =
          (jsonDecode(jsonStr) as List).cast<Map<String, dynamic>>();
      expect(decoded.length, equals(1));
      expect(decoded.single['title'], equals('Example Domain'));
    });

    test('formatCsv escapes commas, quotes, newlines, and spreadsheet formulas',
        () {
      final items = [
        {
          'title': '=CMD|\' /C calc\'!A0',
          'url': 'https://example.com/a,b"c',
          'visitedAt': 12345,
        },
      ];

      final csv = HistoryExportService.formatCsv(items);
      expect(csv, contains("'=CMD|"));
      expect(csv, contains('"https://example.com/a,b""c"'));
    });

    test('formatHtml escapes XSS in titles and neutralizes non-http hrefs', () {
      final items = [
        {
          'title': '<script>alert("xss")</script>',
          'url': 'https://example.com/?a=1&b=2',
          'visitedAt': 999,
        },
        {
          'title': 'Custom Scheme',
          'url': 'ftp://files.example.com/pub',
          'visitedAt': 1000,
        },
      ];

      final html =
          HistoryExportService.formatHtml(items, documentTitle: '<b>Hist</b>');
      expect(html, contains('&lt;b&gt;Hist&lt;/b&gt;'));
      expect(html, contains('&lt;script&gt;alert(&quot;xss&quot;)&lt;/script&gt;'));
      expect(html, isNot(contains('<script>')));
      expect(html, contains('href="https://example.com/?a=1&amp;b=2"'));
      expect(html, contains('href="#"'));
    });
  });
}
