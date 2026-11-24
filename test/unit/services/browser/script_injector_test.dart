import 'package:dmx/features/browser/services/script_injector.dart';
import 'package:dmx/features/browser/services/site_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ScriptInjector Tests [Browser 10/10]', () {
    test('kMediaDomains contains major streaming domains', () {
      expect(ScriptInjector.kMediaDomains.contains('youtube.com'), isTrue);
      expect(ScriptInjector.kMediaDomains.contains('vimeo.com'), isTrue);
      expect(ScriptInjector.kMediaDomains.contains('dailymotion.com'), isTrue);
      expect(ScriptInjector.kMediaDomains.contains('tiktok.com'), isTrue);
    });

    test('isMediaDomain enforces domain boundaries and rejects substring collisions',
        () {
      final injector = ScriptInjector();
      expect(injector.isMediaDomain('https://www.youtube.com/watch?v=1'), isTrue);
      expect(injector.isMediaDomain('https://ok.ru/video/123'), isTrue);
      expect(injector.isMediaDomain('https://m.ok.ru/video/123'), isTrue);
      expect(injector.isMediaDomain('https://doodstream.co/e/abc'), isTrue);

      // Must NOT match unrelated domains containing 'ok.ru' or 'vk.com' as substrings
      expect(injector.isMediaDomain('https://book.run/chapter/1'), isFalse);
      expect(injector.isMediaDomain('https://example.com/ok.ru'), isFalse);
      expect(injector.isMediaDomain(''), isFalse);
    });

    test('kMediaSnifferEarlyJs avoids TypeScript .ts false positives', () {
      const js = ScriptInjector.kMediaSnifferEarlyJs;
      expect(js, contains('TS_SEGMENT_RE'));
      expect(js, contains('STREAM_EXT_RE'));
    });

    test(
        'buildForceDarkCss produces valid invert CSS with media preservation rules',
        () {
      final css = ScriptInjector.buildForceDarkCss();
      expect(css.contains('xdm-dark-applied'), isTrue);
      expect(css.contains('filter: invert'), isTrue);
      expect(css.contains('img'), isTrue);
      expect(css.contains('video'), isTrue);
    });

    test('buildSmartForceDarkScript outputs dynamic luminance detection script',
        () {
      final script = ScriptInjector.buildSmartForceDarkScript();
      expect(script.contains('xdm-dark-applied'), isTrue);
      expect(script.contains('getComputedStyle'), isTrue);
      expect(
        ScriptInjector.buildRemoveForceDarkScript(),
        contains('xdm-force-dark'),
      );
    });

    test('buildAutofillScript encodes field map safely', () {
      expect(ScriptInjector.buildAutofillScript(const {}), isEmpty);
      final script = ScriptInjector.buildAutofillScript(
        const {'email': 'a"b@example.com'},
      );
      expect(script, contains('a\\"b@example.com'));
    });
  });

  group('SiteSettingsStore normalization & subdomain inheritance', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('normalizes URLs, ports, trailing dots, IPv6 and inherits parent domain',
        () async {
      final store = SiteSettingsStore();
      expect(
        SiteSettingsStore.normalizeHost('HTTPS://Example.COM:8443/path?a=1'),
        'example.com',
      );
      expect(SiteSettingsStore.normalizeHost('example.com.'), 'example.com');
      expect(SiteSettingsStore.normalizeHost('http://[::1]:8080/test'), '[::1]');

      await store.saveForHost(
        'https://Example.com./login',
        const SiteSettings(
          desktopMode: true,
          adBlockEnabled: false,
          zoomLevel: 125,
          javascriptEnabled: true,
          popupsAllowed: false,
        ),
      );

      // Exact normalized lookup
      final exact = await store.getForHost('EXAMPLE.COM:443');
      expect(exact.desktopMode, isTrue);
      expect(exact.adBlockEnabled, isFalse);
      expect(exact.zoomLevel, 125);
      expect(exact.javascriptEnabled, isTrue);
      expect(exact.popupsAllowed, isFalse);

      // Subdomain (`www.` / `m.`) inherits parent domain settings unless overridden
      final sub = await store.getForHost('https://m.example.com/article');
      expect(sub.desktopMode, isTrue);

      // Clearing individual fields via copyWith
      final cleared = exact.copyWith(clearDesktopMode: true);
      expect(cleared.desktopMode, isNull);
      expect(cleared.adBlockEnabled, isFalse);

      // Removing host clears override
      await store.removeForHost('example.com');
      final afterRemove = await store.getForHost('example.com');
      expect(afterRemove.desktopMode, isNull);
    });
  });
}
