import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/services/power_monitor.dart';
import '../../../core/utils/file_utils.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../core/utils/localization.dart';
import '../../../core/utils/responsive.dart';
import '../../../shared/design/dmx_semantics.dart';
import '../../../shared/design/dmx_tokens.dart';
import '../../../shared/mixins/pausable_loop_animation.dart';
import '../../../shared/widgets/dmx_backdrop_filter.dart';
import '../../../shared/widgets/geometric_grid_background.dart';
import '../../downloads/models/download_task.dart';
import '../../downloads/provider/download_provider.dart';
import '../../settings/provider/settings_provider.dart';
import '../widgets/details_hero_card.dart';
import '../widgets/details_metadata_card.dart';
import '../widgets/details_telemetry_section.dart';

class DetailsScreen extends StatefulWidget {
  final String taskId;

  const DetailsScreen({super.key, required this.taskId});

  @override
  State<DetailsScreen> createState() => _DetailsScreenState();
}

class _DetailsScreenState extends State<DetailsScreen>
    with
        HapticHelper,
        TickerProviderStateMixin,
        WidgetsBindingObserver,
        PausableLoopAnimation<DetailsScreen> {
  late AnimationController _reveal;
  late AnimationController _pulse;

  final bool _graphExpanded = true;
  final Map<double, Animation<double>> _fadeAnimations = {};
  final Map<double, Animation<Offset>> _slideAnimations = {};

  bool _isDownloading = false;

  @override
  AnimationController get loopController => _pulse;

  @override
  bool get loopWanted => _isDownloading && !PowerMonitor.isLowEndDevice;

  @override
  void initState() {
    super.initState();

    _reveal = AnimationController(vsync: this, duration: AppTheme.motionReveal)
      ..forward();

    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );

    startPausableLoop();
  }

  @override
  void dispose() {
    stopPausableLoop();
    _reveal.dispose();
    _pulse.dispose();
    super.dispose();
  }

  Widget _stagger(double start, Widget child) {
    final fadeAnim = _fadeAnimations.putIfAbsent(
      start,
      () => _reveal.drive(
        CurveTween(
          curve: Interval(
            start,
            (start + 0.5).clamp(0.0, 1.0),
            curve: AppTheme.motionCurve,
          ),
        ),
      ),
    );

    final slideAnim = _slideAnimations.putIfAbsent(
      start,
      () => _reveal.drive(
        Tween<Offset>(begin: const Offset(0, 0.05), end: Offset.zero).chain(
          CurveTween(
            curve: Interval(
              start,
              (start + 0.5).clamp(0.0, 1.0),
              curve: AppTheme.motionCurve,
            ),
          ),
        ),
      ),
    );

    return FadeTransition(
      opacity: fadeAnim,
      child: SlideTransition(
        position: slideAnim,
        child: child,
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(
    BuildContext context, {
    required SettingsProvider settings,
    required bool isDark,
    required bool isAmoled,
    required bool isRtl,
  }) {
    final surfaceClr = AppTheme.surfaceColor(isDark, isAmoled: isAmoled);
    final borderClr = AppTheme.hairlineBorder(isDark, isAmoled: isAmoled);
    final textPrimary = AppTheme.textPrimaryOf(isDark);

    return AppBar(
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      flexibleSpace: ClipRect(
        child: settings.classicUi
            ? ColoredBox(color: surfaceClr)
            : DmxBackdropFilter(
                sigmaX: 12,
                sigmaY: 12,
                child: ColoredBox(
                  color: surfaceClr.withValues(alpha: isDark ? 0.84 : 0.92),
                ),
              ),
      ),
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Divider(
          height: 1,
          thickness: DmxTokens.borderThin,
          color: borderClr,
        ),
      ),
      leading: IconButton(
        icon: Icon(
          isRtl
              ? Icons.arrow_forward_ios_rounded
              : Icons.arrow_back_ios_new_rounded,
          size: 18,
          color: textPrimary,
        ),
        tooltip: MaterialLocalizations.of(context).backButtonTooltip,
        onPressed: () {
          triggerHaptic(settings);
          Navigator.pop(context);
        },
      ),
      title: Text(
        L10n.of(context, 'details_title'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: AppTheme.fontDisplay,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
          fontSize: 15.5,
          color: textPrimary,
        ),
      ),
    );
  }

  Widget _buildNotFoundState(
    BuildContext context, {
    required bool isDark,
    required bool isAmoled,
    required bool isRtl,
  }) {
    final redClr = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
    final borderClr = AppTheme.hairlineBorder(isDark, isAmoled: isAmoled);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(DmxTokens.space2xl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Container(
            padding: const EdgeInsets.all(DmxTokens.space2xl),
            decoration: BoxDecoration(
              color: AppTheme.surfaceColor(isDark, isAmoled: isAmoled),
              borderRadius: BorderRadius.circular(DmxTokens.radiusXl),
              border: Border.all(color: borderClr, width: DmxTokens.borderThin),
              boxShadow: AppTheme.cardShadow(isDark),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: redClr.withValues(alpha: isDark ? 0.14 : 0.10),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: redClr.withValues(alpha: isDark ? 0.28 : 0.22),
                      width: DmxTokens.borderThin,
                    ),
                  ),
                  child: Icon(
                    Icons.error_outline_rounded,
                    size: 28,
                    color: redClr,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  isRtl ? 'مهمة التنزيل غير موجودة' : 'Download Task Not Found',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: AppTheme.fontDisplay,
                    color: AppTheme.textPrimaryOf(isDark),
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
                const SizedBox(height: DmxTokens.spaceMd),
                OutlinedButton.icon(
                  onPressed: () => Navigator.pop(context),
                  icon: Icon(
                    isRtl
                        ? Icons.arrow_forward_rounded
                        : Icons.arrow_back_rounded,
                    size: 17,
                  ),
                  label: Text(
                    isRtl ? 'رجوع' : 'Go Back',
                    style: const TextStyle(
                      fontFamily: AppTheme.fontDisplay,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(120, 48),
                    foregroundColor: AppTheme.textPrimaryOf(isDark),
                    side: BorderSide(
                      color: AppTheme.hairlineBorder(
                        isDark,
                        isAmoled: isAmoled,
                        strong: true,
                      ),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = Provider.of<SettingsProvider>(context);
    final isDark = settings.isDarkMode;
    final isAmoled = settings.isAmoledMode;
    final isRtl = L10n.isRtl(context);

    return GeometricGridBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: _buildAppBar(
          context,
          settings: settings,
          isDark: isDark,
          isAmoled: isAmoled,
          isRtl: isRtl,
        ),
        body: Selector<DownloadProvider, (DownloadTask?, int)>(
          selector: (_, provider) {
            final idx = provider.tasks.indexWhere((t) => t.id == widget.taskId);
            final task = idx != -1 ? provider.tasks[idx] : null;
            final ulSpeed = task != null
                ? (provider.getTorrentUploadSpeed(task.id).toInt() ~/ 1024) * 1024
                : 0;
            return (task, ulSpeed);
          },
          builder: (context, data, child) {
            final task = data.$1;
            final provider = context.read<DownloadProvider>();

            if (task == null) {
              if (_pulse.isAnimating) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && _pulse.isAnimating) _pulse.stop();
                });
              }
              return _buildNotFoundState(
                context,
                isDark: isDark,
                isAmoled: isAmoled,
                isRtl: isRtl,
              );
            }

            final nowDownloading = task.status == DownloadStatus.downloading;
            if (_isDownloading != nowDownloading) {
              _isDownloading = nowDownloading;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) syncPausableLoop();
              });
            }

            final isSeeding = task.status == DownloadStatus.completed &&
                task.isTorrent &&
                task.seedingEnabled;
            final isDownloadingTorrent =
                task.status == DownloadStatus.downloading && task.isTorrent;

            final String speedText;
            if (isDownloadingTorrent) {
              final ulSpeed = provider.getTorrentUploadSpeed(task.id);
              speedText =
                  'DL: ${task.speedFormatted} | UL: ${formatBytes(ulSpeed)}/s';
            } else if (isSeeding) {
              final ulSpeed = provider.getTorrentUploadSpeed(task.id);
              speedText = 'UL: ${formatBytes(ulSpeed)}/s';
            } else {
              speedText = task.status == DownloadStatus.downloading
                  ? task.speedFormatted
                  : L10n.translateStatusName(context, task.status)
                      .toUpperCase();
            }

            final String etaText = isSeeding
                ? provider.getSeedingSummary(task.id)
                : (task.status == DownloadStatus.downloading)
                    ? L10n.translateStatus(
                        context,
                        task.status,
                        task.etaFormatted,
                      )
                    : L10n.of(context, 'details_inactive_eta');

            final statusColor = DmxSemantics.statusColor(
              task.status,
              context,
              isSeeding: task.isActivelySeeding,
              isDark: isDark,
            );
            final isTwoColumn = shouldShowTwoPaneDetails(context);

            final heroWidget = _stagger(
              0.0,
              Hero(
                tag: 'download_card_${widget.taskId}',
                createRectTween: (begin, end) =>
                    RectTween(begin: begin, end: end),
                child: DetailsHeroCard(
                  task: task,
                  statusColor: statusColor,
                  speedText: speedText,
                  etaText: etaText,
                  pulse: _pulse,
                ),
              ),
            );

            final actionRailWidget = _stagger(
              0.1,
              DetailsActionRail(
                task: task,
                provider: provider,
                settings: settings,
                statusColor: statusColor,
              ),
            );

            final primaryTelemetryWidget = _stagger(
              0.2,
              task.isTorrent
                  ? DetailsTorrentStatsPanel(task: task, provider: provider)
                  : DetailsChannelsPanel(
                      task: task,
                      provider: provider,
                      statusColor: statusColor,
                    ),
            );

            final bandwidthWidget = _stagger(
              0.3,
              DetailsBandwidthPanel(task: task, provider: provider),
            );

            final speedGraphWidget = _stagger(
              0.4,
              Visibility(
                visible: _graphExpanded,
                maintainState: false,
                child: DetailsSpeedGraphPanel(task: task, provider: provider),
              ),
            );

            final metadataWidget = _stagger(
              0.6,
              DetailsMetadataCard(task: task, provider: provider),
            );

            return Directionality(
              textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
              child: SafeArea(
                child: Center(
                  child: SizedBox(
                    width: contentMaxWidth(context),
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      padding: EdgeInsets.symmetric(
                        horizontal: screenPadding(context).left,
                        vertical: DmxTokens.spaceMd,
                      ),
                      child: isTwoColumn
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  flex: 5,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      heroWidget,
                                      const SizedBox(height: DmxTokens.spaceMd),
                                      actionRailWidget,
                                      const SizedBox(height: DmxTokens.spaceMd),
                                      primaryTelemetryWidget,
                                      const SizedBox(height: DmxTokens.spaceMd),
                                      bandwidthWidget,
                                      const SizedBox(height: 24),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  flex: 6,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      speedGraphWidget,
                                      if (_graphExpanded)
                                        const SizedBox(height: DmxTokens.spaceMd),
                                      if (task.isTorrent) ...[
                                        _stagger(
                                          0.5,
                                          DetailsTorrentFilesSection(
                                            task: task,
                                            provider: provider,
                                            settings: settings,
                                          ),
                                        ),
                                        const SizedBox(height: DmxTokens.spaceMd),
                                      ],
                                      metadataWidget,
                                      const SizedBox(height: 24),
                                    ],
                                  ),
                                ),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                heroWidget,
                                const SizedBox(height: DmxTokens.spaceMd),
                                actionRailWidget,
                                const SizedBox(height: DmxTokens.spaceMd),
                                primaryTelemetryWidget,
                                const SizedBox(height: DmxTokens.spaceMd),
                                bandwidthWidget,
                                const SizedBox(height: DmxTokens.spaceMd),
                                speedGraphWidget,
                                if (_graphExpanded) const SizedBox(height: DmxTokens.spaceMd),
                                if (task.isTorrent) ...[
                                  _stagger(
                                    0.5,
                                    DetailsTorrentFilesSection(
                                      task: task,
                                      provider: provider,
                                      settings: settings,
                                    ),
                                  ),
                                  const SizedBox(height: DmxTokens.spaceMd),
                                ],
                                metadataWidget,
                                const SizedBox(height: 24),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
