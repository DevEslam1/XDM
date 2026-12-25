import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dmx/core/services/logging_service.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

import '../../../core/services/engine/ssrf_guard.dart';
import '../models/filter_subscription.dart';
import 'filter_line_parser.dart';

enum FilterType { ads, tracking }

FilterParseResult _parseFilterLinesIsolate(
    ({List<String> lines, FilterType type}) args) {
  return FilterLineParser.parse(args.lines, args.type);
}

class _FilterSource {
  final String name;
  final String url;

  /// Optional fallback URL tried when [url] fails (e.g. CDN mirror).
  final String? fallbackUrl;
  final FilterType type;
  final double regressionThreshold;

  const _FilterSource({
    required this.name,
    required this.url,
    this.fallbackUrl,
    required this.type,
    this.regressionThreshold = 0.50,
  });
}

class _PathTrieNode {
  final Map<int, _PathTrieNode> children = {};
  bool isEnd = false;
}

class _PathTrie {
  final _PathTrieNode root = _PathTrieNode();

  void insert(String pattern) {
    if (pattern.isEmpty) return;
    var current = root;
    for (var i = 0; i < pattern.length; i++) {
      final code = pattern.codeUnitAt(i);
      current = current.children.putIfAbsent(code, () => _PathTrieNode());
    }
    current.isEnd = true;
  }

  bool searchSubstrings(String text) {
    if (text.isEmpty || root.children.isEmpty) return false;
    final len = text.length;
    for (var i = 0; i < len; i++) {
      final firstCode = text.codeUnitAt(i);
      var current = root.children[firstCode];
      if (current == null) continue;
      if (current.isEnd) return true;
      for (var j = i + 1; j < len; j++) {
        final code = text.codeUnitAt(j);
        final next = current!.children[code];
        if (next == null) break;
        if (next.isEnd) return true;
        current = next;
      }
    }
    return false;
  }

  void clear() {
    root.children.clear();
  }
}

class _StagingRules {
  final Set<String> badfiltered = <String>{};
  final Set<String> urlPatterns = <String>{};
  final List<String> exactPathPatterns = <String>[];
  final Set<String> cosmeticRules = <String>{};
  final Map<String, Set<String>> siteCosmeticRules = <String, Set<String>>{};
  final Map<String, Set<String>> cosmeticExceptions = <String, Set<String>>{};
  final Set<String> globalCosmeticExceptions = <String>{};
  final Set<String> elemhideExemptDomains = <String>{};
  final Set<String> scriptletRules = <String>{};
  final Map<String, Set<String>> siteScriptletRules = <String, Set<String>>{};
  final Set<String> globalScriptletExceptions = <String>{};
  final Map<String, Set<String>> scriptletExceptions = <String, Set<String>>{};
  final Map<String, Set<String>> domainScopedBlocks = <String, Set<String>>{};
  final Map<String, Set<String>> domainScopedExceptions =
      <String, Set<String>>{};
}

class AdBlockFilterUpdater {
  static final AdBlockFilterUpdater _instance =
      AdBlockFilterUpdater._internal();
  AdBlockFilterUpdater._internal();
  factory AdBlockFilterUpdater() => _instance;
  static AdBlockFilterUpdater get instance => _instance;

  static final _log = Logger('AdBlockFilterUpdater');
  static final _lock = Lock();

  // ── Filter sources with CDN fallbacks ─────────────────────────────────────
  static const _sources = [
    _FilterSource(
      name: 'EasyList',
      url: 'https://easylist.to/easylist/easylist.txt',
      fallbackUrl: 'https://easylist-downloads.adblockplus.org/easylist.txt',
      type: FilterType.ads,
      regressionThreshold: 0.30, // Allows valid rule consolidations
    ),
    _FilterSource(
      name: 'EasyPrivacy',
      url: 'https://easylist.to/easylist/easyprivacy.txt',
      fallbackUrl: 'https://easylist-downloads.adblockplus.org/easyprivacy.txt',
      type: FilterType.tracking,
      regressionThreshold: 0.30,
    ),
    _FilterSource(
      name: 'EasyList-AntiAdblock',
      url: 'https://easylist-downloads.adblockplus.org/antiadblockfilters.txt',
      type: FilterType.ads,
    ),
    _FilterSource(
      name: 'PeterLowe',
      url:
          'https://pgl.yoyo.org/adservers/serverlist.php?hostformat=hosts&showintro=0&mimetype=plaintext',
      type: FilterType.ads,
    ),
    _FilterSource(
      name: 'AdGuardDNS',
      url:
          'https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt',
      fallbackUrl:
          'https://raw.githubusercontent.com/AdguardTeam/AdguardFilters/master/Filters/filter_15_DnsFilter/filter.txt',
      type: FilterType.ads,
    ),
    _FilterSource(
      name: 'AdAway',
      url: 'https://adaway.org/hosts.txt',
      type: FilterType.ads,
    ),
    _FilterSource(
      name: 'uBlock-Filters',
      url:
          'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters.txt',
      type: FilterType.ads,
    ),
    _FilterSource(
      name: 'uBlock-Badware',
      url:
          'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/badware.txt',
      type: FilterType.ads,
    ),
    _FilterSource(
      name: 'uBlock-Privacy',
      url:
          'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/privacy.txt',
      type: FilterType.tracking,
    ),
    _FilterSource(
      name: 'uBlock-Unbreak',
      url:
          'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/unbreak.txt',
      type: FilterType.ads,
    ),
    _FilterSource(
      name: 'uBlock-QuickFixes',
      url:
          'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/quick-fixes.txt',
      type: FilterType.ads,
    ),
  ];

  static const _lastUpdateKey = 'adblock_last_update_ms';
  static const _domainsKey = 'adblock_downloaded_domains';
  static const _enabledKey = 'adblock_auto_update_enabled';
  static const _updateIntervalDays = 7;
  static const _maxDomains = 150000;
  static const _maxDownloadBytes = 25 * 1024 * 1024; // 25 MB safety ceiling

  static const _patternsKey = 'adblock_url_patterns';
  static const _cosmeticKey = 'adblock_cosmetic_rules_v2';
  static const _siteCosmeticKey = 'adblock_site_cosmetic_rules_v2';
  static const _globalCosmeticExceptionsKey =
      'adblock_global_cosmetic_exceptions_v2';
  static const _siteCosmeticExceptionsKey =
      'adblock_site_cosmetic_exceptions_v2';
  static const _scriptletsKey = 'adblock_scriptlet_rules';
  static const _siteScriptletsKey = 'adblock_site_scriptlet_rules_v1';
  static const _scriptletExceptionsKey = 'adblock_scriptlet_exceptions_v1';
  static const _globalScriptletExceptionsKey =
      'adblock_global_scriptlet_exceptions_v1';
  static const _elemhideExemptDomainsKey = 'adblock_elemhide_exempt_domains_v1';
  static const _domainScopedBlocksKey = 'adblock_domain_scoped_blocks_v1';
  static const _domainScopedExceptionsKey =
      'adblock_domain_scoped_exceptions_v1';

  bool _initialized = false;
  Set<String> _downloadedDomains = {};
  Set<String> _downloadedTrackingDomains = {};
  final Set<String> _urlPatterns = {};
  final _PathTrie _urlPatternsTrie = _PathTrie();
  final Set<String> _cosmeticRules = {};
  final Map<String, Set<String>> _siteCosmeticRules = {};
  final Map<String, Set<String>> _cosmeticExceptions = {};
  final Set<String> _globalCosmeticExceptions = {};
  final Set<String> _elemhideExemptDomains = {};
  final Set<String> _scriptletRules = {};
  final Map<String, Set<String>> _siteScriptletRules = {};
  final Set<String> _globalScriptletExceptions = {};
  final Map<String, Set<String>> _scriptletExceptions = {};
  final Map<String, Set<String>> _domainScopedBlocks = {};
  final Map<String, Set<String>> _domainScopedExceptions = {};
  final Map<String, RegExp> _compiledWildcardPatterns = {};

  static final RegExp _multiWildcardRegex = RegExp(r'\*+');

  void _rebuildWildcardPatterns([Set<String>? changedPatterns]) {
    if (changedPatterns == null) {
      _compiledWildcardPatterns.clear();
      for (final pattern in _urlPatterns) {
        if (pattern.contains('*')) {
          final compiled = _compileWildcardPattern(pattern);
          if (compiled != null) {
            _compiledWildcardPatterns[pattern] = compiled;
          }
        }
      }
      return;
    }

    for (final pattern in changedPatterns) {
      if (!_urlPatterns.contains(pattern) || !pattern.contains('*')) {
        _compiledWildcardPatterns.remove(pattern);
        continue;
      }
      final compiled = _compileWildcardPattern(pattern);
      if (compiled != null) {
        _compiledWildcardPatterns[pattern] = compiled;
      } else {
        _compiledWildcardPatterns.remove(pattern);
      }
    }
  }

  RegExp? _compileWildcardPattern(String pattern) {
    final collapsed = pattern.trim().replaceAll(_multiWildcardRegex, '*');
    if (collapsed == '/*' ||
        collapsed == '*' ||
        collapsed == '/*.*' ||
        collapsed == '.*' ||
        collapsed.length < 5 ||
        collapsed.length > 200) {
      return null;
    }
    if ('*'.allMatches(collapsed).length > 6) {
      return null;
    }
    try {
      final regexStr = '^${RegExp.escape(collapsed).replaceAll(r'\*', '.*')}\$';
      return RegExp(regexStr, caseSensitive: false);
    } catch (_) {
      return null;
    }
  }

  static const _kCosmeticCacheMax = 50;
  final LinkedHashMap<String, Set<String>> _cosmeticCache =
      LinkedHashMap<String, Set<String>>();

  void _invalidateCosmeticCache() => _cosmeticCache.clear();

  static const String _userAllowlistKey = 'adblock_user_allowlist';
  Set<String> _userAllowListedDomains = {};
  Set<String> _downloadedExceptions = {};

  // Cached unmodifiable views so hot request-interception checks never copy Sets.
  Set<String>? _cachedAllowListedDomains;
  Set<String>? _cachedUserAllowListedDomains;

  void _invalidateAllowListCaches() {
    _cachedAllowListedDomains = null;
    _cachedUserAllowListedDomains = null;
    _invalidateCosmeticCache();
  }

  Completer<bool>? _inFlightUpdate;

  Set<String> get allBlockedDomains => _downloadedDomains;
  Set<String> get allTrackingDomains => _downloadedTrackingDomains;

  /// User-configured Site Shield allowlist (sites where the user disabled ad blocking).
  Set<String> get userAllowListedDomains => _cachedUserAllowListedDomains ??=
      Set.unmodifiable(_userAllowListedDomains);

  /// Combined allowlist (user allowlist + global filter-list `@@||host^` exceptions).
  /// Cached and invalidated only on mutation to avoid O(N) set allocation per request.
  Set<String> get allowListedDomains => _cachedAllowListedDomains ??=
      Set.unmodifiable({..._userAllowListedDomains, ..._downloadedExceptions});

  int get downloadedDomainCount => _downloadedDomains.length;
  int get downloadedTrackingCount => _downloadedTrackingDomains.length;
  Set<String> get cosmeticRules => _cosmeticRules;
  Set<String> get urlPatterns => _urlPatterns;
  Set<String> get scriptletRules => _scriptletRules;
  Map<String, Set<String>> get siteScriptletRules =>
      Map.unmodifiable(_siteScriptletRules);

  /// Extracts a normalized lowercase hostname and path from a URL or bare host.
  static (String host, String path) normalizeHostAndPath(String input) {
    if (input.isEmpty) return ('', '');
    var s = input.trim();
    if (s.isEmpty) return ('', '');
    var path = '';

    if (s.contains('://')) {
      try {
        final uri = Uri.parse(s);
        var host = uri.host.toLowerCase();
        if (host.endsWith('.')) host = host.substring(0, host.length - 1);
        return (host, uri.path);
      } catch (e, st) {
        LoggingService.logger('AdblockFilterUpdater')
            .warning('Operation failed', e, st);
        return ('', '');
      }
    }
    if (s.startsWith('//')) {
      try {
        final uri = Uri.parse('https:$s');
        var host = uri.host.toLowerCase();
        if (host.endsWith('.')) host = host.substring(0, host.length - 1);
        return (host, uri.path);
      } catch (_) {
        return ('', '');
      }
    }

    final slashIdx = s.indexOf('/');
    if (slashIdx != -1) {
      path = s.substring(slashIdx);
      s = s.substring(0, slashIdx);
    }
    final qIdx = s.indexOf('?');
    if (qIdx != -1) {
      s = s.substring(0, qIdx);
    }

    if (s.startsWith('[')) {
      final closeBracket = s.indexOf(']');
      if (closeBracket != -1) {
        s = s.substring(0, closeBracket + 1);
      }
    } else {
      final colonIdx = s.indexOf(':');
      if (colonIdx != -1) {
        s = s.substring(0, colonIdx);
      }
    }

    var host = s.trim().toLowerCase();
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    return (host, path);
  }

  static bool _matchesHostOrParent(String host, Set<String> domainSet) {
    if (host.isEmpty || domainSet.isEmpty) return false;
    if (domainSet.contains(host)) return true;
    final parts = host.split('.');
    for (var i = 1; i < parts.length - 1; i++) {
      final parent = parts.sublist(i).join('.');
      if (domainSet.contains(parent)) return true;
    }
    return false;
  }

  /// Returns `true` ONLY when the user explicitly disabled Site Shield for
  /// [domainOrUrl] (or one of its parent domains). Does NOT conflate with
  /// filter-list `@@` resource exceptions.
  bool isUserAllowListed(String domainOrUrl) {
    if (domainOrUrl.isEmpty || _userAllowListedDomains.isEmpty) return false;
    final (host, _) = normalizeHostAndPath(domainOrUrl);
    return _matchesHostOrParent(host, _userAllowListedDomains);
  }

  /// Returns `true` if [requestHost] is exempted by filter-list `@@` rules
  /// globally or scoped to [pageHost] via `$domain=`.
  bool isResourceExcepted(String requestHost, {String? pageHost}) {
    final (host, _) = normalizeHostAndPath(requestHost);
    if (host.isEmpty) return false;
    if (_matchesHostOrParent(host, _downloadedExceptions)) return true;
    if (pageHost != null && pageHost.isNotEmpty) {
      final (normPage, _) = normalizeHostAndPath(pageHost);
      if (normPage.isNotEmpty && _domainScopedExceptions.isNotEmpty) {
        final direct = _domainScopedExceptions[normPage];
        if (direct != null && _matchesHostOrParent(host, direct)) return true;
        final pageParts = normPage.split('.');
        for (var i = 1; i < pageParts.length - 1; i++) {
          final parentPage = pageParts.sublist(i).join('.');
          final scoped = _domainScopedExceptions[parentPage];
          if (scoped != null && _matchesHostOrParent(host, scoped)) return true;
        }
      }
    }
    return false;
  }

  /// Returns `true` if [requestHost] is blocked specifically on [pageHost]
  /// via `$domain=` network rules.
  bool isDomainScopedBlocked(String requestHost, {String? pageHost}) {
    if (pageHost == null || pageHost.isEmpty || _domainScopedBlocks.isEmpty) {
      return false;
    }
    final (host, _) = normalizeHostAndPath(requestHost);
    final (normPage, _) = normalizeHostAndPath(pageHost);
    if (host.isEmpty || normPage.isEmpty) return false;

    final direct = _domainScopedBlocks[normPage];
    if (direct != null && _matchesHostOrParent(host, direct)) return true;

    final pageParts = normPage.split('.');
    for (var i = 1; i < pageParts.length - 1; i++) {
      final parentPage = pageParts.sublist(i).join('.');
      final scoped = _domainScopedBlocks[parentPage];
      if (scoped != null && _matchesHostOrParent(host, scoped)) return true;
    }
    return false;
  }

  Future<void> persistUserAllowList() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _userAllowlistKey,
      _userAllowListedDomains.toList(),
    );
  }

  void addAllowListDomain(String domain) {
    final (normalized, _) = normalizeHostAndPath(domain);
    if (normalized.isEmpty) return;
    if (_userAllowListedDomains.add(normalized)) {
      _invalidateAllowListCaches();
      unawaited(persistUserAllowList());
    }
  }

  void removeAllowListDomain(String domain) {
    final (normalized, _) = normalizeHostAndPath(domain);
    if (normalized.isEmpty) return;
    final removedNormalized = _userAllowListedDomains.remove(normalized);
    final removedRaw =
        _userAllowListedDomains.remove(domain.trim().toLowerCase());
    if (removedNormalized || removedRaw) {
      _invalidateAllowListCaches();
      unawaited(persistUserAllowList());
    }
  }

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    // Re-read preferences when previously cleared or on first init.
    if (_initialized &&
        (_downloadedDomains.isNotEmpty ||
            _userAllowListedDomains.isNotEmpty ||
            _cosmeticRules.isNotEmpty ||
            _urlPatterns.isNotEmpty)) {
      return;
    }
    _initialized = true;

    final cachedAds = prefs.getStringList('${_domainsKey}_ads') ?? [];
    final cachedTracking = prefs.getStringList('${_domainsKey}_tracking') ?? [];
    final cachedExcepted = prefs.getStringList('${_domainsKey}_excepted') ?? [];
    final userAllowlist = prefs.getStringList(_userAllowlistKey) ?? [];
    final cachedPatterns = prefs.getStringList(_patternsKey) ?? [];
    final cachedCosmetics = prefs.getStringList(_cosmeticKey) ?? [];
    final cachedScriptlets = prefs.getStringList(_scriptletsKey) ?? [];

    _downloadedDomains = cachedAds.toSet();
    _downloadedTrackingDomains = cachedTracking.toSet();
    _downloadedExceptions = cachedExcepted.toSet();
    _userAllowListedDomains = userAllowlist
        .map((d) => normalizeHostAndPath(d).$1)
        .where((d) => d.isNotEmpty)
        .toSet();
    _invalidateAllowListCaches();

    _urlPatterns
      ..clear()
      ..addAll(cachedPatterns);
    _urlPatternsTrie.clear();
    for (final pattern in cachedPatterns) {
      if (!pattern.contains('*')) {
        _urlPatternsTrie.insert(pattern.toLowerCase());
      }
    }
    _rebuildWildcardPatterns(cachedPatterns.toSet());

    _cosmeticRules
      ..clear()
      ..addAll(cachedCosmetics.where(FilterLineParser.isValidCssSelector));
    _scriptletRules
      ..clear()
      ..addAll(cachedScriptlets);

    final globalCosmeticExceptions =
        prefs.getStringList(_globalCosmeticExceptionsKey) ?? [];
    _globalCosmeticExceptions
      ..clear()
      ..addAll(globalCosmeticExceptions);

    _siteCosmeticRules.clear();
    final siteCosmeticsStr = prefs.getString(_siteCosmeticKey);
    if (siteCosmeticsStr != null) {
      try {
        final decoded = jsonDecode(siteCosmeticsStr) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          final rules = (entry.value as List)
              .cast<String>()
              .where(FilterLineParser.isValidCssSelector);
          _siteCosmeticRules[entry.key] = rules.toSet();
        }
      } catch (e) {
        _log.warning('Failed to load site cosmetic rules', e);
      }
    }

    _cosmeticExceptions.clear();
    final siteCosmeticExceptionsStr =
        prefs.getString(_siteCosmeticExceptionsKey);
    if (siteCosmeticExceptionsStr != null) {
      try {
        final decoded =
            jsonDecode(siteCosmeticExceptionsStr) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          final rules = (entry.value as List).cast<String>();
          _cosmeticExceptions[entry.key] = rules.toSet();
        }
      } catch (e) {
        _log.warning('Failed to load site cosmetic exceptions', e);
      }
    }

    _siteScriptletRules.clear();
    final siteScriptletsStr = prefs.getString(_siteScriptletsKey);
    if (siteScriptletsStr != null) {
      try {
        final decoded = jsonDecode(siteScriptletsStr) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          final rules = (entry.value as List).cast<String>();
          _siteScriptletRules[entry.key] = rules.toSet();
        }
      } catch (e) {
        _log.warning('Failed to load site scriptlet rules', e);
      }
    }

    _scriptletExceptions.clear();
    final scriptletExcStr = prefs.getString(_scriptletExceptionsKey);
    if (scriptletExcStr != null) {
      try {
        final decoded = jsonDecode(scriptletExcStr) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          final rules = (entry.value as List).cast<String>();
          _scriptletExceptions[entry.key] = rules.toSet();
        }
      } catch (e) {
        _log.warning('Failed to load scriptlet exceptions', e);
      }
    }

    _globalScriptletExceptions
      ..clear()
      ..addAll(prefs.getStringList(_globalScriptletExceptionsKey) ?? []);
    _elemhideExemptDomains
      ..clear()
      ..addAll(prefs.getStringList(_elemhideExemptDomainsKey) ?? []);

    _domainScopedBlocks.clear();
    final domainBlocksStr = prefs.getString(_domainScopedBlocksKey);
    if (domainBlocksStr != null) {
      try {
        final decoded = jsonDecode(domainBlocksStr) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          _domainScopedBlocks[entry.key] =
              (entry.value as List).cast<String>().toSet();
        }
      } catch (e) {
        _log.warning('Failed to load domain-scoped blocks', e);
      }
    }

    _domainScopedExceptions.clear();
    final domainExcStr = prefs.getString(_domainScopedExceptionsKey);
    if (domainExcStr != null) {
      try {
        final decoded = jsonDecode(domainExcStr) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          _domainScopedExceptions[entry.key] =
              (entry.value as List).cast<String>().toSet();
        }
      } catch (e) {
        _log.warning('Failed to load domain-scoped exceptions', e);
      }
    }
  }

  Future<bool> isStale() async {
    if (_downloadedDomains.isEmpty) return true;
    final prefs = await SharedPreferences.getInstance();
    final lastUpdate = prefs.getInt(_lastUpdateKey) ?? 0;
    if (lastUpdate == 0) return true;
    final daysSince = (DateTime.now().millisecondsSinceEpoch - lastUpdate) ~/
        (1000 * 60 * 60 * 24);
    return daysSince >= _updateIntervalDays;
  }

  Timer? _autoUpdateTimer;

  void startAutoUpdateScheduler({VoidCallback? onUpdated}) {
    _autoUpdateTimer?.cancel();
    _autoUpdateTimer = Timer.periodic(const Duration(hours: 24), (_) {
      updateIfNeeded().then((updated) {
        if (updated) onUpdated?.call();
      }).catchError((Object e) {
        _log.warning('Failed to update if needed', e);
      });
    });
    unawaited(updateIfNeeded().then((updated) {
      if (updated) onUpdated?.call();
    }).catchError((Object e) {
      _log.warning('Failed to update if needed', e);
    }));
  }

  void stopAutoUpdateScheduler() {
    _autoUpdateTimer?.cancel();
    _autoUpdateTimer = null;
  }

  Future<bool> updateIfNeeded({bool force = false}) =>
      _updateIfNeededInternal(force: force, hasRetried: false);

  Future<bool> _updateIfNeededInternal({
    required bool force,
    required bool hasRetried,
  }) async {
    if (_inFlightUpdate != null) {
      final result = await _inFlightUpdate!.future;
      if (result || !force || hasRetried) return result;
      return _updateIfNeededInternal(force: true, hasRetried: true);
    }
    final completer = Completer<bool>();
    _inFlightUpdate = completer;

    try {
      final res = await _lock.synchronized(() async {
        final prefs = await SharedPreferences.getInstance();
        final enabled = prefs.getBool(_enabledKey) ?? true;
        if (!enabled && !force) return false;

        if (!force) {
          final stale = await isStale();
          if (!stale && _downloadedDomains.isNotEmpty) return false;
        }

        try {
          await _downloadAndParse();
          await prefs.setInt(
            _lastUpdateKey,
            DateTime.now().millisecondsSinceEpoch,
          );
          return true;
        } catch (e) {
          _log.warning('Ad-block filter update failed', e);
          return false;
        }
      });
      completer.complete(res);
      return res;
    } catch (e) {
      completer.completeError(e);
      rethrow;
    } finally {
      _inFlightUpdate = null;
    }
  }

  static const _kDownloadHeaders = {
    'User-Agent': 'Mozilla/5.0 (compatible; XDM/3.0; AdBlockUpdater)',
    'Accept': 'text/plain, text/html;q=0.9, */*;q=0.8',
    'Accept-Encoding': 'gzip, deflate',
    'Connection': 'keep-alive',
  };

  /// Downloads [url] atomically via a `.tmp` file using an SSRF-pinned [HttpClient].
  /// Validates every redirect hop (up to 5) with [SsrfGuard] and enforces
  /// HTTPS-only, public-IP-only, timeouts, and [maxBytes] size ceiling.
  Future<bool> _httpDownload(
    String url,
    String destPath, {
    int maxBytes = _maxDownloadBytes,
    int minBytes = 1024,
  }) async {
    final tmpFile = File('$destPath.tmp');
    HttpClient? activeClient;
    try {
      var currentUri = Uri.parse(url);
      HttpClientResponse? response;

      for (var hop = 0; hop <= 5; hop++) {
        SsrfGuard.validate(currentUri, httpsOnly: true, allowPrivate: false);
        activeClient?.close(force: true);
        activeClient = SsrfGuard.createPinnedHttpClient(
          httpsOnly: true,
          allowPrivate: false,
        );
        activeClient.connectionTimeout = const Duration(seconds: 20);
        activeClient.idleTimeout = const Duration(seconds: 15);

        final request = await activeClient
            .getUrl(currentUri)
            .timeout(const Duration(seconds: 20));
        request.followRedirects = false;
        _kDownloadHeaders.forEach(request.headers.set);
        final res =
            await request.close().timeout(const Duration(seconds: 45));

        if (res.statusCode == 301 ||
            res.statusCode == 302 ||
            res.statusCode == 303 ||
            res.statusCode == 307 ||
            res.statusCode == 308) {
          final loc = res.headers.value(HttpHeaders.locationHeader);
          await res.drain<void>().timeout(
                const Duration(seconds: 5),
                onTimeout: () {},
              );
          if (loc == null || loc.trim().isEmpty || hop == 5) {
            _log.warning('_httpDownload: invalid or excessive redirect for $url');
            return false;
          }
          currentUri = currentUri.resolve(loc.trim());
          continue;
        }
        response = res;
        break;
      }

      if (response == null) return false;
      if (response.statusCode < 200 || response.statusCode >= 300) {
        _log.warning(
          '_httpDownload: server returned ${response.statusCode} for $url',
        );
        await response.drain<void>().timeout(
              const Duration(seconds: 5),
              onTimeout: () {},
            );
        return false;
      }

      if (await tmpFile.exists()) {
        await tmpFile.delete();
      }
      final sink = tmpFile.openWrite();
      var totalBytes = 0;
      try {
        await for (final chunk
            in response.timeout(const Duration(seconds: 60))) {
          totalBytes += chunk.length;
          if (totalBytes > maxBytes) {
            throw StateError(
              'Filter download exceeded max size ($maxBytes bytes) for $url',
            );
          }
          sink.add(chunk);
        }
        await sink.flush();
        await sink.close();
      } catch (_) {
        try {
          await sink.close();
        } catch (_) {}
        rethrow;
      }

      final size = await tmpFile.length();
      if (size < minBytes) {
        _log.warning(
            '_httpDownload: response too small ($size bytes) for $url');
        if (await tmpFile.exists()) await tmpFile.delete();
        return false;
      }

      final targetFile = File(destPath);
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await tmpFile.rename(destPath);
      return true;
    } catch (e) {
      _log.warning('_httpDownload error for $url', e);
      try {
        if (await tmpFile.exists()) await tmpFile.delete();
      } catch (_) {}
      return false;
    } finally {
      activeClient?.close(force: true);
    }
  }

  Future<void> _downloadAndParse() async {
    final prefs = await SharedPreferences.getInstance();
    final tempDir = await getTemporaryDirectory();

    // Parse into staging collections so live rules remain 100% active during
    // network downloads and can never be wiped if all sources fail.
    final staging = _StagingRules();
    final changedPatterns = <String>{};
    var succeededSources = 0;
    var allSourcesSucceeded = true;

    final chunks = <List<_FilterSource>>[];
    for (var i = 0; i < _sources.length; i += 3) {
      chunks.add(_sources.sublist(
          i, (i + 3 > _sources.length) ? _sources.length : i + 3));
    }

    for (final chunk in chunks) {
      await Future.wait(chunk.map((source) async {
        final tempPath = p.join(tempDir.path, '${source.name}.txt');
        final file = File(tempPath);
        try {
          var ok = await _httpDownload(source.url, tempPath);
          if (!ok && source.fallbackUrl != null) {
            _log.fine('Retrying ${source.name} with fallback URL');
            ok = await _httpDownload(source.fallbackUrl!, tempPath);
          }
          if (!ok) {
            _log.warning(
                'Failed to download source ${source.name} (all URLs failed)');
            allSourcesSucceeded = false;
            return;
          }

          // Integrity check 1: reject empty files
          final fileSize = await file.length();
          if (fileSize == 0) {
            _log.warning('Filter ${source.name}: rejected empty file');
            allSourcesSucceeded = false;
            return;
          }

          // Integrity check 2: reject binary content (null bytes)
          final sample = await file.openRead(0, 1024).expand((b) => b).toList();
          if (sample.contains(0x00)) {
            _log.warning('Filter ${source.name}: rejected binary content');
            allSourcesSucceeded = false;
            return;
          }

          // Integrity check 3: reject suspicious size regressions
          final sizeKey = 'adblock_last_size_${source.name}';
          final lastSize = prefs.getInt(sizeKey) ?? 0;
          if (lastSize > 0 &&
              fileSize < (lastSize * source.regressionThreshold).round()) {
            _log.warning(
              'Filter ${source.name}: rejected suspiciously small file '
              '($fileSize bytes vs last good $lastSize bytes)',
            );
            allSourcesSucceeded = false;
            return;
          }

          final lines = await file.readAsLines();
          if (!_isValidFilterSyntax(lines)) {
            _log.warning(
                'Filter ${source.name}: rejected due to invalid syntax (looks like HTML/JSON or corrupted)');
            allSourcesSucceeded = false;
            return;
          }

          final parsed = await compute(
            _parseFilterLinesIsolate,
            (lines: lines, type: source.type),
          );
          final totalParsedRules = parsed.blocked.length +
              parsed.excepted.length +
              parsed.cosmeticRules.length +
              parsed.siteCosmeticRules.length +
              parsed.scriptletRules.length +
              parsed.siteScriptletRules.length +
              parsed.urlPatterns.length +
              parsed.domainScopedBlocks.length +
              parsed.domainScopedExceptions.length +
              parsed.elemhideExemptDomains.length +
              parsed.cosmeticExceptions.length +
              parsed.scriptletExceptions.length;
          if (totalParsedRules == 0) {
            _log.warning(
                'Filter ${source.name}: rejected because 0 valid rules were parsed');
            allSourcesSucceeded = false;
            return;
          }

          _mergeParsedIntoStaging(parsed, staging, changedPatterns);
          succeededSources++;

          await prefs.setInt(sizeKey, fileSize);
          await prefs.setStringList(
            'adblock_domains_blocked_${source.name}',
            parsed.blocked.toList(),
          );
          await prefs.setStringList(
            'adblock_domains_excepted_${source.name}',
            parsed.excepted.toList(),
          );
        } catch (e) {
          allSourcesSucceeded = false;
          _log.warning('Failed to download or parse source ${source.name}', e);
        } finally {
          try {
            if (await file.exists()) await file.delete();
          } catch (_) {}
        }
      }));
    }

    if (succeededSources == 0) {
      throw StateError(
          'All ad-block filter sources failed to download or validate');
    }

    // Re-combine all cached source domain sets
    final combinedAds = <String>{};
    final combinedTracking = <String>{};
    final combinedAdsExceptions = <String>{};
    final combinedTrackingExceptions = <String>{};

    for (final source in _sources) {
      final blocked =
          prefs.getStringList('adblock_domains_blocked_${source.name}') ?? [];
      final excepted =
          prefs.getStringList('adblock_domains_excepted_${source.name}') ?? [];

      if (source.type == FilterType.ads) {
        combinedAds.addAll(blocked);
        combinedAdsExceptions.addAll(excepted);
      } else {
        combinedTracking.addAll(blocked);
        combinedTrackingExceptions.addAll(excepted);
      }
    }

    // Also merge enabled user custom filter list subscriptions.
    final customSubs = await loadCustomSubscriptions();
    for (final sub in customSubs) {
      if (!sub.enabled) continue;
      final blocked =
          prefs.getStringList('adblock_domains_blocked_custom_${sub.id}') ?? [];
      final excepted =
          prefs.getStringList('adblock_domains_excepted_custom_${sub.id}') ??
              [];
      combinedAds.addAll(blocked);
      combinedAdsExceptions.addAll(excepted);
    }

    _downloadedDomains = combinedAds
        .difference(combinedAdsExceptions)
        .difference(staging.badfiltered);
    _downloadedTrackingDomains = combinedTracking
        .difference(combinedTrackingExceptions)
        .difference(staging.badfiltered);
    _downloadedExceptions =
        combinedAdsExceptions.union(combinedTrackingExceptions);
    _invalidateAllowListCaches();

    await prefs.setStringList(
      '${_domainsKey}_ads',
      _downloadedDomains.take(_maxDomains).toList(),
    );
    await prefs.setStringList(
      '${_domainsKey}_tracking',
      _downloadedTrackingDomains.take(_maxDomains).toList(),
    );
    await prefs.setStringList(
      '${_domainsKey}_excepted',
      _downloadedExceptions.take(_maxDomains).toList(),
    );

    final hasExistingCosmeticsOrPatterns = _urlPatterns.isNotEmpty ||
        _cosmeticRules.isNotEmpty ||
        _scriptletRules.isNotEmpty;

    if (allSourcesSucceeded || !hasExistingCosmeticsOrPatterns) {
      final previousWildcards =
          _urlPatterns.where((pat) => pat.contains('*')).toSet();

      _urlPatterns
        ..clear()
        ..addAll(staging.urlPatterns);
      _urlPatternsTrie.clear();
      for (final exact in staging.exactPathPatterns) {
        _urlPatternsTrie.insert(exact.toLowerCase());
      }
      _cosmeticRules
        ..clear()
        ..addAll(staging.cosmeticRules);
      _siteCosmeticRules
        ..clear()
        ..addAll(staging.siteCosmeticRules);
      _cosmeticExceptions
        ..clear()
        ..addAll(staging.cosmeticExceptions);
      _globalCosmeticExceptions
        ..clear()
        ..addAll(staging.globalCosmeticExceptions);
      _elemhideExemptDomains
        ..clear()
        ..addAll(staging.elemhideExemptDomains);
      _scriptletRules
        ..clear()
        ..addAll(staging.scriptletRules);
      _siteScriptletRules
        ..clear()
        ..addAll(staging.siteScriptletRules);
      _globalScriptletExceptions
        ..clear()
        ..addAll(staging.globalScriptletExceptions);
      _scriptletExceptions
        ..clear()
        ..addAll(staging.scriptletExceptions);
      _domainScopedBlocks
        ..clear()
        ..addAll(staging.domainScopedBlocks);
      _domainScopedExceptions
        ..clear()
        ..addAll(staging.domainScopedExceptions);

      _invalidateCosmeticCache();
      _rebuildWildcardPatterns({...previousWildcards, ...changedPatterns});

      await prefs.setStringList(
        _patternsKey,
        _urlPatterns.take(5000).toList(),
      );
      await prefs.setStringList(
        _cosmeticKey,
        _cosmeticRules.take(5000).toList(),
      );
      await prefs.setString(
        _siteCosmeticKey,
        jsonEncode(_siteCosmeticRules.map((k, v) => MapEntry(k, v.toList()))),
      );
      await prefs.setStringList(
        _globalCosmeticExceptionsKey,
        _globalCosmeticExceptions.toList(),
      );
      await prefs.setString(
        _siteCosmeticExceptionsKey,
        jsonEncode(_cosmeticExceptions.map((k, v) => MapEntry(k, v.toList()))),
      );
      await prefs.setStringList(
        _scriptletsKey,
        _scriptletRules.take(1000).toList(),
      );
      await prefs.setString(
        _siteScriptletsKey,
        jsonEncode(
          Map.fromEntries(
            _siteScriptletRules.entries
                .take(2000)
                .map((e) => MapEntry(e.key, e.value.toList())),
          ),
        ),
      );
      await prefs.setString(
        _scriptletExceptionsKey,
        jsonEncode(
          _scriptletExceptions.map((k, v) => MapEntry(k, v.toList())),
        ),
      );
      await prefs.setStringList(
        _globalScriptletExceptionsKey,
        _globalScriptletExceptions.toList(),
      );
      await prefs.setStringList(
        _elemhideExemptDomainsKey,
        _elemhideExemptDomains.toList(),
      );
      await prefs.setString(
        _domainScopedBlocksKey,
        jsonEncode(
          _domainScopedBlocks.map((k, v) => MapEntry(k, v.toList())),
        ),
      );
      await prefs.setString(
        _domainScopedExceptionsKey,
        jsonEncode(
          _domainScopedExceptions.map((k, v) => MapEntry(k, v.toList())),
        ),
      );
    } else {
      _log.warning(
        'Partial filter source download ($succeededSources/${_sources.length}); '
        'keeping existing full cosmetic/scriptlet state while updating domain sets.',
      );
    }
  }

  void _mergeParsedIntoStaging(
    FilterParseResult parsed,
    _StagingRules staging,
    Set<String> changedPatterns,
  ) {
    staging.badfiltered.addAll(parsed.badfiltered);
    staging.scriptletRules.addAll(parsed.scriptletRules);
    staging.globalScriptletExceptions.addAll(parsed.globalScriptletExceptions);
    staging.scriptletRules.removeAll(staging.globalScriptletExceptions);

    staging.cosmeticRules.addAll(parsed.cosmeticRules);
    staging.globalCosmeticExceptions.addAll(parsed.globalCosmeticExceptions);
    staging.cosmeticRules.removeAll(staging.globalCosmeticExceptions);
    staging.elemhideExemptDomains.addAll(parsed.elemhideExemptDomains);

    for (final entry in parsed.siteCosmeticRules.entries) {
      staging.siteCosmeticRules
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }
    for (final entry in parsed.cosmeticExceptions.entries) {
      staging.cosmeticExceptions
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }
    for (final entry in parsed.siteScriptletRules.entries) {
      staging.siteScriptletRules
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }
    for (final entry in parsed.scriptletExceptions.entries) {
      staging.scriptletExceptions
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }
    for (final entry in parsed.domainScopedBlocks.entries) {
      staging.domainScopedBlocks
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }
    for (final entry in parsed.domainScopedExceptions.entries) {
      staging.domainScopedExceptions
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }

    staging.urlPatterns.addAll(parsed.urlPatterns);
    staging.exactPathPatterns.addAll(parsed.exactPathPatterns);
    changedPatterns
        .addAll(parsed.urlPatterns.where((pat) => pat.contains('*')));
  }

  Future<({Set<String> blocked, Set<String> excepted})> _parseFilterLines(
      List<String> lines, FilterType type, Set<String> changedPatterns) async {
    final parsed = FilterLineParser.parse(lines, type);

    if (type == FilterType.ads) {
      _downloadedDomains
        ..addAll(parsed.blocked)
        ..removeAll(parsed.excepted)
        ..removeAll(parsed.badfiltered);
    } else {
      _downloadedTrackingDomains
        ..addAll(parsed.blocked)
        ..removeAll(parsed.excepted)
        ..removeAll(parsed.badfiltered);
    }
    _downloadedExceptions.addAll(parsed.excepted);

    _scriptletRules.addAll(parsed.scriptletRules);
    _globalScriptletExceptions.addAll(parsed.globalScriptletExceptions);
    _scriptletRules.removeAll(_globalScriptletExceptions);

    _cosmeticRules.addAll(parsed.cosmeticRules);
    _globalCosmeticExceptions.addAll(parsed.globalCosmeticExceptions);
    _cosmeticRules.removeAll(_globalCosmeticExceptions);
    _elemhideExemptDomains.addAll(parsed.elemhideExemptDomains);

    for (final entry in parsed.siteCosmeticRules.entries) {
      _siteCosmeticRules
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }
    for (final entry in parsed.cosmeticExceptions.entries) {
      _cosmeticExceptions
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }
    for (final entry in parsed.siteScriptletRules.entries) {
      _siteScriptletRules
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }
    for (final entry in parsed.scriptletExceptions.entries) {
      _scriptletExceptions
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }
    for (final entry in parsed.domainScopedBlocks.entries) {
      _domainScopedBlocks
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }
    for (final entry in parsed.domainScopedExceptions.entries) {
      _domainScopedExceptions
          .putIfAbsent(entry.key, () => <String>{})
          .addAll(entry.value);
    }

    _urlPatterns.addAll(parsed.urlPatterns);
    for (final exact in parsed.exactPathPatterns) {
      _urlPatternsTrie.insert(exact.toLowerCase());
    }
    final wildcards =
        parsed.urlPatterns.where((pat) => pat.contains('*')).toSet();
    changedPatterns.addAll(wildcards);
    if (wildcards.isNotEmpty) {
      _rebuildWildcardPatterns(wildcards);
    }
    _invalidateAllowListCaches();

    return (blocked: parsed.blocked, excepted: parsed.excepted);
  }

  @visibleForTesting
  Future<({Set<String> blocked, Set<String> excepted})> parseFilterFile(
          File file, FilterType type) async =>
      _parseFilterLines(await file.readAsLines(), type, <String>{});

  /// Matches URL path patterns (wildcard regexes + substring trie) while never
  /// matching legitimate download or web-asset routes.
  bool matchesUrlPath(String path) {
    if (path.isEmpty || path.length < 5) return false;
    final lowerPath = path.toLowerCase();
    if (lowerPath.contains('/download') ||
        lowerPath.contains('/downloads') ||
        lowerPath.contains('/dl/') ||
        lowerPath.contains('/getfile') ||
        lowerPath.contains('/files/') ||
        lowerPath.contains('/assets/') ||
        lowerPath.contains('/static/') ||
        lowerPath.contains('/dist/') ||
        lowerPath.contains('/vendor/') ||
        lowerPath.contains('/chunks/') ||
        lowerPath.contains('/node_modules/') ||
        lowerPath.contains('/wp-content/') ||
        lowerPath.contains('/wp-includes/') ||
        lowerPath.contains('/cdn-cgi/')) {
      return false;
    }
    for (final regex in _compiledWildcardPatterns.values) {
      if (regex.hasMatch(path)) {
        return true;
      }
    }
    return _urlPatternsTrie.searchSubstrings(lowerPath);
  }

  bool shouldBlock(String hostnameOrUrl, {String? pageUrl}) {
    if (hostnameOrUrl.isEmpty) return false;

    if (pageUrl != null && pageUrl.isNotEmpty && isUserAllowListed(pageUrl)) {
      return false;
    }

    final (lower, path) = normalizeHostAndPath(hostnameOrUrl);
    if (lower.isEmpty) return false;

    // Check allowlist and scoped exceptions FIRST so whitelisted hosts are
    // never blocked by URL-path patterns or parent-domain blocks.
    if (_matchesHostOrParent(lower, allowListedDomains)) {
      return false;
    }
    if (pageUrl != null &&
        pageUrl.isNotEmpty &&
        isResourceExcepted(lower, pageHost: pageUrl)) {
      return false;
    }

    if (_downloadedDomains.contains(lower) ||
        _downloadedTrackingDomains.contains(lower)) {
      return true;
    }

    final parts = lower.split('.');
    for (var i = 1; i < parts.length - 1; i++) {
      final parent = parts.sublist(i).join('.');
      if (_downloadedDomains.contains(parent) ||
          _downloadedTrackingDomains.contains(parent)) {
        return true;
      }
    }

    if (pageUrl != null &&
        pageUrl.isNotEmpty &&
        isDomainScopedBlocked(lower, pageHost: pageUrl)) {
      return true;
    }

    return matchesUrlPath(path);
  }

  Set<String> cosmeticRulesForHost(String host) {
    final (cacheKey, _) = normalizeHostAndPath(host);

    if (cacheKey.isNotEmpty &&
        (isUserAllowListed(cacheKey) ||
            _matchesHostOrParent(cacheKey, _elemhideExemptDomains))) {
      return const <String>{};
    }

    final cached = _cosmeticCache[cacheKey];
    if (cached != null) {
      _cosmeticCache.remove(cacheKey);
      _cosmeticCache[cacheKey] = cached;
      return cached;
    }

    final rules = <String>{}..addAll(_cosmeticRules);
    rules.removeAll(_globalCosmeticExceptions);
    if (cacheKey.isNotEmpty) {
      if (_siteCosmeticRules.containsKey(cacheKey)) {
        rules.addAll(_siteCosmeticRules[cacheKey]!);
      }
      final parts = cacheKey.split('.');
      for (var i = 1; i < parts.length - 1; i++) {
        final parent = parts.sublist(i).join('.');
        if (_siteCosmeticRules.containsKey(parent)) {
          rules.addAll(_siteCosmeticRules[parent]!);
        }
      }

      if (_cosmeticExceptions.containsKey(cacheKey)) {
        rules.removeAll(_cosmeticExceptions[cacheKey]!);
      }
      for (var i = 1; i < parts.length - 1; i++) {
        final parent = parts.sublist(i).join('.');
        if (_cosmeticExceptions.containsKey(parent)) {
          rules.removeAll(_cosmeticExceptions[parent]!);
        }
      }
    }

    if (_cosmeticCache.length >= _kCosmeticCacheMax) {
      _cosmeticCache.remove(_cosmeticCache.keys.first);
    }
    _cosmeticCache[cacheKey] = rules;
    return rules;
  }

  /// Resolves active scriptlet rules (global + host-scoped minus exceptions)
  /// for [hostOrUrl]. Returns empty when the user disabled Site Shield on [hostOrUrl].
  Set<String> scriptletRulesForHost(String hostOrUrl) {
    final (host, _) = normalizeHostAndPath(hostOrUrl);
    if (host.isNotEmpty && isUserAllowListed(host)) {
      return const <String>{};
    }

    final rules = <String>{}
      ..addAll(_scriptletRules)
      ..removeAll(_globalScriptletExceptions);

    if (host.isNotEmpty) {
      final directSite = _siteScriptletRules[host];
      if (directSite != null) rules.addAll(directSite);

      final parts = host.split('.');
      for (var i = 1; i < parts.length - 1; i++) {
        final parent = parts.sublist(i).join('.');
        final parentRules = _siteScriptletRules[parent];
        if (parentRules != null) rules.addAll(parentRules);
      }

      final directExc = _scriptletExceptions[host];
      if (directExc != null) {
        if (directExc.contains('*')) return const <String>{};
        rules.removeAll(directExc);
      }
      for (var i = 1; i < parts.length - 1; i++) {
        final parent = parts.sublist(i).join('.');
        final parentExc = _scriptletExceptions[parent];
        if (parentExc != null) {
          if (parentExc.contains('*')) return const <String>{};
          rules.removeAll(parentExc);
        }
      }
    }

    return rules;
  }

  Future<DateTime?> getLastUpdateTime() async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(_lastUpdateKey);
    if (ms == null || ms == 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<int> getDaysUntilNextUpdate() async {
    final lastUpdate = await getLastUpdateTime();
    if (lastUpdate == null) return 0;
    final elapsed = DateTime.now().difference(lastUpdate).inDays;
    return (_updateIntervalDays - elapsed).clamp(0, _updateIntervalDays);
  }

  Future<void> setAutoUpdateEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, enabled);
  }

  Future<void> clearDownloadedDomains() async {
    _invalidateAllowListCaches();
    _downloadedDomains.clear();
    _downloadedTrackingDomains.clear();
    _downloadedExceptions.clear();
    _siteCosmeticRules.clear();
    _cosmeticExceptions.clear();
    _globalCosmeticExceptions.clear();
    _elemhideExemptDomains.clear();
    _urlPatterns.clear();
    _urlPatternsTrie.clear();
    _compiledWildcardPatterns.clear();
    _cosmeticRules.clear();
    _scriptletRules.clear();
    _siteScriptletRules.clear();
    _globalScriptletExceptions.clear();
    _scriptletExceptions.clear();
    _domainScopedBlocks.clear();
    _domainScopedExceptions.clear();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('${_domainsKey}_ads');
    await prefs.remove('${_domainsKey}_tracking');
    await prefs.remove('${_domainsKey}_excepted');
    await prefs.remove(_cosmeticKey);
    await prefs.remove(_siteCosmeticKey);
    await prefs.remove(_patternsKey);
    await prefs.remove(_scriptletsKey);
    await prefs.remove(_siteScriptletsKey);
    await prefs.remove(_scriptletExceptionsKey);
    await prefs.remove(_globalScriptletExceptionsKey);
    await prefs.remove(_elemhideExemptDomainsKey);
    await prefs.remove(_domainScopedBlocksKey);
    await prefs.remove(_domainScopedExceptionsKey);
    await prefs.remove(_globalCosmeticExceptionsKey);
    await prefs.remove(_siteCosmeticExceptionsKey);
    for (final source in _sources) {
      await prefs.remove('adblock_domains_blocked_${source.name}');
      await prefs.remove('adblock_domains_excepted_${source.name}');
      await prefs.remove('adblock_last_size_${source.name}');
    }
    await prefs.remove(_lastUpdateKey);
  }

  bool _isValidFilterSyntax(List<String> lines) {
    if (lines.isEmpty) return false;
    var htmlOrJsonErrors = 0;
    for (var i = 0; i < lines.length && i < 100; i++) {
      final line = lines[i].trim().toLowerCase();
      if (line.isEmpty) continue;
      if (line.contains('<!doctype html') ||
          line.contains('<html') ||
          line.contains('<head') ||
          line.contains('<body') ||
          line.startsWith('<?xml') ||
          (i == 0 && line.startsWith('{') && line.contains('"error"'))) {
        htmlOrJsonErrors++;
      }
    }
    return htmlOrJsonErrors == 0;
  }


  // ── Feature 6: Custom Filter List Subscriptions ───────────────────────────

  static const String _customSubscriptionsKey =
      'adblock_custom_subscriptions_v1';
  static const int maxCustomSubscriptions = 20;
  static const int maxCustomFilterBytes = 10 * 1024 * 1024; // 10 MB

  /// Validates a custom subscription URL (HTTPS-only, public host, SSRF-safe).
  static String? validateSubscriptionUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return 'URL cannot be empty';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return 'Invalid URL format';
    }
    if (uri.scheme.toLowerCase() != 'https') {
      return 'Only HTTPS filter list URLs are allowed';
    }
    final hostLower = uri.host.toLowerCase();
    if (hostLower == 'localhost' ||
        hostLower.endsWith('.localhost') ||
        hostLower.endsWith('.local') ||
        hostLower.endsWith('.internal')) {
      return 'Blocked unsafe or private network URL';
    }
    final ip = InternetAddress.tryParse(hostLower);
    if (ip != null) {
      if (ip.isLoopback || ip.isLinkLocal || ip.isMulticast) {
        return 'Blocked unsafe or private network URL';
      }
      final raw = ip.rawAddress;
      if (ip.type == InternetAddressType.IPv4 && raw.length == 4) {
        final a = raw[0];
        final b = raw[1];
        final isPrivate = a == 0 ||
            a == 10 ||
            a == 127 ||
            (a == 169 && b == 254) ||
            (a == 172 && b >= 16 && b <= 31) ||
            (a == 192 && b == 168) ||
            (a == 100 && b >= 64 && b <= 127);
        if (isPrivate) {
          return 'Blocked unsafe or private network URL';
        }
      } else if (ip.type == InternetAddressType.IPv6 && raw.length == 16) {
        final isUniqueLocal = (raw[0] & 0xfe) == 0xfc;
        final isLinkLocalV6 = raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80;
        final isUnspecified = raw.every((byte) => byte == 0);
        if (isUniqueLocal || isLinkLocalV6 || isUnspecified) {
          return 'Blocked unsafe or private network URL';
        }
      }
    }
    try {
      SsrfGuard.validate(uri, httpsOnly: true, allowPrivate: false);
    } catch (e) {
      return 'Blocked unsafe or private network URL';
    }
    return null;
  }

  Future<List<FilterSubscription>> loadCustomSubscriptions() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_customSubscriptionsKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(FilterSubscription.fromJson)
          .where((s) => s.id.isNotEmpty && s.url.isNotEmpty)
          .toList();
    } catch (e) {
      _log.warning('Failed to decode custom filter subscriptions', e);
      return [];
    }
  }

  Future<void> _saveCustomSubscriptions(List<FilterSubscription> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _customSubscriptionsKey,
      jsonEncode(list.map((s) => s.toJson()).toList()),
    );
  }

  Future<({bool ok, String? error, FilterSubscription? subscription})>
      addCustomSubscription({
    required String name,
    required String url,
  }) async {
    final validationErr = validateSubscriptionUrl(url);
    if (validationErr != null) {
      return (ok: false, error: validationErr, subscription: null);
    }
    final cleanUrl = url.trim();
    final cleanName =
        name.trim().isNotEmpty ? name.trim() : (Uri.tryParse(cleanUrl)?.host ?? 'Custom');

    final existing = await loadCustomSubscriptions();
    if (existing.length >= maxCustomSubscriptions) {
      return (
        ok: false,
        error: 'Maximum of $maxCustomSubscriptions custom lists reached',
        subscription: null,
      );
    }
    if (existing.any((s) => s.url.toLowerCase() == cleanUrl.toLowerCase())) {
      return (
        ok: false,
        error: 'This filter list is already subscribed',
        subscription: null,
      );
    }

    final sub = FilterSubscription(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: cleanName,
      url: cleanUrl,
      enabled: true,
    );
    existing.add(sub);
    await _saveCustomSubscriptions(existing);
    return (ok: true, error: null, subscription: sub);
  }

  Future<void> toggleCustomSubscription(String id, bool enabled) async {
    final list = await loadCustomSubscriptions();
    final idx = list.indexWhere((s) => s.id == id);
    if (idx == -1) return;
    list[idx] = list[idx].copyWith(enabled: enabled);
    await _saveCustomSubscriptions(list);
    await _rebuildLiveDomainsWithCustom();
  }

  Future<void> removeCustomSubscription(String id) async {
    final list = await loadCustomSubscriptions();
    list.removeWhere((s) => s.id == id);
    await _saveCustomSubscriptions(list);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('adblock_domains_blocked_custom_$id');
    await prefs.remove('adblock_domains_excepted_custom_$id');
    await _rebuildLiveDomainsWithCustom();
  }

  Future<FilterSubscription> refreshCustomSubscription(String id) async {
    final list = await loadCustomSubscriptions();
    final idx = list.indexWhere((s) => s.id == id);
    if (idx == -1) {
      return const FilterSubscription(
        id: '',
        name: '',
        url: '',
        lastError: 'Subscription not found',
      );
    }
    final sub = list[idx];
    final validationErr = validateSubscriptionUrl(sub.url);
    if (validationErr != null) {
      final failed = sub.copyWith(lastError: validationErr);
      list[idx] = failed;
      await _saveCustomSubscriptions(list);
      return failed;
    }

    final tempDir = await getTemporaryDirectory();
    final destPath = p.join(tempDir.path, 'adblock_custom_${sub.id}.txt');
    final file = File(destPath);
    try {
      final ok = await _httpDownload(
        sub.url,
        destPath,
        maxBytes: maxCustomFilterBytes,
        minBytes: 16,
      );
      if (!ok || !await file.exists()) {
        final failed = sub.copyWith(lastError: 'Download failed');
        list[idx] = failed;
        await _saveCustomSubscriptions(list);
        return failed;
      }

      final lines = await file.readAsLines();
      if (!_isValidFilterSyntax(lines)) {
        final failed = sub.copyWith(lastError: 'Invalid filter list syntax');
        list[idx] = failed;
        await _saveCustomSubscriptions(list);
        return failed;
      }

      final parsed = await compute(
        _parseFilterLinesIsolate,
        (lines: lines, type: FilterType.ads),
      );
      final totalRules = parsed.blocked.length +
          parsed.excepted.length +
          parsed.cosmeticRules.length +
          parsed.siteCosmeticRules.length +
          parsed.scriptletRules.length +
          parsed.siteScriptletRules.length +
          parsed.urlPatterns.length +
          parsed.domainScopedBlocks.length +
          parsed.domainScopedExceptions.length +
          parsed.elemhideExemptDomains.length +
          parsed.cosmeticExceptions.length +
          parsed.scriptletExceptions.length;

      if (totalRules == 0) {
        final failed = sub.copyWith(lastError: 'No valid filter rules found');
        list[idx] = failed;
        await _saveCustomSubscriptions(list);
        return failed;
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        'adblock_domains_blocked_custom_${sub.id}',
        parsed.blocked.toList(),
      );
      await prefs.setStringList(
        'adblock_domains_excepted_custom_${sub.id}',
        parsed.excepted.toList(),
      );

      final updated = sub.copyWith(
        lastUpdatedMs: DateTime.now().millisecondsSinceEpoch,
        ruleCount: totalRules,
        clearError: true,
      );
      list[idx] = updated;
      await _saveCustomSubscriptions(list);
      await _rebuildLiveDomainsWithCustom();
      return updated;
    } catch (e) {
      final failed = sub.copyWith(lastError: e.toString());
      list[idx] = failed;
      await _saveCustomSubscriptions(list);
      return failed;
    } finally {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  Future<void> _rebuildLiveDomainsWithCustom() async {
    final prefs = await SharedPreferences.getInstance();
    final combinedAds = <String>{};
    final combinedAdsExceptions = <String>{};
    for (final source in _sources) {
      if (source.type != FilterType.ads) continue;
      combinedAds.addAll(
          prefs.getStringList('adblock_domains_blocked_${source.name}') ?? []);
      combinedAdsExceptions.addAll(
          prefs.getStringList('adblock_domains_excepted_${source.name}') ?? []);
    }
    final customSubs = await loadCustomSubscriptions();
    for (final sub in customSubs) {
      if (!sub.enabled) continue;
      combinedAds.addAll(
          prefs.getStringList('adblock_domains_blocked_custom_${sub.id}') ??
              []);
      combinedAdsExceptions.addAll(
          prefs.getStringList('adblock_domains_excepted_custom_${sub.id}') ??
              []);
    }
    if (combinedAds.isNotEmpty) {
      _downloadedDomains = combinedAds.difference(combinedAdsExceptions);
      _downloadedExceptions =
          _downloadedExceptions.union(combinedAdsExceptions);
      _invalidateAllowListCaches();
      await prefs.setStringList(
        '${_domainsKey}_ads',
        _downloadedDomains.take(_maxDomains).toList(),
      );
    }
  }
}
