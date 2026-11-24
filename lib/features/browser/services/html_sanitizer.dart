import 'package:flutter/foundation.dart';

/// Pure, isolate-safe HTML sanitizer.
/// Removes dangerous tags, inline event handlers, and malicious URIs
/// to protect Reader Mode from XSS attacks while preserving formatting.
class HtmlSanitizer {
  static const String _dangerousTagsAlternation =
      r'script|iframe|object|embed|style|form|link|applet|base|meta|svg|math|template|noscript|frame|frameset|portal|input|button|select|textarea';

  // Pre-compiled regex patterns to avoid recompilation per call
  static final RegExp _dangerousTagBlockRegex = RegExp(
    '<\\s*($_dangerousTagsAlternation)\\b[^>]*>.*?<\\s*/\\s*\\1\\s*>',
    caseSensitive: false,
    dotAll: true,
  );

  static final RegExp _dangerousSelfClosingRegex = RegExp(
    '<\\s*/?\\s*($_dangerousTagsAlternation)\\b[^>]*/?>',
    caseSensitive: false,
    dotAll: true,
  );

  // Catch truncated/unclosed dangerous tags at EOF (e.g. `<script src=x` without `>`)
  static final RegExp _unclosedDangerousTagAtEofRegex = RegExp(
    '<\\s*($_dangerousTagsAlternation)\\b[^>]*\$',
    caseSensitive: false,
    dotAll: true,
  );

  static final RegExp _htmlCommentRegex = RegExp(
    r'<!--.*?-->',
    dotAll: true,
  );

  static final RegExp _inlineEventHandlerRegex = RegExp(
    r'''([\s/"'`]|^)on[a-z0-9_-]+\s*=\s*("[^"]*"|'[^']*'|`[^`]*`|[^\s>]+)''',
    caseSensitive: false,
    dotAll: true,
  );

  static final RegExp _inlineStyleAndSrcdocRegex = RegExp(
    r'''([\s/"'`])(style|srcdoc|formaction)\s*=\s*("[^"]*"|'[^']*'|`[^`]*`|[^\s>]+)''',
    caseSensitive: false,
    dotAll: true,
  );

  static final RegExp _uriAttributeRegex = RegExp(
    r'''(\b(?:href|src|srcset|xlink:href|action|poster|data))\s*=\s*("([^"]*)"|'([^']*)'|`([^`]*)`|([^\s>]+))''',
    caseSensitive: false,
    dotAll: true,
  );

  static final RegExp _controlAndWhitespaceRegex = RegExp(r'[\x00-\x20]+');

  static final RegExp _namedColonTabNewlineRegex = RegExp(
    r'&(colon|tab|newline);?',
    caseSensitive: false,
  );

  static bool _isDangerousUriValue(String attrName, String rawValue) {
    // Decode any nested numeric/named entities inside the attribute value before checking
    final decoded = _decodeObfuscatedEntities(rawValue);
    final compact =
        decoded.replaceAll(_controlAndWhitespaceRegex, '').toLowerCase();
    if (compact.isEmpty) return false;

    if (compact.startsWith('javascript:') ||
        compact.startsWith('vbscript:') ||
        compact.startsWith('livescript:') ||
        compact.startsWith('mocha:') ||
        compact.startsWith('file:')) {
      return true;
    }

    final lowerAttr = attrName.toLowerCase();
    if (lowerAttr == 'srcset') {
      // Check each candidate URL inside srcset="url1 1x, url2 2x"
      for (final candidate in decoded.split(',')) {
        final firstToken = candidate.trim().split(RegExp(r'\s+')).first;
        final cCompact =
            firstToken.replaceAll(_controlAndWhitespaceRegex, '').toLowerCase();
        if (cCompact.startsWith('javascript:') ||
            cCompact.startsWith('vbscript:') ||
            cCompact.startsWith('data:') ||
            cCompact.startsWith('file:')) {
          return true;
        }
      }
      return false;
    }

    if (compact.startsWith('data:')) {
      // Never allow data: URIs on navigation links/actions
      if (lowerAttr == 'href' ||
          lowerAttr == 'xlink:href' ||
          lowerAttr == 'action' ||
          lowerAttr == 'data') {
        return true;
      }
      // On img/media src, allow only safe raster image data URIs (never svg+xml or text/html)
      final safeRasterData = compact.startsWith('data:image/png;') ||
          compact.startsWith('data:image/jpeg;') ||
          compact.startsWith('data:image/jpg;') ||
          compact.startsWith('data:image/gif;') ||
          compact.startsWith('data:image/webp;');
      return !safeRasterData;
    }

    return false;
  }

  /// Synchronous pure sanitization method.
  static String sanitize(String htmlText) {
    if (htmlText.isEmpty) return '';

    var result = _decodeObfuscatedEntities(htmlText);
    result = result.replaceAll(_htmlCommentRegex, '');

    // Stabilizing multi-pass tag removal to prevent evasion via deep nesting
    // (e.g., <scr<scr<script>ipt>ipt>)
    for (var pass = 0; pass < 10; pass++) {
      final prev = result;
      result = result
          .replaceAll(_dangerousTagBlockRegex, '')
          .replaceAll(_dangerousSelfClosingRegex, '')
          .replaceAll(_unclosedDangerousTagAtEofRegex, '');
      if (result == prev) break;
    }

    // Strip inline event handlers and dangerous attributes until stable,
    // preserving closing quotes of any immediately preceding attribute.
    String preservePrefix(Match m) {
      final p = m.group(1) ?? '';
      if (p == '"' || p == "'" || p == '`') return '$p ';
      return ' ';
    }

    for (var pass = 0; pass < 4; pass++) {
      final prev = result;
      result = result
          .replaceAllMapped(_inlineEventHandlerRegex, preservePrefix)
          .replaceAllMapped(_inlineStyleAndSrcdocRegex, preservePrefix);
      if (result == prev) break;
    }

    // Neutralize malicious schemes across href, src, srcset, xlink:href, action, poster, data
    result = result.replaceAllMapped(_uriAttributeRegex, (match) {
      final attr = match.group(1)!;
      final val = match.group(3) ??
          match.group(4) ??
          match.group(5) ??
          match.group(6) ??
          '';
      if (_isDangerousUriValue(attr, val)) {
        final lowerAttr = attr.toLowerCase();
        if (lowerAttr == 'href' || lowerAttr == 'xlink:href') {
          return '$attr="#"';
        }
        return '$attr=""';
      }
      return match.group(0)!;
    });

    return result;
  }

  /// Decode numeric character references (decimal &#nnn; and hex &#xhhh;, with
  /// or without trailing semicolons) and scheme-obfuscating named entities.
  static String _decodeObfuscatedEntities(String input) {
    var decoded = input.replaceAllMapped(_namedColonTabNewlineRegex, (match) {
      final name = (match.group(1) ?? '').toLowerCase();
      switch (name) {
        case 'colon':
          return ':';
        case 'tab':
          return '\t';
        case 'newline':
          return '\n';
        default:
          return match.group(0)!;
      }
    });

    decoded = decoded.replaceAllMapped(RegExp(r'&#(\d+);?'), (match) {
      final rawDigits = match.group(1) ?? '';
      final code = int.tryParse(rawDigits);
      if (code == null || code <= 0 || code >= 0x110000) {
        return match.group(0)!;
      }
      // Do not decode '<' (60) or '>' (62) or '&' (38) in prose so escaped code
      // snippets remain safe text rather than turning into HTML tags.
      if (code == 0x3C || code == 0x3E || code == 0x26) {
        return match.group(0)!;
      }
      return String.fromCharCode(code);
    }).replaceAllMapped(RegExp(r'&#[xX]([0-9a-fA-F]+);?'), (match) {
      final rawHex = match.group(1) ?? '';
      final code = int.tryParse(rawHex, radix: 16);
      if (code == null || code <= 0 || code >= 0x110000) {
        return match.group(0)!;
      }
      if (code == 0x3C || code == 0x3E || code == 0x26) {
        return match.group(0)!;
      }
      return String.fromCharCode(code);
    });

    return decoded;
  }

  /// Asynchronous sanitization offloaded to a background isolate via [compute].
  static Future<String> sanitizeAsync(String htmlText) async {
    if (htmlText.length < 2048) {
      // Small HTML strings don't incur thread handoff overhead
      return sanitize(htmlText);
    }
    return compute(sanitize, htmlText);
  }

  /// Escapes text for safe inclusion in HTML body/attributes.
  static String escapeHtml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }
}
