# XDM / DMX Clean Architecture & Layer Rules

## 1. Architectural Layers & Boundaries

```text
[Presentation Layer] (Widgets, Screens, Dialogs — package:material_ui)
         │
         ▼
[Provider / State Layer] (DownloadProvider, DownloadOrchestrator, SettingsProvider)
         │
         ▼
[Domain Layer] (Entities, State Machine, CurlParser, BatchPatternExpander, DuplicateDetector, Ports)
         │
         ▼
[Data / Infrastructure Layer] (Drift DB, libtorrent_dart FFI, Dio, Platform Channels)
```

### Layer Constraints (Non-Negotiable)
1. **Domain Layer**: Pure Dart. Zero imports from `material_ui`, `flutter_inappwebview`, or platform UI packages.
2. **Provider Layer**: Orchestrates domain logic and exposes reactive state via `ChangeNotifier`. Never leaks raw database handles to presentation widgets.
3. **Presentation Layer**: Uses `package:material_ui/material_ui.dart` for rendering and dispatches all mutations through Providers or dedicated coordinators.
4. **Data Layer**: Implements domain ports and handles Drift SQLite, `SharedPreferences`, `libtorrent_dart` FFI, and native platform channels.

## 2. Automation & Power Subsystems
- **`PowerAutomationCoordinator`** (`lib/core/services/power_automation_coordinator.dart`):
  - Bound to `DownloadProvider` lifecycle (`start()` on load, `dispose()` on teardown).
  - Runs the 1-minute `SpeedProfileScheduler` tick (applying active bandwidth caps to `BandwidthGovernor` and `TorrentService`) and the 15-minute `RssFeedService` feed poller (regex/size matching + seen-GUID deduplication).
- **`TorrentStreamManager` & `TorrentStreamingServer`** (`lib/core/services/torrent/`):
  - Loopback-only (`127.0.0.1`) token-authenticated HTTP Range streaming server enabling sequential playback of active BitTorrent media files via piece deadline scheduling.
- **`RemoteApiService`** (`lib/core/services/remote_api_service.dart`):
  - Embedded Web UI dashboard and REST API (`GET/POST /api/tasks`, pause/resume/delete) gated behind a 256-bit Bearer token, defaulting to loopback-only with optional opt-in Wi-Fi/LAN binding.
- **`BackupRestoreService`** (`lib/core/services/backup_restore_service.dart`):
  - Exports and restores full app configuration, domain rules, speed profiles, RSS rules, site settings, and tasks with optional PBKDF2-HMAC-SHA256 + AES-256-GCM encryption.

## 3. Platform Subsystems
- **Android Native Integration (`android/app/src/main/kotlin/com/xdm/downloadmanager/`)**:
  - `MainActivity.kt`: Exposes platform channels for SAF, `MediaScanner`, `NewPipeExtractor` (`YoutubeExtractor.kt`), thermal/battery temperature telemetry (`com.dmx.app/thermal`), and OEM Auto-Start settings (`com.dmx.app/power`).
  - `DmxQuickSettingsTile.kt`: Quick Settings `TileService` showing live active count/speed with 1-tap Pause All / Resume All / Paste & Download.
  - `QuickShareActivity.kt`: Translucent Share Sheet dialog overlay (`ACTION_SEND`) routing to `dmx://quick_add` or `dmx://add`.
  - `res/xml/shortcuts.xml`: Static launcher shortcuts for Paste & Download, Pause All, Resume All, and Settings.
  - `widget/`: Stateless `DMXRemoteViewsFactory` reading aggregated dashboard JSON from `WidgetDataRepository` (single source of truth in `WidgetDashboard.fromTasks`).
- **Browser Feature**:
  - Embedded Chromium WebView (`flutter_inappwebview`) with fast-path ad-blocking, anti-fingerprinting (`FingerprintManager`), media sniffer, UserScripts, and background tab suspension (`InactivityWatchdog`).
