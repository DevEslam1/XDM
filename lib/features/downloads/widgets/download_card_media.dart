part of 'download_card.dart';

// ────────────────────────────────────────────────────────────────────────────
// Variant 2 — Media (single video / audio / playlist item)
// ────────────────────────────────────────────────────────────────────────────

class _MediaCard extends StatelessWidget with HapticHelper {
  final DownloadTask task;
  final bool compact;
  final bool isSelected;
  final bool isSelectionMode;

  const _MediaCard({
    required this.task,
    required this.compact,
    this.isSelected = false,
    this.isSelectionMode = false,
  });

  String get _qualityLabel {
    final preset = task.youtubeQualityPreset ?? '';
    if (preset == 'audio_only') return 'AUDIO';
    if (preset == 'best_combined' || preset == 'best') return 'BEST';
    if (preset == 'best_muxed') return 'MP4';
    return preset.toUpperCase();
  }

  bool get _hasAudioTrack =>
      task.mergedAudioUrl != null && task.mergedAudioUrl!.isNotEmpty;

  bool get _isAudioOnly => task.youtubeQualityPreset == 'audio_only';

  @override
  Widget build(BuildContext context) {
    final settings = context.read<SettingsProvider>();
    final isDark = context.select<SettingsProvider, bool>((s) => s.isDarkMode);
    final provider = context.read<DownloadProvider>();
    final statusColor = getEffectiveCardAccent(task, provider, isDark);
    final mutedClr = AppTheme.textMutedOf(isDark);
    final qualityColor = _isAudioOnly
        ? (isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen)
        : (isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan);

    final isSmallScreen = MediaQuery.sizeOf(context).width < 360;
    final horizPadding = isSmallScreen ? 10.0 : (compact ? 12.0 : 14.0);
    final vertPadding = isSmallScreen ? 10.0 : (compact ? 10.0 : 13.0);
    final itemGap = isSmallScreen ? 8.0 : 12.0;

    return _CardShell(
      accent: statusColor,
      isDark: isDark,
      isSelected: isSelected,
      onTap: () {
        triggerHaptic(settings);
        if (isSelectionMode) {
          provider.toggleTaskSelection(task.id);
          return;
        }
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => DetailsScreen(taskId: task.id)),
        );
      },
      onLongPress: () => _showAdvancedControls(context, task, settings),
      child: ClipRect(
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: horizPadding,
            vertical: vertPadding,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: compact ? 44 : 52,
                    height: compact ? 34 : 40,
                    decoration: BoxDecoration(
                      color: isSelected
                          ? statusColor
                          : statusColor.withValues(
                              alpha: isDark ? 0.12 : 0.09,
                            ),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: statusColor.withValues(
                          alpha: isSelected ? 1.0 : (isDark ? 0.24 : 0.20),
                        ),
                        width: 0.9,
                      ),
                      image: !isSelected &&
                              task.thumbnailUrl != null &&
                              task.thumbnailUrl!.trim().isNotEmpty
                          ? DecorationImage(
                              image: CachedNetworkImageProvider(
                                task.thumbnailUrl!.trim().startsWith('//')
                                    ? 'https:${task.thumbnailUrl!.trim()}'
                                    : task.thumbnailUrl!.trim(),
                                maxWidth: 144,
                                maxHeight: 144,
                              ),
                              fit: BoxFit.cover,
                              onError: (context, error) {
                                // Fallback to icon if image fails to load
                              },
                            )
                          : null,
                    ),
                    child: isSelected
                        ? Icon(
                            Icons.check_rounded,
                            color: AppTheme.inkOn(statusColor),
                            size: 20,
                          )
                        : (task.thumbnailUrl != null &&
                                task.thumbnailUrl!.trim().isNotEmpty
                            ? null
                            : Icon(
                                _isAudioOnly
                                    ? Icons.audiotrack_rounded
                                    : Icons.play_arrow_rounded,
                                color: statusColor,
                                size: compact ? 18 : 22,
                              )),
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
                                message: task.fileName.trim().isEmpty
                                    ? 'Untitled Media'
                                    : task.fileName,
                                child: Text(
                                  task.fileName.trim().isEmpty
                                      ? 'Untitled Media'
                                      : task.fileName,
                                  textDirection: TextDirection.ltr,
                                  style: AppTheme.dataStyle(
                                    isDark: isDark,
                                    size: compact ? 13 : 14,
                                    weight: FontWeight.w700,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            if (task.siteDisplayName != null) ...[
                              const SizedBox(width: 4),
                              _SiteBadge(
                                name: task.siteDisplayName!,
                                isDark: isDark,
                              ),
                            ],
                          ],
                        ),
                        SizedBox(height: compact ? 2 : 3),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _StatusChip(task: task, isDark: isDark),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: qualityColor.withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(7),
                                border: Border.all(
                                  color: qualityColor.withValues(alpha: 0.3),
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                _qualityLabel,
                                style: AppTheme.microLabel(
                                  isDark: isDark,
                                  color: qualityColor,
                                  size: 8,
                                ),
                              ),
                            ),
                            if (_hasAudioTrack && !_isAudioOnly)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: mutedClr.withValues(alpha: 0.10),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.audio_file_rounded,
                                      size: 11,
                                      color: mutedClr,
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      'A/V',
                                      style: AppTheme.microLabel(
                                        isDark: isDark,
                                        size: 8,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                        _QueuedSubtext(task: task, isDark: isDark),
                      ],
                    ),
                  ),
                  _ControlCluster(task: task),
                ],
              ),
              SizedBox(height: compact ? 2 : 4),
              _TelemetryStrip(task: task, isDark: isDark, accent: statusColor),
              SizedBox(height: compact ? 2 : 4),
              _ProgressRow(task: task, isDark: isDark, color: statusColor),
              if (task.statusMessage != null &&
                  task.statusMessage!.isNotEmpty &&
                  task.status != DownloadStatus.completed)
                _NoticeRow(
                  text: task.statusMessage!,
                  color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                  icon: _statusMessageIcon(task.statusMessage),
                  isDark: isDark,
                ),
              if (task.status == DownloadStatus.failed &&
                  task.errorMessage != null)
                _NoticeRow(
                  text: task.errorMessage!,
                  color: statusColor,
                  icon: Icons.error_outline,
                  isDark: isDark,
                ),
              if (task.status == DownloadStatus.failed &&
                  task.recoveryHint != null &&
                  task.recoveryHint!.isNotEmpty)
                _RecoveryHintRow(text: task.recoveryHint!, isDark: isDark),
              if (task.status != DownloadStatus.downloading &&
                  task.status != DownloadStatus.completed &&
                  task.pauseReason == PauseReason.urlExpired &&
                  task.downloadPageUrl != null &&
                  task.downloadPageUrl!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        foregroundColor:
                            isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 15),
                      label: Text(
                        L10n.isRtl(context)
                            ? 'تحديث رابط التحميل'
                            : 'Refresh download link',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onPressed: () {
                        context.read<DownloadProvider>().startLinkRefresh(
                              taskId: task.id,
                              fileName: task.fileName,
                              pageUrl: task.downloadPageUrl!,
                            );
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}


// ────────────────────────────────────────────────────────────────────────────
// Playlist group card — groups playlist videos into one card
// ────────────────────────────────────────────────────────────────────────────

class PlaylistGroupCard extends StatefulWidget {
  final String playlistId;
  final String title;
  final List<DownloadTask> items;

  const PlaylistGroupCard({
    super.key,
    required this.playlistId,
    required this.title,
    required this.items,
  });

  @override
  State<PlaylistGroupCard> createState() => _PlaylistGroupCardState();
}

class _PlaylistGroupCardState extends State<PlaylistGroupCard>
    with HapticHelper {
  bool _expanded = false;

  int get _completedCount =>
      widget.items.where((t) => t.status == DownloadStatus.completed).length;

  double get _overallProgress {
    // FIX-UI-01: Guard against zero/negative totals and clamp the
    // numerator so the bar never exceeds 100%.
    final total = widget.items.fold<int>(
        0, (s, t) => s + (t.resolvedFileSize > 0 ? t.resolvedFileSize : 0));
    if (total <= 0) return 0.0;
    final done = widget.items.fold<int>(
        0,
        (s, t) =>
            s +
            t.displayDownloadedBytes
                .clamp(0, t.resolvedFileSize > 0 ? t.resolvedFileSize : 0));
    return (done / total).clamp(0.0, 1.0);
  }

  bool get _anyDownloading =>
      widget.items.any((t) => t.status == DownloadStatus.downloading);

  bool get _allDone =>
      widget.items.isNotEmpty && _completedCount == widget.items.length;

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final settings = context.read<SettingsProvider>();
    final isDark = context.select<SettingsProvider, bool>((s) => s.isDarkMode);
    final isRtl = L10n.isRtl(context);
    final provider = context.read<DownloadProvider>();
    final accent = _allDone
        ? (isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen)
        : (isDark ? AppTheme.neonRed : AppTheme.lightNeonRed);
    final mutedClr = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;

    return _CardShell(
      accent: accent,
      isDark: isDark,
      onTap: () {
        triggerHaptic(settings);
        setState(() => _expanded = !_expanded);
      },
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: accent.withValues(alpha: 0.15),
                      width: 0.8,
                    ),
                  ),
                  child: Icon(
                    Icons.queue_music_rounded,
                    color: accent,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.title,
                        style: AppTheme.dataStyle(
                          isDark: isDark,
                          size: 14,
                          weight: FontWeight.w700,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: accent.withValues(alpha: 0.28),
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              isRtl
                                  ? 'قائمة تشغيل • ${widget.items.length} فيديو'
                                  : 'PLAYLIST • ${widget.items.length} VIDEOS',
                              style: AppTheme.microLabel(
                                isDark: isDark,
                                color: accent,
                                size: 8,
                              ),
                            ),
                          ),
                          Text(
                            '$_completedCount/${widget.items.length}',
                            style: AppTheme.dataStyle(
                              isDark: isDark,
                              size: 11,
                              color: mutedClr,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (_anyDownloading)
                  _ControlButton(
                    icon: Icons.pause_rounded,
                    color:
                        isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                    tooltip: isRtl ? 'إيقاف الكل' : 'Pause all',
                    onPressed: () {
                      triggerHaptic(settings);
                      for (final t in widget.items) {
                        if (t.status == DownloadStatus.downloading) {
                          provider.pauseTask(t.id);
                        }
                      }
                    },
                  )
                else if (!_allDone)
                  _ControlButton(
                    icon: Icons.play_arrow_rounded,
                    color: isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue,
                    filled: true,
                    tooltip: isRtl ? 'استئناف الكل' : 'Resume all',
                    onPressed: () {
                      triggerHaptic(settings);
                      for (final t in widget.items) {
                        if (t.status == DownloadStatus.paused ||
                            t.status == DownloadStatus.queued) {
                          provider.resumeTask(t.id);
                        }
                      }
                    },
                  ),
                const SizedBox(width: 6),
                AnimatedRotation(
                  turns: _expanded ? 0.5 : 0,
                  duration: AppTheme.motionBase,
                  child: Icon(
                    Icons.keyboard_arrow_up_rounded,
                    size: 20,
                    color: mutedClr,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            // Aggregate progress + total percentage
            Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Stack(
                      children: [
                        Container(
                          height: 6,
                          decoration: AppTheme.progressTrack(isDark: isDark),
                        ),
                        AnimatedFractionallySizedBox(
                          widthFactor: _overallProgress,
                          duration: const Duration(milliseconds: 400),
                          curve: AppTheme.motionCurve,
                          child: Container(
                            height: 6,
                            decoration: AppTheme.progressFill(accent),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  '${(_overallProgress * 100).toStringAsFixed(1)}%',
                  style: AppTheme.dataStyle(
                    isDark: isDark,
                    size: 15,
                    weight: FontWeight.w800,
                    color: accent,
                  ),
                ),
              ],
            ),
            AnimatedCrossFade(
              firstChild: const SizedBox(width: double.infinity),
              secondChild: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(
                  children: [
                    Divider(
                      color: isDark
                          ? AppTheme.borderSubtle
                          : AppTheme.lightBorderSubtle,
                      height: 1,
                    ),
                    const SizedBox(height: 10),
                    ...widget.items.map(
                      (t) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _MediaCard(task: t, compact: true),
                      ),
                    ),
                  ],
                ),
              ),
              crossFadeState: _expanded
                  ? CrossFadeState.showSecond
                  : CrossFadeState.showFirst,
              duration: AppTheme.motionBase,
              firstCurve: AppTheme.motionCurve,
              secondCurve: AppTheme.motionCurve,
              sizeCurve: AppTheme.motionCurve,
            ),
          ],
        ),
      ),
    );
  }
}

