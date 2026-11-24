part of 'browser_screen.dart';

/// Custom home-page shortcut CRUD (add/save/load/remove).
mixin _ShortcutsMixin on _BrowserScreenStateBase {
  @override
  Future<void> _showAddShortcutDialog() async {
    final isDark = context.read<SettingsProvider>().isDarkMode;
    final isRtl = L10n.isRtl(context);

    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (context) => _AddShortcutDialog(isDark: isDark, isRtl: isRtl),
    );

    if (!mounted || result == null) return;
    final title = result['title']?.trim() ?? '';
    var url = result['url']?.trim() ?? '';
    if (url.isEmpty) return;

    final lower = url.toLowerCase();
    if (lower.startsWith('javascript:') ||
        lower.startsWith('data:') ||
        lower.startsWith('vbscript:')) {
      return;
    }
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      url = 'https://$url';
    }
    setState(() {
      _userCustomShortcuts.add({
        'title': title.isNotEmpty ? title : url,
        'url': url,
      });
    });
    await _saveCustomShortcuts(); // Bug #8 fix: persist to SharedPreferences
  }

  Future<void> _saveCustomShortcuts() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          'browser_custom_shortcuts', jsonEncode(_userCustomShortcuts));
    } catch (e) {
      _log.warning('Failed to save custom shortcuts: $e');
    }
  }

  @override
  Future<void> _loadCustomShortcuts() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('browser_custom_shortcuts');
      if (raw != null) {
        final list = jsonDecode(raw) as List<dynamic>;
        if (mounted) {
          setState(() {
            _userCustomShortcuts.clear();
            for (final item in list) {
              Map<String, String> entry;
              if (item is Map<String, dynamic>) {
                entry = item.map((k, v) => MapEntry(k, v.toString()));
              } else if (item is Map) {
                entry =
                    item.map((k, v) => MapEntry(k.toString(), v.toString()));
              } else {
                continue;
              }
              final url = entry['url']?.trim() ?? '';
              if (url.isEmpty) continue;
              final title =
                  (entry['title']?.isNotEmpty ?? false) ? entry['title']! : url;
              _userCustomShortcuts.add({
                'title': title,
                'url': url,
              });
            }
          });
        }
      }
    } catch (e) {
      _log.warning('Failed to load custom shortcuts: $e');
    }
  }

  @override
  Future<void> _removeCustomShortcut(Map<String, String> shortcut) async {
    final isDark = context.read<SettingsProvider>().isDarkMode;
    final isRtl = L10n.isRtl(context);

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            isRtl ? 'حذف الاختصار' : 'Remove Shortcut',
            style: TextStyle(
                color:
                    isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary),
          ),
          content: Text(
            isRtl
                ? 'هل تريد حذف هذا الاختصار؟'
                : 'Remove "${shortcut['title']}" from your shortcuts?',
            style: TextStyle(
                color: isDark
                    ? AppTheme.textSecondary
                    : AppTheme.lightTextSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(isRtl ? 'إلغاء' : 'Cancel'),
            ),
            ElevatedButton(
              style:
                  ElevatedButton.styleFrom(backgroundColor: AppTheme.neonRed),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(isRtl ? 'حذف' : 'Remove',
                  style: TextStyle(color: AppTheme.inkOn(AppTheme.neonRed))),
            ),
          ],
        );
      },
    );

    if (confirm == true && mounted) {
      setState(() {
        _userCustomShortcuts.remove(shortcut);
      });
      await _saveCustomShortcuts(); // Bug #8 fix: persist removal to SharedPreferences
    }
  }
}

class _AddShortcutDialog extends StatefulWidget {
  final bool isDark;
  final bool isRtl;

  const _AddShortcutDialog({
    required this.isDark,
    required this.isRtl,
  });

  @override
  State<_AddShortcutDialog> createState() => _AddShortcutDialogState();
}

class _AddShortcutDialogState extends State<_AddShortcutDialog> {
  late final TextEditingController _titleController = TextEditingController();
  late final TextEditingController _urlController = TextEditingController();

  @override
  void dispose() {
    _titleController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  void _submit() {
    final url = _urlController.text.trim();
    if (url.isEmpty) return;
    Navigator.of(context).pop(<String, String>{
      'title': _titleController.text.trim(),
      'url': url,
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor:
          widget.isDark ? AppTheme.surface : AppTheme.lightSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text(
        widget.isRtl ? 'إضافة اختصار جديد' : 'Add Custom Shortcut',
        style: TextStyle(
          color: widget.isDark
              ? AppTheme.textPrimary
              : AppTheme.lightTextPrimary,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _titleController,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: widget.isRtl ? 'العنوان' : 'Title',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _urlController,
              autofocus: true,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: widget.isRtl ? 'الرابط (URL)' : 'URL',
                hintText: 'https://example.com',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.isRtl ? 'إلغاء' : 'Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(widget.isRtl ? 'إضافة' : 'Add'),
        ),
      ],
    );
  }
}
