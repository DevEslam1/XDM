part of 'download_card.dart';

// ────────────────────────────────────────────────────────────────────────────
// Status chip — pulses while downloading / seeding
// ────────────────────────────────────────────────────────────────────────────

// FIX P0-1: StatusChipPulseDriver — Replace Timer.periodic with efficient Ticker & stopAll
class StatusChipPulseDriver with WidgetsBindingObserver {
  StreamSubscription? _screenSub;

  StatusChipPulseDriver._internal() {
    WidgetsBinding.instance.addObserver(this);
    _screenSub = PowerMonitor.screenStateStream.listen((screenOn) {
      if (!screenOn) {
        _stop();
      } else if (_refCount > 0 && !DownloadEngine.isInBackground) {
        _start();
      }
    });
  }

  static final StatusChipPulseDriver instance =
      StatusChipPulseDriver._internal();
  factory StatusChipPulseDriver() => instance;

  static void stopAll() {
    instance._stop();
  }

  final ValueNotifier<double> value = ValueNotifier<double>(0.7);
  // FIX-3.7: Switch from Ticker to Timer.periodic(50ms) to reduce CPU overhead
  Timer? _timer;
  int _refCount = 0;
  int _visibleChips = 0;
  int get visibleChips => _visibleChips;
  double _current = 0.4;
  bool _increasing = true;

  void incrementVisibleChips() {
    _visibleChips++;
  }

  void decrementVisibleChips() {
    _visibleChips = (_visibleChips - 1).clamp(0, 999999);
    if (_visibleChips == 0) {
      _stop();
    }
  }

  void addRef() {
    _refCount++;
    if (_timer == null || !_timer!.isActive) {
      _start();
    }
  }

  void removeRef() {
    _refCount = (_refCount - 1).clamp(0, 999999);
    if (_refCount == 0) {
      _stop();
    }
  }

  void stop() {
    _stop();
  }

  void restartIfActive() {
    if (_refCount > 0 &&
        !PowerMonitor.screenOff &&
        !DownloadEngine.isInBackground &&
        !PerformanceMonitor.shouldReduceMotion) {
      _start();
    }
  }

  void _start() {
    if (PowerMonitor.screenOff ||
        PowerMonitor.isLowEndDevice ||
        PowerMonitor.batterySaverMode != BatterySaverMode.off ||
        DownloadEngine.isInBackground ||
        PerformanceMonitor.shouldReduceMotion ||
        _refCount <= 0) {
      return;
    }
    _stop();
    // 80ms cadence (~12.5 Hz) with proportional 0.048 step keeps the breathing
    // opacity transition visually smooth while cutting CPU timer wakeups ~38%.
    _timer = Timer.periodic(const Duration(milliseconds: 80), (_) {
      if (PowerMonitor.screenOff ||
          PowerMonitor.isLowEndDevice ||
          PowerMonitor.batterySaverMode != BatterySaverMode.off ||
          DownloadEngine.isInBackground ||
          PerformanceMonitor.shouldReduceMotion ||
          _refCount <= 0) {
        _stop();
        return;
      }
      if (_increasing) {
        _current += 0.048;
        if (_current >= 1.0) {
          _current = 1.0;
          _increasing = false;
        }
      } else {
        _current -= 0.048;
        if (_current <= 0.4) {
          _current = 0.4;
          _increasing = true;
        }
      }
      if ((value.value - _current).abs() > 0.01) {
        value.value = _current;
      }
    });
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _stop();
    } else if (state == AppLifecycleState.resumed && _refCount > 0) {
      if (!PowerMonitor.screenOff && !DownloadEngine.isInBackground) {
        _start();
      }
    }
  }

  void dispose() {
    _stop();
    _screenSub?.cancel();
    _screenSub = null;
    WidgetsBinding.instance.removeObserver(this);
  }
}

typedef _StatusChipPulseDriver = StatusChipPulseDriver;

class _StatusChip extends StatefulWidget {
  final DownloadTask task;
  final bool isDark;
  final String? overrideLabel;

  const _StatusChip({
    required this.task,
    required this.isDark,
    this.overrideLabel,
  });

  @override
  State<_StatusChip> createState() => _StatusChipState();
}

class _StatusChipState extends State<_StatusChip> {
  bool _hasActiveRef = false;

  bool _shouldPulse(DownloadTask task) {
    return task.status == DownloadStatus.downloading ||
        (task.status == DownloadStatus.completed &&
            task.isTorrent &&
            task.seedingEnabled);
  }

  Timer? _syncDebounce;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPausableLoop();
  }

  @override
  void didUpdateWidget(_StatusChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.task.status != widget.task.status ||
        oldWidget.task.seedingEnabled != widget.task.seedingEnabled) {
      _syncPausableLoop();
    }
  }

  void _syncPausableLoop() => _syncPulse();

  void _syncPulse() {
    // FIX-P1-03: Debounce pulse driver reference updates during rapid scrolling/updates
    _syncDebounce?.cancel();
    _syncDebounce = Timer(const Duration(milliseconds: 100), () {
      if (!mounted) return;
      final provider = context.read<DownloadProvider>();
      final isTabVisible =
          provider.activeTabIndex == 0 || provider.activeTabIndex == 1;
      final needsPulse = _shouldPulse(widget.task) &&
          isTabVisible &&
          modernAnimationsAllowed(context);
      if (needsPulse && !_hasActiveRef) {
        _StatusChipPulseDriver().addRef();
        _hasActiveRef = true;
      } else if (!needsPulse && _hasActiveRef) {
        _StatusChipPulseDriver().removeRef();
        _hasActiveRef = false;
      }
    });
  }

  @override
  void dispose() {
    _syncDebounce?.cancel();
    if (_hasActiveRef) {
      _StatusChipPulseDriver().removeRef();
      _hasActiveRef = false;
    }
    super.dispose();
  }

  IconData get _icon {
    final task = widget.task;
    if (_isSeeding(task)) return Icons.cloud_upload;
    if (task.status == DownloadStatus.paused &&
        task.errorMessage != null &&
        task.errorMessage!.contains('WiFi')) {
      return Icons.wifi_off_rounded;
    }
    return switch (task.status) {
      DownloadStatus.queued => Icons.hourglass_empty,
      DownloadStatus.downloading => Icons.downloading,
      DownloadStatus.paused => Icons.pause_circle,
      DownloadStatus.completed => Icons.check_circle,
      DownloadStatus.failed => Icons.error,
      DownloadStatus.merging => Icons.merge_type_rounded, // FIX-B11
    };
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final isDark = widget.isDark;
    final overrideLabel = widget.overrideLabel;
    final provider = context.read<DownloadProvider>();

    final hasCategoryFilter =
        context.select((DownloadProvider p) => p.categoryFilters.isNotEmpty);
    final hasStatusFilter =
        context.select((DownloadProvider p) => p.statusFilter != 'All');
    final filterColor = (hasCategoryFilter || hasStatusFilter)
        ? getActiveFilterColor(provider, isDark)
        : null;

    final isWifiWaiting = task.status == DownloadStatus.paused &&
        task.errorMessage != null &&
        task.errorMessage!.contains('WiFi');

    Color color;
    String label;
    if (overrideLabel != null) {
      label = overrideLabel;
      color = isWifiWaiting
          ? (isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber)
          : getEffectiveCardAccent(task, provider, isDark,
              filterColor: filterColor);
    } else if (task.status == DownloadStatus.failed &&
        task.pauseReason == PauseReason.urlExpired) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Link expired — tap to refresh';
    } else if (task.status == DownloadStatus.failed) {
      color = getEffectiveCardAccent(task, provider, isDark,
          filterColor: filterColor);
      label = L10n.translateStatusName(context, task.status);
    } else if (task.status == DownloadStatus.completed) {
      color = getEffectiveCardAccent(task, provider, isDark,
          filterColor: filterColor);
      label = L10n.translateStatusName(context, task.status);
    } else if ((task.status == DownloadStatus.downloading ||
            task.status == DownloadStatus.queued) &&
        task.speed > 0 &&
        task.cycleState != CycleState.verifying &&
        task.cycleState != CycleState.merging) {
      color = getEffectiveCardAccent(task, provider, isDark,
          filterColor: filterColor);
      label = L10n.translateStatusName(context, DownloadStatus.downloading);
    } else if (task.cycleState == CycleState.verifying) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Re-verifying';
    } else if (task.cycleState == CycleState.resuming) {
      color = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
      label = 'Resuming…';
    } else if (task.cycleState == CycleState.allocating) {
      color = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
      label = 'Allocating disk space…';
    } else if (task.cycleState == CycleState.starting) {
      color = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
      label = 'Starting…';
    } else if (task.cycleState == CycleState.stalled) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Stalled';
    } else if (task.cycleState == CycleState.retrying) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Retrying…';
    } else if (task.cycleState == CycleState.updatingLinks) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Refreshing link…';
    } else if (task.cycleState == CycleState.fetchingMetadata) {
      color = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
      label = 'Fetching Metadata';
    } else if (task.status != DownloadStatus.downloading &&
        task.pauseReason == PauseReason.diskFull) {
      color = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
      label = 'Paused — disk full';
    } else if (task.status != DownloadStatus.downloading &&
        task.pauseReason == PauseReason.urlExpired) {
      color = isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber;
      label = 'Link expired — tap to refresh';
    } else {
      color = isWifiWaiting
          ? (isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber)
          : getEffectiveCardAccent(task, provider, isDark,
              filterColor: filterColor);
      label = isWifiWaiting
          ? L10n.of(context, 'waiting_wifi')
          : L10n.translateStatusName(context, task.status);
    }

    final isScheduled = task.status == DownloadStatus.paused &&
        task.scheduledAt != null &&
        task.scheduledAt!.isAfter(DateTime.now());

    final isPulseActive =
        _shouldPulse(task) && modernAnimationsAllowed(context);
    final isFetchingMeta = task.cycleState == CycleState.fetchingMetadata;

    Widget buildChipContainer(double pulseVal) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: isDark ? 0.12 : 0.09),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: color.withValues(alpha: (isDark ? 0.38 : 0.30) * pulseVal),
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isFetchingMeta || isPulseActive) ...[
              Container(
                width: 6,
                height: 6,
                margin: const EdgeInsetsDirectional.only(end: 5),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: pulseVal.clamp(0.45, 1.0)),
                  shape: BoxShape.circle,
                ),
              ),
            ] else ...[
              Icon(_icon, size: 12, color: color),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontFamily: AppTheme.fontDisplay,
                  fontSize: responsiveFontSize(context, 10.5),
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.15,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final Widget chipContent = isPulseActive
        ? ValueListenableBuilder<double>(
            valueListenable: _StatusChipPulseDriver().value,
            builder: (context, pulseVal, _) => buildChipContainer(pulseVal),
          )
        : buildChipContainer(1.0);

    final Widget semanticChip = Semantics(
      label: 'Status: $label',
      excludeSemantics: true,
      child: chipContent,
    );

    return RepaintBoundary(
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          semanticChip,
          if (isScheduled)
            Tooltip(
              message: formatLocalizedDateTime(context, task.scheduledAt!),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: AppTheme.chipDecoration(
                  color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                  isDark: isDark,
                  radius: 20,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.schedule_rounded,
                      size: 11,
                      color:
                          isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      formatLocalizedTime(context, task.scheduledAt!),
                      style: TextStyle(
                        fontSize: responsiveFontSize(context, 10),
                        fontFamily: AppTheme.fontDisplay,
                        color: isDark
                            ? AppTheme.neonAmber
                            : AppTheme.lightNeonAmber,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _QueuedSubtext extends StatelessWidget {
  final DownloadTask task;
  final bool isDark;

  const _QueuedSubtext({required this.task, required this.isDark});

  @override
  Widget build(BuildContext context) {
    if (task.status != DownloadStatus.queued || task.speed > 0) return const SizedBox.shrink();
    final activeCount =
        context.select((DownloadProvider p) => p.downloadingTasksCount);
    // FIX-P3: select() the single setting instead of watching the whole provider.
    final maxCount = context.select((SettingsProvider s) => s.maxDownloads);
    final effectiveMax = maxCount <= 0 ? 1 : maxCount;

    final text = L10n.of(
      context,
      'waiting_for_slot',
      args: {
        'active': activeCount,
        'max': effectiveMax,
      },
    );

    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Text(
        text,
        style: TextStyle(
          fontSize: responsiveFontSize(context, 9.5),
          color: isDark ? AppTheme.textMuted : AppTheme.lightTextMuted,
        ),
      ),
    );
  }
}

class _TelemetryStrip extends StatelessWidget {
  final DownloadTask task;
  final bool isDark;
  final Color accent;
  final double seedingUploadSpeed;

  const _TelemetryStrip({
    required this.task,
    required this.isDark,
    required this.accent,
    this.seedingUploadSpeed = 0,
  });

  @override
  Widget build(BuildContext context) {
    final seeding = _isSeeding(task);
    final isCompleted = task.status == DownloadStatus.completed && !seeding;
    final isDownloading = task.status == DownloadStatus.downloading || seeding;
    final mutedClr = isDark ? AppTheme.textMuted : AppTheme.lightTextMuted;
    final secClr =
        isDark ? AppTheme.textSecondary : AppTheme.lightTextSecondary;

    final String protoLabel;
    final Color badgeClr;
    if (task.isTorrent) {
      protoLabel = 'P2P';
      badgeClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    } else if (YoutubeService.isYoutubeUrl(task.url) || task.hasMergedAudio) {
      protoLabel = 'DASH';
      badgeClr = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
    } else {
      // FIX(M-4): Show "—" when protocol not yet measured instead of
      // fabricating "H1.1". H3 branch removed — no code path ever records it.
      final proto = ProtocolCache.get(task.url);
      protoLabel = switch (proto) {
        ProtocolSupport.http2 => 'H2',
        ProtocolSupport.http11 => 'H1.1',
        _ => '—',
      };
      badgeClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    }

    final protoBadge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: badgeClr.withValues(alpha: isDark ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: badgeClr.withValues(alpha: isDark ? 0.25 : 0.20),
          width: 0.6,
        ),
      ),
      child: Text(
        protoLabel,
        style: TextStyle(
          fontSize: responsiveFontSize(context, 9.5),
          fontWeight: FontWeight.w700,
          fontFamily: AppTheme.fontDisplay,
          letterSpacing: 0.4,
          color: badgeClr,
        ),
      ),
    );

    final effectiveSeedingSpeed = seedingUploadSpeed > 0
        ? seedingUploadSpeed
        : (seeding
            ? context.read<DownloadProvider>().getTorrentUploadSpeed(task.id)
            : 0.0);

    final stripBg =
        AppTheme.textPrimaryOf(isDark).withValues(alpha: isDark ? 0.03 : 0.025);

    // Completed downloads: clean single metadata line
    if (isCompleted) {
      return RepaintBoundary(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: stripBg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Icon(Icons.sd_storage_outlined, size: 13, color: mutedClr),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  task.sizeFormatted,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.dataStyle(
                    isDark: isDark,
                    size: 11.5,
                    weight: FontWeight.w600,
                    color: secClr,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              protoBadge,
            ],
          ),
        ),
      );
    }

    // Active downloading or seeding: 2-row live telemetry with sparkline
    if (isDownloading) {
      // FIX-UI-05: Show correct speed for seeding torrents
      final speedText = seeding
          ? '${formatBytes(effectiveSeedingSpeed)}/s'
          : task.speedFormatted;
      final etaText = seeding ? 'SEEDING' : task.etaFormatted;

      return RepaintBoundary(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: stripBg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Icon(
                          seeding ? Icons.upload_rounded : Icons.speed_rounded,
                          size: 13,
                          color: accent,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            speedText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.dataStyle(
                              isDark: isDark,
                              size: 12,
                              weight: FontWeight.w700,
                              color: accent,
                            ).copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Icon(Icons.schedule_rounded, size: 13, color: mutedClr),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            etaText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.dataStyle(
                              isDark: isDark,
                              size: 11.5,
                              color: secClr,
                            ).copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Builder(
                    builder: (context) {
                      final provider = context.read<DownloadProvider>();
                      final history = provider.getSpeedHistory(task.id);
                      if (history.length >= 2) {
                        final screenW = MediaQuery.sizeOf(context).width;
                        final sparkWidth = screenW < 340
                            ? 42.0
                            : (screenW < 400 ? 56.0 : 72.0);
                        return Padding(
                          padding: const EdgeInsetsDirectional.only(start: 8),
                          child: _CardSparklineGraph(
                            history: history,
                            color: accent,
                            width: sparkWidth,
                          ),
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Row(
                children: [
                  Icon(Icons.sd_storage_outlined, size: 13, color: mutedClr),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      sizeProgressLabel(
                        received: task.combinedDownloadedBytes,
                        total: task.combinedTotalSize,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.dataStyle(
                        isDark: isDark,
                        size: 11,
                        color: secClr,
                      ).copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  protoBadge,
                ],
              ),
            ],
          ),
        ),
      );
    }

    // Only show live throughput / active-stage text in the strip; static
    // statuses (Paused / Queued / Failed) are already shown in the badge above.
    final String? speedText = switch (task.status) {
      DownloadStatus.downloading => task.speedFormatted,
      DownloadStatus.completed =>
        seeding ? '${formatBytes(effectiveSeedingSpeed)}/s' : null,
      DownloadStatus.merging => 'Merging…',
      DownloadStatus.queued ||
      DownloadStatus.paused ||
      DownloadStatus.failed =>
        null,
    };

    return RepaintBoundary(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: stripBg,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Icon(Icons.sd_storage_outlined, size: 13, color: mutedClr),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                task.downloadedBytes > 0
                    ? '${task.downloadedSizeFormatted} / ${task.sizeFormatted}'
                    : task.sizeFormatted,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.dataStyle(
                  isDark: isDark,
                  size: 11.5,
                  weight: FontWeight.w600,
                  color: secClr,
                ).copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            if (speedText != null) ...[
              const SizedBox(width: 8),
              Text(
                speedText,
                style: AppTheme.dataStyle(
                  isDark: isDark,
                  size: 11,
                  weight: FontWeight.w600,
                  color: mutedClr,
                ),
              ),
            ],
            const SizedBox(width: 8),
            protoBadge,
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Progress — chunked bar + total percentage readout
// ────────────────────────────────────────────────────────────────────────────

class _ChunkedProgressBar extends StatelessWidget {
  final DownloadTask task;
  final bool isDark;
  final Color color;

  const _ChunkedProgressBar({
    required this.task,
    required this.isDark,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    if (task.hasUnknownSize || task.isIndeterminate) {
      final isActivelyRunning = task.status == DownloadStatus.downloading ||
          task.status == DownloadStatus.merging;
      final trackColor = color.withValues(alpha: isDark ? 0.14 : 0.12);
      return ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          height: 8,
          child: LinearProgressIndicator(
            value: isActivelyRunning ? null : task.progress.clamp(0.0, 1.0),
            backgroundColor: trackColor,
            valueColor: AlwaysStoppedAnimation<Color>(color),
            minHeight: 8,
          ),
        ),
      );
    }
    final chunks = task.sanitizedChunks;
    final Widget bar;
    if (task.isTorrent || chunks.length <= 1 || task.hasMergedAudio) {
      final provider = context.read<DownloadProvider>();
      bar = RepaintBoundary(
        child: IsolatedProgressBar(
          progress: provider.progressNotifier(task.id),
          isDark: isDark,
          isTorrent: task.isTorrent,
          height: 8,
          chunkFingerprint: Object.hashAll(chunks),
          // Use the card's status accent so the bar is always consistent:
          // red for paused, green for completed, violet for downloading, etc.
          color: color,
        ),
      );
    } else {
      // FIX(UI4): Isolate multi-chunk bar repaints with quantized 0.5% diffing
      bar = RepaintBoundary(
        child: Selector<DownloadProvider, List<double>>(
          selector: (_, p) {
            final t = p.taskById(task.id);
            return t?.sanitizedChunks ?? [];
          },
          shouldRebuild: (prev, next) {
            if (prev.length != next.length) return true;
            for (int i = 0; i < prev.length; i++) {
              if ((prev[i] * 200).floor() != (next[i] * 200).floor()) {
                return true;
              }
            }
            return false;
          },
          builder: (_, liveChunks, __) {
            final activeChunks = liveChunks.isNotEmpty ? liveChunks : chunks;
            return SizedBox(
              height: 8,
              child: CustomPaint(
                painter: _ChunkPainter(
                  chunks: activeChunks,
                  isDark: isDark,
                  color: color,
                ),
                size: const Size(double.infinity, 8),
              ),
            );
          },
        ),
      );
    }

    return XdmSemantics.progress(
      label: 'Download progress',
      value: task.progress,
      child: bar,
    );
  }
}

class _ChunkPainter extends CustomPainter {
  final List<double> chunks;
  final bool isDark;
  final Color color;
  final int chunksHash;

  _ChunkPainter({
    required this.chunks,
    required this.isDark,
    required this.color,
  }) : chunksHash = Object.hashAll(chunks);

  @override
  void paint(Canvas canvas, Size size) {
    if (chunks.isEmpty || size.width <= 0 || size.height <= 0) return;
    final gap = chunks.length > 12 ? 1.5 : 2.5;
    final totalSpacing = (chunks.length - 1) * gap;
    final chunkWidth = ((size.width - totalSpacing) / chunks.length).clamp(
      1.0,
      size.width,
    );
    final radius =
        Radius.circular((size.height / 2).clamp(1.5, chunkWidth / 2));
    final trackPaint = Paint()
      ..color =
          AppTheme.textPrimaryOf(isDark).withValues(alpha: isDark ? 0.08 : 0.07)
      ..style = PaintingStyle.fill;
    final completePaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    for (int i = 0; i < chunks.length; i++) {
      final left = i * (chunkWidth + gap);
      final raw = chunks[i];
      final p = raw.isNaN ? 0.0 : raw.clamp(0.0, 1.0);
      final rrect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, 0, chunkWidth, size.height),
        radius,
      );
      canvas.drawRRect(rrect, trackPaint);
      if (p > 0) {
        final fillWidth = chunkWidth * p;
        final fillRect = Rect.fromLTWH(left, 0, fillWidth, size.height);
        final fillRRect = RRect.fromRectAndRadius(fillRect, radius);
        if (p >= 0.999) {
          canvas.drawRRect(fillRRect, completePaint);
        } else {
          final activePaint = Paint()
            ..shader = LinearGradient(
              colors: [color.withValues(alpha: 0.72), color],
            ).createShader(fillRect)
            ..style = PaintingStyle.fill;
          canvas.drawRRect(fillRRect, activePaint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ChunkPainter oldDelegate) {
    return oldDelegate.chunksHash != chunksHash ||
        oldDelegate.isDark != isDark ||
        oldDelegate.color != color;
  }
}

class _ProgressRow extends StatelessWidget {
  final DownloadTask task;
  final bool isDark;
  final Color color;

  const _ProgressRow({
    required this.task,
    required this.isDark,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final isDownloading = task.status == DownloadStatus.downloading;
    final showIndeterminate =
        (task.hasUnknownSize || task.isIndeterminate) && isDownloading;

    return RepaintBoundary(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Semantics(
                  excludeSemantics: true,
                  label: 'Progress',
                  value: showIndeterminate
                      ? formatBytes(task.downloadedBytes)
                      : '${(task.progress.clamp(0.0, 1.0) * 100 / 5).round() * 5}%',
                  child: RepaintBoundary(
                    child: SizedBox(
                      width: double.infinity,
                      height: 6.0,
                      child: DownloadCompletionSweep(
                        status: task.status,
                        isDark: isDark,
                        child: showIndeterminate
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  minHeight: 6.0,
                                  color: color,
                                  backgroundColor:
                                      color.withValues(alpha: 0.15),
                                ),
                              )
                            : _ChunkedProgressBar(
                                task: task, isDark: isDark, color: color),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              // Total percentage or byte count readout
              SizedBox(
                width: showIndeterminate ? 80 : 48,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(
                    showIndeterminate
                        ? formatBytes(task.downloadedBytes)
                        : task.progressPercentString,
                    textAlign: TextAlign.end,
                    style: AppTheme.dataStyle(
                      isDark: isDark,
                      size: showIndeterminate ? 11 : 13,
                      weight: FontWeight.w800,
                      color: color,
                    ),
                  ),
                ),
              ),
            ],
          ),
          // FIX(05): Audio progress indicator for YouTube downloads with separate audio track
          if (task.hasMergedAudio) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(Icons.audiotrack,
                    size: 12, color: color.withValues(alpha: 0.8)),
                const SizedBox(width: 4),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: task.audioProgress.clamp(0.0, 1.0),
                      minHeight: 3.0,
                      color: color.withValues(alpha: 0.7),
                      backgroundColor: color.withValues(alpha: 0.15),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  task.audioProgressPercentString,
                  style: AppTheme.microLabel(
                    isDark: isDark,
                    size: 9,
                    color: color,
                  ),
                ),
              ],
            ),
          ],
          // FIX(09 & FIX-17): Display partial size indicator when video size unknown
          if (task.isTotalSizePartial) ...[
            const SizedBox(height: 2),
            Text(
              'Video size unknown',
              style: AppTheme.microLabel(isDark: isDark, color: color, size: 9),
            ),
          ],
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Control cluster — pause / resume / retry / open / delete
// (torrent pause & resume go through the same provider calls; the provider
//  now validates the native torrent handle so resume actually re-attaches)
// ────────────────────────────────────────────────────────────────────────────

class _ControlButton extends StatefulWidget {
  final IconData icon;
  final Color color;
  final VoidCallback? onPressed;
  final String tooltip;
  final bool filled;
  final bool isLoading;
  final bool compact;

  const _ControlButton({
    super.key,
    required this.icon,
    required this.color,
    required this.onPressed,
    required this.tooltip,
    this.filled = false,
    this.isLoading = false,
    this.compact = false,
  });

  @override
  State<_ControlButton> createState() => _ControlButtonState();
}

class _ControlButtonState extends State<_ControlButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final btnSize = widget.compact ? 34.0 : 38.0;
    const hitSize = 48.0;
    return Semantics(
      button: true,
      label: widget.tooltip,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: hitSize, minHeight: 48),
        child: Center(
          child: Tooltip(
            message: widget.tooltip,
            child: GestureDetector(
              onTapDown: widget.isLoading || widget.onPressed == null
                  ? null
                  : (_) => setState(() => _pressed = true),
              onTapUp: widget.isLoading || widget.onPressed == null
                  ? null
                  : (_) => setState(() => _pressed = false),
              onTapCancel: () => setState(() => _pressed = false),
              onTap: widget.isLoading
                  ? null
                  : () {
                      HapticFeedback.lightImpact();
                      widget.onPressed?.call();
                    },
              child: AnimatedScale(
                scale: _pressed ? 0.88 : 1.0,
                duration: AppTheme.motionFast,
                curve: AppTheme.motionSpring,
                child: AnimatedContainer(
                  duration: AppTheme.motionBase,
                  width: btnSize,
                  height: btnSize,
                  decoration: BoxDecoration(
                    color: widget.filled
                        ? widget.color
                        : widget.color.withValues(alpha: 0.11),
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(
                      color: widget.color
                          .withValues(alpha: widget.filled ? 0 : 0.24),
                      width: 0.8,
                    ),
                  ),
                  child: Center(
                    child: widget.isLoading
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                widget.filled
                                    ? AppTheme.inkOn(widget.color)
                                    : widget.color,
                              ),
                            ),
                          )
                        : AnimatedSwitcher(
                            duration: const Duration(milliseconds: 220),
                            switchInCurve: Curves.easeOutBack,
                            switchOutCurve: Curves.easeIn,
                            transitionBuilder: (child, anim) => ScaleTransition(
                              scale: Tween<double>(begin: 0.8, end: 1.0)
                                  .animate(anim),
                              child:
                                  FadeTransition(opacity: anim, child: child),
                            ),
                            child: Icon(
                              widget.icon,
                              key: ValueKey(widget.icon),
                              size: widget.compact ? 17 : 18,
                              color: widget.filled
                                  ? AppTheme.inkOn(widget.color)
                                  : widget.color,
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ControlCluster extends StatelessWidget with HapticHelper {
  final DownloadTask task;

  const _ControlCluster({required this.task});

  @override
  Widget build(BuildContext context) {
    final provider = context.read<DownloadProvider>();
    final settings = context.read<SettingsProvider>();
    final isDark = settings.isDarkMode;
    final accent = getEffectiveCardAccent(task, provider, isDark);
    final isPending = context
        .select((DownloadProvider p) => p.isTaskOperationPending(task.id));
    final isRtl = L10n.isRtl(context);

    final isSmallScreen = MediaQuery.sizeOf(context).width < 360;
    Widget actionBtn;

    if (isPending) {
      actionBtn = _ControlButton(
        key: ValueKey('pending_${task.id}'),
        icon: task.status == DownloadStatus.downloading
            ? Icons.pause_rounded
            : Icons.play_arrow_rounded,
        color: accent,
        filled: true,
        isLoading: true,
        compact: isSmallScreen,
        tooltip: isRtl ? 'جاري المعالجة...' : 'Processing...',
        onPressed: null,
      );
    } else if (task.status == DownloadStatus.downloading) {
      actionBtn = _ControlButton(
        key: ValueKey('pause_${task.id}'),
        icon: Icons.pause_rounded,
        color: isDark ? AppTheme.neonAmber : AppTheme.lightNeonAmber,
        compact: isSmallScreen,
        tooltip: L10n.of(context, 'pause_btn'),
        onPressed: () {
          triggerHaptic(settings);
          provider.pauseTask(task.id);
        },
      );
    } else if (task.status == DownloadStatus.paused ||
        task.status == DownloadStatus.queued) {
      actionBtn = _ControlButton(
        key: ValueKey('resume_${task.id}'),
        icon: Icons.play_arrow_rounded,
        color: accent,
        filled: true,
        compact: isSmallScreen,
        tooltip: task.status == DownloadStatus.queued
            ? L10n.of(context, 'start_btn')
            : L10n.of(context, 'resume_btn'),
        onPressed: () {
          triggerHaptic(settings);
          provider.resumeTask(task.id);
        },
      );
    } else if (task.status == DownloadStatus.failed) {
      actionBtn = _ControlButton(
        key: ValueKey('retry_${task.id}'),
        icon: Icons.refresh_rounded,
        color: accent,
        filled: true,
        compact: isSmallScreen,
        tooltip: L10n.of(context, 'retry_label'),
        onPressed: () {
          triggerHaptic(settings);
          provider.retryTask(task.id);
        },
      );
    } else if (task.status == DownloadStatus.merging) {
      actionBtn = Row(
        key: ValueKey('merging_${task.id}'),
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation<Color>(accent),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            'Merging…',
            style: TextStyle(color: accent, fontSize: 11.5),
          ),
        ],
      );
    } else if (task.status == DownloadStatus.completed) {
      actionBtn = _ControlButton(
        key: ValueKey('open_${task.id}'),
        icon: Icons.folder_open_rounded,
        color: accent,
        filled: true,
        compact: isSmallScreen,
        tooltip: L10n.of(context, 'open_file_btn'),
        onPressed: () async {
          triggerHaptic(settings);
          final path = task.localFilePath;
          final fileExists = path.isNotEmpty &&
              (await File(path).exists() || await Directory(path).exists());
          if (!fileExists) {
            await provider.markCompletedFileMissing(task.id);
            if (context.mounted) {
              ThemedSnackbar.show(
                context,
                message: L10n.of(context, 'file_missing_msg'),
                color: isDark ? AppTheme.neonRed : AppTheme.lightNeonRed,
                icon: Icons.error_outline,
                isDarkMode: isDark,
              );
            }
            return;
          }
          if (context.mounted) {
            openFile(context, task.localFilePath, settings);
          }
        },
      );
    } else {
      actionBtn = const SizedBox.shrink();
    }

    return RepaintBoundary(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            switchInCurve: Curves.easeOutBack,
            switchOutCurve: Curves.easeIn,
            transitionBuilder: (Widget child, Animation<double> animation) {
              return ScaleTransition(
                scale: animation,
                child: FadeTransition(
                  opacity: animation,
                  child: child,
                ),
              );
            },
            child: actionBtn,
          ),
          const SizedBox(width: 4),
          _ControlButton(
            icon: Icons.more_vert_rounded,
            color: AppTheme.textSecondaryOf(isDark),
            compact: isSmallScreen,
            tooltip: L10n.of(context, 'options_btn'),
            onPressed: () => _showAdvancedControls(context, task, settings),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────────────────
// Status message / error rows
// ────────────────────────────────────────────────────────────────────────────

IconData _statusMessageIcon(String? message) {
  if (message == null) return Icons.info_outline_rounded;
  final m = message.toLowerCase();
  if (m.contains('wifi')) return Icons.wifi_off_rounded;
  if (m.contains('network') || m.contains('waiting')) {
    return Icons.signal_wifi_bad_rounded;
  }
  if (m.contains('merg')) return Icons.merge_type_rounded;
  if (m.contains('forbidden') || m.contains('403')) return Icons.block_rounded;
  if (m.contains('retry') || m.contains('retrying')) {
    return Icons.refresh_rounded;
  }
  if (m.contains('schedul')) return Icons.schedule_rounded;
  if (m.contains('paused') || m.contains('orphan')) {
    return Icons.pause_circle_outline_rounded;
  }
  if (m.contains('error') || m.contains('fail')) {
    return Icons.error_outline_rounded;
  }
  return Icons.info_outline_rounded;
}

class _NoticeRow extends StatelessWidget {
  final String text;
  final Color color;
  final IconData icon;
  final bool isDark;

  const _NoticeRow({
    required this.text,
    required this.color,
    required this.icon,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.25), width: 0.8),
      ),
      child: Row(
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: AppTheme.dataStyle(
                isDark: isDark,
                size: 10,
                weight: FontWeight.w600,
                color: color,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// Recovery-suggestion row shown under a failed card's error message.
class _RecoveryHintRow extends StatelessWidget {
  final String text;
  final bool isDark;

  const _RecoveryHintRow({required this.text, required this.isDark});

  @override
  Widget build(BuildContext context) {
    final hintColor = isDark ? AppTheme.neonCyan : AppTheme.lightNeonCyan;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Icon(
            Icons.lightbulb_outline,
            size: 12,
            color: hintColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: AppTheme.dataStyle(
                isDark: isDark,
                size: 10,
                weight: FontWeight.w500,
                color: hintColor,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}


class _CardSparklineGraph extends StatelessWidget {
  final List<double> history;
  final Color color;
  final double width;

  const _CardSparklineGraph({
    required this.history,
    required this.color,
    this.width = 80.0,
  });

  @override
  Widget build(BuildContext context) {
    if (PerformanceMonitor.shouldReduceMotion ||
        MediaQuery.disableAnimationsOf(context)) {
      return SizedBox(height: 24, width: width);
    }
    return RepaintBoundary(
      child: SizedBox(
        height: 24,
        width: width,
        child: ExcludeSemantics(
          child: CustomPaint(
            painter: _SparklinePainter(history, color),
          ),
        ),
      ),
    );
  }
}

class _SparklinePainter extends CustomPainter {
  final List<double> history;
  final Color color;

  _SparklinePainter(this.history, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (history.length < 2) return;
    final maxSpeed = history.reduce((a, b) => a > b ? a : b);
    if (maxSpeed <= 0) return;

    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path();
    final fillPath = Path();
    final stepX = size.width / (history.length - 1);

    for (int i = 0; i < history.length; i++) {
      final x = i * stepX;
      final y = size.height - ((history[i] / maxSpeed) * (size.height - 4) + 2);
      if (i == 0) {
        path.moveTo(x, y);
        fillPath.moveTo(x, size.height);
        fillPath.lineTo(x, y);
      } else {
        path.lineTo(x, y);
        fillPath.lineTo(x, y);
      }
    }
    fillPath.lineTo(size.width, size.height);
    fillPath.close();

    if (!DeviceTierService.current.isLowEnd) {
      final areaPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color.withValues(alpha: 0.22),
            color.withValues(alpha: 0.0),
          ],
        ).createShader(Offset.zero & size)
        ..style = PaintingStyle.fill;
      canvas.drawPath(fillPath, areaPaint);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) {
    if (oldDelegate.color != color) return true;
    return !listEquals(oldDelegate.history, history);
  }
}

class _SiteBadge extends StatelessWidget {
  final String name;
  final bool isDark;

  const _SiteBadge({required this.name, required this.isDark});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: AppTheme.textPrimaryOf(isDark)
            .withValues(alpha: isDark ? 0.08 : 0.05),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: AppTheme.hairlineBorder(isDark),
          width: 0.5,
        ),
      ),
      child: Text(
        name.toUpperCase(),
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          letterSpacing: 0.5,
          color: AppTheme.textSecondaryOf(isDark),
        ),
      ),
    );
  }
}
