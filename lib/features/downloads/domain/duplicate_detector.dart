import 'package:dmx/core/domain/magnet_parser.dart';
import 'package:dmx/features/downloads/models/download_task.dart';

enum DuplicateReason {
  sameUrl,
  sameInfoHash,
  sameFileNameAndSize,
  sameSha256,
}

class DuplicateMatch {
  final DownloadTask existingTask;
  final DuplicateReason reason;

  const DuplicateMatch({
    required this.existingTask,
    required this.reason,
  });
}

/// Detects duplicate downloads across normalized URLs (stripping tracking
/// query parameters), BitTorrent info-hashes, filename+size pairs, and
/// expected SHA-256 checksums.
class DuplicateDetector {
  DuplicateDetector._();

  static const Set<String> _trackingQueryParams = {
    'utm_source',
    'utm_medium',
    'utm_campaign',
    'utm_term',
    'utm_content',
    'utm_id',
    'fbclid',
    'gclid',
    'dclid',
    'msclkid',
    'mc_cid',
    'mc_eid',
    'ref',
    'ref_src',
    'spm',
  };

  /// Normalizes an HTTP(S) URL for duplicate comparison: lowercases scheme
  /// and host, strips default ports (`:80` / `:443`), removes fragments and
  /// common tracking query parameters, sorts remaining query parameters, and
  /// trims trailing slashes on non-root paths.
  static String normalizeUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return trimmed;
    }

    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final dropPort = (scheme == 'http' && uri.port == 80) ||
        (scheme == 'https' && uri.port == 443) ||
        !uri.hasPort;

    var path = uri.path;
    while (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }

    final filteredParams = <String, List<String>>{};
    uri.queryParametersAll.forEach((key, values) {
      final lower = key.toLowerCase();
      if (_trackingQueryParams.contains(lower) || lower.startsWith('utm_')) {
        return;
      }
      filteredParams[key] = List<String>.from(values)..sort();
    });

    final sortedKeys = filteredParams.keys.toList()..sort();
    final queryParts = <String>[];
    for (final key in sortedKeys) {
      for (final val in filteredParams[key]!) {
        queryParts.add(
          '${Uri.encodeQueryComponent(key)}=${Uri.encodeQueryComponent(val)}',
        );
      }
    }

    final normalized = Uri(
      scheme: scheme,
      host: host,
      port: dropPort ? null : uri.port,
      path: path,
      query: queryParts.isEmpty ? null : queryParts.join('&'),
    );
    return normalized.toString();
  }

  /// Extracts a canonical lowercase BitTorrent info-hash from a magnet URI or
  /// returns `null` if not a magnet link.
  static String? extractInfoHash(String url) {
    if (!url.trim().toLowerCase().startsWith('magnet:?')) return null;
    final parsed = MagnetParser.parse(url.trim());
    final hash = parsed.infoHashV1 ?? parsed.infoHashV2 ?? parsed.infoHash;
    if (hash == null || hash.isEmpty) return null;
    return hash.toLowerCase();
  }

  /// Finds the strongest duplicate match in [existingTasks] for an incoming
  /// download described by [url], optional [fileName], [fileSize], and
  /// [expectedSha256].
  static DuplicateMatch? findDuplicate({
    required Iterable<DownloadTask> existingTasks,
    required String url,
    String? fileName,
    int? fileSize,
    String? expectedSha256,
  }) {
    final normIncomingUrl = normalizeUrl(url);
    final incomingHash = extractInfoHash(url);
    final incomingName = fileName?.trim().toLowerCase();
    final incomingSize = fileSize ?? 0;
    final incomingSha = expectedSha256?.trim().toLowerCase();

    DuplicateMatch? filenameSizeMatch;

    for (final task in existingTasks) {
      // 1. Exact SHA-256 match (highest confidence).
      if (incomingSha != null &&
          incomingSha.isNotEmpty &&
          task.expectedSha256 != null &&
          task.expectedSha256!.trim().toLowerCase() == incomingSha) {
        return DuplicateMatch(
          existingTask: task,
          reason: DuplicateReason.sameSha256,
        );
      }

      // 2. BitTorrent info-hash match.
      if (incomingHash != null) {
        final taskHash = extractInfoHash(task.url);
        if (taskHash != null && taskHash == incomingHash) {
          return DuplicateMatch(
            existingTask: task,
            reason: DuplicateReason.sameInfoHash,
          );
        }
      }

      // 3. Normalized URL match.
      if (normIncomingUrl.isNotEmpty &&
          normalizeUrl(task.url) == normIncomingUrl) {
        return DuplicateMatch(
          existingTask: task,
          reason: DuplicateReason.sameUrl,
        );
      }

      // 4. Filename + non-zero file size match (fallback if no URL/hash match).
      if (filenameSizeMatch == null &&
          incomingName != null &&
          incomingName.isNotEmpty &&
          incomingSize > 0 &&
          task.fileSize > 0 &&
          task.fileSize == incomingSize &&
          task.fileName.trim().toLowerCase() == incomingName) {
        filenameSizeMatch = DuplicateMatch(
          existingTask: task,
          reason: DuplicateReason.sameFileNameAndSize,
        );
      }
    }

    return filenameSizeMatch;
  }
}
