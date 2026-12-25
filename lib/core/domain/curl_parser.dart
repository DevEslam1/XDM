/// Result of parsing a shell `curl` command into structured HTTP download inputs.
class ParsedCurlCommand {
  final String url;
  final String method;
  final Map<String, String> headers;
  final String? userAgent;
  final String? referer;
  final String? cookies;
  final String? authUsername;
  final String? authPassword;
  final String? outputFileName;

  const ParsedCurlCommand({
    required this.url,
    this.method = 'GET',
    this.headers = const {},
    this.userAgent,
    this.referer,
    this.cookies,
    this.authUsername,
    this.authPassword,
    this.outputFileName,
  });

  /// Merges explicit `-H` headers with `-A`, `-e`, and `-b` flags into a
  /// single header map suitable for `DownloadTask.customHeaders`.
  Map<String, String> get effectiveHeaders {
    final merged = <String, String>{...headers};
    bool hasKeyIgnoreCase(String key) =>
        merged.keys.any((k) => k.toLowerCase() == key.toLowerCase());

    if (userAgent != null &&
        userAgent!.isNotEmpty &&
        !hasKeyIgnoreCase('user-agent')) {
      merged['User-Agent'] = userAgent!;
    }
    if (referer != null &&
        referer!.isNotEmpty &&
        !hasKeyIgnoreCase('referer')) {
      merged['Referer'] = referer!;
    }
    if (cookies != null &&
        cookies!.isNotEmpty &&
        !hasKeyIgnoreCase('cookie')) {
      merged['Cookie'] = cookies!;
    }
    return merged;
  }
}

/// Parses copied browser DevTools / terminal `curl` commands into URL,
/// headers, cookies, referer, user-agent, basic auth, and output filename.
class CurlParser {
  CurlParser._();

  static final RegExp _curlPrefixPattern = RegExp(
    r'^\s*(?:curl(?:\.exe)?)\b',
    caseSensitive: false,
  );

  /// Fast check used by clipboard paste handlers to decide whether to parse
  /// the pasted text as a `curl` command.
  static bool looksLikeCurl(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return false;
    return _curlPrefixPattern.hasMatch(trimmed);
  }

  /// Parses [command] and returns a [ParsedCurlCommand], or `null` if the
  /// input is not a valid `curl` command containing an HTTP(S) URL.
  static ParsedCurlCommand? parse(String command) {
    if (!looksLikeCurl(command)) return null;

    // Normalize POSIX (`\`) and Windows cmd (`^`) line continuations.
    final normalized = command
        .replaceAll(RegExp(r'\\\r?\n'), ' ')
        .replaceAll(RegExp(r'\^\r?\n'), ' ')
        .trim();

    final tokens = _tokenize(normalized);
    if (tokens.isEmpty) return null;

    final firstLower = tokens.first.toLowerCase();
    if (firstLower != 'curl' && firstLower != 'curl.exe') return null;

    String? url;
    var method = 'GET';
    final headers = <String, String>{};
    String? userAgent;
    String? referer;
    String? cookies;
    String? authUsername;
    String? authPassword;
    String? outputFileName;

    // Flags that consume one argument we don't map directly to download headers.
    const ignoredValueFlags = <String>{
      '-d',
      '--data',
      '--data-raw',
      '--data-binary',
      '--data-urlencode',
      '--data-ascii',
      '-F',
      '--form',
      '--form-string',
      '--connect-timeout',
      '-m',
      '--max-time',
      '--retry',
      '--retry-delay',
      '-x',
      '--proxy',
      '--proxy-user',
      '-U',
      '--cacert',
      '--cert',
      '--key',
      '--resolve',
      '--interface',
      '--limit-rate',
      '-w',
      '--write-out',
      '-c',
      '--cookie-jar',
      '-D',
      '--dump-header',
      '--ciphers',
      '--tls-max',
    };

    var i = 1;
    while (i < tokens.length) {
      final token = tokens[i];

      String? takeValue() {
        if (i + 1 < tokens.length) {
          i++;
          return tokens[i];
        }
        return null;
      }

      // Support `--flag=value` form for common long options.
      String flag = token;
      String? inlineValue;
      if (token.startsWith('--')) {
        final eqIdx = token.indexOf('=');
        if (eqIdx > 2) {
          flag = token.substring(0, eqIdx);
          inlineValue = token.substring(eqIdx + 1);
        }
      }

      String? value() => inlineValue ?? takeValue();

      switch (flag) {
        case '--url':
          final v = value();
          if (v != null && _isHttpUrl(v)) {
            url = v;
          }
          break;
        case '-X':
        case '--request':
          final v = value();
          if (v != null && v.trim().isNotEmpty) {
            method = v.trim().toUpperCase();
          }
          break;
        case '-H':
        case '--header':
          final v = value();
          if (v != null) {
            _addHeaderLine(headers, v);
          }
          break;
        case '-A':
        case '--user-agent':
          userAgent = value();
          break;
        case '-e':
        case '--referer':
          referer = value();
          break;
        case '-b':
        case '--cookie':
          final v = value();
          if (v != null && v.isNotEmpty) {
            cookies = cookies == null ? v : '$cookies; $v';
          }
          break;
        case '-u':
        case '--user':
          final v = value();
          if (v != null && v.isNotEmpty) {
            final sep = v.indexOf(':');
            if (sep == -1) {
              authUsername = v;
              authPassword = '';
            } else {
              authUsername = v.substring(0, sep);
              authPassword = v.substring(sep + 1);
            }
          }
          break;
        case '-o':
        case '--output':
          final v = value();
          if (v != null && v.trim().isNotEmpty) {
            outputFileName = v.trim();
          }
          break;
        default:
          if (ignoredValueFlags.contains(flag)) {
            if (inlineValue == null) {
              takeValue();
            }
          } else if (token.startsWith('-')) {
            // Standalone boolean flags (-L, -k, -s, -S, -i, -I, --compressed, etc.)
            if (token == '-I' || token == '--head') {
              method = 'HEAD';
            }
          } else if (url == null && _isHttpUrl(token)) {
            url = token;
          }
          break;
      }
      i++;
    }

    if (url == null || url.isEmpty) return null;

    // Extract Referer / User-Agent / Cookie if supplied via -H so callers can
    // populate dedicated UI fields cleanly.
    for (final entry in headers.entries) {
      final lower = entry.key.toLowerCase();
      if (lower == 'referer' && (referer == null || referer.isEmpty)) {
        referer = entry.value;
      } else if (lower == 'user-agent' &&
          (userAgent == null || userAgent.isEmpty)) {
        userAgent = entry.value;
      } else if (lower == 'cookie' && (cookies == null || cookies.isEmpty)) {
        cookies = entry.value;
      }
    }

    return ParsedCurlCommand(
      url: url,
      method: method,
      headers: Map.unmodifiable(headers),
      userAgent: userAgent,
      referer: referer,
      cookies: cookies,
      authUsername: authUsername,
      authPassword: authPassword,
      outputFileName: outputFileName,
    );
  }

  static void _addHeaderLine(Map<String, String> headers, String raw) {
    final sep = raw.indexOf(':');
    if (sep <= 0) return;
    final key = raw.substring(0, sep).trim();
    final val = raw.substring(sep + 1).trim();
    if (key.isEmpty || val.isEmpty) return;
    // Reject CR/LF header injection.
    if (key.contains('\r') ||
        key.contains('\n') ||
        val.contains('\r') ||
        val.contains('\n')) {
      return;
    }
    headers[key] = val;
  }

  static bool _isHttpUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }

  /// Shell-like tokenizer supporting `'...'`, `"..."`, `$'...'`, and `\` escapes.
  static List<String> _tokenize(String input) {
    final tokens = <String>[];
    final buf = StringBuffer();
    var inSingle = false;
    var inDouble = false;
    var inAnsiC = false;
    var hasToken = false;

    var i = 0;
    while (i < input.length) {
      final ch = input[i];

      if (inSingle) {
        if (ch == "'") {
          inSingle = false;
        } else {
          buf.write(ch);
        }
        i++;
        continue;
      }

      if (inAnsiC) {
        if (ch == '\\' && i + 1 < input.length) {
          final next = input[i + 1];
          switch (next) {
            case 'n':
              buf.write('\n');
              break;
            case 'r':
              buf.write('\r');
              break;
            case 't':
              buf.write('\t');
              break;
            case "'":
            case '"':
            case '\\':
              buf.write(next);
              break;
            default:
              buf.write(next);
              break;
          }
          i += 2;
          continue;
        }
        if (ch == "'") {
          inAnsiC = false;
        } else {
          buf.write(ch);
        }
        i++;
        continue;
      }

      if (inDouble) {
        if (ch == '\\' && i + 1 < input.length) {
          final next = input[i + 1];
          if (next == '"' || next == '\\' || next == '\$' || next == '`') {
            buf.write(next);
            i += 2;
            continue;
          }
        }
        if (ch == '"') {
          inDouble = false;
        } else {
          buf.write(ch);
        }
        i++;
        continue;
      }

      // Outside quotes
      if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
        if (hasToken) {
          tokens.add(buf.toString());
          buf.clear();
          hasToken = false;
        }
        i++;
        continue;
      }

      if (ch == '\$' && i + 1 < input.length && input[i + 1] == "'") {
        inAnsiC = true;
        hasToken = true;
        i += 2;
        continue;
      }

      if (ch == "'") {
        inSingle = true;
        hasToken = true;
        i++;
        continue;
      }

      if (ch == '"') {
        inDouble = true;
        hasToken = true;
        i++;
        continue;
      }

      if (ch == '\\' && i + 1 < input.length) {
        buf.write(input[i + 1]);
        hasToken = true;
        i += 2;
        continue;
      }

      // Windows cmd caret escape (e.g. `^"`)
      if (ch == '^' && i + 1 < input.length) {
        buf.write(input[i + 1]);
        hasToken = true;
        i += 2;
        continue;
      }

      buf.write(ch);
      hasToken = true;
      i++;
    }

    if (hasToken) {
      tokens.add(buf.toString());
    }

    return tokens;
  }
}
