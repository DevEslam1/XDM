import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'engine/ssrf_guard.dart';

/// Result returned when an expired download link is refreshed in the background.
class RefreshedDownloadLink {
  final String url;
  final Map<String, String> headers;

  const RefreshedDownloadLink({
    required this.url,
    this.headers = const {},
  });
}

typedef ExpiredUrlRefreshRunner = Future<RefreshedDownloadLink?> Function({
  required String pageUrl,
  required String expiredUrl,
  String? expectedFileName,
  String? userAgent,
  required Duration timeout,
});

/// Automatically refreshes expired HTTP download URLs (403/410) by reloading
/// the originating [pageUrl] inside a headless WebView, syncing fresh cookies,
/// and intercepting the resulting download request.
class ExpiredUrlRefresher {
  ExpiredUrlRefresher({
    ExpiredUrlRefreshRunner? runner,
    this.defaultTimeout = const Duration(seconds: 25),
  }) : _runner = runner;

  static final ExpiredUrlRefresher instance = ExpiredUrlRefresher();

  /// Test hook so unit tests can stub out the headless WebView cleanly.
  @visibleForTesting
  static ExpiredUrlRefreshRunner? testRunnerOverride;

  final ExpiredUrlRefreshRunner? _runner;
  final Duration defaultTimeout;

  /// Validates that [pageUrl] is a safe public HTTP(S) URL suitable for
  /// headless refresh.
  static bool isValidRefreshPageUrl(String? pageUrl) {
    if (pageUrl == null) return false;
    final trimmed = pageUrl.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    if (_isBlockedHost(uri.host)) return false;
    return true;
  }

  /// Checks whether a candidate intercepted download URL looks like a valid
  /// direct download (skipping `blob:`, `data:`, `about:`, and mismatched ad
  /// URLs when [expectedFileName] is provided).
  static bool isAcceptableCandidateUrl(
    String candidateUrl, {
    String? expectedFileName,
  }) {
    final trimmed = candidateUrl.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    if (uri.host.isEmpty || _isBlockedHost(uri.host)) return false;

    if (expectedFileName != null && expectedFileName.trim().isNotEmpty) {
      final expectedExt = _extensionOf(expectedFileName);
      final candidateExt = _extensionOf(uri.path);
      // Reject obvious HTML/JS ad redirects if we expect a binary/archive/media file
      if (expectedExt.isNotEmpty &&
          const {'html', 'htm', 'php', 'asp', 'aspx', 'js', 'css'}
              .contains(candidateExt)) {
        return false;
      }
    }
    return true;
  }

  static bool _isBlockedHost(String host) {
    final lower = host.trim().toLowerCase();
    if (lower.isEmpty ||
        lower == 'localhost' ||
        lower.endsWith('.localhost') ||
        lower.endsWith('.local')) {
      return true;
    }
    return SsrfGuard.isBlockedHost(lower);
  }

  static String _extensionOf(String pathOrName) {
    final lower = pathOrName.toLowerCase();
    final slash = lower.lastIndexOf('/');
    final base = slash >= 0 ? lower.substring(slash + 1) : lower;
    final dot = base.lastIndexOf('.');
    if (dot < 0 || dot == base.length - 1) return '';
    return base.substring(dot + 1);
  }

  /// Attempts to obtain a fresh download URL + cookies for [expiredUrl] by
  /// visiting [pageUrl]. Returns `null` on invalid input, timeout, or failure.
  Future<RefreshedDownloadLink?> refresh({
    required String pageUrl,
    required String expiredUrl,
    String? expectedFileName,
    String? userAgent,
    Duration? timeout,
  }) async {
    if (!isValidRefreshPageUrl(pageUrl)) return null;
    final effectiveTimeout = timeout ?? defaultTimeout;

    final override = _runner ?? testRunnerOverride;
    if (override != null) {
      try {
        final Future<RefreshedDownloadLink?> future = () async {
          return await override(
            pageUrl: pageUrl,
            expiredUrl: expiredUrl,
            expectedFileName: expectedFileName,
            userAgent: userAgent,
            timeout: effectiveTimeout,
          );
        }();
        final result = await future.timeout(
          effectiveTimeout,
          onTimeout: () => null,
        );
        if (result == null) return null;
        if (!isAcceptableCandidateUrl(
          result.url,
          expectedFileName: expectedFileName,
        )) {
          return null;
        }
        return result;
      } catch (_) {
        return null;
      }
    }

    return _runHeadlessWebView(
      pageUrl: pageUrl,
      expiredUrl: expiredUrl,
      expectedFileName: expectedFileName,
      userAgent: userAgent,
      timeout: effectiveTimeout,
    );
  }

  Future<RefreshedDownloadLink?> _runHeadlessWebView({
    required String pageUrl,
    required String expiredUrl,
    String? expectedFileName,
    String? userAgent,
    required Duration timeout,
  }) async {
    final completer = Completer<RefreshedDownloadLink?>();
    Timer? timer;
    HeadlessInAppWebView? headless;

    void completeOnce(RefreshedDownloadLink? value) {
      if (!completer.isCompleted) {
        completer.complete(value);
      }
    }

    try {
      headless = HeadlessInAppWebView(
        initialUrlRequest: URLRequest(url: WebUri(pageUrl)),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          useOnDownloadStart: true,
          thirdPartyCookiesEnabled: true,
          userAgent: userAgent,
        ),
        onDownloadStartRequest: (controller, downloadStartRequest) async {
          final newUrl = downloadStartRequest.url.toString();
          if (!isAcceptableCandidateUrl(
            newUrl,
            expectedFileName: expectedFileName,
          )) {
            return;
          }
          final headers = <String, String>{
            'Referer': pageUrl,
          };
          if (userAgent != null && userAgent.isNotEmpty) {
            headers['User-Agent'] = userAgent;
          }
          try {
            final cookies = await CookieManager.instance().getCookies(
              url: WebUri(newUrl),
            );
            final fallbackCookies = cookies.isEmpty
                ? await CookieManager.instance().getCookies(
                    url: WebUri(pageUrl),
                  )
                : cookies;
            if (fallbackCookies.isNotEmpty) {
              headers['Cookie'] = fallbackCookies
                  .map((c) => '${c.name}=${c.value}')
                  .join('; ');
            }
          } catch (_) {}

          completeOnce(RefreshedDownloadLink(url: newUrl, headers: headers));
        },
        onReceivedError: (controller, request, error) {
          if (request.isForMainFrame == true) {
            completeOnce(null);
          }
        },
      );

      timer = Timer(timeout, () => completeOnce(null));
      await headless.run();
      return await completer.future;
    } catch (_) {
      completeOnce(null);
      return null;
    } finally {
      timer?.cancel();
      try {
        await headless?.dispose();
      } catch (_) {}
    }
  }
}
