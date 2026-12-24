import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';

import 'browser_tab_identity.dart';

/// Encapsulates the WebViewController, navigation state, notifiers, and error
/// state of a browser tab.
class BrowserTabWebViewState {
  static final _log = Logger('browser_tab_webview_state');

  InAppWebViewController? controller;
  final int? windowId;
  PullToRefreshController? pullToRefreshController;
  FindInteractionController? _findInteractionController;
  bool _findControllerInitFailed = false;
  void Function(
          int activeMatchOrdinal, int numberOfMatches, bool isDoneCounting)?
      onFindResultReceived;

  final ValueNotifier<double> progressNotifier;
  final ValueNotifier<bool> loadingNotifier;
  final ValueNotifier<String> urlNotifier;

  bool canGoBack;
  bool canGoForward;
  bool hasCrashed;
  bool isTimedOut;
  bool isSuspended;
  bool hasError;
  String? errorDescription;
  bool hasAttemptedSilentReload;
  int lastRenderedProgress;

  bool _isDisposed = false;
  bool get isDisposed => _isDisposed;

  BrowserTabWebViewState({
    this.controller,
    this.windowId,
    this.pullToRefreshController,
    FindInteractionController? findController,
    this.onFindResultReceived,
    double initialProgress = 0.0,
    bool initialLoading = false,
    String initialUrl = BrowserTabIdentity.canonicalBlankUrl,
    this.canGoBack = false,
    this.canGoForward = false,
    this.hasCrashed = false,
    this.isTimedOut = false,
    this.isSuspended = false,
    this.hasError = false,
    this.errorDescription,
    this.hasAttemptedSilentReload = false,
    this.lastRenderedProgress = 0,
  })  : progressNotifier = ValueNotifier<double>(initialProgress),
        loadingNotifier = ValueNotifier<bool>(initialLoading),
        urlNotifier = ValueNotifier<String>(
          BrowserTabIdentity.normalizeUrl(initialUrl),
        ),
        _findInteractionController = findController;

  FindInteractionController? get findInteractionController {
    if (_isDisposed || _findControllerInitFailed) return null;
    if (_findInteractionController == null) {
      try {
        _findInteractionController = FindInteractionController(
          onFindResultReceived: (controller, activeMatchOrdinal,
              numberOfMatches, isDoneCounting) {
            if (_isDisposed) return;
            onFindResultReceived?.call(
              activeMatchOrdinal,
              numberOfMatches,
              isDoneCounting,
            );
          },
        );
      } catch (e) {
        _findControllerInitFailed = true;
        _log.fine(
            '[BrowserTabWebViewState] FindInteractionController skipped: $e');
      }
    }
    return _findInteractionController;
  }

  void resetFindController() {
    _findControllerInitFailed = false;
    try {
      _findInteractionController?.dispose();
    } catch (_) {}
    _findInteractionController = null;
  }

  double get progress => progressNotifier.value;
  set progress(double val) {
    assert(!_isDisposed, 'Attempted to set progress on a disposed BrowserTab');
    if (_isDisposed) return;
    if (progressNotifier.value != val) {
      progressNotifier.value = val;
    }
  }

  bool get isLoading => loadingNotifier.value;
  set isLoading(bool val) {
    assert(!_isDisposed, 'Attempted to set isLoading on a disposed BrowserTab');
    if (_isDisposed) return;
    if (loadingNotifier.value != val) {
      loadingNotifier.value = val;
    }
  }

  void setUrl(String canonicalUrl) {
    assert(!_isDisposed, 'Attempted to set url on a disposed BrowserTab');
    if (_isDisposed) return;
    if (urlNotifier.value != canonicalUrl) {
      urlNotifier.value = canonicalUrl;
    }
  }

  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    onFindResultReceived = null;
    try {
      controller?.dispose();
    } catch (_) {}
    controller = null;
    final ptr = pullToRefreshController;
    pullToRefreshController = null;
    if (ptr != null) {
      _disposePullToRefreshPostFrame(ptr);
    }
    try {
      _findInteractionController?.dispose();
    } catch (_) {}
    _findInteractionController = null;
    progressNotifier.dispose();
    loadingNotifier.dispose();
    urlNotifier.dispose();
  }

  /// Defers [PullToRefreshController.dispose] until after the current frame
  /// so any mounted `InAppWebView` can unmount and dispose its own controller
  /// first without throwing "AndroidPullToRefreshController was used after being disposed".
  static void _disposePullToRefreshPostFrame(PullToRefreshController ptr) {
    void disposeSafely() {
      try {
        ptr.dispose();
      } catch (_) {}
    }

    try {
      final binding = WidgetsBinding.instance;
      binding.addPostFrameCallback((_) => disposeSafely());
      binding.ensureVisualUpdate();
    } catch (_) {
      disposeSafely();
    }
  }
}
