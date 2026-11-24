import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dmx/core/services/logging_service.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

class ScreenshotService {
  static const Duration _captureTimeout = Duration(seconds: 8);

  /// Captures the visible viewport of [controller].
  ///
  /// When [isIncognito] is true and [allowIncognito] is false (the default),
  /// returns `null` so incognito tabs never leak screenshots into tab previews
  /// or background caches.
  static Future<Uint8List?> capturePage(
    InAppWebViewController controller, {
    bool isIncognito = false,
    bool allowIncognito = false,
  }) async {
    if (isIncognito && !allowIncognito) return null;
    try {
      final bytes = await controller
          .takeScreenshot(
            screenshotConfiguration: ScreenshotConfiguration(
              compressFormat: CompressFormat.PNG,
              quality: 100,
            ),
          )
          .timeout(_captureTimeout);
      if (bytes == null || bytes.isEmpty) return null;
      return bytes;
    } catch (e, st) {
      LoggingService.logger('ScreenshotService')
          .warning('Viewport screenshot capture failed', e, st);
      return null;
    }
  }

  /// Captures the full scrollable document via untainted SVG foreignObject
  /// rasterization when supported by the page's CORS policy, falling back
  /// gracefully to a high-quality viewport screenshot.
  static Future<Uint8List?> captureFullPage(
    InAppWebViewController controller, {
    bool isIncognito = false,
    bool allowIncognito = false,
  }) async {
    if (isIncognito && !allowIncognito) return null;
    try {
      final jsResult = await controller
          .evaluateJavascript(source: '''
        (async function() {
          try {
            if (!document.documentElement || !document.body) return null;
            var w = Math.min(Math.max(
              document.documentElement.scrollWidth || 0,
              document.body.scrollWidth || 0,
              window.innerWidth || 0
            ), 4096);
            var h = Math.min(Math.max(
              document.documentElement.scrollHeight || 0,
              document.body.scrollHeight || 0,
              window.innerHeight || 0
            ), 8192);
            if (w <= 0 || h <= 0) return null;

            var clone = document.documentElement.cloneNode(true);
            clone.querySelectorAll('script, iframe, video, object, embed').forEach(function(el) {
              el.remove();
            });
            clone.setAttribute('xmlns', 'http://www.w3.org/1999/xhtml');
            var serialized = new XMLSerializer().serializeToString(clone);
            var svg = '<svg xmlns="http://www.w3.org/2000/svg" width="' + w + '" height="' + h + '">' +
                      '<foreignObject width="100%" height="100%">' + serialized + '</foreignObject></svg>';
            var svgUrl = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg);

            var img = new Image();
            var loaded = await new Promise(function(resolve) {
              img.onload = function() { resolve(true); };
              img.onerror = function() { resolve(false); };
              img.src = svgUrl;
            });
            if (!loaded) return null;

            var canvas = document.createElement('canvas');
            canvas.width = w;
            canvas.height = h;
            var ctx = canvas.getContext('2d');
            if (!ctx) return null;
            var bg = window.getComputedStyle(document.body).backgroundColor;
            if (!bg || bg === 'rgba(0, 0, 0, 0)' || bg === 'transparent') {
              bg = '#ffffff';
            }
            ctx.fillStyle = bg;
            ctx.fillRect(0, 0, w, h);
            ctx.drawImage(img, 0, 0);
            return canvas.toDataURL('image/png');
          } catch(e) {
            return null;
          }
        })()
      ''')
          .timeout(_captureTimeout);
      if (jsResult is String && jsResult.startsWith('data:image/png;base64,')) {
        final base64Data = jsResult.substring('data:image/png;base64,'.length);
        final bytes = base64Decode(base64Data);
        if (bytes.isNotEmpty) return bytes;
      }
    } catch (e, st) {
      LoggingService.logger('ScreenshotService')
          .warning('Full-page JS capture failed; falling back to viewport', e, st);
    }

    return capturePage(
      controller,
      isIncognito: isIncognito,
      allowIncognito: allowIncognito,
    );
  }
}
