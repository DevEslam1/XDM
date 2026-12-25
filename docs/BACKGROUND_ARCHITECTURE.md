# XDM / DMX Background & Android Power Architecture

This document defines the operational boundaries between Android Foreground Services (FGS), WorkManager, live automation coordinators, and thermal/battery protection in XDM.

```text
┌────────────────────────────────────────────────────────────┐
│             XDM Background Execution Model                 │
└────────────────────────────────────────────────────────────┘
          │
          ├─► [Active Transfers In-Flight]
          │   └─► Foreground Service (dataSync)
          │       ├─ Max execution window: 5h 55m (Android 15+ timeout guard)
          │       ├─ Periodic state flush to .dmxpart & CRC32 journal fsync
          │       └─ Graceful checkpoint & transition to WorkManager on timeout
          │
          ├─► [In-App Live Automation (PowerAutomationCoordinator)]
          │   ├─ 1-minute SpeedProfileScheduler tick (BandwidthGovernor + TorrentService)
          │   └─ 15-minute RssFeedService poller (regex/size match + GUID dedup)
          │
          ├─► [Android Power & Thermal Guard (AndroidSystemBridge)]
          │   ├─ Live BatteryManager.EXTRA_TEMPERATURE telemetry
          │   ├─ ThermalGuardPolicy (throttle at >= maxTemp, pause at >= maxTemp + 3°C)
          │   ├─ Low-battery cutoff & Charge-only mode
          │   ├─ Instant MediaScanner indexing on download completion
          │   └─ OEM Auto-Start launcher (ColorOS/Realme, MIUI/HyperOS, Samsung, Huawei, Vivo)
          │
          └─► [Idle / Scheduled / Retries / App Suspended]
              └─► WorkManager (BackgroundScheduler)
                  ├─ Scheduled alarms & quiet hours
                  ├─ Widget updates (WidgetUpdateWorker)
                  └─ Auto-resume after network reconnection
```

## 1. Foreground Service (`dataSync`) Boundary
- **Purpose**: Low-latency, high-throughput streaming for active HTTP, HLS/DASH, and BitTorrent transfers.
- **Android 15+ Timeout Policy**:
  - `dataSync` FGS is capped at a cumulative 6-hour window on Android 15+.
  - At the 5h 55m safety mark, XDM checkpoints active engines, fsyncs journals, saves `.dmxpart` state, transitions tasks to `PauseReason.scheduled`, and schedules a WorkManager handoff.

## 2. Live Automation (`PowerAutomationCoordinator`)
- Started automatically by `DownloadProvider` when tasks finish loading and torn down cleanly in `dispose()`.
- Applies `SpeedProfileScheduler` rules every minute (and immediately on profile edits) to both HTTP (`BandwidthGovernor`) and BitTorrent (`TorrentService`) limits.
- Polls enabled `RssFeedService` feeds every 15 minutes and enqueues newly matched unseen GUIDs directly into `DownloadProvider`.

## 3. Android System & Thermal Guard (`AndroidSystemBridge`)
- Reads live battery temperature via `com.dmx.app/thermal` (`getBatteryTemperatureC`).
- Evaluates `ThermalGuardPolicy` to throttle or pause transfers when device temperature exceeds the user threshold (default `41°C`), battery drops below cutoff (default `15%`), or charge-only mode is active.
- Provides 1-tap access to manufacturer Auto-Start / Background Activity screens (`openOemAutoStartSettings`) and triggers `MediaScannerConnection` on completed media files.
- Surfaces live status and controls outside the app via `DmxQuickSettingsTile` (Quick Settings), `QuickShareActivity` (translucent Share overlay), `shortcuts.xml` (App Shortcuts), and home screen widgets.
