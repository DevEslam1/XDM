import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../features/add_download/widgets/add_download_dialog.dart';
import '../../features/add_download/widgets/media_quality_sheet.dart';
import '../../features/add_download/widgets/youtube_playlist_sheet.dart';
import '../../features/downloads/provider/download_provider.dart';
import '../../features/settings/provider/settings_provider.dart';
import '../../shared/widgets/themed_snackbar.dart';
import '../app_theme.dart';
import '../di/injection.dart';
import '../domain/utils/url_specifications.dart';
import '../utils/localization.dart';
import '../utils/url_utils.dart';
import 'logging_service.dart';
import 'youtube_service.dart';

final _log = LoggingService.logger('ShareUrlHandler');

class ShareUrlHandler {
  static final Map<String, DateTime> _recentlyHandledUrls = {};

  static String? _normalizePrefilledName(String? raw) {
    if (raw == null) return null;
    var cleaned = raw.replaceAll('\x00', '').trim();
    if (cleaned.isEmpty) return null;
    final lastSlash = cleaned.lastIndexOf('/');
    final lastBackslash = cleaned.lastIndexOf('\\');
    final sep = lastSlash > lastBackslash ? lastSlash : lastBackslash;
    if (sep >= 0 && sep + 1 < cleaned.length) {
      cleaned = cleaned.substring(sep + 1).trim();
    } else if (sep >= 0 && sep + 1 >= cleaned.length) {
      return null;
    }
    return cleaned.isEmpty ? null : cleaned;
  }

  static Future<void> handle(
    BuildContext context,
    String url, {
    required bool isShareLaunch,
    String? prefilledName,
    String? referer,
    String? source,
  }) async {
    // Validate URL scheme to reject malicious URLs (e.g., unauthorized file://)
    final trimmedUrl = url.replaceAll('\x00', '').trim();
    final cleanPrefilledName = _normalizePrefilledName(prefilledName);
    final now = DateTime.now();
    _recentlyHandledUrls
        .removeWhere((_, time) => now.difference(time).inSeconds > 5);
    final lastHandled = _recentlyHandledUrls[trimmedUrl];
    if (lastHandled != null &&
        now.difference(lastHandled).inMilliseconds < 1500) {
      _log.info(
          '[ShareUrlHandler] Dropped duplicate handle invocation for URL: ${LoggingService.redactUrl(trimmedUrl)}');
      return;
    }
    _recentlyHandledUrls[trimmedUrl] = now;

    // FIX(7): Validate magnet URIs via canonical isMagnetUrl (handles v1
    // hex/base32, v2 btmh with optional 1220 prefix, hybrid, and tracker-only)
    // and reject malformed magnet: links instead of opening AddDownloadDialog.
    final isMagnet = isMagnetUrl(trimmedUrl);
    final uri = Uri.tryParse(trimmedUrl);
    final scheme = isMagnet ? 'magnet' : (uri?.scheme.toLowerCase() ?? '');
    const allowedSchemes = {'http', 'https', 'magnet', 'file', 'content'};
    final missingHttpHost =
        (scheme == 'http' || scheme == 'https') && (uri?.host.isEmpty ?? true);
    final invalidMagnet = !isMagnet &&
        (scheme == 'magnet' || trimmedUrl.toLowerCase().startsWith('magnet:'));
    if ((!isMagnet && uri == null) ||
        !allowedSchemes.contains(scheme) ||
        missingHttpHost ||
        invalidMagnet) {
      _log.warning(
          '[ShareUrlHandler] Rejected URL with unsupported scheme "$scheme": ${LoggingService.redactUrl(trimmedUrl)}');
      debugPrint('[ShareUrlHandler] Rejected URL with scheme: ${uri?.scheme}');
      if (context.mounted) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        ThemedSnackbar.show(
          context,
          message:
              'Unsupported link: ${(scheme.isEmpty || missingHttpHost || invalidMagnet) ? "invalid URL" : scheme}',
          color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
          icon: Icons.error_outline,
          isDarkMode: isDark,
        );
      }
      return;
    }
    // Reject file:// and content:// URLs unless they point to a valid .torrent file
    if (!isMagnet &&
        uri != null &&
        (uri.isScheme('file') || uri.isScheme('content'))) {
      final isTorrent = UrlSpecifications.isTorrentFileUrl(trimmedUrl);
      if (!isTorrent) {
        _log.warning(
            '[ShareUrlHandler] Rejected non-torrent local URL: ${LoggingService.redactUrl(trimmedUrl)}');
        debugPrint('[ShareUrlHandler] Rejected non-torrent local URL');
        if (context.mounted) {
          final isDark = Theme.of(context).brightness == Brightness.dark;
          ThemedSnackbar.show(
            context,
            message: 'Local file must be a .torrent file',
            color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
            icon: Icons.error_outline,
            isDarkMode: isDark,
          );
        }
        return;
      }
    }

    if (source != null && source.isNotEmpty) {
      _log.info('[ShareUrlHandler] Incoming link from source=$source');
    }

    if (YoutubeService.isPlaylistUrl(trimmedUrl)) {
      await YoutubePlaylistSheet.show(context, trimmedUrl);
    } else if (YoutubeService.isExtractableMediaUrl(trimmedUrl) &&
        // FIX(20): only route to the extractor backend when the host is
        // actually supported; otherwise unrelated/typo-squatted URLs would be
        // handed to MediaQualitySheet and fail inside the backend.
        YoutubeService.isSupportedMediaHost(trimmedUrl)) {
      final selected = await MediaQualitySheet.show(context, trimmedUrl);
      if (selected == null || !context.mounted) return;

      final title = selected['title'] as String? ?? 'Media Download';
      final ext = selected['ext'] as String? ?? 'mp4';
      final streamUrl =
          (selected['src'] ?? selected['url'])?.toString().trim() ?? '';
      if (streamUrl.isEmpty) {
        if (context.mounted) {
          final isDark = Theme.of(context).brightness == Brightness.dark;
          ThemedSnackbar.show(
            context,
            message: 'Selected media stream URL is empty',
            color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
            icon: Icons.error_outline,
            isDarkMode: isDark,
          );
        }
        return;
      }
      final streamSize = (selected['size'] as num?)?.toInt() ?? 0;
      final audioUrl = selected['audioSrc'] as String?;
      final audioSize = (selected['audioSize'] as num?)?.toInt();
      final streamType = selected['type'] as String? ?? 'muxed';
      final thumbnailUrl = selected['thumbnailUrl'] as String?;
      final qualityPreset =
          streamType == 'audio' ? 'audio_only' : selected['quality'] as String?;
      final category = streamType == 'audio' ? 'Audio' : 'Video';
      final fileName = cleanPrefilledName ?? '$title.$ext';

      final provider = context.read<DownloadProvider>();
      final settings = context.read<SettingsProvider>();
      final threadCount = settings.defaultThreadCount;
      final savePath = settings.customDownloadPath ?? '';
      final effectiveReferer =
          (referer != null && referer.isNotEmpty) ? referer : trimmedUrl;

      try {
        await provider.addDownload(
          name: fileName,
          url: streamUrl,
          size: streamSize,
          category: category,
          savePath: savePath,
          threadCount: threadCount,
          downloadPageUrl: effectiveReferer,
          youtubeQualityPreset: qualityPreset,
          mergedAudioUrl: audioUrl,
          audioSize: audioSize ?? 0,
          thumbnailUrl: thumbnailUrl,
          customHeaders: {'Referer': effectiveReferer},
        );
      } catch (e) {
        debugPrint('ShareUrlHandler addDownload error: $e');
        if (context.mounted) {
          final isDark = settings.isDarkMode;
          ThemedSnackbar.show(
            context,
            message: 'Download failed: $e',
            color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
            icon: Icons.error_outline,
            isDarkMode: isDark,
          );
        }
        return;
      }

      if (context.mounted) {
        final isDark = settings.isDarkMode;
        if (provider.lastError != null) {
          ThemedSnackbar.show(
            context,
            message: provider.lastError!,
            color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
            icon: Icons.error_outline,
            isDarkMode: isDark,
          );
        } else {
          ThemedSnackbar.show(
            context,
            message:
                L10n.isRtl(context) ? 'تم بدء التحميل' : 'Download started',
            color: isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
            icon: Icons.check_circle_outline,
            isDarkMode: isDark,
          );
        }
      }
    } else {
      String? requestedFileName = cleanPrefilledName;
      if (requestedFileName == null && isMagnetUrl(trimmedUrl)) {
        final parsed = parseMagnetUrl(trimmedUrl);
        final dn = parsed['name'];
        if (dn != null && dn.trim().isNotEmpty) {
          requestedFileName = _normalizePrefilledName(dn);
        }
      }
      await AddDownloadDialog.show(
        context,
        prefilledUrl: trimmedUrl,
        prefilledName: requestedFileName,
        isShareLaunch: isShareLaunch,
      );
    }
  }

  static VoidCallback? _onPauseAll;
  static VoidCallback? _onResumeAll;

  static void setPauseAllCallback(VoidCallback callback) {
    _onPauseAll = callback;
  }

  static void setResumeAllCallback(VoidCallback callback) {
    _onResumeAll = callback;
  }

  /// Resolve the provider via GetIt as a fallback when no callback was wired.
  static DownloadProvider? _resolveProviderFallback() {
    try {
      if (getIt.isRegistered<DownloadProvider>()) {
        return getIt<DownloadProvider>();
      }
    } catch (e) {
      _log.warning('[ShareUrlHandler] GetIt provider lookup failed: $e');
    }
    return null;
  }

  static Future<void> _pauseAll() async {
    if (_onPauseAll != null) {
      _onPauseAll!();
      return;
    }
    try {
      await _resolveProviderFallback()?.pauseAllTasks();
    } catch (e) {
      _log.warning('[ShareUrlHandler] pause-all failed: $e');
    }
  }

  static Future<void> _resumeAll() async {
    if (_onResumeAll != null) {
      _onResumeAll!();
      return;
    }
    try {
      await _resolveProviderFallback()?.resumeAllTasks();
    } catch (e) {
      _log.warning('[ShareUrlHandler] resume-all failed: $e');
    }
  }

  /// Handle incoming deep links from App Intents / Shortcuts / Share Extension.
  static Future<void> handleDeepLink(
    Uri uri, {
    required void Function(String url) onUrl,
    void Function(
      String url, {
      String? name,
      String? referer,
      String? source,
    })? onDeepLink,
    Future<void> Function()? onPasteDownload,
    Future<void> Function()? onOpenSettings,
  }) async {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'dmx' && scheme != 'xdm') return;

    switch (uri.host.toLowerCase()) {
      case 'add':
      case 'share':
      case 'quick_add':
      case 'quick-add':
        final url = uri.queryParameters['url']?.replaceAll('\x00', '').trim();
        if (url != null && url.isNotEmpty) {
          final targetUri = Uri.tryParse(url);
          final targetScheme = targetUri?.scheme.toLowerCase() ?? '';
          final validHttp =
              (targetScheme == 'http' || targetScheme == 'https') &&
                  (targetUri?.host.isNotEmpty ?? false);
          // FIX(7): Require canonical magnet validation on deep-link targets.
          final validMagnet = isMagnetUrl(url);
          final validTorrentFile =
              (targetScheme == 'file' || targetScheme == 'content') &&
                  UrlSpecifications.isTorrentFileUrl(url);
          if (validMagnet ||
              (targetUri != null && (validHttp || validTorrentFile))) {
            final name = uri.queryParameters['name'];
            final referer = uri.queryParameters['referer'] ?? uri.queryParameters['referrer'];
            final source = uri.queryParameters['source'];
            if (onDeepLink != null) {
              onDeepLink(
                url,
                name: (name != null && name.isNotEmpty) ? name : null,
                referer:
                    (referer != null && referer.isNotEmpty) ? referer : null,
                source: (source != null && source.isNotEmpty) ? source : null,
              );
            } else {
              onUrl(url);
            }
          } else {
            _log.warning(
                '[ShareUrlHandler] Rejected deep link target URL with scheme "$targetScheme"');
          }
        }
        break;

      case 'pause-all':
      case 'pause_all':
        await _pauseAll();
        break;

      case 'resume-all':
      case 'resume_all':
        await _resumeAll();
        break;

      case 'paste_download':
      case 'paste-download':
        await onPasteDownload?.call();
        break;

      case 'settings':
        await onOpenSettings?.call();
        break;

      default:
        break;
    }
  }
}
