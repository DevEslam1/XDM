import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

/// Snapshot of a torrent file's streaming metadata and piece readiness.
class TorrentStreamFileDescriptor {
  final int torrentId;
  final int fileIndex;
  final String savePath;
  final String relativePath;
  final int fileSize;
  final int fileOffset;
  final int pieceLength;
  final int numPieces;
  final List<bool> pieces;

  const TorrentStreamFileDescriptor({
    required this.torrentId,
    required this.fileIndex,
    required this.savePath,
    required this.relativePath,
    required this.fileSize,
    required this.fileOffset,
    required this.pieceLength,
    required this.numPieces,
    required this.pieces,
  });

  /// Canonical path of the file on disk, verified to stay inside [savePath].
  String? get safeAbsolutePath {
    if (savePath.isEmpty || relativePath.isEmpty) return null;
    final canonicalRoot = p.canonicalize(savePath);
    final normalizedRel = relativePath.replaceAll('\\', '/');
    final candidate = p.canonicalize(p.join(canonicalRoot, normalizedRel));
    if (!p.isWithin(canonicalRoot, candidate) && candidate != canonicalRoot) {
      return null;
    }
    return candidate;
  }

  /// Piece index covering [byteOffset] within this file.
  int pieceIndexForByte(int byteOffset) {
    if (pieceLength <= 0) return 0;
    final globalOffset = fileOffset + byteOffset;
    if (globalOffset <= 0) return 0;
    return globalOffset ~/ pieceLength;
  }

  /// Whether [pieceIndex] is already verified on disk.
  bool hasPiece(int pieceIndex) {
    if (pieceIndex < 0 || pieceIndex >= pieces.length) return false;
    return pieces[pieceIndex];
  }
}

/// Delegate providing torrent file metadata, sequential mode, and piece
/// deadline scheduling for [TorrentStreamingServer].
abstract class TorrentStreamSource {
  TorrentStreamFileDescriptor? getFileDescriptor(int torrentId, int fileIndex);
  void setSequentialDownload(int torrentId, bool enabled);
  void setPieceDeadline(int torrentId, int pieceIndex, int deadlineMs);
}

/// Localhost-only (`127.0.0.1`) HTTP Range streaming server for playing
/// downloading BitTorrent media files sequentially in external/built-in players.
///
/// Security:
/// - Binds exclusively to `InternetAddress.loopbackIPv4` on an ephemeral port.
/// - Requires a random 128-bit session token in the URL path:
///   `http://127.0.0.1:<port>/stream/<token>/<torrentId>/<fileIndex>`.
/// - Enforces canonical path containment (`p.isWithin`) against `savePath`.
/// - Verifies piece completion before reading bytes and schedules lookahead
///   piece deadlines (`setPieceDeadline`) for smooth playback.
class TorrentStreamingServer {
  final TorrentStreamSource _source;
  final int lookaheadPieces;
  final Duration pieceWaitTimeout;
  final Duration piecePollInterval;

  HttpServer? _server;
  String _sessionToken = '';

  TorrentStreamingServer({
    required TorrentStreamSource source,
    this.lookaheadPieces = 4,
    this.pieceWaitTimeout = const Duration(seconds: 20),
    this.piecePollInterval = const Duration(milliseconds: 100),
  }) : _source = source;

  bool get isRunning => _server != null;
  int get port => _server?.port ?? 0;
  String get sessionToken => _sessionToken;

  /// Starts the loopback HTTP server on an ephemeral port (or [port] if given).
  Future<int> start({int port = 0}) async {
    if (_server != null) return _server!.port;
    _sessionToken = _generateToken();
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server!.listen(
      _handleRequest,
      onError: (_) {},
      cancelOnError: false,
    );
    return _server!.port;
  }

  /// Stops the server and closes active connections.
  Future<void> stop() async {
    final srv = _server;
    _server = null;
    _sessionToken = '';
    if (srv != null) {
      await srv.close(force: true);
    }
  }

  /// Builds the localhost streaming URL for [torrentId] and [fileIndex].
  /// Enables sequential download mode on the torrent automatically.
  Uri? buildStreamUrl(int torrentId, int fileIndex) {
    if (_server == null || _sessionToken.isEmpty) return null;
    _source.setSequentialDownload(torrentId, true);
    return Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: _server!.port,
      path: '/stream/$_sessionToken/$torrentId/$fileIndex',
    );
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set('Allow', 'GET, HEAD');
        await response.close();
        return;
      }

      // Expected path: /stream/<token>/<torrentId>/<fileIndex>
      final segments = request.uri.pathSegments;
      if (segments.length != 4 || segments[0] != 'stream') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      if (!_constantTimeEquals(segments[1], _sessionToken)) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }

      final torrentId = int.tryParse(segments[2]);
      final fileIndex = int.tryParse(segments[3]);
      if (torrentId == null || fileIndex == null || fileIndex < 0) {
        response.statusCode = HttpStatus.badRequest;
        await response.close();
        return;
      }

      final descriptor = _source.getFileDescriptor(torrentId, fileIndex);
      if (descriptor == null || descriptor.fileSize <= 0) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final safePath = descriptor.safeAbsolutePath;
      if (safePath == null) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }

      final totalSize = descriptor.fileSize;
      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      int start = 0;
      int end = totalSize - 1;
      var isPartial = false;

      if (rangeHeader != null && rangeHeader.isNotEmpty) {
        final parsed = _parseRange(rangeHeader, totalSize);
        if (parsed == null) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set('Content-Range', 'bytes */$totalSize');
          await response.close();
          return;
        }
        start = parsed.$1;
        end = parsed.$2;
        isPartial = true;
      }

      final contentLength = end - start + 1;
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      response.headers.set(
        HttpHeaders.contentTypeHeader,
        _mimeTypeForPath(descriptor.relativePath),
      );
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');

      if (isPartial) {
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$totalSize',
        );
      } else {
        response.statusCode = HttpStatus.ok;
      }
      response.headers.set(HttpHeaders.contentLengthHeader, '$contentLength');

      if (request.method == 'HEAD') {
        await response.close();
        return;
      }

      // Schedule sequential mode and initial lookahead deadlines.
      _source.setSequentialDownload(torrentId, true);
      final firstPiece = descriptor.pieceIndexForByte(start);
      _scheduleLookahead(descriptor, firstPiece);

      // Stream byte range piece-by-piece, waiting for each required piece to
      // finish downloading before reading from disk.
      final file = File(safePath);
      RandomAccessFile? raf;
      try {
        var cursor = start;
        const readChunkSize = 64 * 1024;

        while (cursor <= end) {
          final currentPiece = descriptor.pieceIndexForByte(cursor);
          final ready = await _waitForPiece(torrentId, fileIndex, currentPiece);
          if (!ready) {
            break;
          }

          if (raf == null) {
            if (!await file.exists()) break;
            raf = await file.open(mode: FileMode.read);
          }

          // Bound the read to the end of the current piece (if pieceLength > 0)
          // and the end of the requested range.
          var maxReadableEnd = end;
          if (descriptor.pieceLength > 0) {
            final pieceGlobalEnd =
                (currentPiece + 1) * descriptor.pieceLength - 1;
            final pieceFileEnd = pieceGlobalEnd - descriptor.fileOffset;
            if (pieceFileEnd < maxReadableEnd) {
              maxReadableEnd = pieceFileEnd;
            }
          }

          final toRead = min(readChunkSize, maxReadableEnd - cursor + 1);
          if (toRead <= 0) break;

          await raf.setPosition(cursor);
          final bytes = await raf.read(toRead);
          if (bytes.isEmpty) break;

          response.add(bytes);
          await response.flush();
          cursor += bytes.length;

          // Keep lookahead window warm as playback advances using fresh bitfield.
          final nextPiece = descriptor.pieceIndexForByte(cursor);
          if (nextPiece != currentPiece) {
            final freshDesc = _source.getFileDescriptor(torrentId, fileIndex);
            if (freshDesc != null) {
              _scheduleLookahead(freshDesc, nextPiece);
            }
          }
        }
      } finally {
        await raf?.close();
      }

      await response.close();
    } catch (_) {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  void _scheduleLookahead(
    TorrentStreamFileDescriptor descriptor,
    int startPiece,
  ) {
    final maxPiece = descriptor.numPieces > 0
        ? descriptor.numPieces - 1
        : descriptor.pieces.length - 1;
    if (maxPiece < 0) return;

    for (var offset = 0; offset <= lookaheadPieces; offset++) {
      final piece = startPiece + offset;
      if (piece > maxPiece) break;
      if (!descriptor.hasPiece(piece)) {
        _source.setPieceDeadline(
          descriptor.torrentId,
          piece,
          100 + (offset * 250),
        );
      }
    }
  }

  Future<bool> _waitForPiece(
    int torrentId,
    int fileIndex,
    int pieceIndex,
  ) async {
    final deadline = DateTime.now().add(pieceWaitTimeout);
    while (true) {
      final fresh = _source.getFileDescriptor(torrentId, fileIndex);
      if (fresh == null) return false;
      if (fresh.pieces.isNotEmpty && fresh.hasPiece(pieceIndex)) {
        return true;
      }
      _source.setPieceDeadline(torrentId, pieceIndex, 50);
      if (DateTime.now().isAfter(deadline)) return false;
      await Future<void>.delayed(piecePollInterval);
    }
  }

  static (int, int)? _parseRange(String header, int totalSize) {
    final trimmed = header.trim().toLowerCase();
    if (!trimmed.startsWith('bytes=')) return null;
    final spec = trimmed.substring(6).split(',').first.trim();
    final dashIdx = spec.indexOf('-');
    if (dashIdx == -1) return null;

    final startPart = spec.substring(0, dashIdx).trim();
    final endPart = spec.substring(dashIdx + 1).trim();

    if (startPart.isEmpty && endPart.isEmpty) return null;

    int start;
    int end;
    if (startPart.isEmpty) {
      // Suffix range: bytes=-500
      final suffixLen = int.tryParse(endPart);
      if (suffixLen == null || suffixLen <= 0) return null;
      start = max(0, totalSize - suffixLen);
      end = totalSize - 1;
    } else {
      final parsedStart = int.tryParse(startPart);
      if (parsedStart == null || parsedStart < 0 || parsedStart >= totalSize) {
        return null;
      }
      start = parsedStart;
      if (endPart.isEmpty) {
        end = totalSize - 1;
      } else {
        final parsedEnd = int.tryParse(endPart);
        if (parsedEnd == null || parsedEnd < start) return null;
        end = min(parsedEnd, totalSize - 1);
      }
    }
    return (start, end);
  }

  static String _mimeTypeForPath(String filePath) {
    switch (p.extension(filePath).toLowerCase()) {
      case '.mp4':
      case '.m4v':
        return 'video/mp4';
      case '.mkv':
        return 'video/x-matroska';
      case '.webm':
        return 'video/webm';
      case '.avi':
        return 'video/x-msvideo';
      case '.mov':
        return 'video/quicktime';
      case '.mp3':
        return 'audio/mpeg';
      case '.flac':
        return 'audio/flac';
      case '.m4a':
        return 'audio/mp4';
      case '.ogg':
        return 'audio/ogg';
      default:
        return 'application/octet-stream';
    }
  }

  static String _generateToken() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
