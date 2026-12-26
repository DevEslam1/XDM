import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:dmx/core/services/logging_service.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path/path.dart' as p;

import '../../../core/utils/file_utils.dart';
import '../../../core/utils/url_utils.dart';
import '../../downloads/models/download_task.dart';
import '../../downloads/provider/download_provider.dart';
import '../models/browser_tab.dart';
import 'ad_blocker_service.dart';
import 'browser_detector.dart';
import 'fingerprint_manager.dart';
import 'media_sniffer.dart';

/// Result of content-type verification via HEAD/streamed GET.
class ContentCheckResult {
  final String finalUrl;
  final String contentType;
  final String contentDisposition;
  final int contentLength;
  final int statusCode;
  final bool sniffedHtmlBody;
  final bool isInconclusive;

  const ContentCheckResult({
    required this.finalUrl,
    required this.contentType,
    required this.contentDisposition,
    this.contentLength = 0,
    this.statusCode = 200,
    this.sniffedHtmlBody = false,
    this.isInconclusive = false,
  });

  static const List<String> _nonDownloadableMimePrefixes = [
    'text/html',
    'text/plain',
    'text/xml',
    'text/css',
    'text/javascript',
    'application/xhtml+xml',
    'application/json',
    'application/ld+json',
    'application/xml',
    'application/javascript',
    'application/x-javascript',
    'application/rss+xml',
    'application/atom+xml',
  ];

  /// Inspects up to the first 1 KB of response bytes to detect HTML pages or
  /// Cloudflare/anti-bot challenge pages even when mislabeled by the server.
  static bool looksLikeHtmlBytes(List<int> bytes) {
    if (bytes.isEmpty) return false;
    final sample = bytes.length > 1024 ? bytes.sublist(0, 1024) : bytes;
    var text = utf8.decode(sample, allowMalformed: true).trimLeft();
    // Strip UTF-8 BOM if present
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1).trimLeft();
    }
    final lower = text.toLowerCase();
    return lower.startsWith('<!doctype html') ||
        lower.startsWith('<html') ||
        lower.startsWith('<head') ||
        lower.startsWith('<body') ||
        lower.startsWith('<title') ||
        lower.startsWith('<!--') && lower.contains('<html') ||
        lower.contains('cf-browser-verification') ||
        lower.contains('/cdn-cgi/challenge-platform') ||
        (lower.contains('<title>just a moment') && lower.contains('<html'));
  }

  /// Extracts the filename from `Content-Disposition` (`filename*=` or `filename=`),
  /// or returns `null` if none is present.
  String? get suggestedFileName =>
      DownloadInterceptor.parseFilenameFromContentDisposition(
        contentDisposition,
      );

  /// True when the server response is clearly a web page rather than a file.
  bool get isHtmlPage {
    if (isInconclusive) return false;
    final lowerCd = contentDisposition.toLowerCase();
    final lowerCt = contentType.toLowerCase();
    if (sniffedHtmlBody) return true;
    if (lowerCd.contains('attachment')) return false;
    return lowerCt.contains('text/html') ||
        lowerCt.contains('application/xhtml+xml');
  }

  bool get isBinaryDownload {
    if (isInconclusive || statusCode >= 400 || sniffedHtmlBody) return false;
    final lowerCd = contentDisposition.toLowerCase();
    final lowerCt = contentType.toLowerCase().trim();
    if (lowerCd.contains('attachment')) return true;
    if (lowerCt.isEmpty) return false;
    if (_nonDownloadableMimePrefixes.any(lowerCt.startsWith)) {
      return false;
    }
    return lowerCt.startsWith('application/') ||
        lowerCt.startsWith('video/') ||
        lowerCt.startsWith('audio/') ||
        lowerCt.startsWith('image/');
  }
}

/// Outcome of [DownloadInterceptor.startDirectDownload].
enum InterceptDownloadStatus {
  /// A task with the same URL already finished.
  alreadyCompleted,

  /// A task with the same URL is downloading or queued.
  alreadyInProgress,

  /// A paused/failed task with the same URL was resumed instead.
  resumed,

  /// A new task was queued successfully.
  queued,

  /// Queuing failed — see [InterceptDownloadResult.errorMessage].
  failed,

  /// Nothing happened (no active tab available).
  skipped,
}

class InterceptDownloadResult {
  const InterceptDownloadResult(this.status, [this.errorMessage]);
  final InterceptDownloadStatus status;
  final String? errorMessage;
}

/// Decides when a navigation is a download and hands it off to
/// [DownloadProvider] (REFACTOR B extraction from `_BrowserScreenState`).
class DownloadInterceptor {
  static const Set<String> _supportedDownloadSchemes = {
    'http',
    'https',
    'ftp',
    'magnet',
  };

  DownloadInterceptor({
    required this.resolveDownloadProvider,
    required this.resolveActiveTab,
  });

  /// Lazily resolves the download provider (Provider lookup on the screen).
  final DownloadProvider Function() resolveDownloadProvider;

  /// Returns the active tab, or null when none is available.
  final BrowserTab? Function() resolveActiveTab;

  /// URLs the user chose to keep browsing instead of downloading.
  final LinkedHashSet<String> _bypassedSniffUrls = LinkedHashSet<String>();

  /// Bounded redirect/interception loop tracker (`normalizedUrl -> timestamps`).
  final LinkedHashMap<String, List<DateTime>> _interceptHistory =
      LinkedHashMap<String, List<DateTime>>();

  final List<Map<String, String>> _interceptedList = [];
  List<Map<String, String>> get interceptedList =>
      List.unmodifiable(_interceptedList);
  int get interceptedCount => _interceptedList.length;

  /// Returns true if [url] has a scheme supported by the download manager
  /// (`http`, `https`, `ftp`, `magnet`), rejecting `blob:`, `data:`, `intent:`,
  /// `javascript:`, `about:`, etc.
  /// Encodes raw spaces in HTTP(S)/FTP URLs (e.g. `CapCut v20.7.0 (Pro).apk`)
  /// without double-encoding existing `%XX` sequences.
  static String sanitizeDownloadUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return trimmed;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('magnet:')) return trimmed;
    if (trimmed.contains(' ')) {
      return trimmed.replaceAll(' ', '%20');
    }
    return trimmed;
  }

  static bool isSupportedDownloadScheme(String url) {
    final trimmed = sanitizeDownloadUrl(url);
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('magnet:')) return true;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) return false;
    final scheme = uri.scheme.toLowerCase();
    if (!_supportedDownloadSchemes.contains(scheme)) return false;
    if (scheme != 'magnet' && uri.host.isEmpty) return false;
    return true;
  }

  void recordIntercepted(String url, String fileName) {
    _interceptedList.add({
      'url': url,
      'fileName': fileName,
      'time': DateTime.now().toIso8601String(),
    });
    if (_interceptedList.length > 100) {
      _interceptedList.removeAt(0);
    }
  }

  void clearIntercepted() {
    _interceptedList.clear();
  }

  String _normalizeBypassKey(String url) {
    try {
      final uri = Uri.parse(url);
      if (uri.scheme.isEmpty || uri.host.isEmpty) {
        return url.split('?').first.split('#').first;
      }
      return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}${uri.path}';
    } catch (e, st) {
      LoggingService.logger('DownloadInterceptor')
          .warning('Operation failed with fallback', e, st);
      return url.split('?').first.split('#').first;
    }
  }

  /// Marks [url] so its next navigation is allowed through untouched.
  void addBypass(String url) {
    _bypassedSniffUrls.add(url);
    _bypassedSniffUrls.add(_normalizeBypassKey(url));
    while (_bypassedSniffUrls.length > 200) {
      _bypassedSniffUrls.remove(_bypassedSniffUrls.first);
    }
  }

  /// Non-consuming check whether [url] is currently bypassed.
  bool isBypassed(String url) {
    final key = _normalizeBypassKey(url);
    return _bypassedSniffUrls.contains(url) || _bypassedSniffUrls.contains(key);
  }

  /// One-shot check: returns true (and clears the mark) if [url] or domain+path was bypassed.
  bool consumeBypass(String url) {
    final key = _normalizeBypassKey(url);
    final exact = _bypassedSniffUrls.remove(url);
    final normalized = _bypassedSniffUrls.remove(key);
    return exact || normalized;
  }

  bool _isLoopingIntercept(String url) {
    final now = DateTime.now();
    final key = _normalizeBypassKey(url);
    final history = _interceptHistory.putIfAbsent(key, () => <DateTime>[]);
    history.removeWhere(
      (t) => now.difference(t) > const Duration(seconds: 6),
    );
    if (_interceptHistory.length > 100) {
      _interceptHistory.remove(_interceptHistory.keys.first);
    }
    if (history.length >= 3) {
      return true;
    }
    history.add(now);
    return false;
  }

  // Shared Dio instance — reusing connections across content checks
  // avoids the overhead of creating a new HttpClient per call.
  Dio? _dioInstance;
  bool _isDisposed = false;

  Dio get _dio {
    final existing = _dioInstance;
    if (existing != null) return existing;
    final created = Dio(BaseOptions(
      connectTimeout: const Duration(milliseconds: 2500),
      receiveTimeout: const Duration(milliseconds: 2500),
      followRedirects: false,
      validateStatus: (s) => true,
    ));
    _dioInstance = created;
    return created;
  }

  /// Reusable HEAD-then-streamed-GET verification logic.
  /// Immediately closes the fallback GET stream after reading response headers
  /// so multi-gigabyte binary files are never drained into memory.
  Future<ContentCheckResult> verifyContentType(
    String url, {
    String? referer,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    if (_isDisposed) {
      return ContentCheckResult(
        finalUrl: url,
        contentType: '',
        contentDisposition: '',
        isInconclusive: true,
      );
    }
    final trimmed = sanitizeDownloadUrl(url);
    final parsedUri = Uri.tryParse(trimmed);
    if (parsedUri == null ||
        !parsedUri.hasScheme ||
        (parsedUri.scheme != 'http' && parsedUri.scheme != 'https') ||
        parsedUri.host.isEmpty) {
      return ContentCheckResult(
        finalUrl: url,
        contentType: '',
        contentDisposition: '',
        isInconclusive: true,
      );
    }

    try {
      String origin = '';
      if (referer != null && referer.isNotEmpty) {
        final refUri = Uri.tryParse(referer);
        if (refUri != null &&
            (refUri.scheme == 'http' || refUri.scheme == 'https') &&
            refUri.host.isNotEmpty) {
          origin = refUri.origin;
        }
      }
      if (_isDisposed) {
        return ContentCheckResult(
          finalUrl: trimmed,
          contentType: '',
          contentDisposition: '',
          isInconclusive: true,
        );
      }
      final activeTabForProbe = resolveActiveTab();
      final isIncognitoProbe = activeTabForProbe?.isIncognito == true;
      String cookieHeader = '';
      if (!isIncognitoProbe) {
        try {
          final cookieMap = <String, String>{};
          final cookies =
              await CookieManager.instance().getCookies(url: WebUri(trimmed));
          for (final c in cookies) {
            if (c.name.isNotEmpty) cookieMap[c.name] = '${c.value}';
          }
          if (referer != null && referer.isNotEmpty) {
            final refUri = Uri.tryParse(referer);
            if (refUri != null &&
                (refUri.scheme == 'http' || refUri.scheme == 'https') &&
                refUri.host.isNotEmpty &&
                AdBlockerService.isSameSite(Uri.tryParse(trimmed)?.host ?? '', refUri.host)) {
              final refCookies = await CookieManager.instance()
                  .getCookies(url: WebUri(referer));
              for (final c in refCookies) {
                if (c.name.isNotEmpty && !cookieMap.containsKey(c.name)) {
                  cookieMap[c.name] = '${c.value}';
                }
              }
            }
          }
          if (cookieMap.isNotEmpty) {
            cookieHeader = cookieMap.entries
                .map((e) => '${e.key}=${e.value}')
                .join('; ');
          }
        } catch (_) {}
      }
      final headers = <String, String>{
        'User-Agent': 'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        if (!isIncognitoProbe && referer != null && referer.isNotEmpty)
          'Referer': referer,
        if (!isIncognitoProbe && origin.isNotEmpty) 'Origin': origin,
        if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
      };

      final dio = _dio;

      String finalUrl = trimmed;
      String contentType = '';
      String contentDisposition = '';
      int contentLength = 0;
      int statusCode = 0;
      bool sniffedHtmlBody = false;

      int parseLength(Headers h) {
        final cl = int.tryParse(h.value('content-length') ?? '');
        if (cl != null && cl > 0) return cl;
        final cr = h.value('content-range') ?? '';
        final slashIdx = cr.lastIndexOf('/');
        if (slashIdx != -1) {
          final total = int.tryParse(cr.substring(slashIdx + 1).trim());
          if (total != null && total > 0) return total;
        }
        return 0;
      }

      Future<({Response<T> response, String resolvedUrl})> requestWithSafeRedirects<T>(
        String initialUrl, {
        required Future<Response<T>> Function(String targetUrl, Map<String, String> reqHeaders) send,
        required Map<String, String> initialHeaders,
      }) async {
        const redirectCodes = {301, 302, 303, 307, 308};
        var currentUrl = initialUrl;
        final currentHeaders = Map<String, String>.from(initialHeaders);
        for (int hop = 0; hop < 8; hop++) {
          final resp = await send(currentUrl, currentHeaders);
          final code = resp.statusCode ?? 0;
          final loc = resp.headers.value('location');
          if (!redirectCodes.contains(code) || loc == null || loc.isEmpty) {
            return (response: resp, resolvedUrl: currentUrl);
          }
          final currentUri = Uri.tryParse(currentUrl);
          final nextUri = currentUri != null
              ? currentUri.resolve(loc)
              : Uri.tryParse(loc);
          if (nextUri == null ||
              (nextUri.scheme != 'http' && nextUri.scheme != 'https') ||
              nextUri.host.isEmpty) {
            return (response: resp, resolvedUrl: currentUrl);
          }
          if (currentUri != null &&
              !AdBlockerService.isSameSite(currentUri.host, nextUri.host)) {
            currentHeaders.remove('Cookie');
            currentHeaders.remove('Origin');
          }
          if (currentUri != null &&
              currentUri.scheme == 'https' &&
              nextUri.scheme == 'http') {
            currentHeaders.remove('Referer');
          }
          currentUrl = nextUri.toString();
          if (hop == 7) {
            return (response: resp, resolvedUrl: currentUrl);
          }
        }
        final finalResp = await send(currentUrl, currentHeaders);
        return (response: finalResp, resolvedUrl: currentUrl);
      }

      bool headSucceeded = false;
      try {
        final result = await requestWithSafeRedirects<void>(
          trimmed,
          initialHeaders: headers,
          send: (targetUrl, reqHeaders) => dio.head<void>(
            targetUrl,
            options: Options(
              responseType: ResponseType.bytes,
              headers: reqHeaders,
              sendTimeout: timeout,
              receiveTimeout: timeout,
            ),
          ),
        );
        final response = result.response;
        statusCode = response.statusCode ?? 0;
        if (statusCode > 0 && statusCode < 400) {
          headSucceeded = true;
          finalUrl = result.resolvedUrl;
          contentType =
              (response.headers.value('content-type') ?? '').toLowerCase();
          // Preserve original casing so filenames in Content-Disposition aren't lowercased.
          contentDisposition =
              response.headers.value('content-disposition') ?? '';
          contentLength = parseLength(response.headers);
        }
      } catch (e, st) {
        LoggingService.logger('DownloadInterceptor')
            .warning('HEAD check failed', e, st);
      }

      // Fall back to streamed GET if HEAD failed/405'd, returned no Content-Type,
      // or returned ambiguous application/octet-stream without Content-Disposition
      // (so we can sniff the first 1 KB for mislabeled HTML / challenge pages).
      final isAmbiguousOctetStream = headSucceeded &&
          contentType.startsWith('application/octet-stream') &&
          !contentDisposition.toLowerCase().contains('attachment');
      final needsStreamedGet = !headSucceeded ||
          (contentType.isEmpty && contentDisposition.isEmpty) ||
          isAmbiguousOctetStream;
      if (needsStreamedGet) {
        final cancelToken = CancelToken();
        try {
          final result = await requestWithSafeRedirects<ResponseBody>(
            trimmed,
            initialHeaders: {
              ...headers,
              'Range': 'bytes=0-1023',
            },
            send: (targetUrl, reqHeaders) => dio.get<ResponseBody>(
              targetUrl,
              cancelToken: cancelToken,
              options: Options(
                responseType: ResponseType.stream,
                headers: reqHeaders,
                sendTimeout: timeout,
                receiveTimeout: timeout,
              ),
            ),
          );
          final response = result.response;
          final getStatus = response.statusCode ?? 0;
          statusCode = getStatus;
          finalUrl = result.resolvedUrl;
          contentType =
              (response.headers.value('content-type') ?? '').toLowerCase();
          contentDisposition =
              response.headers.value('content-disposition') ?? '';
          final parsedLen = parseLength(response.headers);
          if (parsedLen > 0) contentLength = parsedLen;

          // Read at most the first 1 KB to detect mislabeled HTML/Cloudflare
          // pages without ever draining multi-GB binary payloads.
          final stream = response.data?.stream;
          if (stream != null) {
            final prefix = <int>[];
            final completer = Completer<void>();
            late final StreamSubscription<List<int>> sub;
            sub = stream.listen(
              (chunk) {
                if (prefix.length < 1024) {
                  final remaining = 1024 - prefix.length;
                  prefix.addAll(
                    chunk.length <= remaining
                        ? chunk
                        : chunk.sublist(0, remaining),
                  );
                }
                if (prefix.length >= 1024 && !completer.isCompleted) {
                  completer.complete();
                }
              },
              onDone: () {
                if (!completer.isCompleted) completer.complete();
              },
              onError: (_) {
                if (!completer.isCompleted) completer.complete();
              },
              cancelOnError: true,
            );
            try {
              await completer.future.timeout(
                const Duration(milliseconds: 800),
                onTimeout: () {},
              );
            } finally {
              await sub.cancel().timeout(
                    const Duration(milliseconds: 500),
                    onTimeout: () {},
                  );
              if (!cancelToken.isCancelled) {
                cancelToken.cancel('headers_received');
              }
            }
            if (prefix.isNotEmpty &&
                ContentCheckResult.looksLikeHtmlBytes(prefix)) {
              sniffedHtmlBody = true;
            }
          } else if (!cancelToken.isCancelled) {
            cancelToken.cancel('headers_received');
          }
        } catch (e, st) {
          if (e is! DioException || e.type != DioExceptionType.cancel) {
            LoggingService.logger('DownloadInterceptor')
                .warning('Streamed GET check failed', e, st);
          }
        }
      }

      if (statusCode >= 400 && !sniffedHtmlBody) {
        return ContentCheckResult(
          finalUrl: finalUrl,
          contentType: contentType,
          contentDisposition: contentDisposition,
          contentLength: contentLength,
          statusCode: statusCode,
          isInconclusive: true,
        );
      }

      if (contentType.isEmpty &&
          contentDisposition.isEmpty &&
          !sniffedHtmlBody) {
        return ContentCheckResult(
          finalUrl: finalUrl,
          contentType: '',
          contentDisposition: '',
          contentLength: contentLength,
          statusCode: statusCode == 0 ? 200 : statusCode,
          isInconclusive: true,
        );
      }

      return ContentCheckResult(
        finalUrl: finalUrl,
        contentType: contentType,
        contentDisposition: contentDisposition,
        contentLength: contentLength,
        statusCode: statusCode == 0 ? 200 : statusCode,
        sniffedHtmlBody: sniffedHtmlBody,
        isInconclusive: false,
      );
    } catch (_) {
      return ContentCheckResult(
        finalUrl: url,
        contentType: '',
        contentDisposition: '',
        isInconclusive: true,
      );
    }
  }

  void dispose() {
    _isDisposed = true;
    _bypassedSniffUrls.clear();
    _interceptedList.clear();
    _interceptHistory.clear();
    for (final timer in _pendingTimers.values) {
      timer.cancel();
    }
    _pendingTimers.clear();
    _pendingInterceptions.clear();
    _dioInstance?.close(force: true);
    _dioInstance = null;
  }

  /// Fetches WebView cookies for [url] and combines them with Referer and the
  /// active tab's User-Agent for authenticated download handoff.
  Future<Map<String, String>> _buildRequestHeaders(
    String url, {
    String? referer,
    String? userAgent,
    BrowserTab? tab,
  }) async {
    final headers = <String, String>{};
    final uri = Uri.tryParse(url);
    final isHttp =
        uri != null && (uri.scheme == 'http' || uri.scheme == 'https');

    if (referer != null && referer.isNotEmpty) {
      headers['Referer'] = referer;
      final refUri = Uri.tryParse(referer);
      if (refUri != null &&
          (refUri.scheme == 'http' || refUri.scheme == 'https') &&
          refUri.host.isNotEmpty) {
        headers['Origin'] = refUri.origin;
      }
    }

    String ua = (userAgent != null && userAgent.trim().isNotEmpty)
        ? userAgent.trim()
        : FingerprintManager.mobileUserAgent;
    if (userAgent == null || userAgent.trim().isEmpty) {
      try {
        final settings = await tab?.controller?.getSettings();
        if (settings?.userAgent != null && settings!.userAgent!.isNotEmpty) {
          ua = settings.userAgent!;
        }
      } catch (_) {}
    }
    headers['User-Agent'] = ua;

    if (isHttp && tab?.isIncognito != true) {
      try {
        final cookieMap = <String, String>{};
        final cookies = await CookieManager.instance().getCookies(
          url: WebUri(url),
        );
        for (final c in cookies) {
          if (c.name.isNotEmpty) {
            cookieMap[c.name] = '${c.value}';
          }
        }
        // Merge same-site referer cookies (e.g. Cloudflare cf_clearance or
        // file-host session cookies set on root domain when downloading from a
        // storage subdomain like s12.uploadrar.com).
        if (referer != null && referer.isNotEmpty) {
          final refUri = Uri.tryParse(referer);
          if (refUri != null &&
              (refUri.scheme == 'http' || refUri.scheme == 'https') &&
              refUri.host.isNotEmpty &&
              AdBlockerService.isSameSite(uri.host, refUri.host)) {
            final refCookies = await CookieManager.instance().getCookies(
              url: WebUri(referer),
            );
            for (final c in refCookies) {
              if (c.name.isNotEmpty && !cookieMap.containsKey(c.name)) {
                cookieMap[c.name] = '${c.value}';
              }
            }
          }
        }
        // Gofile storage nodes (store*.gofile.io) require the `accountToken`
        // cookie set on https://gofile.io/ even if the download was triggered
        // from a different tab/redirect origin.
        final lowerHost = uri.host.toLowerCase();
        if ((lowerHost == 'gofile.io' || lowerHost.endsWith('.gofile.io')) &&
            !cookieMap.containsKey('accountToken')) {
          final rootCookies = await CookieManager.instance().getCookies(
            url: WebUri('https://gofile.io/'),
          );
          for (final c in rootCookies) {
            if (c.name.isNotEmpty && !cookieMap.containsKey(c.name)) {
              cookieMap[c.name] = '${c.value}';
            }
          }
        }
        if (cookieMap.isNotEmpty) {
          headers['Cookie'] = cookieMap.entries
              .map((e) => '${e.key}=${e.value}')
              .join('; ');
        }
      } catch (e, st) {
        LoggingService.logger('DownloadInterceptor')
            .warning('Failed to read WebView cookies for download', e, st);
      }
    }

    return headers;
  }

  /// Whether a navigation from a page at [tabUrl] to [requestUrl] should be
  /// intercepted as a download.
  bool shouldIntercept({required String tabUrl, required String requestUrl}) {
    if (!isSupportedDownloadScheme(requestUrl)) return false;
    if (MediaSniffer.isYoutubeHost(tabUrl)) return false;
    if (isBypassed(requestUrl)) return false;
    if (!BrowserDetector.isAutoDownloadable(requestUrl)) return false;
    if (_isLoopingIntercept(requestUrl)) return false;
    return true;
  }

  /// Decodes a percent-encoded RFC 5987 string using [charset] (`UTF-8` or `ISO-8859-1`).
  static String _decodeRfc5987Value(String encoded, String charset) {
    final bytes = <int>[];
    final codeUnits = encoded.codeUnits;
    var i = 0;
    while (i < codeUnits.length) {
      if (codeUnits[i] == 0x25 /* % */ && i + 2 < codeUnits.length) {
        final hex = encoded.substring(i + 1, i + 3);
        final byteVal = int.tryParse(hex, radix: 16);
        if (byteVal != null) {
          bytes.add(byteVal);
          i += 3;
          continue;
        }
      }
      bytes.add(codeUnits[i]);
      i++;
    }
    final upperCharset = charset.trim().toUpperCase();
    if (upperCharset == 'ISO-8859-1' || upperCharset == 'LATIN1') {
      return latin1.decode(bytes);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static String _stripPathTraversal(String rawName) {
    var cleaned = rawName.replaceAll('\\', '/').trim();
    if (cleaned.contains('/')) {
      cleaned = cleaned
              .split('/')
              .where((s) => s.isNotEmpty && s != '.' && s != '..')
              .lastOrNull ??
          '';
    }
    return safeFileName(cleaned);
  }

  /// Parses `filename*` (RFC 5987 / RFC 6266, including optional language tags
  /// and UTF-8 / ISO-8859-1 charsets) and `filename` parameters from a
  /// `Content-Disposition` header string.
  String? parseFilenameFromContentDispositionString(String value) =>
      parseFilenameFromContentDisposition(value);

  /// Static RFC 5987 / RFC 6266 `Content-Disposition` filename parser shared by
  /// [ContentCheckResult] and [DownloadInterceptor].
  static String? parseFilenameFromContentDisposition(String value) {
    if (value.trim().isEmpty) return null;

    // 1. RFC 5987 / RFC 6266 extended parameter:
    //    filename*=UTF-8''encoded  OR  filename*=UTF-8'en'encoded  OR quoted
    final extMatch = RegExp(
      r'''filename\*\s*=\s*"?([A-Za-z0-9_-]+)'[^']*'([^";\r\n]+)"?''',
      caseSensitive: false,
    ).firstMatch(value);
    if (extMatch != null) {
      final charset = extMatch.group(1) ?? 'UTF-8';
      final rawVal = (extMatch.group(2) ?? '').trim();
      if (rawVal.isNotEmpty) {
        try {
          final decoded = _decodeRfc5987Value(rawVal, charset);
          final safe = _stripPathTraversal(decoded);
          if (safe.isNotEmpty) return safe;
        } catch (e, st) {
          LoggingService.logger('DownloadInterceptor')
              .warning('RFC 5987 decode fallback', e, st);
          final fallback = _stripPathTraversal(rawVal);
          if (fallback.isNotEmpty) return fallback;
        }
      }
    }

    // 2. Quoted filename="..." (supporting escaped \" inside quotes)
    final quotedMatch = RegExp(
      r'filename\s*=\s*"((?:\\.|[^"\\])*)"',
      caseSensitive: false,
    ).firstMatch(value);
    if (quotedMatch != null) {
      var raw = (quotedMatch.group(1) ?? '')
          .replaceAll(r'\"', '"')
          .replaceAll(r'\\', r'\')
          .trim();
      if (raw.contains('%')) {
        try {
          raw = Uri.decodeComponent(raw);
        } catch (_) {}
      }
      final safe = _stripPathTraversal(raw);
      if (safe.isNotEmpty) return safe;
    }

    // 3. Unquoted filename=token
    final unquotedMatch = RegExp(
      r'filename\s*=\s*([^";\s]+)',
      caseSensitive: false,
    ).firstMatch(value);
    if (unquotedMatch != null) {
      var name = (unquotedMatch.group(1) ?? '').trim();
      if (name.startsWith("'") && name.endsWith("'") && name.length >= 2) {
        name = name.substring(1, name.length - 1).trim();
      }
      if (name.isNotEmpty) {
        final safe = _stripPathTraversal(name);
        if (safe.isNotEmpty) return safe;
      }
    }
    return null;
  }

  final Set<String> _pendingInterceptions = {};
  final Map<String, Timer> _pendingTimers = {};

  Future<InterceptDownloadResult> startDirectDownload(
    String url, {
    String? suggestedName,
    String? type,
    String? downloadPageUrl,
    String? userAgent,
    String? audioUrl,
    int? videoSize,
    int? audioSize,
    String? mimeType,
    int? contentLength,
    String? contentDisposition,
    String? categoryOverride,
    String? savePathOverride,
  }) async {
    if (_isDisposed) {
      return const InterceptDownloadResult(
        InterceptDownloadStatus.failed,
        'Interceptor disposed',
      );
    }
    final trimmedUrl = sanitizeDownloadUrl(url);
    if (!isSupportedDownloadScheme(trimmedUrl)) {
      return const InterceptDownloadResult(
        InterceptDownloadStatus.failed,
        'Unsupported download URL scheme',
      );
    }

    // Debounce rapid interceptions for identical URLs
    if (_pendingInterceptions.contains(trimmedUrl)) {
      return const InterceptDownloadResult(
          InterceptDownloadStatus.alreadyInProgress);
    }
    _pendingInterceptions.add(trimmedUrl);
    _pendingTimers[trimmedUrl]?.cancel();
    _pendingTimers[trimmedUrl] = Timer(const Duration(seconds: 2), () {
      _pendingInterceptions.remove(trimmedUrl);
      _pendingTimers.remove(trimmedUrl);
    });

    final downloadProvider = resolveDownloadProvider();

    // IDM-style "Refresh Download Address": when the user clicked the
    // expired-link button on a paused/failed task, route the next intercepted
    // download straight back into that task with fresh URL + cookies/headers.
    final refreshingId = downloadProvider.refreshingTaskId;
    if (refreshingId != null) {
      final activeTab = resolveActiveTab();
      final resolvedOriginUrl = downloadPageUrl ??
          (activeTab != null && !activeTab.isHome && !activeTab.isIncognito
              ? activeTab.url
              : null);
      final refreshedHeaders = await _buildRequestHeaders(
        trimmedUrl,
        referer: resolvedOriginUrl,
        userAgent: userAgent,
        tab: activeTab,
      );
      await downloadProvider.updateTaskUrlAndResume(
        refreshingId,
        trimmedUrl,
        newAudioUrl: audioUrl,
        customHeaders: refreshedHeaders.isEmpty ? null : refreshedHeaders,
        downloadPageUrl: resolvedOriginUrl,
      );
      downloadProvider.cancelLinkRefresh();
      downloadProvider.setActiveTabIndex(0);
      return const InterceptDownloadResult(InterceptDownloadStatus.resumed);
    }

    final existingTasks =
        downloadProvider.tasks.where((t) => t.url == trimmedUrl).toList();
    if (existingTasks.isNotEmpty) {
      final existingTask = existingTasks.first;
      if (existingTask.status == DownloadStatus.completed) {
        return const InterceptDownloadResult(
          InterceptDownloadStatus.alreadyCompleted,
        );
      } else if (existingTask.status == DownloadStatus.downloading ||
          existingTask.status == DownloadStatus.queued) {
        return const InterceptDownloadResult(
          InterceptDownloadStatus.alreadyInProgress,
        );
      } else {
        downloadProvider.resumeTask(existingTask.id);
        return const InterceptDownloadResult(InterceptDownloadStatus.resumed);
      }
    }

    String finalFileName = (suggestedName ?? '').trim();
    if (finalFileName.isNotEmpty) {
      finalFileName = _stripPathTraversal(finalFileName);
    }
    if (finalFileName.isEmpty) {
      if (contentDisposition != null && contentDisposition.isNotEmpty) {
        finalFileName =
            parseFilenameFromContentDispositionString(contentDisposition) ?? '';
      }
      if (finalFileName.isEmpty) {
        if (trimmedUrl.toLowerCase().startsWith('magnet:')) {
          final parsed = parseMagnetUrl(trimmedUrl);
          finalFileName = parsed['name'] ?? 'Torrent download';
        } else {
          finalFileName = fileNameFromUrl(trimmedUrl);
        }
      }
    }

    final cleanMimeType =
        (mimeType ?? '').split(';').first.trim().toLowerCase();
    final lowerUrlForExt = trimmedUrl.toLowerCase();
    final isTorrentMime = cleanMimeType == 'application/x-bittorrent' ||
        cleanMimeType == 'application/x-torrent' ||
        cleanMimeType == 'application/bittorrent';
    if (isTorrentMime &&
        !lowerUrlForExt.startsWith('magnet:') &&
        !finalFileName.toLowerCase().endsWith('.torrent')) {
      final lowerFn = finalFileName.toLowerCase();
      finalFileName = (lowerFn.endsWith('.bin') || lowerFn.endsWith('.php'))
          ? '${finalFileName.substring(0, finalFileName.length - 4)}.torrent'
          : '$finalFileName.torrent';
    } else if (cleanMimeType == 'application/vnd.android.package-archive' &&
        !RegExp(r'\.(apk|xapk|apks|apkm)$', caseSensitive: false)
            .hasMatch(finalFileName)) {
      final lowerFn = finalFileName.toLowerCase();
      finalFileName = (lowerFn.endsWith('.php') || lowerFn.endsWith('.bin'))
          ? '${finalFileName.substring(0, finalFileName.length - 4)}.apk'
          : '$finalFileName.apk';
    } else if (lowerUrlForExt.contains('/b/xapk/') &&
        !RegExp(r'\.(xapk|apk|zip)$', caseSensitive: false)
            .hasMatch(finalFileName)) {
      finalFileName = '$finalFileName.xapk';
    }

    String numberedName = finalFileName;
    final ext = p.extension(finalFileName);
    final base = p.basenameWithoutExtension(finalFileName);
    var counter = 1;
    final existingNames =
        downloadProvider.tasks.map((t) => t.fileName.toLowerCase()).toSet();
    while (existingNames.contains(numberedName.toLowerCase())) {
      numberedName = '${base}_$counter$ext';
      counter++;
    }
    finalFileName = numberedName;

    String resolvedCategory = (categoryOverride ?? '').trim();
    if (resolvedCategory.isNotEmpty) {
      // Honor explicit user category override.
    } else if (type == 'video' ||
        (mimeType != null && mimeType.startsWith('video/'))) {
      resolvedCategory = 'Video';
    } else if (type == 'audio' ||
        (mimeType != null && mimeType.startsWith('audio/'))) {
      resolvedCategory = 'Audio';
    } else if (type == 'image' ||
        (mimeType != null && mimeType.startsWith('image/'))) {
      resolvedCategory = 'Image';
    } else {
      if (mimeType != null) {
        final kind = BrowserDetector.detectFromContentType(mimeType);
        if (kind != null) {
          resolvedCategory = switch (kind) {
            DetectedMediaKind.video => 'Video',
            DetectedMediaKind.audio => 'Audio',
            DetectedMediaKind.image => 'Image',
            DetectedMediaKind.document => 'Document',
            DetectedMediaKind.archive => 'Archive',
            DetectedMediaKind.executable => 'Executable',
            DetectedMediaKind.torrent => 'Torrent',
            _ => '',
          };
        }
      }
      if (resolvedCategory.isEmpty) {
        resolvedCategory =
            resolveCategorySmart(url: trimmedUrl, fileName: finalFileName);
      }
    }
    try {
      final activeTab = resolveActiveTab();
      final resolvedOriginUrl = downloadPageUrl ??
          (activeTab != null && !activeTab.isHome && !activeTab.isIncognito
              ? activeTab.url
              : null);
      final isTorrent =
          isTorrentMime || isTorrentUrl(trimmedUrl, fileName: finalFileName);
      final customHeaders = await _buildRequestHeaders(
        trimmedUrl,
        referer: resolvedOriginUrl,
        userAgent: userAgent,
        tab: activeTab,
      );
      await downloadProvider.addDownload(
        name: finalFileName,
        url: trimmedUrl,
        size: isTorrent ? 0 : (videoSize ?? contentLength ?? 0),
        category: resolvedCategory,
        savePath: (savePathOverride ?? '').trim(),
        downloadPageUrl: resolvedOriginUrl,
        mergedAudioUrl: audioUrl,
        audioSize: audioSize ?? 0,
        customHeaders: customHeaders.isEmpty ? null : customHeaders,
      );
      if (downloadProvider.lastError != null) {
        return InterceptDownloadResult(
          InterceptDownloadStatus.failed,
          downloadProvider.lastError,
        );
      }
      return const InterceptDownloadResult(InterceptDownloadStatus.queued);
    } catch (e) {
      return InterceptDownloadResult(
        InterceptDownloadStatus.failed,
        e.toString(),
      );
    }
  }

  /// Intercepts multiple URLs in batch mode with cookie/header/UA handoff.
  Future<void> interceptBatch(List<String> urls,
      {String? downloadPageUrl}) async {
    final downloadProvider = resolveDownloadProvider();
    final activeTab = resolveActiveTab();
    final resolvedOriginUrl = downloadPageUrl ??
        (activeTab != null && !activeTab.isHome && !activeTab.isIncognito
            ? activeTab.url
            : null);
    for (final url in urls) {
      if (!isSupportedDownloadScheme(url)) continue;
      final fileName = fileNameFromUrl(url);
      final category = resolveCategorySmart(url: url, fileName: fileName);
      final customHeaders = await _buildRequestHeaders(
        url,
        referer: resolvedOriginUrl,
        tab: activeTab,
      );
      await downloadProvider.addDownload(
        name: fileName,
        url: url,
        size: 0,
        category: category,
        savePath: '',
        downloadPageUrl: resolvedOriginUrl,
        customHeaders: customHeaders.isEmpty ? null : customHeaders,
      );
    }
  }

  /// Queues a single download with priority integration and cookie/header/UA handoff.
  Future<void> queueDownload(String url,
      {int priority = 0, String? name, String? downloadPageUrl}) async {
    if (!isSupportedDownloadScheme(url)) return;
    final downloadProvider = resolveDownloadProvider();
    final activeTab = resolveActiveTab();
    final resolvedOriginUrl = downloadPageUrl ??
        (activeTab != null && !activeTab.isHome && !activeTab.isIncognito
            ? activeTab.url
            : null);
    final rawName = (name != null && name.trim().isNotEmpty)
        ? name.trim().replaceAll(RegExp(r'[/\\]+'), '_').replaceAll('..', '_')
        : fileNameFromUrl(url);
    final fileName = rawName.isNotEmpty ? rawName : fileNameFromUrl(url);
    final category = resolveCategorySmart(url: url, fileName: fileName);
    final customHeaders = await _buildRequestHeaders(
      url,
      referer: resolvedOriginUrl,
      tab: activeTab,
    );
    await downloadProvider.addDownload(
      name: fileName,
      url: url,
      size: 0,
      category: category,
      savePath: '',
      downloadPageUrl: resolvedOriginUrl,
      customHeaders: customHeaders.isEmpty ? null : customHeaders,
    );
  }
}
