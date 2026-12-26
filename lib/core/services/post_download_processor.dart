import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

class PostDownloadResult {
  final bool extracted;
  final String? outputDirectory;
  final List<String> extractedFiles;
  final bool archiveDeleted;
  final String? error;

  const PostDownloadResult({
    required this.extracted,
    this.outputDirectory,
    this.extractedFiles = const [],
    this.archiveDeleted = false,
    this.error,
  });

  static const PostDownloadResult skipped = PostDownloadResult(extracted: false);
}

/// Runs post-download actions such as security-hardened auto-extraction of
/// `.zip`, `.tar`, `.tar.gz`, and `.tgz` archives with zip-slip and zip-bomb
/// protection.
class PostDownloadProcessor {
  PostDownloadProcessor._();

  static const int defaultMaxEntries = 5000;
  static const int defaultMaxExtractedBytes = 2 * 1024 * 1024 * 1024; // 2 GiB

  /// Returns `true` if [filePath] has a supported archive extension.
  static bool isSupportedArchive(String filePath) {
    final lower = filePath.toLowerCase();
    return lower.endsWith('.zip') ||
        lower.endsWith('.tar') ||
        lower.endsWith('.tar.gz') ||
        lower.endsWith('.tgz');
  }

  /// Extracts [archivePath] into a sibling folder (or [destinationDir] if
  /// specified) while enforcing strict zip-slip and zip-bomb limits.
  static Future<PostDownloadResult> extractArchive(
    String archivePath, {
    String? destinationDir,
    bool deleteArchiveOnSuccess = false,
    int maxEntries = defaultMaxEntries,
    int maxExtractedBytes = defaultMaxExtractedBytes,
  }) async {
    if (!isSupportedArchive(archivePath)) {
      return PostDownloadResult.skipped;
    }

    final archiveFile = File(archivePath);
    if (!await archiveFile.exists()) {
      return PostDownloadResult(
        extracted: false,
        error: 'Archive not found: $archivePath',
      );
    }

    final targetDirPath = destinationDir ?? _defaultExtractionDir(archivePath);
    final canonicalTarget = p.canonicalize(targetDirPath);
    final targetDir = Directory(canonicalTarget);

    try {
      final bytes = await archiveFile.readAsBytes();
      final lower = archivePath.toLowerCase();

      final Archive archive;
      if (lower.endsWith('.zip')) {
        archive = ZipDecoder().decodeBytes(bytes);
      } else if (lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) {
        final tarBytes = const GZipDecoder().decodeBytes(bytes);
        archive = TarDecoder().decodeBytes(tarBytes);
      } else if (lower.endsWith('.tar')) {
        archive = TarDecoder().decodeBytes(bytes);
      } else {
        return PostDownloadResult.skipped;
      }

      if (archive.length > maxEntries) {
        return PostDownloadResult(
          extracted: false,
          error:
              'Archive exceeds max entry limit (${archive.length} > $maxEntries)',
        );
      }

      await targetDir.create(recursive: true);

      var totalWrittenBytes = 0;
      final extractedFiles = <String>[];

      for (final entry in archive) {
        final rawName = entry.name;
        if (rawName.isEmpty) continue;

        // Reject symbolic links to prevent symlink escape attacks.
        if (entry.isSymbolicLink) {
          return PostDownloadResult(
            extracted: false,
            outputDirectory: canonicalTarget,
            extractedFiles: extractedFiles,
            error: 'Blocked symbolic link entry in archive: $rawName',
          );
        }

        // Normalize separators and enforce canonical containment (zip-slip guard).
        final normalizedRel = rawName.replaceAll('\\', '/');
        final outPath = p.canonicalize(p.join(canonicalTarget, normalizedRel));
        if (!p.isWithin(canonicalTarget, outPath) &&
            outPath != canonicalTarget) {
          return PostDownloadResult(
            extracted: false,
            outputDirectory: canonicalTarget,
            extractedFiles: extractedFiles,
            error: 'Blocked path traversal entry in archive: $rawName',
          );
        }

        if (!entry.isFile) {
          await Directory(outPath).create(recursive: true);
          continue;
        }

        if (outPath == canonicalTarget) {
          return PostDownloadResult(
            extracted: false,
            outputDirectory: canonicalTarget,
            extractedFiles: extractedFiles,
            error: 'Blocked invalid archive file entry targeting extraction root: $rawName',
          );
        }

        final data = entry.content;
        totalWrittenBytes += data.length;
        if (totalWrittenBytes > maxExtractedBytes) {
          return PostDownloadResult(
            extracted: false,
            outputDirectory: canonicalTarget,
            extractedFiles: extractedFiles,
            error:
                'Archive exceeds max extracted size limit ($maxExtractedBytes bytes)',
          );
        }

        final outFile = File(outPath);
        await outFile.parent.create(recursive: true);
        await outFile.writeAsBytes(data, flush: true);
        extractedFiles.add(outPath);
      }

      var deleted = false;
      if (deleteArchiveOnSuccess) {
        try {
          await archiveFile.delete();
          deleted = true;
        } catch (_) {
          deleted = false;
        }
      }

      return PostDownloadResult(
        extracted: true,
        outputDirectory: canonicalTarget,
        extractedFiles: List.unmodifiable(extractedFiles),
        archiveDeleted: deleted,
      );
    } catch (e) {
      return PostDownloadResult(
        extracted: false,
        outputDirectory: canonicalTarget,
        error: 'Extraction failed: $e',
      );
    }
  }

  static String _defaultExtractionDir(String archivePath) {
    final dir = p.dirname(archivePath);
    var name = p.basename(archivePath);
    final lower = name.toLowerCase();
    if (lower.endsWith('.tar.gz')) {
      name = name.substring(0, name.length - 7);
    } else if (lower.endsWith('.tgz')) {
      name = name.substring(0, name.length - 4);
    } else {
      name = p.basenameWithoutExtension(name);
    }
    if (name.isEmpty) name = 'extracted';
    return p.join(dir, name);
  }
}
