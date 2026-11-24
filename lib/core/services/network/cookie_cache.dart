import 'dart:core';
import 'dart:io';
import '../service_registry.dart';

class _CookieCacheEntry {
  final String cookie;
  final String origin;
  final String host;
  final String? domainAttr;
  final String name;
  final String path;
  final bool secure;
  final DateTime timestamp;
  final DateTime expiry;

  _CookieCacheEntry({
    required this.cookie,
    required this.origin,
    required this.host,
    required this.domainAttr,
    required this.name,
    required this.path,
    required this.secure,
    required this.timestamp,
    required this.expiry,
  });

  bool get isExpired => !DateTime.now().isBefore(expiry);
}

/// Thread-safe bounded cache for HTTP cookies per origin with RFC 6265
/// expiration, Domain/Path/Secure matching, and incognito isolation.
class CookieCache implements DisposableService, MemoryPressureListener {
  CookieCache() {
    ServiceRegistry.register(this);
    ServiceRegistry.registerMemoryPressureListener(this);
  }

  final Map<String, _CookieCacheEntry> _cache = {};
  static const int _maxEntries = 100;
  static const Duration _defaultTtl = Duration(hours: 1);

  static String normalizeOrigin(String rawOrigin) {
    final trimmed = rawOrigin.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
      final scheme = uri.scheme.toLowerCase();
      final host = uri.host.toLowerCase();
      final hasNonDefaultPort = uri.hasPort &&
          !((scheme == 'http' && uri.port == 80) ||
              (scheme == 'https' && uri.port == 443));
      return hasNonDefaultPort ? '$scheme://$host:${uri.port}' : '$scheme://$host';
    }
    var fallback = trimmed.toLowerCase();
    while (fallback.endsWith('/')) {
      fallback = fallback.substring(0, fallback.length - 1);
    }
    return fallback;
  }

  static DateTime computeExpiry(String cookie) {
    final now = DateTime.now();

    // Check Max-Age (RFC 6265 §5.2.2: <= 0 means expire immediately)
    final maxAgeMatch =
        RegExp(r'(?:^|;\s*)Max-Age=(-?\d+)', caseSensitive: false)
            .firstMatch(cookie);
    if (maxAgeMatch != null) {
      final seconds = int.tryParse(maxAgeMatch.group(1)!);
      if (seconds != null) {
        if (seconds <= 0) {
          return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
        }
        return now.add(Duration(seconds: seconds));
      }
    }

    // Check Expires
    final expiresMatch =
        RegExp(r'(?:^|;\s*)Expires=([^;]+)', caseSensitive: false)
            .firstMatch(cookie);
    if (expiresMatch != null) {
      try {
        final expiresStr = expiresMatch.group(1)!.trim();
        final parsed = HttpDate.parse(expiresStr);
        return parsed;
      } catch (_) {
        // Fallback on parse failure
      }
    }

    return now.add(_defaultTtl);
  }

  static String extractCookieName(String cookie) {
    final firstPart = cookie.split(';').first.trim();
    final equalsIdx = firstPart.indexOf('=');
    return equalsIdx != -1
        ? firstPart.substring(0, equalsIdx).trim()
        : firstPart;
  }

  static String extractCookiePath(String cookie) {
    final pathMatch = RegExp(r'(?:^|;\s*)Path=([^;]+)', caseSensitive: false)
        .firstMatch(cookie);
    if (pathMatch == null) return '/';
    final p = pathMatch.group(1)!.trim();
    return p.startsWith('/') ? p : '/';
  }

  static String? extractCookieDomain(String cookie) {
    final domainMatch =
        RegExp(r'(?:^|;\s*)Domain=([^;]+)', caseSensitive: false)
            .firstMatch(cookie);
    if (domainMatch == null) return null;
    var domain = domainMatch.group(1)!.trim().toLowerCase();
    while (domain.startsWith('.')) {
      domain = domain.substring(1);
    }
    return domain.isEmpty ? null : domain;
  }

  static bool hasSecureFlag(String cookie) {
    return RegExp(r'(?:^|;\s*)Secure(?:\s*;|\s*$)', caseSensitive: false)
        .hasMatch(cookie);
  }

  /// RFC 6265 §5.1.3 domain matching: [host] matches [cookieDomain] if they are
  /// identical or [host] is a dot-separated subdomain of [cookieDomain] (and
  /// [host] is not an IP literal).
  static bool domainMatches(String host, String cookieDomain) {
    final h = host.trim().toLowerCase();
    var d = cookieDomain.trim().toLowerCase();
    while (d.startsWith('.')) {
      d = d.substring(1);
    }
    if (h.isEmpty || d.isEmpty) return false;
    if (h == d) return true;
    // Reject IPv4/IPv6 suffix matching
    if (InternetAddress.tryParse(h) != null) return false;
    return h.endsWith('.$d');
  }

  /// RFC 6265 §5.1.4 path matching.
  static bool pathMatches(String requestPath, String cookiePath) {
    final req = requestPath.isEmpty ? '/' : requestPath;
    final cp = cookiePath.isEmpty ? '/' : cookiePath;
    if (req == cp) return true;
    if (req.startsWith(cp)) {
      if (cp.endsWith('/')) return true;
      if (req.length > cp.length && req[cp.length] == '/') return true;
    }
    return false;
  }

  static String buildKey(String origin, String cookie) {
    final normalizedOrigin = normalizeOrigin(origin);
    final name = extractCookieName(cookie);
    final path = extractCookiePath(cookie);
    return '$normalizedOrigin|$name|$path';
  }

  void put(String origin, String cookie, {bool isIncognito = false}) {
    if (isIncognito) return;
    final normalizedOrigin = normalizeOrigin(origin);
    if (normalizedOrigin.isEmpty || cookie.trim().isEmpty) return;

    final uri = Uri.tryParse(normalizedOrigin);
    final originHost = uri?.host.toLowerCase() ?? '';
    final domainAttr = extractCookieDomain(cookie);

    // Prevent cross-domain cookie injection (supercookie / domain spoofing):
    // if Domain= is specified, the origin's host must domain-match it, and it
    // must contain at least one dot (not a bare TLD).
    if (domainAttr != null) {
      if (!domainAttr.contains('.') ||
          (originHost.isNotEmpty && !domainMatches(originHost, domainAttr))) {
        return;
      }
    }

    final now = DateTime.now();
    final expiry = computeExpiry(cookie);
    final name = extractCookieName(cookie);
    final path = extractCookiePath(cookie);
    final key = '$normalizedOrigin|$name|$path';

    if (!now.isBefore(expiry)) {
      // Max-Age <= 0 or already-expired Expires header removes existing cookie
      _cache.remove(key);
      _cache.removeWhere((_, entry) => entry.isExpired);
      return;
    }

    _cache[key] = _CookieCacheEntry(
      cookie: cookie,
      origin: normalizedOrigin,
      host: originHost,
      domainAttr: domainAttr,
      name: name,
      path: path,
      secure: hasSecureFlag(cookie),
      timestamp: now,
      expiry: expiry,
    );

    // Evict expired
    _cache.removeWhere((_, entry) => entry.isExpired);

    // Evict oldest if over limit
    if (_cache.length > _maxEntries) {
      final oldest = _cache.entries
          .reduce(
              (a, b) => a.value.timestamp.isBefore(b.value.timestamp) ? a : b)
          .key;
      _cache.remove(oldest);
    }
  }

  bool _matchesOriginAndSecurity(
    _CookieCacheEntry entry,
    String normalizedOrigin,
    String reqScheme,
    String reqHost,
  ) {
    if (entry.secure && reqScheme == 'http') return false;
    if (entry.origin == normalizedOrigin) return true;
    if (entry.domainAttr != null && reqHost.isNotEmpty) {
      return domainMatches(reqHost, entry.domainAttr!);
    }
    return false;
  }

  String? get(String origin, {String? name, String? path}) {
    final normalizedOrigin = normalizeOrigin(origin);
    if (normalizedOrigin.isEmpty) return null;
    final uri = Uri.tryParse(normalizedOrigin);
    final reqScheme = uri?.scheme.toLowerCase() ?? '';
    final reqHost = uri?.host.toLowerCase() ?? '';

    if (name != null) {
      final targetPath = path ?? '/';
      final directKey = '$normalizedOrigin|$name|$targetPath';
      final direct = _cache[directKey];
      if (direct != null) {
        if (direct.isExpired) {
          _cache.remove(directKey);
          return null;
        }
        if (!_matchesOriginAndSecurity(
            direct, normalizedOrigin, reqScheme, reqHost)) {
          return null;
        }
        return direct.cookie;
      }

      // Check domain-scoped cookies (e.g. Domain=.example.com accessed from sub.example.com)
      for (final entry
          in List<MapEntry<String, _CookieCacheEntry>>.from(_cache.entries)) {
        final val = entry.value;
        if (val.isExpired) {
          _cache.remove(entry.key);
          continue;
        }
        if (val.name == name &&
            val.path == targetPath &&
            _matchesOriginAndSecurity(
                val, normalizedOrigin, reqScheme, reqHost)) {
          return val.cookie;
        }
      }
      return null;
    }

    final matching = <String>[];
    for (final entry
        in List<MapEntry<String, _CookieCacheEntry>>.from(_cache.entries)) {
      final val = entry.value;
      if (val.isExpired) {
        _cache.remove(entry.key);
        continue;
      }
      if (_matchesOriginAndSecurity(
          val, normalizedOrigin, reqScheme, reqHost)) {
        if (path == null || pathMatches(path, val.path)) {
          matching.add(val.cookie);
        }
      }
    }
    return matching.isNotEmpty ? matching.join('; ') : null;
  }

  void clear() {
    _cache.clear();
  }

  @override
  void onMemoryPressure() {
    clear();
  }

  @override
  Future<void> dispose() async {
    ServiceRegistry.unregister(this);
    ServiceRegistry.unregisterMemoryPressureListener(this);
    clear();
  }
}
