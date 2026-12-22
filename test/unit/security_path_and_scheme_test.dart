import 'package:dmx/core/services/download_engine.dart';
import 'package:dmx/features/browser/services/html_sanitizer.dart';
import 'package:dmx/features/browser/services/page_intent_classifier.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DownloadEngine Path Traversal Security Checks (L11)', () {
    test('blocks ../etc/passwd traversal attempt', () async {
      expect(
        () => DownloadEngine.validateSavePath('../etc/passwd'),
        throwsA(isA<InvalidPathException>()),
      );
    });

    test('blocks a/../../b traversal attempt', () async {
      expect(
        () => DownloadEngine.validateSavePath('a/../../b'),
        throwsA(isA<InvalidPathException>()),
      );
    });

    test('allows .../file triple-dot legal path without InvalidPathException',
        () async {
      // Must not throw InvalidPathException (literal triple-dot is legal naming)
      try {
        await DownloadEngine.validateSavePath('.../file');
      } catch (e) {
        expect(e, isNot(isA<InvalidPathException>()));
      }
    });

    test('blocks folder/./file suspicious current directory relative segment',
        () async {
      expect(
        () => DownloadEngine.validateSavePath('folder/./file'),
        throwsA(isA<InvalidPathException>()),
      );
    });
  });

  group('PageIntentClassifier URL Scheme Security Checks', () {
    final classifier = PageIntentClassifier.instance;

    test('blocks javascript: scheme', () {
      final result = classifier.classify('javascript:alert(1)');
      expect(result.shouldBlock, isTrue);
      expect(PageIntentClassifier.isAllowedScheme('javascript:alert(1)'), isFalse);
    });

    test('blocks vbscript: scheme', () {
      final result = classifier.classify('vbscript:msgbox(1)');
      expect(result.shouldBlock, isTrue);
      expect(PageIntentClassifier.isAllowedScheme('vbscript:msgbox(1)'), isFalse);
    });

    test('blocks data: scheme', () {
      final result = classifier.classify('data:text/html,<script>alert(1)</script>');
      expect(result.shouldBlock, isTrue);
      expect(
        PageIntentClassifier.isAllowedScheme('data:text/html,<script>alert(1)</script>'),
        isFalse,
      );
    });

    test('blocks file: scheme', () {
      final result = classifier.classify('file:///etc/passwd');
      expect(result.shouldBlock, isTrue);
      expect(PageIntentClassifier.isAllowedScheme('file:///etc/passwd'), isFalse);
    });

    test('handles uppercase MAGNET: scheme case-insensitively', () {
      final result = classifier.classify('MAGNET:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=Test');
      expect(result.shouldBlock, isFalse);
      expect(result.intent, equals(PageIntent.magnetPage));
      expect(
        PageIntentClassifier.isAllowedScheme('MAGNET:?xt=urn:btih:0123456789abcdef'),
        isTrue,
      );
    });
  });

  group('HtmlSanitizer Entity Obfuscation & Scheme Bypass Checks', () {
    test('strips javascript: href encoded with unterminated numeric entity', () {
      const payload = '<a href="&#106avascript:alert(1)">click</a>';
      final sanitized = HtmlSanitizer.sanitize(payload);
      expect(sanitized.toLowerCase(), isNot(contains('javascript:')));
    });

    test('strips javascript: href encoded with named &colon; entity', () {
      const payload = '<a href="javascript&colon;alert(1)">click</a>';
      final sanitized = HtmlSanitizer.sanitize(payload);
      expect(sanitized.toLowerCase(), isNot(contains('javascript:')));
    });

    test('strips vbscript: and data: links', () {
      const vb = '<a href="vbscript:msgbox(1)">vb</a>';
      const data = '<a href="data:text/html,<script>alert(1)</script>">d</a>';
      expect(HtmlSanitizer.sanitize(vb).toLowerCase(), isNot(contains('vbscript:')));
      expect(HtmlSanitizer.sanitize(data).toLowerCase(), isNot(contains('data:text/html')));
    });

    test('strips nested script tags and inline event handlers', () {
      const nested = '<scr<script>ipt>alert(1)</scr</script>ipt><img/onerror=alert(1) src=x>';
      final sanitized = HtmlSanitizer.sanitize(nested);
      expect(sanitized.toLowerCase(), isNot(contains('<script')));
      expect(sanitized.toLowerCase(), isNot(contains('onerror')));
    });
  });
}
