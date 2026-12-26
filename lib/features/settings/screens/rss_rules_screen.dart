import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/power_automation_coordinator.dart';
import '../../../core/services/rss/rss_feed_service.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/widgets/themed_snackbar.dart';

/// Management screen for RSS/Atom regex auto-download rules with live feed
/// preview testing.
class RssRulesScreen extends StatefulWidget {
  const RssRulesScreen({super.key});

  @override
  State<RssRulesScreen> createState() => _RssRulesScreenState();
}

class _RssRulesScreenState extends State<RssRulesScreen> {
  final RssFeedService _service = RssFeedService();
  List<RssAutoDownloadRule> _rules = const [];
  bool _loading = true;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await _service.loadRules();
    if (!mounted) return;
    setState(() {
      _rules = list;
      _loading = false;
    });
  }

  Future<void> _saveRules(List<RssAutoDownloadRule> next) async {
    await _service.saveRules(next);
    PowerAutomationCoordinator.instance?.pollRssNow();
    if (!mounted) return;
    setState(() => _rules = next);
  }

  Future<void> _testRule(RssAutoDownloadRule rule) async {
    if (_testing) return;
    final isRtl = L10n.isRtl(context);
    setState(() => _testing = true);
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 15),
        responseType: ResponseType.plain,
      ),
    );
    try {
      final resp = await dio.get<String>(rule.feedUrl);
      final xml = resp.data ?? '';
      final items = RssFeedService.parseFeedXml(xml);
      final matched = items.where(rule.matches).toList();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            isRtl
                ? 'نتائج اختبار RSS (${matched.length}/${items.length})'
                : 'RSS Match Preview (${matched.length}/${items.length})',
          ),
          content: SizedBox(
            width: 360,
            child: matched.isEmpty
                ? Text(
                    isRtl
                        ? 'لم تطابق أي عناصر هذه القاعدة حالياً.'
                        : 'No items in this feed currently match this rule.',
                  )
                : ListView.separated(
                    shrinkWrap: true,
                    itemCount: matched.length > 15 ? 15 : matched.length,
                    separatorBuilder: (_, __) => const Divider(height: 12),
                    itemBuilder: (_, idx) {
                      final it = matched[idx];
                      final sizeMb = it.sizeBytes > 0
                          ? '${(it.sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB'
                          : '';
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            it.title,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (sizeMb.isNotEmpty)
                            Text(
                              sizeMb,
                              style: const TextStyle(fontSize: 12),
                            ),
                        ],
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(isRtl ? 'إغلاق' : 'Close'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        ThemedSnackbar.show(context, message: isRtl ? 'فشل جلب الخلاصة: $e' : 'Failed to fetch feed: $e', color: AppTheme.neonRed, icon: Icons.error_outline, isDarkMode: Theme.of(context).brightness == Brightness.dark);
      }
    } finally {
      dio.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _openEditor([RssAutoDownloadRule? existing]) async {
    final isRtl = L10n.isRtl(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;

    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final urlCtrl = TextEditingController(text: existing?.feedUrl ?? '');
    final incCtrl = TextEditingController(text: existing?.includeRegex ?? '');
    final excCtrl = TextEditingController(text: existing?.excludeRegex ?? '');
    final minMbCtrl = TextEditingController(
      text: existing?.minSizeBytes != null && existing!.minSizeBytes! > 0
          ? '${(existing.minSizeBytes! / (1024 * 1024)).round()}'
          : '',
    );
    final maxMbCtrl = TextEditingController(
      text: existing?.maxSizeBytes != null && existing!.maxSizeBytes! > 0
          ? '${(existing.maxSizeBytes! / (1024 * 1024)).round()}'
          : '',
    );
    final pathCtrl = TextEditingController(text: existing?.savePath ?? '');

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
        title: Text(
          existing == null
              ? (isRtl ? 'إضافة قاعدة RSS' : 'Add RSS Rule')
              : (isRtl ? 'تعديل قاعدة RSS' : 'Edit RSS Rule'),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(
                  labelText: isRtl ? 'اسم القاعدة' : 'Rule Name',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: urlCtrl,
                decoration: InputDecoration(
                  labelText: isRtl ? 'رابط خلاصة RSS/Atom' : 'RSS/Atom Feed URL',
                  hintText: 'https://...',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: incCtrl,
                decoration: InputDecoration(
                  labelText: isRtl ? 'مطابقة Regex (Include)' : 'Include Regex',
                  hintText: r'1080p|x265',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: excCtrl,
                decoration: InputDecoration(
                  labelText: isRtl
                      ? 'استبعاد Regex (اختياري)'
                      : 'Exclude Regex (optional)',
                  hintText: r'CAM|Sample',
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: minMbCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: isRtl ? 'أقل حجم (MB)' : 'Min Size (MB)',
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: maxMbCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: isRtl ? 'أقصى حجم (MB)' : 'Max Size (MB)',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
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
                    icon: Icon(Icons.folder_open_rounded, color: accent),
                    onPressed: () async {
                      // ignore: deprecated_member_use
                        final picked = await FilePicker.getDirectoryPath();
                      if (picked != null && picked.isNotEmpty) {
                        pathCtrl.text = picked;
                      }
                    },
                  ),
                ],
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
    );

    if (saved == true) {
      final name = nameCtrl.text.trim();
      final url = urlCtrl.text.trim();
      if (name.isEmpty || url.isEmpty) {
        if (mounted) {
          ThemedSnackbar.show(context, message: isRtl ? 'الاسم ورابط الخلاصة مطلوبان' : 'Name and Feed URL are required', color: AppTheme.neonRed, icon: Icons.error_outline, isDarkMode: Theme.of(context).brightness == Brightness.dark);
        }
      } else {
        final incPattern = incCtrl.text.trim();
        final excPattern = excCtrl.text.trim();
        String? regexError;
        if (incPattern.isNotEmpty) {
          try {
            RegExp(incPattern);
          } catch (_) {
            regexError = isRtl
                ? 'تعبير التضمين (Include Regex) غير صالح'
                : 'Invalid Include Regex pattern';
          }
        }
        if (regexError == null && excPattern.isNotEmpty) {
          try {
            RegExp(excPattern);
          } catch (_) {
            regexError = isRtl
                ? 'تعبير الاستبعاد (Exclude Regex) غير صالح'
                : 'Invalid Exclude Regex pattern';
          }
        }
        if (regexError != null) {
          if (mounted) {
            ThemedSnackbar.show(
              context,
              message: regexError,
              color: AppTheme.neonRed,
              icon: Icons.error_outline,
              isDarkMode: Theme.of(context).brightness == Brightness.dark,
            );
          }
          nameCtrl.dispose();
          urlCtrl.dispose();
          incCtrl.dispose();
          excCtrl.dispose();
          minMbCtrl.dispose();
          maxMbCtrl.dispose();
          pathCtrl.dispose();
          return;
        }
        final minMb = int.tryParse(minMbCtrl.text.trim());
        final maxMb = int.tryParse(maxMbCtrl.text.trim());
        final updatedRule = RssAutoDownloadRule(
          id: existing?.id ?? const Uuid().v4(),
          name: name,
          feedUrl: url,
          includeRegex: incPattern,
          excludeRegex: excPattern.isEmpty ? null : excPattern,
          minSizeBytes: minMb != null && minMb > 0 ? minMb * 1024 * 1024 : null,
          maxSizeBytes: maxMb != null && maxMb > 0 ? maxMb * 1024 * 1024 : null,
          savePath: pathCtrl.text.trim().isEmpty ? null : pathCtrl.text.trim(),
          category: existing?.category,
          enabled: existing?.enabled ?? true,
        );
        final next = List<RssAutoDownloadRule>.from(_rules);
        final idx = next.indexWhere((r) => r.id == updatedRule.id);
        if (idx >= 0) {
          next[idx] = updatedRule;
        } else {
          next.add(updatedRule);
        }
        await _saveRules(next);
      }
    }

    nameCtrl.dispose();
    urlCtrl.dispose();
    incCtrl.dispose();
    excCtrl.dispose();
    minMbCtrl.dispose();
    maxMbCtrl.dispose();
    pathCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final surface = isDark ? AppTheme.surface : AppTheme.lightSurface;
    final border = isDark ? AppTheme.border : AppTheme.lightBorder;
    final muted = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          isRtl ? 'تحميل RSS التلقائي' : 'RSS Regex Auto-Downloader',
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: accent,
        foregroundColor: AppTheme.inkOn(accent),
        onPressed: () => _openEditor(),
        icon: const Icon(Icons.rss_feed_rounded),
        label: Text(isRtl ? 'قاعدة RSS' : 'Add RSS Rule'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _rules.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      isRtl
                          ? 'لا توجد قواعد RSS بعد.\nأضف رابط خلاصة وفلتر Regex لتحميل التورنت أو الملفات المطابقة تلقائياً.'
                          : 'No RSS rules yet.\nAdd a feed URL and regex filter to auto-download matching torrents or enclosures.',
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
                    return Container(
                      decoration: BoxDecoration(
                        color: surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: border),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    r.name,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Switch(
                                  activeThumbColor: accent,
                                  value: r.enabled,
                                  onChanged: (val) async {
                                    final next =
                                        List<RssAutoDownloadRule>.from(_rules);
                                    next[i] = RssAutoDownloadRule(
                                      id: r.id,
                                      name: r.name,
                                      feedUrl: r.feedUrl,
                                      includeRegex: r.includeRegex,
                                      excludeRegex: r.excludeRegex,
                                      minSizeBytes: r.minSizeBytes,
                                      maxSizeBytes: r.maxSizeBytes,
                                      savePath: r.savePath,
                                      category: r.category,
                                      enabled: val,
                                    );
                                    await _saveRules(next);
                                  },
                                ),
                              ],
                            ),
                            Text(
                              r.feedUrl,
                              style: TextStyle(fontSize: 12, color: muted),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (r.includeRegex.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Text(
                                  'Regex: ${r.includeRegex}${r.excludeRegex != null ? '  |  Exclude: ${r.excludeRegex}' : ''}',
                                  style: TextStyle(fontSize: 12, color: accent),
                                ),
                              ),
                            const SizedBox(height: 8),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                TextButton.icon(
                                  onPressed:
                                      _testing ? null : () => _testRule(r),
                                  icon: const Icon(Icons.play_arrow_rounded,
                                      size: 18),
                                  label: Text(
                                    isRtl ? 'اختبار الآن' : 'Test Feed',
                                  ),
                                ),
                                IconButton(
                                  tooltip: isRtl ? 'تعديل' : 'Edit',
                                  icon:
                                      const Icon(Icons.edit_outlined, size: 20),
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
                                    final next =
                                        List<RssAutoDownloadRule>.from(_rules)
                                          ..removeAt(i);
                                    await _saveRules(next);
                                  },
                                ),
                              ],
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
