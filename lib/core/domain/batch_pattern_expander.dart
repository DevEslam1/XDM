/// Expands batch URL patterns such as:
/// - Numeric ranges with optional zero-padding and step:
///   `https://example.com/ep[01-12].mp4` or `https://example.com/p[1-10:2].jpg`
/// - Alphabetic ranges:
///   `https://example.com/part-[a-d].zip` or `https://example.com/vol-[A-C].pdf`
/// - Brace sets:
///   `https://example.com/video_{720p,1080p}.mp4`
///
/// Also supports parsing `.txt` URL list files (skipping blank lines and `#`
/// comments, expanding any pattern lines, and deduplicating in order).
class BatchPatternExpander {
  BatchPatternExpander._();

  static const int defaultMaxUrls = 500;

  static final RegExp _numericRangePattern = RegExp(
    r'\[(\d+)-(\d+)(?::(\d+))?\]',
  );

  static final RegExp _alphaRangePattern = RegExp(
    r'\[([a-z])-([a-z])\]|\[([A-Z])-([A-Z])\]',
  );

  static final RegExp _braceSetPattern = RegExp(
    r'\{([^{}]+,[^{}]+)\}',
  );

  /// Returns `true` if [input] contains any supported batch expansion pattern.
  static bool hasPattern(String input) {
    return _numericRangePattern.hasMatch(input) ||
        _alphaRangePattern.hasMatch(input) ||
        _braceSetPattern.hasMatch(input);
  }

  /// Expands [template] into a list of concrete URLs, capped at [maxUrls].
  /// If [template] has no pattern tokens, returns `[template.trim()]` (or empty
  /// if blank).
  static List<String> expand(
    String template, {
    int maxUrls = defaultMaxUrls,
  }) {
    final trimmed = template.trim();
    if (trimmed.isEmpty) return const [];
    final cap = maxUrls < 1 ? 1 : maxUrls;

    var current = <String>[trimmed];

    // Iteratively expand the leftmost token until none remain or cap is hit.
    while (true) {
      final sample = current.first;
      final token = _findFirstToken(sample);
      if (token == null) break;

      final replacements = token.values;
      if (replacements.isEmpty) break;

      final next = <String>[];
      for (final item in current) {
        for (final value in replacements) {
          next.add(item.replaceRange(token.start, token.end, value));
          if (next.length >= cap) break;
        }
        if (next.length >= cap) break;
      }
      current = next;
      if (current.length >= cap && _findFirstToken(current.first) == null) {
        break;
      }
    }

    return current;
  }

  /// Parses a `.txt` batch file or multi-line paste: ignores blank lines and
  /// `#` comment lines, expands any pattern lines, keeps valid HTTP(S)/magnet
  /// URLs, and deduplicates while preserving order.
  static List<String> parseUrlList(
    String content, {
    int maxUrls = defaultMaxUrls,
  }) {
    final cap = maxUrls < 1 ? 1 : maxUrls;
    final seen = <String>{};
    final result = <String>[];

    for (final rawLine in content.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;

      final expanded = hasPattern(line)
          ? expand(line, maxUrls: cap - result.length)
          : <String>[line];

      for (final candidate in expanded) {
        if (!_isSupportedBatchUrl(candidate)) continue;
        if (seen.add(candidate)) {
          result.add(candidate);
          if (result.length >= cap) return result;
        }
      }
    }

    return result;
  }

  static bool _isSupportedBatchUrl(String value) {
    final lower = value.toLowerCase();
    if (lower.startsWith('magnet:?')) return true;
    final uri = Uri.tryParse(value);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }

  static _PatternToken? _findFirstToken(String text) {
    final matches = <_PatternToken>[];

    final numMatch = _numericRangePattern.firstMatch(text);
    if (numMatch != null) {
      final startStr = numMatch.group(1)!;
      final endStr = numMatch.group(2)!;
      final stepStr = numMatch.group(3);
      final startVal = int.tryParse(startStr);
      final endVal = int.tryParse(endStr);
      final step = (stepStr != null ? int.tryParse(stepStr) : 1) ?? 1;
      if (startVal != null && endVal != null && step > 0) {
        final padWidth = startStr.startsWith('0') && startStr.length > 1
            ? startStr.length
            : (endStr.startsWith('0') && endStr.length > 1 ? endStr.length : 0);
        final values = <String>[];
        if (startVal <= endVal) {
          for (var n = startVal; n <= endVal; n += step) {
            values.add(padWidth > 0 ? n.toString().padLeft(padWidth, '0') : '$n');
            if (values.length >= defaultMaxUrls * 2) break;
          }
        } else {
          for (var n = startVal; n >= endVal; n -= step) {
            values.add(padWidth > 0 ? n.toString().padLeft(padWidth, '0') : '$n');
            if (values.length >= defaultMaxUrls * 2) break;
          }
        }
        matches.add(_PatternToken(numMatch.start, numMatch.end, values));
      }
    }

    final alphaMatch = _alphaRangePattern.firstMatch(text);
    if (alphaMatch != null) {
      final startChar = (alphaMatch.group(1) ?? alphaMatch.group(3))!;
      final endChar = (alphaMatch.group(2) ?? alphaMatch.group(4))!;
      final startCode = startChar.codeUnitAt(0);
      final endCode = endChar.codeUnitAt(0);
      final values = <String>[];
      if (startCode <= endCode) {
        for (var c = startCode; c <= endCode; c++) {
          values.add(String.fromCharCode(c));
        }
      } else {
        for (var c = startCode; c >= endCode; c--) {
          values.add(String.fromCharCode(c));
        }
      }
      matches.add(_PatternToken(alphaMatch.start, alphaMatch.end, values));
    }

    final braceMatch = _braceSetPattern.firstMatch(text);
    if (braceMatch != null) {
      final parts = braceMatch
          .group(1)!
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (parts.isNotEmpty) {
        matches.add(_PatternToken(braceMatch.start, braceMatch.end, parts));
      }
    }

    if (matches.isEmpty) return null;
    matches.sort((a, b) => a.start.compareTo(b.start));
    return matches.first;
  }
}

class _PatternToken {
  final int start;
  final int end;
  final List<String> values;

  const _PatternToken(this.start, this.end, this.values);
}
