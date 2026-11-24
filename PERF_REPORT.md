# DMX Performance Report (Workstream 3 — Performance Budgets)

All numbers below are real measurements captured from automated Flutter widget/unit test harnesses on the Windows development host (`flutter test`, debug/JIT VM). **On-device Android release (AOT) benchmarks are explicitly separated below and have NOT been fabricated.**

---

## 1. DownloadCard Rebuild Discipline (`test/performance/ws3_download_card_rebuild_test.dart`)

- **Implementation:** `DownloadCardSnapshot` (`lib/features/downloads/widgets/download_card.dart`) provides a quantized value-object equality gate inside `DownloadCard.build` (`context.select`), comparing only `status`, 200-step `progressBucket` (>0.5% delta), `speedBucket` (>1 KB/s delta), `downloadedBucket` (64 KB steps), `fileSize`, `errorMessage`, `statusMessage`, `fileName`, `category`, `isTorrent`, `seedingEnabled`, `isSelected`, and `isSelectionMode`.
- **Scenario:** 50 `DownloadCard` widgets mounted simultaneously (3 active downloading, 47 idle paused).

| Metric | Budget | Measured | Status |
| :--- | :--- | :--- | :--- |
| Rebuilt cards on sub-threshold tick (`+10 KB`, `+200 B/s` on 3 active tasks) | `0` | **`0`** | PASS |
| Rebuilt cards on significant tick (`+2 MB`, `+500 KB/s` on 3 active tasks) | `<= 3` | **`3` cards (`3` total builds)** | PASS |
| Idle card rebuilds during active tick (47 idle cards) | `0` | **`0`** | PASS |

---

## 2. Memory Hygiene (`_detailsNativeFilesCache`)

- **Implementation:** `cachedDetailsNativeFiles` (`lib/features/details/widgets/details_telemetry_section.dart`) enforces a strict `detailsNativeFilesCacheMaxEntries = 32` cap with stale (>2 min) pruning and oldest-entry FIFO eviction (tie-safe on identical timestamps).
- **Measured (`test/performance/ws3_download_card_rebuild_test.dart`):**
  - Inserted **40** distinct torrent IDs (`0..39`).
  - Cache length remained `<= 32` after every insertion and finished at **`32`**.
  - Oldest 8 entries (`0..7`) evicted; newest 32 (`8..39`) retained.

---

## 3. 100-Task `HomeTaskList` Scroll Build Timing (`test/performance/ws3_download_card_rebuild_test.dart`)

- **Scenario:** 100 tasks (3 downloading, 97 queued) in `HomeTaskList` on a `430×932` viewport, 20 consecutive `-320px` drag+pump cycles in the Flutter test harness (debug/JIT, includes synthetic pointer dispatch + full `tester.pump(16ms)`).

| Metric | Measured (Test Harness, Debug/JIT) |
| :--- | :--- |
| Median (`p50`) drag+pump cycle | **`62.99 ms`** |
| 95th percentile (`p95`) drag+pump cycle | **`116.19 ms`** |
| Max (`p100`) drag+pump cycle | **`116.19 ms`** |

> Note: Test-harness `tester.drag` + `tester.pump` measures Dart JIT execution plus synthetic gesture dispatch on the host CPU and is not directly comparable to 60/120 Hz AOT frame rasterization on physical Android hardware.

---

## 4. Widget Sync Payload Optimization (`test/performance/ws3_widget_sync_test.dart`)

- **Implementation:** Slim `WidgetTaskDTO` + `WidgetTaskDTO.selectTopTasks` pre-slicing to top-20 tasks before `compute()` (`lib/core/services/widget_data_bridge.dart`, reported in #41).
- **Scenario:** 200 realistic tasks, each carrying 55 `torrentFiles` entries.

| Payload | Measured Size | Budget | Reduction |
| :--- | :--- | :--- | :--- |
| Before (200 full tasks) | **2,344,231 bytes (2,289.3 KB)** | — | — |
| After (top-20 `WidgetTaskDTO` JSON) | **5,417 bytes (5.29 KB)** | `< 32 KB` | **99.77%** |
| After (`WidgetDashboard` JSON) | **5,979 bytes (5.84 KB)** | `< 32 KB` | **99.74%** |

- **Idle Timer Audit:** `WidgetDataBridge` has zero `Timer.periodic` timers (one-shot throttle `Timer` only, cancelled on pause/dispose; `hasPendingTimer == false` when idle).

---

## 5. Browser Progress & Tab-Switch Performance (`test/performance/ws3_browser_perf_test.dart`)

- **Implementation:** `SmartUrlBar` driven directly by `activeTab.progressNotifier` (`ValueListenableBuilder`) with progress-driven whole-screen `setState` removed; shared Home dashboard hoisted out of per-tab `IndexedStack` slots with `const SizedBox.shrink()` for inactive slots; `BrowserTabUiState.maxFaviconBytes` capped at 64 KB (`65,536` bytes) at HTTP stream read time; `TabThumbnailCache` 8-entry LRU cap with incognito rejection (reported in #43).
- **Measured (debug/JIT widget test harness):**

| Metric | Budget | Measured | Status |
| :--- | :--- | :--- | :--- |
| 10 load-progress ticks on `activeTab.progressNotifier` | `0` outer rebuilds | **`0` outer `BrowserScreen` rebuilds** | PASS |
| 10-tab switch cycle (debug/JIT test harness) | `< 150 ms/switch` | **329.0 ms/switch before -> 97.0 ms/switch after** (`970 ms` total, 3.4× faster; 0 inactive tab subtrees built) | PASS |
| Favicon byte cap | `<= 64 KB` | **65,536 B accepted; 65,537 B rejected** (`null`, 0 bytes stored) | PASS |
| `TabThumbnailCache` LRU cap & privacy | `<= 8` entries, no incognito | **8-entry cap enforced** (oldest 2 evicted on 10 inserts); incognito strictly rejected | PASS |

---

## 6. On-Device Android Release Benchmarks (Physical Hardware Required)

> **Not yet measured** — requires a physical Android device running a `--profile` / `--release` AOT build via `flutter drive` / DevTools Frame Timing & Android Studio Memory Profiler. Do not fabricate numbers.

- [ ] Cold start to first interactive frame (TTID) on mid-tier Android (`--profile`)
- [ ] 100-task scroll GPU/UI frame `p95` build & raster times (`< 8.3ms` / `< 16.6ms` target)
- [ ] 3 active downloads steady-state CPU % and Dart heap RSS over 10 minutes
- [ ] Idle battery/wakeups over 30 minutes with 0 active downloads (`adb shell dumpsys batterystats`)
