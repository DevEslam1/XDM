import 'package:dmx/features/browser/services/site_settings_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SiteSettingsStore.normalizeHost', () {
    test('normalizes URLs, ports, uppercase, userinfo, IPv6, and trailing dots', () {
      expect(
        SiteSettingsStore.normalizeHost('HTTPS://Sub.Example.COM:8443/path?a=1#frag'),
        'sub.example.com',
      );
      expect(
        SiteSettingsStore.normalizeHost('  //CDN.Example.ORG/a/b  '),
        'cdn.example.org',
      );
      expect(
        SiteSettingsStore.normalizeHost('user:pass@Example.com:8080/dl'),
        'example.com',
      );
      expect(
        SiteSettingsStore.normalizeHost('http://[::1]:8080/test'),
        '[::1]',
      );
      expect(
        SiteSettingsStore.normalizeHost('example.com...'),
        'example.com',
      );
      expect(SiteSettingsStore.normalizeHost('   '), '');
    });
  });

  group('SiteSettings model', () {
    test('copyWith clears nullable flags and toJson/fromJson strips non-finite zoom', () {
      const base = SiteSettings(
        desktopMode: true,
        adBlockEnabled: false,
        zoomLevel: 1.5,
        javascriptEnabled: true,
        popupsAllowed: false,
        customCss: ['body { color: red; }'],
      );

      final cleared = base.copyWith(
        clearDesktopMode: true,
        clearZoomLevel: true,
        clearPopupsAllowed: true,
      );
      expect(cleared.desktopMode, isNull);
      expect(cleared.zoomLevel, isNull);
      expect(cleared.popupsAllowed, isNull);
      expect(cleared.adBlockEnabled, isFalse);

      final roundTrip = SiteSettings.fromJson(base.toJson());
      expect(roundTrip.desktopMode, isTrue);
      expect(roundTrip.zoomLevel, 1.5);
      expect(roundTrip.customCss, ['body { color: red; }']);

      const nanZoom = SiteSettings(zoomLevel: double.nan);
      expect(nanZoom.toJson().containsKey('zoomLevel'), isFalse);
      expect(
        SiteSettings.fromJson({'zoomLevel': double.infinity}).zoomLevel,
        isNull,
      );
    });
  });

  group('SiteSettingsStore persistence & inheritance', () {
    late SiteSettingsStore store;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      store = SiteSettingsStore();
      store.clearCache();
    });

    test('getForHost returns default SiteSettings for unconfigured host', () async {
      final settings = await store.getForHost('example.com');
      expect(settings.desktopMode, isNull);
      expect(settings.adBlockEnabled, isNull);
    });

    test('updateForHost persists across clearCache and resolves subdomains via parent fallback', () async {
      const settings = SiteSettings(
        desktopMode: true,
        adBlockEnabled: false,
        zoomLevel: 1.25,
      );

      await store.updateForHost('https://GitHub.com/user/repo', settings);
      store.clearCache();

      final exact = await store.getForHost('github.com');
      expect(exact.desktopMode, isTrue);
      expect(exact.adBlockEnabled, isFalse);
      expect(exact.zoomLevel, 1.25);

      // Subdomain inherits parent domain settings
      final sub = await store.getForHost('gist.github.com');
      expect(sub.desktopMode, isTrue);
      expect(sub.zoomLevel, 1.25);
    });

    test('removeForHost deletes entry and persists removal', () async {
      await store.saveForHost('news.ycombinator.com', const SiteSettings(desktopMode: true));
      await store.removeForHost('https://news.ycombinator.com/newest');
      store.clearCache();

      final after = await store.getForHost('news.ycombinator.com');
      expect(after.desktopMode, isNull);
    });

    test('getZoom/setZoom defaults to 1.0, persists finite zoom, and ignores NaN', () async {
      expect(await store.getZoom('docs.flutter.dev'), 1.0);

      await store.setZoom('docs.flutter.dev', 1.4);
      expect(await store.getZoom('https://docs.flutter.dev/cookbook'), 1.4);

      await store.setZoom('docs.flutter.dev', double.nan);
      expect(await store.getZoom('docs.flutter.dev'), 1.4);
    });

    test('concurrent saveForHost operations do not lose updates', () async {
      await Future.wait([
        store.saveForHost('a.example.com', const SiteSettings(desktopMode: true)),
        store.saveForHost('b.example.com', const SiteSettings(adBlockEnabled: false)),
        store.saveForHost('c.example.com', const SiteSettings(zoomLevel: 1.75)),
      ]);
      store.clearCache();

      expect((await store.getForHost('a.example.com')).desktopMode, isTrue);
      expect((await store.getForHost('b.example.com')).adBlockEnabled, isFalse);
      expect((await store.getForHost('c.example.com')).zoomLevel, 1.75);
    });
  });
}
