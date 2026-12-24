import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';

import '../../../core/services/redirect_guard.dart';
import '../models/browser_tab.dart';
import 'ad_blocker_service.dart';

/// Thin delegate around [AdBlockerService] used by the browser screen.
///
/// Owns the block decision and the ad-blocking script/CSS injection so the
/// screen only wires WebView callbacks to it.
///
/// Injection order per page load:
///   1. `injectAntiDetect` — stealth layer (called first at onPageStarted)
///   2. `injectEarly`      — popup/redirect blocker + iframe/script blocker
///   3. *page renders*
///   4. `injectInto`       — CSS hiding + late DOM cleanup
class AdBlockerDelegate {
  AdBlockerDelegate({AdBlockerService? service})
      : _adBlocker = service ?? AdBlockerService.instance;

  final AdBlockerService _adBlocker;
  static final _log = Logger('ad_blocker_delegate');

  AdBlockerService get service => _adBlocker;
  bool get isEnabled => _adBlocker.isEnabled;

  List<String> get customRules => _adBlocker.customRules;

  List<ContentBlocker> get contentBlockers => _adBlocker.contentBlockers;

  String get dynamicDomainsJson => _adBlocker.dynamicDomainsJson;

  String get antiDetectJs => _adBlocker.antiDetectJs;

  String get earlyJs => _adBlocker.earlyJs;

  void addListener(VoidCallback listener) => _adBlocker.addListener(listener);
  void removeListener(VoidCallback listener) =>
      _adBlocker.removeListener(listener);

  Future<void> init() => _adBlocker.init();

  Future<void> setEnabled(bool value) => _adBlocker.setEnabled(value);

  Future<void> addCustomRule(String rule) => _adBlocker.addCustomRule(rule);

  Future<void> removeCustomRule(String rule) =>
      _adBlocker.removeCustomRule(rule);

  Future<void> toggle() => _adBlocker.setEnabled(!_adBlocker.isEnabled);

  /// Whether the user explicitly disabled Site Shield for [domainOrUrl].
  bool isUserAllowListed(String domainOrUrl) =>
      _adBlocker.isUserAllowListed(domainOrUrl);

  /// Whether a navigation/resource request to [url] (on optional [pageUrl])
  /// should be blocked. Always false while disabled or when [pageUrl] has
  /// Site Shield turned off by the user.
  bool shouldBlock(String url, {String? pageUrl}) =>
      _adBlocker.isEnabled && _adBlocker.shouldBlockUrl(url, pageUrl: pageUrl);

  /// Records a manually blocked request (e.g. cancelled iframe navigation).
  void recordBlocked(String url) => _adBlocker.recordBlockedRequest(url);

  Future<void> _eval(
      InAppWebViewController? ctrl, String source, String tag) async {
    if (ctrl == null || source.isEmpty) return;
    try {
      await ctrl.evaluateJavascript(source: source).catchError((_) => null);
    } on MissingPluginException {
      // WebView channel was disposed (e.g. hot restart) — ignore silently.
    } catch (e) {
      _log.warning('[ad_blocker_delegate] $tag failed: $e');
    }
  }

  /// Injects stealth anti-detection JS (fetch/XHR interceptor + anti-adblock
  /// globals). Skipped when disabled or when Site Shield is off for [tab.url].
  void injectAntiDetect(BrowserTab tab) {
    if (!_adBlocker.isEnabled ||
        isUserAllowListed(tab.url) ||
        RedirectGuard.isSensitiveAuthOrChallengeUrl(tab.url)) {
      return;
    }
    _eval(tab.controller, _adBlocker.antiDetectJs, 'antiDetect');
  }

  /// Injects early-phase JS (popup/redirect blocker for ad domains).
  /// Skipped when disabled or when Site Shield is off for [tab.url].
  void injectEarly(BrowserTab tab) {
    if (!_adBlocker.isEnabled ||
        isUserAllowListed(tab.url) ||
        RedirectGuard.isSensitiveAuthOrChallengeUrl(tab.url)) {
      return;
    }
    _eval(
      tab.controller,
      'window.__xdmDynamicAdDomains = ${_adBlocker.dynamicDomainsJson};',
      'dynamicDomains',
    );
    _eval(tab.controller, _adBlocker.earlyJs, 'earlyJs');
  }

  String cssRulesForUrl(String url) => _adBlocker.cssRulesForUrl(url);

  /// Applies cosmetic CSS styling on [tab], or removes `#xdm-adblock-css` if
  /// ad blocking is disabled or Site Shield is off for [tab.url].
  void injectInto(BrowserTab tab) {
    final ctrl = tab.controller;
    if (ctrl == null) return;
    final url = tab.url;

    if (!_adBlocker.isEnabled ||
        isUserAllowListed(url) ||
        RedirectGuard.isSensitiveAuthOrChallengeUrl(url)) {
      _eval(
        ctrl,
        "(function(){var s=document.getElementById('xdm-adblock-css');if(s)s.remove();})();",
        'CSS-remove',
      );
      return;
    }

    final css = cssRulesForUrl(url);
    if (css.isEmpty) return;
    final cssJson = jsonEncode(css);
    _eval(
      ctrl,
      '''
(function() {
  var s = document.getElementById('xdm-adblock-css');
  if (!s) {
    s = document.createElement('style');
    s.id = 'xdm-adblock-css';
    var root = document.head || document.documentElement;
    if (root) root.appendChild(s);
  }
  s.textContent = $cssJson;
})();
''',
      'CSS',
    );
  }
}
