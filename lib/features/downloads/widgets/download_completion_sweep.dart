import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/haptic_helper.dart';
import '../../../shared/design/dmx_motion.dart';
import '../../settings/provider/settings_provider.dart';
import '../models/download_task.dart';

/// Wraps a download card progress rail and fires a one-shot 600ms green sweep
/// + success haptic when [status] transitions to [DownloadStatus.completed].
///
/// Under reduce-motion (`DmxMotion.shouldReduceMotion(context)`), the sweep
/// animation is skipped and the completed state renders immediately.
class DownloadCompletionSweep extends StatefulWidget {
  final DownloadStatus status;
  final bool isDark;
  final Widget child;

  const DownloadCompletionSweep({
    super.key,
    required this.status,
    required this.isDark,
    required this.child,
  });

  @override
  State<DownloadCompletionSweep> createState() =>
      _DownloadCompletionSweepState();
}

class _DownloadCompletionSweepState extends State<DownloadCompletionSweep>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweepController;
  bool _showSweep = false;

  @override
  void initState() {
    super.initState();
    _sweepController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() => _showSweep = false);
        }
      });
  }

  @override
  void didUpdateWidget(covariant DownloadCompletionSweep oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.status != DownloadStatus.completed &&
        widget.status == DownloadStatus.completed) {
      _triggerCompletionMoment();
    }
  }

  void _triggerCompletionMoment() {
    try {
      final settings = context.read<SettingsProvider>();
      HapticHelper.mediumImpact(settings);
    } catch (_) {
      try {
        HapticHelper.mediumImpact(SettingsProvider.instance);
      } catch (_) {}
    }

    if (DmxMotion.shouldReduceMotion(context)) {
      _sweepController.stop();
      if (_showSweep) setState(() => _showSweep = false);
      return;
    }

    setState(() => _showSweep = true);
    _sweepController.forward(from: 0.0);
  }

  @override
  void dispose() {
    _sweepController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_showSweep) return widget.child;

    final greenClr =
        widget.isDark ? AppTheme.neonGreen : AppTheme.lightNeonGreen;
    final curve = CurvedAnimation(
      parent: _sweepController,
      curve: DmxMotion.decelerate,
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: curve,
                builder: (context, _) {
                  final t = curve.value;
                  return FractionallySizedBox(
                    alignment: AlignmentDirectional.centerStart,
                    widthFactor: t.clamp(0.0, 1.0),
                    child: DecoratedBox(
                      key: const ValueKey('download_completion_sweep_bar'),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            greenClr.withValues(alpha: 0.0),
                            greenClr.withValues(alpha: 0.85),
                            greenClr,
                          ],
                          stops: const [0.0, 0.7, 1.0],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
