import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';
import '../../../core/services/redirect_guard.dart';
import '../../settings/provider/settings_provider.dart';
import '../models/browser_tab.dart';
import 'ad_blocker_service.dart';

/// Manages User-Agent spoofing and WebView fingerprint obfuscation
/// for the XDM browser feature.
class FingerprintManager {
  static final _log = Logger('FingerprintManager');

  static const String desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36';

  static const String mobileUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8 Build/AP2A.240905.003) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/134.0.0.0 Mobile Safari/537.36';

  static const String incognitoUserAgent =
      'Mozilla/5.0 (Linux; Android 14; K) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/134.0.0.0 Mobile Safari/537.36';

  /// Idempotent stealth + anti-fingerprinting script:
  /// - Guards with `window.__xdmFpProtected` so repeated injections or SPA
  ///   transitions never stack prototype wrappers or throw redefinition errors.
  /// - Synchronizes `navigator.userAgentData` (Client Hints), `navigator.platform`,
  ///   and `navigator.vendor` with the active `navigator.userAgent` so Desktop
  ///   Mode and Incognito Safari UAs never leak mismatched Android Client Hints.
  /// - Uses a per-document session noise seed for small/medium fingerprinting
  ///   canvases (`getImageData`) and AudioBuffers so repeated reads in the same
  ///   frame are consistent (defeating consistency bot-checks) while varying
  ///   across sessions, without corrupting large game/media canvases.
  /// - Covers both WebGL1 (`WebGLRenderingContext`) and WebGL2
  ///   (`WebGL2RenderingContext`) `UNMASKED_VENDOR_WEBGL` / `UNMASKED_RENDERER_WEBGL`.
  static const String fingerprintHideJs = r'''
(function() {
  if (window.__xdmFpProtected) return;
  var _host = (window.location && window.location.hostname) ? window.location.hostname.toLowerCase() : '';
  var _path = (window.location && window.location.pathname) ? window.location.pathname.toLowerCase() : '';
  var _search = (window.location && window.location.search) ? window.location.search.toLowerCase() : '';
  if (_host === 'challenges.cloudflare.com' || _host.endsWith('.challenges.cloudflare.com') ||
      _host.endsWith('turnstile.com') || _host.endsWith('hcaptcha.com') ||
      _host.endsWith('recaptcha.net') || _host.endsWith('arkoselabs.com') ||
      _host.endsWith('funcaptcha.com') || _host.endsWith('geetest.com') ||
      _host.endsWith('datadome.co') || _host.endsWith('captcha-delivery.com') ||
      _host.endsWith('friendlycaptcha.com') ||
      _host === 'accounts.google.com' || _host.endsWith('.accounts.google.com') ||
      _host === 'accounts.youtube.com' || _host === 'myaccount.google.com' ||
      _host === 'apis.google.com' || _host === 'gds.google.com' || _host === 'ogs.google.com' ||
      _host === 'login.microsoftonline.com' || _host === 'login.live.com' || _host === 'account.live.com' ||
      _host === 'appleid.apple.com' || _host === 'idmsa.apple.com' ||
      _host.endsWith('auth0.com') || _host.endsWith('okta.com') ||
      _path.indexOf('/cdn-cgi/challenge-platform') !== -1 ||
      _path === '/sorry' || _path.indexOf('/sorry/') === 0 ||
      _path.indexOf('/recaptcha/') !== -1 ||
      _path.indexOf('/o/oauth2') !== -1 || _path.indexOf('/gsi/') !== -1 ||
      _search.indexOf('__cf_chl_') !== -1) {
    return;
  }
  window.__xdmFpProtected = true;

  var _fpSeed = (Math.floor(Math.random() * 253) + 1) & 0xFF;

  // 1. Webdriver Stub (only patch if truthy to avoid leaving an own-property descriptor)
  try {
    if (navigator.webdriver === true) {
      Object.defineProperty(navigator, 'webdriver', {
        get: function() { return false; },
        configurable: true
      });
    }
  } catch (e) {}

  // 2. Align Client Hints (navigator.userAgentData), platform & chrome stub with active UA
  try {
    var ua = navigator.userAgent || '';
    var chromeMatch = ua.match(/Chrome\/(\d+)/);
    var majorVer = chromeMatch ? chromeMatch[1] : '134';
    var isWindows = ua.indexOf('Windows NT') !== -1;
    var isMac = ua.indexOf('Macintosh') !== -1 && ua.indexOf('iPhone') === -1;
    var isIosSafari = (ua.indexOf('iPhone') !== -1 || ua.indexOf('iPad') !== -1) && ua.indexOf('Chrome') === -1 && ua.indexOf('CriOS') === -1;

    if (isIosSafari) {
      Object.defineProperty(navigator, 'platform', { get: function() { return 'iPhone'; }, configurable: true });
      Object.defineProperty(navigator, 'vendor', { get: function() { return 'Apple Computer, Inc.'; }, configurable: true });
      if ('userAgentData' in navigator) {
        Object.defineProperty(navigator, 'userAgentData', { get: function() { return undefined; }, configurable: true });
      }
    } else if (isWindows || isMac) {
      // Only spoof platform / userAgentData when emulating Desktop Mode.
      // On native Android mobile UA, Chromium already exposes genuine
      // NavigatorUAData and platform — replacing them with a plain JS object
      // fails instanceof NavigatorUAData and own-property checks used by
      // Cloudflare Turnstile and Google BotGuard.
      window.chrome = Object.assign({ app: { isInstalled: false }, runtime: {} }, window.chrome || {});
      var targetPlatform = isWindows ? 'Win32' : 'MacIntel';
      var chPlatform = isWindows ? 'Windows' : 'macOS';
      Object.defineProperty(navigator, 'platform', { get: function() { return targetPlatform; }, configurable: true });

      var brands = [
        { brand: 'Chromium', version: majorVer },
        { brand: 'Google Chrome', version: majorVer },
        { brand: 'Not:A-Brand', version: '24' }
      ];
      var uaData = {
        brands: brands,
        mobile: false,
        platform: chPlatform,
        toJSON: function() { return { brands: brands, mobile: false, platform: chPlatform }; },
        getHighEntropyValues: function(hints) {
          var res = {
            brands: brands,
            mobile: false,
            platform: chPlatform,
            architecture: 'x86',
            bitness: '64',
            model: '',
            platformVersion: isWindows ? '15.0.0' : '14.5.0',
            uaFullVersion: majorVer + '.0.0.0',
            fullVersionList: brands.map(function(b) {
              return { brand: b.brand, version: b.version === '24' ? '24.0.0.0' : b.version + '.0.0.0' };
            })
          };
          return Promise.resolve(res);
        }
      };
      Object.defineProperty(navigator, 'userAgentData', { get: function() { return uaData; }, configurable: true });
    }
  } catch (e) {}

  // 3. Languages & Hardware Concurrency normalization
  try {
    if (!navigator.languages || navigator.languages.length === 0) {
      Object.defineProperty(navigator, 'languages', {
        get: function() { return ['en-US', 'en']; },
        configurable: true
      });
    }
  } catch (e) {}

  // 4. Deterministic-per-session Canvas Data Poisoning (getImageData)
  try {
    if (typeof CanvasRenderingContext2D !== 'undefined' && CanvasRenderingContext2D.prototype.getImageData) {
      var orgGetImageData = CanvasRenderingContext2D.prototype.getImageData;
      CanvasRenderingContext2D.prototype.getImageData = function() {
        var imgData = orgGetImageData.apply(this, arguments);
        // Only perturb typical fingerprinting canvases (<= 512x512) so large
        // game/editor canvases preserve exact pixel fidelity.
        if (imgData && imgData.data && imgData.data.length >= 16 && imgData.data.length <= 1048576) {
          var len = imgData.data.length;
          var idx = ((len >> 2) > 4 ? (len - 8) : (len - 4));
          imgData.data[idx] = imgData.data[idx] ^ (_fpSeed & 0x01 || 1);
        }
        return imgData;
      };
    }
  } catch (e) {}

  // 5. WebGL1 & WebGL2 Vendor & Renderer Spoofing (only on desktop Windows UA;
  // spoofing Direct3D11/Intel on Android or iOS triggers bot-detection mismatches)
  function patchWebGL(proto) {
    if (!proto || !proto.getParameter) return;
    var orgGetParameter = proto.getParameter;
    proto.getParameter = function(p) {
      // UNMASKED_VENDOR_WEBGL
      if (p === 37445) return 'Google Inc. (Intel)';
      // UNMASKED_RENDERER_WEBGL
      if (p === 37446) return 'ANGLE (Intel, Intel(R) UHD Graphics (0x00009BC4) Direct3D11 vs_5_0 ps_5_0)';
      return orgGetParameter.apply(this, arguments);
    };
  }
  try {
    var _ua = navigator.userAgent || '';
    if (_ua.indexOf('Windows NT') !== -1) {
      if (typeof WebGLRenderingContext !== 'undefined') patchWebGL(WebGLRenderingContext.prototype);
      if (typeof WebGL2RenderingContext !== 'undefined') patchWebGL(WebGL2RenderingContext.prototype);
    }
  } catch (e) {}

  // 6. Subtle AudioBuffer Fingerprint Perturbation
  try {
    if (typeof AudioBuffer !== 'undefined' && AudioBuffer.prototype.getChannelData) {
      var orgGetChannelData = AudioBuffer.prototype.getChannelData;
      var poisonedBuffers = typeof WeakSet !== 'undefined' ? new WeakSet() : null;
      AudioBuffer.prototype.getChannelData = function() {
        var channel = orgGetChannelData.apply(this, arguments);
        if (channel && channel.length > 0 && channel.length <= 100000) {
          if (!poisonedBuffers || !poisonedBuffers.has(channel)) {
            if (poisonedBuffers) poisonedBuffers.add(channel);
            var offset = (_fpSeed % 7) + 1;
            for (var i = 0; i < channel.length; i += 100) {
              channel[i] = channel[i] + offset * 1e-7;
            }
          }
        }
        return channel;
      };
    }
  } catch (e) {}
})();
''';

  /// Resolves the appropriate User-Agent string based on tab mode and settings.
  String resolveUserAgent({
    required bool isIncognito,
    required SettingsProvider settings,
  }) {
    if (settings.desktopMode) return desktopUserAgent;
    if (isIncognito) return incognitoUserAgent;
    final custom = settings.customUserAgent.trim();
    if (custom.isNotEmpty) return custom;
    return mobileUserAgent;
  }

  /// Applies the resolved User-Agent to [tab]'s WebViewController settings.
  Future<void> applyUserAgent(
    BrowserTab tab,
    SettingsProvider settings,
  ) async {
    try {
      final currentSettings = await tab.controller?.getSettings();
      final ua = resolveUserAgent(
        isIncognito: tab.isIncognito,
        settings: settings,
      );
      if (currentSettings != null) {
        if (currentSettings.userAgent == ua &&
            currentSettings.incognito == tab.isIncognito) {
          return;
        }
        currentSettings.userAgent = ua;
        currentSettings.incognito = tab.isIncognito;
        await tab.controller?.setSettings(settings: currentSettings);
      } else {
        await tab.controller?.setSettings(
          settings: InAppWebViewSettings(
            userAgent: ua,
            incognito: tab.isIncognito,
            contentBlockers: AdBlockerService.instance.contentBlockers,
          ),
        );
      }
    } catch (e) {
      _log.warning('[DMX Browser] UA apply failed for tab ${tab.id}: $e');
    }
  }

  /// Hides navigator.webdriver and injects anti-fingerprinting protections
  /// when opted in via [settings.antiFingerprinting].
  Future<void> hideWebViewFingerprints(BrowserTab tab,
      [SettingsProvider? settings]) async {
    if (settings == null || !settings.antiFingerprinting) return;
    if (tab.isDisposed || tab.controller == null) return;
    if (RedirectGuard.isSensitiveAuthOrChallengeUrl(tab.url)) return;
    try {
      await tab.controller
          ?.evaluateJavascript(source: fingerprintHideJs)
          .catchError((_) => null);
    } catch (e) {
      _log.warning('Failed to inject anti-detection JS: $e');
    }
  }
}
