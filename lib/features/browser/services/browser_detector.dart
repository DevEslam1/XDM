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
    '.apk': DetectedMediaKind.executable,
    '.xapk': DetectedMediaKind.executable,
    '.exe': DetectedMediaKind.executable,
    '.dmg': DetectedMediaKind.executable,
    '.pkg': DetectedMediaKind.executable,
    '.deb': DetectedMediaKind.executable,
    '.rpm': DetectedMediaKind.executable,
    '.msi': DetectedMediaKind.executable,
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

    final analysis = SiteIntelligenceService().analyzeUrl(trimmedUrl);

    if (analysis.siteType == SiteType.magnetSource) {
      return DetectedMedia(kind: DetectedMediaKind.magnet, url: trimmedUrl);
    }

    if (analysis.contentHint != ContentHint.unknown) {
      final kind = switch (analysis.contentHint) {
        ContentHint.videoFile => DetectedMediaKind.video,
        ContentHint.videoStream => DetectedMediaKind.stream,
        ContentHint.audioFile => DetectedMediaKind.audio,
        ContentHint.audioStream => DetectedMediaKind.stream,
        ContentHint.image => DetectedMediaKind.image,
        ContentHint.document => DetectedMediaKind.document,
        ContentHint.archiveFile => DetectedMediaKind.archive,
        ContentHint.softwarePackage => DetectedMediaKind.executable,
        _ => DetectedMediaKind.unknown,
      };

      if (kind != DetectedMediaKind.unknown) {
        return DetectedMedia(
          kind: kind,
          url: trimmedUrl,
          suggestedFileName: analysis.detectedFileName,
        );
      }
    }

    if (uri == null) return null;

    final path = uri.path.toLowerCase();
    final cleanPath = path.split('?').first.split('#').first.trim();
    final trimmedPath = cleanPath.endsWith('/')
        ? cleanPath.substring(0, cleanPath.length - 1)
        : cleanPath;

    // Check by file extension (path or query parameters)
    for (final entry in _extensionMap.entries) {
      final ext = entry.key;
      if (trimmedPath.endsWith(ext)) {
        return DetectedMedia(
          kind: entry.value,
          url: trimmedUrl,
          suggestedFileName: _suggestName(trimmedUrl, ext),
          confidence: DetectionConfidence.high,
        );
      } else if (pathAndQuery.contains('$ext?') ||
          pathAndQuery.contains('$ext&') ||
          lower.contains('$ext#') ||
          pathAndQuery.contains('file=$ext') ||
          (pathAndQuery.contains('filename=') && pathAndQuery.contains(ext))) {
        return DetectedMedia(
          kind: entry.value,
          url: trimmedUrl,
          suggestedFileName: _suggestName(trimmedUrl, ext),
          confidence: DetectionConfidence.low,
        );
      }
    }

    final isCleanDownloadRoute = (trimmedPath.endsWith('/download') ||
            trimmedPath.endsWith('/downloads') ||
            trimmedPath == '/download' ||
            trimmedPath == '/downloads') &&
        uri.query.isEmpty;

    if (!isCleanDownloadRoute) {
      final hasDownloadKeyword = pathAndQuery.contains('/download') ||
          pathAndQuery.contains('download_file') ||
          pathAndQuery.contains('attachment') ||
          pathAndQuery.contains('?download') ||
          pathAndQuery.contains('&download') ||
          pathAndQuery.contains('?file=') ||
          pathAndQuery.contains('&file=');

      if (hasDownloadKeyword) {
        return DetectedMedia(
          kind: DetectedMediaKind.unknown,
          url: trimmedUrl,
          suggestedFileName: _suggestName(trimmedUrl, ''),
        );
      }
    }

    const webExtensions = [
      '.html',
      '.htm',
      '.php',
      '.jsp',
      '.asp',
      '.aspx',
      '.xhtml',
      '.js',
      '.css',
    ];
    if (webExtensions.any((ext) => trimmedPath.endsWith(ext))) {
      return null;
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
      Logger('browser_detector')
          .warning('[browser_detector] operation failed', e, st);
      return 'download${ext.isEmpty ? '' : ext}';
    }
  }
}
