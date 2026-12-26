import 'package:dmx/core/services/torrent/torrent_streaming_server.dart';
import 'package:dmx/core/services/torrent_service.dart';

/// Live [TorrentStreamSource] backed by [TorrentService].
class TorrentServiceStreamSource implements TorrentStreamSource {
  @override
  TorrentStreamFileDescriptor? getFileDescriptor(int torrentId, int fileIndex) {
    if (!TorrentService.isInitialized || torrentId < 0 || fileIndex < 0) {
      return null;
    }
    final status = TorrentService.getTorrentStatus(torrentId);
    if (status == null || status.savePath.isEmpty) return null;

    final files = List.of(TorrentService.getFiles(torrentId))
      ..sort((a, b) => a.index.compareTo(b.index));
    if (files.isEmpty) return null;

    var runningOffset = 0;
    for (final f in files) {
      if (f.index == fileIndex) {
        return TorrentStreamFileDescriptor(
          torrentId: torrentId,
          fileIndex: fileIndex,
          savePath: status.savePath,
          relativePath: f.name,
          fileSize: f.size,
          fileOffset: runningOffset,
          pieceLength: status.pieceLength,
          numPieces: status.numPieces,
          pieces: status.pieces,
        );
      }
      runningOffset += f.size;
    }
    return null;
  }

  @override
  void setSequentialDownload(int torrentId, bool enabled) {
    TorrentService.setSequentialDownload(torrentId, enabled);
  }

  @override
  void setPieceDeadline(int torrentId, int pieceIndex, int deadlineMs) {
    TorrentService.setPieceDeadline(torrentId, pieceIndex, deadlineMs);
  }
}

/// Singleton manager that lazily starts [TorrentStreamingServer] on demand and
/// produces localhost streaming URLs for external/built-in media players.
class TorrentStreamManager {
  TorrentStreamManager._();

  static final TorrentStreamManager instance = TorrentStreamManager._();

  static const Set<String> _streamableExtensions = {
    '.mp4',
    '.mkv',
    '.webm',
    '.mov',
    '.m4v',
    '.avi',
    '.ts',
    '.mp3',
    '.m4a',
    '.flac',
    '.ogg',
    '.wav',
    '.aac',
  };

  TorrentStreamingServer? _server;

  bool get isRunning => _server?.isRunning ?? false;
  int get port => _server?.port ?? 0;

  /// Returns `true` if [fileName] has an audio/video extension suitable for
  /// sequential HTTP range streaming.
  static bool isStreamableMedia(String fileName) {
    final lower = fileName.trim().toLowerCase();
    for (final ext in _streamableExtensions) {
      if (lower.endsWith(ext)) return true;
    }
    return false;
  }

  /// Ensures the loopback streaming server is running, enables sequential mode
  /// and high priority on [fileIndex], and returns the playback [Uri].
  Future<Uri?> startStreaming(int torrentId, int fileIndex) async {
    if (torrentId < 0 || fileIndex < 0) return null;
    _server ??= TorrentStreamingServer(source: TorrentServiceStreamSource());
    if (!_server!.isRunning) {
      await _server!.start();
    }
    TorrentService.prioritizeFile(torrentId, fileIndex, priority: 7);
    return _server!.buildStreamUrl(torrentId, fileIndex);
  }

  Future<void> stop() async {
    await _server?.stop();
    _server = null;
  }
}
