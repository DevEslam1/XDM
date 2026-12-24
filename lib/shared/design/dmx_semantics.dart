import 'package:material_ui/material_ui.dart';

import '../../core/app_theme.dart';
import '../../features/downloads/models/download_task.dart';

/// Single source of truth for semantic status and category colors across DMX.
///
/// Status semantics:
/// - `queued`      -> violet
/// - `downloading` -> blue
/// - `merging`     -> amber
/// - `paused`      -> amber (never red — paused is intentional, not an error)
/// - `completed`   -> green
/// - `failed`      -> red
/// - `seeding`     -> violet
///
/// Category semantics:
/// - `Video`    -> blue
/// - `Audio`    -> violet
/// - `Document` -> green
/// - `Archive`  -> amber
/// - `APK`      -> magenta (`AppTheme.accentMagenta`, `0xFFF15BB5`)
/// - `Other`    -> neutral (`AppTheme.textSecondaryOf`)
abstract final class DmxSemantics {
  static bool _isDark(BuildContext context, bool? override) {
    if (override != null) return override;
    return Theme.of(context).brightness == Brightness.dark;
  }

  /// Resolves the semantic color for a [DownloadStatus] using [context]'s theme.
  static Color statusColor(
    DownloadStatus status,
    BuildContext context, {
    bool isSeeding = false,
    bool? isDark,
  }) {
    return statusColorForDark(
      status,
      _isDark(context, isDark),
      isSeeding: isSeeding,
    );
  }

  /// Resolves the semantic color for a [DownloadStatus] given an explicit [isDark] flag.
  static Color statusColorForDark(
    DownloadStatus status,
    bool isDark, {
    bool isSeeding = false,
  }) {
    if (isSeeding) {
      return isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    }
    switch (status) {
      case DownloadStatus.queued:
        return isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
      case DownloadStatus.downloading:
        return isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
      case DownloadStatus.merging:
        return isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      case DownloadStatus.paused:
        return isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      case DownloadStatus.completed:
        return isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
      case DownloadStatus.failed:
        return isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
    }
  }

  /// Resolves the semantic color for a status filter string (e.g. `'Paused'`,
  /// `'Active'`, `'Completed'`, `'Failed'`, `'Queued'`, `'Seeding'`).
  static Color statusFilterColor(
    String statusFilter,
    BuildContext context, {
    bool? isDark,
  }) {
    return statusFilterColorForDark(statusFilter, _isDark(context, isDark));
  }

  /// Resolves the semantic color for a status filter string given [isDark].
  static Color statusFilterColorForDark(String statusFilter, bool isDark) {
    switch (statusFilter.trim().toLowerCase()) {
      case 'queued':
      case 'seeding':
        return isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
      case 'downloading':
      case 'active':
      case 'all':
        return isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
      case 'merging':
      case 'paused':
        return isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      case 'completed':
      case 'done':
        return isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
      case 'failed':
      case 'error':
        return isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
      default:
        return isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    }
  }

  /// Resolves the semantic color for a file/download [category] using [context]'s theme.
  static Color categoryColor(
    String category,
    BuildContext context, {
    bool? isDark,
  }) {
    return categoryColorForDark(category, _isDark(context, isDark));
  }

  /// Resolves the semantic color for a file/download [category] given [isDark].
  static Color categoryColorForDark(String category, bool isDark) {
    switch (category.trim().toLowerCase()) {
      case 'video':
      case 'videos':
        return isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
      case 'audio':
      case 'music':
        return isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
      case 'document':
      case 'documents':
        return isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
      case 'archive':
      case 'archives':
      case 'compressed':
        return isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      case 'apk':
      case 'apks':
      case 'apps':
      case 'programs':
        return isDark ? AppTheme.accentMagenta : AppTheme.lightAccentMagenta;
      case 'torrent':
      case 'torrents':
        return isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
      case 'other':
      case 'others':
      default:
        return AppTheme.textSecondaryOf(isDark);
    }
  }
}
