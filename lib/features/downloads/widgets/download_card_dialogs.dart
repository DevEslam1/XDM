part of 'download_card.dart';

// ────────────────────────────────────────────────────────────────────────────
// Advanced Controls (Long Press)
// ────────────────────────────────────────────────────────────────────────────

void _showAdvancedControls(
  BuildContext context,
  DownloadTask task,
  SettingsProvider settings,
) {
  final isDark = settings.isDarkMode;
  final provider = context.read<DownloadProvider>();
  final accent = getEffectiveCardAccent(task, provider, isDark);
  final textClr = AppTheme.textPrimaryOf(isDark);
  final redClr = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
  final blueClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
  final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
  final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
  final amberClr = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
  final displayTitle =
      task.fileName.trim().isEmpty ? 'Untitled' : task.fileName;

  Widget buildActionTile({
    required IconData icon,
    required Color iconColor,
    required String label,
    required VoidCallback onTap,
    bool destructive = false,
  }) {
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      leading: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: iconColor.withValues(alpha: isDark ? 0.14 : 0.10),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, size: 18, color: iconColor),
      ),
      title: Text(
        label,
        style: TextStyle(
          color: destructive ? redClr : textClr,
          fontFamily: AppTheme.fontDisplay,
          fontSize: 13.5,
          fontWeight: destructive ? FontWeight.w700 : FontWeight.w600,
        ),
      ),
      onTap: onTap,
    );
  }

  showDmxModalBottomSheet<void>(
    context: context,
    builder: (sheetCtx) {
      return DmxSheetContainer(
        isDark: isDark,
        accentColor: accent,
        scrollable: true,
        header: DmxSheetHeader(
          title: displayTitle,
          subtitle: L10n.translateStatusName(sheetCtx, task.status),
          icon: task.isTorrent
              ? Icons.grain_rounded
              : _categoryIcon(task.category),
          accentColor: accent,
          isDark: isDark,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DmxSheetSection(
              isDark: isDark,
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  buildActionTile(
                    icon: task.status == DownloadStatus.paused
                        ? Icons.play_arrow_rounded
                        : Icons.pause_rounded,
                    iconColor: accent,
                    label: task.status == DownloadStatus.paused
                        ? 'Resume'
                        : 'Pause',
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      if (task.status == DownloadStatus.paused) {
                        provider.resumeTask(task.id);
                      } else {
                        provider.pauseTask(task.id);
                      }
                    },
                  ),
                  buildActionTile(
                    icon: Icons.copy_rounded,
                    iconColor: blueClr,
                    label: 'Copy Download Link',
                    onTap: () async {
                      Navigator.pop(sheetCtx);
                      await Clipboard.setData(ClipboardData(text: task.url));
                      if (context.mounted) {
                        ThemedSnackbar.show(
                          context,
                          message: 'Link copied',
                          color: greenClr,
                          icon: Icons.check,
                        );
                      }
                    },
                  ),
                  buildActionTile(
                    icon: Icons.link_rounded,
                    iconColor: violetClr,
                    label: 'Update Download Link',
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _showUpdateLinkDialog(context, task, provider);
                    },
                  ),
                  buildActionTile(
                    icon: Icons.folder_open_rounded,
                    iconColor: greenClr,
                    label: L10n.of(sheetCtx, 'open_file_btn'),
                    onTap: () async {
                      Navigator.pop(sheetCtx);
                      if (task.localFilePath.isNotEmpty &&
                          !_openingTaskIds.contains(task.id)) {
                        _openingTaskIds.add(task.id);
                        try {
                          await openFile(context, task.localFilePath, settings);
                        } finally {
                          _openingTaskIds.remove(task.id);
                        }
                      }
                    },
                  ),
                  if (task.isTorrent && TorrentService.moveStorageSupported)
                    buildActionTile(
                      icon: Icons.drive_file_move_outline,
                      iconColor: blueClr,
                      label: 'Move Storage',
                      onTap: () async {
                        Navigator.pop(sheetCtx);
                        final picked =
                            // libtorrent C++ requires a filesystem path
                            // ignore: deprecated_member_use
                            await FilePicker.getDirectoryPath(
                          dialogTitle: 'Select new torrent folder',
                        );
                        if (picked == null || picked.trim().isEmpty) return;
                        final moved = await provider.moveTorrentStorage(
                          task.id,
                          picked,
                        );
                        if (context.mounted) {
                          ThemedSnackbar.show(
                            context,
                            message: moved
                                ? 'Storage moved to $picked'
                                : 'Failed to move torrent storage',
                            color: moved ? greenClr : redClr,
                            icon: moved
                                ? Icons.check_circle_outline
                                : Icons.error_outline,
                          );
                        }
                      },
                    ),
                  if (task.isTorrent)
                    buildActionTile(
                      icon: Icons.speed_rounded,
                      iconColor: violetClr,
                      label: 'Torrent Speed Limit',
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        _showTorrentSpeedLimitDialog(
                          context,
                          task,
                          provider,
                          isDark,
                        );
                      },
                    ),
                  if (task.isTorrent)
                    buildActionTile(
                      icon: Icons.info_outline_rounded,
                      iconColor: amberClr,
                      label: L10n.of(sheetCtx, 'properties'),
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        _showTorrentProperties(context, task, settings);
                      },
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            DmxSheetSection(
              isDark: isDark,
              accentColor: redClr,
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
              child: buildActionTile(
                icon: Icons.delete_outline_rounded,
                iconColor: redClr,
                label: L10n.of(sheetCtx, 'delete_btn'),
                destructive: true,
                onTap: () {
                  Navigator.pop(sheetCtx);
                  _confirmDelete(context, task, provider);
                },
              ),
            ),
          ],
        ),
      );
    },
  );
}

void _showUpdateLinkDialog(
  BuildContext context,
  DownloadTask task,
  DownloadProvider provider,
) {
  final urlController = TextEditingController(text: task.url);
  final hasAudio =
      task.mergedAudioUrl != null && task.mergedAudioUrl!.isNotEmpty;
  final audioUrlController =
      hasAudio ? TextEditingController(text: task.mergedAudioUrl) : null;

  showDialog(
    context: context,
    builder: (dialogCtx) => DmxDialog(
      title: L10n.of(dialogCtx, 'update_link'),
      icon: Icons.link_rounded,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DmxTextField(
            controller: urlController,
            hintText:
                hasAudio ? 'Video URL' : L10n.of(dialogCtx, 'enter_new_url'),
            autofocus: true,
          ),
          if (hasAudio && audioUrlController != null) ...[
            const SizedBox(height: 12),
            DmxTextField(
              controller: audioUrlController,
              hintText: 'Audio Stream URL (Optional)',
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogCtx),
          child: Text(
            L10n.of(dialogCtx, 'cancel_btn'),
            style: const TextStyle(fontFamily: AppTheme.fontDisplay),
          ),
        ),
        const SizedBox(width: 8),
        DmxButton.filled(
          label: L10n.of(dialogCtx, 'update_btn'),
          onPressed: () async {
            Navigator.pop(dialogCtx);
            final newUrl = urlController.text.trim();
            final newAudio = audioUrlController?.text.trim();
            await provider.updateTaskUrlAndResume(
              task.id,
              newUrl,
              newAudioUrl:
                  (newAudio != null && newAudio.isNotEmpty) ? newAudio : null,
            );
          },
        ),
      ],
    ),
  ).then((_) {
    urlController.dispose();
    audioUrlController?.dispose();
  });
}

// ────────────────────────────────────────────────────────────────────────────
// Torrent Properties Sheet
// ────────────────────────────────────────────────────────────────────────────

void _showTorrentProperties(
  BuildContext context,
  DownloadTask task,
  SettingsProvider settings,
) {
  final isDark = settings.isDarkMode;
  final provider = context.read<DownloadProvider>();
  final isRtl = L10n.isRtl(context);
  final textClr = isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary;
  final secClr = isDark ? AppTheme.textSecondary : AppTheme.lightTextSecondary;
  final mutedClr = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
  final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
  final blueClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
  final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
  final amberClr = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;

  // Resolve live torrent stats.
  final torrentId =
      TorrentIdResolver.resolve(task, providerMap: provider.providerTorrentIds);
  final TorrentUpdateInfo? stats =
      torrentId != null ? provider.providerLatestTorrentStats[torrentId] : null;

  final dlSpeed = task.speed;
  final ulSpeed =
      task.isTorrent ? provider.getTorrentUploadSpeed(task.id) : 0.0;
  final seeds = provider.getTorrentSeeds(task.id);
  final peers = provider.getTorrentPeers(task.id);

  showDmxModalBottomSheet<void>(
    context: context,
    builder: (sheetCtx) {
      return DmxSheetContainer(
        isDark: isDark,
        accentColor: amberClr,
        maxHeightFraction: 0.78,
        scrollable: true,
        header: DmxSheetHeader(
          title: isRtl ? 'خصائص التورنت' : 'Torrent Properties',
          subtitle: task.fileName,
          icon: Icons.info_outline_rounded,
          accentColor: amberClr,
          isDark: isDark,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DmxSheetSection(
              title: isRtl ? 'المعلومات الأساسية' : 'BASIC INFO',
              accentColor: blueClr,
              isDark: isDark,
              child: Column(
                children: [
                  _propRow(
                    isRtl ? 'الاسم' : 'Name',
                    task.fileName,
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'المسار' : 'Save Path',
                    task.savePath,
                    textClr,
                    secClr,
                    isRtl,
                    mono: true,
                  ),
                  _propRow(
                    isRtl ? 'الحجم الكلي' : 'Total Size',
                    formatBytes(task.resolvedFileSize),
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'تم تحميل' : 'Downloaded',
                    formatBytes(task.displayDownloadedBytes),
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'الفئة' : 'Category',
                    task.category.isEmpty ? 'Auto' : task.category,
                    textClr,
                    secClr,
                    isRtl,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            DmxSheetSection(
              title: isRtl ? 'معلومات النقل' : 'TRANSFER INFO',
              accentColor: greenClr,
              isDark: isDark,
              child: Column(
                children: [
                  _propRow(
                    isRtl ? 'سرعة التحميل' : 'Download Speed',
                    '${formatBytes(dlSpeed)}/s',
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'سرعة الرفع' : 'Upload Speed',
                    '${formatBytes(ulSpeed)}/s',
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'المزرعون' : 'Seeds',
                    stats != null ? '${stats.numSeeds}' : '$seeds',
                    textClr,
                    secClr,
                    isRtl,
                  ),
                  _propRow(
                    isRtl ? 'الأقران' : 'Peers',
                    stats != null ? '${stats.numPeers}' : '$peers',
                    textClr,
                    secClr,
                    isRtl,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            DmxSheetSection(
              title: isRtl ? 'المعلومات التقنية' : 'TECHNICAL INFO',
              accentColor: violetClr,
              isDark: isDark,
              child: stats != null
                  ? Column(
                      children: [
                        if (stats.piecesTotal > 0)
                          _propRow(
                            isRtl ? 'القطع (تقديري)' : 'Pieces (est.)',
                            '~${stats.piecesHave} / ${stats.piecesTotal}',
                            textClr,
                            secClr,
                            isRtl,
                          ),
                        if (stats.currentTracker.isNotEmpty)
                          _propRow(
                            isRtl ? 'المُتتبع' : 'Current Tracker',
                            stats.currentTracker,
                            textClr,
                            secClr,
                            isRtl,
                            mono: true,
                          ),
                        if (stats.nextAnnounceSeconds > 0)
                          _propRow(
                            isRtl ? 'الإعلان التالي' : 'Next Announce',
                            '${stats.nextAnnounceSeconds}s',
                            textClr,
                            secClr,
                            isRtl,
                          ),
                      ],
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        isRtl
                            ? 'لا توجد بيانات مباشرة (التورنت غير نشط)'
                            : 'No live data available (torrent is not active)',
                        style: TextStyle(color: mutedClr, fontSize: 12),
                      ),
                    ),
            ),
          ],
        ),
      );
    },
  );
}

Widget _propRow(
  String label,
  String value,
  Color textClr,
  Color secClr,
  bool isRtl, {
  bool mono = false,
}) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: 100,
            maxWidth: isRtl ? 155 : 130,
          ),
          child: Text(label, style: TextStyle(color: secClr, fontSize: 12)),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              color: textClr,
              fontSize: 12,
              fontFamily: mono ? 'monospace' : null,
            ),
            textAlign: isRtl ? TextAlign.right : TextAlign.left,
          ),
        ),
      ],
    ),
  );
}

final Set<String> _openingTaskIds = {};

void _confirmDelete(
  BuildContext context,
  DownloadTask task,
  DownloadProvider provider,
) async {
  final settings = context.read<SettingsProvider>();
  // Reuse the shared dialog (with the "also delete files from disk"
  // checkbox) instead of a bare Cancel/Delete confirm — otherwise deleting
  // from this menu silently never removed files on disk, unlike the card's
  // own delete button.
  final deleteFiles = await showDeleteConfirmationDialog(
    context,
    task,
    settings,
  );
  if (deleteFiles != null) {
    unawaited(provider.deleteTask(task.id, deleteFiles: deleteFiles));
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Delete confirmation (shared)
// ────────────────────────────────────────────────────────────────────────────

Future<bool?> showDeleteConfirmationDialog(
  BuildContext context,
  DownloadTask task,
  SettingsProvider settings,
) {
  final isDark = settings.isDarkMode;
  final isRtl = L10n.isRtl(context);
  bool deleteFiles = false;
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (BuildContext context) {
      return StatefulBuilder(
        builder: (context, setState) {
          return Directionality(
            textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
            child: AlertDialog(
              backgroundColor:
                  (isDark ? AppTheme.surface : AppTheme.lightSurface)
                      .withValues(alpha: 0.95),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(
                  color: isDark
                      ? AppTheme.borderStrong
                      : AppTheme.lightBorderStrong,
                  width: 0.8,
                ),
              ),
              title: Text(
                L10n.of(context, 'delete_title'),
                style: TextStyle(
                  color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isRtl
                        ? 'هل أنت متأكد من حذف "${task.fileName}" من القائمة؟'
                        : 'Remove "${task.fileName}" from the list?',
                    style: TextStyle(
                      color: isDark
                          ? AppTheme.textSecondary
                          : AppTheme.lightTextSecondary,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      SizedBox(
                        width: 22,
                        height: 22,
                        child: Checkbox(
                          value: deleteFiles,
                          activeColor:
                              isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                          onChanged: (val) =>
                              setState(() => deleteFiles = val ?? false),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: GestureDetector(
                          onTap: () =>
                              setState(() => deleteFiles = !deleteFiles),
                          child: Text(
                            L10n.of(context, 'delete_files_label'),
                            style: TextStyle(
                              color: isDark
                                  ? AppTheme.textPrimary
                                  : AppTheme.lightTextPrimary,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              actions: [
                TextButton(
                  child: Text(
                    L10n.of(context, 'cancel_btn'),
                    style: TextStyle(
                      color: isDark
                          ? AppTheme.textSecondary
                          : AppTheme.lightTextSecondary,
                    ),
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                ),
                TextButton(
                  child: Text(
                    L10n.of(context, 'delete_btn'),
                    style: TextStyle(
                      color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  onPressed: () => Navigator.of(
                    context,
                  ).pop({'confirmed': true, 'deleteFiles': deleteFiles}),
                ),
              ],
            ),
          );
        },
      );
    },
  ).then((result) {
    if (result != null && result['confirmed'] == true) {
      return result['deleteFiles'] as bool;
    }
    return null;
  });
}


final Map<String, ({int dlKb, int ulKb})> _torrentSpeedLimitsCache = {};

Future<void> _showTorrentSpeedLimitDialog(
  BuildContext context,
  DownloadTask task,
  DownloadProvider provider,
  bool isDark,
) async {
  final tid = task.torrentId ??
      TorrentIdResolver.resolve(
        task,
        providerMap: provider.providerTorrentIds,
      );
  if (tid == null || tid < 0) {
    ThemedSnackbar.show(
      context,
      message: 'Torrent engine session is not active for this task',
      color: AppTheme.neonAmber,
      icon: Icons.info_outline,
      isDarkMode: isDark,
    );
    return;
  }

  final prev = _torrentSpeedLimitsCache[task.id] ?? (dlKb: 0, ulKb: 0);
  final dlCtrl = TextEditingController(text: '${prev.dlKb}');
  final ulCtrl = TextEditingController(text: '${prev.ulKb}');

  int dlKb = 0;
  int ulKb = 0;
  bool? applied;
  try {
    applied = await showDialog<bool>(
    context: context,
    builder: (dlgCtx) => AlertDialog(
      title: const Text('Per-Torrent Speed Limit'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              task.fileName,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: dlCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Download limit (KB/s, 0 = Unlimited)',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: ulCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Upload limit (KB/s, 0 = Unlimited)',
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ActionChip(
                  label: const Text('Unlimited'),
                  onPressed: () {
                    dlCtrl.text = '0';
                    ulCtrl.text = '0';
                  },
                ),
                ActionChip(
                  label: const Text('256 KB/s'),
                  onPressed: () => dlCtrl.text = '256',
                ),
                ActionChip(
                  label: const Text('1 MB/s'),
                  onPressed: () => dlCtrl.text = '1024',
                ),
                ActionChip(
                  label: const Text('5 MB/s'),
                  onPressed: () => dlCtrl.text = '5120',
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dlgCtx, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dlgCtx, true),
          child: const Text('Apply'),
        ),
      ],
    ),
  );

    if (applied != true) return;
    dlKb = (int.tryParse(dlCtrl.text.trim()) ?? 0).clamp(0, 1000000);
    ulKb = (int.tryParse(ulCtrl.text.trim()) ?? 0).clamp(0, 1000000);
  } finally {
    dlCtrl.dispose();
    ulCtrl.dispose();
  }

  TorrentService.setTorrentDownloadLimit(tid, dlKb * 1024);
  TorrentService.setTorrentUploadLimit(tid, ulKb * 1024);
  _torrentSpeedLimitsCache[task.id] = (dlKb: dlKb, ulKb: ulKb);

  if (context.mounted) {
    final dlLabel = dlKb == 0 ? 'Unlimited' : '$dlKb KB/s';
    final ulLabel = ulKb == 0 ? 'Unlimited' : '$ulKb KB/s';
    ThemedSnackbar.show(
      context,
      message: 'Torrent limit set: ↓ $dlLabel · ↑ $ulLabel',
      color: AppTheme.neonGreen,
      icon: Icons.speed_rounded,
      isDarkMode: isDark,
    );
  }
}
