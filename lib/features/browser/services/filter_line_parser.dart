import 'adblock_filter_updater.dart';

class FilterParseResult {
  final Set<String> blocked;
  final Set<String> excepted;
  final Set<String> badfiltered;
  final Map<String, Set<String>> domainScopedBlocks;
  final Map<String, Set<String>> domainScopedExceptions;
  final Set<String> elemhideExemptDomains;
  final Set<String> scriptletRules;
  final Map<String, Set<String>> siteScriptletRules;
  final Set<String> globalScriptletExceptions;
  final Map<String, Set<String>> scriptletExceptions;
  final Set<String> cosmeticRules;
  final Set<String> globalCosmeticExceptions;
  final Map<String, Set<String>> siteCosmeticRules;
  final Map<String, Set<String>> cosmeticExceptions;
  final Set<String> urlPatterns;
  final List<String> exactPathPatterns;

  FilterParseResult({
    Set<String>? blocked,
    Set<String>? excepted,
    Set<String>? badfiltered,
    Map<String, Set<String>>? domainScopedBlocks,
    Map<String, Set<String>>? domainScopedExceptions,
    Set<String>? elemhideExemptDomains,
    Set<String>? scriptletRules,
    Map<String, Set<String>>? siteScriptletRules,
    Set<String>? globalCosmeticExceptions,
    Set<String>? globalScriptletExceptions,
    Map<String, Set<String>>? scriptletExceptions,
    Set<String>? cosmeticRules,
    Map<String, Set<String>>? siteCosmeticRules,
    Map<String, Set<String>>? cosmeticExceptions,
    Set<String>? urlPatterns,
    List<String>? exactPathPatterns,
  })  : blocked = blocked ?? <String>{},
        excepted = excepted ?? <String>{},
        badfiltered = badfiltered ?? <String>{},
        domainScopedBlocks = domainScopedBlocks ?? <String, Set<String>>{},
        domainScopedExceptions =
            domainScopedExceptions ?? <String, Set<String>>{},
        elemhideExemptDomains = elemhideExemptDomains ?? <String>{},
        scriptletRules = scriptletRules ?? <String>{},
        siteScriptletRules = siteScriptletRules ?? <String, Set<String>>{},
        globalScriptletExceptions = globalScriptletExceptions ?? <String>{},
        scriptletExceptions = scriptletExceptions ?? <String, Set<String>>{},
        cosmeticRules = cosmeticRules ?? <String>{},
        globalCosmeticExceptions = globalCosmeticExceptions ?? <String>{},
        siteCosmeticRules = siteCosmeticRules ?? <String, Set<String>>{},
        cosmeticExceptions = cosmeticExceptions ?? <String, Set<String>>{},
        urlPatterns = urlPatterns ?? <String>{},
        exactPathPatterns = exactPathPatterns ?? <String>[];
}

class FilterLineParser {
  static const int maxLineLength = 2048;
  static const int maxSelectorLength = 200;

  static final RegExp _whitespacePattern = RegExp(r'\s+');

  static final RegExp _domainValidationPattern = RegExp(
    r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$',
  );

  static final RegExp _pureIpv4Pattern = RegExp(
    r'^(?:\d{1,3}\.){3}\d{1,3}$',
  );

  static final RegExp _abpExceptionHostPattern = RegExp(
    r'^@@\|\|([a-zA-Z0-9][a-zA-Z0-9.-]*[a-zA-Z0-9])(?:\^(\/?.*)|(\/.*)|())$',
  );

  static final RegExp _abpBlockHostPattern = RegExp(
    r'^\|\|([a-zA-Z0-9][a-zA-Z0-9.-]*[a-zA-Z0-9])\^(.*)$',
  );

  static final RegExp _plainDomainPattern = RegExp(
    r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?)+$',
  );

  static final RegExp _dangerousCssFunctions = RegExp(
    r'(?:url|expression)\s*\(|@(?:import|charset|namespace|keyframes|font-face)|(?:javascript|vbscript|data)\s*:',
    caseSensitive: false,
  );

  static const List<String> _proceduralPseudoTokens = [
    ':-abp-',
    ':has-text(',
    ':xpath(',
    ':matches-css(',
    ':matches-css-before(',
    ':matches-css-after(',
    ':matches-attr(',
    ':matches-path(',
    ':matches-prop(',
    ':min-text-length(',
    ':upward(',
    ':remove(',
    ':remove-attr(',
    ':remove-class(',
    ':style(',
    ':watch-attr(',
    ':nth-ancestor(',
    ':others(',
  ];

  /// Legitimate file-hosting, developer, and core infrastructure domains that
  /// must never be globally blocked due to over-broad filter rules (e.g. `$popup`).
  static const Set<String> _protectedDownloadAndInfraDomains = {
    'localhost',
    'localhost.localdomain',
    'local',
    'broadcasthost',
    'ip6-localhost',
    'ip6-loopback',
    'github.com',
    'githubusercontent.com',
    'githubassets.com',
    'gitlab.com',
    'bitbucket.org',
    'sourceforge.net',
    'archive.org',
    'mediafire.com',
    'mega.nz',
    'mega.co.nz',
    'drive.google.com',
    'drive.usercontent.google.com',
    'docs.google.com',
    'dropbox.com',
    'dl.dropboxusercontent.com',
    'onedrive.live.com',
    '1drv.ms',
    'sharepoint.com',
    'wetransfer.com',
    'we.tl',
    'box.com',
    'pixeldrain.com',
    'gofile.io',
    'buzzheavier.com',
    '1fichier.com',
    'apkmirror.com',
    'apkpure.com',
    'apkpure.net',
    'uptodown.com',
    'uptodown.net',
    'f-droid.org',
  };

  /// Checks whether parentheses in [text] are balanced (quote-aware).
  static bool areParensBalanced(String text) {
    var openCount = 0;
    int? activeQuote;
    var escaped = false;
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (escaped) {
        escaped = false;
        continue;
      }
      if (code == 92) {
        // '\'
        escaped = true;
        continue;
      }
      if (activeQuote != null) {
        if (code == activeQuote) {
          activeQuote = null;
        }
        continue;
      }
      if (code == 34 || code == 39) {
        // '"' or "'"
        activeQuote = code;
        continue;
      }
      if (code == 40) {
        // '('
        openCount++;
      } else if (code == 41) {
        // ')'
        openCount--;
        if (openCount < 0) return false;
      }
    }
    return activeQuote == null && openCount == 0;
  }

  /// Validates that [selector] is a standard, non-procedural CSS selector that
  /// cannot break out of a `<style>` sheet or invalidate a selector group.
  static bool isValidCssSelector(String selector) {
    final trimmed = selector.trim();
    if (trimmed.isEmpty || trimmed.length > maxSelectorLength) return false;

    // HTML filter syntax (`##^script...`) or empty universal/root nukes.
    if (trimmed.startsWith('^')) return false;
    final lower = trimmed.toLowerCase();
    if (lower == '*' ||
        lower == 'html' ||
        lower == 'body' ||
        lower == 'head' ||
        lower == 'main' ||
        lower == '#app' ||
        lower == '#root' ||
        lower == '#__next') {
      return false;
    }

    // Reject characters that can break out of CSS blocks or inject HTML/comments.
    if (trimmed.contains('{') ||
        trimmed.contains('}') ||
        trimmed.contains(';') ||
        trimmed.contains('\r') ||
        trimmed.contains('\n') ||
        trimmed.contains('<') ||
        trimmed.contains('/*') ||
        trimmed.contains('*/')) {
      return false;
    }

    if (_dangerousCssFunctions.hasMatch(trimmed)) {
      return false;
    }

    for (final token in _proceduralPseudoTokens) {
      if (lower.contains(token)) return false;
    }

    // Verify balanced (), [], and quotes so one malformed selector cannot
    // invalidate an entire CSS rule block.
    var parens = 0;
    var brackets = 0;
    int? quote;
    var escaped = false;
    for (var i = 0; i < trimmed.length; i++) {
      final c = trimmed.codeUnitAt(i);
      if (escaped) {
        escaped = false;
        continue;
      }
      if (c == 92) {
        escaped = true;
        continue;
      }
      if (quote != null) {
        if (c == quote) quote = null;
        continue;
      }
      if (c == 34 || c == 39) {
        quote = c;
      } else if (c == 40) {
        parens++;
      } else if (c == 41) {
        parens--;
        if (parens < 0) return false;
      } else if (c == 91) {
        brackets++;
      } else if (c == 93) {
        brackets--;
        if (brackets < 0) return false;
      }
    }
    return quote == null && parens == 0 && brackets == 0 && !escaped;
  }

  static bool _isValidBlockableDomain(String domain) {
    if (domain.isEmpty ||
        domain.startsWith('.') ||
        domain.endsWith('.') ||
        _pureIpv4Pattern.hasMatch(domain) ||
        _protectedDownloadAndInfraDomains.contains(domain)) {
      return false;
    }
    return _domainValidationPattern.hasMatch(domain);
  }

  static String _normalizeDomainToken(String raw) {
    var d = raw.trim().toLowerCase();
    if (d.endsWith('.')) {
      d = d.substring(0, d.length - 1);
    }
    return d;
  }

  /// Parses filter list lines into structured [FilterParseResult].
  static FilterParseResult parse(List<String> lines, FilterType type) {
    final result = FilterParseResult();

    for (final rawLine in lines) {
      if (rawLine.isEmpty || rawLine.length > maxLineLength) continue;
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;

      // Comments & section headers
      if (trimmed.startsWith('!') ||
          trimmed.startsWith('[') ||
          (trimmed.startsWith('#') &&
              !trimmed.startsWith('##') &&
              !trimmed.startsWith('#@#') &&
              !trimmed.startsWith('#?#') &&
              !trimmed.startsWith('#@?#') &&
              !trimmed.startsWith(r'#$#') &&
              !trimmed.startsWith(r'#@$#') &&
              !trimmed.startsWith('#%#') &&
              !trimmed.startsWith('#@%#'))) {
        continue;
      }

      // Skip extended procedural / AdGuard CSS-injection / JS-snippet rules
      // so they never contaminate standard CSS selector sets.
      if (trimmed.contains('#?#') ||
          trimmed.contains('#@?#') ||
          trimmed.contains(r'#$#') ||
          trimmed.contains(r'#@$#') ||
          trimmed.contains('#%#') ||
          trimmed.contains('#@%#')) {
        continue;
      }

      // Scriptlet exception rules: #@#+js(...) or site.com#@#+js(...)
      if (trimmed.contains('#@#+js(')) {
        final idx = trimmed.indexOf('#@#+js(');
        final firstPart = trimmed.substring(0, idx);
        final afterPrefix = trimmed.substring(idx + 7);
        final closeIdx = afterPrefix.lastIndexOf(')');
        if (closeIdx == -1 || !areParensBalanced(trimmed)) {
          continue;
        }
        final scriptlet = afterPrefix.substring(0, closeIdx).trim();
        if (scriptlet.isEmpty) {
          // Empty `#@#+js()` disables all scriptlets on the listed domains.
          if (firstPart.isNotEmpty) {
            for (final rawDom in firstPart.split(',')) {
              final dom = _normalizeDomainToken(rawDom);
              if (dom.isEmpty || dom.startsWith('~')) continue;
              result.scriptletExceptions
                  .putIfAbsent(dom, () => <String>{})
                  .add('*');
            }
          }
          continue;
        }
        if (firstPart.isEmpty) {
          result.scriptletRules.remove(scriptlet);
          result.globalScriptletExceptions.add(scriptlet);
        } else {
          for (final rawDom in firstPart.split(',')) {
            final dom = _normalizeDomainToken(rawDom);
            if (dom.isEmpty || dom.startsWith('~')) continue;
            result.scriptletExceptions
                .putIfAbsent(dom, () => <String>{})
                .add(scriptlet);
          }
        }
        continue;
      }

      // Scriptlet rules: ##+js(...) or site.com##+js(...)
      if (trimmed.contains('##+js(')) {
        final idx = trimmed.indexOf('##+js(');
        final firstPart = trimmed.substring(0, idx);
        final afterPrefix = trimmed.substring(idx + 6);
        final closeIdx = afterPrefix.lastIndexOf(')');
        if (closeIdx == -1 || !areParensBalanced(trimmed)) {
          continue;
        }

        final scriptlet = afterPrefix.substring(0, closeIdx).trim();
        if (scriptlet.isNotEmpty) {
          if (firstPart.isEmpty) {
            if (!result.globalScriptletExceptions.contains(scriptlet)) {
              result.scriptletRules.add(scriptlet);
            }
          } else {
            final domainsList = firstPart.split(',');
            var hasPositiveDomain = false;
            final negatedDomains = <String>[];
            for (final rawDom in domainsList) {
              final domain = rawDom.trim().toLowerCase();
              if (domain.isEmpty) continue;
              if (domain.startsWith('~')) {
                final exc = _normalizeDomainToken(domain.substring(1));
                if (exc.isNotEmpty) {
                  negatedDomains.add(exc);
                  result.scriptletExceptions
                      .putIfAbsent(exc, () => <String>{})
                      .add(scriptlet);
                }
              } else {
                final norm = _normalizeDomainToken(domain);
                if (norm.isNotEmpty) {
                  hasPositiveDomain = true;
                  result.siteScriptletRules
                      .putIfAbsent(norm, () => <String>{})
                      .add(scriptlet);
                }
              }
            }
            // `~example.com##+js(...)` with only negated domains is a global
            // scriptlet with per-site exceptions.
            if (!hasPositiveDomain &&
                negatedDomains.isNotEmpty &&
                !result.globalScriptletExceptions.contains(scriptlet)) {
              result.scriptletRules.add(scriptlet);
            }
          }
        }
        continue;
      }

      // Cosmetic exception rules: #@#.ad-container, site.com#@#.ad-container
      if (trimmed.contains('#@#')) {
        final idx = trimmed.indexOf('#@#');
        final firstPart = trimmed.substring(0, idx);
        final selector = trimmed.substring(idx + 3).trim();
        if (isValidCssSelector(selector)) {
          if (firstPart.isEmpty) {
            result.cosmeticRules.remove(selector);
            result.globalCosmeticExceptions.add(selector);
          } else {
            for (final rawDom in firstPart.split(',')) {
              final domain = _normalizeDomainToken(rawDom);
              if (domain.isEmpty || domain.startsWith('~')) continue;
              result.cosmeticExceptions
                  .putIfAbsent(domain, () => <String>{})
                  .add(selector);
            }
          }
        }
        continue;
      }

      // Cosmetic rules: ##.ad-container, ###sidebar-ad, site.com##.ad
      if (trimmed.contains('##')) {
        final idx = trimmed.indexOf('##');
        final firstPart = trimmed.substring(0, idx);
        final selector = trimmed.substring(idx + 2).trim();
        if (isValidCssSelector(selector)) {
          if (firstPart.isEmpty) {
            if (!result.globalCosmeticExceptions.contains(selector)) {
              result.cosmeticRules.add(selector);
            }
          } else {
            final domainsList = firstPart.split(',');
            var hasPositiveDomain = false;
            var hasNegatedDomain = false;
            for (final rawDom in domainsList) {
              final domain = rawDom.trim().toLowerCase();
              if (domain.isEmpty) continue;
              if (domain.startsWith('~')) {
                final excDomain = _normalizeDomainToken(domain.substring(1));
                if (excDomain.isNotEmpty) {
                  hasNegatedDomain = true;
                  result.cosmeticExceptions
                      .putIfAbsent(excDomain, () => <String>{})
                      .add(selector);
                }
              } else {
                final norm = _normalizeDomainToken(domain);
                if (norm.isNotEmpty) {
                  hasPositiveDomain = true;
                  result.siteCosmeticRules
                      .putIfAbsent(norm, () => <String>{})
                      .add(selector);
                }
              }
            }
            if (!hasPositiveDomain &&
                hasNegatedDomain &&
                !result.globalCosmeticExceptions.contains(selector)) {
              result.cosmeticRules.add(selector);
            }
          }
        }
        continue;
      }

      // ABP Exception rules: @@||domain^...
      if (trimmed.startsWith('@@')) {
        _parseExceptionRule(trimmed, result);
        continue;
      }

      // Hosts file format: "127.0.0.1 domain.com" or "0.0.0.0 domain.com"
      if (trimmed.startsWith('127.0.0.1') || trimmed.startsWith('0.0.0.0')) {
        var cleanLine = trimmed;
        final commentIdx = cleanLine.indexOf('#');
        if (commentIdx != -1) {
          cleanLine = cleanLine.substring(0, commentIdx).trim();
        }
        final parts = cleanLine.split(_whitespacePattern);
        for (var i = 1; i < parts.length; i++) {
          final domain = _normalizeDomainToken(parts[i]);
          if (_isValidBlockableDomain(domain)) {
            result.blocked.add(domain);
          }
        }
        continue;
      }

      // ABP-style ||domain^... network rules
      if (trimmed.startsWith('||')) {
        _parseAbpBlockRule(trimmed, result);
        continue;
      }

      // Plain domain-per-line format
      var plainDomain = trimmed;
      if (plainDomain.contains('#')) {
        plainDomain = plainDomain.substring(0, plainDomain.indexOf('#')).trim();
      }
      plainDomain = _normalizeDomainToken(plainDomain);
      if (!plainDomain.contains('/') &&
          !plainDomain.contains(r'$') &&
          !plainDomain.contains('*') &&
          _plainDomainPattern.hasMatch(plainDomain) &&
          _isValidBlockableDomain(plainDomain)) {
        result.blocked.add(plainDomain);
        continue;
      }

      // URL path patterns: /ads/banner
      if (trimmed.startsWith('/') && !trimmed.startsWith('//')) {
        // Skip ABP filter modifiers like /$popup, /$third-party, /$image
        if (trimmed.startsWith(r'/$') || trimmed.contains(r'$')) {
          continue;
        }
        // Skip regex lines like /regex/
        if (trimmed.endsWith('/') && trimmed.length > 2) {
          continue;
        }
        // Require meaningful pattern length (>= 6) to avoid false positive substring matches
        if (trimmed.length < 6) {
          continue;
        }
        // Reject patterns with excessive wildcards to prevent ReDoS
        if ('*'.allMatches(trimmed).length > 6) {
          continue;
        }
        // Never treat paths targeting downloads, files, or standard web assets as ad paths
        final lower = trimmed.toLowerCase();
        if (lower.contains('download') ||
            lower.contains('upload') ||
            lower.contains('getfile') ||
            lower.contains('asset') ||
            lower.contains('static') ||
            lower.contains('vendor') ||
            lower.contains('plugin') ||
            lower.contains('widget') ||
            lower.contains('module') ||
            lower.contains('media') ||
            lower.contains('script') ||
            lower.contains('style') ||
            lower.contains('component') ||
            lower.contains('theme') ||
            lower.contains('chunk') ||
            lower.contains('admin') ||
            lower.contains('adapt') ||
            lower.contains('build') ||
            lower.contains('dist')) {
          continue;
        }
        result.urlPatterns.add(trimmed);
        if (!trimmed.contains('*')) {
          result.exactPathPatterns.add(trimmed);
        }
        continue;
      }
    }

    return result;
  }

  /// Parses an `@@` ABP exception rule without letting site-scoped (`$domain=`),
  /// path-scoped (`@@||ad.com^/pixel.gif`), or cosmetic-only (`$elemhide`)
  /// exceptions globally whitelist an ad network across all sites.
  static void _parseExceptionRule(String trimmed, FilterParseResult result) {
    final dollarIdx = trimmed.indexOf(r'$');
    final patternPart =
        dollarIdx == -1 ? trimmed : trimmed.substring(0, dollarIdx);
    final optionsPart =
        dollarIdx == -1 ? '' : trimmed.substring(dollarIdx + 1).trim();

    final match = _abpExceptionHostPattern.firstMatch(patternPart);
    if (match == null) return;

    final domain = _normalizeDomainToken(match.group(1)!);
    if (domain.isEmpty || !domain.contains('.')) return;

    final trailingPath = (match.group(2) ?? match.group(3) ?? '').trim();
    // Path-specific exception (e.g. `@@||adnet.com^/allow.js`) must NOT
    // globally whitelist the entire host `adnet.com`.
    if (trailingPath.isNotEmpty && trailingPath != '/') {
      return;
    }

    if (optionsPart.isEmpty) {
      result.excepted.add(domain);
      return;
    }

    final options = optionsPart
        .split(',')
        .map((o) => o.trim().toLowerCase())
        .where((o) => o.isNotEmpty)
        .toList();

    if (options.contains('badfilter')) return;

    // Extract any `domain=` restrictions.
    final positiveSiteDomains = <String>[];
    var hasDomainModifier = false;
    var hasCosmeticOnlyModifier = false;
    var hasWholeDomainModifier = false;
    var hasPartialResourceModifier = false;

    const cosmeticModifiers = {
      'elemhide',
      'ehide',
      'generichide',
      'ghide',
      'specifichide',
      'shide'
    };
    const wholeDomainModifiers = {
      'document',
      'doc',
      'all',
      'important',
      'third-party',
      '3p',
      '~third-party',
      '1p'
    };
    const partialResourceModifiers = {
      'image',
      'stylesheet',
      'css',
      'font',
      'media',
      'ping',
      'csp',
      'webrtc',
      'popup',
      'object',
    };

    for (final opt in options) {
      if (opt.startsWith('domain=') || opt.startsWith('from=')) {
        hasDomainModifier = true;
        final rawDomains = opt.substring(opt.indexOf('=') + 1).split('|');
        for (final rd in rawDomains) {
          final clean = _normalizeDomainToken(rd);
          if (clean.isEmpty || clean.startsWith('~')) continue;
          positiveSiteDomains.add(clean);
        }
      } else if (cosmeticModifiers.contains(opt)) {
        hasCosmeticOnlyModifier = true;
      } else if (wholeDomainModifiers.contains(opt)) {
        hasWholeDomainModifier = true;
      } else if (partialResourceModifiers.contains(opt)) {
        hasPartialResourceModifier = true;
      }
    }

    if (hasCosmeticOnlyModifier && !hasWholeDomainModifier) {
      if (!hasDomainModifier) {
        result.elemhideExemptDomains.add(domain);
      }
      return;
    }

    // Partial resource exceptions (e.g. `$image` or `$csp`) shouldn't unblock
    // scripts/trackers from that domain globally.
    if (hasPartialResourceModifier && !hasWholeDomainModifier) {
      return;
    }

    if (hasDomainModifier) {
      for (final site in positiveSiteDomains) {
        result.domainScopedExceptions
            .putIfAbsent(site, () => <String>{})
            .add(domain);
      }
      return;
    }

    result.excepted.add(domain);
  }

  /// Parses an ABP `||domain^...` network rule while respecting `$badfilter`,
  /// `$domain=`, `$~third-party`, `$popup`, and sub-paths so scoped rules never
  /// over-block legitimate domains globally.
  static void _parseAbpBlockRule(String trimmed, FilterParseResult result) {
    final dollarIdx = trimmed.indexOf(r'$');
    final patternPart =
        dollarIdx == -1 ? trimmed : trimmed.substring(0, dollarIdx);
    final optionsPart =
        dollarIdx == -1 ? '' : trimmed.substring(dollarIdx + 1).trim();

    final match = _abpBlockHostPattern.firstMatch(patternPart);
    if (match == null) return;

    final domain = _normalizeDomainToken(match.group(1)!);
    if (!_isValidBlockableDomain(domain)) return;

    final trailingAfterCaret = (match.group(2) ?? '').trim();
    // If there is a specific path after `^` (e.g. `||site.com^/ads/banner.js`),
    // do not block the entire `site.com` domain.
    if (trailingAfterCaret.isNotEmpty && trailingAfterCaret != '/') {
      return;
    }

    if (optionsPart.isEmpty) {
      result.blocked.add(domain);
      return;
    }

    final options = optionsPart
        .split(',')
        .map((o) => o.trim().toLowerCase())
        .where((o) => o.isNotEmpty)
        .toList();

    if (options.contains('badfilter')) {
      result.blocked.remove(domain);
      result.badfiltered.add(domain);
      return;
    }

    // First-party-only rules (`~third-party` / `1p`) should not globally block
    // third-party requests or entire domains.
    if ((options.contains('~third-party') ||
            options.contains('1p') ||
            options.contains('first-party')) &&
        !options.contains('third-party') &&
        !options.contains('3p')) {
      return;
    }

    // Rules that ONLY block popups (`$popup` or `$popup,third-party`) often
    // target legitimate file hosts used in ad redirects; do not block all
    // subresources/downloads from those hosts globally.
    final nonMetaOptions = options
        .where((o) =>
            o != 'third-party' &&
            o != '3p' &&
            o != 'important' &&
            !o.startsWith('domain=') &&
            !o.startsWith('from='))
        .toList();
    if (nonMetaOptions.length == 1 && nonMetaOptions.first == 'popup') {
      return;
    }

    // Unsupported modifier-only rules like `$csp=...`, `$removeparam=...`,
    // `$redirect-rule=...`, `$rewrite=...` modify headers/params rather than
    // blocking the entire domain.
    if (options.any((o) =>
        o.startsWith('csp=') ||
        o == 'csp' ||
        o.startsWith('removeparam') ||
        o.startsWith('Permissions-Policy'.toLowerCase()) ||
        o.startsWith('header='))) {
      return;
    }

    var hasDomainModifier = false;
    final positiveDomains = <String>[];
    final negatedDomains = <String>[];

    for (final opt in options) {
      if (opt.startsWith('domain=') || opt.startsWith('from=')) {
        hasDomainModifier = true;
        final entries = opt.substring(opt.indexOf('=') + 1).split('|');
        for (final rawEntry in entries) {
          final e = rawEntry.trim().toLowerCase();
          if (e.isEmpty) continue;
          if (e.startsWith('~')) {
            final neg = _normalizeDomainToken(e.substring(1));
            if (neg.isNotEmpty) negatedDomains.add(neg);
          } else {
            final pos = _normalizeDomainToken(e);
            if (pos.isNotEmpty) positiveDomains.add(pos);
          }
        }
      }
    }

    if (hasDomainModifier) {
      if (positiveDomains.isNotEmpty) {
        for (final pageDomain in positiveDomains) {
          result.domainScopedBlocks
              .putIfAbsent(pageDomain, () => <String>{})
              .add(domain);
        }
        return;
      }
      // `domain=~allow.com`: block everywhere except `allow.com`.
      if (negatedDomains.isNotEmpty) {
        result.blocked.add(domain);
        for (final allowSite in negatedDomains) {
          result.domainScopedExceptions
              .putIfAbsent(allowSite, () => <String>{})
              .add(domain);
        }
        return;
      }
    }

    result.blocked.add(domain);
  }
}
