// FIX-P1: GeometricGridBackground — Pause animation when backgrounded
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../core/services/background_gate.dart';
import '../../core/services/download_engine.dart';
import '../../core/services/logging_service.dart';
import '../../core/services/performance_monitor.dart';
import '../../core/services/power_monitor.dart';
import '../../features/downloads/provider/download_provider.dart';
import '../../features/settings/provider/settings_provider.dart';

class GeometricGridBackground extends StatefulWidget {
  static bool enabled = true;

  final Widget child;

  const GeometricGridBackground({super.key, required this.child});

  @override
  State<GeometricGridBackground> createState() =>
      _GeometricGridBackgroundState();
}

class _GeometricGridBackgroundState extends State<GeometricGridBackground>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 20),
    );
    if (_canAnimateNow) {
      _controller.repeat();
    }
    // Listen to power state changes
    PowerMonitor.batterySaverModeNotifier.addListener(_onPowerChanged);
  }

  bool get _canAnimateNow =>
      BackgroundGate.shouldAnimate &&
      !PowerMonitor.isLowEndDevice &&
      GeometricGridBackground.enabled &&
      DownloadEngine.activeDownloadsCount <= 2;

  void _onPowerChanged() {
    final canAnimate = _canAnimateNow;
    if (canAnimate && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!canAnimate && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      if (_controller.isAnimating) {
        _controller.stop();
      }
    } else if (state == AppLifecycleState.resumed) {
      final canAnimate = _canAnimateNow;
      if (canAnimate && !_controller.isAnimating) {
        _controller.repeat();
      }
    }
  }

  @override
  void dispose() {
    PowerMonitor.batterySaverModeNotifier.removeListener(_onPowerChanged);
    _controller.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.of(context).size.width == 0) return widget.child;

    bool isDark = true;
    bool isAmoled = false;
    bool classicUi = false;
    bool reduceVisuals = false;
    double gridOpacity = 20.0;
    bool hasActiveDownloads = false;

    try {
      isDark = context.select((SettingsProvider s) => s.isDarkMode);
      isAmoled = context.select((SettingsProvider s) => s.isAmoledMode);
      classicUi = context.select((SettingsProvider s) => s.classicUi);
      reduceVisuals = context.select((SettingsProvider s) => s.reduceVisuals);
      gridOpacity = context.select((SettingsProvider s) => s.gridOpacity);
    } catch (e) {
      assert(() {
        debugPrint(
            '[GeometricGridBackground] SettingsProvider not in context: $e');
        return true;
      }());
      try {
        final s = SettingsProvider.instance;
        isDark = s.isDarkMode;
        isAmoled = s.isAmoledMode;
        classicUi = s.classicUi;
        reduceVisuals = s.reduceVisuals;
        gridOpacity = s.gridOpacity;
      } catch (e, st) {
        LoggingService.logger('GeometricGridBackground')
            .warning('Failed to read fallback settings', e, st);
      }
    }

    try {
      hasActiveDownloads = context.select(
        (DownloadProvider p) => p.downloadingTasksCount > 0,
      );
    } catch (e) {
      assert(() {
        debugPrint(
            '[GeometricGridBackground] DownloadProvider not in context: $e');
        return true;
      }());
    }

    final bgColor = AppTheme.getBackground(isDark, isAmoled: isAmoled);

    if (classicUi ||
        reduceVisuals ||
        !GeometricGridBackground.enabled ||
        PowerMonitor.isLowEndDevice ||
        PerformanceMonitor.shouldReduceMotion ||
        MediaQuery.disableAnimationsOf(context) ||
        DownloadEngine.isInBackground ||
        PowerMonitor.screenOff ||
        !BackgroundGate.allowHeavyOps ||
        !BackgroundGate.shouldAnimate ||
        hasActiveDownloads) {
      if (_controller.isAnimating) {
        _controller.stop();
      }
      return RepaintBoundary(
        child: Container(color: bgColor, child: widget.child),
      );
    } else if (!_controller.isAnimating && BackgroundGate.shouldAnimate) {
      _controller.repeat();
    }

    final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    final blueClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;

    return RepaintBoundary(
      child: Stack(
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  return ExcludeSemantics(
                      child: CustomPaint(
                    painter: _AmbientBlobPainter(
                      progress: _controller.value,
                      isDark: isDark,
                      intensity: gridOpacity / 40.0,
                      bgColor: bgColor,
                      violetClr: violetClr,
                      blueClr: blueClr,
                    ),
                    size: Size.infinite,
                  ));
                },
              ),
            ),
          ),
          Positioned.fill(
            child: RepaintBoundary(
              child: widget.child,
            ),
          ),
        ],
      ),
    );
  }
}

class _AmbientBlobPainter extends CustomPainter {
  final double progress;
  final bool isDark;
  final double intensity;
  final Color bgColor;
  final Color violetClr;
  final Color blueClr;

  static final Paint _bgPaint = Paint();
  static final Paint _blobPaint = Paint();
  static final Paint _vignettePaint = Paint();

  _AmbientBlobPainter({
    required this.progress,
    required this.isDark,
    required this.intensity,
    required this.bgColor,
    required this.violetClr,
    required this.blueClr,
  });

  void _drawSoftBlob(
    Canvas canvas,
    Size size,
    Offset center,
    Color color,
    double alpha,
    double radius,
  ) {
    if (alpha <= 0) return;
    _blobPaint.shader = RadialGradient(
      colors: [
        color.withValues(alpha: alpha),
        color.withValues(alpha: alpha * 0.4),
        color.withValues(alpha: 0.0),
      ],
      stops: const [0.0, 0.3, 1.0],
      radius: 1.0,
    ).createShader(Rect.fromCircle(center: center, radius: radius));

    canvas.drawCircle(center, radius, _blobPaint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    // FIX-P1: Early return if screenOff or intensity <= 0
    _bgPaint.color = bgColor;
    if (PowerMonitor.screenOff || intensity <= 0) {
      canvas.drawRect(Offset.zero & size, _bgPaint);
      return;
    }

    // 1. Base Background
    canvas.drawRect(Offset.zero & size, _bgPaint);

    // 2. Soft Drifting Blobs (2 blobs for optimal GPU performance)
    final t = progress * 2 * math.pi;

    // Violet Blob (Top Left)
    final vX = size.width * 0.2 + math.sin(t) * 40;
    final vY = size.height * 0.15 + math.cos(t) * 40;
    _drawSoftBlob(
      canvas,
      size,
      Offset(vX, vY),
      violetClr,
      (isDark ? 0.12 : 0.06) * intensity,
      size.width * 0.6,
    );

    // Blue Blob (Top Right / Center)
    final bX = size.width * 0.8 + math.cos(t * 0.8) * 50;
    final bY = size.height * 0.35 + math.sin(t * 0.8) * 50;
    _drawSoftBlob(
      canvas,
      size,
      Offset(bX, bY),
      blueClr,
      (isDark ? 0.10 : 0.05) * intensity,
      size.width * 0.5,
    );

    // 3. Subtle Vignette for Dark Mode
    if (isDark) {
      _vignettePaint.shader = RadialGradient(
        center: Alignment.center,
        radius: 0.9,
        colors: [
          Colors.transparent,
          Colors.transparent,
          AppTheme.amoledBackground.withValues(alpha: 0.5),
        ],
        stops: const [0.0, 0.5, 1.0],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
      canvas.drawRect(Offset.zero & size, _vignettePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _AmbientBlobPainter oldDelegate) {
    return (oldDelegate.progress - progress).abs() > 0.05 ||
        oldDelegate.intensity != intensity ||
        oldDelegate.isDark != isDark;
  }
}
