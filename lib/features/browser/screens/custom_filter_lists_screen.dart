import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/widgets/themed_snackbar.dart';
import '../../settings/provider/settings_provider.dart';
import '../models/filter_subscription.dart';
import '../services/adblock_filter_updater.dart';

/// Screen for managing custom HTTPS AdBlock filter list subscriptions.
class CustomFilterListsScreen extends StatefulWidget {
  const CustomFilterListsScreen({super.key});

  @override
  State<CustomFilterListsScreen> createState() =>
      _CustomFilterListsScreenState();
}

class _CustomFilterListsScreenState extends State<CustomFilterListsScreen> {
  final AdBlockFilterUpdater _updater = AdBlockFilterUpdater.instance;
  List<FilterSubscription> _subscriptions = [];
  bool _loading = true;
  final Set<String> _refreshingIds = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await _updater.loadCustomSubscriptions();
    if (!mounted) return;
    setState(() {
      _subscriptions = list;
      _loading = false;
    });
  }

  Future<void> _addSubscription({
    required String name,
    required String url,
  }) async {
    final isDark = context.read<SettingsProvider>().isDarkMode;
    final isRtl = L10n.isRtl(context);
    final res = await _updater.addCustomSubscription(name: name, url: url);
    if (!mounted) return;
    if (!res.ok || res.subscription == null) {
      ThemedSnackbar.show(
        context,
        message: res.error ??
            (isRtl ? 'تعذر إضافة القائمة' : 'Could not add filter list'),
        icon: Icons.error_outline_rounded,
        color: AppTheme.neonRed,
        isDarkMode: isDark,
      );
      return;
    }
    await _load();
    if (!mounted) return;
    await _refreshOne(res.subscription!.id);
  }

  Future<void> _refreshOne(String id) async {
    if (_refreshingIds.contains(id)) return;
    setState(() => _refreshingIds.add(id));
    final isDark = context.read<SettingsProvider>().isDarkMode;
    final isRtl = L10n.isRtl(context);
    try {
      final updated = await _updater.refreshCustomSubscription(id);
      await _load();
      if (!mounted) return;
      if (updated.lastError != null) {
        ThemedSnackbar.show(
          context,
          message: updated.lastError!,
          icon: Icons.warning_amber_rounded,
          color: AppTheme.neonAmber,
          isDarkMode: isDark,
        );
      } else {
        ThemedSnackbar.show(
          context,
          message: isRtl
              ? 'تم تحديث ${updated.name} (${updated.ruleCount} قاعدة)'
              : 'Updated ${updated.name} (${updated.ruleCount} rules)',
          icon: Icons.check_circle_outline_rounded,
          color: AppTheme.neonGreen,
          isDarkMode: isDark,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _refreshingIds.remove(id));
      }
    }
  }

  Future<void> _showAddDialog() async {
    final isDark = context.read<SettingsProvider>().isDarkMode;
    final isRtl = L10n.isRtl(context);
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(
          isRtl ? 'إضافة قائمة فلاتر مخصصة' : 'Add Custom Filter List',
          style: TextStyle(
            color: AppTheme.textPrimaryOf(isDark),
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: InputDecoration(
                labelText: isRtl ? 'اسم القائمة' : 'List name',
                hintText: 'EasyList Custom',
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: urlCtrl,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: isRtl ? 'رابط القائمة (HTTPS فقط)' : 'HTTPS URL',
                hintText: 'https://example.com/filters.txt',
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(isRtl ? 'إلغاء' : 'Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: AppTheme.inkOn(accent),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(isRtl ? 'إضافة' : 'Add'),
          ),
        ],
      ),
    );
    final name = nameCtrl.text.trim();
    final url = urlCtrl.text.trim();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      nameCtrl.dispose();
      urlCtrl.dispose();
    });
    if (confirmed == true && url.isNotEmpty) {
      await _addSubscription(
        name: name.isNotEmpty ? name : (Uri.tryParse(url)?.host ?? 'Custom'),
        url: url,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final textClr = AppTheme.textPrimaryOf(isDark);
    final subClr = AppTheme.textSecondaryOf(isDark);
    final existingUrls =
        _subscriptions.map((s) => s.url.trim().toLowerCase()).toSet();

    return Scaffold(
      backgroundColor: settings.isAmoledMode
          ? AppTheme.amoledBackground
          : (isDark ? AppTheme.background : AppTheme.lightBackground),
      appBar: AppBar(
        title: Text(
          isRtl ? 'قوائم الفلاتر المخصصة' : 'Custom Filter Lists',
          style: TextStyle(color: textClr, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: IconThemeData(color: textClr),
        actions: [
          IconButton(
            tooltip: isRtl ? 'إضافة قائمة' : 'Add filter list',
            icon: Icon(Icons.add_rounded, color: accent),
            onPressed: () {
              HapticHelper.triggerHaptic(settings);
              _showAddDialog();
            },
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  isRtl ? 'قوائم جاهزة موصى بها' : 'Recommended Presets',
                  style: TextStyle(
                    color: subClr,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: FilterSubscription.presets.map((preset) {
                    final added =
                        existingUrls.contains(preset.url.toLowerCase());
                    return ActionChip(
                      avatar: Icon(
                        added ? Icons.check_rounded : Icons.add_rounded,
                        size: 16,
                        color: added ? AppTheme.neonGreen : accent,
                      ),
                      label: Text(
                        isRtl ? preset.nameAr : preset.name,
                        style: TextStyle(color: textClr, fontSize: 12),
                      ),
                      onPressed: added
                          ? null
                          : () {
                              HapticHelper.triggerHaptic(settings);
                              _addSubscription(
                                name: isRtl ? preset.nameAr : preset.name,
                                url: preset.url,
                              );
                            },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 20),
                Text(
                  isRtl
                      ? 'الاشتراكات الحالية (${_subscriptions.length}/${AdBlockFilterUpdater.maxCustomSubscriptions})'
                      : 'Active Subscriptions (${_subscriptions.length}/${AdBlockFilterUpdater.maxCustomSubscriptions})',
                  style: TextStyle(
                    color: subClr,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                if (_subscriptions.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: isDark ? AppTheme.surface : AppTheme.lightSurface,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      isRtl
                          ? 'لم تضف أي قوائم فلاتر مخصصة بعد. اختر من القوائم الجاهزة بالأعلى أو أضف رابط HTTPS.'
                          : 'No custom filter lists added yet. Pick a preset above or add any HTTPS EasyList/uBlock URL.',
                      style: TextStyle(color: subClr, fontSize: 13),
                    ),
                  )
                else
                  ..._subscriptions.map((sub) {
                    final isRefreshing = _refreshingIds.contains(sub.id);
                    final subtitleText = sub.lastError != null
                        ? sub.lastError!
                        : (sub.ruleCount > 0
                            ? (isRtl
                                ? '${sub.ruleCount} قاعدة • ${sub.url}'
                                : '${sub.ruleCount} rules • ${sub.url}')
                            : sub.url);
                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      color: isDark ? AppTheme.surface : AppTheme.lightSurface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: ListTile(
                        title: Text(
                          sub.name,
                          style: TextStyle(
                            color: textClr,
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: Text(
                          subtitleText,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: sub.lastError != null
                                ? AppTheme.neonRed
                                : subClr,
                            fontSize: 12,
                          ),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (isRefreshing)
                              const SizedBox(
                                width: 20,
                                height: 20,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            else
                              IconButton(
                                tooltip: isRtl ? 'تحديث' : 'Refresh',
                                icon: Icon(Icons.refresh_rounded,
                                    size: 20, color: accent),
                                onPressed: () => _refreshOne(sub.id),
                              ),
                            Switch(
                              value: sub.enabled,
                              activeThumbColor: accent,
                              onChanged: (v) async {
                                HapticHelper.triggerHaptic(settings);
                                await _updater.toggleCustomSubscription(
                                    sub.id, v);
                                await _load();
                              },
                            ),
                            IconButton(
                              tooltip: isRtl ? 'حذف' : 'Remove',
                              icon: const Icon(Icons.delete_outline_rounded,
                                  size: 20, color: AppTheme.neonRed),
                              onPressed: () async {
                                HapticHelper.triggerHaptic(settings);
                                await _updater.removeCustomSubscription(sub.id);
                                await _load();
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
              ],
            ),
    );
  }
}
