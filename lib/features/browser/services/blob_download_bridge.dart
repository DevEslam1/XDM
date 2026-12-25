import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/services/logging_service.dart';
import '../../../core/utils/file_utils.dart';

/// Outcome of a `blob:` or `data:` URI download.
class BlobDownloadResult {
  final bool success;
  final String? filePath;
  final String? fileName;
  final int byteCount;
  final String? mimeType;
  final String? errorMessage;

  const BlobDownloadResult({
    required this.success,
    this.filePath,
    this.fileName,
    this.byteCount = 0,
    this.mimeType,
    this.errorMessage,
  });

  const BlobDownloadResult.failure(String message)
      : success = false,
        filePath = null,
        fileName = null,
        byteCount = 0,
        mimeType = null,
        errorMessage = message;
}

class _ActiveBlobTransfer {
  _ActiveBlobTransfer({
    required this.transferId,
    required this.partFile,
    required this.finalFile,
    required this.sink,
    required this.fileName,
    required this.mimeType,
    required this.completer,
    required this.onTimeout,
  }) {
    resetTimeout();
  }

  final String transferId;
  final File partFile;
  final File finalFile;
  final IOSink sink;
  final String fileName;
  final String mimeType;
  final Completer<BlobDownloadResult> completer;
  final VoidCallback onTimeout;

  int receivedBytes = 0;
  int expectedBytes = 0;
  bool isClosed = false;
  Timer? _timeoutTimer;

  void resetTimeout() {
    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(const Duration(seconds: 60), onTimeout);
  }

  Future<void> abortAndCleanup() async {
    if (isClosed) return;
    isClosed = true;
    _timeoutTimer?.cancel();
    try {
      await sink.close();
    } catch (_) {}
    try {
      if (await partFile.exists()) {
        await partFile.delete();
      }
    } catch (_) {}
  }

  Future<void> finishAndRename() async {
    if (isClosed) return;
    isClosed = true;
    _timeoutTimer?.cancel();
    await sink.flush();
    await sink.close();
    await partFile.rename(finalFile.path);
  }
}

typedef VoidCallback = void Function();

/// Handles browser `blob:` and `data:` URI downloads via either direct Dart
/// decoding (`data:`) or chunked JS-to-Dart streaming (`blob:`), enforcing a
/// 500 MB cap and atomic `.part` file writes.
class BlobDownloadBridge {
  static const String jsHandlerName = 'DMX_BlobChunk';
  static const int maxBytes = 500 * 1024 * 1024; // 500 MB
  static const int defaultChunkBytes = 256 * 1024; // 256 KB

  static final Logger _log = LoggingService.logger('BlobDownloadBridge');
  static const Uuid _uuid = Uuid();

  final Map<String, _ActiveBlobTransfer> _transfers = {};
  bool _isDisposed = false;

  /// Returns true if [url] is a `blob:` or `data:` URI.
  static bool isBlobOrDataUrl(String url) {
    final lower = url.trimLeft().toLowerCase();
    return lower.startsWith('blob:') || lower.startsWith('data:');
  }

  /// Resolves a safe filename using [suggestedName], [mimeType], and a fallback.
  static String resolveFileName({
    String? suggestedName,
    String? mimeType,
    String fallbackBase = 'download',
  }) {
    final cleanSuggested = (suggestedName ?? '').trim();
    if (cleanSuggested.isNotEmpty) {
      final sanitized = sanitizeFileName(cleanSuggested);
      if (sanitized.isNotEmpty && sanitized != 'download') {
        if (p.extension(sanitized).isEmpty) {
          final ext = _extensionForMime(mimeType);
          if (ext.isNotEmpty) return '$sanitized$ext';
        }
        return sanitized;
      }
    }
    final ext = _extensionForMime(mimeType);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    return '${fallbackBase}_$stamp${ext.isNotEmpty ? ext : '.bin'}';
  }

  static String _extensionForMime(String? mimeType) {
    if (mimeType == null || mimeType.trim().isEmpty) return '';
    final clean = mimeType.split(';').first.trim().toLowerCase();
    const map = <String, String>{
      'application/pdf': '.pdf',
      'application/zip': '.zip',
      'application/x-zip-compressed': '.zip',
      'application/gzip': '.gz',
      'application/x-tar': '.tar',
      'application/x-rar-compressed': '.rar',
      'application/vnd.rar': '.rar',
      'application/x-7z-compressed': '.7z',
      'application/vnd.android.package-archive': '.apk',
      'application/x-bittorrent': '.torrent',
      'application/json': '.json',
      'application/xml': '.xml',
      'application/octet-stream': '.bin',
      'text/plain': '.txt',
      'text/csv': '.csv',
      'text/html': '.html',
      'text/markdown': '.md',
      'image/png': '.png',
      'image/jpeg': '.jpg',
      'image/jpg': '.jpg',
      'image/webp': '.webp',
      'image/gif': '.gif',
      'image/svg+xml': '.svg',
      'video/mp4': '.mp4',
      'video/webm': '.webm',
      'video/x-matroska': '.mkv',
      'audio/mpeg': '.mp3',
      'audio/mp4': '.m4a',
      'audio/ogg': '.ogg',
      'audio/wav': '.wav',
      'audio/webm': '.weba',
    };
    return map[clean] ?? '';
  }

  /// Directly decodes and saves a `data:` URI into [targetDirectory].
  Future<BlobDownloadResult> saveDataUri({
    required String dataUri,
    required String targetDirectory,
    String? suggestedName,
    String? fallbackMimeType,
  }) async {
    if (_isDisposed) {
      return const BlobDownloadResult.failure('Bridge disposed');
    }
    final trimmed = dataUri.trim();
    if (!trimmed.toLowerCase().startsWith('data:')) {
      return const BlobDownloadResult.failure('Invalid data URI');
    }
    final commaIdx = trimmed.indexOf(',');
    if (commaIdx == -1) {
      return const BlobDownloadResult.failure('Malformed data URI');
    }

    final header = trimmed.substring(5, commaIdx);
    final payload = trimmed.substring(commaIdx + 1);
    final isBase64 = header.toLowerCase().endsWith(';base64') ||
        header.toLowerCase() == 'base64';

    String detectedMime = fallbackMimeType ?? '';
    final headerParts = header.split(';');
    if (headerParts.isNotEmpty &&
        headerParts.first.contains('/') &&
        headerParts.first.trim().isNotEmpty) {
      detectedMime = headerParts.first.trim();
    }

    // Fast pre-check before allocating decoded buffer.
    final estimatedBytes = isBase64 ? (payload.length * 3) ~/ 4 : payload.length;
    if (estimatedBytes > maxBytes) {
      return const BlobDownloadResult.failure(
          'File exceeds 500 MB browser blob limit');
    }

    late final List<int> bytes;
    try {
      if (isBase64) {
        final cleaned = payload.replaceAll(RegExp(r'\s+'), '');
        bytes = base64Decode(cleaned);
      } else {
        bytes = utf8.encode(Uri.decodeComponent(payload));
      }
    } catch (e) {
      return BlobDownloadResult.failure('Failed to decode data URI: $e');
    }

    if (bytes.length > maxBytes) {
      return const BlobDownloadResult.failure(
          'File exceeds 500 MB browser blob limit');
    }

    final dir = Directory(targetDirectory);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final fileName = resolveFileName(
      suggestedName: suggestedName,
      mimeType: detectedMime,
      fallbackBase: 'data_download',
    );
    final uniqueFinalPath = await getUniqueFilePath(targetDirectory, fileName);
    final partFile = File('$uniqueFinalPath.part');
    final finalFile = File(uniqueFinalPath);

    try {
      await partFile.writeAsBytes(bytes, flush: true);
      await partFile.rename(finalFile.path);
      return BlobDownloadResult(
        success: true,
        filePath: finalFile.path,
        fileName: p.basename(finalFile.path),
        byteCount: bytes.length,
        mimeType: detectedMime,
      );
    } catch (e) {
      try {
        if (await partFile.exists()) await partFile.delete();
      } catch (_) {}
      return BlobDownloadResult.failure('Failed to write file: $e');
    }
  }

  /// Prepares a chunked `blob:` download transfer and returns the transfer ID
  /// plus a [Future] that completes when the JS stream finishes or fails.
  Future<({String transferId, Future<BlobDownloadResult> future})>
      prepareBlobTransfer({
    required String targetDirectory,
    String? suggestedName,
    String? mimeType,
  }) async {
    final transferId = _uuid.v4();
    final completer = Completer<BlobDownloadResult>();

    if (_isDisposed) {
      completer.complete(const BlobDownloadResult.failure('Bridge disposed'));
      return (transferId: transferId, future: completer.future);
    }

    final dir = Directory(targetDirectory);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final fileName = resolveFileName(
      suggestedName: suggestedName,
      mimeType: mimeType,
      fallbackBase: 'blob_download',
    );
    final uniqueFinalPath = await getUniqueFilePath(targetDirectory, fileName);
    final partFile = File('$uniqueFinalPath.part');
    final finalFile = File(uniqueFinalPath);
    final sink = partFile.openWrite();

    final transfer = _ActiveBlobTransfer(
      transferId: transferId,
      partFile: partFile,
      finalFile: finalFile,
      sink: sink,
      fileName: p.basename(finalFile.path),
      mimeType: mimeType ?? '',
      completer: completer,
      onTimeout: () {
        _abortTransfer(transferId, 'Blob download timed out');
      },
    );
    _transfers[transferId] = transfer;
    return (transferId: transferId, future: completer.future);
  }

  /// Builds the JavaScript snippet injected into the WebView to fetch [blobUrl]
  /// and stream it in 256 KB base64 chunks to [jsHandlerName].
  static String buildFetchBlobScript({
    required String transferId,
    required String blobUrl,
    int chunkSize = defaultChunkBytes,
  }) {
    final encodedId = jsonEncode(transferId);
    final encodedUrl = jsonEncode(blobUrl);
    return '''
(async function() {
  const transferId = $encodedId;
  const blobUrl = $encodedUrl;
  const chunkSize = $chunkSize;
  const maxBytes = $maxBytes;
  const send = (payload) => {
    if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
      return window.flutter_inappwebview.callHandler('$jsHandlerName', JSON.stringify(payload));
    }
    return Promise.resolve();
  };
  try {
    const resp = await fetch(blobUrl);
    if (!resp.ok) {
      await send({ transferId, type: 'error', error: 'HTTP ' + resp.status });
      return;
    }
    const blob = await resp.blob();
    if (blob.size > maxBytes) {
      await send({ transferId, type: 'error', error: 'File exceeds 500 MB browser blob limit' });
      return;
    }
    await send({ transferId, type: 'start', size: blob.size, mime: blob.type || '' });
    let offset = 0;
    while (offset < blob.size) {
      const slice = blob.slice(offset, offset + chunkSize);
      const b64 = await new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onloadend = () => {
          const res = reader.result || '';
          const idx = typeof res === 'string' ? res.indexOf(',') : -1;
          resolve(idx >= 0 ? res.slice(idx + 1) : '');
        };
        reader.onerror = () => reject(new Error('FileReader error'));
        reader.readAsDataURL(slice);
      });
      await send({ transferId, type: 'chunk', data: b64 });
      offset += chunkSize;
    }
    await send({ transferId, type: 'end' });
  } catch (err) {
    await send({ transferId, type: 'error', error: String(err && err.message ? err.message : err) });
  }
})();
''';
  }

  /// Processes a JSON payload from the WebView's `DMX_BlobChunk` JS handler.
  Future<void> handleJsMessage(String rawMessage) async {
    if (_isDisposed || rawMessage.isEmpty) return;
    Map<String, dynamic> data;
    try {
      data = jsonDecode(rawMessage) as Map<String, dynamic>;
    } catch (e) {
      _log.warning('[BlobDownloadBridge] Invalid JSON chunk message: $e');
      return;
    }

    final transferId = data['transferId'] as String? ?? '';
    final type = data['type'] as String? ?? '';
    final transfer = _transfers[transferId];
    if (transfer == null || transfer.isClosed) return;

    transfer.resetTimeout();

    switch (type) {
      case 'start':
        final size = (data['size'] as num?)?.toInt() ?? 0;
        if (size > maxBytes) {
          await _abortTransfer(
              transferId, 'File exceeds 500 MB browser blob limit');
          return;
        }
        transfer.expectedBytes = size;
        break;

      case 'chunk':
        final b64 = data['data'] as String? ?? '';
        if (b64.isEmpty) return;
        try {
          final bytes = base64Decode(b64);
          if (transfer.receivedBytes + bytes.length > maxBytes) {
            await _abortTransfer(
                transferId, 'File exceeds 500 MB browser blob limit');
            return;
          }
          transfer.sink.add(bytes);
          transfer.receivedBytes += bytes.length;
        } catch (e) {
          await _abortTransfer(transferId, 'Failed to decode blob chunk: $e');
        }
        break;

      case 'end':
        _transfers.remove(transferId);
        try {
          await transfer.finishAndRename();
          if (!transfer.completer.isCompleted) {
            transfer.completer.complete(BlobDownloadResult(
              success: true,
              filePath: transfer.finalFile.path,
              fileName: transfer.fileName,
              byteCount: transfer.receivedBytes,
              mimeType: transfer.mimeType,
            ));
          }
        } catch (e) {
          await transfer.abortAndCleanup();
          if (!transfer.completer.isCompleted) {
            transfer.completer.complete(
                BlobDownloadResult.failure('Failed to finalize blob file: $e'));
          }
        }
        break;

      case 'error':
        final err = data['error'] as String? ?? 'Blob download failed';
        await _abortTransfer(transferId, err);
        break;
    }
  }

  Future<void> _abortTransfer(String transferId, String reason) async {
    final transfer = _transfers.remove(transferId);
    if (transfer == null) return;
    await transfer.abortAndCleanup();
    if (!transfer.completer.isCompleted) {
      transfer.completer.complete(BlobDownloadResult.failure(reason));
    }
  }

  /// Cancels all active transfers and deletes temporary `.part` files.
  Future<void> dispose() async {
    _isDisposed = true;
    final ids = _transfers.keys.toList();
    for (final id in ids) {
      await _abortTransfer(id, 'Browser closed');
    }
  }
}
