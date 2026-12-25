import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/engine/hls_dash_downloader.dart';
import '../../../core/utils/file_utils.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/widgets/dmx_bottom_sheet.dart';
import '../../../shared/widgets/stream_variant_selector.dart';

/// User-confirmed download parameters from [DownloadConfirmSheet].
class DownloadConfirmResult {
  final String fileName;
  final String category;
  final String? savePath;
  final String? selectedUrl;
  final String? mergedAudioUrl;

  const DownloadConfirmResult({
    required this.fileName,
    required this.category,
    this.savePath,
    this.selectedUrl,
    this.mergedAudioUrl,
  });
}

/// Optional pre-download confirmation sheet shown when `askBeforeDownloading`
/// is enabled in Browser Settings. Allows renaming the file and choosing its
/// category before handing off to the download queue.
class DownloadConfirmSheet extends StatefulWidget {
  final String url;
  final String initialFileName;
  final String initialCategory;
  final int contentLength;
  final String? defaultSavePath;
  final bool isDarkMode;

  const DownloadConfirmSheet({
    super.key,
    required this.url,
    required this.initialFileName,
    required this.initialCategory,
    this.contentLength = 0,
    this.defaultSavePath,
    required this.isDarkMode,
  });

  static const List<String> _categories = [
    'Video',
    'Audio',
    'Image',
    'Document',
    'Archive',
    'Executable',
    'Other',
  ];

  static Future<DownloadConfirmResult?> show(
    BuildContext context, {
    required String url,
    required String initialFileName,
    required String initialCategory,
    int contentLength = 0,
    String? defaultSavePath,
    required bool isDarkMode,
  }) {
    return showDmxModalBottomSheet<DownloadConfirmResult>(
      context: context,
      builder: (ctx) => DownloadConfirmSheet(
        url: url,
        initialFileName: initialFileName,
        initialCategory: initialCategory,
        contentLength: contentLength,
        defaultSavePath: defaultSavePath,
        isDarkMode: isDarkMode,
      ),
    );
  }

  @override
  State<DownloadConfirmSheet> createState() => _DownloadConfirmSheetState();
}

class _DownloadConfirmSheetState extends State<DownloadConfirmSheet> {
  late final TextEditingController _nameController;
  late String _selectedCategory;
  String? _selectedStreamUrl;
  String? _selectedStreamAudioUrl;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialFileName);
    _selectedCategory =
        DownloadConfirmSheet._categories.contains(widget.initialCategory)
            ? widget.initialCategory
            : 'Other';
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  String _localizedCategory(String cat, bool isRtl) {
    if (!isRtl) return cat;
    return switch (cat) {
      'Video' => 'فيديو',
      'Audio' => 'صوت',
      'Image' => 'صور',
      'Document' => 'مستندات',
      'Archive' => 'أرشيف',
      'Executable' => 'تطبيقات',
      _ => 'أخرى',
    };
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final surface = isDark ? AppTheme.surface : AppTheme.lightSurface;
    final host = Uri.tryParse(widget.url)?.host ?? widget.url;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.download_rounded, color: accent, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    isRtl ? 'تأكيد التحميل' : 'Confirm Download',
                    style: TextStyle(
                      color: textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (widget.contentLength > 0)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      formatBytes(widget.contentLength),
                      style: TextStyle(
                        color: accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              host,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 16),
            Text(
              isRtl ? 'اسم الملف' : 'File name',
              style: TextStyle(
                color: textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _nameController,
              style: TextStyle(color: textPrimary, fontSize: 14),
              decoration: InputDecoration(
                filled: true,
                fillColor: surface,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                      color: textSecondary.withValues(alpha: 0.25)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                      color: textSecondary.withValues(alpha: 0.25)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: accent, width: 1.5),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              isRtl ? 'التصنيف' : 'Category',
              style: TextStyle(
                color: textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: DownloadConfirmSheet._categories.map((cat) {
                final selected = _selectedCategory == cat;
                return ChoiceChip(
                  label: Text(_localizedCategory(cat, isRtl)),
                  selected: selected,
                  selectedColor: accent.withValues(alpha: 0.2),
                  labelStyle: TextStyle(
                    color: selected ? accent : textPrimary,
                    fontSize: 12,
                    fontWeight:
                        selected ? FontWeight.bold : FontWeight.normal,
                  ),
                  onSelected: (_) => setState(() => _selectedCategory = cat),
                );
              }).toList(),
            ),
            if (HlsDashDownloader.isHlsOrDashUrl(widget.url))
              StreamVariantSelector(
                url: widget.url,
                isDarkMode: isDark,
                onSelected: (sel) {
                  _selectedStreamUrl = sel.url;
                  _selectedStreamAudioUrl = sel.audioUrl;
                },
              ),
            if (widget.defaultSavePath != null &&
                widget.defaultSavePath!.isNotEmpty) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(Icons.folder_outlined, size: 15, color: textSecondary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      widget.defaultSavePath!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: textSecondary, fontSize: 11),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(null),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 46),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(isRtl ? 'إلغاء' : 'Cancel'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () {
                      final trimmed = _nameController.text.trim();
                      final finalName = trimmed.isNotEmpty
                          ? sanitizeFileName(trimmed)
                          : widget.initialFileName;
                      Navigator.of(context).pop(
                        DownloadConfirmResult(
                          fileName: finalName,
                          category: _selectedCategory,
                          savePath: widget.defaultSavePath,
                          selectedUrl: _selectedStreamUrl,
                          mergedAudioUrl: _selectedStreamAudioUrl,
                        ),
                      );
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: AppTheme.inkOn(accent),
                      minimumSize: const Size(0, 46),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: Text(isRtl ? 'تحميل' : 'Download'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
