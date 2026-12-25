import 'package:logging/logging.dart';
import '../../../core/services/site_intelligence/site_intelligence_service.dart';

enum DetectedMediaKind {
  video,
  audio,
  image,
  document,
  archive,
  executable,
  torrent,
  magnet,
  // Fix #16: Streaming manifests (HLS/DASH) should be played in the browser,
  // not downloaded automatically on navigation.
  stream,
  unknown
}

enum DetectionConfidence { high, low }

class DetectedMedia {
  final DetectedMediaKind kind;
  final String url;
  final String? suggestedFileName;
  final DetectionConfidence confidence;

  const DetectedMedia({
    required this.kind,
    required this.url,
    this.suggestedFileName,
    this.confidence = DetectionConfidence.high,
  });

  bool get isPathBased => confidence == DetectionConfidence.high;
}

class BrowserDetector {
  static const Set<String> _nonDownloadableSchemes = {
    'blob',
    'data',
    'javascript',
    'vbscript',
    'about',
    'intent',
    'market',
    'tel',
    'mailto',
    'sms',
    'chrome',
    'dmx',
  };

  /// Web page and web asset extensions that must never be treated as
  /// downloadable files based on URL heuristics alone.
  static const Set<String> _webPageExtensions = {
    '.html',
    '.htm',
    '.shtml',
    '.xhtml',
    '.php',
    '.jsp',
    '.asp',
    '.aspx',
    '.cfm',
    '.cgi',
    '.js',
    '.mjs',
    '.cjs',
    '.css',
    '.json',
    '.xml',
    '.rss',
    '.atom',
    '.yaml',
    '.yml',
    '.md',
    '.map',
    '.woff',
    '.woff2',
    '.ttf',
    '.otf',
    '.ico',
  };

  static const Set<String> _queryFileKeys = {
    'filename',
    'file',
    'download',
    'name',
    'attachment',
  };

  static const Map<String, DetectedMediaKind> _extensionMap = {
    '.mp4': DetectedMediaKind.video,
    '.mkv': DetectedMediaKind.video,
    '.avi': DetectedMediaKind.video,
    '.mov': DetectedMediaKind.video,
    '.webm': DetectedMediaKind.video,
    '.flv': DetectedMediaKind.video,
    '.m4v': DetectedMediaKind.video,
    '.3gp': DetectedMediaKind.video,
    '.wmv': DetectedMediaKind.video,
    // Fix #16: HLS and DASH manifests are streaming formats — browsers can
    // play them natively. Classifying them as video caused them to be
    // intercepted as downloads instead of being played in the WebView.
    '.m3u8': DetectedMediaKind.stream,
    '.mpd': DetectedMediaKind.stream,
    '.mp3': DetectedMediaKind.audio,
    '.wav': DetectedMediaKind.audio,
    '.flac': DetectedMediaKind.audio,
    '.m4a': DetectedMediaKind.audio,
    '.ogg': DetectedMediaKind.audio,
    '.opus': DetectedMediaKind.audio,
    '.aac': DetectedMediaKind.audio,
    '.jpg': DetectedMediaKind.image,
    '.jpeg': DetectedMediaKind.image,
    '.png': DetectedMediaKind.image,
    '.gif': DetectedMediaKind.image,
    '.webp': DetectedMediaKind.image,
    '.bmp': DetectedMediaKind.image,
    '.svg': DetectedMediaKind.image,
    '.pdf': DetectedMediaKind.document,
    '.docx': DetectedMediaKind.document,
    '.doc': DetectedMediaKind.document,
    '.xlsx': DetectedMediaKind.document,
    '.xls': DetectedMediaKind.document,
    '.pptx': DetectedMediaKind.document,
    '.ppt': DetectedMediaKind.document,
    '.txt': DetectedMediaKind.document,
    '.epub': DetectedMediaKind.document,
    '.csv': DetectedMediaKind.document,
    '.zip': DetectedMediaKind.archive,
    '.rar': DetectedMediaKind.archive,
    '.7z': DetectedMediaKind.archive,
    '.tar': DetectedMediaKind.archive,
    '.tgz': DetectedMediaKind.archive,
    '.gz': DetectedMediaKind.archive,
    '.iso': DetectedMediaKind.archive,
    '.xz': DetectedMediaKind.archive,
    '.bz2': DetectedMediaKind.archive,
    '.zst': DetectedMediaKind.archive,
    '.dlc': DetectedMediaKind.archive,
    '.apk': DetectedMediaKind.executable,
    '.xapk': DetectedMediaKind.executable,
    '.apks': DetectedMediaKind.executable,
    '.apkm': DetectedMediaKind.executable,
    '.obb': DetectedMediaKind.archive,
    '.exe': DetectedMediaKind.executable,
    '.dmg': DetectedMediaKind.executable,
    '.pkg': DetectedMediaKind.executable,
    '.deb': DetectedMediaKind.executable,
    '.rpm': DetectedMediaKind.executable,
    '.msi': DetectedMediaKind.executable,
    '.appimage': DetectedMediaKind.executable,
    '.jar': DetectedMediaKind.executable,
    '.torrent': DetectedMediaKind.torrent,
  };

  /// Content-type patterns that indicate downloadable media or streams.
  static const Map<String, DetectedMediaKind> _contentTypeMap = {
    'application/vnd.apple.mpegurl': DetectedMediaKind.stream,
    'application/x-mpegurl': DetectedMediaKind.stream,
    'audio/mpegurl': DetectedMediaKind.stream,
    'audio/x-mpegurl': DetectedMediaKind.stream,
    'application/dash+xml': DetectedMediaKind.stream,
    'video/': DetectedMediaKind.video,
    'audio/': DetectedMediaKind.audio,
    'image/': DetectedMediaKind.image,
    'application/pdf': DetectedMediaKind.document,
    'application/epub+zip': DetectedMediaKind.document,
    'application/zip': DetectedMediaKind.archive,
    'application/x-rar': DetectedMediaKind.archive,
    'application/vnd.rar': DetectedMediaKind.archive,
    'application/x-7z': DetectedMediaKind.archive,
    'application/gzip': DetectedMediaKind.archive,
    'application/x-gzip': DetectedMediaKind.archive,
    'application/x-bzip2': DetectedMediaKind.archive,
    'application/x-xz': DetectedMediaKind.archive,
    'application/x-tar': DetectedMediaKind.archive,
    'application/vnd.android.package-archive': DetectedMediaKind.executable,
    'application/x-msdownload': DetectedMediaKind.executable,
    'application/x-bittorrent': DetectedMediaKind.torrent,
    'application/octet-stream': DetectedMediaKind.unknown,
  };

  /// Detect media kind from a Content-Type header value.
  static DetectedMediaKind? detectFromContentType(String contentType) {
    final lower = contentType.toLowerCase().trim();
    if (lower.isEmpty) return null;
    for (final entry in _contentTypeMap.entries) {
      if (lower.startsWith(entry.key)) return entry.value;
    }
    return null;
  }

  // CDN URL patterns that often serve media without file extensions
  static const List<String> _cdnMediaPatterns = [
    'googlevideo.com',
    'fbcdn.net',
    'cdninstagram.com',
    'twimg.com',
    'akamaized.net',
  ];

  // Check if URL matches a known CDN media pattern
  static bool isCdnMediaUrl(String url) {
    final lower = url.toLowerCase();
    return _cdnMediaPatterns.any((pattern) => lower.contains(pattern));
  }

  static bool _matchesManifestToken(String pathAndQuery, String ext) {
    final idx = pathAndQuery.indexOf(ext);
    if (idx == -1) return false;
    final afterIdx = idx + ext.length;
    if (afterIdx >= pathAndQuery.length) return true;
    final nextChar = pathAndQuery[afterIdx];
    return nextChar == '?' ||
        nextChar == '&' ||
        nextChar == '#' ||
        nextChar == '/';
  }

  /// Returns `true` when [uri] is a known HTML landing, viewer, or repository
  /// web page (e.g. GitHub `/blob/`, Wikipedia `File:`, Google Drive `/view`,
  /// MediaFire `/file/.../file`, SourceForge `/download`, Dropbox `dl=0`) that
  /// should be opened in the browser rather than intercepted as a binary file.
  static bool isKnownLandingOrViewerPage(Uri uri) {
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();

    // Code hosting web viewers (allow /releases/download/, /archive/, /raw/)
    if (host == 'github.com' || host == 'www.github.com') {
      if (path.contains('/releases/download/') ||
          path.contains('/releases/latest/download/') ||
          path.contains('/archive/') ||
          path.contains('/raw/')) {
        return false;
      }
      return true;
    }
    if (host == 'gitlab.com' || host == 'www.gitlab.com') {
      if (path.contains('/-/blob/') ||
          path.contains('/-/tree/') ||
          path.contains('/-/issues/') ||
          path.contains('/-/merge_requests/')) {
        return true;
      }
    }
    if (host == 'bitbucket.org' || host == 'www.bitbucket.org') {
      if (path.contains('/src/')) return true;
    }

    // Wiki file description pages (e.g. /wiki/File:Example.png)
    if (host.endsWith('wikipedia.org') || host.endsWith('wikimedia.org')) {
      if (path.startsWith('/wiki/')) return true;
    }

    // Cloud storage viewer / landing pages
    if (host == 'drive.google.com') {
      if (path.contains('/file/d/') ||
          path.contains('/drive/folders/') ||
          path == '/open') {
        return true;
      }
    }
    if (host == 'docs.google.com') {
      if (!path.contains('/export')) return true;
    }
    if (host == 'dropbox.com' || host == 'www.dropbox.com') {
      final dl = uri.queryParameters['dl']?.toLowerCase();
      final raw = uri.queryParameters['raw']?.toLowerCase();
      if (dl != '1' && raw != '1') return true;
    }
    if (host == '1drv.ms' ||
        host == 'onedrive.live.com' ||
        host == 'sharepoint.com' ||
        host.endsWith('.sharepoint.com')) {
      final dl = uri.queryParameters['download']?.toLowerCase();
      if (dl != '1' && !path.contains('/download.aspx')) return true;
    }
    if (host == 'mediafire.com' || host == 'www.mediafire.com') {
      // Actual binary downloads come from download*.mediafire.com
      if (path.startsWith('/file/') || path.startsWith('/folder/')) {
        return true;
      }
    }
    if (host == 'mega.nz' || host == 'www.mega.nz') {
      return true;
    }

    // Software download portals whose main site pages are HTML landing pages
    if (host == 'sourceforge.net' || host == 'www.sourceforge.net') {
      if (path.startsWith('/projects/')) return true;
    }
    if (host == 'apkpure.com' ||
        host == 'www.apkpure.com' ||
        host == 'apkpure.net' ||
        host == 'www.apkpure.net' ||
        host == 'apkmirror.com' ||
        host == 'www.apkmirror.com' ||
        host == 'uptodown.com' ||
        host.endsWith('.uptodown.com') ||
        host == 'a2zapk.io' ||
        host == 'www.a2zapk.io' ||
        host == 'a2zapk.dev' ||
        host == 'www.a2zapk.dev' ||
        host == 'a2zapk.com' ||
        host == 'www.a2zapk.com' ||
        host == 'a2zapk.co' ||
        host == 'www.a2zapk.co' ||
        host == 'liteapks.com' ||
        host == 'www.liteapks.com') {
      // Direct APK binaries are served from dedicated CDN hosts (e.g. d.apkpure.com)
      final hasDirectBinaryExt = _extensionMap.keys.any(
        (ext) =>
            path.endsWith(ext) &&
            (_extensionMap[ext] == DetectedMediaKind.executable ||
                _extensionMap[ext] == DetectedMediaKind.archive),
      );
      if (!hasDirectBinaryExt) return true;
    }

    return false;
  }

  static DetectedMedia? detect(String url) {
    final trimmedUrl = url.trim();
    if (trimmedUrl.isEmpty) return null;
    final lower = trimmedUrl.toLowerCase();

    if (lower.startsWith('magnet:')) {
      return DetectedMedia(kind: DetectedMediaKind.magnet, url: trimmedUrl);
    }

    final colonIdx = lower.indexOf(':');
    if (colonIdx > 0) {
      final scheme = lower.substring(0, colonIdx);
      if (_nonDownloadableSchemes.contains(scheme)) {
        return null;
      }
    }

    final uri = Uri.tryParse(trimmedUrl);
    if (uri != null &&
        uri.hasScheme &&
        _nonDownloadableSchemes.contains(uri.scheme.toLowerCase())) {
      return null;
    }

    // Match .m3u8 / .mpd strictly in path/query, never in hostname (e.g. www.mpd.org).
    final pathAndQuery = uri != null
        ? '${uri.path.toLowerCase()}${uri.hasQuery ? '?${uri.query.toLowerCase()}' : ''}'
        : lower;
    if (_matchesManifestToken(pathAndQuery, '.m3u8') ||
        _matchesManifestToken(pathAndQuery, '.mpd')) {
      final isHls = _matchesManifestToken(pathAndQuery, '.m3u8');
      return DetectedMedia(
        kind: DetectedMediaKind.stream,
        url: trimmedUrl,
        suggestedFileName: _suggestName(trimmedUrl, isHls ? '.m3u8' : '.mpd'),
        confidence: DetectionConfidence.high,
      );
    }

    if (uri == null) return null;

    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();
    final cleanPath = path.split('?').first.split('#').first.trim();

    // Known torrent cache mirrors (e.g. torrage.info/torrent.php?h=...,
    // btcache.me/torrent/<HASH>, watercache.nanobytes.org/get/<HASH>) and
    // extensionless portal torrent routes (e.g. yts.mx/torrent/download/<HASH>)
    // serve `.torrent` files directly even when ending in `.php` or no extension.
    final isTorrentCacheUrl = (host == 'itorrents.org' ||
            host.endsWith('.itorrents.org') ||
            host == 'torrage.info' ||
            host.endsWith('.torrage.info') ||
            host == 'btcache.me' ||
            host.endsWith('.btcache.me') ||
            host == 'watercache.nanobytes.org' ||
            host == 'zoink.ch' ||
            host.endsWith('.zoink.ch') ||
            host == 'torcache.net' ||
            host.endsWith('.torcache.net')) &&
        (cleanPath.contains('/torrent') ||
            cleanPath.contains('/get/') ||
            uri.queryParameters.containsKey('h'));
    if (isTorrentCacheUrl ||
        cleanPath.contains('/torrent/download/') ||
        cleanPath.endsWith('/torrent.php')) {
      return DetectedMedia(
        kind: DetectedMediaKind.torrent,
        url: trimmedUrl,
        suggestedFileName: _suggestName(trimmedUrl, '.torrent'),
        confidence: DetectionConfidence.high,
      );
    }

    // Known web page / static web asset extensions are never direct downloads.
    if (_webPageExtensions.any(cleanPath.endsWith)) {
      return null;
    }

    // Known HTML landing / viewer pages (GitHub /blob/, Wikipedia File:,
    // Google Drive /view, MediaFire /file/, SourceForge /download, etc.)
    // must open in the browser instead of triggering download heuristics.
    if (isKnownLandingOrViewerPage(uri)) {
      return null;
    }

    // Use singleton SiteIntelligenceService only for magnet sources, never
    // blindly promoting whole-domain SiteProfile contentHints (e.g. github.com,
    // twitter.com, x.com, apkpure.com) into high-confidence direct downloads.
    final analysis = SiteIntelligenceService.instance.analyzeUrl(trimmedUrl);
    if (analysis.siteType == SiteType.magnetSource) {
      return DetectedMedia(kind: DetectedMediaKind.magnet, url: trimmedUrl);
    }

    // Do NOT strip trailing slashes before matching file extensions:
    // a trailing `/` (e.g. `/how-to-open-file.zip/`) denotes an HTML route.
    final hasTrailingSlash = cleanPath.endsWith('/');

    // 1. Direct path extension match -> high confidence.
    if (!hasTrailingSlash && cleanPath.isNotEmpty) {
      for (final entry in _extensionMap.entries) {
        final ext = entry.key;
        if (cleanPath.endsWith(ext)) {
          return DetectedMedia(
            kind: entry.value,
            url: trimmedUrl,
            suggestedFileName: _suggestName(trimmedUrl, ext),
            confidence: DetectionConfidence.high,
          );
        }
      }
    }

    // 2. Query-parameter filename match -> low confidence (requires server check).
    if (uri.queryParameters.isNotEmpty) {
      for (final qEntry in uri.queryParameters.entries) {
        final key = qEntry.key.toLowerCase();
        if (!_queryFileKeys.contains(key)) continue;
        final val = qEntry.value.trim().toLowerCase();
        if (val.isEmpty) continue;
        for (final entry in _extensionMap.entries) {
          final ext = entry.key;
          if (val.endsWith(ext)) {
            return DetectedMedia(
              kind: entry.value,
              url: trimmedUrl,
              suggestedFileName: _suggestName(trimmedUrl, ext),
              confidence: DetectionConfidence.low,
            );
          }
        }
      }
    }

    // 3. Download keyword route with query params -> low confidence unknown.
    final trimmedPath = hasTrailingSlash
        ? cleanPath.substring(0, cleanPath.length - 1)
        : cleanPath;
    final isCleanDownloadRoute = (trimmedPath.endsWith('/download') ||
            trimmedPath.endsWith('/downloads') ||
            trimmedPath == '/download' ||
            trimmedPath == '/downloads') &&
        uri.query.isEmpty;

    if (!isCleanDownloadRoute) {
      final hasDownloadKeyword =
          (trimmedPath == '/download' ||
                  trimmedPath.endsWith('/download') ||
                  trimmedPath.contains('/download_file') ||
                  uri.queryParameters.containsKey('download') ||
                  uri.queryParameters.containsKey('attachment') ||
                  uri.queryParameters.containsKey('file')) &&
              uri.query.isNotEmpty;

      if (hasDownloadKeyword) {
        return DetectedMedia(
          kind: DetectedMediaKind.unknown,
          url: trimmedUrl,
          suggestedFileName: _suggestName(trimmedUrl, ''),
          confidence: DetectionConfidence.low,
        );
      }
    }

    return null;
  }

  static bool isAutoDownloadable(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('magnet:')) return true;
    final colonIdx = lower.indexOf(':');
    if (colonIdx > 0 &&
        _nonDownloadableSchemes.contains(lower.substring(0, colonIdx))) {
      return false;
    }
    final detected = detect(trimmed);
    if (detected == null) return false;
    // Never auto-intercept low-confidence query/keyword guesses without server
    // Content-Type verification.
    if (detected.confidence != DetectionConfidence.high) return false;
    // Fix #16: Excluded DetectedMediaKind.stream — streaming manifests
    // (.m3u8, .mpd) should be passed to the browser for playback, not
    // intercepted as downloads.
    return detected.kind == DetectedMediaKind.archive ||
        detected.kind == DetectedMediaKind.executable ||
        detected.kind == DetectedMediaKind.torrent ||
        detected.kind == DetectedMediaKind.magnet ||
        detected.kind == DetectedMediaKind.video ||
        detected.kind == DetectedMediaKind.audio ||
        detected.kind == DetectedMediaKind.document;
  }

  static String _suggestName(String url, String ext) {
    try {
      final uri = Uri.parse(url);
      final segments =
          uri.pathSegments.where((s) => s.trim().isNotEmpty).toList();
      if (segments.isEmpty) return 'download${ext.isEmpty ? '' : ext}';
      var last = Uri.decodeComponent(segments.last);
      if (!last.toLowerCase().endsWith(ext) && ext.isNotEmpty) {
        last = '$last$ext';
      }
      return last;
    } catch (e, st) {
      Logger('BrowserDetector')
          .warning('Operation failed with fallback', e, st);
      return 'download${ext.isEmpty ? '' : ext}';
    }
  }
}
