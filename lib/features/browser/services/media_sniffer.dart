import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';

import '../../../core/services/site_intelligence/site_intelligence_service.dart';
import '../../../core/services/youtube_service.dart';
import '../models/browser_tab.dart';
import 'ad_blocker_service.dart';
import 'browser_detector.dart';

/// Detects downloadable media on browser pages (REFACTOR B extraction from
/// `_BrowserScreenState`).
///
/// Owns all per-tab detection state and runs the media-scan JavaScript on the
/// tab's WebView. It does NOT manage UI: the host screen listens through
/// [onStateChanged] and renders FABs/sheets from the exposed maps.
class MediaSniffer extends ChangeNotifier {
  static final _log = Logger('MediaSniffer');

  /// Hard bounds per tab to prevent unbounded RAM growth on long streaming sessions.
  static const int maxSourcesPerTab = 50;
  static const int maxTrackedUrlsPerTab = 100;
  static const int maxTrackedTabs = 60;

  MediaSniffer({
    required this.isActive,
    required this.containsTab,
    required this.isSnifferEnabled,
    this.onStateChanged,
  });

  /// Whether the host screen is still mounted.
  final bool Function() isActive;

  /// Whether [tab] is still one of the open tabs.
  final bool Function(BrowserTab tab) containsTab;

  /// Whether the media sniffer toggle is enabled.
  final bool Function() isSnifferEnabled;

  /// Notifies the host that detection state changed (triggers setState).
  final VoidCallback? onStateChanged;

  /// tabId -> best single downloadable URL for the page.
  final Map<String, String> detectedDownloadUrls = {};

  /// tabId -> all detected media sources on the page.
  final Map<String, List<Map<String, dynamic>>> detectedMediaSources = {};

  /// tabId -> video count of a detected YouTube playlist.
  final Map<String, int> detectedPlaylistUrls = {};

  /// url -> when YouTube stream detection last failed for it.
  final Map<String, DateTime> ytDetectionFailed = {};

  /// tabId -> whether the DOM media scan failed.
  final Map<String, bool> mediaScanFailed = {};

  /// Per-tab YouTube auth cooldown — prevents one tab's auth suppressing others.
  final Map<String, DateTime> lastYoutubeAuthTimes = {};

  /// tabId -> pending debounce timer for a scheduled scan.
  final Map<String, Timer> mediaScanTimers = {};

  /// tabId -> set of scanned URLs.
  final Map<String, Set<String>> _tabUrls = {};

  /// tabId -> last scanned page URL to clear stale streams upon navigation.
  final Map<String, String> _lastTabPageUrl = {};

  bool _isDisposed = false;

  int get totalDetectedCount =>
      detectedDownloadUrls.length +
      detectedMediaSources.values
          .fold<int>(0, (sum, list) => sum + list.length) +
      detectedPlaylistUrls.length;

  void clearAll() {
    _update(() {
      cancelAllScanTimers();
      detectedDownloadUrls.clear();
      detectedMediaSources.clear();
      detectedPlaylistUrls.clear();
      mediaScanFailed.clear();
      _tabUrls.clear();
      _lastTabPageUrl.clear();
    });
  }

  static bool isYoutubeHost(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    return host == 'youtube.com' ||
        host.endsWith('.youtube.com') ||
        host == 'youtu.be';
  }

  /// Extracts a human-readable quality hint (e.g. `1080p`, `720p`, `4K`, `320kbps`)
  /// from [url] or [label] when available.
  static String? parseQualityHint(String url, {String label = ''}) {
    final combined = '$label $url';
    final resMatch = RegExp(
      r'(?:^|[^\d])(4320p|2160p|1440p|1080p|720p|540p|480p|360p|240p|144p)(?:[^\d]|$)',
      caseSensitive: false,
    ).firstMatch(combined);
    if (resMatch != null) return resMatch.group(1)!.toLowerCase();

    if (RegExp(r'(?:^|[^a-z0-9])(4k|uhd)(?:[^a-z0-9]|$)', caseSensitive: false)
        .hasMatch(combined)) {
      return '4K';
    }

    final bitrateMatch = RegExp(
      r'(?:^|[^\d])(320|256|192|160|128|96|64)\s*k(?:bps)?(?:[^a-z0-9]|$)',
      caseSensitive: false,
    ).firstMatch(combined);
    if (bitrateMatch != null) return '${bitrateMatch.group(1)}kbps';

    return null;
  }

  /// Extracts an estimated byte size from common CDN query parameters (`clen`, `size`, `contentlength`).
  static int? parseSizeHint(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasQuery) return null;
    for (final key in const [
      'clen',
      'contentlength',
      'content_length',
      'size'
    ]) {
      final raw = uri.queryParameters[key];
      if (raw != null) {
        final parsed = int.tryParse(raw);
        if (parsed != null && parsed > 0) return parsed;
      }
    }
    return null;
  }

  static bool _isImageOrChunkUrl(String url) {
    final uri = Uri.tryParse(url);
    final path =
        (uri?.path ?? url.split('?').first.split('#').first).toLowerCase();
    const ignoredExts = [
      '.png',
      '.jpg',
      '.jpeg',
      '.gif',
      '.svg',
      '.webp',
      '.ico',
      '.bmp',
      '.avif',
      '.m4s',
      '.vtt',
      '.srt',
      '.woff',
      '.woff2',
      '.ttf',
      '.css',
      '.js',
      '.html',
      '.htm',
      '.xhtml',
      '.php',
      '.asp',
      '.aspx',
      '.jsp',
      '.json',
      '.xml',
    ];
    if (ignoredExts.any(path.endsWith)) return true;

    // Filter individual HLS transport stream segments (.ts) so live streams
    // don't flood the picker with hundreds of 2-second chunks instead of the .m3u8 manifest.
    if (path.endsWith('.ts')) return true;

    return false;
  }

  static String _inferMediaType(String url,
      {String mime = '', String label = ''}) {
    final lUrl = url.toLowerCase();
    final lMime = mime.toLowerCase();
    final lLabel = label.toLowerCase();
    if (lUrl.contains('.m3u8') ||
        lUrl.contains('.mpd') ||
        lMime.contains('mpegurl') ||
        lMime.contains('dash+xml') ||
        lLabel.contains('hls') ||
        lLabel.contains('dash')) {
      return 'stream';
    }
    if (lMime.startsWith('audio/') ||
        lLabel.contains('audio') ||
        lUrl.contains('.mp3') ||
        lUrl.contains('.m4a') ||
        lUrl.contains('.aac') ||
        lUrl.contains('.flac') ||
        lUrl.contains('.ogg') ||
        lUrl.contains('.opus') ||
        lUrl.contains('.wav')) {
      return 'audio';
    }
    return 'video';
  }

  static String _buildDefaultLabel(String url, {String mime = ''}) {
    final lower = url.toLowerCase();
    final lowerMime = mime.toLowerCase();
    String base;
    if (lower.contains('.m3u8') || lowerMime.contains('mpegurl')) {
      base = 'HLS Adaptive Stream';
    } else if (lower.contains('.mpd') || lowerMime.contains('dash+xml')) {
      base = 'DASH Adaptive Stream';
    } else if (lower.contains('.mp4') || lowerMime == 'video/mp4') {
      base = 'MP4 Video';
    } else if (lower.contains('.mkv')) {
      base = 'MKV Video';
    } else if (lower.contains('.webm') || lowerMime == 'video/webm') {
      base = 'WebM Video';
    } else if (lower.contains('.mp3') ||
        lower.contains('.m4a') ||
        lower.contains('.aac') ||
        lower.contains('.flac') ||
        lower.contains('.ogg') ||
        lower.contains('.opus') ||
        lower.contains('.wav') ||
        lowerMime.startsWith('audio/')) {
      base = 'Audio Stream';
    } else {
      base = 'Media Stream';
    }
    final quality = parseQualityHint(url);
    if (quality != null &&
        !base.toLowerCase().contains(quality.toLowerCase())) {
      return '$base ($quality)';
    }
    return base;
  }

  void _enforceTabCap(String tabId) {
    final list = detectedMediaSources[tabId];
    if (list != null && list.length > maxSourcesPerTab) {
      list.removeRange(0, list.length - maxSourcesPerTab);
    }
    final trackedTabIds = <String>{
      ...detectedMediaSources.keys,
      ...detectedDownloadUrls.keys,
      ..._tabUrls.keys,
      ...mediaScanFailed.keys,
    };
    while (trackedTabIds.length > maxTrackedTabs) {
      final oldestTab = trackedTabIds.firstWhere(
        (k) => k != tabId,
        orElse: () => '',
      );
      if (oldestTab.isEmpty) break;
      trackedTabIds.remove(oldestTab);
      cleanupTab(oldestTab);
    }
  }

  /// Mutates detection state and notifies the host, mirroring the original
  /// `setState(() {...})` calls.
  void _update(VoidCallback fn) {
    fn();
    if (_isDisposed) return;
    notifyListeners();
    onStateChanged?.call();
  }

  /// Removes all per-tab state when a tab is closed or navigated away.
  /// Call this from every tab-close path to prevent unbounded map growth.
  void cleanupTab(String tabId) {
    mediaScanTimers[tabId]?.cancel();
    mediaScanTimers.remove(tabId);
    detectedDownloadUrls.remove(tabId);
    detectedMediaSources.remove(tabId);
    detectedPlaylistUrls.remove(tabId);
    lastYoutubeAuthTimes.remove(tabId);
    mediaScanFailed.remove(tabId);
    _lastTabPageUrl.remove(tabId);

    final urls = _tabUrls.remove(tabId);
    if (urls != null) {
      for (final u in urls) {
        ytDetectionFailed.remove(u);
      }
    }

    // Evict expired entries older than 10 minutes or if exceeding 200 entries
    final now = DateTime.now();
    ytDetectionFailed.removeWhere(
      (url, timestamp) =>
          now.difference(timestamp) > const Duration(minutes: 10),
    );
    if (ytDetectionFailed.length > 200) {
      final sortedKeys = ytDetectionFailed.keys.toList()
        ..sort(
            (a, b) => ytDetectionFailed[a]!.compareTo(ytDetectionFailed[b]!));
      final toRemoveCount = ytDetectionFailed.length - 200;
      for (int i = 0; i < toRemoveCount; i++) {
        ytDetectionFailed.remove(sortedKeys[i]);
      }
    }
  }

  /// Cancels all scheduled media scan timers.
  void cancelAllScanTimers() {
    for (final timer in mediaScanTimers.values) {
      timer.cancel();
    }
    mediaScanTimers.clear();
  }

  /// Schedules a debounced media scan for the given tab.
  void scheduleScan(BrowserTab tab, {List<BrowserTab>? tabs}) {
    if (_isDisposed) return;
    mediaScanTimers[tab.id]?.cancel();
    // Prevent using media sniffer on YouTube — always delegate to backend extraction
    if (isYoutubeHost(tab.url) || YoutubeService.isYoutubeUrl(tab.url)) {
      mediaScanTimers.remove(tab.id);
      _update(() {
        detectedMediaSources.remove(tab.id);
        detectedDownloadUrls.remove(tab.id);
        detectedPlaylistUrls.remove(tab.id);
        mediaScanFailed.remove(tab.id);
      });
      return;
    }
    mediaScanTimers[tab.id] = Timer(const Duration(milliseconds: 800), () {
      mediaScanTimers.remove(tab.id);
      if (_isDisposed) return;
      scanPageMedia(tab, tabs: tabs ?? [tab], pruneStale: tabs != null);
    });
  }

  /// Cancels all pending scan timers and clears detection state.
  @override
  void dispose() {
    _isDisposed = true;
    for (final timer in mediaScanTimers.values) {
      timer.cancel();
    }
    mediaScanTimers.clear();
    detectedDownloadUrls.clear();
    detectedMediaSources.clear();
    detectedPlaylistUrls.clear();
    ytDetectionFailed.clear();
    mediaScanFailed.clear();
    lastYoutubeAuthTimes.clear();
    _tabUrls.clear();
    _lastTabPageUrl.clear();
    super.dispose();
  }

  Future<void> scanPageMedia(
    BrowserTab tab, {
    required List<BrowserTab> tabs,
    bool pruneStale = true,
  }) async {
    if (_isDisposed ||
        !isActive() ||
        !containsTab(tab) ||
        tab.isHome ||
        !isSnifferEnabled()) {
      return;
    }
    mediaScanFailed.remove(tab.id);
    final scannedUrl = tab.url;

    // Prevent using media sniffer on YouTube — always delegate to backend extraction
    if (isYoutubeHost(scannedUrl) || YoutubeService.isYoutubeUrl(scannedUrl)) {
      _update(() {
        detectedMediaSources.remove(tab.id);
        detectedDownloadUrls.remove(tab.id);
        detectedPlaylistUrls.remove(tab.id);
        mediaScanFailed.remove(tab.id);
      });
      return;
    }

    final trackedUrls = _tabUrls.putIfAbsent(tab.id, () => <String>{});
    if (trackedUrls.length >= maxTrackedUrlsPerTab) {
      trackedUrls.remove(trackedUrls.first);
    }
    trackedUrls.add(scannedUrl);

    final previousPageUrl = _lastTabPageUrl[tab.id];
    final pageChanged =
        previousPageUrl != null && previousPageUrl != scannedUrl;
    _lastTabPageUrl[tab.id] = scannedUrl;

    // FIX-INTEL: Check for known streaming sites for specialized sniffing
    final analysis = SiteIntelligenceService().analyzeUrl(scannedUrl);
    final isSpecialized = analysis.siteType == SiteType.videoStreaming ||
        analysis.siteType == SiteType.audioStreaming;
    if (isSpecialized) {
      _log.fine(
          'Specialized media sniffing active for ${analysis.profile?.displayName ?? scannedUrl}');
    }

    if (pruneStale) {
      final activeIds = tabs.map((t) => t.id).toSet();
      final staleKeys = detectedMediaSources.keys
          .where((key) => !activeIds.contains(key))
          .toList();
      for (final key in staleKeys) {
        detectedMediaSources.remove(key);
        detectedDownloadUrls.remove(key);
        detectedPlaylistUrls.remove(key);
        mediaScanFailed.remove(key);
        lastYoutubeAuthTimes.remove(key);
        _lastTabPageUrl.remove(key);
        _tabUrls.remove(key);
      }
    }

    try {
      final result = await tab.controller?.evaluateJavascript(source: '''
(function() {
  function resolveUrl(raw) {
    if (!raw || typeof raw !== 'string') return '';
    var trimmed = raw.trim();
    if (!trimmed || trimmed.indexOf('blob:') === 0 || trimmed.indexOf('data:') === 0 || trimmed.indexOf('javascript:') === 0) {
      return '';
    }
    try {
      return new URL(trimmed, window.location.href).href;
    } catch (e) {
      return trimmed;
    }
  }

  var hasMediaTags = document.querySelector('video, audio, iframe, [data-src], [data-video-src]');
  var hasPerf = false;
  try {
    var res = window.performance.getEntriesByType('resource');
    for (var k = 0; k < res.length; k++) {
      var n = res[k].name ? res[k].name.toLowerCase() : '';
      if (n && (n.indexOf('.m3u8') !== -1 || n.indexOf('.mpd') !== -1 || n.indexOf('.mp4') !== -1 || n.indexOf('.webm') !== -1 || n.indexOf('.mp3') !== -1 || n.indexOf('.m4a') !== -1)) {
        hasPerf = true;
        break;
      }
    }
  } catch(e) {}
  if (!hasMediaTags && !hasPerf) return '[]';

  var seen = Object.create(null);
  var sources = [];
  function pushSource(rawSrc, label, extra) {
    var resolved = resolveUrl(rawSrc);
    if (!resolved || seen[resolved]) return;
    seen[resolved] = true;
    var item = { src: resolved, label: label };
    if (extra) {
      if (extra.quality) item.quality = extra.quality;
      if (extra.size && extra.size > 0) item.size = extra.size;
      if (extra.mime) item.mime = extra.mime;
      if (extra.type) item.type = extra.type;
    }
    sources.push(item);
  }

  var videos = document.getElementsByTagName('video');
  for (var i = 0; i < videos.length; i++) {
    var v = videos[i];
    var vQuality = v.videoHeight > 0 ? (v.videoHeight + 'p') : '';
    var vSrc = v.currentSrc || v.src;
    if (vSrc && vSrc.trim() !== '') {
      var lSrc = vSrc.toLowerCase();
      var type = lSrc.indexOf('.m3u8') !== -1 ? 'HLS Stream' : (lSrc.indexOf('.mpd') !== -1 ? 'DASH Stream' : (vQuality ? 'Video (' + vQuality + ')' : 'Video Stream'));
      pushSource(vSrc, type, { quality: vQuality, type: (lSrc.indexOf('.m3u8') !== -1 || lSrc.indexOf('.mpd') !== -1) ? 'stream' : 'video' });
    }
    var childSources = v.getElementsByTagName('source');
    for (var j = 0; j < childSources.length; j++) {
      var s = childSources[j];
      var rawS = s.src || s.getAttribute('src') || s.getAttribute('data-src');
      if (rawS && rawS.trim() !== '') {
        var ls = rawS.toLowerCase();
        var sQual = s.getAttribute('res') || s.getAttribute('size') || s.getAttribute('data-quality') || '';
        var sMime = s.getAttribute('type') || '';
        var stype = ls.indexOf('.m3u8') !== -1 ? 'HLS Source' : (ls.indexOf('.mpd') !== -1 ? 'DASH Source' : (s.getAttribute('label') || (sQual ? sQual + 'p' : 'Source ' + (j + 1))));
        pushSource(rawS, stype, { quality: sQual, mime: sMime, type: 'video' });
      }
    }
  }

  var audios = document.getElementsByTagName('audio');
  for (var i = 0; i < audios.length; i++) {
    var a = audios[i];
    var aSrc = a.currentSrc || a.src;
    if (aSrc && aSrc.trim() !== '') {
      pushSource(aSrc, 'Audio Stream', { type: 'audio' });
    }
    var aSources = a.getElementsByTagName('source');
    for (var j = 0; j < aSources.length; j++) {
      var as = aSources[j];
      var rawAs = as.src || as.getAttribute('src');
      if (rawAs && rawAs.trim() !== '') {
        pushSource(rawAs, as.getAttribute('label') || 'Audio Source ' + (j + 1), { mime: as.getAttribute('type') || '', type: 'audio' });
      }
    }
  }

  var lazyVideos = document.querySelectorAll('[data-src],[data-video-src]');
  for (var i = 0; i < lazyVideos.length; i++) {
    var src = lazyVideos[i].getAttribute('data-video-src') || lazyVideos[i].getAttribute('data-src');
    if (src && src.trim() !== '') {
      var lLazy = src.toLowerCase();
      if (lLazy.indexOf('.mp4') !== -1 || lLazy.indexOf('.webm') !== -1 || lLazy.indexOf('.mkv') !== -1 || lLazy.indexOf('.m3u8') !== -1 || lLazy.indexOf('.mpd') !== -1) {
        var label = lLazy.indexOf('.m3u8') !== -1 ? 'HLS Stream (Lazy)' : (lLazy.indexOf('.mpd') !== -1 ? 'DASH Stream (Lazy)' : 'Lazy Video');
        pushSource(src, label, { type: (lLazy.indexOf('.m3u8') !== -1 || lLazy.indexOf('.mpd') !== -1) ? 'stream' : 'video' });
      }
    }
  }

  var iframes = document.getElementsByTagName('iframe');
  for (var i = 0; i < iframes.length; i++) {
    var src = iframes[i].src;
    if (src && src.trim() !== '') {
      var lIf = src.toLowerCase();
      if (lIf.indexOf('.mp4') !== -1 || lIf.indexOf('.m3u8') !== -1 || lIf.indexOf('.mpd') !== -1) {
        pushSource(src, 'Embedded Media', { type: 'video' });
      }
    }
  }

  try {
    var resources = window.performance.getEntriesByType('resource');
    var startEntry = Math.max(0, resources.length - 200);
    for (var r = startEntry; r < resources.length; r++) {
      var entry = resources[r];
      var rUrl = entry.name || '';
      var lr = rUrl.toLowerCase();
      if (rUrl && (lr.indexOf('.m3u8') !== -1 || lr.indexOf('.mpd') !== -1 || lr.indexOf('.mp4') !== -1 || lr.indexOf('.webm') !== -1 || lr.indexOf('.mp3') !== -1 || lr.indexOf('.m4a') !== -1)) {
        var label = lr.indexOf('.m3u8') !== -1 ? 'HLS Manifest (Network)' : (lr.indexOf('.mpd') !== -1 ? 'DASH Manifest (Network)' : 'Network Media');
        var byteSize = entry.encodedBodySize || entry.transferSize || 0;
        pushSource(rUrl, label, { size: byteSize });
      }
    }
  } catch(e) {}
  return JSON.stringify(sources);
})();
''').catchError((_) => null).timeout(const Duration(seconds: 8));
      if (_isDisposed || !isActive() || !containsTab(tab)) return;
      if (tab.url != scannedUrl) return;

      if (result is String && result.isNotEmpty && result != 'null') {
        var cleanResult = result;
        if (cleanResult.startsWith('"') && cleanResult.endsWith('"')) {
          try {
            cleanResult = jsonDecode(cleanResult);
          } catch (e, st) {
            Logger('media_sniffer')
                .warning('[media_sniffer] operation failed', e, st);
            if (cleanResult.length > 2) {
              cleanResult = cleanResult.substring(1, cleanResult.length - 1);
            }
          }
        }
        final decoded = jsonDecode(cleanResult);
        if (decoded is! List) return;
        final List<dynamic> parsed = decoded;
        final seenUrls = <String>{};
        final safeSources = <Map<String, dynamic>>[];

        // Preserve any streams already captured via real-time network hooks for this same URL
        if (!pageChanged) {
          final existing = detectedMediaSources[tab.id];
          if (existing != null) {
            for (final item in existing) {
              final existingSrc = (item['src'] as String?)?.trim() ?? '';
              if (existingSrc.isNotEmpty && seenUrls.add(existingSrc)) {
                safeSources.add(Map<String, dynamic>.from(item));
              }
            }
          }
        }

        for (final raw in parsed) {
          if (raw is! Map) continue;
          final src = (raw['src'] as String?)?.trim() ?? '';
          if (src.isEmpty || _isImageOrChunkUrl(src)) continue;
          final uri = Uri.tryParse(src);
          if (uri == null ||
              (uri.scheme != 'http' && uri.scheme != 'https') ||
              uri.host.isEmpty) {
            continue;
          }
          if (!seenUrls.add(src)) continue;

          final rawLabel = (raw['label'] as String?)?.trim() ?? '';
          final mime = (raw['mime'] as String?)?.trim() ?? '';
          final quality = (raw['quality'] as String?)?.trim().isNotEmpty == true
              ? (raw['quality'] as String).trim()
              : parseQualityHint(src, label: rawLabel);
          final size = (raw['size'] is num && (raw['size'] as num) > 0)
              ? (raw['size'] as num).toInt()
              : parseSizeHint(src);
          final effectiveLabel = rawLabel.isNotEmpty
              ? rawLabel
              : _buildDefaultLabel(src, mime: mime);

          safeSources.add({
            'src': src,
            'label': effectiveLabel,
            'type': (raw['type'] as String?) ??
                _inferMediaType(src, mime: mime, label: effectiveLabel),
            if (mime.isNotEmpty) 'mime': mime,
            if (quality != null && quality.isNotEmpty) 'quality': quality,
            if (size != null && size > 0) 'size': size,
          });
        }

        if (safeSources.isNotEmpty) {
          _update(() {
            if (safeSources.length > maxSourcesPerTab) {
              detectedMediaSources[tab.id] =
                  safeSources.sublist(safeSources.length - maxSourcesPerTab);
            } else {
              detectedMediaSources[tab.id] = safeSources;
            }
            if (detectedDownloadUrls[tab.id] == null || pageChanged) {
              // Prefer non-ad master manifests & CDN media over ad/variant playlists.
              Map<String, dynamic> best = safeSources.first;
              int bestScore = scoreMediaCandidate(best['src'] as String? ?? '');
              for (final e in safeSources.skip(1)) {
                final src = e['src'] as String? ?? '';
                final s = scoreMediaCandidate(src);
                if (s > bestScore) {
                  best = e;
                  bestScore = s;
                }
              }
              if (bestScore >= 0) {
                detectedDownloadUrls[tab.id] = best['src'] as String;
              }
            }
          });
        }
      }
    } on TimeoutException {
      _log.warning(
          '[DMX Browser] Media scan JS injection timed out for tab ${tab.id}');
      if (!_isDisposed && isActive() && containsTab(tab)) {
        _update(() {
          mediaScanFailed[tab.id] = true;
        });
      }
    } catch (e) {
      if (e is MissingPluginException) return;
      _log.warning('[DMX Browser] Failed to run media scan JavaScript: $e');
      if (!_isDisposed && isActive() && containsTab(tab)) {
        _update(() {
          mediaScanFailed[tab.id] = true;
        });
      }
    }
  }

  /// Scores a detected media URL so master playlists and real video streams
  /// outrank ad URLs and secondary chunklist/variant playlists.
  static int scoreMediaCandidate(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return -1000;
    if (AdBlockerService.instance.shouldBlockUrl(trimmed)) return -100;
    final lower = trimmed.toLowerCase();
    final isManifest = lower.contains('.m3u8') || lower.contains('.mpd');
    if (isManifest) {
      final isVariant = lower.contains('chunklist') ||
          lower.contains('variant') ||
          lower.contains('audio_only') ||
          lower.contains('subtitle') ||
          lower.contains('/ads/') ||
          lower.contains('preroll') ||
          lower.contains('midroll');
      if (isVariant) return 20;
      final isMaster = lower.contains('master') ||
          lower.contains('index.m3u8') ||
          lower.contains('playlist.m3u8');
      return isMaster ? 100 : 80;
    }
    if (BrowserDetector.isCdnMediaUrl(trimmed)) return 60;
    return 10;
  }

  /// Records a media source detected via real-time JS hook or network interception (1DM parity).
  void recordDetectedMedia(
    String tabId, {
    required String url,
    String mime = '',
    String label = '',
    String pageTitle = '',
    String pageUrl = '',
    Map<String, String>? headers,
    int? size,
  }) {
    if (_isDisposed || !isActive() || !isSnifferEnabled()) return;
    final trimmedUrl = url.trim();
    if (trimmedUrl.isEmpty) return;

    // Filter out non-HTTP downloadable schemes (blob:, data:, javascript:, about:)
    // so un-downloadable in-memory blob URLs never poison detectedDownloadUrls.
    final lower = trimmedUrl.toLowerCase();
    if (lower.startsWith('data:') ||
        lower.startsWith('javascript:') ||
        lower.startsWith('about:') ||
        lower.startsWith('blob:')) {
      return;
    }

    final lowerMime = mime.toLowerCase().trim();
    if (lowerMime.startsWith('text/html') ||
        lowerMime.startsWith('application/xhtml+xml') ||
        lowerMime.startsWith('application/json') ||
        lowerMime.startsWith('text/css') ||
        lowerMime.startsWith('text/javascript') ||
        lowerMime.startsWith('application/javascript')) {
      return;
    }

    if (_isImageOrChunkUrl(trimmedUrl)) {
      return;
    }

    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return;
    }

    if (isYoutubeHost(trimmedUrl) || YoutubeService.isYoutubeUrl(trimmedUrl)) {
      return;
    }

    _update(() {
      final currentList = detectedMediaSources.putIfAbsent(
        tabId,
        () => <Map<String, dynamic>>[],
      );
      final alreadyExists =
          currentList.any((item) => item['src'] == trimmedUrl);
      if (!alreadyExists) {
        final effectiveLabel = label.trim().isNotEmpty
            ? label.trim()
            : _buildDefaultLabel(trimmedUrl, mime: mime);
        final quality = parseQualityHint(trimmedUrl, label: effectiveLabel);
        final resolvedSize = size ?? parseSizeHint(trimmedUrl);
        final trimmedPageUrl = pageUrl.trim();
        currentList.add({
          'src': trimmedUrl,
          'label': effectiveLabel,
          'type':
              _inferMediaType(trimmedUrl, mime: mime, label: effectiveLabel),
          'mime': mime,
          'title': pageTitle,
          if (trimmedPageUrl.isNotEmpty) 'pageUrl': trimmedPageUrl,
          if (headers != null && headers.isNotEmpty) 'headers': headers,
          if (quality != null && quality.isNotEmpty) 'quality': quality,
          if (resolvedSize != null && resolvedSize > 0) 'size': resolvedSize,
          'timestamp': DateTime.now().millisecondsSinceEpoch,
        });
        _enforceTabCap(tabId);

        final currentBest = detectedDownloadUrls[tabId];
        final newScore = scoreMediaCandidate(trimmedUrl);
        if (currentBest == null) {
          if (newScore >= 0) {
            detectedDownloadUrls[tabId] = trimmedUrl;
          }
        } else if (newScore > scoreMediaCandidate(currentBest)) {
          detectedDownloadUrls[tabId] = trimmedUrl;
        }
      }
    });
  }
}
