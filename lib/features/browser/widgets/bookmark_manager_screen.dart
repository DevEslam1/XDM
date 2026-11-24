import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/database_service.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/skeleton_loader.dart';
import '../../../shared/widgets/themed_snackbar.dart';
import '../../settings/provider/settings_provider.dart';
import '../models/bookmark.dart';
import 'smart_url_bar.dart';

class BookmarkManagerScreen extends StatefulWidget {
  static final _log = Logger('BookmarkManagerScreen');
  const BookmarkManagerScreen({super.key});

  @override
  State<BookmarkManagerScreen> createState() => _BookmarkManagerScreenState();
}

class _BookmarkManagerScreenState extends State<BookmarkManagerScreen> {
  late List<Bookmark> _bookmarks;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  bool _isLoading = true;
  int _loadGeneration = 0;
  final Set<String> _collapsedFolders = {};

  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _bookmarks = [];
    _searchController.addListener(_onSearchChanged);
    _load();
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    final immediate = _searchController.text.trim().toLowerCase();
    if (immediate.isEmpty && _searchQuery.isNotEmpty) {
      _searchQuery = '';
      _load();
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 280), () {
      if (!mounted) return;
      final query = _searchController.text.trim().toLowerCase();
      if (_searchQuery != query) {
        _searchQuery = query;
        _load();
      }
    });
  }

  void _clearSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    if (_searchQuery.isNotEmpty) {
      _searchQuery = '';
      _load();
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    super.dispose();
  }

  Set<String> _existingFoldersCache = const {};

  Future<void> _load() async {
    final gen = ++_loadGeneration;
    try {
      final db = context.read<DatabaseService>();
      final bms = await db.loadBookmarks(searchQuery: _searchQuery);
      if (!mounted || gen != _loadGeneration) return;
      final folders = bms
          .map((b) => b.folder?.trim())
          .where((f) => f != null && f.isNotEmpty)
          .cast<String>()
          .toSet();
      setState(() {
        _bookmarks = bms;
        _existingFoldersCache = folders;
        _isLoading = false;
      });
    } catch (e) {
      BookmarkManagerScreen._log
          .warning('[BookmarkManager] Failed to load bookmarks: $e');
      if (mounted && gen == _loadGeneration) {
        setState(() {
          _bookmarks = [];
          _existingFoldersCache = const {};
          _isLoading = false;
        });
      }
    }
  }

  Set<String> get _existingFolders => _existingFoldersCache;

  Future<bool> _confirmDuplicateMerge() async {
    final settings = context.read<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surfaceColor(
          isDark,
          isAmoled: isDark && settings.isAmoledMode,
        ),
        title: Text(
          isRtl ? 'إشارة مرجعية مكررة' : 'Duplicate bookmark',
          style: TextStyle(
            color: AppTheme.textPrimaryOf(isDark),
          ),
        ),
        content: Text(
          isRtl
              ? 'يوجد بالفعل إشارة مرجعية تحمل هذا الرابط. سيتم تحديثها بدلاً من إنشاء نسخة مكررة. متابعة؟'
              : 'A bookmark with this URL already exists. Saving will update the existing entry instead of creating a duplicate. Continue?',
          style: TextStyle(
            color: AppTheme.textSecondaryOf(isDark),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(isRtl ? 'إلغاء' : 'Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: AppTheme.inkOn(accent),
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(isRtl ? 'متابعة' : 'Continue'),
          ),
        ],
      ),
    );
    return proceed == true;
  }

  Future<void> _addBookmarkDialog() async {
    final result = await showDialog<_AddBookmarkResult>(
      context: context,
      builder: (_) => _AddBookmarkDialog(existingFolders: _existingFolders),
    );
    if (result == null || !mounted) return;

    final hasDuplicate = _bookmarks.any(
      (b) => b.url.toLowerCase() == result.url.toLowerCase(),
    );
    if (hasDuplicate) {
      final proceed = await _confirmDuplicateMerge();
      if (!proceed || !mounted) return;
    }

    final settings = context.read<SettingsProvider>();
    HapticHelper.triggerHaptic(settings);
    final db = context.read<DatabaseService>();
    final bm = Bookmark(
      id: const Uuid().v4(),
      title: result.title,
      url: result.url,
      folder: result.folder,
      createdAt: DateTime.now(),
    );
    await db.saveBookmark(bm);
    if (mounted) _load();
  }

  Future<void> _editBookmarkDialog(Bookmark bm) async {
    final result = await showDialog<_AddBookmarkResult>(
      context: context,
      builder: (_) => _AddBookmarkDialog(
        initialTitle: bm.title,
        initialUrl: bm.url,
        initialFolder: bm.folder,
        existingFolders: _existingFolders,
      ),
    );
    if (result == null || !mounted) return;
    final db = context.read<DatabaseService>();

    final dup = _bookmarks.firstWhere(
      (b) => b.url.toLowerCase() == result.url.toLowerCase() && b.id != bm.id,
      orElse: () => bm,
    );
    if (dup.id != bm.id) {
      final proceed = await _confirmDuplicateMerge();
      if (!proceed || !mounted) return;
    }

    await db.saveBookmark(bm.copyWith(
      title: result.title,
      url: result.url,
      folder: result.folder,
      clearFolder: result.folder == null,
    ));
    if (mounted) _load();
  }

  Future<void> _delete(Bookmark bm) async {
    final db = context.read<DatabaseService>();
    final settings = context.read<SettingsProvider>();
    HapticHelper.triggerHaptic(settings);

    try {
      await db.deleteBookmark(bm.id);
      await _load();

      if (!mounted) return;
      final isDark = settings.isDarkMode;
      final isRtl = L10n.isRtl(context);

      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 4),
          backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
          content: Text(
            isRtl ? 'تم حذف الإشارة المرجعية' : 'Bookmark deleted',
            style: TextStyle(
              color: AppTheme.textPrimaryOf(isDark),
            ),
          ),
          action: SnackBarAction(
            label: isRtl ? 'تراجع' : 'UNDO',
            textColor: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
            onPressed: () async {
              await db.saveBookmark(bm);
              if (mounted) _load();
            },
          ),
        ),
      );
    } catch (e) {
      BookmarkManagerScreen._log
          .warning('[BookmarkManager] Failed to delete bookmark: $e');
    }
  }

  Map<String, List<Bookmark>> _groupBookmarks(List<Bookmark> bms) {
    final Map<String, List<Bookmark>> groups = {};
    const unsortedKey = 'Unsorted';

    for (final bm in bms) {
      final folder = (bm.folder != null && bm.folder!.trim().isNotEmpty)
          ? bm.folder!.trim()
          : unsortedKey;
      groups.putIfAbsent(folder, () => []).add(bm);
    }

    return groups;
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final isAmoled = isDark && settings.isAmoledMode;
    final isRtl = L10n.isRtl(context);

    final grouped = _groupBookmarks(_bookmarks);

    return Scaffold(
      backgroundColor: AppTheme.getBackground(isDark, isAmoled: isAmoled),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(L10n.of(context, 'browser_bookmarks')),
        actions: [
          IconButton(
            icon: Icon(Icons.add, color: accent),
            tooltip: L10n.of(context, 'browser_add_bookmark'),
            onPressed: _addBookmarkDialog,
          ),
        ],
      ),
      body: Column(
        children: [
          // Search Field
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _searchController,
              builder: (context, searchVal, _) {
                return TextField(
                  controller: _searchController,
                  decoration: InputDecoration(
                    hintText: isRtl
                        ? 'بحث في الإشارات المرجعية...'
                        : 'Search bookmarks...',
                    prefixIcon: Icon(Icons.search, size: 20, color: accent),
                    suffixIcon: searchVal.text.isNotEmpty
                        ? IconButton(
                            tooltip: L10n.of(context, 'browser_clear_search'),
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: _clearSearch,
                          )
                        : null,
                    filled: true,
                    fillColor:
                        AppTheme.surfaceColor(isDark, isAmoled: isAmoled),
                    contentPadding: const EdgeInsets.symmetric(
                        vertical: 10, horizontal: 16),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                );
              },
            ),
          ),

          Expanded(
            child: _isLoading
                ? const SkeletonList(itemCount: 5, itemHeight: 72)
                : _bookmarks.isEmpty
                    ? Center(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(24.0),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 84,
                                height: 84,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: accent.withValues(alpha: 0.1),
                                  border: Border.all(
                                    color: accent.withValues(alpha: 0.25),
                                    width: 1,
                                  ),
                                ),
                                child: Center(
                                  child: Icon(
                                    Icons.bookmarks_rounded,
                                    size: 38,
                                    color: accent,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 20),
                              Text(
                                _searchQuery.isNotEmpty
                                    ? L10n.of(
                                        context,
                                        'browser_no_bookmarks_search',
                                      )
                                    : L10n.of(context, 'browser_no_bookmarks'),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: AppTheme.textPrimaryOf(isDark),
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                _searchQuery.isNotEmpty
                                    ? L10n.of(
                                        context,
                                        'browser_no_bookmarks_search_desc',
                                      )
                                    : L10n.of(
                                        context,
                                        'browser_no_bookmarks_desc',
                                      ),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: AppTheme.textSecondaryOf(isDark),
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(height: 24),
                              if (_searchQuery.isNotEmpty)
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(
                                        0, DmxTokens.touchTargetMin),
                                    foregroundColor: accent,
                                    side: BorderSide(color: accent),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 24, vertical: 12),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  icon: const Icon(Icons.clear, size: 18),
                                  label: Text(
                                    L10n.of(context, 'browser_clear_search'),
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold),
                                  ),
                                  onPressed: _clearSearch,
                                )
                              else
                                ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    minimumSize: const Size(
                                        0, DmxTokens.touchTargetMin),
                                    backgroundColor: accent,
                                    foregroundColor: AppTheme.inkOn(accent),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 24, vertical: 12),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  icon: const Icon(Icons.add, size: 18),
                                  label: Text(
                                    isRtl
                                        ? 'إضافة إشارة مرجعية'
                                        : 'Add Bookmark',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold),
                                  ),
                                  onPressed: _addBookmarkDialog,
                                ),
                            ],
                          ),
                        ),
                      )
                    : grouped.isEmpty
                        ? Center(
                            child: Text(
                              isRtl
                                  ? 'لا توجد نتائج متطابقة'
                                  : 'No matching bookmarks',
                              style: TextStyle(
                                color: AppTheme.textMutedOf(isDark),
                              ),
                            ),
                          )
                        : ListView(
                            padding: const EdgeInsets.all(12),
                            children: grouped.entries.map((entry) {
                              final folderName = entry.key;
                              final displayFolderName =
                                  (folderName == 'Unsorted' && isRtl)
                                      ? 'غير مصنف'
                                      : folderName;
                              final bmsInFolder = entry.value;
                              final isCollapsed =
                                  _collapsedFolders.contains(folderName);

                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Folder Header
                                  Semantics(
                                    button: true,
                                    expanded: !isCollapsed,
                                    label:
                                        '$displayFolderName (${bmsInFolder.length})',
                                    child: InkWell(
                                      onTap: () {
                                        HapticHelper.triggerHaptic(settings);
                                        setState(() {
                                          if (isCollapsed) {
                                            _collapsedFolders
                                                .remove(folderName);
                                          } else {
                                            _collapsedFolders.add(folderName);
                                          }
                                        });
                                      },
                                      borderRadius: BorderRadius.circular(8),
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minHeight: DmxTokens.touchTargetMin,
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 8, horizontal: 4),
                                          child: Row(
                                            children: [
                                              Icon(
                                                isCollapsed
                                                    ? Icons.folder_outlined
                                                    : Icons.folder_open_rounded,
                                                size: 20,
                                                color: accent,
                                              ),
                                              const SizedBox(width: 8),
                                              Flexible(
                                                child: Text(
                                                  displayFolderName,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color:
                                                        AppTheme.textPrimaryOf(
                                                            isDark),
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 14,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Text(
                                                '(${bmsInFolder.length})',
                                                style: TextStyle(
                                                  color: AppTheme.textMutedOf(
                                                      isDark),
                                                  fontSize: 12,
                                                ),
                                              ),
                                              const Spacer(),
                                              Icon(
                                                isCollapsed
                                                    ? Icons
                                                        .keyboard_arrow_down_rounded
                                                    : Icons
                                                        .keyboard_arrow_up_rounded,
                                                color: AppTheme.textMutedOf(
                                                    isDark),
                                                size: 20,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),

                                  if (!isCollapsed)
                                    ...bmsInFolder.map((bm) {
                                      return Padding(
                                        padding:
                                            const EdgeInsets.only(bottom: 6),
                                        child: _buildBookmarkTile(context, bm,
                                            isDark, isAmoled, accent, settings),
                                      );
                                    }),

                                  const SizedBox(height: 8),
                                ],
                              );
                            }).toList(),
                          ),
          ),
        ],
      ),
    );
  }

  Widget _buildBookmarkTile(
    BuildContext context,
    Bookmark bm,
    bool isDark,
    bool isAmoled,
    Color accent,
    SettingsProvider settings,
  ) {
    final domainAccent = bm.accentColor;
    final highContrast = MediaQuery.highContrastOf(context);

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? (isAmoled
                ? AppTheme.amoledCardBg
                : AppTheme.glassBg.withValues(alpha: 0.4))
            : AppTheme.lightGlassBg.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: highContrast
              ? (isDark ? AppTheme.hcBorderDark : AppTheme.hcBorderLight)
              : AppTheme.hairlineBorder(isDark, isAmoled: isAmoled),
          width: highContrast ? 1.4 : 0.6,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () {
            HapticHelper.triggerHaptic(settings);
            final nav = Navigator.maybeOf(context);
            if (nav != null && nav.canPop()) {
              nav.pop(bm.url);
            }
          },
          onLongPress: () => _editBookmarkDialog(bm),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 4, 8),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: domainAccent.withValues(alpha: 0.2),
                  child: Text(
                    bm.initial,
                    style: TextStyle(
                      color: domainAccent,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        bm.title.isEmpty ? bm.url : bm.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textPrimaryOf(isDark),
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        bm.url,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textMutedOf(isDark),
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  constraints: const BoxConstraints(
                    minWidth: DmxTokens.touchTargetMin,
                    minHeight: DmxTokens.touchTargetMin,
                  ),
                  icon: Icon(
                    Icons.edit_outlined,
                    size: 16,
                    color: AppTheme.textSecondaryOf(isDark),
                  ),
                  tooltip: L10n.of(context, 'browser_edit_bookmark'),
                  onPressed: () => _editBookmarkDialog(bm),
                ),
                IconButton(
                  constraints: const BoxConstraints(
                    minWidth: DmxTokens.touchTargetMin,
                    minHeight: DmxTokens.touchTargetMin,
                  ),
                  icon: Icon(
                    Icons.copy,
                    size: 16,
                    color: AppTheme.textSecondaryOf(isDark),
                  ),
                  tooltip: L10n.of(context, 'browser_menu_copy_url'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: bm.url));
                    HapticHelper.triggerHaptic(settings);
                    ThemedSnackbar.show(
                      context,
                      message: L10n.of(context, 'browser_url_copied'),
                      color: accent,
                      icon: Icons.copy_rounded,
                      isDarkMode: isDark,
                    );
                  },
                ),
                IconButton(
                  constraints: const BoxConstraints(
                    minWidth: DmxTokens.touchTargetMin,
                    minHeight: DmxTokens.touchTargetMin,
                  ),
                  icon: Icon(
                    Icons.delete_outline,
                    size: 16,
                    color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                  ),
                  tooltip: L10n.of(context, 'browser_delete'),
                  onPressed: () => _delete(bm),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AddBookmarkResult {
  final String title;
  final String url;
  final String? folder;
  _AddBookmarkResult(this.title, this.url, this.folder);
}

class _AddBookmarkDialog extends StatefulWidget {
  final String initialTitle;
  final String initialUrl;
  final String? initialFolder;
  final Set<String> existingFolders;

  const _AddBookmarkDialog({
    this.initialTitle = '',
    this.initialUrl = '',
    this.initialFolder,
    this.existingFolders = const {},
  });

  @override
  State<_AddBookmarkDialog> createState() => _AddBookmarkDialogState();
}

class _AddBookmarkDialogState extends State<_AddBookmarkDialog> {
  late final TextEditingController _titleC;
  late final TextEditingController _urlC;
  late final TextEditingController _folderC;
  String? _selectedFolder;
  bool _isNewFolder = false;
  String? _urlError;
  String? _folderError;

  @override
  void initState() {
    super.initState();
    _titleC = TextEditingController(text: widget.initialTitle);
    _urlC = TextEditingController(text: widget.initialUrl);
    final currentFolder = widget.initialFolder?.trim();

    if (currentFolder != null && currentFolder.isNotEmpty) {
      if (widget.existingFolders.contains(currentFolder)) {
        _selectedFolder = currentFolder;
        _folderC = TextEditingController();
      } else {
        _selectedFolder = '__new__';
        _isNewFolder = true;
        _folderC = TextEditingController(text: currentFolder);
      }
    } else {
      _selectedFolder = null;
      _folderC = TextEditingController();
    }
  }

  @override
  void dispose() {
    _titleC.dispose();
    _urlC.dispose();
    _folderC.dispose();
    super.dispose();
  }

  void _submit(bool isRtl) {
    final rawUrl = _urlC.text.trim();
    if (rawUrl.isEmpty) {
      setState(() {
        _urlError = isRtl ? 'يرجى إدخال الرابط' : 'Please enter a URL';
      });
      return;
    }

    if (!SmartUrlBar.looksLikeUrl(rawUrl)) {
      setState(() {
        _urlError = isRtl
            ? 'يرجى إدخال عنوان URL صالح (مثال: https://example.com)'
            : 'Please enter a valid URL (e.g. https://example.com)';
      });
      return;
    }

    final normalizedUrl = SmartUrlBar.normalizeUrl(rawUrl);

    String? folderResult;
    if (_isNewFolder) {
      final typedFolder = _folderC.text.trim();
      if (typedFolder.isEmpty) {
        setState(() {
          _folderError = isRtl
              ? 'يرجى إدخال اسم المجلد الجديد'
              : 'Please enter a folder name';
        });
        return;
      }
      folderResult = typedFolder;
    } else {
      folderResult = _selectedFolder;
    }

    final titleText = _titleC.text.trim();
    Navigator.pop(
      context,
      _AddBookmarkResult(
        titleText.isEmpty ? normalizedUrl : titleText,
        normalizedUrl,
        folderResult,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isAmoled = isDark && settings.isAmoledMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final dialogWidth = math.min(MediaQuery.sizeOf(context).width - 48, 440.0);

    final folderOptions = [
      DropdownMenuItem<String?>(
        value: null,
        child: Text(isRtl ? 'غير مصنف (افتراضي)' : 'Unsorted (Default)'),
      ),
      ...widget.existingFolders.map((f) => DropdownMenuItem<String?>(
            value: f,
            child: Text(f),
          )),
      DropdownMenuItem<String?>(
        value: '__new__',
        child: Text(
          isRtl ? '+ مجلد جديد...' : '+ New folder...',
          style: TextStyle(
            color: accent,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    ];

    return AlertDialog(
      backgroundColor: AppTheme.surfaceColor(isDark, isAmoled: isAmoled)
          .withValues(alpha: 0.98),
      scrollable: true,
      title: Text(widget.initialUrl.isEmpty
          ? L10n.of(context, 'browser_add_bookmark')
          : L10n.of(context, 'browser_edit_bookmark')),
      content: SizedBox(
        width: dialogWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _titleC,
              decoration: InputDecoration(
                labelText: L10n.of(context, 'browser_title_label'),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _urlC,
              onChanged: (_) {
                if (_urlError != null) setState(() => _urlError = null);
              },
              onSubmitted: (_) => _submit(isRtl),
              decoration: InputDecoration(
                labelText: L10n.of(context, 'browser_url_label'),
                hintText: 'https://example.com',
                errorText: _urlError,
              ),
              keyboardType: TextInputType.url,
              autocorrect: false,
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              initialValue: _selectedFolder,
              decoration: InputDecoration(
                labelText: isRtl ? 'المجلد' : 'Folder',
              ),
              items: folderOptions,
              onChanged: (val) {
                setState(() {
                  _selectedFolder = val;
                  _isNewFolder = val == '__new__';
                  _folderError = null;
                });
              },
            ),
            if (_isNewFolder) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _folderC,
                onChanged: (_) {
                  if (_folderError != null) {
                    setState(() => _folderError = null);
                  }
                },
                decoration: InputDecoration(
                  labelText: isRtl ? 'اسم المجلد الجديد' : 'New Folder Name',
                  errorText: _folderError,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(L10n.of(context, 'browser_cancel_uppercase')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: AppTheme.inkOn(accent),
          ),
          onPressed: () => _submit(isRtl),
          child: Text(L10n.of(context, 'browser_save_btn')),
        ),
      ],
    );
  }
}
