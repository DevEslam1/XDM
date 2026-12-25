import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:dmx/core/services/download_journal.dart';
import 'package:dmx/core/services/engine/ssrf_guard.dart';
import 'package:dmx/core/services/logging_service.dart';
import 'package:dmx/core/services/retry_interceptor.dart';
import 'package:dmx/core/utils/url_utils.dart';
import 'package:flutter/foundation.dart' show kReleaseMode;

/// Utility classes and functions for the Download Engine.
/// Task 1.2: Decoupled utilities.

class TimestampedEntry<V> {
  TimestampedEntry(this.value, [DateTime? time])
      : lastAccessed = time ?? DateTime.now();
  final V value;
  DateTime lastAccessed;
}

class TimestampedLruMap<K, V> {
  TimestampedLruMap({this.maxCapacity = 50});
  final int maxCapacity;
  final LinkedHashMap<K, TimestampedEntry<V>> _map = LinkedHashMap();

  int get length => _map.length;
  bool get isEmpty => _map.isEmpty;
  bool get isNotEmpty => _map.isNotEmpty;

  void clear() => _map.clear();

  V? get(K key) {
    final entry = _map.remove(key);
    if (entry == null) return null;
    entry.lastAccessed = DateTime.now();
    _map[key] = entry;
    return entry.value;
  }

  void put(K key, V value) {
    _map.remove(key);
    if (_map.length >= maxCapacity) {
      _map.remove(_map.keys.first);
    }
    _map[key] = TimestampedEntry(value);
  }

  V? operator [](K key) => get(key);
  void operator []=(K key, V value) => put(key, value);

  bool containsKey(K key) => _map.containsKey(key);

  V? remove(K key) {
    final entry = _map.remove(key);
    return entry?.value;
  }

  DateTime? getLastAccessed(K key) => _map[key]?.lastAccessed;

  void removeStale(Duration threshold) {
    final now = DateTime.now();
    _map.removeWhere(
        (key, entry) => now.difference(entry.lastAccessed) > threshold);
  }

  void removeWhere(bool Function(K key, V value) predicate) {
    _map.removeWhere((key, entry) => predicate(key, entry.value));
  }

  List<K> get keys => _map.keys.toList();
}

Dio buildTransferDio({
  String? url,
  String? customUserAgent,
  String? referer,
  String? cookies,
  String? oauthToken,
  Dio? pooled,
  String? authUsername,
  String? authPassword,
  Map<String, String>? customHeaders,
  bool httpsOnly = false,
  String? proxyType,
  String? proxyHost,
  int? proxyPort,
  String? proxyUsername,
  String? proxyPassword,
}) {
  final client = pooled ?? Dio();
  if (pooled == null) {
    client.interceptors.add(ProfessionalRetryInterceptor(client));
    client.options.connectTimeout = const Duration(seconds: 30);
    client.options.sendTimeout = const Duration(seconds: 60);
    client.options.receiveTimeout = const Duration(seconds: 60);
    // M-1: SSRF + cleartext guard. Validate the initial request URL and every
    // redirect hop BEFORE following it so a remote host cannot pivot into
    // 169.254.169.254 / 127.0.0.1 or receive leaked Cookie/Authorization headers
    // on cross-origin redirects.
    client.options.followRedirects = false;
    client.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) async {
        // Force manual validated redirect handling unless caller explicitly
        // disabled redirects with maxRedirects == 0.
        if (options.followRedirects && options.maxRedirects > 0) {
          options.extra['_dmxManualRedirects'] = true;
          options.followRedirects = false;
        }
        try {
          // Initial (and non-redirect) requests allow LAN/loopback/private
          // targets so users can download from their own NAS/router/localhost,
          // while metadata/link-local/0.0.0.0/multicast stay blocked.
          final isRedirectHop = options.extra['_dmxRedirectHop'] == true;
          await SsrfGuard.validateAsync(options.uri,
              httpsOnly: httpsOnly, allowPrivate: !isRedirectHop);
        } on SsrfBlockedException catch (e) {
          handler.reject(DioException(
            requestOptions: options,
            type: DioExceptionType.badResponse,
            error: e,
            message: e.message,
          ));
          return;
        }
        handler.next(options);
      },
      onResponse: (response, handler) async {
        // Pre-fetch validated redirect loop: handle 3xx responses manually so
        // SsrfGuard runs BEFORE dart:io connects to the redirect target, and
        // strip Cookie/Authorization when crossing origins.
        final status = response.statusCode ?? 0;
        final is3xx = status == 301 ||
            status == 302 ||
            status == 303 ||
            status == 307 ||
            status == 308;
        final location = response.headers.value('location');
        final manualEnabled =
            response.requestOptions.extra['_dmxManualRedirects'] == true ||
                response.requestOptions.followRedirects == false;
        final hopsSoFar =
            (response.requestOptions.extra['_dmxRedirectCount'] as int?) ?? 0;
        final maxHops = response.requestOptions.maxRedirects > 0
            ? response.requestOptions.maxRedirects
            : 5;

        if (is3xx && location != null && location.isNotEmpty && manualEnabled) {
          if (hopsSoFar >= maxHops) {
            handler.reject(DioException(
              requestOptions: response.requestOptions,
              response: response,
              type: DioExceptionType.badResponse,
              message: 'Too many redirects ($maxHops)',
            ));
            return;
          }
          final prevUri = response.requestOptions.uri;
          final nextUri = prevUri.resolve(location);
          try {
            await SsrfGuard.validateAsync(nextUri,
                httpsOnly: httpsOnly, allowPrivate: false);
          } on SsrfBlockedException catch (e) {
            handler.reject(DioException(
              requestOptions: response.requestOptions,
              type: DioExceptionType.badResponse,
              error: e,
              message: e.message,
            ));
            return;
          }
          // Drain/cancel the 3xx response stream before issuing next hop.
          if (response.data is ResponseBody) {
            await (response.data as ResponseBody)
                .stream
                .listen((_) {})
                .cancel();
          }
          final nextHeaders =
              Map<String, dynamic>.from(response.requestOptions.headers);
          final prevScheme = prevUri.scheme.toLowerCase();
          final nextScheme = nextUri.scheme.toLowerCase();
          final sameOrigin = prevScheme == nextScheme &&
              prevUri.host.toLowerCase() == nextUri.host.toLowerCase() &&
              prevUri.port == nextUri.port;
          final sameSiteSafeScheme =
              isSameSiteHost(prevUri.host, nextUri.host) &&
                  (nextScheme == 'https' || prevScheme == nextScheme);
          if (!sameOrigin) {
            nextHeaders.removeWhere((k, _) {
              final lk = k.toLowerCase();
              if (lk == 'authorization') return true;
              if (lk == 'cookie' && !sameSiteSafeScheme) return true;
              return false;
            });
          }
          final nextMethod =
              (status == 303 && response.requestOptions.method != 'HEAD')
                  ? 'GET'
                  : response.requestOptions.method;
          final nextExtra =
              Map<String, dynamic>.from(response.requestOptions.extra)
                ..['_dmxRedirectHop'] = true
                ..['_dmxRedirectCount'] = hopsSoFar + 1
                ..['_dmxManualRedirects'] = true;
          try {
            final redirected = await client.request<dynamic>(
              nextUri.toString(),
              data: nextMethod == 'GET' || nextMethod == 'HEAD'
                  ? null
                  : response.requestOptions.data,
              cancelToken: response.requestOptions.cancelToken,
              options: Options(
                method: nextMethod,
                headers: nextHeaders,
                responseType: response.requestOptions.responseType,
                followRedirects: false,
                maxRedirects: maxHops,
                validateStatus: response.requestOptions.validateStatus,
                sendTimeout: response.requestOptions.sendTimeout,
                receiveTimeout: response.requestOptions.receiveTimeout,
                extra: nextExtra,
              ),
            );
            handler.resolve(redirected);
            return;
          } on DioException catch (e) {
            handler.reject(e);
            return;
          }
        }

        // Defense-in-depth: if an adapter/mock still populated response.redirects,
        // validate every hop and final URI strictly.
        if (response.redirects.isNotEmpty) {
          try {
            for (final r in response.redirects) {
              await SsrfGuard.validateAsync(r.location,
                  httpsOnly: httpsOnly, allowPrivate: false);
            }
            await SsrfGuard.validateAsync(response.realUri,
                httpsOnly: httpsOnly, allowPrivate: false);
          } on SsrfBlockedException catch (e) {
            handler.reject(DioException(
              requestOptions: response.requestOptions,
              type: DioExceptionType.badResponse,
              error: e,
              message: e.message,
            ));
            return;
          }
        }
        handler.next(response);
      },
    ));
  }

  // Clear any stale headers (Cookie, Referer, Authorization) left on a pooled client.
  if (pooled != null) {
    client.options.headers.clear();
  }

  final uri = url != null ? Uri.tryParse(url) : null;
  final host = uri?.host.toLowerCase() ?? '';
  final isYoutubeUrl = host.contains('youtube.com') ||
      host == 'youtu.be' ||
      host.endsWith('.googlevideo.com');

  if (isYoutubeUrl) {
    client.options.headers['Origin'] = 'https://www.youtube.com';
    client.options.headers['User-Agent'] =
        'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';
  } else if (customUserAgent != null && customUserAgent.isNotEmpty) {
    client.options.headers['User-Agent'] = customUserAgent;
  }

  if (referer != null && referer.isNotEmpty) {
    client.options.headers['Referer'] = referer;
  }
  if (cookies != null && cookies.isNotEmpty) {
    client.options.headers['Cookie'] = cookies;
  }
  if (oauthToken != null && oauthToken.isNotEmpty) {
    client.options.headers['Authorization'] = 'Bearer $oauthToken';
  } else if (authUsername != null && authUsername.isNotEmpty) {
    // Explicit per-download HTTP Basic credentials (Plan 06 6.2).
    final basic =
        base64Encode(utf8.encode('$authUsername:${authPassword ?? ''}'));
    client.options.headers['Authorization'] = 'Basic $basic';
  } else if (url != null) {
    final uri = Uri.tryParse(url);
    if (uri != null && uri.userInfo.isNotEmpty) {
      final base64Auth =
          base64Encode(utf8.encode(Uri.decodeComponent(uri.userInfo)));
      client.options.headers['Authorization'] = 'Basic $base64Auth';
    }
  }

  // Request raw wire bytes so Content-Length and byte-range offsets always match
  // the bytes written to disk (prevents silent truncation on Content-Encoding: gzip).
  client.options.headers['Accept-Encoding'] = 'identity';

  // Apply user-supplied custom headers LAST so they win over any header
  // derived above (including a user-provided Authorization override).
  if (customHeaders != null) {
    customHeaders.forEach((k, v) {
      if (k.trim().isNotEmpty) client.options.headers[k] = v;
    });
  }

  configureTransferHttpClientAdapter(
    client,
    url: url,
    proxyType: proxyType,
    proxyHost: proxyHost,
    proxyPort: proxyPort,
    proxyUsername: proxyUsername,
    proxyPassword: proxyPassword,
  );

  return client;
}

/// Configures [client]'s [IOHttpClientAdapter] factory with unified transfer
/// defaults (`autoUncompress = false`, `maxConnectionsPerHost = 64`,
/// `idleTimeout = 30s`, `badCertificateCallback = DebugCertOverride.getCallback(url)`)
/// and optional HTTP CONNECT proxy routing.
///
/// FIX P1-15: Shared by both [buildTransferDio] and `DioClientPool._applyProxy`
/// so rebuilding the factory for proxy settings never drops those four invariants.
void configureTransferHttpClientAdapter(
  Dio client, {
  String? url,
  String? proxyType,
  String? proxyHost,
  int? proxyPort,
  String? proxyUsername,
  String? proxyPassword,
}) {
  final adapter = client.httpClientAdapter;
  if (adapter is! IOHttpClientAdapter) return;

  final useHttpProxy = proxyType == 'http' &&
      proxyHost != null &&
      proxyHost.isNotEmpty &&
      (proxyPort ?? 0) > 0;

  // FIX-A: validateCertificate conflicts with a custom createHttpClient
  // (the adapter's default client creation consults it and can short-circuit
  // the debug bypass). Null it out so only badCertificateCallback governs.
  adapter.validateCertificate = null;
  adapter.createHttpClient = () {
    final httpClient = HttpClient();
    httpClient.autoUncompress = false;
    httpClient.maxConnectionsPerHost = 24;
    httpClient.idleTimeout = const Duration(seconds: 30);
    httpClient.badCertificateCallback = DebugCertOverride.getCallback(url);
    if (useHttpProxy) {
      // dart:io HttpClient supports HTTP CONNECT proxies only; SOCKS5 is
      // handled natively by libtorrent, never here.
      httpClient.findProxy = (_) => 'PROXY $proxyHost:$proxyPort';
      if (proxyUsername != null && proxyUsername.isNotEmpty) {
        httpClient.addProxyCredentials(
          proxyHost,
          proxyPort!,
          '',
          HttpClientBasicCredentials(proxyUsername, proxyPassword ?? ''),
        );
      }
    }
    return httpClient;
  };
}

class DebugCertOverride {
  static const bool allowDebugCert =
      bool.fromEnvironment('ALLOW_DEBUG_CERT', defaultValue: false);

  /// Debug-only SSL/TLS bypass.
  /// Strictly disabled in release mode (kReleaseMode) to guarantee TLS security.
  static BadCertificateCallback? getCallback(String? url,
      {bool? allowDebugCertOverride}) {
    // FIX-4.4: Hard guard for release mode as first line to guarantee TLS security
    if (kReleaseMode) return null;
    final enabled = allowDebugCertOverride ?? allowDebugCert;
    bool isDebug = false;
    assert(() {
      isDebug = true;
      return true;
    }());
    if (!isDebug && !enabled) return null;
    return (X509Certificate cert, String host, int port) => true;
  }
}

String? firstNonEmpty(String? a, String? b) {
  if (a != null && a.trim().isNotEmpty) return a;
  if (b != null && b.trim().isNotEmpty) return b;
  return null;
}

Future<int> actualDownloadedBytes(String tempFilePath,
    {int threadCount = 1,
    StateStoreInstance? stateStore,
    String? taskId}) async {
  final file = File(tempFilePath);
  if (!await file.exists()) return 0;
  final fileLen = await file.length();
  final state = stateStore != null
      ? await stateStore.load(tempFilePath, taskId: taskId)
      : await StateStore.load(tempFilePath, taskId: taskId);
  if (state != null) {
    final stateBytes = state.downloadedBytes;
    if (state.totalSize > 0) {
      return math.min<int>(stateBytes, fileLen).clamp(0, state.totalSize);
    }
    return math.min<int>(stateBytes, fileLen);
  }
  // When state file is missing, multi-threaded downloads use preallocation
  // so file length does not reflect downloaded bytes. Return 0 instead.
  if (threadCount > 1) {
    return 0;
  }
  return fileLen;
}

bool isLikelyHtmlResponse(Headers headers, {List<int>? firstChunk}) {
  final contentType = headers.value('content-type')?.toLowerCase() ?? '';
  if (contentType.contains('text/html') ||
      contentType.contains('application/xhtml')) {
    return true;
  }
  if (firstChunk != null && firstChunk.isNotEmpty) {
    try {
      final sample = String.fromCharCodes(firstChunk.take(512)).toLowerCase();
      if (sample.contains('<!doctype html') ||
          sample.contains('<html') ||
          sample.contains('<head') ||
          sample.contains('<body')) {
        return true;
      }
    } catch (e, st) {
      LoggingService.logger('EngineUtils').warning('Operation failed', e, st);
    }
  }
  return false;
}

/// M-3 / FIX P2 #29: decides whether a single-stream download whose total size
/// was never known (no usable Content-Length) can be trusted as *complete* once
/// its response stream ends normally.
///
/// Trust Matrix (`bytesReceived > 0` required in all cases):
/// 1. `bytesReceived <= 0`                         -> UNTRUSTED (0-byte file guard)
/// 2. `Transfer-Encoding: chunked`                 -> TRUSTED (dart:io enforces terminal `0\r\n\r\n`)
/// 3. Present `Content-Length` header              -> TRUSTED (dart:io enforces exact length)
/// 4. Explicit `Connection: close`                 -> TRUSTED (explicit close-delimited body)
/// 5. Explicit `Connection: keep-alive` (no CL/TE) -> UNTRUSTED (keep-alive + EOF implies premature drop)
/// 6. HTTP/1.0 or HTTP/1.1 without CL/TE/keep-alive AND [socketClosedCleanly] == true
///                                                 -> TRUSTED (RFC 9112 §6.3 close-delimited; dart:io
///                                                    only exits the response stream cleanly on FIN,
///                                                    throwing on socket errors/resets)
/// 7. Any other case (e.g. HTTP/2 without length/EOS, null version/unverified clean close)
///                                                 -> UNTRUSTED (possible truncation → retry)
bool unknownLengthEofIsTrustworthy(
  Headers headers,
  int bytesReceived, {
  String? httpVersion,
  bool socketClosedCleanly = false,
}) {
  if (bytesReceived <= 0) return false;
  final transferEncoding =
      headers.value('transfer-encoding')?.toLowerCase() ?? '';
  if (transferEncoding.contains('chunked')) return true;
  if (headers.value(Headers.contentLengthHeader) != null) return true;
  final connection = headers.value('connection')?.toLowerCase() ?? '';
  if (connection.contains('close')) return true;
  if (connection.contains('keep-alive')) return false;
  if (socketClosedCleanly && (httpVersion == '1.1' || httpVersion == '1.0')) {
    return true;
  }
  return false;
}
