# DMX Motion Language (`DmxMotion`)

One cohesive motion language across DMX, defined in `lib/shared/design/dmx_motion.dart` (re-exported by `lib/shared/design/dmx_tokens.dart`).

## 1. Duration Scale

| Token | Duration | Usage |
| :--- | :--- | :--- |
| `DmxMotion.instant` | `90ms` | Press states, icon swaps, micro-highlights |
| `DmxMotion.fast` | `140ms` | Chip selection, tab switches, dock icon crossfade (`120ms`), speed digit crossfade |
| `DmxMotion.base` | `220ms` | Cards, panels, dialogs, sheet content transitions |
| `DmxMotion.slow` | `340ms` | Bottom sheets, route transitions, large layout reveals |
| `DmxMotion.reveal` | `480ms` | Hero entrances, progress ring tween (`400ms`), completion sweep (`600ms`) |

## 2. Easing Curves

| Token | Curve | Usage |
| :--- | :--- | :--- |
| `DmxMotion.standard` | `Cubic(0.2, 0.0, 0.0, 1.0)` | Symmetric state changes, toggles, layout shifts |
| `DmxMotion.decelerate` | `Cubic(0.0, 0.0, 0.0, 1.0)` | Entrances, progress rings, value updates, completion sweep |
| `DmxMotion.spring` | `Curves.easeOutCubic` (damped) | Tactile UI motion |

> **Rule:** Never use `Curves.elasticOut` on functional UI. `Curves.elasticOut` is reserved exclusively for the one-shot status icon pop inside `ThemedSnackbar`.

## 3. Stagger & Choreography

- **Stagger interval:** `DmxMotion.staggerInterval` (`60ms`)
- **Cap:** `DmxMotion.staggerMaxSteps` (`6` steps — max `360ms` delay) via `DmxMotion.staggerDelay(index)`
- **Single Pulse Authority:** Looping animations MUST use `PausableLoopAnimation` or the ref-counted `StatusChipPulseDriver`. Nothing loops when offscreen, backgrounded, screen-off, in battery-saver mode, or under reduce-motion. `AmbientProgress` is permanently removed.

## 4. Signature Moments

1. **Details Hero Ring (`DetailsHeroCard`):** 400ms `DmxMotion.decelerate` progress tween; speed readout crossfades digits with `FontFeature.tabularFigures()` to prevent layout jitter. Instant update under reduce-motion.
2. **Torrent Piece-Map Strip (`TorrentPieceMapStrip`):** 64–256 cell `CustomPainter` driven by a `ValueListenable`, wrapped in `RepaintBoundary` + `ExcludeSemantics`.
3. **Download Complete Sweep (`DownloadCompletionSweep`):** One-shot 600ms green sweep across the card progress rail + `HapticHelper.mediumImpact` on transition to `DownloadStatus.completed`. Instant color update under reduce-motion.
4. **Dock / Rail Indicator (`MainNavigationContainer`):** `AnimatedPositioned` indicator paired with a 120ms icon crossfade (`AnimatedSwitcher`).

## 5. Reduce-Motion Parity

Always gate animations through `DmxMotion.shouldReduceMotion(context)` or `DmxMotion.effectiveDuration(context, duration)`. It combines:
1. `MediaQuery.disableAnimationsOf(context)` (OS accessibility setting)
2. `SettingsProvider.reduceVisuals` (user preference)
3. `PerformanceMonitor.shouldReduceMotion` (thermal / frame-budget protection)

When active, all transitions snap cleanly (`Duration.zero`) and looping animations stop immediately.

## 6. Haptics Map (`HapticHelper`)

All haptics honor `SettingsProvider.vibration` and mobile platform guards:

| Method | Platform Feedback | Usage |
| :--- | :--- | :--- |
| `HapticHelper.selectionClick` | `HapticFeedback.selectionClick` | Tabs, filter chips, segmented controls |
| `HapticHelper.lightImpact` / `triggerHaptic` | `HapticFeedback.lightImpact` | Toggles, checkboxes, standard buttons |
| `HapticHelper.mediumImpact` | `HapticFeedback.mediumImpact` | Primary commits (add download, purchase, download complete) |
| `HapticHelper.heavyImpact` | `HapticFeedback.heavyImpact` | Destructive confirmations only (clear history, delete with files) |
