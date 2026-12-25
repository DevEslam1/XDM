import 'package:dio/dio.dart';
import 'package:dmx/core/services/logging_service.dart';

import '../domain/magnet_parser.dart';
import '../domain/utils/url_specifications.dart';
import '../services/site_intelligence/site_intelligence_service.dart';
import 'file_utils.dart';

bool isHttpUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Verifies whether the URL uses safe protocols and strictly blocks
/// dangerous schemes (javascript:, data:, vbscript:, about:).
bool isSafeWebUrl(String value) {
  final clean = value.trim().toLowerCase();
  if (clean.isEmpty) return false;
  if (clean.startsWith('javascript:') ||
      clean.startsWith('data:') ||
      clean.startsWith('vbscript:') ||
      clean.startsWith('about:') ||
      clean.startsWith('ftp:') ||
      clean.startsWith('ftps:')) {
    return false;
  }
  final uri = Uri.tryParse(clean);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  return scheme == 'http' ||
      scheme == 'https' ||
      scheme == 'magnet' ||
      scheme == 'file' ||
      scheme == 'content' ||
      scheme == 'dmx';
}

/// Validates that an incoming deep link or share intent URL uses a safe protocol (http, https, magnet).
/// Strictly blocks dangerous or unsupported schemes (javascript:, data:, blob:, file:, content:, about:).
bool isSafeIntentUrl(String value) {
  final clean = value.trim().toLowerCase();
  if (clean.isEmpty) return false;
  if (clean.startsWith('javascript:') ||
      clean.startsWith('data:') ||
      clean.startsWith('vbscript:') ||
      clean.startsWith('about:') ||
      clean.startsWith('blob:') ||
      clean.startsWith('file:') ||
      clean.startsWith('content:')) {
    return false;
  }
  final uri = Uri.tryParse(clean);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  return scheme == 'http' || scheme == 'https' || scheme == 'magnet';
}

String? extractUrlFromText(String text) {
  final trimmed = text.trim();
  if (isHttpUrl(trimmed) || isMagnetUrl(trimmed) || isTorrentFileUrl(trimmed)) {
    return trimmed;
  }
  // Matches http(s) or magnet links inside a shared message string
  final regExp = RegExp(
    r'(https?:\/\/[^\s<">]+|magnet:\?[^\s<">]+)',
    caseSensitive: false,
  );
  final match = regExp.firstMatch(trimmed);
  if (match != null) {
    var rawUrl = match.group(0)!;
    // Strip trailing punctuation and closing brackets/quotes often
    // appended by user messages or apps
    rawUrl = rawUrl.replaceAll(RegExp(r'''[.,;)\]}\>"']+$'''), '');
    return rawUrl;
  }
  return null;
}

// FIX(7): Delegate to canonical MagnetParser in lib/core/domain/.
bool isMagnetUrl(String value) =>
    MagnetParser.isValidMagnet(value, allowTrackerOnly: true);

bool isTorrentFileUrl(String value) =>
    UrlSpecifications.isTorrentFileUrl(value);

bool isTorrentUrl(String url, {String? fileName}) {
  final urlLower = url.trim().toLowerCase();
  if (urlLower.startsWith('magnet:')) return true;
  if (isTorrentFileUrl(urlLower)) return true;

  if (fileName != null && fileName.trim().toLowerCase().endsWith('.torrent')) {
    return true;
  }

  try {
    final uri = Uri.parse(urlLower);
    if (uri.path.toLowerCase().endsWith('.torrent')) return true;
  } catch (e) {
    LoggingService.logger('UrlUtils').info(
      '[UrlUtils] URL parse skipped, treating as non-torrent: $e',
    );
  }

  return false;
}

bool isValidTransmissionUrl(String value) {
  final trimmed = value.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri != null && (uri.scheme == 'ftp' || uri.scheme == 'ftps')) {
    return uri.host.isNotEmpty;
  }
  return isHttpUrl(trimmed) ||
      isMagnetUrl(trimmed) ||
      isTorrentFileUrl(trimmed) ||
      trimmed.toLowerCase().endsWith('.torrent') ||
      (trimmed.toLowerCase().startsWith('magnet:') && trimmed.contains('tr='));
}

UrlAnalysisResult analyzeUrl(String url) =>
    SiteIntelligenceService.instance.analyzeUrl(url);

MagnetAnalysis analyzeMagnet(String url) =>
    SiteIntelligenceService.instance.analyzeMagnet(url);

// FIX(7): Delegate to canonical MagnetParser in lib/core/domain/.
Map<String, String> parseMagnetUrl(String magnetUrl) =>
    MagnetParser.parse(magnetUrl).toLegacyStringMap();

String fileNameFromUrl(String url) {
  final uri = Uri.tryParse(url);
  final fallback = 'download_${DateTime.now().millisecondsSinceEpoch}.bin';
  if (uri == null) return fallback;

  final segments =
      uri.pathSegments.where((segment) => segment.trim().isNotEmpty).toList();
  if (segments.isEmpty) return fallback;
  try {
    return safeFileName(Uri.decodeComponent(segments.last));
  } catch (e) {
    LoggingService.logger('UrlUtils').info(
      '[UrlUtils] URL segment decode failed, using raw segment: $e',
    );
    return safeFileName(segments.last);
  }
}

String? fileNameFromContentDisposition(Headers headers) {
  final value = headers.value('content-disposition');
  if (value == null) return null;

  String? sanitize(String raw) {
    var cleaned = raw.trim().replaceAll(r'\"', '"');
    final slashIdx = cleaned.lastIndexOf(RegExp(r'[/\\]'));
    if (slashIdx != -1) {
      cleaned = cleaned.substring(slashIdx + 1);
    }
    if (cleaned.isEmpty) return null;
    return safeFileName(cleaned);
  }

  // Check RFC 5987 filename*=charset'lang'encoded_value (supports optional language tag)
  final extMatch = RegExp(
    r"filename\*\s*=\s*([^'\s;]+)'[^']*'([^;\r\n]+)",
    caseSensitive: false,
  ).firstMatch(value);
  if (extMatch != null) {
    final rawVal = extMatch.group(2)!.trim().replaceAll(RegExp(r'^"|"$'), '');
    try {
      return sanitize(Uri.decodeComponent(rawVal));
    } catch (e) {
      LoggingService.logger('UrlUtils').info(
        '[UrlUtils] filename decode failed, using raw value: $e',
      );
      return sanitize(rawVal);
    }
  }

  final quotedMatch = RegExp(
    r'filename\s*=\s*"((?:\\.|[^"\\])*)"|filename\s*=\s*([^";\s\r\n]+)',
    caseSensitive: false,
  ).firstMatch(value);
  if (quotedMatch != null) {
    final name = quotedMatch.group(1) ?? quotedMatch.group(2);
    if (name != null) return sanitize(name);
  }

  return null;
}

const Set<String> _multiPartTlds = {
  'co.uk', 'org.uk', 'ac.uk', 'gov.uk',
  'com.au', 'net.au', 'org.au',
  'co.jp', 'ne.jp', 'or.jp',
  'com.br', 'com.mx', 'com.tr', 'com.cn', 'com.tw', 'com.hk', 'com.sg',
  'com.eg', 'com.sa', 'com.ua', 'co.in', 'co.za', 'co.nz', 'co.kr',
};

/// Returns true when [hostA] and [hostB] share the same registrable site (eTLD+1).
bool isSameSiteHost(String hostA, String hostB) {
  String norm(String h) {
    var s = h.trim().toLowerCase();
    while (s.endsWith('.')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  final a = norm(hostA);
  final b = norm(hostB);
  if (a.isEmpty || b.isEmpty) return false;
  if (a == b) return true;

  String baseDomain(String host) {
    final parts = host.split('.');
    if (parts.length <= 2) return host;
    final lastTwo = '${parts[parts.length - 2]}.${parts[parts.length - 1]}';
    if (_multiPartTlds.contains(lastTwo) && parts.length >= 3) {
      return '${parts[parts.length - 3]}.$lastTwo';
    }
    return lastTwo;
  }

  return baseDomain(a) == baseDomain(b);
}

String convertIdnToPunycode(String urlStr) {
  try {
    final uri = Uri.parse(urlStr.trim());
    var host = uri.host;
    if (host.isEmpty) return urlStr;
    try {
      host = Uri.decodeComponent(host);
    } catch (e) {
      LoggingService.logger('UrlUtils').info(
        '[UrlUtils] host decode skipped, using raw host: $e',
      );
    }

    final parts = host.split('.');
    var isEncoded = false;
    final punyParts = parts.map((part) {
      if (part.runes.any((r) => r > 127)) {
        try {
          final encoded = _punycodeEncode(part);
          isEncoded = true;
          return 'xn--$encoded';
        } catch (e) {
          LoggingService.logger('UrlUtils').info(
            '[UrlUtils] punycode encode skipped for part, keeping raw: $e',
          );
          return part;
        }
      }
      return part;
    }).toList();

    if (!isEncoded) return urlStr;

    final newHost = punyParts.join('.');
    return uri.replace(host: newHost).toString();
  } catch (e) {
    LoggingService.logger('UrlUtils').info(
      '[UrlUtils] IDN conversion skipped, returning original URL: $e',
    );
    return urlStr;
  }
}

String _punycodeEncode(String input) {
  const int base = 36;
  const int tmin = 1;
  const int tmax = 26;
  const int skew = 38;
  const int damp = 700;
  const int initialBias = 72;
  const int initialN = 128;

  final runes = input.runes.toList();
  final basic = runes.where((r) => r < 128).toList();
  final output = StringBuffer();
  for (final char in basic) {
    output.writeCharCode(char);
  }

  int h = basic.length;
  final int b = basic.length;
  if (b > 0) {
    output.write('-');
  }

  int n = initialN;
  int delta = 0;
  int bias = initialBias;

  int adapt(int dVal, int numPoints, bool firstTime) {
    var delta = firstTime ? dVal ~/ damp : dVal ~/ 2;
    delta += delta ~/ numPoints;
    int k = 0;
    while (delta > ((base - tmin) * tmax) ~/ 2) {
      delta ~/= base - tmin;
      k += base;
    }
    return k + (((base - tmin + 1) * delta) ~/ (delta + skew));
  }

  while (h < runes.length) {
    int m = 0x7FFFFFFF;
    for (final char in runes) {
      if (char >= n && char < m) {
        m = char;
      }
    }

    delta += (m - n) * (h + 1);
    if (delta < 0) throw const FormatException('Punycode delta overflow');
    n = m;

    for (final char in runes) {
      if (char < n) {
        delta++;
      } else if (char == n) {
        int q = delta;
        int k = base;
        int safety = 0;
        while (true) {
          safety++;
          if (safety > 1000) {
            throw const FormatException(
              'Punycode encode infinite loop guard triggered',
            );
          }
          final t = k <= bias
              ? tmin
              : k >= bias + tmax
                  ? tmax
                  : k - bias;
          if (q < t) break;
          final code = t + ((q - t) % (base - t));
          output.writeCharCode(_punycodeDigit(code));
          q = (q - t) ~/ (base - t);
          k += base;
        }
        output.writeCharCode(_punycodeDigit(q));
        bias = adapt(delta, h + 1, h == b);
        delta = 0;
        h++;
      }
    }
    delta++;
    n++;
  }
  return output.toString();
}

int _punycodeDigit(int d) {
  if (d < 0 || d >= 36) throw FormatException('Invalid punycode digit: $d');
  if (d < 26) return d + 97; // a-z
  return d + 22; // 0-9
}

/// Production URL validator for input validation and security screening.
class UrlValidator {
  static const int maxUrlLength = 2048;
  static const int maxMagnetLength = 8192;
  static const Set<String> _blockedSchemes = {
    'javascript',
    'data',
    'vbscript',
    'about',
    'blob',
  };

  /// Returns true if the given [url] is non-empty, well-formed, within length limits,
  /// contains no forbidden control characters, and uses an allowed protocol.
  static bool isValid(String? url,
      {bool allowMagnet = true, bool allowFtp = true}) {
    if (url == null) return false;
    final trimmed = url.trim();
    if (trimmed.isEmpty) return false;

    // Reject unescaped control characters
    if (trimmed.contains(RegExp(r'[\x00-\x1f\x7f]'))) return false;

    final lower = trimmed.toLowerCase();
    if (allowMagnet && lower.startsWith('magnet:')) {
      return trimmed.length <= maxMagnetLength && isMagnetUrl(trimmed);
    }
    if (trimmed.length > maxUrlLength) return false;

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) return false;

    final scheme = uri.scheme.toLowerCase();
    if (_blockedSchemes.contains(scheme)) return false;

    if (scheme == 'http' || scheme == 'https') {
      return uri.host.isNotEmpty;
    }
    if (allowFtp && (scheme == 'ftp' || scheme == 'ftps')) {
      return uri.host.isNotEmpty;
    }
    if (scheme == 'dmx') return true;

    return false;
  }

  /// Sanitizes input URL string by stripping control characters and trimming whitespace.
  static String? sanitize(String? url) {
    if (url == null) return null;
    final cleaned = url.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
    return cleaned.isEmpty ? null : cleaned;
  }
}
