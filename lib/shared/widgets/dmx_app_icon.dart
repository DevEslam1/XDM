import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import '../../core/app_theme.dart';
import '../../features/settings/provider/settings_provider.dart';
import '../mixins/pausable_loop_animation.dart';

class DmxAppIcon extends StatefulWidget {
  final double size;
  final bool showGlow;
  final Color? customColor;
  const DmxAppIcon({
    super.key,
    this.size = 64,
    this.showGlow = true,
    this.customColor,
  });

  @override
  State<DmxAppIcon> createState() => _DmxAppIconState();
}

class _DmxAppIconState extends State<DmxAppIcon>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        PausableLoopAnimation<DmxAppIcon> {
  late final AnimationController _ring;

  @override
  AnimationController get loopController => _ring;

  @override
  bool get loopWanted => widget.showGlow && super.loopWanted;

  @override
  void initState() {
    super.initState();
    _ring = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 6),
    );
    startPausableLoop();
  }

  @override
  void didUpdateWidget(DmxAppIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showGlow != widget.showGlow) {
      syncPausableLoop();
    }
  }

  @override
  void dispose() {
    stopPausableLoop();
    _ring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (:isDark, :enableGlow) =
        context.select<SettingsProvider, ({bool isDark, bool enableGlow})>(
      (s) => (isDark: s.isDarkMode, enableGlow: s.enableGlow),
    );
    final accentClr = widget.customColor ??
        (isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue);
    final glowOn = isDark && widget.showGlow && enableGlow;

    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Rotating dashed status ring
          if (glowOn)
            AnimatedBuilder(
              animation: _ring,
              builder: (context, _) {
                return Transform.rotate(
                  angle: _ring.value * 2 * 3.14159,
                  child: ExcludeSemantics(
                    child: CustomPaint(
                      size: Size.square(widget.size),
                      painter: _DashRingPainter(color: accentClr),
                    ),
                  ),
                );
              },
            ),
          Container(
            width: glowOn ? widget.size * 0.86 : widget.size,
            height: glowOn ? widget.size * 0.86 : widget.size,
            decoration: BoxDecoration(
              color: (isDark ? AppTheme.background : AppTheme.lightBackground)
                  .withValues(alpha: 0.90),
              borderRadius: BorderRadius.circular(widget.size * 0.26),
              border: Border.all(
                color: accentClr.withValues(
                  alpha: glowOn ? 0.85 : (isDark ? 0.45 : 0.30),
                ),
                width: glowOn ? widget.size * 0.035 : 1.0,
              ),
              boxShadow: glowOn
                  ? [
                      BoxShadow(
                        color: accentClr.withValues(alpha: 0.35),
                        blurRadius: widget.size * 0.3,
                        spreadRadius: 1.0,
                      ),
                    ]
                  : null,
            ),
            child: Center(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(
                  glowOn ? widget.size * 0.21 : widget.size * 0.23,
                ),
                child: Image.asset(
                  'assets/app_icon/icon.png',
                  fit: BoxFit.cover,
                  width: glowOn ? widget.size * 0.74 : widget.size * 0.92,
                  height: glowOn ? widget.size * 0.74 : widget.size * 0.92,
                  errorBuilder: (context, error, stackTrace) {
                    return Text(
                      'X',
                      style: TextStyle(
                        fontFamily: AppTheme.fontDisplay,
                        fontSize: widget.size * 0.46,
                        fontWeight: FontWeight.bold,
                        color: accentClr,
                        shadows: glowOn
                            ? [
                                Shadow(
                                  color: accentClr.withValues(alpha: 0.8),
                                  blurRadius: widget.size * 0.15,
                                ),
                              ]
                            : null,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DashRingPainter extends CustomPainter {
  final Color color;
  final Paint _paint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.4;

  _DashRingPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2 - 1.5;
    _paint.color = color.withValues(alpha: 0.45);

    const dashes = 12;
    const gapRatio = 0.45;
    const step = (2 * 3.141592653589793) / dashes;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final path = Path();
    for (var i = 0; i < dashes; i++) {
      final start = i * step;
      const sweep = step * (1 - gapRatio);
      path.addArc(rect, start, sweep);
    }
    canvas.drawPath(path, _paint);
  }

  @override
  bool shouldRepaint(covariant _DashRingPainter old) => old.color != color;
}
