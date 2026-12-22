import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../core/services/background_gate.dart';
import '../../core/services/logging_service.dart';
import '../../core/services/performance_monitor.dart';
import '../../core/services/power_monitor.dart';
import '../../features/settings/provider/settings_provider.dart';

/// Ambient atmospheric background with soft radial glows and vignette.
///
/// Rendered statically inside a [RepaintBoundary] so the GPU rasterizes the
/// gradients once per theme/setting change rather than ticking every frame.
class GeometricGridBackground extends StatelessWidget {
  static bool enabled = true;

  final Widget child;

  const GeometricGridBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.of(context).size.width == 0) return child;

    bool isDark = true;
    bool isAmoled = false;
    bool classicUi = false;
    bool reduceVisuals = false;
    double gridOpacity = 20.0;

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

    final bgColor = AppTheme.getBackground(isDark, isAmoled: isAmoled);

    if (classicUi ||
        reduceVisuals ||
        !GeometricGridBackground.enabled ||
        PowerMonitor.isLowEndDevice ||
        PerformanceMonitor.shouldReduceMotion ||
        PowerMonitor.screenOff ||
        !BackgroundGate.allowHeavyOps) {
      return RepaintBoundary(
        child: ColoredBox(color: bgColor, child: child),
      );
    }

    final violetClr = isDark ? AppTheme.neonViolet : AppTheme.lightNeonViolet;
    final blueClr = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;

    return Stack(
      children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: ExcludeSemantics(
              child: CustomPaint(
                isComplex: true,
                willChange: false,
                painter: _AmbientBlobPainter(
                  isDark: isDark,
                  intensity: gridOpacity / 40.0,
                  bgColor: bgColor,
                  violetClr: violetClr,
                  blueClr: blueClr,
                ),
                size: Size.infinite,
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: child,
        ),
      ],
    );
  }
}

class _AmbientBlobPainter extends CustomPainter {
  final bool isDark;
  final double intensity;
  final Color bgColor;
  final Color violetClr;
  final Color blueClr;

  static final Paint _bgPaint = Paint();
  static final Paint _blobPaint = Paint();
  static final Paint _vignettePaint = Paint();

  _AmbientBlobPainter({
    required this.isDark,
    required this.intensity,
    required this.bgColor,
    required this.violetClr,
    required this.blueClr,
  });

  void _drawSoftBlob(
    Canvas canvas,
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
    _bgPaint.color = bgColor;
    if (PowerMonitor.screenOff || intensity <= 0) {
      canvas.drawRect(Offset.zero & size, _bgPaint);
      return;
    }

    // 1. Base Background
    canvas.drawRect(Offset.zero & size, _bgPaint);

    // 2. Soft Ambient Blobs (static cached layer for zero per-frame GPU cost)
    // Violet Blob (Top Left)
    _drawSoftBlob(
      canvas,
      Offset(size.width * 0.22, size.height * 0.16),
      violetClr,
      (isDark ? 0.12 : 0.06) * intensity,
      size.width * 0.6,
    );

    // Blue Blob (Top Right / Center)
    _drawSoftBlob(
      canvas,
      Offset(size.width * 0.78, size.height * 0.36),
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
    return oldDelegate.intensity != intensity ||
        oldDelegate.isDark != isDark ||
        oldDelegate.bgColor != bgColor ||
        oldDelegate.violetClr != violetClr ||
        oldDelegate.blueClr != blueClr;
  }
}
