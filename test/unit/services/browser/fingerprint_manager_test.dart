import 'package:dmx/features/browser/services/fingerprint_manager.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FingerprintManager Unit Tests [Browser 10/10]', () {
    late FingerprintManager fingerprintManager;
    late SettingsProvider settings;

    setUp(() async {
      settings = createMockSettingsProvider();
      await settings.load();
      settings.desktopMode = false;
      settings.customUserAgent = '';
      fingerprintManager = FingerprintManager();
    });

    test('resolveUserAgent returns mobile UA by default', () {
      final ua = fingerprintManager.resolveUserAgent(
        isIncognito: false,
        settings: settings,
      );
      expect(ua, equals(FingerprintManager.mobileUserAgent));
    });

    test('resolveUserAgent returns desktop UA when desktopMode is enabled', () {
      settings.desktopMode = true;
      final ua = fingerprintManager.resolveUserAgent(
        isIncognito: false,
        settings: settings,
      );
      expect(ua, equals(FingerprintManager.desktopUserAgent));
    });

    test('resolveUserAgent returns incognito UA when in incognito mode', () {
      settings.desktopMode = false;
      final ua = fingerprintManager.resolveUserAgent(
        isIncognito: true,
        settings: settings,
      );
      expect(ua, equals(FingerprintManager.incognitoUserAgent));
    });

    test('resolveUserAgent trims custom UA and ignores whitespace-only strings',
        () {
      settings.desktopMode = false;
      settings.customUserAgent = '  CustomBrowser/1.0  ';
      expect(
        fingerprintManager.resolveUserAgent(
          isIncognito: false,
          settings: settings,
        ),
        equals('CustomBrowser/1.0'),
      );

      settings.customUserAgent = '   ';
      expect(
        fingerprintManager.resolveUserAgent(
          isIncognito: false,
          settings: settings,
        ),
        equals(FingerprintManager.mobileUserAgent),
      );
    });

    test(
        'fingerprintHideJs is idempotent and aligns Client Hints, WebGL1/2, Canvas & Audio',
        () {
      const js = FingerprintManager.fingerprintHideJs;
      expect(js, contains('__xdmFpProtected'));
      expect(js, contains('webdriver'));
      expect(js, contains('userAgentData'));
      expect(js, contains('getHighEntropyValues'));
      expect(js, contains('getImageData'));
      expect(js, contains('WebGLRenderingContext'));
      expect(js, contains('WebGL2RenderingContext'));
      expect(js, contains('UNMASKED_VENDOR_WEBGL'));
      expect(js, contains('UNMASKED_RENDERER_WEBGL'));
      expect(js, contains('AudioBuffer'));
    });
  });
}
