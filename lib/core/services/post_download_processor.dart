import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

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

    return Isolate.run(
      () => _extractArchiveSync(
        archivePath: archivePath,
        canonicalTarget: canonicalTarget,
        deleteArchiveOnSuccess: deleteArchiveOnSuccess,
        maxEntries: maxEntries,
        maxExtractedBytes: maxExtractedBytes,
      ),
    );
  }

  static void _cleanupExtractedFiles(List<String> extractedFiles) {
    for (final filePath in extractedFiles.reversed) {
      try {
        final f = File(filePath);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }

  static Uint8List _gunzipBounded(Uint8List compressed, int maxBytes) {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    final chunks = <List<int>>[];
    final outSink = ChunkedConversionSink<List<int>>.withCallback((list) {
      for (final chunk in list) {
        total += chunk.length;
        if (total > maxBytes) {
          throw StateError(
            'Archive exceeds max extracted size limit ($maxBytes bytes)',
          );
        }
        chunks.add(chunk);
      }
    });
    final inSink = gzip.decoder.startChunkedConversion(outSink);
    const chunkSize = 64 * 1024;
    for (var offset = 0; offset < compressed.length; offset += chunkSize) {
      final end = (offset + chunkSize).clamp(0, compressed.length);
      inSink.add(compressed.sublist(offset, end));
    }
    inSink.close();
    for (final c in chunks) {
      builder.add(c);
    }
    return builder.takeBytes();
  }

  static PostDownloadResult _extractArchiveSync({
    required String archivePath,
    required String canonicalTarget,
    required bool deleteArchiveOnSuccess,
    required int maxEntries,
    required int maxExtractedBytes,
  }) {
    final archiveFile = File(archivePath);
    final targetDir = Directory(canonicalTarget);
    final extractedFiles = <String>[];

    try {
      final compressedLen = archiveFile.lengthSync();
      if (compressedLen > maxExtractedBytes) {
        return PostDownloadResult(
          extracted: false,
          outputDirectory: canonicalTarget,
          error:
              'Archive exceeds max extracted size limit ($maxExtractedBytes bytes)',
        );
      }

      final bytes = archiveFile.readAsBytesSync();
      final lower = archivePath.toLowerCase();

      final Archive archive;
      if (lower.endsWith('.zip')) {
        archive = ZipDecoder().decodeBytes(bytes);
      } else if (lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) {
        final tarBytes = _gunzipBounded(bytes, maxExtractedBytes);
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

      targetDir.createSync(recursive: true);

      var totalWrittenBytes = 0;

      for (final entry in archive) {
        final rawName = entry.name;
        if (rawName.isEmpty) continue;

        // Reject symbolic links to prevent symlink escape attacks.
        if (entry.isSymbolicLink) {
          _cleanupExtractedFiles(extractedFiles);
          return PostDownloadResult(
            extracted: false,
            outputDirectory: canonicalTarget,
            error: 'Blocked symbolic link entry in archive: $rawName',
          );
        }

        // Normalize separators and enforce canonical containment (zip-slip guard).
        final normalizedRel = rawName.replaceAll('\\', '/');
        final outPath = p.canonicalize(p.join(canonicalTarget, normalizedRel));
        if (!p.isWithin(canonicalTarget, outPath) &&
            outPath != canonicalTarget) {
          _cleanupExtractedFiles(extractedFiles);
          return PostDownloadResult(
            extracted: false,
            outputDirectory: canonicalTarget,
            error: 'Blocked path traversal entry in archive: $rawName',
          );
        }

        if (!entry.isFile) {
          Directory(outPath).createSync(recursive: true);
          continue;
        }

        if (outPath == canonicalTarget) {
          _cleanupExtractedFiles(extractedFiles);
          return PostDownloadResult(
            extracted: false,
            outputDirectory: canonicalTarget,
            error:
                'Blocked invalid archive file entry targeting extraction root: $rawName',
          );
        }

        // Check declared uncompressed entry size BEFORE decompressing into RAM.
        if (entry.size > maxExtractedBytes ||
            totalWrittenBytes + entry.size > maxExtractedBytes) {
          _cleanupExtractedFiles(extractedFiles);
          return PostDownloadResult(
            extracted: false,
            outputDirectory: canonicalTarget,
            error:
                'Archive exceeds max extracted size limit ($maxExtractedBytes bytes)',
          );
        }

        final data = entry.content;
        totalWrittenBytes += data.length;
        if (totalWrittenBytes > maxExtractedBytes) {
          _cleanupExtractedFiles(extractedFiles);
          return PostDownloadResult(
            extracted: false,
            outputDirectory: canonicalTarget,
            error:
                'Archive exceeds max extracted size limit ($maxExtractedBytes bytes)',
          );
        }

        final outFile = File(outPath);
        outFile.parent.createSync(recursive: true);
        outFile.writeAsBytesSync(data, flush: true);
        extractedFiles.add(outPath);
      }

      var deleted = false;
      if (deleteArchiveOnSuccess) {
        try {
          archiveFile.deleteSync();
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
      _cleanupExtractedFiles(extractedFiles);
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
