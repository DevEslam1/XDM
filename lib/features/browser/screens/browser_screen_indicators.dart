part of 'browser_screen.dart';

class _LiveDot extends StatefulWidget {
  final Color color;
  const _LiveDot({required this.color});
  @override
  State<_LiveDot> createState() => _LiveDotState();
}

class _LiveDotState extends State<_LiveDot>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        PausableLoopAnimation<_LiveDot> {
  late AnimationController _c;
  bool _allowed = false;
  bool _loopStarted = false;

  @override
  AnimationController get loopController => _c;

  @override
  bool get loopWanted => _allowed;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1200));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final allowed = !DmxMotion.shouldReduceMotion(context) &&
        modernAnimationsAllowed(context, listen: false);
    _allowed = allowed;
    if (!_loopStarted) {
      _loopStarted = true;
      startPausableLoop();
    } else {
      syncPausableLoop();
    }
  }

  @override
  void dispose() {
    if (_loopStarted) stopPausableLoop();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final allowed = !DmxMotion.shouldReduceMotion(context) &&
        modernAnimationsAllowed(context, listen: true);
    if (allowed != _allowed) {
      _allowed = allowed;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) syncPausableLoop();
      });
    }
    if (!allowed) {
      return ExcludeSemantics(
        child: Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: widget.color,
            shape: BoxShape.circle,
          ),
        ),
      );
    }
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, child) => Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: widget.color,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: widget.color.withValues(alpha: 0.3 + _c.value * 0.4),
                  blurRadius: 6,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PulsingIconBadge extends StatefulWidget {
  final IconData icon;
  final Color color;
  final bool isDark;
  const _PulsingIconBadge(
      {required this.icon, required this.color, required this.isDark});
  @override
  State<_PulsingIconBadge> createState() => _PulsingIconBadgeState();
}

class _PulsingIconBadgeState extends State<_PulsingIconBadge>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        PausableLoopAnimation<_PulsingIconBadge> {
  late AnimationController _c;
  bool _allowed = false;
  bool _loopStarted = false;

  @override
  AnimationController get loopController => _c;

  @override
  bool get loopWanted => _allowed;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1600));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final allowed = !DmxMotion.shouldReduceMotion(context) &&
        modernAnimationsAllowed(context, listen: false);
    _allowed = allowed;
    if (!_loopStarted) {
      _loopStarted = true;
      startPausableLoop();
    } else {
      syncPausableLoop();
    }
  }

  @override
  void dispose() {
    if (_loopStarted) stopPausableLoop();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final allowed = !DmxMotion.shouldReduceMotion(context) &&
        modernAnimationsAllowed(context, listen: true);
    if (allowed != _allowed) {
      _allowed = allowed;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) syncPausableLoop();
      });
    }
    if (!allowed) {
      return Container(
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: widget.color.withValues(alpha: 0.12),
          shape: BoxShape.circle,
        ),
        child: Icon(widget.icon, color: widget.color, size: 20),
      );
    }
    final innerBadge = Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: widget.color.withValues(alpha: 0.12),
        shape: BoxShape.circle,
      ),
      child: Icon(widget.icon, color: widget.color, size: 20),
    );
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _c,
        child: innerBadge,
        builder: (context, child) => Stack(
          alignment: Alignment.center,
          children: [
            Transform.scale(
              scale: 1.0 + _c.value * 0.22,
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: widget.color.withValues(alpha: 0.35 * (1 - _c.value)),
                    width: 1.2,
                  ),
                ),
              ),
            ),
            child!,
          ],
        ),
      ),
    );
  }
}

class _CornerBracketBox extends StatelessWidget {
  final Widget child;
  final Color color;
  final bool isDark;
  const _CornerBracketBox(
      {required this.child, required this.color, required this.isDark});
  @override
  Widget build(BuildContext context) {
    final bracket = BorderSide(color: color.withValues(alpha: 0.6), width: 1.5);
    return Stack(
      children: [
        Container(
          width: double.infinity,
          margin: const EdgeInsets.all(6),
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            color: (isDark ? AppTheme.background : AppTheme.lightBackground)
                .withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color:
                    isDark ? AppTheme.glassBorder : AppTheme.lightGlassBorder,
                width: 0.7),
          ),
          child: child,
        ),
        Positioned(
            top: 0,
            left: 0,
            child: _Corner(side: _CornerSide.tl, border: bracket)),
        Positioned(
            top: 0,
            right: 0,
            child: _Corner(side: _CornerSide.tr, border: bracket)),
        Positioned(
            bottom: 0,
            left: 0,
            child: _Corner(side: _CornerSide.bl, border: bracket)),
        Positioned(
            bottom: 0,
            right: 0,
            child: _Corner(side: _CornerSide.br, border: bracket)),
      ],
    );
  }
}

enum _CornerSide { tl, tr, bl, br }

class _Corner extends StatelessWidget {
  final _CornerSide side;
  final BorderSide border;
  const _Corner({required this.side, required this.border});
  @override
  Widget build(BuildContext context) {
    const s = 12.0;
    return CustomPaint(
        size: const Size(s, s),
        painter: _CornerPainter(side: side, border: border));
  }
}

class _CornerPainter extends CustomPainter {
  final _CornerSide side;
  final BorderSide border;
  _CornerPainter({required this.side, required this.border});
  @override
  void paint(Canvas canvas, Size size) {
    final paint = border.toPaint();
    final w = size.width;
    final h = size.height;
    switch (side) {
      case _CornerSide.tl:
        canvas.drawLine(Offset(0, h), const Offset(0, 0), paint);
        canvas.drawLine(const Offset(0, 0), Offset(w, 0), paint);
        break;
      case _CornerSide.tr:
        canvas.drawLine(Offset(w, h), Offset(w, 0), paint);
        canvas.drawLine(Offset(w, 0), const Offset(0, 0), paint);
        break;
      case _CornerSide.bl:
        canvas.drawLine(const Offset(0, 0), Offset(0, h), paint);
        canvas.drawLine(Offset(0, h), Offset(w, h), paint);
        break;
      case _CornerSide.br:
        canvas.drawLine(Offset(w, 0), Offset(w, h), paint);
        canvas.drawLine(Offset(w, h), Offset(0, h), paint);
        break;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _ScanlineProgress extends StatefulWidget {
  final double progress;
  final bool isDark;
  const _ScanlineProgress({required this.progress, required this.isDark});
  @override
  State<_ScanlineProgress> createState() => _ScanlineProgressState();
}

class _ScanlineProgressState extends State<_ScanlineProgress>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        PausableLoopAnimation<_ScanlineProgress> {
  late AnimationController _c;
  @override
  AnimationController get loopController => _c;
  bool _allowed = false;
  bool _loopStarted = false;
  @override
  bool get loopWanted => _allowed;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 900));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final allowed = !DmxMotion.shouldReduceMotion(context) &&
        modernAnimationsAllowed(context, listen: false);
    _allowed = allowed;
    if (!_loopStarted) {
      _loopStarted = true;
      startPausableLoop();
    } else {
      syncPausableLoop();
    }
  }

  @override
  void dispose() {
    if (_loopStarted) stopPausableLoop();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = widget.isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final allowed = !DmxMotion.shouldReduceMotion(context) &&
        modernAnimationsAllowed(context, listen: true);
    if (allowed != _allowed) {
      _allowed = allowed;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) syncPausableLoop();
      });
    }

    final pct = (widget.progress.clamp(0.0, 1.0) * 100).round();
    final progressWidget = !allowed
        ? LinearProgressIndicator(
            value: widget.progress,
            minHeight: 3,
            backgroundColor: Colors.transparent,
            color: accent.withValues(alpha: 0.85),
          )
        : RepaintBoundary(
            child: SizedBox(
              height: 3,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final barWidth = constraints.maxWidth.isFinite
                      ? constraints.maxWidth
                      : MediaQuery.sizeOf(context).width;
                  return AnimatedBuilder(
                    animation: _c,
                    child: LinearProgressIndicator(
                      value: widget.progress,
                      minHeight: 3,
                      backgroundColor: Colors.transparent,
                      color: accent.withValues(alpha: 0.85),
                    ),
                    builder: (context, child) => Stack(
                      children: [
                        child!,
                        Transform.translate(
                          offset: Offset(
                            (widget.progress * barWidth * _c.value) - 30,
                            0,
                          ),
                          child: Container(
                            width: 30,
                            height: 3,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(colors: [
                                Colors.transparent,
                                accent.withValues(alpha: 0.9)
                              ]),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          );

    return Semantics(
      label: 'Page loading $pct%',
      value: '$pct%',
      child: ExcludeSemantics(child: progressWidget),
    );
  }
}

/// Test-only entry point exposing [_ScanlineProgress] for motion-gate tests.
@visibleForTesting
Widget buildTestScanlineProgress({
  required double progress,
  required bool isDark,
}) =>
    _ScanlineProgress(progress: progress, isDark: isDark);
