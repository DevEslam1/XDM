import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../features/categories/screens/category_detail_screen.dart';
import '../../features/details/screens/details_screen.dart';
import '../../features/downloads/models/download_task.dart';
import '../../features/downloads/provider/download_provider.dart';
import '../../features/settings/provider/settings_provider.dart';
import '../../features/settings/screens/settings_screen.dart';
import '../../shared/widgets/dmx_bottom_sheet.dart';
import '../../shared/widgets/themed_snackbar.dart';
import '../app_theme.dart';
import '../utils/file_opener.dart';
import '../utils/haptic_helper.dart';
import '../utils/localization.dart';
import '../utils/url_utils.dart';
import 'share_url_handler.dart';
import 'widget_data_bridge.dart';

/// Handles `dmx://` deep links launched from the launcher widgets.
///
/// Native sides (Android `MainActivity`, iOS `SceneDelegate`) forward the
/// incoming URL over the shared `com.dmx.app/widget_bridge` channel via the
/// `onOpenUrl` method; [init] registers that handler.
///
/// Supported routes:
///   `dmx://downloads`                     → open the app
///   `dmx://download/<task-id>`            → open task details
///   `dmx://toggle/<task-id>`              → toggle task pause/resume
///   `dmx://pause/<task-id>`               → pause task
///   `dmx://resume/<task-id>`              → resume task
///   `dmx://open/<task-id>`                → open completed downloaded file
///   `dmx://settings`                      → open settings
///   `dmx://settings/<section>`            → open settings section (general, network, appearance, advanced)
///   `dmx://category/<name>`               → open category detail screen
///   `dmx://add?url=<encoded-http(s)-url>` → show the add-download flow
///   `dmx://share?url=<encoded-url>`       → handle shared URL
///   `dmx://pause_all` / `dmx://pause-all`  → pause all downloads
///   `dmx://resume_all` / `dmx://resume-all` → resume all downloads
class WidgetDeepLinkHandler {
  static final _log = Logger('WidgetDeepLinkHandler');

  /// Global navigator of the app, used to push screens from cold starts.
  static GlobalKey<NavigatorState>? navigatorKey;

  /// Registers the native→Flutter deep link channel. Call once at startup,
  /// after the navigator key is attached to the [MaterialApp].
  static void init({GlobalKey<NavigatorState>? navigator}) {
    navigatorKey = navigator;
    WidgetDataBridge.channel.setMethodCallHandler((call) async {
      if (call.method == 'onOpenUrl') {
        handleUrl(call.arguments as String? ?? '');
      }
    });
  }

  static const Set<String> validRoutes = {
    'downloads',
    'download',
    'toggle',
    'pause',
    'cancel',
    'resume',
    'open',
    'settings',
    'category',
    'add',
    'share',
    'pause_all',
    'pause-all',
    'resume_all',
    'resume-all',
    'quick_add',
    'paste_download',
  };

  /// Validates whether [url] is a well-formed and recognized deep link (I-01/I-02).
  static bool isValidDeepLink(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty || trimmed.contains('\x00')) return false;
    final lower = trimmed.toLowerCase();
    if (isMagnetUrl(trimmed) ||
        isTorrentFileUrl(trimmed) ||
        lower.startsWith('magnet:?')) {
      return true;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'dmx' && scheme != 'xdm') return false;
    final host = uri.host.toLowerCase();
    return validRoutes.contains(host);
  }

  /// Runs [action] immediately when the navigator is mounted, or defers up to
  /// [retriesLeft] frames on cold start when [navigatorKey] is registered but
  /// its [NavigatorState] has not mounted yet. Remains a synchronous no-op
  /// when [navigatorKey] itself is null (e.g., unit tests without a widget tree).
  static void _runWhenNavigatorReady(
    VoidCallback action, {
    int retriesLeft = 5,
  }) {
    final key = navigatorKey;
    if (key == null) return;
    if (key.currentContext != null) {
      action();
      return;
    }
    if (retriesLeft <= 0) {
      _log.warning('Dropped deep link action: navigator did not mount in time');
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _runWhenNavigatorReady(action, retriesLeft: retriesLeft - 1);
    });
  }

  static void handleUrl(String url) {
    final trimmed = url.trim();
    if (!isValidDeepLink(trimmed)) return;
    if (isMagnetUrl(trimmed) ||
        isTorrentFileUrl(trimmed) ||
        trimmed.toLowerCase().startsWith('magnet:')) {
      _runWhenNavigatorReady(() => _handleAddUrl(trimmed));
      return;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return;
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'magnet' || scheme == 'file' || scheme == 'content') {
      _runWhenNavigatorReady(() => _handleAddUrl(trimmed));
      return;
    }

    final id = uri.pathSegments.isNotEmpty ? uri.pathSegments.first : null;

    switch (uri.host.toLowerCase()) {
      case 'downloads':
        _runWhenNavigatorReady(() => _showMessage('DMX Downloads'));
        break;
      case 'download':
        if (id != null && id.isNotEmpty) {
          _runWhenNavigatorReady(() => _openTaskDetails(id));
        }
        break;
      case 'toggle':
        if (id != null && id.isNotEmpty) {
          _runWhenNavigatorReady(() => _toggleTask(id));
        }
        break;
      case 'pause':
        if (id != null && id.isNotEmpty) {
          _runWhenNavigatorReady(() => _pauseTask(id));
        }
        break;
      case 'cancel':
        if (id != null && id.isNotEmpty) {
          _runWhenNavigatorReady(() => _cancelTask(id));
        }
        break;
      case 'resume':
        if (id != null && id.isNotEmpty) {
          _runWhenNavigatorReady(() => _resumeTask(id));
        }
        break;
      case 'open':
        if (id != null && id.isNotEmpty) {
          _runWhenNavigatorReady(() => _openTaskFile(id));
        }
        break;
      case 'settings':
        _runWhenNavigatorReady(() {
          navigatorKey?.currentState?.push(
            MaterialPageRoute<void>(
              builder: (_) => SettingsScreen(initialSection: id),
            ),
          );
        });
        break;
      case 'category':
        if (id != null && id.isNotEmpty) {
          _runWhenNavigatorReady(() => _openCategoryDetail(id));
        }
        break;
      case 'add':
      case 'share':
        final target =
            (uri.queryParameters['url'] ?? '').replaceAll('\x00', '').trim();
        final rawName =
            uri.queryParameters['name']?.replaceAll('\x00', '').trim();
        final name = (rawName != null && rawName.isNotEmpty) ? rawName : null;
        if (target.isNotEmpty) {
          final targetUri = Uri.tryParse(target);
          final targetScheme = targetUri?.scheme.toLowerCase() ?? '';
          final validHttp =
              (targetScheme == 'http' || targetScheme == 'https') &&
                  (targetUri?.host.isNotEmpty ?? false);
          final validMagnet = targetScheme == 'magnet';
          final validTorrentFile =
              (targetScheme == 'file' || targetScheme == 'content') &&
                  isTorrentFileUrl(target);
          if (targetUri != null &&
              (validHttp || validMagnet || validTorrentFile)) {
            _runWhenNavigatorReady(() => _handleAddUrl(target, name: name));
          } else {
            _log.warning(
                'Rejected deep link with invalid target URL scheme: $targetScheme');
          }
        }
        break;
      case 'pause_all':
      case 'pause-all':
        _runWhenNavigatorReady(() => _toggleAll(pause: true));
        break;
      case 'resume_all':
      case 'resume-all':
        _runWhenNavigatorReady(() => _toggleAll(pause: false));
        break;
      case 'quick_add':
        final quickUrl =
            (uri.queryParameters['url'] ?? '').replaceAll(' ', '').trim();
        if (quickUrl.isNotEmpty) {
          _runWhenNavigatorReady(() => _quickEnqueueUrl(quickUrl));
        }
        break;
      case 'paste_download':
        _runWhenNavigatorReady(_pasteAndDownload);
        break;
      default:
        _log.fine('Unhandled dmx:// route: ${uri.host}');
    }
  }

  static void _openCategoryDetail(String categoryName) {
    final navigator = navigatorKey?.currentState;
    if (navigator == null) return;

    final nameLower = categoryName.trim().toLowerCase();
    String normalizedName = 'Other';
    IconData icon = Icons.insert_drive_file_outlined;
    Color color = AppTheme.neonBlue;

    switch (nameLower) {
      case 'video':
        normalizedName = 'Video';
        icon = Icons.movie_outlined;
        color = AppTheme.neonBlue;
        break;
      case 'audio':
        normalizedName = 'Audio';
        icon = Icons.audiotrack_outlined;
        color = AppTheme.neonViolet;
        break;
      case 'document':
      case 'documents':
        normalizedName = 'Document';
        icon = Icons.description_outlined;
        color = AppTheme.neonGreen;
        break;
      case 'archive':
      case 'archives':
        normalizedName = 'Archive';
        icon = Icons.folder_zip_outlined;
        color = AppTheme.neonAmber;
        break;
      case 'apk':
      case 'apks':
        normalizedName = 'APK';
        icon = Icons.android_outlined;
        color = AppTheme.accentMagenta;
        break;
      default:
        normalizedName = categoryName;
        icon = Icons.insert_drive_file_outlined;
        color = AppTheme.textSecondary;
        break;
    }

    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => CategoryDetailScreen(
          categoryName: normalizedName,
          categoryColor: color,
          categoryIcon: icon,
        ),
      ),
    );
  }

  static void _openTaskDetails(String taskId) {
    final navigator = navigatorKey?.currentState;
    if (navigator == null) return;
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => DetailsScreen(taskId: taskId)),
    );
  }

  static void _toggleTask(String taskId) {
    final ctx = navigatorKey?.currentContext;
    if (ctx == null) return;
    final provider = Provider.of<DownloadProvider>(ctx, listen: false);
    final task = provider.findTaskById(taskId);
    if (task == null) return;

    if (task.status == DownloadStatus.downloading ||
        task.status == DownloadStatus.queued) {
      provider.pauseTask(taskId);
    } else if (task.status == DownloadStatus.paused ||
        task.status == DownloadStatus.failed) {
      provider.resumeTask(taskId);
    } else if (task.status == DownloadStatus.completed) {
      _openTaskFile(taskId);
    }
  }

  static void _pauseTask(String taskId) {
    final ctx = navigatorKey?.currentContext;
    if (ctx == null) return;
    final provider = Provider.of<DownloadProvider>(ctx, listen: false);
    provider.pauseTask(taskId);
  }

  static void _cancelTask(String taskId) {
    final ctx = navigatorKey?.currentContext;
    if (ctx == null) return;
    final provider = Provider.of<DownloadProvider>(ctx, listen: false);
    provider.cancelTask(taskId);
  }

  static void _resumeTask(String taskId) {
    final ctx = navigatorKey?.currentContext;
    if (ctx == null) return;
    final provider = Provider.of<DownloadProvider>(ctx, listen: false);
    provider.resumeTask(taskId);
  }

  static Future<void> _openTaskFile(String taskId) async {
    final ctx = navigatorKey?.currentContext;
    if (ctx == null) return;
    final provider = Provider.of<DownloadProvider>(ctx, listen: false);
    final settings = Provider.of<SettingsProvider>(ctx, listen: false);
    final task = provider.findTaskById(taskId);
    if (task == null) return;

    if (task.status == DownloadStatus.completed) {
      await openFile(ctx, task.localFilePath, settings);
    } else {
      _openTaskDetails(taskId);
    }
  }

  static void _handleAddUrl(String url, {String? name}) {
    final ctx = navigatorKey?.currentContext;
    if (ctx == null) return;
    ShareUrlHandler.handle(ctx, url, isShareLaunch: false, prefilledName: name);
  }

  static Future<void> _toggleAll({required bool pause}) async {
    final ctx = navigatorKey?.currentContext;
    if (ctx == null) return;
    final provider = Provider.of<DownloadProvider>(ctx, listen: false);
    final settings = Provider.of<SettingsProvider>(ctx, listen: false);
    final affectedCount = pause
        ? provider.tasks
            .where((t) =>
                t.status == DownloadStatus.downloading ||
                t.status == DownloadStatus.queued ||
                t.status == DownloadStatus.merging)
            .length
        : provider.tasks.where((t) => t.status == DownloadStatus.paused).length;
    if (affectedCount == 0) return;

    if (affectedCount > 3) {
      final isDark = settings.isDarkMode;
      final isAmoled = settings.isAmoledMode;
      final isRtl = L10n.isRtl(ctx);
      final accent = pause
          ? (isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber)
          : (isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue);
      final title = pause
          ? (isRtl
              ? 'إيقاف $affectedCount تنزيلات مؤقتاً؟'
              : 'Pause $affectedCount Downloads?')
          : (isRtl
              ? 'استئناف $affectedCount تنزيلات؟'
              : 'Resume $affectedCount Downloads?');
      final message = pause
          ? (isRtl
              ? 'سيتم إيقاف جميع $affectedCount تنزيلات نشطة مؤقتاً.'
              : 'This will pause all $affectedCount active downloads.')
          : (isRtl
              ? 'سيتم استئناف جميع $affectedCount تنزيلات متوقفة مؤقتاً.'
              : 'This will resume all $affectedCount paused downloads.');
      final primaryLabel = pause
          ? (isRtl ? 'إيقاف الكل' : 'PAUSE ALL')
          : (isRtl ? 'استئناف الكل' : 'RESUME ALL');

      final confirmed = await showDmxModalBottomSheet<bool>(
        context: ctx,
        builder: (sheetCtx) => DmxSheetContainer(
          isDark: isDark,
          isAmoled: isAmoled,
          accentColor: accent,
          header: DmxSheetHeader(
            title: title,
            icon: pause
                ? Icons.pause_circle_outline_rounded
                : Icons.play_circle_outline_rounded,
            accentColor: accent,
            isDark: isDark,
          ),
          footer: DmxSheetActionBar(
            isDark: isDark,
            isAmoled: isAmoled,
            secondaryLabel: L10n.of(ctx, 'cancel_btn'),
            onSecondary: () => Navigator.of(sheetCtx).pop(false),
            primaryLabel: primaryLabel,
            primaryIcon:
                pause ? Icons.pause_rounded : Icons.play_arrow_rounded,
            onPrimary: () => Navigator.of(sheetCtx).pop(true),
          ),
          child: DmxSheetSection(
            isDark: isDark,
            isAmoled: isAmoled,
            accentColor: accent,
            child: Text(
              message,
              style: TextStyle(
                fontFamily: AppTheme.fontBody,
                fontSize: 13,
                height: 1.45,
                color: AppTheme.textSecondaryOf(isDark),
              ),
            ),
          ),
        ),
      );
      if (confirmed != true) return;
      HapticHelper.mediumImpact(settings);
    }

    if (pause) {
      await provider.pauseAllTasks();
    } else {
      await provider.resumeAllTasks();
    }
  }

  static void _showMessage(String message) {
    final ctx = navigatorKey?.currentContext;
    if (ctx == null) return;
    final isDark = Theme.of(ctx).brightness == Brightness.dark;
    ThemedSnackbar.show(
      ctx,
      message: message,
      color: isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen,
      isDarkMode: isDark,
    );
  }

  static Future<void> _quickEnqueueUrl(String target) async {
    final ctx = navigatorKey?.currentContext;
    if (ctx == null) return;
    try {
      final provider = ctx.read<DownloadProvider>();
      await provider.addDownload(url: target);
      if (ctx.mounted) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        ThemedSnackbar.show(
          ctx,
          message: 'Download queued',
          color: AppTheme.neonGreen,
          icon: Icons.download_rounded,
          isDarkMode: isDark,
        );
      }
    } catch (e) {
      _log.warning('Quick enqueue failed: $e');
    }
  }

  static Future<void> _pasteAndDownload() async {
    try {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      final text = clip?.text?.trim() ?? '';
      if (text.isEmpty) return;
      final lower = text.toLowerCase();
      if (lower.startsWith('http://') ||
          lower.startsWith('https://') ||
          lower.startsWith('magnet:?')) {
        _handleAddUrl(text);
      }
    } catch (e) {
      _log.warning('Paste & Download failed: $e');
    }
  }
}
