import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/services/performance_monitor.dart';
import '../../features/settings/provider/settings_provider.dart';

/// Canonical motion language for DMX — single source of truth for durations,
/// curves, choreography, and reduce-motion gating.
abstract final class DmxMotion {
  // === DURATIONS ===
  /// Micro-feedback: press states, icon swaps, instant highlights.
  static const Duration instant = Duration(milliseconds: 90);

  /// Fast state transitions: chip selection, tab switches, hover/focus.
  static const Duration fast = Duration(milliseconds: 140);

  /// Standard UI transitions: cards, panels, dialogs, sheet content.
  static const Duration base = Duration(milliseconds: 220);

  /// Deliberate transitions: sheets, route transitions, large reveals.
  static const Duration slow = Duration(milliseconds: 340);

  /// Hero/entrance choreography and ring/sweep transitions.
  static const Duration reveal = Duration(milliseconds: 480);

  /// Stagger interval between sequential list/card reveals (capped at [staggerMaxSteps]).
  static const Duration staggerInterval = Duration(milliseconds: 60);
  static const int staggerMaxSteps = 6;

  /// Computes a capped stagger delay for item [index].
  static Duration staggerDelay(int index) {
    final step = index.clamp(0, staggerMaxSteps);
    return staggerInterval * step;
  }

  // === CURVES ===
  /// Material 3 emphasized-standard easing for symmetric state changes.
  static const Curve standard = Cubic(0.2, 0.0, 0.0, 1.0);

  /// Decelerate easing for entrances, progress rings, and value updates.
  static const Curve decelerate = Cubic(0.0, 0.0, 0.0, 1.0);

  /// Damped spring curve for tactile UI transitions (never elasticOut on functional UI).
  static const Curve spring = Curves.easeOutCubic;

  /// Returns `true` when motion should be reduced or disabled, combining OS
  /// accessibility settings, DMX's `reduceVisuals` preference, and runtime
  /// [PerformanceMonitor.shouldReduceMotion].
  static bool shouldReduceMotion(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return true;
    if (PerformanceMonitor.shouldReduceMotion) return true;
    try {
      return context.read<SettingsProvider>().reduceVisuals;
    } catch (_) {
      try {
        return SettingsProvider.instance.reduceVisuals;
      } catch (_) {
        return false;
      }
    }
  }

  /// Returns [Duration.zero] when reduce-motion is active, otherwise [duration].
  static Duration effectiveDuration(BuildContext context, Duration duration) {
    return shouldReduceMotion(context) ? Duration.zero : duration;
  }
}
