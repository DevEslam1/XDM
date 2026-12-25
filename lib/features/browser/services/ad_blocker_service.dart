import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dmx/core/services/logging_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'adblock_filter_updater.dart';
import 'browser_detector.dart';
import 'custom_adblock_store.dart';
import 'filter_line_parser.dart';

/// Centralised ad-blocking engine for the XDM browser.
class AdBlockerService {
  AdBlockerService._();
  static final AdBlockerService instance = AdBlockerService._();

  static final _log = Logger('AdBlockerService');
  static const _prefKey = 'adBlockerEnabled';

  bool _enabled = true;
  int _contentBlockerGen = 0;
  void bumpGen() {
    _contentBlockerGen++;
  }

  int _lastBuiltGen = -1;

  List<ContentBlocker> _nativeContentBlockers = [];

  final ValueNotifier<int> _blockedCountNotifier = ValueNotifier<int>(0);
  final Set<String> _blockedDomains = {};

  Set<String> _mergedBlockedDomains = {};

  bool get isEnabled => _enabled;
  int get blockedCount => _blockedCountNotifier.value;
  ValueNotifier<int> get blockedCountNotifier => _blockedCountNotifier;
  Set<String> get blockedDomains => Set.unmodifiable(_blockedDomains);

  void resetStats() {
    _blockedDomains.clear();
    _blockedCountNotifier.value = 0;
  }

  void _rebuildMergedBlockedDomains() {
    final merged = <String>{}
      ..addAll(AdBlockFilterUpdater().allBlockedDomains)
      ..addAll(AdBlockFilterUpdater().allTrackingDomains)
      ..addAll(CustomAdBlockStore.instance.hosts)
      ..addAll(_adHostnames);
    _mergedBlockedDomains = merged;
  }

  void refresh() {
    _rebuildMergedBlockedDomains();
    _rebuildContentBlockers();
    _notifyListeners();
  }

  /// Normalizes any domain or URL input into a `(host, path)` tuple.
  static (String host, String path) extractHostAndPath(String input) {
    if (input.isEmpty) return ('', '');
    var s = input.trim();
    if (s.isEmpty) return ('', '');
    var path = '';
    if (s.contains('://')) {
      try {
        final uri = Uri.parse(s);
        var host = uri.host.toLowerCase();
        while (host.endsWith('.')) {
          host = host.substring(0, host.length - 1);
        }
        return (host, uri.path);
      } catch (e, st) {
        LoggingService.logger('AdBlockerService')
            .warning('Operation failed', e, st);
      }
    }
    if (s.startsWith('//')) {
      try {
        final uri = Uri.parse('https:$s');
        var host = uri.host.toLowerCase();
        while (host.endsWith('.')) {
          host = host.substring(0, host.length - 1);
        }
        return (host, uri.path);
      } catch (e, st) {
        LoggingService.logger('AdBlockerService')
            .warning('Operation failed', e, st);
      }
    }
    final slashIdx = s.indexOf('/');
    if (slashIdx != -1) {
      path = s.substring(slashIdx);
      s = s.substring(0, slashIdx);
    }
    if (s.startsWith('[')) {
      final closeIdx = s.indexOf(']');
      if (closeIdx != -1) {
        s = s.substring(0, closeIdx + 1);
      }
    } else {
      final colonIdx = s.indexOf(':');
      if (colonIdx != -1) {
        s = s.substring(0, colonIdx);
      }
    }
    s = s.toLowerCase();
    while (s.endsWith('.')) {
      s = s.substring(0, s.length - 1);
    }
    return (s, path);
  }

  /// Returns `true` ONLY when the user explicitly disabled Site Shield for
  /// [domainOrUrl] (or one of its parent domains).
  bool isUserAllowListed(String domainOrUrl) =>
      AdBlockFilterUpdater().isUserAllowListed(domainOrUrl);

  /// Returns `true` when [domainOrUrl] is in either the user allowlist or
  /// global filter-list `@@||host^` exceptions.
  bool isAllowListed(String domainOrUrl) {
    if (domainOrUrl.isEmpty) return false;
    final (host, _) = extractHostAndPath(domainOrUrl);
    if (host.isEmpty) return false;

    final allowList = AdBlockFilterUpdater().allowListedDomains;
    if (allowList.isEmpty) return false;

    if (allowList.contains(host)) return true;

    final parts = host.split('.');
    for (var i = 1; i < parts.length - 1; i++) {
      final parent = parts.sublist(i).join('.');
      if (allowList.contains(parent)) return true;
    }
    return false;
  }

  /// Returns true if [url] points to a downloadable file, magnet link,
  /// or legitimate download endpoint. Such URLs should never be blocked by
  /// ad-block rules.
  static bool isLikelyDownloadUrl(String url) {
    if (url.isEmpty) return false;
    final lower = url.toLowerCase();
    if (lower.startsWith('magnet:')) return true;
    if (BrowserDetector.isAutoDownloadable(url)) return true;

    final (_, path) = extractHostAndPath(url);
    final lowerPath = path.toLowerCase();

    const downloadExtensions = [
      '.apk',
      '.xapk',
      '.apks',
      '.apkm',
      '.obb',
      '.zip',
      '.rar',
      '.7z',
      '.tar',
      '.gz',
      '.bz2',
      '.xz',
      '.exe',
      '.msi',
      '.dmg',
      '.pkg',
      '.deb',
      '.rpm',
      '.iso',
      '.torrent',
      '.pdf',
      '.doc',
      '.docx',
      '.xls',
      '.xlsx',
      '.mp3',
      '.m4a',
      '.flac',
      '.wav',
      '.ogg',
      '.mp4',
      '.mkv',
      '.avi',
      '.mov',
      '.webm',
    ];
    for (final ext in downloadExtensions) {
      if (lowerPath.endsWith(ext) ||
          lower.contains('$ext?') ||
          lower.contains('$ext&') ||
          lower.contains('$ext#') ||
          lower.contains('file=$ext') ||
          (lower.contains('filename=') && lower.contains(ext))) {
        return true;
      }
    }

    final host = extractHostAndPath(url).$1;
    if (isTorrentCacheHost(host) ||
        host == 'dw.uptodown.net' ||
        host.endsWith('.uptodown.net')) {
      return true;
    }

    if (lowerPath.contains('/download') ||
        lowerPath.contains('/downloads') ||
        lowerPath.contains('/dl/') ||
        lowerPath.contains('/dload/') ||
        lowerPath.contains('/dwn/') ||
        lowerPath.contains('/b/apk/') ||
        lowerPath.contains('/b/xapk/') ||
        lowerPath.contains('/getfile') ||
        lowerPath.contains('/files/') ||
        lowerPath.contains('/torrent.php') ||
        lowerPath.contains('/torrent/download/') ||
        lower.contains('download_file') ||
        lower.contains('?download') ||
        lower.contains('&download') ||
        lower.contains('action=download') ||
        lower.contains('dl=1') ||
        lower.contains('dl=true')) {
      return true;
    }

    return false;
  }

  /// Official torrent cache mirrors used by 1337x, TorrentGalaxy, LimeTorrents,
  /// Ext.to, and Knaben that often serve extensionless or `.php` `.torrent` files.
  static const Set<String> torrentCacheHosts = {
    'itorrents.org',
    'torrage.info',
    'btcache.me',
    'watercache.nanobytes.org',
    'zoink.ch',
    'torcache.net',
  };

  /// Returns `true` when [host] matches or is a subdomain of a known torrent cache mirror.
  static bool isTorrentCacheHost(String host) {
    final clean = host.toLowerCase().trim();
    if (clean.isEmpty) return false;
    for (final mirror in torrentCacheHosts) {
      if (clean == mirror || clean.endsWith('.$mirror')) return true;
    }
    return false;
  }

  /// Valid 2x2 transparent RGBA PNG (68 bytes) returned as a surrogate for
  /// blocked ad-image / anti-adblock bait requests (e.g. Google `/simgad/`
  /// bait images on download portals) so `<img>` loads cleanly with non-zero
  /// dimensions instead of firing `onerror`.
  static final Uint8List transparent2x2PngBytes = Uint8List.fromList(const [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
    0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x72, 0xB6, 0x0D, 0x24, 0x00, 0x00, 0x00,
    0x0B, 0x49, 0x44, 0x41, 0x54, 0x78, 0xDA, 0x63, 0x60, 0x40, 0x07, 0x00,
    0x00, 0x12, 0x00, 0x01, 0xE4, 0x55, 0x8D, 0xE7, 0x00, 0x00, 0x00, 0x00,
    0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
  ]);

  static const Set<String> _blockedImageExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.bmp',
    '.ico',
    '.avif',
  };

  /// Builds a non-hanging [WebResourceResponse] for a blocked subresource:
  /// - `.js`/`.mjs` -> 200 empty JS
  /// - `.css` -> 200 empty CSS
  /// - `.svg` -> 200 2x2 transparent SVG
  /// - Image requests (by extension, ad-bait paths like `/simgad/` or
  ///   `/pagead/imgad`, or `Accept: image/...` header) -> 200 2x2 PNG surrogate
  /// - Everything else -> 403 empty text/plain
  static WebResourceResponse buildBlockedResponse(
    String url, {
    Map<String, String>? requestHeaders,
  }) {
    final blockedPath = (Uri.tryParse(url)?.path ?? '').toLowerCase();
    if (blockedPath.endsWith('.js') || blockedPath.endsWith('.mjs')) {
      return WebResourceResponse(
        contentType: 'application/javascript',
        contentEncoding: 'utf-8',
        statusCode: 200,
        reasonPhrase: 'OK',
        data: Uint8List.fromList('/* blocked */'.codeUnits),
      );
    }
    if (blockedPath.endsWith('.css')) {
      return WebResourceResponse(
        contentType: 'text/css',
        contentEncoding: 'utf-8',
        statusCode: 200,
        reasonPhrase: 'OK',
        data: Uint8List.fromList('/* blocked */'.codeUnits),
      );
    }
    if (blockedPath.endsWith('.svg')) {
      return WebResourceResponse(
        contentType: 'image/svg+xml',
        contentEncoding: 'utf-8',
        statusCode: 200,
        reasonPhrase: 'OK',
        data: Uint8List.fromList(
          '<svg xmlns="http://www.w3.org/2000/svg" width="2" height="2"></svg>'
              .codeUnits,
        ),
      );
    }
    var acceptHeader = '';
    if (requestHeaders != null) {
      for (final entry in requestHeaders.entries) {
        if (entry.key.toLowerCase() == 'accept') {
          acceptHeader = entry.value.trim().toLowerCase();
          break;
        }
      }
    }
    final isImageRequest = _blockedImageExtensions.any(blockedPath.endsWith) ||
        blockedPath.contains('/simgad/') ||
        blockedPath.contains('/pagead/imgad') ||
        acceptHeader.startsWith('image/');
    if (isImageRequest) {
      return WebResourceResponse(
        contentType: 'image/png',
        statusCode: 200,
        reasonPhrase: 'OK',
        data: transparent2x2PngBytes,
      );
    }
    return WebResourceResponse(
      contentType: 'text/plain',
      contentEncoding: 'utf-8',
      statusCode: 403,
      reasonPhrase: 'Blocked by AdBlocker',
      data: Uint8List(0),
    );
  }

  static const _lastUpdateKey = 'last_adblock_update';

  static bool? _schedulerStarted;

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _enabled = prefs.getBool(_prefKey) ?? true;
      await _loadCustomRules();
      await CustomAdBlockStore.instance.init();
      await AdBlockFilterUpdater().init();
      if (_schedulerStarted != true) {
        _schedulerStarted = true;
        AdBlockFilterUpdater().startAutoUpdateScheduler(
          onUpdated: () {
            SharedPreferences.getInstance().then((p) {
              p.setInt(_lastUpdateKey, DateTime.now().millisecondsSinceEpoch);
            }).catchError((_) {});
            bumpGen();
            refresh();
          },
        );
      } else {
        await autoUpdateFilters();
      }
    } catch (e) {
      _log.warning('AdBlocker init error: $e');
      _enabled = false;
    }
    _rebuildMergedBlockedDomains();
    _rebuildContentBlockers();
  }

  Future<void> autoUpdateFilters() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastUpdateMs = prefs.getInt(_lastUpdateKey) ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      const sevenDaysMs = 7 * 24 * 60 * 60 * 1000;
      final hostCount = AdBlockFilterUpdater.instance.downloadedDomainCount;

      if (nowMs - lastUpdateMs > sevenDaysMs || hostCount == 0) {
        _log.info(
            'AdBlock filters ${hostCount == 0 ? "empty (0 hosts)" : "older than 7 days"}, running background update...');
        unawaited(
          updateFilters(force: false).then((success) async {
            if (success) {
              await prefs.setInt(
                  _lastUpdateKey, DateTime.now().millisecondsSinceEpoch);
              refresh();
            }
          }).catchError((Object e) {
            _log.warning(
                'Background filter update failed (keeping existing filters): $e');
          }),
        );
      }
    } catch (e) {
      _log.warning('Error checking autoUpdateFilters: $e');
    }
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefKey, value);
    } catch (e) {
      _log.warning('Failed to persist adblock state: $e');
    }
    _rebuildContentBlockers();
    _notifyListeners();
  }

  void _rebuildContentBlockers() {
    if (!_enabled) {
      _nativeContentBlockers = [];
      _lastBuiltGen = _contentBlockerGen;
      return;
    }
    if (_lastBuiltGen == _contentBlockerGen &&
        _nativeContentBlockers.isNotEmpty) {
      return;
    }
    _nativeContentBlockers = _buildContentBlockers();
    _lastBuiltGen = _contentBlockerGen;
  }

  List<ContentBlocker> get contentBlockers => _nativeContentBlockers;

  int get ruleCount {
    final updater = AdBlockFilterUpdater();
    return _nativeContentBlockers.length +
        updater.downloadedDomainCount +
        updater.downloadedTrackingCount +
        updater.cosmeticRules.length +
        updater.scriptletRules.length +
        CustomAdBlockStore.instance.hosts.length;
  }

  Future<bool> updateFilters({bool force = false}) async {
    try {
      await AdBlockFilterUpdater().updateIfNeeded(force: force);
      bumpGen();
      _rebuildMergedBlockedDomains();
      _rebuildContentBlockers();
      return true;
    } catch (e) {
      _log.warning('Filter update failed: $e');
      return false;
    }
  }

  // ── Static helpers used by delegate / injector ───────────────────────────

  /// Returns true if [url] is a YouTube page (desktop or mobile).
  static bool isYoutubePage(String? url) {
    if (url == null || url.isEmpty) return false;
    try {
      final host = Uri.parse(url).host.toLowerCase();
      return host == 'youtube.com' ||
          host.endsWith('.youtube.com') ||
          host == 'youtu.be' ||
          host.endsWith('.youtu.be');
    } catch (e, st) {
      LoggingService.logger('AdBlockerService')
          .warning('Operation failed with fallback', e, st);
      return false;
    }
  }

  /// Dynamic ad blocking script via MutationObserver.
  static const String dynamicAdBlockJs = '''
(function() {
  if (window.__xdmDynamicAdBlock) return;
  window.__xdmDynamicAdBlock = true;
  
  const adSelectors = [
    '.adsbygoogle', '[class*="ad-slot"]',
    '[class*="sponsored"]', 'ins.adsbygoogle',
    '[id*="taboola"]', '[id*="outbrain"]', 'iframe[src*="doubleclick"]'
  ];

  function isDownloadElement(el) {
    if (!el || el.nodeType !== 1) return false;
    try {
      var sel = 'a[download], a[href*="download" i], a[href*="/dl/" i], a[href*="/dload/" i], a[href*="/file/" i], #dll, #apkdl, ' +
                'a[href*="/files/" i], a[href*="getfile" i], a[href*="torrent" i], a[href^="magnet:" i], ' +
                '[class*="download" i], [id*="download" i], [class*="btn-download" i], ' +
                '[class*="download-btn" i], [class*="download-button" i], [class*="dl-btn" i], ' +
                '[class*="dl-button" i], [class*="btn-dl" i], [id*="dl-btn" i], [id*="btn-download" i], ' +
                '[id*="download-btn" i], [data-download], [data-dl], [data-url]';
      if (el.matches && el.matches(sel)) return true;
      var text = (el.innerText || el.textContent || '').trim().toLowerCase();
      if (text === 'download' || text === 'direct download' || text === 'download now' ||
          text === 'تحميل' || text === 'تنزيل' || text === 'télécharger' || text === 'descargar') {
        return true;
      }
      if (el.querySelector && el.querySelector(sel)) return true;
      var fileSel = 'a[href*=".apk" i], a[href*=".xapk" i], a[href*=".apks" i], a[href*=".apkm" i], a[href*=".obb" i], a[href*=".zip" i], a[href*=".rar" i], a[href*=".exe" i], ' +
                    'a[href*=".7z" i], a[href*=".tar" i], a[href*=".pdf" i], a[href*=".torrent" i]';
      if (el.matches && el.matches(fileSel)) return true;
      if (el.querySelector && el.querySelector(fileSel)) return true;
    } catch(e) {}
    return false;
  }
  
  function neutralizeClickHijackOverlays(root) {
    try {
      var vw = window.innerWidth || 0;
      var vh = window.innerHeight || 0;
      if (vw < 100 || vh < 100) return;
      var candidates = root.querySelectorAll('a[style], div[style], section[style], ins[style], span[style], body > a, body > div, body > section, body > ins, body > span');
      for (var i = 0; i < candidates.length && i < 150; i++) {
        var el = candidates[i];
        if (!el || el.nodeType !== 1 || isDownloadElement(el)) continue;
        if (el.querySelector && el.querySelector('input, form, video, audio, iframe[src*="challenges.cloudflare"], button')) continue;
        var st = window.getComputedStyle(el);
        if (!st) continue;
        if (st.position !== 'fixed' && st.position !== 'absolute') continue;
        var z = parseInt(st.zIndex, 10);
        if (isNaN(z) || z < 1000) continue;
        var rect = el.getBoundingClientRect();
        if (rect.width < vw * 0.75 || rect.height < vh * 0.75) continue;
        var opacity = parseFloat(st.opacity);
        var bg = (st.backgroundColor || '').replace(/\\s+/g, '').toLowerCase();
        var isTransparentBg = bg === 'transparent' || bg === 'rgba(0,0,0,0)';
        var text = (el.innerText || el.textContent || '').trim();
        var hasVisibleMedia = el.querySelector && el.querySelector('img, svg, canvas');
        if ((!isNaN(opacity) && opacity <= 0.05) || (isTransparentBg && text.length === 0 && !hasVisibleMedia)) {
          el.style.setProperty('pointer-events', 'none', 'important');
          el.style.setProperty('display', 'none', 'important');
        }
      }
    } catch(e) {}
  }

  function removeAds(root) {
    if (!root || !root.querySelectorAll) return;
    adSelectors.forEach(sel => {
      try {
        root.querySelectorAll(sel).forEach(el => {
          if (isDownloadElement(el)) return;
          if (el.classList.contains('adsbygoogle') || el.tagName.toLowerCase() === 'ins') {
            el.style.setProperty('display', 'none', 'important');
            return;
          }
          el.remove();
        });
      } catch(e) {}
    });
    neutralizeClickHijackOverlays(root);
  }
  
  removeAds(document);
  
  var observeTarget = document.body || document.documentElement;
  if (observeTarget) {
    const observer = new MutationObserver(mutations => {
      mutations.forEach(m => {
        m.addedNodes.forEach(node => {
          if (node.nodeType === 1) removeAds(node);
        });
      });
    });
    observer.observe(observeTarget, {
      childList: true,
      subtree: true
    });
  }
})();
''';

  /// Compiled regex cache for pattern matching (bounded LRU, eviction-safe).
  static const int _maxCompiledPatterns = 500;
  static const int _evictCompiledPatternsCount = 250;
  final Map<String, RegExp> _compiledPatterns = <String, RegExp>{};

  static final RegExp _nestedQuantifierReDoS = RegExp(
    r'\((?:[^()\\]|\\.)*(?:[+*]|\{\d+,?\d*\})(?:[^()\\]|\\.)*\)\s*(?:[+*?]|\{\d+,?\d*\})',
  );
  static final RegExp _adjacentGreedyWildcards = RegExp(
    r'(?:\.\*|\.\+)\s*(?:\.\*|\.\+)',
  );

  /// Checks whether [pattern] is safe from catastrophic regex backtracking.
  static bool isSafeRegexPattern(String pattern) {
    if (pattern.isEmpty || pattern.length > 200) return false;
    if ('*'.allMatches(pattern).length > 10) return false;
    if (_nestedQuantifierReDoS.hasMatch(pattern)) return false;
    if (_adjacentGreedyWildcards.hasMatch(pattern)) return false;
    return true;
  }

  RegExp? _compilePatternCached(String pattern) {
    if (!isSafeRegexPattern(pattern)) {
      LoggingService.logger('AdBlockerService')
          .warning('Unsafe or overly complex regex pattern rejected: $pattern');
      return null;
    }
    final cached = _compiledPatterns.remove(pattern);
    if (cached != null) {
      _compiledPatterns[pattern] = cached;
      return cached;
    }
    if (_compiledPatterns.length >= _maxCompiledPatterns) {
      // Materialize `.toList()` before mutating `_compiledPatterns` to avoid
      // ConcurrentModificationError during eviction!
      final keysToEvict =
          _compiledPatterns.keys.take(_evictCompiledPatternsCount).toList();
      for (final k in keysToEvict) {
        _compiledPatterns.remove(k);
      }
    }
    try {
      final regex = RegExp(pattern, caseSensitive: false);
      _compiledPatterns[pattern] = regex;
      return regex;
    } catch (e, st) {
      LoggingService.logger('AdBlockerService')
          .warning('Invalid regex pattern: $pattern', e, st);
      return null;
    }
  }

  /// Fast-path pattern matching using compiled regex cache.
  bool matchesPatternCached(String url, List<String> patterns) {
    final host = Uri.tryParse(url)?.host.toLowerCase();
    if (host != null && _blockedDomains.contains(host)) {
      return true;
    }
    for (final pattern in patterns) {
      final regex = _compilePatternCached(pattern);
      if (regex != null && regex.hasMatch(url)) {
        return true;
      }
    }
    return false;
  }

  /// Unblocks page scroll (injected at document_start / load).
  static const String scrollUnblockJs = '''
(function() {
  try {
    document.documentElement.style.removeProperty('overflow');
    document.body && document.body.style.removeProperty('overflow');
  } catch(e) {}
})();
''';

  String? _cachedDynamicDomainsJson;
  int _lastDomainsGen = -1;

  /// JSON-encoded list of ad domains for dynamic blocking setup.
  String get dynamicDomainsJson {
    if (_cachedDynamicDomainsJson != null &&
        _lastDomainsGen == _contentBlockerGen) {
      return _cachedDynamicDomainsJson!;
    }
    final custom = CustomAdBlockStore.instance.hosts;
    final filterDomains = AdBlockFilterUpdater().allBlockedDomains.take(2000);
    final all = <String>{..._adHostnames, ...custom, ...filterDomains}.toList();
    _cachedDynamicDomainsJson = jsonEncode(all);
    _lastDomainsGen = _contentBlockerGen;
    return _cachedDynamicDomainsJson!;
  }

  // ── Listener support (ChangeNotifier-style) ──────────────────────────────
  final List<VoidCallback> _listeners = [];

  void addListener(VoidCallback listener) {
    if (!_listeners.contains(listener)) _listeners.add(listener);
  }

  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }

  void _notifyListeners() {
    for (final l in List.of(_listeners)) {
      try {
        l();
      } catch (e, st) {
        LoggingService.logger('AdBlockerService')
            .warning('Operation failed', e, st);
      }
    }
  }

  // ── Custom rules ─────────────────────────────────────────────────────────
  static const _customRulesKey = 'adblock_custom_rules';
  final List<String> _customRules = [];

  List<String> get customRules => List.unmodifiable(_customRules);

  Future<void> _loadCustomRules() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_customRulesKey) ?? [];
      _customRules
        ..clear()
        ..addAll(saved);
    } catch (e) {
      _log.warning('Failed to load custom rules: $e');
    }
  }

  Future<void> _persistCustomRules() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_customRulesKey, _customRules);
    } catch (e) {
      _log.warning('Failed to persist custom rules: $e');
    }
  }

  Future<void> addCustomRule(String rule) async {
    final trimmed = rule.trim();
    if (trimmed.isEmpty || _customRules.contains(trimmed)) return;
    _customRules.add(trimmed);
    await _persistCustomRules();
    _notifyListeners();
  }

  Future<void> removeCustomRule(String rule) async {
    if (_customRules.remove(rule)) {
      await _persistCustomRules();
      _notifyListeners();
    }
  }

  // ── URL blocking decision ─────────────────────────────────────────────────
  static const _adHostnames = <String>{
    'doubleclick.net',
    'googlesyndication.com',
    'googleadservices.com',
    'adnxs.com',
    'criteo.com',
    'criteo.net',
    'taboola.com',
    'outbrain.com',
    'pubmatic.com',
    'openx.net',
    'rubiconproject.com',
    'casalemedia.com',
    'smartadserver.com',
    'adform.net',
    'popads.net',
    'llvpn.com',
    '5gvci.com',
    'escaladochyometerparabrake.com',
    'popcash.net',
    'propellerads.com',
    'exoclick.com',
    'exosrv.com',
    'admaven.com',
    'ad-maven.com',
    'galaksion.com',
    'evadav.com',
    'monetag.com',
    'trafficstars.com',
    'profitablecpmrate.com',
    'effectivegatecpm.com',
    'highcpmgate.com',
    'highrevenuegate.com',
    'realsrv.com',
    'magsrv.com',
    'tsyndicate.com',
    'trafficjunky.com',
    'adsterra.com',
    'highperformanceformat.com',
    'profitablegate.com',
    'topcreativeformat.com',
    'hilltopads.net',
    'juicyads.com',
    'clickadu.com',
    'onclickads.net',
    'onclickperformance.com',
    'onclkds.com',
    'acscdn.com',
    'acint.net',
    'mgid.com',
    'revcontent.com',
    'amazon-adsystem.com',
    'moatads.com',
    'hotjar.com',
    'quantserve.com',
    'bidswitch.net',
    'adskeeper.com',
    'scorecardresearch.com',
    'chartbeat.com',
    'histats.com',
    'onesignal.com',
    'pushcrew.com',
    'pushengage.com',
    'pushails.com',
    'adsrvr.org',
    'adcolony.com',
    'buysellads.com',
    'carbonads.com',
    'dianomi.com',
    'infolinks.com',
    'media.net',
    'revenuehits.com',
    'sharethis.com',
    'tapad.com',
    'yieldmo.com',
    'zedo.com',
  };

  /// Returns the registrable base domain (e.g., example.com for sub.m.example.com).
  static String getRegistrableDomain(String host) {
    if (host.isEmpty) return '';
    var lower = host.toLowerCase();
    while (lower.endsWith('.')) {
      lower = lower.substring(0, lower.length - 1);
    }
    final parts = lower.split('.');
    if (parts.length <= 2) return lower;

    const twoPartTlds = {
      'co.uk',
      'com.au',
      'co.nz',
      'co.za',
      'com.br',
      'com.jp',
      'com.tw',
      'com.mx',
      'com.tr',
      'com.in',
      'net.au',
      'org.uk',
      'gov.uk',
      'ac.uk',
      'co.jp',
      'co.in',
      'co.kr',
    };
    final lastTwo = '${parts[parts.length - 2]}.${parts.last}';
    if (twoPartTlds.contains(lastTwo) && parts.length >= 3) {
      return '${parts[parts.length - 3]}.$lastTwo';
    }

    return '${parts[parts.length - 2]}.${parts.last}';
  }

  /// Returns true if two hosts share the same registrable domain / site.
  static bool isSameSite(String hostA, String hostB) {
    if (hostA.isEmpty || hostB.isEmpty) return false;
    final a = hostA.toLowerCase();
    final b = hostB.toLowerCase();
    if (a == b) return true;
    if (a.endsWith('.$b') || b.endsWith('.$a')) return true;

    final regA = getRegistrableDomain(a);
    final regB = getRegistrableDomain(b);
    return regA.isNotEmpty && regA == regB;
  }

  /// Returns true if [url] should be blocked by the ad blocker.
  /// When [pageUrl] is supplied and the user disabled Site Shield for [pageUrl],
  /// returns `false` immediately.
  bool shouldBlockUrl(String url, {String? pageUrl}) {
    if (!_enabled || url.isEmpty) return false;
    try {
      if (pageUrl != null && pageUrl.isNotEmpty && isUserAllowListed(pageUrl)) {
        return false;
      }

      final (host, path) = extractHostAndPath(url);
      if (host.isEmpty) return false;

      if (isAllowListed(host)) return false;

      final updater = AdBlockFilterUpdater();
      if (pageUrl != null &&
          pageUrl.isNotEmpty &&
          updater.isResourceExcepted(host, pageHost: pageUrl)) {
        return false;
      }

      final customStore = CustomAdBlockStore.instance;
      if (customStore.useCustomOnly) {
        if (customStore.contains(host)) {
          _recordBlocked(host);
          return true;
        }
        return false;
      }

      // Never block legitimate download URLs or downloadable files
      if (isLikelyDownloadUrl(url)) {
        return false;
      }

      // 1. Dedicated ad networks are always blocked (O(1))
      if (_adHostnames.contains(host)) {
        _recordBlocked(host);
        return true;
      }

      // 2. Merged blocked domains (downloaded + custom + static) + parent walk
      if (_mergedBlockedDomains.contains(host)) {
        _recordBlocked(host);
        return true;
      }
      final parts = host.split('.');
      for (var i = 1; i < parts.length - 1; i++) {
        final parent = parts.sublist(i).join('.');
        if (_mergedBlockedDomains.contains(parent) ||
            _adHostnames.contains(parent)) {
          _recordBlocked(host);
          return true;
        }
      }

      // 3. Site-scoped `$domain=` network block rules
      if (pageUrl != null &&
          pageUrl.isNotEmpty &&
          updater.isDomainScopedBlocked(host, pageHost: pageUrl)) {
        _recordBlocked(host);
        return true;
      }

      // 4. Path patterns evaluated LAST, only after domain checks passed
      if (updater.matchesUrlPath(path)) {
        _recordBlocked(host);
        return true;
      }
    } catch (e, st) {
      LoggingService.logger('AdBlockerService')
          .warning('Operation failed', e, st);
    }
    return false;
  }

  /// Records a blocked request for statistics.
  void recordBlockedRequest(String url) {
    _log.fine('Blocked: $url');
    try {
      final (host, _) = extractHostAndPath(url);
      _recordBlocked(host.isNotEmpty ? host : url);
    } catch (_) {
      _recordBlocked(url);
    }
  }

  void _recordBlocked(String host) {
    if (host.isNotEmpty) {
      if (_blockedDomains.length >= 1000) {
        _blockedDomains.remove(_blockedDomains.first);
      }
      _blockedDomains.add(host);
    }
    _blockedCountNotifier.value++;
  }

  // ── Cosmetic CSS rules ────────────────────────────────────────────────────
  String get cssRules => _buildCssRules();

  static String _chunkedCssBlocks(Iterable<String> selectors,
      {int chunkSize = 25}) {
    final buf = StringBuffer();
    final batch = <String>[];
    for (final sel in selectors) {
      batch.add(sel);
      if (batch.length >= chunkSize) {
        buf
          ..write(batch.join(',\n'))
          ..writeln(' {\n  display: none !important;\n}');
        batch.clear();
      }
    }
    if (batch.isNotEmpty) {
      buf
        ..write(batch.join(',\n'))
        ..writeln(' {\n  display: none !important;\n}');
    }
    return buf.toString();
  }

  String _buildCssRules() {
    if (!_enabled) return '';

    const blockedSelectors = <String>[
      '.adsbygoogle',
      '.ad-container',
      '.ad-wrapper',
      '.ad-banner',
      '.ad-slot',
      '.ad-unit',
      '.ad-frame',
      '.ad-box',
      '.adblock',
      '.ads-container',
      '.ads-wrapper',
      '.ads-banner',
      '.advert',
      '.advertisement',
      '.advertising',
      '.sponsored',
      '.popup-ad',
      '.ad-popup',
      '.popunder',
      '.interstitial-ad',
      '.overlay-ad',
      '.floating-ad',
      '.sticky-ad',
      '.banner-ad',
      '.leaderboard-ad',
      '.skyscraper-ad',
      '.rectangle-ad',
      '.native-ad',
      '.in-feed-ad',
      '#ad-container',
      '#ad-wrapper',
      '#ad-banner',
      '#ad-slot',
      '#ad-unit',
      '#adsbygoogle',
      '#ads-container',
      '#advert',
      '#advertisement',
      '#ad-popup',
      '#popunder',
      '#interstitial-ad',
      '#overlay-ad',
      '#floating-ad',
      '#sticky-ad',
      'ytd-ad-slot-renderer',
      'ytd-promoted-sparkles-web-renderer',
      'ytd-merch-shelf-renderer',
      'ytd-statement-banner-renderer',
      '#masthead-ad',
      '#player-ads',
      '#video-masthead',
      '.ytp-ad-module',
      '.ytp-ad-overlay-container',
      '.ytp-ad-overlay-slot',
      '.ytp-ad-image-overlay',
      'ytd-display-ad-renderer',
      'ytd-action-companion-ad-renderer',
      'ytd-in-feed-ad-layout-renderer',
      'ytd-promoted-video-renderer',
      'ytd-search-pyv-renderer',
      'ytd-video-masthead-ad-v3-renderer',
      'ytd-companion-slot-renderer',
      'ytd-primetime-promo-renderer',
      'ytd-banner-promo-renderer',
      'ytd-enforcement-message-view-model',
      '.ytp-ad-progress',
      '.ytp-ad-progress-list',
      '.ytp-ad-text-overlay',
      '.ytp-suggested-action',
      '.ytp-suggested-action-badge',
      'tp-yt-paper-dialog:has(yt-mealbar-promo-renderer)',
      'ytd-rich-section-renderer:has(ytd-ad-slot-renderer)',
      '[class*="ad-player-overlay"]',
      '[class*="pre-roll"]',
      '[class*="preroll"]',
      '[class*="midroll"]',
      '[class*="skip-ad"]',
      '.cookie-consent',
      '.cookie-banner',
      '.newsletter-popup',
      '.subscribe-popup',
      '.push-notification-prompt',
      '.exit-intent-popup',
      '.exit-popup',
      '.welcome-ad',
      '.splash-ad',
      '.adblock-warning',
      '.adblock-overlay',
      '.adblock-modal',
      '.adblock-popup',
      '.anti-adblock',
      '.antiadblock',
      '#adblock-warning',
      '#adblock-overlay',
      '#adblock-modal',
      '#ab-modal',
      '#adblockDetected',
      '#g207',
      '#id207',
      '#anti-adblock',
      '#antiadblock',
    ];

    final customCss = _customRules.join('\n');
    final blocks = _chunkedCssBlocks(blockedSelectors);
    return '$blocks$customCss\n$downloadProtectionCss';
  }

  /// High-priority CSS protection rules to ensure legitimate download buttons
  /// and links are NEVER hidden by generic ad-blocking rules or cosmetic filters.
  static const String downloadProtectionCss = '''
:is(
  a[download],
  a[href*="download" i],
  a[href*="/dl/" i],
  a[href*="/dload/" i],
  a[href*="/file/" i],
  a[href*="/files/" i],
  a[href*="getfile" i],
  a[href*="torrent" i],
  a[href^="magnet:" i],
  a[href*=".apk" i],
  a[href*=".xapk" i],
  a[href*=".apks" i],
  a[href*=".apkm" i],
  a[href*=".obb" i],
  #dll,
  #apkdl,
  a[href*=".zip" i],
  a[href*=".rar" i],
  a[href*=".exe" i],
  a[href*=".7z" i],
  a[href*=".tar" i],
  a[href*=".gz" i],
  a[href*=".iso" i],
  a[href*=".dmg" i],
  a[href*=".pdf" i],
  button[class*="download" i],
  button[id*="download" i],
  [class*="btn-download" i],
  [class*="download-btn" i],
  [class*="download-button" i],
  [class*="download-link" i],
  [class*="dl-btn" i],
  [class*="dl-button" i],
  [class*="btn-dl" i],
  [id*="dl-btn" i],
  [id*="btn-download" i],
  [id*="download-btn" i],
  [data-download],
  [data-dl],
  [data-url]
) {
  visibility: visible !important;
  opacity: 1 !important;
  pointer-events: auto !important;
}
''';

  String get earlyJs => _buildEarlyJs();

  String _buildEarlyJs() {
    if (!_enabled) return '';

    return '''
(function() {
  if (window.__xdmAdBlockEarly) return;
  var _host = (window.location && window.location.hostname) ? window.location.hostname.toLowerCase() : '';
  var _path = (window.location && window.location.pathname) ? window.location.pathname.toLowerCase() : '';
  var _search = (window.location && window.location.search) ? window.location.search.toLowerCase() : '';
  if (_host === 'challenges.cloudflare.com' || _host.endsWith('.challenges.cloudflare.com') ||
      _host.endsWith('turnstile.com') || _host.endsWith('hcaptcha.com') ||
      _host.endsWith('recaptcha.net') || _host.endsWith('arkoselabs.com') ||
      _host.endsWith('funcaptcha.com') || _host.endsWith('geetest.com') ||
      _host.endsWith('datadome.co') || _host.endsWith('captcha-delivery.com') ||
      _host.endsWith('friendlycaptcha.com') ||
      _path.indexOf('/cdn-cgi/challenge-platform') !== -1 ||
      _path === '/sorry' || _path.indexOf('/sorry/') === 0 ||
      _path.indexOf('/recaptcha/') !== -1 ||
      _search.indexOf('__cf_chl_') !== -1) {
    return;
  }
  window.__xdmAdBlockEarly = true;

  var _origOpen = window.open;
  window.open = function(url, name, features) {
    if (url && typeof url === 'string' && url.trim() !== '' && url !== 'about:blank') {
      try {
        var u = new URL(url, window.location.href);
        var host = u.hostname.toLowerCase();
        var isAd = false;
        var dynamicList = window.__xdmDynamicAdDomains || [];
        for (var i = 0; i < dynamicList.length; i++) {
          var d = dynamicList[i];
          if (host === d || host.endsWith('.' + d)) { isAd = true; break; }
        }
        if (isAd && window.XDM_Popups && window.XDM_Popups.postMessage) {
          window.XDM_Popups.postMessage(url);
          return null;
        }
      } catch(e) {}
    }
    return _origOpen.call(window, url, name, features);
  };
})();
''';
  }

  String get antiDetectJs => _buildAntiDetectJs();

  String _buildAntiDetectJs() {
    if (!_enabled) return '';

    return '''
(function() {
  if (window.__xdmAntiDetect) return;
  var _host = (window.location && window.location.hostname) ? window.location.hostname.toLowerCase() : '';
  var _path = (window.location && window.location.pathname) ? window.location.pathname.toLowerCase() : '';
  var _search = (window.location && window.location.search) ? window.location.search.toLowerCase() : '';
  if (_host === 'challenges.cloudflare.com' || _host.endsWith('.challenges.cloudflare.com') ||
      _host.endsWith('turnstile.com') || _host.endsWith('hcaptcha.com') ||
      _host.endsWith('recaptcha.net') || _host.endsWith('arkoselabs.com') ||
      _host.endsWith('funcaptcha.com') || _host.endsWith('geetest.com') ||
      _host.endsWith('datadome.co') || _host.endsWith('captcha-delivery.com') ||
      _host.endsWith('friendlycaptcha.com') ||
      _path.indexOf('/cdn-cgi/challenge-platform') !== -1 ||
      _path === '/sorry' || _path.indexOf('/sorry/') === 0 ||
      _path.indexOf('/recaptcha/') !== -1 ||
      _search.indexOf('__cf_chl_') !== -1) {
    return;
  }
  window.__xdmAntiDetect = true;

  var _adDomains = ${jsonEncode(_adHostnames.toList())};

  function _isAdUrl(url) {
    if (!url || typeof url !== 'string') return false;
    try {
      var u = new URL(url, window.location.href);
      var host = u.hostname.toLowerCase();
      for (var i = 0; i < _adDomains.length; i++) {
        var d = _adDomains[i];
        if (host === d || host.endsWith('.' + d)) {
          return true;
        }
      }
    } catch(e) {}
    return false;
  }

  var _origFetch = window.fetch;
  if (typeof _origFetch === 'function') {
    window.fetch = function(input, init) {
      var url = (typeof input === 'string') ? input : (input && input.url) || '';
      if (_isAdUrl(url)) {
        return Promise.resolve(new Response('', {
          status: 200,
          statusText: 'OK',
          headers: { 'Content-Type': 'text/plain' }
        }));
      }
      return _origFetch.apply(window, arguments);
    };
  }

  var _origOpen = XMLHttpRequest.prototype.open;
  var _origSend = XMLHttpRequest.prototype.send;

  XMLHttpRequest.prototype.open = function(method, url) {
    this.__xdmBlocked = _isAdUrl(String(url || ''));
    return _origOpen.apply(this, arguments);
  };

  XMLHttpRequest.prototype.send = function() {
    if (this.__xdmBlocked) {
      Object.defineProperty(this, 'readyState', {
        get: function() { return 4; },
        configurable: true
      });
      Object.defineProperty(this, 'status', {
        get: function() { return 200; },
        configurable: true
      });
      Object.defineProperty(this, 'responseText', {
        get: function() { return ''; },
        configurable: true
      });
      try {
        if (typeof this.onload === 'function') this.onload({});
      } catch(e) {}
      try {
        if (typeof this.onreadystatechange === 'function') {
          this.onreadystatechange();
        }
      } catch(e) {}
      return;
    }
    return _origSend.apply(this, arguments);
  };

  try {
    if (!window.adsbygoogle) {
      window.adsbygoogle = [];
      window.adsbygoogle.loaded = true;
      window.adsbygoogle.push = function(o) { return o; };
    }
    window.google_ad_client = 'ca-pub-0000000000000000';
    window.google_adnum = 0;
    window.google_tag_params = {};
    window.google_ad_mod = true;
    window.google_jobrunner = { run: function(o) { return o; } };
    window.google_render_ad = function() {};
    window.canRunAds = true;
    window.adBlockEnabled = false;
    window.adBlockDetected = false;
    window.noAdBlock = true;
    window.isAdBlocked = false;
    window.isAdBlockActive = false;
    window.adblock = false;
    window.adBlock = false;
    window.adblocker = false;
    window.AdBlocker = false;
    window.isAdblocker = false;
    window.isAdBlocker = false;
    window.__cmpLoaded = true;
    window.__tcfapi = function(cmd, v, cb) {
      if (typeof cb === 'function') {
        cb({ cmpLoaded: true, gdprApplies: false }, true);
      }
    };
    window.__uspapi = function(cmd, v, cb) {
      if (typeof cb === 'function') cb('1---', true);
    };
    if (!window.pbjs) {
      window.pbjs = {
        que: [],
        setConfig: function() {},
        requestBids: function() {}
      };
      window.pbjs.que.push = function(fn) {
        try { fn(); } catch(e) {}
      };
    }
    window.apstag = {
      init: function() {},
      fetchBids: function(c, cb) { if (cb) cb([]); },
      setDisplayBids: function() {},
      targetingKeys: function() { return []; }
    };
  } catch(e) {}
})();
''';
  }

  // ── Scriptlet engine & argument sandboxing ────────────────────────────────
  static final RegExp _validScriptletTargetRegex = RegExp(
    r'^[a-zA-Z_$][a-zA-Z0-9_$]*(?:\.[a-zA-Z_$][a-zA-Z0-9_$]*)*$',
  );

  /// Validates that [target] is a clean JS property chain and never touches
  /// prototype-pollution vectors (`__proto__`, `prototype`, `constructor`).
  static bool isValidScriptletTarget(String target) {
    final trimmed = target.trim();
    if (trimmed.isEmpty || trimmed.length > 150) return false;
    if (!_validScriptletTargetRegex.hasMatch(trimmed)) return false;
    for (final part in trimmed.split('.')) {
      if (part == '__proto__' || part == 'prototype' || part == 'constructor') {
        return false;
      }
    }
    return true;
  }

  /// Splits a uBlock/AdGuard scriptlet rule into `[name, ...args]` while
  /// respecting `\,` escaped commas and quoted string arguments.
  static List<String> splitScriptletArgs(String rule) {
    final out = <String>[];
    final buf = StringBuffer();
    int? quote;
    var escaped = false;
    for (var i = 0; i < rule.length; i++) {
      final c = rule.codeUnitAt(i);
      if (escaped) {
        if (c != 44) {
          buf.writeCharCode(92);
        }
        buf.writeCharCode(c);
        escaped = false;
        continue;
      }
      if (c == 92) {
        escaped = true;
        continue;
      }
      if (quote != null) {
        buf.writeCharCode(c);
        if (c == quote) quote = null;
        continue;
      }
      if (c == 34 || c == 39) {
        quote = c;
        buf.writeCharCode(c);
      } else if (c == 44) {
        // ','
        out.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.writeCharCode(c);
      }
    }
    final tail = buf.toString().trim();
    if (tail.isNotEmpty || out.isNotEmpty) {
      out.add(tail);
    }
    return out;
  }

  String get scriptletJs => _buildScriptletJsFromSet(
        AdBlockFilterUpdater().scriptletRules,
      );

  /// Builds active global + site-specific scriptlet JS for [url].
  /// Returns `''` when disabled or when Site Shield is turned off for [url].
  String scriptletJsForUrl(String url) {
    if (!_enabled) return '';
    if (url.isNotEmpty && isUserAllowListed(url)) return '';
    final rules = AdBlockFilterUpdater().scriptletRulesForHost(url);
    return _buildScriptletJsFromSet(rules);
  }

  String _buildScriptletJsFromSet(Set<String> parsedRules) {
    if (!_enabled || parsedRules.isEmpty) return '';

    final calls = <String>[];
    for (final rule in parsedRules.take(150)) {
      final parts = splitScriptletArgs(rule);
      if (parts.isEmpty || parts[0].isEmpty) continue;
      final name = parts[0].toLowerCase();
      final args = parts.sublist(1);
      String? call;
      switch (name) {
        case 'abort-on-property-read':
        case 'aopr':
        case 'aopw':
          if (args.isNotEmpty && isValidScriptletTarget(args[0])) {
            call = '_xdmAbortOnRead(${_jsStr(args[0])});';
          }
          break;
        case 'abort-on-property-write':
        case 'aopb':
          if (args.isNotEmpty && isValidScriptletTarget(args[0])) {
            call = '_xdmAbortOnWrite(${_jsStr(args[0])});';
          }
          break;
        case 'set-constant':
        case 'set':
          if (args.length >= 2 && isValidScriptletTarget(args[0])) {
            final jsConst = _jsConstant(args[1]);
            if (jsConst != null) {
              call = '_xdmSetConstant(${_jsStr(args[0])}, $jsConst);';
            }
          }
          break;
        case 'no-settimeout-if':
        case 'nostif':
        case 'settimeout-defuser':
          if (args.isNotEmpty &&
              args[0].isNotEmpty &&
              args[0].length <= 200 &&
              _isSafeScriptletPattern(args[0])) {
            call = '_xdmNoTimeoutIf(${_jsStr(args[0])});';
          }
          break;
        case 'no-setinterval-if':
        case 'nosi':
        case 'nosiif':
          if (args.isNotEmpty &&
              args[0].isNotEmpty &&
              args[0].length <= 200 &&
              _isSafeScriptletPattern(args[0])) {
            call = '_xdmNoIntervalIf(${_jsStr(args[0])});';
          }
          break;
        case 'addeventlistener-defuser':
        case 'aeld':
          if (args.isNotEmpty &&
              args[0].isNotEmpty &&
              args[0].length <= 120 &&
              _isSafeScriptletPattern(args[0])) {
            final pattern = args.length >= 2 ? args[1] : '';
            if (pattern.length <= 200 &&
                (pattern.isEmpty || _isSafeScriptletPattern(pattern))) {
              call =
                  '_xdmDefuseListener(${_jsStr(args[0])}, ${_jsStr(pattern)});';
            }
          }
          break;
        case 'json-prune':
          if (args.isNotEmpty) {
            final joined = args.join(' ').trim();
            if (joined.isNotEmpty && joined.length <= 200) {
              call = '_xdmJsonPrune(${_jsStr(joined)});';
            }
          }
          break;
        case 'noeval':
        case 'noeval-if':
          call = '_xdmNoEval();';
          break;
        case 'prevent-fetch':
        case 'no-fetch-if':
          if (args.isNotEmpty &&
              args[0].isNotEmpty &&
              args[0].length <= 200 &&
              _isSafeScriptletPattern(args[0])) {
            call = '_xdmPreventFetch(${_jsStr(args[0])});';
          }
          break;
        case 'no-xhr-if':
        case 'prevent-xhr':
          if (args.isNotEmpty &&
              args[0].isNotEmpty &&
              args[0].length <= 200 &&
              _isSafeScriptletPattern(args[0])) {
            call = '_xdmPreventXhr(${_jsStr(args[0])});';
          }
          break;
      }
      if (call != null) calls.add(call);
    }
    if (calls.isEmpty) return '';

    final callsJs = calls.join('\n  ');
    return '$_scriptletPreamble  $callsJs\n})();\n';
  }

  static const String _scriptletPreamble = r'''(function() {
  if (window.__xdmScriptlets) return;
  window.__xdmScriptlets = true;

  var _FORBIDDEN_KEYS = { '__proto__': true, 'prototype': true, 'constructor': true };

  function _xdmSafeParts(prop) {
    if (!prop || typeof prop !== 'string') return null;
    var parts = prop.split('.');
    for (var i = 0; i < parts.length; i++) {
      if (!parts[i] || _FORBIDDEN_KEYS[parts[i]]) return null;
    }
    return parts;
  }

  function _xdmToRegExp(pattern) {
    if (!pattern || typeof pattern !== 'string' || pattern.length > 200) return null;
    try {
      if (pattern.length >= 2 && pattern.charAt(0) === '/') {
        var lastSlash = pattern.lastIndexOf('/');
        if (lastSlash > 0) {
          var body = pattern.slice(1, lastSlash);
          var flags = pattern.slice(lastSlash + 1).replace(/[^gimsuy]/g, '');
          return new RegExp(body, flags);
        }
      }
      return new RegExp(pattern);
    } catch(e) {
      return null;
    }
  }

  function _xdmAbortOnRead(prop) {
    try {
      var parts = _xdmSafeParts(prop);
      if (!parts) return;
      var obj = window;
      for (var i = 0; i < parts.length - 1; i++) {
        obj = obj[parts[i]];
        if (!obj || typeof obj !== 'object') return;
      }
      var last = parts[parts.length - 1];
      Object.defineProperty(obj, last, {
        get: function() { throw new ReferenceError('[XDM] aborted: ' + prop); },
        configurable: true
      });
    } catch(e) {}
  }

  function _xdmAbortOnWrite(prop) {
    try {
      var parts = _xdmSafeParts(prop);
      if (!parts) return;
      var obj = window;
      for (var i = 0; i < parts.length - 1; i++) {
        obj = obj[parts[i]];
        if (!obj || typeof obj !== 'object') return;
      }
      var last = parts[parts.length - 1];
      Object.defineProperty(obj, last, {
        set: function() { throw new ReferenceError('[XDM] aborted write: ' + prop); },
        get: function() { return undefined; },
        configurable: true
      });
    } catch(e) {}
  }

  function _xdmSetConstant(prop, val) {
    try {
      var parts = _xdmSafeParts(prop);
      if (!parts) return;
      var obj = window;
      for (var i = 0; i < parts.length - 1; i++) {
        if (!obj[parts[i]] || typeof obj[parts[i]] !== 'object') {
          obj[parts[i]] = {};
        }
        obj = obj[parts[i]];
      }
      var last = parts[parts.length - 1];
      Object.defineProperty(obj, last, {
        get: function() { return val; },
        set: function() {},
        configurable: true
      });
    } catch(e) {}
  }

  function _xdmNoTimeoutIf(pattern) {
    try {
      var re = _xdmToRegExp(pattern);
      if (!re) return;
      var orig = window.setTimeout;
      window.setTimeout = function(fn, delay) {
        var src = (typeof fn === 'function') ? fn.toString() : String(fn);
        if (re.test(src)) return 0;
        return orig.apply(window, arguments);
      };
    } catch(e) {}
  }

  function _xdmNoIntervalIf(pattern) {
    try {
      var re = _xdmToRegExp(pattern);
      if (!re) return;
      var orig = window.setInterval;
      window.setInterval = function(fn, delay) {
        var src = (typeof fn === 'function') ? fn.toString() : String(fn);
        if (re.test(src)) return 0;
        return orig.apply(window, arguments);
      };
    } catch(e) {}
  }

  function _xdmDefuseListener(eventName, pattern) {
    try {
      var typeRe = eventName ? _xdmToRegExp(eventName) : null;
      var fnRe = pattern ? _xdmToRegExp(pattern) : null;
      var origAdd = EventTarget.prototype.addEventListener;
      EventTarget.prototype.addEventListener = function(type, fn) {
        var typeMatches = !typeRe || type === eventName || typeRe.test(String(type));
        if (typeMatches) {
          if (!fnRe) return;
          var src = (typeof fn === 'function') ? fn.toString() : String(fn);
          if (fnRe.test(src)) return;
        }
        return origAdd.apply(this, arguments);
      };
    } catch(e) {}
  }

  function _xdmJsonPrune(keysStr) {
    try {
      var keys = keysStr.split(/\s+/).filter(Boolean).filter(function(k) { return !_FORBIDDEN_KEYS[k]; });
      if (!keys.length) return;
      var origParse = JSON.parse;
      JSON.parse = function(text) {
        var obj = origParse.apply(this, arguments);
        function prune(o, depth) {
          if (!o || typeof o !== 'object' || depth > 12) return o;
          for (var i = 0; i < keys.length; i++) {
            delete o[keys[i]];
          }
          var vals = Object.values(o);
          for (var j = 0; j < vals.length; j++) {
            if (vals[j] && typeof vals[j] === 'object') prune(vals[j], depth + 1);
          }
          return o;
        }
        return prune(obj, 0);
      };
    } catch(e) {}
  }

  function _xdmNoEval() {
    try { window.eval = function() {}; } catch(e) {}
  }

  function _xdmPreventFetch(pattern) {
    try {
      var re = _xdmToRegExp(pattern);
      if (!re || typeof window.fetch !== 'function') return;
      var origFetch = window.fetch;
      window.fetch = function(input) {
        var url = (typeof input === 'string') ? input : (input && input.url) || '';
        if (re.test(url)) {
          return Promise.resolve(new Response('', { status: 200 }));
        }
        return origFetch.apply(window, arguments);
      };
    } catch(e) {}
  }

  function _xdmPreventXhr(pattern) {
    try {
      var re = _xdmToRegExp(pattern);
      if (!re) return;
      var origOpen = XMLHttpRequest.prototype.open;
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(method, url) {
        this.__xdmScriptletBlocked = re.test(String(url || ''));
        return origOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function() {
        if (this.__xdmScriptletBlocked) return;
        return origSend.apply(this, arguments);
      };
    } catch(e) {}
  }

''';

  static bool _isSafeScriptletPattern(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return true;
    if (trimmed.startsWith('/') && trimmed.length >= 2) {
      final lastSlash = trimmed.lastIndexOf('/');
      if (lastSlash > 0) {
        final body = trimmed.substring(1, lastSlash);
        return isSafeRegexPattern(body);
      }
    }
    return isSafeRegexPattern(trimmed);
  }

  String _jsStr(String s) => jsonEncode(s);

  String? _jsConstant(String val) {
    final trimmed = val.trim();
    switch (trimmed.toLowerCase()) {
      case 'true':
        return 'true';
      case 'false':
        return 'false';
      case 'null':
        return 'null';
      case 'undefined':
        return 'undefined';
      case 'emptyobj':
        return '{}';
      case 'emptyarr':
        return '[]';
      case 'noopfunc':
        return 'function(){}';
      case 'truefunc':
        return 'function(){return true;}';
      case 'falsefunc':
        return 'function(){return false;}';
      case "''":
      case '""':
        return '""';
      default:
        final n = num.tryParse(trimmed);
        if (n != null && n.isFinite) return n.toString();
        if (trimmed.length >= 2 &&
            ((trimmed.startsWith('"') && trimmed.endsWith('"')) ||
                (trimmed.startsWith("'") && trimmed.endsWith("'")))) {
          final inner = trimmed.substring(1, trimmed.length - 1);
          return jsonEncode(inner);
        }
        if (trimmed.length <= 100 &&
            !trimmed.contains(';') &&
            !trimmed.contains('(') &&
            !trimmed.contains(')') &&
            !trimmed.contains('`')) {
          return jsonEncode(trimmed);
        }
        return null;
    }
  }

  // ── Native ContentBlockers for WebView-level blocking ────────────────────
  List<ContentBlocker> _buildContentBlockers() {
    if (!kIsWeb && (Platform.isIOS || Platform.isMacOS)) {
      final blockers = <ContentBlocker>[
        ContentBlocker(
          trigger: ContentBlockerTrigger(
            urlFilter: '.*doubleclick\\.net.*',
            unlessTopUrl: ['.*youtube\\.com.*', '.*youtu\\.be.*'],
          ),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(
            urlFilter: '.*googlesyndication\\.com.*',
            unlessTopUrl: ['.*youtube\\.com.*', '.*youtu\\.be.*'],
          ),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger:
              ContentBlockerTrigger(urlFilter: '.*googleadservices\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger:
              ContentBlockerTrigger(urlFilter: '.*googletagmanager\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger:
              ContentBlockerTrigger(urlFilter: '.*google-analytics\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*adnxs\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*criteo\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*taboola\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*outbrain\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*pubmatic\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*openx\\.net.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*rubiconproject\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*casalemedia\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*smartadserver\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*adform\\.net.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*popads\\.net.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*popcash\\.net.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*propellerads\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*exoclick\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*trafficjunky\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*trafficjunky\\.net.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*adsterra\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*hilltopads\\.net.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*juicyads\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*clickadu\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*onclickads\\.net.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*mgid\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*revcontent\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger:
              ContentBlockerTrigger(urlFilter: '.*amazon-adsystem\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*moatads\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*hotjar\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*quantserve\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*bidswitch\\.net.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*adskeeper\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger:
              ContentBlockerTrigger(urlFilter: '.*scorecardresearch\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*chartbeat\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*histats\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*newrelic\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*onesignal\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*pushcrew\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*pushengage\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*pushails\\.com.*'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
      ];

      final downloadedDomains = AdBlockFilterUpdater().allBlockedDomains;
      for (final domain in downloadedDomains.take(2500)) {
        blockers.add(
          ContentBlocker(
            trigger: ContentBlockerTrigger(
              urlFilter: '^https?://([^/]+\\.)?${RegExp.escape(domain)}([:/?#]|\$)',
            ),
            action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
          ),
        );
      }
      return blockers;
    }
    return [];
  }

  static const String intervalCleanupJs = '''
(function() {
  try { if (window.__xdmIntervalCleanup) { return; } window.__xdmIntervalCleanup = true; } catch (e) {}
})();
''';

  static const String youtubeEarlyJs = '''
(function() {
  if (window.__xdmYtEarly) return;
  var loc = window.location ? (window.location.hostname || '') : '';
  if (loc.indexOf('youtube.com') === -1 && loc.indexOf('youtu.be') === -1) {
    return;
  }
  window.__xdmYtEarly = true;

  function stripAds(v) {
    if (!v || typeof v !== 'object') return v;
    try {
      if (v.adPlacements) { v.adPlacements = []; }
      if (v.playerAds) { v.playerAds = []; }
      if (v.adSlots) { v.adSlots = []; }
      if (v.auxiliaryUi && v.auxiliaryUi.messageRenderers) {
        v.auxiliaryUi.messageRenderers = {};
      }
    } catch(e) {}
    return v;
  }

  try {
    window.yt = window.yt || {};
    window.yt.config_ = window.yt.config_ || {};
    window.yt.config_.ADS_DATA_BAIT = false;
  } catch(e) {}

  try {
    function hookYtcfg(ytcfg) {
      if (!ytcfg || ytcfg.__xdmHooked) return;
      ytcfg.__xdmHooked = true;
      var origSet = ytcfg.set;
      if (typeof origSet === 'function') {
        ytcfg.set = function(key, val) {
          if (key === 'EXPERIMENT_FLAGS' && val) {
            val.web_enable_adblock_detection = false;
            val.web_block_adblock = false;
          }
          if (key === 'PLAYER_VARS' || key === 'WEB_PLAYER_CONTEXT_CONFIGS') {
            val = stripAds(val);
          }
          return origSet.apply(this, arguments);
        };
      }
    }
    if (window.ytcfg) {
      hookYtcfg(window.ytcfg);
    } else {
      var _ytcfg = undefined;
      try {
        Object.defineProperty(window, 'ytcfg', {
          get: function() { return _ytcfg; },
          set: function(val) {
            _ytcfg = val;
            if (val) hookYtcfg(val);
          },
          configurable: true
        });
      } catch(e) {}
    }
  } catch(e) {}

  try {
    var stripTries = 0;
    var stripInterval = setInterval(function() {
      stripTries++;
      if (window.ytInitialPlayerResponse) {
        stripAds(window.ytInitialPlayerResponse);
      }
      if (stripTries > 30) clearInterval(stripInterval);
    }, 200);
  } catch(e) {}
})();
''';

  /// Returns ad-block CSS for the given [url], or `''` when disabled or when
  /// the user turned off Site Shield for [url].
  String cssRulesForUrl(String url) {
    if (!_enabled) return '';
    if (url.isNotEmpty && isUserAllowListed(url)) return '';
    final base = cssRules;
    if (url.isEmpty) return base;
    try {
      final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
      if (host.isEmpty) return base;
      final hostSpecificCss =
          (host == 'uploadrar.com' || host.endsWith('.uploadrar.com'))
              ? '''
a[target="_blank"][href^="http"]:not([href*="uploadrar.com"])[class*="btn" i],
a[target="_blank"][href^="http"]:not([href*="uploadrar.com"])[class*="download" i] {
  display: none !important;
}
'''
              : '';
      final extra = AdBlockFilterUpdater().cosmeticRulesForHost(host);
      if (extra.isEmpty) {
        return hostSpecificCss.isEmpty
            ? base
            : '$base\n$hostSpecificCss$downloadProtectionCss\n';
      }

      final safeSelectors = extra.where((s) {
        if (!FilterLineParser.isValidCssSelector(s)) return false;
        final lower = s.toLowerCase();
        if (lower.contains('download') ||
            lower.contains('apk') ||
            lower.contains('file-input') ||
            lower.contains('upload') ||
            lower.contains('getfile') ||
            lower.contains('get-file') ||
            lower.contains('get-link') ||
            lower.contains('direct-link') ||
            lower.contains('dl-') ||
            lower.contains('dl_') ||
            lower.contains('btn-dl') ||
            lower.contains('torrent') ||
            lower.contains('magnet') ||
            lower.contains('media-download')) {
          return false;
        }
        return true;
      }).take(500);

      if (safeSelectors.isEmpty) {
        return hostSpecificCss.isEmpty
            ? base
            : '$base\n$hostSpecificCss$downloadProtectionCss\n';
      }
      final chunkedExtra = _chunkedCssBlocks(safeSelectors);
      return '$base\n$chunkedExtra$hostSpecificCss$downloadProtectionCss\n';
    } catch (e, st) {
      LoggingService.logger('AdBlockerService')
          .warning('Operation failed with fallback', e, st);
      return base;
    }
  }
}
