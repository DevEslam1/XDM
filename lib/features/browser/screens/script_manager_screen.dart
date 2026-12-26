import 'dart:async';
import 'dart:math' as math;

import 'package:code_text_field/code_text_field.dart';
// Third-party `code_text_field` requires `flutter/material.dart` ancestors.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as flutter_material
    show DefaultMaterialLocalizations, Material, MaterialType, Theme, ThemeData;
import 'package:highlight/languages/css.dart';
import 'package:highlight/languages/javascript.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/user_script_manager.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/design/dmx_design.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/widgets/themed_snackbar.dart';
import '../../settings/provider/settings_provider.dart';

class ScriptManagerScreen extends StatefulWidget {
  const ScriptManagerScreen({super.key});

  /// Validates a userscript URL glob pattern (`*`, `*://*.example.com/*`,
  /// `https://example.com/*`, `example.com/*`). Returns an error message if
  /// invalid, or `null` if valid.
  static String? validateUrlPattern(String rawPattern, {bool isRtl = false}) {
    final pattern = rawPattern.trim();
    if (pattern.isEmpty) {
      return isRtl ? 'يرجى إدخال نمط الرابط' : 'Please enter URL pattern';
    }
    if (RegExp(r'\s').hasMatch(pattern)) {
      return isRtl
          ? 'نمط الرابط لا يمكن أن يحتوي على مسافات'
          : 'URL pattern cannot contain whitespace';
    }
    final lower = pattern.toLowerCase();
    if (lower.startsWith('javascript:') ||
        lower.startsWith('vbscript:') ||
        lower.startsWith('data:') ||
        lower.startsWith('file:')) {
      return isRtl
          ? 'بروتوكول الرابط غير مسموح به'
          : 'Restricted URL scheme in pattern';
    }
    if (pattern == '*' || pattern == '*://*/*' || pattern == '<all_urls>') {
      return null;
    }
    if (pattern.contains('://')) {
      final parts = pattern.split('://');
      if (parts.length != 2) {
        return isRtl
            ? 'صيغة نمط الرابط غير صالحة'
            : 'Invalid URL pattern syntax';
      }
      final scheme = parts[0].toLowerCase();
      if (scheme != '*' &&
          scheme != 'http' &&
          scheme != 'https' &&
          scheme != 'http*') {
        return isRtl
            ? 'يجب أن يكون البروتوكول http أو https أو *'
            : 'Pattern scheme must be http, https, or *';
      }
      final rest = parts[1];
      if (rest.isEmpty || rest.startsWith('/')) {
        return isRtl
            ? 'يجب تحديد نطاق في نمط الرابط'
            : 'URL pattern must include a host pattern';
      }
    }
    return null;
  }

  /// Parses optional Tampermonkey/Greasemonkey `==UserScript==` metadata block.
  /// Returns `(name, matchPattern, error)`.
  static ({String? name, String? matchPattern, String? error})
      parseUserScriptMetadata(String code, {bool isRtl = false}) {
    const startTag = '==UserScript==';
    const endTag = '==/UserScript==';
    final startIdx = code.indexOf(startTag);
    if (startIdx == -1) {
      return (name: null, matchPattern: null, error: null);
    }
    final endIdx = code.indexOf(endTag, startIdx + startTag.length);
    if (endIdx == -1) {
      return (
        name: null,
        matchPattern: null,
        error: isRtl
            ? 'ترويسة ==UserScript== غير مغلقة بـ ==/UserScript=='
            : 'Unclosed ==UserScript== metadata block (missing ==/UserScript==)',
      );
    }

    final header = code.substring(startIdx + startTag.length, endIdx);
    String? parsedName;
    String? parsedMatch;

    for (final rawLine in header.split('\n')) {
      final line = rawLine.trim();
      final metaMatch =
          RegExp(r'^//\s*@([a-zA-Z0-9_-]+)\s+(.+)$').firstMatch(line);
      if (metaMatch == null) continue;
      final key = metaMatch.group(1)!.toLowerCase();
      final val = metaMatch.group(2)!.trim();
      if (key == 'name' && (parsedName == null || parsedName.isEmpty)) {
        parsedName = val;
      } else if ((key == 'match' || key == 'include') &&
          (parsedMatch == null || parsedMatch.isEmpty)) {
        parsedMatch = val == '<all_urls>' ? '*://*/*' : val;
      }
    }

    return (name: parsedName, matchPattern: parsedMatch, error: null);
  }

  @override
  State<ScriptManagerScreen> createState() => _ScriptManagerScreenState();
}

class _ScriptManagerScreenState extends State<ScriptManagerScreen>
    with HapticHelper {
  final UserScriptManager _manager = UserScriptManager.instance;
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();

  List<UserScript> _filteredScriptsCache = const [];
  bool _cacheNeedsRebuild = true;

  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _manager.addListener(_onManagerChanged);
    _manager.load();
    _searchController.addListener(_onSearchChanged);
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    final immediate = _searchController.text.trim().toLowerCase();
    if (immediate.isEmpty && _searchQuery.isNotEmpty) {
      if (mounted) {
        setState(() {
          _searchQuery = '';
          _cacheNeedsRebuild = true;
        });
      }
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 280), () {
      if (!mounted) return;
      final query = _searchController.text.trim().toLowerCase();
      if (_searchQuery != query) {
        setState(() {
          _searchQuery = query;
          _cacheNeedsRebuild = true;
        });
      }
    });
  }

  void _clearSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    if (_searchQuery.isNotEmpty && mounted) {
      setState(() {
        _searchQuery = '';
        _cacheNeedsRebuild = true;
      });
    }
  }

  void _onManagerChanged() {
    if (mounted) {
      setState(() {
        _cacheNeedsRebuild = true;
      });
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _manager.removeListener(_onManagerChanged);
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    super.dispose();
  }

  List<UserScript> get _filteredScripts {
    if (_cacheNeedsRebuild) {
      if (_searchQuery.isEmpty) {
        _filteredScriptsCache = _manager.scripts;
      } else {
        _filteredScriptsCache = _manager.scripts.where((s) {
          return s.name.toLowerCase().contains(_searchQuery) ||
              s.urlPattern.toLowerCase().contains(_searchQuery);
        }).toList();
      }
      _cacheNeedsRebuild = false;
    }
    return _filteredScriptsCache;
  }

  Future<void> _addScript() async {
    await showDialog<bool>(
      context: context,
      builder: (_) => _ScriptEditorDialog(
        onSave: (result) async {
          if (mounted) {
            HapticHelper.triggerHaptic(context.read<SettingsProvider>());
          }
          await _manager.add(
            UserScript(
              id: '${DateTime.now().microsecondsSinceEpoch}_${result.name.hashCode.abs()}',
              name: result.name,
              urlPattern: result.urlPattern,
              code: result.code,
              isCss: result.isCss,
              permissions: result.permissions,
            ),
          );
        },
      ),
    );
  }

  Future<void> _editScript(UserScript script) async {
    await showDialog<bool>(
      context: context,
      builder: (_) => _ScriptEditorDialog(
        initialName: script.name,
        initialUrlPattern: script.urlPattern,
        initialCode: script.code,
        initialIsCss: script.isCss,
        initialPermissions: script.permissions,
        onSave: (result) async {
          if (mounted) {
            HapticHelper.triggerHaptic(context.read<SettingsProvider>());
          }
          await _manager.update(
            script.copyWith(
              name: result.name,
              urlPattern: result.urlPattern,
              code: result.code,
              isCss: result.isCss,
              permissions: result.permissions,
            ),
          );
        },
      ),
    );
  }

  void _showScriptError(Object e) {
    if (!mounted) return;
    final settings = context.read<SettingsProvider>();
    ThemedSnackbar.show(
      context,
      message: e.toString().replaceFirst('Exception: ', ''),
      color: settings.isDarkMode ? AppTheme.neonRed : AppTheme.lightNeonRed,
      icon: Icons.error_outline_rounded,
      isDarkMode: settings.isDarkMode,
    );
  }

  Future<void> _delete(UserScript script) async {
    final isRtl = L10n.isRtl(context);
    final confirmed = await DmxConfirmDialog.show(
      context,
      title: isRtl
          ? '${L10n.of(context, 'delete_btn')} سكربت'
          : '${L10n.of(context, 'delete_btn')} Script',
      message: isRtl
          ? 'هل أنت متأكد من حذف "${script.name}"؟'
          : 'Are you sure you want to delete "${script.name}"?',
      isDestructive: true,
    );
    if (confirmed == true && mounted) {
      await _manager.remove(script.id);
      if (!mounted) return;
      final isDark = context.read<SettingsProvider>().isDarkMode;
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 4),
          backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
          content: Text(
            isRtl ? 'تم حذف السكربت' : 'Script deleted',
            style: TextStyle(
              color: AppTheme.textPrimaryOf(isDark),
            ),
          ),
          action: SnackBarAction(
            label: isRtl ? 'تراجع' : 'UNDO',
            textColor: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
            onPressed: () async {
              try {
                await _manager.add(script);
              } catch (e) {
                _showScriptError(e);
              }
            },
          ),
        ),
      );
    }
  }

  Future<void> _toggleScript(UserScript script, bool val) async {
    if (mounted) HapticHelper.triggerHaptic(context.read<SettingsProvider>());
    await _manager.toggle(script.id, val);
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final isAmoled = isDark && settings.isAmoledMode;
    final manager = _manager;
    final isRtl = L10n.isRtl(context);

    return Scaffold(
      backgroundColor: AppTheme.getBackground(isDark, isAmoled: isAmoled),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          L10n.of(context, 'browser_scripts'),
          style: TextStyle(
            color: AppTheme.textPrimaryOf(isDark),
            fontSize: 18,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.2,
          ),
        ),
        centerTitle: false,
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'script_manager_fab',
        onPressed: _addScript,
        backgroundColor: accent,
        foregroundColor: AppTheme.inkOn(accent),
        elevation: 4,
        icon: const Icon(Icons.add_rounded, size: 22),
        label: Text(
          isRtl ? 'سكربت جديد' : 'New Script',
          style: const TextStyle(
            fontWeight: FontWeight.bold,
            letterSpacing: 0.3,
          ),
        ),
      ),
      body: !manager.isLoaded
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 32,
                    height: 32,
                    child: CircularProgressIndicator(
                      color: accent,
                      strokeWidth: 2.5,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    isRtl ? 'جاري التحميل...' : 'Loading scripts...',
                    style: TextStyle(
                      color: AppTheme.textSecondaryOf(isDark),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            )
          : manager.scripts.isEmpty
              ? DmxEmptyState(
                  icon: Icons.code_rounded,
                  title: L10n.of(context, 'browser_no_scripts'),
                  subtitle: L10n.of(context, 'browser_no_scripts_desc'),
                  buttonText: isRtl ? 'إضافة سكربت' : 'Add Script',
                  onButtonPressed: _addScript,
                  accentColor: accent,
                )
              : CustomScrollView(
                  slivers: [
                    // Search bar
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _searchController,
                          builder: (context, searchVal, _) {
                            return TextField(
                              controller: _searchController,
                              decoration: InputDecoration(
                                hintText: isRtl
                                    ? 'بحث في السكربتات...'
                                    : 'Search scripts...',
                                hintStyle: TextStyle(
                                  color: AppTheme.textMutedOf(isDark),
                                  fontSize: 13,
                                ),
                                prefixIcon: Icon(
                                  Icons.search_rounded,
                                  size: 20,
                                  color: accent,
                                ),
                                suffixIcon: searchVal.text.isNotEmpty
                                    ? IconButton(
                                        tooltip: L10n.of(
                                            context, 'browser_clear_search'),
                                        icon: const Icon(
                                          Icons.clear_rounded,
                                          size: 18,
                                        ),
                                        onPressed: _clearSearch,
                                      )
                                    : null,
                                filled: true,
                                fillColor: AppTheme.surfaceColor(isDark,
                                    isAmoled: isAmoled),
                                contentPadding: const EdgeInsets.symmetric(
                                    vertical: 10, horizontal: 16),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide.none,
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide(
                                    color: accent.withValues(alpha: 0.15),
                                    width: 0.8,
                                  ),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide(
                                    color: accent.withValues(alpha: 0.5),
                                    width: 1.2,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),

                    // Stats header
                    if (manager.scripts.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              _StatChip(
                                label: isRtl
                                    ? '${manager.scripts.length} سكربت'
                                    : '${manager.scripts.length} scripts',
                                icon: Icons.code_rounded,
                                color: accent,
                                isDark: isDark,
                              ),
                              _StatChip(
                                label:
                                    '${manager.scripts.where((s) => s.enabled).length} ${isRtl ? "نشط" : "active"}',
                                icon: Icons.check_circle_outline_rounded,
                                color: isDark
                                    ? AppTheme.neonGreen
                                    : AppTheme.lightNeonGreen,
                                isDark: isDark,
                              ),
                            ],
                          ),
                        ),
                      ),

                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                      sliver: _filteredScripts.isEmpty
                          ? SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.search_off_rounded,
                                        size: 48,
                                        color: AppTheme.textMutedOf(isDark)
                                            .withValues(alpha: 0.5),
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        isRtl
                                            ? 'لا توجد نتائج مطابقة'
                                            : 'No matching scripts found',
                                        style: TextStyle(
                                          color:
                                              AppTheme.textSecondaryOf(isDark),
                                          fontSize: 13,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          : SliverList.separated(
                              itemCount: _filteredScripts.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (context, i) {
                                final script = _filteredScripts[i];
                                return _ScriptCard(
                                  script: script,
                                  isDark: isDark,
                                  isAmoled: isAmoled,
                                  accent: accent,
                                  onEdit: () => _editScript(script),
                                  onDelete: () => _delete(script),
                                  onToggle: (val) => _toggleScript(script, val),
                                );
                              },
                            ),
                    ),
                  ],
                ),
    );
  }
}

class _StatChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final bool isDark;

  const _StatChip({
    required this.label,
    required this.icon,
    required this.color,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: color.withValues(alpha: 0.2),
            width: 0.7,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                fontFamily: AppTheme.fontDisplay,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScriptCard extends StatelessWidget {
  final UserScript script;
  final bool isDark;
  final bool isAmoled;
  final Color accent;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final ValueChanged<bool> onToggle;

  const _ScriptCard({
    required this.script,
    required this.isDark,
    required this.isAmoled,
    required this.accent,
    required this.onEdit,
    required this.onDelete,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.highContrastOf(context);
    final cardColor = script.isCss
        ? (isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen)
        : accent;
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textMuted = AppTheme.textMutedOf(isDark);

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? (isAmoled
                ? AppTheme.amoledCardBg
                : AppTheme.glassBg.withValues(alpha: 0.4))
            : AppTheme.lightGlassBg.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: highContrast
              ? (isDark ? AppTheme.hcBorderDark : AppTheme.hcBorderLight)
              : (script.enabled
                  ? cardColor.withValues(alpha: 0.4)
                  : AppTheme.hairlineBorder(isDark, isAmoled: isAmoled)),
          width: highContrast ? 1.4 : (script.enabled ? 1.0 : 0.6),
        ),
        boxShadow: script.enabled && !highContrast
            ? [
                BoxShadow(
                  color: cardColor.withValues(alpha: 0.08),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onEdit,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 8, 12),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: cardColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: cardColor.withValues(alpha: 0.2),
                      width: 0.7,
                    ),
                  ),
                  child: Icon(
                    script.isCss ? Icons.palette_outlined : Icons.code_rounded,
                    color: cardColor,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              script.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: textPrimary,
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          if (!script.enabled)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: textMuted.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'OFF',
                                style: TextStyle(
                                  color: textMuted,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 0.5,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(
                            Icons.link_rounded,
                            size: 11,
                            color: textMuted,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              script.urlPattern,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: textMuted,
                                fontSize: 11,
                                fontFamily: 'monospace',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Switch(
                  value: script.enabled,
                  activeThumbColor: AppTheme.lightSurface,
                  activeTrackColor: cardColor,
                  inactiveThumbColor:
                      isDark ? AppTheme.textMuted : AppTheme.lightTextMuted,
                  inactiveTrackColor:
                      isDark ? AppTheme.glassBorder : AppTheme.lightGlassBg,
                  trackOutlineColor: WidgetStateProperty.resolveWith(
                      (states) => Colors.transparent),
                  onChanged: onToggle,
                ),
                IconButton(
                  constraints: const BoxConstraints(
                    minWidth: DmxTokens.touchTargetMin,
                    minHeight: DmxTokens.touchTargetMin,
                  ),
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 18,
                    color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                  ),
                  tooltip: L10n.of(context, 'browser_delete'),
                  onPressed: onDelete,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ScriptResult {
  final String name;
  final String urlPattern;
  final String code;
  final bool isCss;
  final Set<ScriptPermission> permissions;
  _ScriptResult(
    this.name,
    this.urlPattern,
    this.code,
    this.isCss,
    this.permissions,
  );
}

class _ScriptEditorDialog extends StatefulWidget {
  final String initialName;
  final String initialUrlPattern;
  final String initialCode;
  final bool initialIsCss;
  final Set<ScriptPermission> initialPermissions;
  final Future<void> Function(_ScriptResult result) onSave;

  const _ScriptEditorDialog({
    this.initialName = '',
    this.initialUrlPattern = '',
    this.initialCode = '',
    this.initialIsCss = false,
    this.initialPermissions = const {
      ScriptPermission.domRead,
      ScriptPermission.domWrite,
    },
    required this.onSave,
  });

  @override
  State<_ScriptEditorDialog> createState() => _ScriptEditorDialogState();
}

class _ScriptEditorDialogState extends State<_ScriptEditorDialog> {
  late final TextEditingController _nameC;
  late final TextEditingController _urlC;
  late final CodeController _codeC;
  late bool _isCss;
  late Set<ScriptPermission> _permissions;
  String? _errorMessage;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _nameC = TextEditingController(text: widget.initialName);
    _urlC = TextEditingController(text: widget.initialUrlPattern);
    _codeC = CodeController(
      text: widget.initialCode,
      language: widget.initialIsCss ? css : javascript,
    );
    _isCss = widget.initialIsCss;
    _permissions = Set.from(widget.initialPermissions);
  }

  @override
  void dispose() {
    _nameC.dispose();
    _urlC.dispose();
    _codeC.dispose();
    super.dispose();
  }

  String _permissionLabel(ScriptPermission p, bool isRtl) {
    return switch (p) {
      ScriptPermission.domRead => isRtl ? 'قراءة DOM' : 'DOM Read',
      ScriptPermission.domWrite => isRtl ? 'تعديل DOM' : 'DOM Write',
      ScriptPermission.network => isRtl ? 'الشبكة' : 'Network',
      ScriptPermission.storage => isRtl ? 'التخزين' : 'Storage',
      ScriptPermission.cookies => isRtl ? 'ملفات الارتباط' : 'Cookies',
    };
  }

  Future<void> _handleSave(bool isRtl) async {
    if (_isSaving) return;
    final code = _codeC.text.trim();

    // Parse optional ==UserScript== header to auto-fill blank fields or catch
    // unclosed metadata blocks.
    if (!_isCss) {
      final meta =
          ScriptManagerScreen.parseUserScriptMetadata(code, isRtl: isRtl);
      if (meta.error != null) {
        setState(() => _errorMessage = meta.error);
        return;
      }
      if (_nameC.text.trim().isEmpty &&
          meta.name != null &&
          meta.name!.isNotEmpty) {
        _nameC.text = meta.name!;
      }
      if (_urlC.text.trim().isEmpty &&
          meta.matchPattern != null &&
          meta.matchPattern!.isNotEmpty) {
        _urlC.text = meta.matchPattern!;
      }
    }

    final name = _nameC.text.trim();
    final pattern = _urlC.text.trim();

    if (name.isEmpty) {
      setState(() => _errorMessage =
          isRtl ? 'يرجى إدخال اسم السكريبت' : 'Please enter script name');
      return;
    }

    final patternErr =
        ScriptManagerScreen.validateUrlPattern(pattern, isRtl: isRtl);
    if (patternErr != null) {
      setState(() => _errorMessage = patternErr);
      return;
    }

    if (code.isEmpty) {
      setState(() => _errorMessage =
          isRtl ? 'يرجى إدخال الكود' : 'Please enter script code');
      return;
    }

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      await widget.onSave(
        _ScriptResult(name, pattern, code, _isCss, _permissions),
      );
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _errorMessage = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isAmoled = isDark && settings.isAmoledMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final screenSize = MediaQuery.sizeOf(context);
    final dialogWidth = math.min(screenSize.width - 32.0, 520.0);

    // Use Dialog + explicit ConstrainedBox instead of AlertDialog so Flutter's
    // IntrinsicWidth never queries CodeField (which cannot compute dry/intrinsic
    // layout without throwing a framework assertion).
    return Dialog(
      backgroundColor: AppTheme.surfaceColor(isDark, isAmoled: isAmoled)
          .withValues(alpha: 0.98),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(
          color: AppTheme.hairlineBorder(
            isDark,
            isAmoled: isAmoled,
            strong: true,
          ),
        ),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: dialogWidth,
          maxHeight: math.max(260.0, screenSize.height * 0.88),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Title header
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        widget.initialName.isEmpty
                            ? Icons.add_rounded
                            : Icons.edit_rounded,
                        color: accent,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        widget.initialName.isEmpty
                            ? L10n.of(context, 'browser_add_script')
                            : L10n.of(context, 'browser_edit_script'),
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.textPrimaryOf(isDark),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),

                // Scrollable form body
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_errorMessage != null) ...[
                          Container(
                            padding: const EdgeInsets.all(10),
                            margin: const EdgeInsets.only(bottom: 10),
                            decoration: BoxDecoration(
                              color: (isDark
                                  ? AppTheme.errorBgOnDark
                                  : AppTheme.errorBgOnLight),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: (isDark
                                        ? AppTheme.neonRed
                                        : AppTheme.lightNeonRed)
                                    .withValues(alpha: 0.4),
                                width: 0.8,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.error_outline_rounded,
                                  size: 16,
                                  color: isDark
                                      ? AppTheme.errorOnDark
                                      : AppTheme.errorOnLight,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _errorMessage!,
                                    style: TextStyle(
                                      color: isDark
                                          ? AppTheme.errorOnDark
                                          : AppTheme.errorOnLight,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        TextField(
                          controller: _nameC,
                          onChanged: (_) {
                            if (_errorMessage != null) {
                              setState(() => _errorMessage = null);
                            }
                          },
                          decoration: InputDecoration(
                            labelText: L10n.of(context, 'browser_script_name'),
                            prefixIcon: Icon(
                              Icons.label_outline,
                              size: 18,
                              color: accent,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: _urlC,
                          onChanged: (_) {
                            if (_errorMessage != null) {
                              setState(() => _errorMessage = null);
                            }
                          },
                          decoration: InputDecoration(
                            labelText:
                                L10n.of(context, 'browser_script_url_pattern'),
                            hintText: '*://*.example.com/*',
                            prefixIcon: Icon(
                              Icons.link_rounded,
                              size: 18,
                              color: accent,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          keyboardType: TextInputType.url,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          L10n.of(context, 'browser_script_type'),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: AppTheme.textSecondaryOf(isDark),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: ChoiceChip(
                                label: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.code,
                                        size: 14,
                                        color: !_isCss ? accent : null),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        L10n.of(context, 'browser_script_js'),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                selected: !_isCss,
                                onSelected: (_) => setState(() {
                                  _isCss = false;
                                  _codeC.language = javascript;
                                }),
                                selectedColor: accent.withValues(alpha: 0.15),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: ChoiceChip(
                                label: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.palette_outlined,
                                        size: 14,
                                        color: _isCss ? accent : null),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        L10n.of(context, 'browser_script_css'),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                selected: _isCss,
                                onSelected: (_) => setState(() {
                                  _isCss = true;
                                  _codeC.language = css;
                                }),
                                selectedColor: accent.withValues(alpha: 0.15),
                              ),
                            ),
                          ],
                        ),
                        if (!_isCss) ...[
                          const SizedBox(height: 10),
                          Text(
                            isRtl ? 'الصلاحيات' : 'Permissions',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: AppTheme.textSecondaryOf(isDark),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: ScriptPermission.values
                                .where((p) =>
                                    p != ScriptPermission.cookies ||
                                    _permissions.contains(p))
                                .map((perm) {
                              final selected = _permissions.contains(perm);
                              return FilterChip(
                                label: Text(
                                  _permissionLabel(perm, isRtl),
                                  style: const TextStyle(fontSize: 11),
                                ),
                                selected: selected,
                                selectedColor: accent.withValues(alpha: 0.16),
                                onSelected: (val) {
                                  setState(() {
                                    if (val) {
                                      _permissions.add(perm);
                                    } else {
                                      _permissions.remove(perm);
                                    }
                                  });
                                },
                              );
                            }).toList(),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Container(
                          decoration: BoxDecoration(
                            color: isDark
                                ? (isAmoled
                                    ? AppTheme.amoledCardBg
                                    : AppTheme.bgSunken)
                                : AppTheme.lightBgSunken,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: accent.withValues(alpha: 0.25),
                              width: 1,
                            ),
                          ),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                L10n.of(context, 'browser_script_code'),
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: AppTheme.textSecondaryOf(isDark),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Localizations.override(
                                context: context,
                                locale: const Locale('en'),
                                delegates: const [
                                  flutter_material
                                      .DefaultMaterialLocalizations.delegate,
                                ],
                                child: flutter_material.Theme(
                                  data: isDark
                                      ? flutter_material.ThemeData.dark()
                                      : flutter_material.ThemeData.light(),
                                  child: flutter_material.Material(
                                    type: flutter_material
                                        .MaterialType.transparency,
                                    child: CodeField(
                                      controller: _codeC,
                                      minLines: 7,
                                      maxLines: 11,
                                      textStyle: TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 12,
                                        color: AppTheme.textPrimaryOf(isDark),
                                      ),
                                      background: Colors.transparent,
                                      lineNumberStyle: LineNumberStyle(
                                        textStyle: TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 11,
                                          color: AppTheme.textMutedOf(isDark),
                                        ),
                                      ),
                                      onChanged: (_) {
                                        if (_errorMessage != null) {
                                          setState(() => _errorMessage = null);
                                        }
                                      },
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),

                // Action buttons
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: _isSaving
                          ? null
                          : () => Navigator.pop(context, false),
                      child: Text(L10n.of(context, 'browser_cancel_uppercase')),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(88, 48),
                        backgroundColor: accent,
                        foregroundColor: AppTheme.inkOn(accent),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: _isSaving ? null : () => _handleSave(isRtl),
                      child: _isSaving
                          ? SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppTheme.inkOn(accent),
                              ),
                            )
                          : Text(L10n.of(context, 'browser_save_btn')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
