import 'dart:async';

import 'package:dio/dio.dart';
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

/// Lightweight HEAD probe snapshot used to verify that a refreshed download
/// URL points to the same file before resuming a partial transfer.
class RefreshedLinkProbeResult {
  final int statusCode;
  final int? contentLength;
  final String? etag;
  final String? contentType;

  const RefreshedLinkProbeResult({
    required this.statusCode,
    this.contentLength,
    this.etag,
    this.contentType,
  });
}

typedef ExpiredUrlRefreshRunner = Future<RefreshedDownloadLink?> Function({
  required String pageUrl,
  required String expiredUrl,
  String? expectedFileName,
  String? userAgent,
  required Duration timeout,
});

typedef ExpiredUrlHeadProbe = Future<RefreshedLinkProbeResult?> Function(
  String url,
  Map<String, String> headers,
  Duration timeout,
);

/// Automatically refreshes expired HTTP download URLs (403/410) by reloading
/// the originating [pageUrl] inside a headless WebView, syncing fresh cookies,
/// intercepting the resulting download request (via `onDownloadStartRequest`
/// or `onLoadResource` fallback), and optionally verifying file identity with
/// a lightweight `HEAD` probe before resuming.
class ExpiredUrlRefresher {
  ExpiredUrlRefresher({
    ExpiredUrlRefreshRunner? runner,
    ExpiredUrlHeadProbe? headProbe,
    this.defaultTimeout = const Duration(seconds: 25),
    this.probeTimeout = const Duration(seconds: 8),
  })  : _runner = runner,
        _headProbe = headProbe;

  static final ExpiredUrlRefresher instance = ExpiredUrlRefresher();

  /// Test hook so unit tests can stub out the headless WebView cleanly.
  @visibleForTesting
  static ExpiredUrlRefreshRunner? testRunnerOverride;

  /// Test hook so unit tests can stub out the HEAD identity probe cleanly.
  @visibleForTesting
  static ExpiredUrlHeadProbe? testHeadProbeOverride;

  final ExpiredUrlRefreshRunner? _runner;
  final ExpiredUrlHeadProbe? _headProbe;
  final Duration defaultTimeout;
  final Duration probeTimeout;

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

  /// Verifies that a HEAD probe result matches the original partial file's
  /// identity (status 2xx, non-HTML when expecting a binary file, matching
  /// `Content-Length`, and non-conflicting strong `ETag`).
  static bool verifyRefreshedIdentity({
    required RefreshedLinkProbeResult probe,
    int expectedFileSize = 0,
    String? expectedFileName,
    String? expectedEtag,
  }) {
    if (probe.statusCode < 200 || probe.statusCode >= 300) {
      return false;
    }

    final ct = (probe.contentType ?? '').toLowerCase();
    final expectedExt =
        expectedFileName != null ? _extensionOf(expectedFileName) : '';
    final expectsHtml = expectedExt == 'html' || expectedExt == 'htm';
    if (!expectsHtml &&
        (ct.contains('text/html') || ct.contains('application/xhtml+xml'))) {
      return false;
    }

    if (expectedFileSize > 0 &&
        probe.contentLength != null &&
        probe.contentLength! > 0 &&
        probe.contentLength != expectedFileSize) {
      return false;
    }

    final origEtag = expectedEtag?.trim() ?? '';
    final newEtag = probe.etag?.trim() ?? '';
    if (origEtag.isNotEmpty &&
        newEtag.isNotEmpty &&
        !origEtag.startsWith('W/') &&
        !newEtag.startsWith('W/') &&
        origEtag != newEtag) {
      return false;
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

  static bool _looksLikeExpectedResource(
    String candidateUrl,
    String? expectedFileName,
  ) {
    if (expectedFileName == null || expectedFileName.trim().isEmpty) {
      return false;
    }
    final uri = Uri.tryParse(candidateUrl);
    if (uri == null) return false;
    final lowerPath = Uri.decodeComponent(uri.path).toLowerCase();
    final lowerExpected = expectedFileName.trim().toLowerCase();
    if (lowerPath.endsWith('/$lowerExpected') || lowerPath == lowerExpected) {
      return true;
    }
    final cdHint = uri.queryParameters['response-content-disposition'] ??
        uri.queryParameters['content-disposition'] ??
        '';
    if (cdHint.toLowerCase().contains('attachment')) {
      return true;
    }
    return false;
  }

  Future<RefreshedLinkProbeResult?> _probeCandidate(
    String url,
    Map<String, String> headers,
  ) async {
    final probeOverride = _headProbe ?? testHeadProbeOverride;
    if (probeOverride != null) {
      try {
        final Future<RefreshedLinkProbeResult?> future = () async {
          return await probeOverride(url, headers, probeTimeout);
        }();
        return await future.timeout(probeTimeout, onTimeout: () => null);
      } catch (_) {
        return null;
      }
    }

    final dio = Dio(BaseOptions(
      connectTimeout: probeTimeout,
      receiveTimeout: probeTimeout,
      followRedirects: true,
      maxRedirects: 5,
      validateStatus: (status) => status != null && status < 500,
    ));
    try {
      final res = await dio.head<dynamic>(
        url,
        options: Options(headers: headers),
      );
      final rawLen = res.headers.value(Headers.contentLengthHeader);
      return RefreshedLinkProbeResult(
        statusCode: res.statusCode ?? 0,
        contentLength: rawLen != null ? int.tryParse(rawLen) : null,
        etag: res.headers.value('etag'),
        contentType: res.headers.value(Headers.contentTypeHeader),
      );
    } catch (_) {
      return null;
    } finally {
      dio.close(force: true);
    }
  }

  /// Attempts to obtain a fresh download URL + cookies for [expiredUrl] by
  /// visiting [pageUrl]. When [verifyIdentity] is true (and a probe succeeds),
  /// verifies that the refreshed URL matches [expectedFileSize],
  /// [expectedFileName], and [expectedEtag] before returning.
  Future<RefreshedDownloadLink?> refresh({
    required String pageUrl,
    required String expiredUrl,
    String? expectedFileName,
    int expectedFileSize = 0,
    String? expectedEtag,
    String? userAgent,
    bool verifyIdentity = false,
    Duration? timeout,
  }) async {
    if (!isValidRefreshPageUrl(pageUrl)) return null;
    final effectiveTimeout = timeout ?? defaultTimeout;

    RefreshedDownloadLink? result;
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
        result = await future.timeout(
          effectiveTimeout,
          onTimeout: () => null,
        );
      } catch (_) {
        return null;
      }
    } else {
      result = await _runHeadlessWebView(
        pageUrl: pageUrl,
        expiredUrl: expiredUrl,
        expectedFileName: expectedFileName,
        userAgent: userAgent,
        timeout: effectiveTimeout,
      );
    }

    if (result == null) return null;
    if (!isAcceptableCandidateUrl(
      result.url,
      expectedFileName: expectedFileName,
    )) {
      return null;
    }

    if (verifyIdentity) {
      final probe = await _probeCandidate(result.url, result.headers);
      if (probe != null &&
          !verifyRefreshedIdentity(
            probe: probe,
            expectedFileSize: expectedFileSize,
            expectedFileName: expectedFileName,
            expectedEtag: expectedEtag,
          )) {
        return null;
      }
    }

    return result;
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

    Future<Map<String, String>> collectHeaders(String targetUrl) async {
      final headers = <String, String>{'Referer': pageUrl};
      if (userAgent != null && userAgent.trim().isNotEmpty) {
        headers['User-Agent'] = userAgent.trim();
      }
      try {
        final cookies = await CookieManager.instance().getCookies(
          url: WebUri(targetUrl),
        );
        if (cookies.isNotEmpty) {
          headers['Cookie'] =
              cookies.map((c) => '${c.name}=${c.value}').join('; ');
        }
      } catch (_) {}
      return headers;
    }

    try {
      headless = HeadlessInAppWebView(
        initialUrlRequest: URLRequest(url: WebUri(pageUrl)),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          useOnDownloadStart: true,
          useOnLoadResource: true,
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
          final headers = await collectHeaders(newUrl);
          completeOnce(RefreshedDownloadLink(url: newUrl, headers: headers));
        },
        onLoadResource: (controller, resource) async {
          if (completer.isCompleted) return;
          final resUrl = resource.url?.toString() ?? '';
          if (resUrl.isEmpty || resUrl == expiredUrl) return;
          if (!_looksLikeExpectedResource(resUrl, expectedFileName)) return;
          if (!isAcceptableCandidateUrl(
            resUrl,
            expectedFileName: expectedFileName,
          )) {
            return;
          }
          final headers = await collectHeaders(resUrl);
          completeOnce(RefreshedDownloadLink(url: resUrl, headers: headers));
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
      return null;
    } finally {
      timer?.cancel();
      try {
        await headless?.dispose();
      } catch (_) {}
    }
  }
}
