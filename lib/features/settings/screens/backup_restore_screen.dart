import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/backup_restore_service.dart';
import '../../../core/utils/localization.dart';
import '../../../shared/widgets/themed_snackbar.dart';
import '../../browser/services/site_settings_store.dart';
import '../../downloads/models/download_task.dart';
import '../../downloads/provider/download_provider.dart';
import '../provider/settings_provider.dart';

/// Full UI for exporting and restoring versioned JSON or PBKDF2 + AES-256-GCM
/// encrypted backups of settings, domain rules, speed profiles, RSS rules,
/// site settings, and download queues.
class BackupRestoreScreen extends StatefulWidget {
  const BackupRestoreScreen({super.key});

  @override
  State<BackupRestoreScreen> createState() => _BackupRestoreScreenState();
}

class _BackupRestoreScreenState extends State<BackupRestoreScreen> {
  final BackupRestoreService _service = BackupRestoreService();
  final TextEditingController _passphraseCtrl = TextEditingController();
  bool _obscurePassphrase = true;
  bool _busy = false;
  String? _lastStatus;

  @override
  void dispose() {
    _passphraseCtrl.dispose();
    super.dispose();
  }

  Future<void> _exportBackup() async {
    if (_busy) return;
    final isRtl = L10n.isRtl(context);
    setState(() {
      _busy = true;
      _lastStatus = null;
    });
    try {
      final downloadProvider = context.read<DownloadProvider>();
      final siteSettings = await SiteSettingsStore().exportAll();
      final passphrase = _passphraseCtrl.text.trim();

      final jsonStr = await _service.exportBackup(
        tasks: downloadProvider.tasks,
        siteSettings: siteSettings,
        passphrase: passphrase.isEmpty ? null : passphrase,
      );

      final dir = await getTemporaryDirectory();
      final ts = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')
          .first;
      final fileName = passphrase.isEmpty
          ? 'xdm_backup_$ts.json'
          : 'xdm_backup_encrypted_$ts.json';
      final outFile = File(p.join(dir.path, fileName));
      await outFile.writeAsString(jsonStr, flush: true);

      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(outFile.path)],
          subject: 'XDM Backup ($ts)',
        ),
      );

      if (!mounted) return;
      setState(() {
        _lastStatus = isRtl
            ? 'تم إنشاء النسخة الاحتياطية: $fileName'
            : 'Backup created: $fileName';
      });
      ThemedSnackbar.show(context, message: isRtl ? 'تم تصدير النسخة الاحتياطية بنجاح' : 'Backup exported successfully', color: AppTheme.neonGreen, icon: Icons.check_circle_outline, isDarkMode: Theme.of(context).brightness == Brightness.dark);
    } catch (e) {
      if (mounted) {
        ThemedSnackbar.show(context, message: isRtl ? 'فشل التصدير: $e' : 'Export failed: $e', color: AppTheme.neonRed, icon: Icons.error_outline, isDarkMode: Theme.of(context).brightness == Brightness.dark);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importBackup() async {
    if (_busy) return;
    final isRtl = L10n.isRtl(context);
    setState(() {
      _busy = true;
      _lastStatus = null;
    });
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
      );
      if (picked.isEmpty || picked.single.path == null) {
        return;
      }

      final backupFile = File(picked.single.path!);
      const maxBackupBytes = 50 * 1024 * 1024;
      if (await backupFile.length() > maxBackupBytes) {
        throw const BackupRestoreException('Backup file exceeds 50 MB limit');
      }
      final rawJson = await backupFile.readAsString();
      String? passphrase;

      try {
        final peek = jsonDecode(rawJson);
        if (peek is Map && peek['encrypted'] == true) {
          if (!mounted) return;
          passphrase = await _promptPassphrase(isRtl);
          if (passphrase == null || passphrase.isEmpty) return;
        }
      } catch (_) {}

      final payload =
          await _service.parseBackupAsync(rawJson, passphrase: passphrase);
      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(isRtl ? 'تأكيد الاستعادة' : 'Confirm Restore'),
          content: Text(
            isRtl
                ? 'سيتم استعادة:\n'
                    '• ${payload.settings.length} إعداد\n'
                    '• ${payload.domainRules.length} قاعدة دومين\n'
                    '• ${payload.speedProfiles.length} بروفايل سرعة\n'
                    '• ${payload.rssRules.length} قاعدة RSS\n'
                    '• ${payload.tasks.length} مهمة (بحالة متوقفة مؤقتاً)'
                : 'This backup contains:\n'
                    '• ${payload.settings.length} settings\n'
                    '• ${payload.domainRules.length} domain rules\n'
                    '• ${payload.speedProfiles.length} speed profiles\n'
                    '• ${payload.rssRules.length} RSS rules\n'
                    '• ${payload.tasks.length} tasks (restored as paused)',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(isRtl ? 'إلغاء' : 'Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(isRtl ? 'استعادة الآن' : 'Restore Now'),
            ),
          ],
        ),
      );

      if (confirmed != true || !mounted) return;

      await _service.applyBackup(payload);
      if (payload.siteSettings.isNotEmpty) {
        await SiteSettingsStore().importAll(
          payload.siteSettings,
          replaceExisting: true,
        );
      }

      if (!mounted) return;
      final downloadProvider = context.read<DownloadProvider>();
      var restoredTasksCount = 0;
      if (payload.tasks.isNotEmpty) {
        final existingIds = downloadProvider.tasks.map((t) => t.id).toSet();
        for (final task in payload.tasks) {
          if (existingIds.contains(task.id)) continue;
          final safeTask = task.status == DownloadStatus.completed
              ? task
              : task.copyWith(
                  status: DownloadStatus.paused,
                  speed: 0,
                  eta: 0,
                );
          await downloadProvider.restoreTask(safeTask);
          existingIds.add(safeTask.id);
          restoredTasksCount++;
        }
      }

      if (!mounted) return;
      await context.read<SettingsProvider>().load();

      if (!mounted) return;
      setState(() {
        _lastStatus = isRtl
            ? 'تمت استعادة الإعدادات والقواعد و $restoredTasksCount مهمة بنجاح'
            : 'Restored settings, rules, and $restoredTasksCount tasks successfully';
      });
      ThemedSnackbar.show(context, message: isRtl ? 'تمت الاستعادة بنجاح' : 'Backup restored successfully', color: AppTheme.neonGreen, icon: Icons.check_circle_outline, isDarkMode: Theme.of(context).brightness == Brightness.dark);
    } on BackupRestoreException catch (e) {
      if (mounted) {
        ThemedSnackbar.show(context, message: e.message, color: AppTheme.neonRed, icon: Icons.error_outline, isDarkMode: Theme.of(context).brightness == Brightness.dark);
      }
    } catch (e) {
      if (mounted) {
        ThemedSnackbar.show(context, message: isRtl ? 'فشلت الاستعادة: $e' : 'Restore failed: $e', color: AppTheme.neonRed, icon: Icons.error_outline, isDarkMode: Theme.of(context).brightness == Brightness.dark);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _promptPassphrase(bool isRtl) async {
    final ctrl = TextEditingController();
    try {
      return await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          isRtl ? 'أدخل كلمة سر التشفير' : 'Enter Backup Passphrase',
        ),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          autofocus: true,
          decoration: InputDecoration(
            labelText: isRtl ? 'كلمة السر' : 'Passphrase',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(isRtl ? 'إلغاء' : 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: Text(isRtl ? 'فك التشفير' : 'Decrypt'),
          ),
        ],
      ),
    );
    } finally {
      ctrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
    final blue = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final surface = isDark ? AppTheme.surface : AppTheme.lightSurface;
    final border = isDark ? AppTheme.border : AppTheme.lightBorder;
    final muted = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          isRtl ? 'النسخ الاحتياطي المشفر والاستعادة' : 'Encrypted Backup & Restore',
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isRtl ? 'تصدير نسخة احتياطية' : 'Export Backup',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  isRtl
                      ? 'يحفظ الإعدادات وقواعد الدومين وبروفايلات السرعة وقواعد RSS وقائمة المهام. اترك كلمة السر فارغة لتصدير JSON عادي (مع حذف كلمات المرور تلقائياً)، أو أدخل كلمة سر لتشفير AES-256-GCM.'
                      : 'Exports settings, domain rules, speed profiles, RSS rules, site settings, and task list. Leave passphrase empty for SHA-256 JSON (secrets stripped), or enter a passphrase for PBKDF2 + AES-256-GCM encryption.',
                  style: TextStyle(fontSize: 13, color: muted),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _passphraseCtrl,
                  obscureText: _obscurePassphrase,
                  decoration: InputDecoration(
                    labelText: isRtl
                        ? 'كلمة سر التشفير (اختياري)'
                        : 'Encryption Passphrase (optional)',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscurePassphrase
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                      onPressed: () => setState(
                        () => _obscurePassphrase = !_obscurePassphrase,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: blue),
                    onPressed: _busy ? null : _exportBackup,
                    icon: const Icon(Icons.upload_file_rounded),
                    label: Text(
                      isRtl ? 'تصدير ومشاركة النسخة' : 'Export & Share Backup',
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isRtl ? 'استعادة من نسخة احتياطية' : 'Restore from Backup',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  isRtl
                      ? 'اختر ملف نسخة احتياطية (.json) للتحقق من سلامته واستعادة الإعدادات والقواعد.'
                      : 'Pick a .json backup file to verify integrity (or decrypt with passphrase) and restore.',
                  style: TextStyle(fontSize: 13, color: muted),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: accent,
                      side: BorderSide(color: accent),
                    ),
                    onPressed: _busy ? null : _importBackup,
                    icon: const Icon(Icons.restore_rounded),
                    label: Text(
                      isRtl ? 'اختيار ملف واستعادة' : 'Select File & Restore',
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 20),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (_lastStatus != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(
                _lastStatus!,
                textAlign: TextAlign.center,
                style: TextStyle(color: blue, fontWeight: FontWeight.w600),
              ),
            ),
        ],
      ),
    );
  }
}
