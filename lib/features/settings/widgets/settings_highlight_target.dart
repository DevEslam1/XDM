import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';
import '../../../shared/design/dmx_tokens.dart';

/// Inherited scope propagating the currently highlighted settings tile ID
/// down to all settings pages so search taps can deep-scroll and flash a
/// 1.2-second focus ring on the exact target tile.
class SettingsHighlightScope extends InheritedWidget {
  final ValueListenable<String?> highlightedIdListenable;

  const SettingsHighlightScope({
    super.key,
    required this.highlightedIdListenable,
    required super.child,
  });

  static ValueListenable<String?>? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<SettingsHighlightScope>()
        ?.highlightedIdListenable;
  }

  @override
  bool updateShouldNotify(SettingsHighlightScope oldWidget) {
    return oldWidget.highlightedIdListenable != highlightedIdListenable;
  }
}

/// Wraps a settings tile so that when [SettingsHighlightScope] selects
/// [settingId], the tile deep-scrolls into view via [Scrollable.ensureVisible]
/// and displays a 1.2-second focus-ring highlight (static under reduce-motion).
class SettingsHighlightTarget extends StatefulWidget {
  final String settingId;
  final Widget child;

  const SettingsHighlightTarget({
    super.key,
    required this.settingId,
    required this.child,
  });

  @override
  State<SettingsHighlightTarget> createState() =>
      _SettingsHighlightTargetState();
}

class _SettingsHighlightTargetState extends State<SettingsHighlightTarget>
    with SingleTickerProviderStateMixin {
  ValueListenable<String?>? _listenable;
  late final AnimationController _pulseController;
  bool _isHighlighted = false;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = SettingsHighlightScope.maybeOf(context);
    if (next != _listenable) {
      _listenable?.removeListener(_onHighlightChanged);
      _listenable = next;
      _listenable?.addListener(_onHighlightChanged);
      _onHighlightChanged();
    }
  }

  void _onHighlightChanged() {
    if (!mounted) return;
    final active = _listenable?.value == widget.settingId;
    if (active == _isHighlighted) return;
    setState(() => _isHighlighted = active);
    if (active) {
      final reduceMotion = DmxMotion.shouldReduceMotion(context);
      if (reduceMotion) {
        _pulseController.stop();
        _pulseController.value = 1.0;
      } else {
        _pulseController.forward(from: 0.0);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Scrollable.ensureVisible(
          context,
          duration: DmxMotion.effectiveDuration(context, DmxMotion.slow),
          curve: DmxMotion.standard,
          alignment: 0.25,
        );
      });
    } else {
      _pulseController.stop();
      _pulseController.reset();
    }
  }

  @override
  void dispose() {
    _listenable?.removeListener(_onHighlightChanged);
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_isHighlighted) return widget.child;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ringColor = AppTheme.focusRingColor(isDark);
    final reduceMotion = DmxMotion.shouldReduceMotion(context);

    if (reduceMotion) {
      return Material(
        key: ValueKey('settings_highlight_${widget.settingId}'),
        color: AppTheme.focusFill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
          side: BorderSide(
            color: ringColor,
            width: DmxTokens.borderThick,
          ),
        ),
        child: widget.child,
      );
    }

    return AnimatedBuilder(
      animation: _pulseController,
      builder: (context, child) {
        final t = _pulseController.value;
        // Fade gently from full highlight ring over 1.2s.
        final opacity = (1.0 - (t * 0.45)).clamp(0.4, 1.0);
        return Material(
          key: ValueKey('settings_highlight_${widget.settingId}'),
          color: ringColor.withValues(alpha: 0.12 * opacity),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DmxTokens.radiusMd),
            side: BorderSide(
              color: ringColor.withValues(alpha: opacity),
              width: DmxTokens.borderThick,
            ),
          ),
          child: child,
        );
      },
      child: widget.child,
    );
  }
}
