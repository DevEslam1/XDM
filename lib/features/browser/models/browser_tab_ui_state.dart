import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';

/// Encapsulates the UI-specific visual state, favicon cache, preview image,
/// theme color, and scroll offset of a browser tab.
class BrowserTabUiState {
  static const int maxFaviconBytes = 64 * 1024;
  static const int maxPreviewBytes = 2 * 1024 * 1024;

  String title;
  Color? themeColor;
  String? findQuery;
  int savedScrollY;
  String? tabGroupId;
  bool hasVideoElement;
  bool isPlayingAudio;
  bool isDownloading;
  bool isPinned;
  int lastVisitedAtMs;
  String? faviconUrl;

  Uint8List? _previewBytes;
  Uint8List? get previewBytes => _previewBytes;
  set previewBytes(Uint8List? bytes) {
    if (bytes != null && bytes.isNotEmpty) {
      if (bytes.length > maxPreviewBytes) {
        _previewBytes = null;
      } else {
        _previewBytes = Uint8List.fromList(bytes);
      }
    } else {
      _previewBytes = null;
    }
  }

  int get previewBytesSize => _previewBytes?.length ?? 0;

  Uint8List? _faviconBytes;
  Uint8List? get faviconBytes => _faviconBytes;
  set faviconBytes(Uint8List? bytes) {
    if (bytes != null && bytes.isNotEmpty) {
      if (bytes.length > maxFaviconBytes) {
        _faviconBytes = null;
      } else {
        _faviconBytes = Uint8List.fromList(bytes);
      }
    } else {
      _faviconBytes = null;
    }
  }

  int get faviconBytesSize => _faviconBytes?.length ?? 0;

  BrowserTabUiState({
    this.title = '',
    this.themeColor,
    this.findQuery,
    Uint8List? previewBytes,
    this.savedScrollY = 0,
    this.tabGroupId,
    this.hasVideoElement = false,
    this.isPlayingAudio = false,
    this.isDownloading = false,
    this.isPinned = false,
    int? lastVisitedAtMs,
    this.faviconUrl,
    Uint8List? faviconBytes,
  }) : lastVisitedAtMs =
            lastVisitedAtMs ?? DateTime.now().millisecondsSinceEpoch {
    this.previewBytes = previewBytes;
    this.faviconBytes = faviconBytes;
  }

  void clearVolatileBuffers() {
    _previewBytes = null;
    _faviconBytes = null;
  }
}
