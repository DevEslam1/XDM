import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/domain_rule_store.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/widgets/themed_snackbar.dart';

/// Full management screen for per-domain download rules (custom save folder,
/// thread count, speed cap, category, custom headers, and auto-unarchive).
class DomainRulesScreen extends StatefulWidget {
  const DomainRulesScreen({super.key});

  @override
  State<DomainRulesScreen> createState() => _DomainRulesScreenState();
}

class _DomainRulesScreenState extends State<DomainRulesScreen> {
  final DomainRuleStore _store = DomainRuleStore();
  List<DomainRule> _rules = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await _store.listRules();
    if (!mounted) return;
    setState(() {
      _rules = list;
      _loading = false;
    });
  }

  Future<void> _openEditor([DomainRule? existing]) async {
    final isRtl = L10n.isRtl(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;

    final hostCtrl = TextEditingController(text: existing?.host ?? '');
    final pathCtrl = TextEditingController(text: existing?.savePath ?? '');
    final threadsCtrl = TextEditingController(
      text: existing?.threadCount != null ? '${existing!.threadCount}' : '',
    );
    final speedCtrl = TextEditingController(
      text:
          existing?.speedLimitKbps != null ? '${existing!.speedLimitKbps}' : '',
    );
    final headersCtrl = TextEditingController(
      text: existing == null || existing.customHeaders.isEmpty
          ? ''
          : existing.customHeaders.entries
              .map((e) => '${e.key}: ${e.value}')
              .join('\n'),
    );
    var category = existing?.category ?? '';
    var autoUnarchive = existing?.autoUnarchive ?? false;
    var deleteAfter = existing?.deleteArchiveAfterExtract ?? false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
          title: Text(
            existing == null
                ? (isRtl ? 'إضافة قاعدة دومين' : 'Add Domain Rule')
                : (isRtl ? 'تعديل قاعدة الدومين' : 'Edit Domain Rule'),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: hostCtrl,
                  decoration: InputDecoration(
                    labelText: isRtl
                        ? 'الدومين (مثال: *.example.com)'
                        : 'Host or wildcard (e.g. *.example.com)',
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: pathCtrl,
                        decoration: InputDecoration(
                          labelText: isRtl
                              ? 'مجلد الحفظ (اختياري)'
                              : 'Save Folder (optional)',
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: isRtl ? 'اختر مجلد' : 'Pick folder',
                      icon: Icon(Icons.folder_open_rounded, color: accent),
                      onPressed: () async {
                        // ignore: deprecated_member_use
                        final picked = await FilePicker.getDirectoryPath();
                        if (picked != null && picked.isNotEmpty) {
                          setDlgState(() => pathCtrl.text = picked);
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: threadsCtrl,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: isRtl ? 'عدد الخيوط' : 'Threads',
                          hintText: '8',
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: speedCtrl,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: isRtl ? 'الحد (KB/s)' : 'Limit (KB/s)',
                          hintText: '0 = ∞',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: category.isEmpty ? null : category,
                  decoration: InputDecoration(
                    labelText: isRtl ? 'الفئة (اختياري)' : 'Category (optional)',
                  ),
                  items: const [
                    'Video',
                    'Audio',
                    'Documents',
                    'Compressed',
                    'Programs',
                    'Other',
                  ]
                      .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                      .toList(),
                  onChanged: (v) => setDlgState(() => category = v ?? ''),
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  activeThumbColor: accent,
                  title: Text(
                    isRtl
                        ? 'فك الضغط تلقائياً (.zip/.tar.gz)'
                        : 'Auto-unarchive (.zip/.tar.gz)',
                  ),
                  value: autoUnarchive,
                  onChanged: (v) => setDlgState(() {
                    autoUnarchive = v;
                    if (!v) deleteAfter = false;
                  }),
                ),
                if (autoUnarchive)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeThumbColor: accent,
                    title: Text(
                      isRtl
                          ? 'حذف الأرشيف بعد فك الضغط'
                          : 'Delete archive after extract',
                    ),
                    value: deleteAfter,
                    onChanged: (v) => setDlgState(() => deleteAfter = v),
                  ),
                const SizedBox(height: 8),
                TextField(
                  controller: headersCtrl,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: isRtl
                        ? 'ترويسات مخصصة (Key: Value لكل سطر)'
                        : 'Custom Headers (Key: Value per line)',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(isRtl ? 'إلغاء' : 'Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(isRtl ? 'حفظ' : 'Save'),
            ),
          ],
        ),
      ),
    );

    if (saved == true) {
      final host = DomainRuleStore.normalizeRuleHost(hostCtrl.text);
      if (host.isEmpty) {
        if (mounted) {
          ThemedSnackbar.show(context, message: isRtl ? 'أدخل اسم دومين صحيح' : 'Please enter a valid host', color: AppTheme.neonRed, icon: Icons.error_outline, isDarkMode: Theme.of(context).brightness == Brightness.dark);
        }
      } else {
        final headers = <String, String>{};
        for (final line in headersCtrl.text.split('\n')) {
          final sep = line.indexOf(':');
          if (sep > 0) {
            final k = line.substring(0, sep).trim();
            final v = line.substring(sep + 1).trim();
            if (k.isNotEmpty && v.isNotEmpty) headers[k] = v;
          }
        }
        if (existing != null && existing.host != host) {
          await _store.removeRule(existing.host);
        }
        await _store.setRule(
          DomainRule(
            host: host,
            savePath: pathCtrl.text.trim().isEmpty ? null : pathCtrl.text.trim(),
            threadCount: int.tryParse(threadsCtrl.text.trim()),
            speedLimitKbps: int.tryParse(speedCtrl.text.trim()),
            autoUnarchive: autoUnarchive,
            deleteArchiveAfterExtract: deleteAfter,
            category: category.isEmpty ? null : category,
            customHeaders: headers,
          ),
        );
        await _load();
        if (mounted) {
          ThemedSnackbar.show(context, message: isRtl ? 'تم حفظ القاعدة' : 'Domain rule saved', color: AppTheme.neonGreen, icon: Icons.check_circle_outline, isDarkMode: Theme.of(context).brightness == Brightness.dark);
        }
      }
    }

    hostCtrl.dispose();
    pathCtrl.dispose();
    threadsCtrl.dispose();
    speedCtrl.dispose();
    headersCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final surface = isDark ? AppTheme.surface : AppTheme.lightSurface;
    final border = isDark ? AppTheme.border : AppTheme.lightBorder;
    final muted = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          isRtl ? 'قواعد الدومين وفك الضغط' : 'Domain Rules & Auto-Unarchive',
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: accent,
        foregroundColor: AppTheme.inkOn(accent),
        onPressed: () => _openEditor(),
        icon: const Icon(Icons.add_rounded),
        label: Text(isRtl ? 'قاعدة جديدة' : 'New Rule'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _rules.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      isRtl
                          ? 'لا توجد قواعد دومين بعد.\nأضف قاعدة لتحديد مجلد حفظ أو سرعة أو فك ضغط تلقائي لموقع معين.'
                          : 'No domain rules yet.\nAdd a rule to customize save folder, speed cap, headers, or auto-unarchive per site.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: muted),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                  itemCount: _rules.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (ctx, i) {
                    final r = _rules[i];
                    final chips = <String>[
                      if (r.threadCount != null) '${r.threadCount} threads',
                      if (r.speedLimitKbps != null)
                        r.speedLimitKbps == 0
                            ? (isRtl ? 'سرعة مفتوحة' : 'Unlimited')
                            : '${r.speedLimitKbps} KB/s',
                      if (r.autoUnarchive)
                        isRtl ? 'فك ضغط تلقائي' : 'Auto-unarchive',
                      if (r.category != null) r.category!,
                      if (r.customHeaders.isNotEmpty)
                        '${r.customHeaders.length} headers',
                    ];
                    return Container(
                      decoration: BoxDecoration(
                        color: surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: border),
                      ),
                      child: ListTile(
                        title: Text(
                          r.host,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (r.savePath != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  r.savePath!,
                                  style: TextStyle(fontSize: 12, color: muted),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            if (chips.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  children: chips
                                      .map(
                                        (c) => Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: accent.withValues(alpha: 0.14),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: Text(
                                            c,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: accent,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      )
                                      .toList(),
                                ),
                              ),
                          ],
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: isRtl ? 'تعديل' : 'Edit',
                              icon: const Icon(Icons.edit_outlined, size: 20),
                              onPressed: () => _openEditor(r),
                            ),
                            IconButton(
                              tooltip: isRtl ? 'حذف' : 'Delete',
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                size: 20,
                                color: isDark
                                    ? AppTheme.neonRed
                                    : AppTheme.lightNeonRed,
                              ),
                              onPressed: () async {
                                await _store.removeRule(r.host);
                                await _load();
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
