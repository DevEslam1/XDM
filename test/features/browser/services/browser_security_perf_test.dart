import 'package:dmx/core/services/redirect_guard.dart';
import 'package:dmx/features/browser/screens/browser_screen.dart';
import 'package:dmx/features/browser/services/fingerprint_manager.dart';
import 'package:dmx/features/browser/services/script_injector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Browser Auth & Cloudflare Security Bypass', () {
    test('RedirectGuard detects Google Sign-In, OAuth, and SSO URLs', () {
      expect(
        RedirectGuard.isAuthOrSignInUrl(
            'https://accounts.google.com/v3/signin/identifier'),
        isTrue,
      );
      expect(
        RedirectGuard.isAuthOrSignInUrl(
            'https://accounts.google.com/o/oauth2/v2/auth?client_id=123'),
        isTrue,
      );
      expect(
        RedirectGuard.isAuthOrSignInUrl(
            'https://www.google.com/ServiceLogin?continue=https://mail.google.com'),
        isTrue,
      );
      expect(
        RedirectGuard.isAuthOrSignInUrl(
            'https://login.microsoftonline.com/common/oauth2/v2.0/authorize'),
        isTrue,
      );
      expect(
        RedirectGuard.isAuthOrSignInUrl('https://appleid.apple.com/auth/authorize'),
        isTrue,
      );
      expect(
        RedirectGuard.isAuthOrSignInUrl('https://tenant.auth0.com/authorize'),
        isTrue,
      );
      expect(
        RedirectGuard.isAuthOrSignInUrl('https://example.com/news'),
        isFalse,
      );
    });

    test('RedirectGuard detects Cloudflare Turnstile and CAPTCHA challenges', () {
      expect(
        RedirectGuard.isSensitiveAuthOrChallengeUrl(
            'https://challenges.cloudflare.com/turnstile/v0/api.js'),
        isTrue,
      );
      expect(
        RedirectGuard.isSensitiveAuthOrChallengeUrl(
            'https://example.com/cdn-cgi/challenge-platform/h/b/orchestrate'),
        isTrue,
      );
      expect(
        RedirectGuard.isSensitiveAuthOrChallengeUrl(
            'https://example.com/?__cf_chl_tk=abc123'),
        isTrue,
      );
      expect(
        RedirectGuard.isSensitiveAuthOrChallengeUrl(
            'https://accounts.google.com/gsi/client'),
        isTrue,
      );
    });


    test('allows Google /sorry/index reCAPTCHA and post-solve redirect back to search', () async {
      const searchUrl = 'https://www.google.com/search?q=yts';
      const sorryUrl =
          'https://www.google.com/sorry/index?continue=https://www.google.com/search%3Fq%3Dyts&q=EgQ';

      expect(RedirectGuard.isSensitiveAuthOrChallengeUrl(sorryUrl), isTrue);
      expect(
        RedirectGuard.isSensitiveAuthOrChallengeUrl(
            'https://www.google.com/recaptcha/api2/anchor?k=abc'),
        isTrue,
      );

      final guard = RedirectGuard();
      // 1. User searches on Google
      final r1 = await guard.evaluate(
        tabId: 'tab_sorry',
        navigatingTo: searchUrl,
        hasGesture: true,
      );
      expect(r1.decision, RedirectDecision.ignore);

      // 2. Google redirects to /sorry/index
      final r2 = await guard.evaluate(
        tabId: 'tab_sorry',
        navigatingTo: sorryUrl,
        hasGesture: false,
      );
      expect(r2.decision, RedirectDecision.ignore);

      // 3. After solving reCAPTCHA, Google redirects back to the exact same search URL
      final r3 = await guard.evaluate(
        tabId: 'tab_sorry',
        navigatingTo: searchUrl,
        hasGesture: false,
      );
      expect(r3.decision, RedirectDecision.ignore);
    });

    test('RedirectGuard.evaluate does not loop-block post-OAuth return navigation',
        () async {
      final guard = RedirectGuard();
      const tabId = 'tab-oauth';

      final r1 = await guard.evaluate(
        tabId: tabId,
        navigatingTo: 'https://app.example.com/login',
      );
      expect(r1.decision, isNot(RedirectDecision.block));

      final r2 = await guard.evaluate(
        tabId: tabId,
        navigatingTo:
            'https://accounts.google.com/o/oauth2/v2/auth?client_id=abc',
      );
      expect(r2.decision, isNot(RedirectDecision.block));

      // Returning to the original site after OAuth must NOT be loop-blocked
      final r3 = await guard.evaluate(
        tabId: tabId,
        navigatingTo: 'https://app.example.com/login',
      );
      expect(r3.decision, isNot(RedirectDecision.block));
    });
  });

  group('HTTPS-Only Localhost & Private LAN Guard', () {
    test('skips localhost, loopback, and RFC 1918 LAN addresses', () {
      expect(RedirectGuard.shouldSkipHttpsUpgrade('http://localhost:3000'), isTrue);
      expect(RedirectGuard.shouldSkipHttpsUpgrade('http://127.0.0.1:8080/api'), isTrue);
      expect(RedirectGuard.shouldSkipHttpsUpgrade('http://[::1]:5000'), isTrue);
      expect(RedirectGuard.shouldSkipHttpsUpgrade('http://192.168.1.1/'), isTrue);
      expect(RedirectGuard.shouldSkipHttpsUpgrade('http://10.0.0.42/admin'), isTrue);
      expect(RedirectGuard.shouldSkipHttpsUpgrade('http://172.16.0.1/'), isTrue);
      expect(RedirectGuard.shouldSkipHttpsUpgrade('http://172.31.255.1/'), isTrue);
      expect(RedirectGuard.shouldSkipHttpsUpgrade('http://printer.local/'), isTrue);
    });

    test('upgrades public HTTP URLs', () {
      expect(RedirectGuard.shouldSkipHttpsUpgrade('http://example.com'), isFalse);
      expect(RedirectGuard.shouldSkipHttpsUpgrade('http://172.32.0.1/'), isFalse);
      expect(RedirectGuard.shouldSkipHttpsUpgrade('http://8.8.8.8/'), isFalse);
    });
  });

  group('Fingerprint & Early Script Safety Guards', () {
    test('fingerprintHideJs bails out on Google Auth & Cloudflare and preserves Android native userAgentData',
        () {
      const js = FingerprintManager.fingerprintHideJs;
      expect(js, contains('accounts.google.com'));
      expect(js, contains('challenges.cloudflare.com'));
      expect(js, contains('login.microsoftonline.com'));
      expect(js, contains('appleid.apple.com'));
      // Must only spoof userAgentData/platform in Desktop Mode or iOS Safari
      expect(js, contains('else if (isWindows || isMac)'));
      expect(js, isNot(contains('Linux armv81')));
    });

    test('early sniffer and window.open defuser bail out on Google Auth & SSO domains',
        () {
      expect(ScriptInjector.kMediaSnifferEarlyJs, contains('accounts.google.com'));
      expect(ScriptInjector.kMediaSnifferEarlyJs, contains('/o/oauth2'));
      expect(ScriptInjector.kWindowOpenDefuserJs, contains('accounts.google.com'));
      expect(ScriptInjector.kWindowOpenDefuserJs, contains('/gsi/'));
    });
  });

  group('O(1) Infrastructure Whitelist Lookup', () {
    test('matches exact hosts and subdomains without false positives', () {
      expect(isBrowserWhitelistedInfraHost('google.com'), isTrue);
      expect(isBrowserWhitelistedInfraHost('accounts.google.com'), isTrue);
      expect(isBrowserWhitelistedInfraHost('fonts.gstatic.com'), isTrue);
      expect(isBrowserWhitelistedInfraHost('sub.challenges.cloudflare.com'), isTrue);
      expect(isBrowserWhitelistedInfraHost('CHALLENGES.CLOUDFLARE.COM'), isTrue);

      // Must NOT match unrelated or lookalike domains
      expect(isBrowserWhitelistedInfraHost('notgoogle.com'), isFalse);
      expect(isBrowserWhitelistedInfraHost('doubleclick.net'), isFalse);
      expect(isBrowserWhitelistedInfraHost('ad-tracker.example.com'), isFalse);
      expect(isBrowserWhitelistedInfraHost(''), isFalse);
    });
  });
}
