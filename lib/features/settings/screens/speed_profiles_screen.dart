import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/power_automation_coordinator.dart';
import '../../../core/services/speed_profile_scheduler.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/widgets/themed_snackbar.dart';

/// Management screen for time-of-day & day-of-week bandwidth profiles.
class SpeedProfilesScreen extends StatefulWidget {
  const SpeedProfilesScreen({super.key});

  @override
  State<SpeedProfilesScreen> createState() => _SpeedProfilesScreenState();
}

class _SpeedProfilesScreenState extends State<SpeedProfilesScreen> {
  final SpeedProfileScheduler _scheduler = SpeedProfileScheduler();
  List<SpeedProfile> _profiles = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await _scheduler.loadProfiles();
    if (!mounted) return;
    setState(() {
      _profiles = list;
      _loading = false;
    });
  }

  Future<void> _save(List<SpeedProfile> next) async {
    await _scheduler.saveProfiles(next);
    await PowerAutomationCoordinator.instance?.applySpeedProfilesNow();
    if (!mounted) return;
    setState(() => _profiles = next);
  }

  static const _dayLabelsEn = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
  static const _dayLabelsAr = ['ن', 'ث', 'ر', 'خ', 'ج', 'س', 'ح'];

  Future<void> _openEditor([SpeedProfile? existing]) async {
    final isRtl = L10n.isRtl(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;

    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    var startTime = existing?.startTime ?? '23:00';
    var endTime = existing?.endTime ?? '07:00';
    final selectedDays = Set<int>.from(
      existing?.daysOfWeek ?? const {1, 2, 3, 4, 5, 6, 7},
    );
    final dlKbpsCtrl = TextEditingController(
      text: existing != null ? '${existing.downloadLimitBps ~/ 1024}' : '0',
    );
    final ulKbpsCtrl = TextEditingController(
      text: existing != null ? '${existing.uploadLimitBps ~/ 1024}' : '0',
    );

    Future<String?> pickTime(String current) async {
      final parts = current.split(':');
      final initH = parts.length == 2 ? (int.tryParse(parts[0]) ?? 0) : 0;
      final initM = parts.length == 2 ? (int.tryParse(parts[1]) ?? 0) : 0;
      final picked = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: initH, minute: initM),
      );
      if (picked == null) return null;
      return '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    }

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
          title: Text(
            existing == null
                ? (isRtl ? 'بروفايل سرعة جديد' : 'New Speed Profile')
                : (isRtl ? 'تعديل بروفايل السرعة' : 'Edit Speed Profile'),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(
                    labelText: isRtl ? 'الاسم (مثال: ليلي مفتوح)' : 'Name (e.g. Night Unlimited)',
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          final picked = await pickTime(startTime);
                          if (picked != null) {
                            setDlgState(() => startTime = picked);
                          }
                        },
                        icon: const Icon(Icons.schedule_rounded, size: 18),
                        label: Text(
                          isRtl ? 'من $startTime' : 'Start $startTime',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          final picked = await pickTime(endTime);
                          if (picked != null) {
                            setDlgState(() => endTime = picked);
                          }
                        },
                        icon: const Icon(Icons.schedule_rounded, size: 18),
                        label: Text(
                          isRtl ? 'إلى $endTime' : 'End $endTime',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  children: List.generate(7, (idx) {
                    final day = idx + 1;
                    final selected = selectedDays.contains(day);
                    return FilterChip(
                      label: Text(isRtl ? _dayLabelsAr[idx] : _dayLabelsEn[idx]),
                      selected: selected,
                      selectedColor: accent.withValues(alpha: 0.25),
                      onSelected: (v) => setDlgState(() {
                        if (v) {
                          selectedDays.add(day);
                        } else {
                          selectedDays.remove(day);
                        }
                      }),
                    );
                  }),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: dlKbpsCtrl,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: isRtl ? 'التحميل (KB/s)' : 'Download (KB/s)',
                          helperText: isRtl ? '0 = مفتوح' : '0 = Unlimited',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: ulKbpsCtrl,
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: isRtl ? 'الرفع (KB/s)' : 'Upload (KB/s)',
                          helperText: isRtl ? '0 = مفتوح' : '0 = Unlimited',
                        ),
                      ),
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
      ),
    );

    if (saved == true) {
      final name = nameCtrl.text.trim();
      if (name.isEmpty) {
        if (mounted) {
          ThemedSnackbar.show(context, message: isRtl ? 'يرجى إدخال اسم البروفايل' : 'Please enter a profile name', color: AppTheme.neonRed, icon: Icons.error_outline, isDarkMode: Theme.of(context).brightness == Brightness.dark);
        }
      } else {
        final dlKbps = (int.tryParse(dlKbpsCtrl.text.trim()) ?? 0).clamp(0, 1 << 30);
        final ulKbps = (int.tryParse(ulKbpsCtrl.text.trim()) ?? 0).clamp(0, 1 << 30);
        final profile = SpeedProfile(
          id: existing?.id ?? const Uuid().v4(),
          name: name,
          startTime: startTime,
          endTime: endTime,
          daysOfWeek: selectedDays.isEmpty
              ? const {1, 2, 3, 4, 5, 6, 7}
              : selectedDays,
          downloadLimitBps: dlKbps * 1024,
          uploadLimitBps: ulKbps * 1024,
          enabled: existing?.enabled ?? true,
        );
        final next = List<SpeedProfile>.from(_profiles);
        final idx = next.indexWhere((p) => p.id == profile.id);
        if (idx >= 0) {
          next[idx] = profile;
        } else {
          next.add(profile);
        }
        await _save(next);
      }
    }

    nameCtrl.dispose();
    dlKbpsCtrl.dispose();
    ulKbpsCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    final surface = isDark ? AppTheme.surface : AppTheme.lightSurface;
    final border = isDark ? AppTheme.border : AppTheme.lightBorder;
    final muted = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
    final now = DateTime.now();

    return Scaffold(
      appBar: AppBar(
        title: Text(
          isRtl ? 'بروفايلات السرعة الذكية' : 'Smart Speed Profiles',
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: accent,
        foregroundColor: AppTheme.inkOn(accent),
        onPressed: () => _openEditor(),
        icon: const Icon(Icons.speed_rounded),
        label: Text(isRtl ? 'بروفايل جديد' : 'Add Profile'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _profiles.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      isRtl
                          ? 'لا توجد بروفايلات سرعة بعد.\nجدول سرعات مختلفة للنهار والليل (مثل فتح السرعة تلقائياً بعد منتصف الليل).'
                          : 'No speed profiles yet.\nSchedule different speed limits by time and weekday (including midnight-wrapping unlimited windows).',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: muted),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                  itemCount: _profiles.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (ctx, i) {
                    final p = _profiles[i];
                    final isActive = p.isActiveAt(now);
                    final dlLabel = p.downloadLimitBps == 0
                        ? (isRtl ? 'تحميل مفتوح' : 'DL: Unlimited')
                        : 'DL: ${p.downloadLimitBps ~/ 1024} KB/s';
                    final ulLabel = p.uploadLimitBps == 0
                        ? (isRtl ? 'رفع مفتوح' : 'UL: Unlimited')
                        : 'UL: ${p.uploadLimitBps ~/ 1024} KB/s';
                    return Container(
                      decoration: BoxDecoration(
                        color: surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isActive ? accent : border,
                          width: isActive ? 1.5 : 1,
                        ),
                      ),
                      child: ListTile(
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                p.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (isActive)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: accent.withValues(alpha: 0.2),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  isRtl ? 'نشط الآن' : 'ACTIVE',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: accent,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '${p.startTime} → ${p.endTime}  •  $dlLabel  •  $ulLabel',
                            style: TextStyle(fontSize: 12, color: muted),
                          ),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Switch(
                              activeThumbColor: accent,
                              value: p.enabled,
                              onChanged: (val) async {
                                final next = List<SpeedProfile>.from(_profiles);
                                next[i] = SpeedProfile(
                                  id: p.id,
                                  name: p.name,
                                  startTime: p.startTime,
                                  endTime: p.endTime,
                                  daysOfWeek: p.daysOfWeek,
                                  downloadLimitBps: p.downloadLimitBps,
                                  uploadLimitBps: p.uploadLimitBps,
                                  enabled: val,
                                );
                                await _save(next);
                              },
                            ),
                            IconButton(
                              tooltip: isRtl ? 'تعديل' : 'Edit',
                              icon: const Icon(Icons.edit_outlined, size: 20),
                              onPressed: () => _openEditor(p),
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
                                final next = List<SpeedProfile>.from(_profiles)
                                  ..removeAt(i);
                                await _save(next);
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
