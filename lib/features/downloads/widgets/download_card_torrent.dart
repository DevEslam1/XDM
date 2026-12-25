part of 'download_card.dart';

// ────────────────────────────────────────────────────────────────────────────
// Variant 3 — Torrent / magnet
// ────────────────────────────────────────────────────────────────────────────

class _TorrentCard extends StatefulWidget {
  final DownloadTask task;
  final bool compact;
  final bool isSelected;
  final bool isSelectionMode;

  const _TorrentCard({
    required this.task,
    required this.compact,
    this.isSelected = false,
    this.isSelectionMode = false,
  });

  @override
  State<_TorrentCard> createState() => _TorrentCardState();
}

class _TorrentCardState extends State<_TorrentCard> with HapticHelper {
  @override
  Widget build(BuildContext context) {
    final settings = context.read<SettingsProvider>();
    final isDark = context.select<SettingsProvider, bool>((s) => s.isDarkMode);
    final isRtl = L10n.isRtl(context);
    final provider = context.read<DownloadProvider>();
    final currentTask = widget.task;
    final statusColor = getEffectiveCardAccent(currentTask, provider, isDark);
    final mutedClr = AppTheme.textMutedOf(isDark);
    final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    final isMagnet = currentTask.url.startsWith('magnet:');
    final seeding = _isSeeding(currentTask);

    final stats = context
        .select<DownloadProvider, ({int seeds, int peers, int uploadSpeedKb})>(
      (p) => (
        seeds: p.getTorrentSeeds(currentTask.id),
        peers: p.getTorrentPeers(currentTask.id),
        uploadSpeedKb: (p.getTorrentUploadSpeed(currentTask.id) / 1024.0).floor(),
      ),
    );

    final fileCount = currentTask.torrentFiles?.length ?? 0;
    final selectedCount = currentTask.torrentFiles
            ?.where((f) => isTorrentFileSelected(f))
            .length ??
        0;

    final isSmallScreen = MediaQuery.sizeOf(context).width < 360;
    final horizPadding = isSmallScreen ? 10.0 : (widget.compact ? 12.0 : 14.0);
    final vertPadding = isSmallScreen ? 10.0 : (widget.compact ? 10.0 : 13.0);
    final itemGap = isSmallScreen ? 8.0 : 12.0;

    return _CardShell(
      accent: statusColor,
      isDark: isDark,
      isSelected: widget.isSelected,
      onTap: () {
        triggerHaptic(settings);
        if (widget.isSelectionMode) {
          provider.toggleTaskSelection(currentTask.id);
          return;
        }
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => DetailsScreen(taskId: currentTask.id),
          ),
        );
      },
      onLongPress: () => _showAdvancedControls(context, currentTask, settings),
      child: ClipRect(
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: horizPadding,
            vertical: vertPadding,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnimatedContainer(
                    duration: AppTheme.motionFast,
                    width: widget.compact ? 38 : 42,
                    height: widget.compact ? 38 : 42,
                    decoration: BoxDecoration(
                      color: widget.isSelected
                          ? statusColor
                          : statusColor.withValues(
                              alpha: isDark ? 0.12 : 0.09,
                            ),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: statusColor.withValues(
                          alpha:
                              widget.isSelected ? 1.0 : (isDark ? 0.24 : 0.20),
                        ),
                        width: 0.9,
                      ),
                    ),
                    child: Icon(
                      widget.isSelected
                          ? Icons.check_rounded
                          : (isMagnet
                              ? Icons.link_rounded
                              : Icons.cloud_download_rounded),
                      color: widget.isSelected
                          ? AppTheme.inkOn(statusColor)
                          : statusColor,
                      size: widget.compact ? 18 : 20,
                    ),
                  ),
                  SizedBox(width: itemGap),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Tooltip(
                                message: currentTask.fileName,
                                child: Text(
                                  currentTask.fileName,
                                  textDirection: TextDirection.ltr,
                                  style: AppTheme.dataStyle(
                                    isDark: isDark,
                                    size: widget.compact ? 13 : 14,
                                    weight: FontWeight.w700,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            if (currentTask.siteDisplayName != null) ...[
                              const SizedBox(width: 4),
                              _SiteBadge(
                                name: currentTask.siteDisplayName!,
                                isDark: isDark,
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 5),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            // FIX-UI-04: Show "Fetching metadata…" for magnets with fileSize == 0 and 0 downloaded bytes
                            _StatusChip(
                              task: currentTask,
                              isDark: isDark,
                              overrideLabel: (currentTask.isTorrent &&
                                      (currentTask.torrentFiles?.isEmpty ??
                                          true) &&
                                      currentTask.resolvedFileSize == 0 &&
                                      currentTask.downloadedBytes == 0 &&
                                      currentTask.status ==
                                          DownloadStatus.downloading)
                                  ? (isRtl
                                      ? 'جاري جلب البيانات…'
                                      : 'Fetching metadata…')
                                  : (seeding
                                      ? (isRtl ? 'مشاركة' : 'SEEDING')
                                      : null),
                            ),

                            _PeerChip(
                              icon: Icons.arrow_upward_rounded,
                              label: seedsLabel(
                                connected: stats.seeds,
                              ),
                              color: greenClr,
                              isDark: isDark,
                            ),
                            _PeerChip(
                              icon: Icons.arrow_downward_rounded,
                              label: peersLabel(
                                connected: stats.peers,
                              ),
                              color: violetClr,
                              isDark: isDark,
                            ),
                            if (fileCount > 0)
                              _PeerChip(
                                icon: Icons.folder_outlined,
                                label: '$selectedCount/$fileCount',
                                color: mutedClr,
                                isDark: isDark,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Column(children: [_ControlCluster(task: currentTask)]),
                ],
              ),
              const SizedBox(height: 8),
              // Telemetry: downloaded / total / elapsed / remain / speed
              _TelemetryStrip(
                task: currentTask,
                isDark: isDark,
                accent: statusColor,
                seedingUploadSpeed: stats.uploadSpeedKb * 1024.0,
              ),
              const SizedBox(height: 8),
              // Total progress + total percentage
              Builder(builder: (context) {
                final files = currentTask.torrentFiles ?? [];
                final isChecking = currentTask.statusMessage
                        ?.toLowerCase()
                        .contains('checking') ==
                    true; // FIX-B10: case-insensitive
                final displayFiles = files.map((f) {
                  final selected = isTorrentFileSelected(f);
                  final length = (f['length'] as num?)?.toInt() ?? 0;
                  final rawDownloaded =
                      (f['downloadedBytes'] as num?)?.toInt() ?? 0;
                  // -1 = engine has no data; keep 0 but mark as estimated
                  final downloaded = rawDownloaded < 0 ? 0 : rawDownloaded;
                  final isEstimated =
                      (f['progressEstimated'] as bool?) ?? false;
                  final effectiveDownloaded = isChecking
                      ? downloaded
                      : (currentTask.status == DownloadStatus.completed &&
                              selected
                          ? length
                          : downloaded);
                  return {
                    ...f,
                    'downloadedBytes': effectiveDownloaded,
                    'progressEstimated': isEstimated,
                  };
                }).toList();
                final selectedFiles = displayFiles
                    .where((f) => isTorrentFileSelected(f))
                    .toList();
                final totalLen = selectedFiles.fold<int>(
                  0,
                  (s, f) {
                    final len = (f['length'] as num?)?.toInt() ?? 0;
                    return s + (len < 0 ? 0 : len);
                  },
                );
                final totalDl = selectedFiles.fold<int>(
                  0,
                  (s, f) {
                    final dl = (f['downloadedBytes'] as num?)?.toInt() ?? 0;
                    return s + (dl < 0 ? 0 : dl);
                  },
                );
                // FIX-CLAMP: guard against totalDl > totalLen (stale per-file data)
                // Fall back to the provider's known totalFileBytes when the local
                // file list is empty (e.g. first tick after a session restore).
                final hasTorrentFiles = currentTask.torrentFiles != null &&
                    currentTask.torrentFiles!.isNotEmpty;
                final effectiveTotalLen = totalLen > 0
                    ? totalLen
                    : (!hasTorrentFiles && currentTask.fileSize > 0
                        ? currentTask.fileSize
                        : 0);
                final overallProgress =
                    (effectiveTotalLen > 0 || currentTask.fileSize > 0)
                        ? currentTask.torrentOverallPercent
                        : -1.0;
                final pctLabel = overallProgress < 0
                    ? (totalDl > 0 ? formatBytes(totalDl.toDouble()) : '0.0%')
                    : '${(overallProgress * 100).toStringAsFixed(1)}%';
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: overallProgress < 0
                                ? const SizedBox(
                                    height: 8,
                                    child:
                                        LinearProgressIndicator(minHeight: 8),
                                  )
                                : Stack(
                                    children: [
                                      Container(
                                        height: 8,
                                        decoration: AppTheme.progressTrack(
                                          isDark: isDark,
                                        ),
                                      ),
                                      AnimatedFractionallySizedBox(
                                        widthFactor:
                                            overallProgress.clamp(0.0, 1.0),
                                        duration:
                                            const Duration(milliseconds: 400),
                                        curve: Curves.easeOut,
                                        child: Container(
                                          height: 8,
                                          decoration: BoxDecoration(
                                            color: statusColor,
                                            borderRadius:
                                                BorderRadius.circular(4),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 48,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerEnd,
                            child: Text(
                              pctLabel,
                              textAlign: TextAlign.end,
                              style: AppTheme.dataStyle(
                                isDark: isDark,
                                size: 13,
                                weight: FontWeight.w800,
                                color: statusColor,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                );
              }),
              if (currentTask.isTorrent) ...[
                const SizedBox(height: 6),
                TorrentPieceMapStrip(
                  chunks: currentTask.sanitizedChunks,
                  fallbackProgress: currentTask.progress,
                  color: statusColor,
                  isDark: isDark,
                ),
              ],
              // Per-file percentages (isolated rebuild via dedicated StatefulWidget)
              if (fileCount > 0 ||
                  (isMagnet &&
                      currentTask.status == DownloadStatus.downloading)) ...[
                const SizedBox(height: 12),
                _TorrentFileListSection(
                  task: currentTask,
                  isDark: isDark,
                  accent: statusColor,
                ),
              ],
              // Seeding toggle once completed
              if (currentTask.status == DownloadStatus.completed) ...[
                const SizedBox(height: 10),
                Divider(
                  color: isDark
                      ? AppTheme.borderSubtle
                      : AppTheme.lightBorderSubtle,
                  height: 1,
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(
                      Icons.cloud_upload_outlined,
                      size: 14,
                      color: violetClr,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            isRtl ? 'مشاركة التورنت' : 'Seed this torrent',
                            style: AppTheme.dataStyle(
                              isDark: isDark,
                              size: 11,
                              weight: FontWeight.w600,
                            ),
                          ),
                          if (currentTask.seedingEnabled)
                            Text(
                              'Ratio: ${currentTask.seedingRatio.toStringAsFixed(2)}',
                              style: AppTheme.dataStyle(
                                isDark: isDark,
                                size: 10,
                                color: violetClr,
                                weight: FontWeight.w700,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Switch(
                      value: currentTask.seedingEnabled,
                      onChanged: (val) {
                        triggerHaptic(settings);
                        context.read<DownloadProvider>().updateTaskSeeding(
                              currentTask.id,
                              enabled: val,
                            );
                      },
                      activeThumbColor: violetClr,
                    ),
                  ],
                ),
              ],
              if (currentTask.status == DownloadStatus.failed &&
                  currentTask.errorMessage != null)
                _NoticeRow(
                  text: currentTask.errorMessage!,
                  color: statusColor,
                  icon: Icons.error_outline,
                  isDark: isDark,
                ),
              if (currentTask.status == DownloadStatus.failed &&
                  currentTask.recoveryHint != null &&
                  currentTask.recoveryHint!.isNotEmpty)
                _RecoveryHintRow(
                  text: currentTask.recoveryHint!,
                  isDark: isDark,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// FIX(R4): Isolated rebuild section for torrent file list
class _TorrentFileListSection extends StatefulWidget {
  final DownloadTask task;
  final bool isDark;
  final Color accent;

  const _TorrentFileListSection({
    required this.task,
    required this.isDark,
    required this.accent,
  });

  @override
  State<_TorrentFileListSection> createState() =>
      _TorrentFileListSectionState();
}

class _TorrentFileListSectionState extends State<_TorrentFileListSection>
    with HapticHelper {
  bool _showAllFiles = false;
  static const int _collapsedFileCount = 4;

  @override
  Widget build(BuildContext context) {
    // FIX-H6: Wrap torrent file list in Selector to get live per-file percentages
    return Selector<DownloadProvider, List<Map<String, dynamic>>?>(
      selector: (_, p) =>
          p.taskById(widget.task.id)?.torrentFiles ?? widget.task.torrentFiles,
      shouldRebuild: (prev, next) {
        if (identical(prev, next)) return false;
        if (prev == null || next == null) return prev != next;
        if (prev.length != next.length) return true;
        for (int i = 0; i < prev.length; i++) {
          final p = prev[i];
          final n = next[i];
          final pBytes = (p['downloadedBytes'] as num?)?.toInt() ?? 0;
          final nBytes = (n['downloadedBytes'] as num?)?.toInt() ?? 0;
          final pProg = (p['progress'] as num?)?.toDouble() ?? 0.0;
          final nProg = (n['progress'] as num?)?.toDouble() ?? 0.0;
          if ((pBytes ~/ 65536) != (nBytes ~/ 65536) ||
              p['progressEstimated'] != n['progressEstimated'] ||
              (pProg * 200).floor() != (nProg * 200).floor() ||
              p['selected'] != n['selected'] ||
              p['length'] != n['length'] ||
              p['name'] != n['name']) {
            return true;
          }
        }
        return false;
      },
      builder: (context, dynamicTorrentFiles, _) {
        try {
          final liveTask =
              context.read<DownloadProvider>().taskById(widget.task.id) ??
                  widget.task;
          final files = dynamicTorrentFiles ?? liveTask.torrentFiles ?? [];
          if (files.isEmpty) {
            if (liveTask.status == DownloadStatus.downloading) {
              final isRtl = L10n.isRtl(context);
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: widget.accent,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        isRtl
                            ? 'جاري جلب ملفات وبيانات التورنت…'
                            : 'Fetching torrent files & metadata…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.microLabel(
                          isDark: widget.isDark,
                          color: widget.accent,
                          size: 11,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }
            return const SizedBox.shrink();
          }

          final isChecking = liveTask.statusMessage?.contains('checking') ==
                  true ||
              liveTask.statusMessage?.contains('Checking') == true; // FIX-B10
          final displayFiles = files.map((f) {
            final selected = isTorrentFileSelected(f);
            final length = (f['length'] as num?)?.toInt() ?? 0;
            final rawBytes = (f['downloadedBytes'] as num?)?.toInt() ?? 0;
            // During a recheck the engine may report 0 temporarily;
            // keep the last known value so the bar doesn't flicker to 0.
            final downloaded = !selected
                ? 0
                : (isChecking
                    ? (length > 0
                        ? rawBytes.clamp(0, length)
                        : (rawBytes < 0 ? 0 : rawBytes))
                    : (length > 0 ? rawBytes.clamp(0, length) : 0));
            final resolvedBytes =
                (liveTask.status == DownloadStatus.completed && selected)
                    ? length
                    : (selected ? downloaded : 0);

            return {...f, 'downloadedBytes': resolvedBytes};
          }).toList();

          final visible = _showAllFiles
              ? displayFiles
              : displayFiles.take(_collapsedFileCount).toList();
          final hiddenCount = displayFiles.length - visible.length;
          final mutedClr =
              widget.isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'FILES • ${files.where((f) => isTorrentFileSelected(f)).length}/${files.length}',
                  style: AppTheme.microLabel(isDark: widget.isDark, size: 8),
                ),
              ),
              ...visible.asMap().entries.map(
                    (entry) => _TorrentFileRow(
                      key: ValueKey(
                        'torrent_file_row_${entry.key}_${entry.value['name'] ?? ''}',
                      ),
                      file: entry.value,
                      isDark: widget.isDark,
                      accent: widget.accent,
                      isChecking: isChecking, // FIX-B10
                      task: widget.task,
                      fileIndex: (entry.value['index'] as num?)?.toInt() ??
                          entry.key,
                    ),
                  ),
              if (hiddenCount > 0 || _showAllFiles)
                GestureDetector(
                  onTap: () {
                    triggerHaptic(context.read<SettingsProvider>());
                    setState(() => _showAllFiles = !_showAllFiles);
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _showAllFiles
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 14,
                          color: mutedClr,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _showAllFiles
                              ? 'SHOW LESS'
                              : '+$hiddenCount MORE FILE${hiddenCount == 1 ? '' : 'S'}',
                          style: AppTheme.microLabel(
                            isDark: widget.isDark,
                            color: mutedClr,
                            size: 8.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        } catch (e) {
          return Padding(
            padding: const EdgeInsetsDirectional.only(start: 12, bottom: 8),
            child: Text(
              'Corrupted torrent file list',
              style: AppTheme.microLabel(
                isDark: widget.isDark,
                color: widget.isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
              ),
            ),
          );
        }
      },
    );
  }
}

class _PeerChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool isDark;

  const _PeerChip({
    required this.icon,
    required this.label,
    required this.color,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: color.withValues(alpha: 0.25), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: AppTheme.dataStyle(isDark: isDark, color: color, size: 9),
          ),
        ],
      ),
    );
  }
}

/// One torrent file row: name, individual progress bar, per-file percentage,
/// and file size. Bytes come from the provider's disk-verified per-file
/// tracking (`downloadedBytes` inside `task.torrentFiles`).
class _TorrentFileRow extends StatelessWidget {
  final Map<String, dynamic> file;
  final bool isDark;
  final Color accent;
  final bool isChecking; // FIX-B10
  final DownloadTask? task;
  final int fileIndex;

  const _TorrentFileRow({
    super.key,
    required this.file,
    required this.isDark,
    required this.accent,
    this.isChecking = false, // FIX-B10
    this.task,
    this.fileIndex = 0,
  });

  @override
  Widget build(BuildContext context) {
    final nameRaw = file['name'] as String?;
    // FIX-T-LEN: reject entries with a missing/invalid length before any
    // fraction math so a zero or negative length can never yield NaN %.
    final rawLen = (file['length'] as num?)?.toInt() ?? 0;
    if (file.isEmpty || nameRaw == null || rawLen < 0) {
      final mutedClr = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
      return Padding(
        padding: const EdgeInsetsDirectional.only(start: 12, bottom: 8),
        child: Text(
          'Unknown file',
          style:
              AppTheme.microLabel(isDark: isDark, color: mutedClr, size: 8.5),
        ),
      );
    }
    final selected = isTorrentFileSelected(file);
    final length = (file['length'] as num?)?.toInt() ?? 0;
    final safeLength = length < 0 ? 0 : length;
    // A length of 0 is only real when the source vouched for it; otherwise the
    // total is unknown and must not be rendered as "0 B".
    final lengthKnown = safeLength > 0 || file['lengthKnown'] == true;
    final rawBytes = (file['downloadedBytes'] as num?)?.toInt() ?? 0;
    // -1 means "engine has no progress data" — fall back to 0 but keep
    // the estimated flag so the UI can show a hint instead of a hard 0.
    final hasEngineData = rawBytes >= 0;
    final downloaded = !selected
        ? 0
        : (hasEngineData
            ? (safeLength > 0 ? rawBytes.clamp(0, safeLength) : 0)
            : 0);
    final p = (selected && safeLength > 0)
        ? (downloaded / safeLength).clamp(0.0, 1.0)
        : 0.0;
    final done = selected && p >= 1.0;
    final greenClr = isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final mutedClr = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
    final name = (file['name'] as String? ?? '').replaceAll('+', ' ');

    final isEstimated = file['progressEstimated'] == true;
    final textClr = isDark ? AppTheme.textPrimary : AppTheme.lightTextPrimary;
    // FIX(T-2): Show indeterminate indicator when downloadedBytes == 0 and selected
    final hadNoData = (file['_hadNoData'] as bool?) ?? false;
    final showIndeterminate =
        (downloaded == 0 || hadNoData) && isEstimated && selected && !done;
    final progressText = !selected
        ? '-'
        : (showIndeterminate
            ? '…'
            : (!hasEngineData && !isEstimated
                ? '…'
                : (isEstimated
                    ? '≈${(p * 100).toStringAsFixed(0)}%'
                    : '${(p * 100).toStringAsFixed(0)}%')));

    // FIX(M-4): Render unselected torrent files with reduced opacity
    return Opacity(
      opacity: selected ? 1.0 : 0.45,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 12, bottom: 8),
        child: Row(
          children: [
            Icon(
              done
                  ? Icons.check_circle_rounded
                  : selected
                      ? Icons.insert_drive_file_rounded
                      : Icons.block_rounded,
              size: 13,
              color: done ? greenClr : (selected ? accent : mutedClr),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: AppTheme.dataStyle(
                      isDark: isDark,
                      size: 10.5,
                      weight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  // Progress bar — indeterminate while the engine is rechecking
                  // so a stale estimate is never rendered as a fixed percentage.
                  ClipRRect(
                    borderRadius: BorderRadius.circular(1),
                    child: isChecking
                        ? const SizedBox(
                            height: 2,
                            child: LinearProgressIndicator(minHeight: 2),
                          )
                        : Stack(
                            children: [
                              Container(
                                height: 2,
                                decoration: AppTheme.progressTrack(
                                  isDark: isDark,
                                  radius: 1,
                                ),
                              ),
                              AnimatedFractionallySizedBox(
                                widthFactor: p.clamp(0.0, 1.0),
                                duration: const Duration(milliseconds: 300),
                                curve: Curves.easeOut,
                                child: Container(
                                  height: 2,
                                  decoration: BoxDecoration(
                                    color: isEstimated
                                        ? (done ? greenClr : accent)
                                            .withValues(alpha: 0.45)
                                        : (done ? greenClr : accent),
                                    borderRadius: BorderRadius.circular(1),
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            // ── FIX-9: Show estimated indicator ──
            // Per-file percentage
            SizedBox(
              width: 44,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (isEstimated)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 2),
                      child: Tooltip(
                        message: isEstimated
                            ? 'Estimated — waiting for engine data'
                            : 'Confirmed by engine',
                        child: Icon(
                          Icons.help_outline,
                          size: 9,
                          color: mutedClr,
                        ),
                      ),
                    ),
                  if (isChecking)
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: mutedClr,
                      ),
                    ) // FIX-B10
                  else
                    Text(
                      progressText,
                      textAlign: TextAlign.end,
                      style: AppTheme.dataStyle(
                        isDark: isDark,
                        size: 10,
                        weight: FontWeight.w800,
                        color: done
                            ? greenClr
                            : isEstimated
                                ? textClr.withValues(alpha: 0.6)
                                : accent,
                      ),
                    ),
                ],
              ),
            ),
            if (selected &&
                task != null &&
                TorrentStreamManager.isStreamableMedia(name))
              Builder(
                builder: (btnCtx) {
                  final provider = btnCtx.read<DownloadProvider>();
                  final tid = task!.torrentId ??
                      TorrentIdResolver.resolve(
                        task!,
                        providerMap: provider.providerTorrentIds,
                      );
                  if (tid == null || tid < 0) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsetsDirectional.only(start: 4),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        final uri = await TorrentStreamManager.instance
                            .startStreaming(tid, fileIndex);
                        if (uri == null) return;
                        final launched = await launchUrl(
                          uri,
                          mode: LaunchMode.externalApplication,
                        );
                        if (!launched && btnCtx.mounted) {
                          await Clipboard.setData(
                            ClipboardData(text: uri.toString()),
                          );
                          if (btnCtx.mounted) {
                            ThemedSnackbar.show(
                              btnCtx,
                              message:
                                  'Stream URL copied — open in VLC / MX Player',
                              color: accent,
                              icon: Icons.play_circle_outline_rounded,
                              isDarkMode: isDark,
                            );
                          }
                        }
                      },
                      child: Tooltip(
                        message: 'Stream while downloading',
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(
                            Icons.play_circle_outline_rounded,
                            size: 16,
                            color: accent,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 96),
              child: Text(
                !selected
                    ? (lengthKnown ? formatBytes(length.toDouble()) : '—')
                    : (rawBytes <= 0 && !done
                        ? '… / ${lengthKnown ? formatBytes(length.toDouble()) : '—'}'
                        : '${formatBytes(downloaded.toDouble())} / ${lengthKnown ? formatBytes(length.toDouble()) : '—'}'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: AppTheme.dataStyle(
                  isDark: isDark,
                  size: 9,
                  weight: FontWeight.w500,
                  color: mutedClr,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

