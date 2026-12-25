<p align="center">
  <a href="https://deveslam1.github.io/XDM/">
    <img src="assets/app_icon/icon.png" width="120" height="120" alt="XDM Logo" style="border-radius: 28px; box-shadow: 0 10px 30px rgba(59, 130, 246, 0.3);" />
  </a>
</p>

<h1 align="center">⚡ XDM — Extreme Download Manager</h1>

<p align="center">
  <strong>A high-velocity, multi-threaded Flutter download engine, native libtorrent 2.0 BitTorrent client, media-sniffing web browser, and Android power workstation.</strong>
</p>

<p align="center">
  <a href="https://github.com/DevEslam1/XDM/actions/workflows/ci.yml"><img src="https://github.com/DevEslam1/XDM/actions/workflows/ci.yml/badge.svg" alt="CI Production Gate" /></a>
  <a href="https://deveslam1.github.io/XDM/"><img src="https://img.shields.io/badge/Website-Live_Landing_Page-00C4CC?style=for-the-badge&logo=googlechrome&logoColor=white" alt="Live Website" /></a>
  <a href="https://github.com/DevEslam1/XDM/releases/latest"><img src="https://img.shields.io/badge/Android_Release-v3.0.12_Stable-3DDC84?style=for-the-badge&logo=android&logoColor=white" alt="Android Release" /></a>
  <a href="https://github.com/DevEslam1/XDM/blob/main/LICENSE"><img src="https://img.shields.io/badge/License-MIT-3B82F6?style=for-the-badge&logo=opensourceinitiative&logoColor=white" alt="MIT License" /></a>
  <a href="https://flutter.dev"><img src="https://img.shields.io/badge/Flutter-3.x_Dart_3.0+-02569B?style=for-the-badge&logo=flutter&logoColor=white" alt="Flutter" /></a>
</p>

<p align="center">
  <a href="#-quick-download">Download APK</a> •
  <a href="#-key-features">Key Features</a> •
  <a href="#-android-native-integration">Android Power Suite</a> •
  <a href="#-architecture--project-structure">Architecture</a> •
  <a href="#-tech-stack">Tech Stack</a> •
  <a href="#-getting-started">Getting Started</a> •
  <a href="#-technical-documentation">Docs</a>
</p>

## ⚡ Overview

**XDM (Extreme Download Manager)** is an open-source, offline-first download workstation built with **Flutter, Dart, and native C++ (`libtorrent 2.0.11`)**. It combines a **16-segment isolate download engine**, a full **BitTorrent client with live video streaming and RSS regex auto-downloading**, a **smart web browser** with AdBlock and HLS/DASH media sniffing, **on-device YouTube 4K extraction & FFmpeg muxing**, **scheduled speed profiles**, an **embedded Remote Web UI**, and deep **Android system integration**.

> [!TIP]
> 📱 **Current Release Status:** **XDM v3.0.12** is available now as signed, compressed Split APKs for **Android (8.0+)** (`arm64-v8a`, `armeabi-v7a`, `x86_64`). Desktop (Windows, macOS, Linux) and iOS targets share the core codebase and remain in active development.

## 📥 Quick Download

| Platform | Channel | Build Status | Link |
| :--- | :--- | :--- | :--- |
| **Android** | Stable (Split APKs) | <img src="https://img.shields.io/badge/Available-3DDC84?style=flat-square&logo=android&logoColor=white" /> | [**Download v3.0.12 APK**](https://github.com/DevEslam1/XDM/releases/latest) |
| **Android** | Companion Extension | <img src="https://img.shields.io/badge/Ready-FF7139?style=flat-square&logo=firefox&logoColor=white" /> | [**Firefox Android Addon**](xdm-firefox/) |
| **Windows / macOS / Linux** | Desktop | <img src="https://img.shields.io/badge/In_Development-0078D4?style=flat-square" /> | *Flutter Desktop (Shared Core)* |
| **iOS** | TestFlight / Sideload | <img src="https://img.shields.io/badge/In_Preparation-000000?style=flat-square&logo=apple&logoColor=white" /> | *See [iOS Platform Spec](docs/IOS_PLATFORM.md)* |

## ✨ Key Features

### 🚀 1. Multi-Threaded HTTP/HTTPS Power Engine
* **Threaded Isolate Pool (`DownloadIsolatePool` & `HttpTransferJob`)**: Segmented chunk downloads, connection pooling, and positional file writes run off the UI thread with zero frame drops.
* **Up to 16 Adaptive Segments**: Splits large files into parallel byte ranges with automatic single-stream fallback when servers do not support `Accept-Ranges`.
* **CRC32 Append-Only Journal Recovery**: Crash-proof `.journal` transaction logs verify completed chunk boundaries on restart without re-downloading finished bytes.
* **Per-Domain Rules & Auto-Unarchive (`DomainRuleStore` + `PostDownloadProcessor`)**: Configure custom save folders, thread counts, speed caps, categories, custom HTTP headers, and automatic archive extraction (`.zip`, `.tar`, `.gz`, `.bz2`, `.xz`) per domain or wildcard (`*.github.com`).
* **cURL Import & Batch Pattern Expansion**: Paste raw `curl` commands (auto-extracting URL, headers, cookies, user-agent, and auth) or numbered batch URL patterns like `https://example.com/ep[01-24].mp4`.
* **Smart Duplicate Detection & Mirror Failover**: Detects duplicate URLs/filenames before enqueueing and benchmarks mirror URLs for automatic failover.
* **Native HLS & DASH Downloader**: Downloads `.m3u8` and `.mpd` playlists natively and merges video/audio streams losslessly with `ffmpeg_kit_flutter_new_min`.

### 🧲 2. Native BitTorrent Client (`libtorrent_dart` / libtorrent 2.0.11)
* **Full BitTorrent v1/v2, Magnet & DHT**: Native fast-resume blobs, DHT, PEX, UPnP, NAT-PMP, Local Peer Discovery (LPD), IPv6, proxy support (SOCKS5/HTTP), and stream encryption.
* **Stream While Downloading (`TorrentStreamingServer` & `TorrentStreamManager`)**: One-tap **Play / Stream** button on torrent video/audio files starts a token-protected localhost HTTP Range server with sequential download mode and lookahead piece deadlines for VLC / MX Player.
* **RSS Regex Auto-Downloader (`RssFeedService`)**: Polls RSS 2.0 & Atom feeds every 15 minutes with Include/Exclude regex filters, min/max size constraints, persistent seen-GUID deduplication, custom save folders, and a live **Test Feed** preview in Settings.
* **Per-Torrent Speed Limits & Auto-Move on Complete**: Cap download/upload KB/s for individual torrents from the task menu and automatically relocate finished torrents to a designated folder.
* **Selective File Priorities & In-App `.torrent` Creator**: Choose files to download with disk-verified progress, or create custom `.torrent` files with configurable piece sizes and tracker tiers.

### ⚙️ 3. Automation, Remote Control & Encrypted Backup
* **Smart Speed Profiles (`SpeedProfileScheduler`)**: Schedule day/night/weekday download & upload caps (including midnight-wrapping `0 = Unlimited` windows) applied live every minute via `PowerAutomationCoordinator`.
* **Embedded Remote Web UI (`RemoteApiService`)**: Built-in browser dashboard & REST API (`GET/POST /api/tasks`, pause/resume/delete) protected by a random 256-bit Bearer token. Disabled by default; toggle localhost-only or Wi-Fi/LAN access in `Settings → Network → Remote Web UI`.
* **Encrypted Full Backup & Restore (`BackupRestoreService`)**: Export and restore settings, domain rules, speed profiles, RSS rules, site settings, and tasks with optional **PBKDF2-HMAC-SHA256 + AES-256-GCM** passphrase encryption.

### 🌐 4. Built-in Smart Browser, Media Sniffer & YouTube Extraction
* **Real-Time Media Sniffer**: Detects MP4, WebM, audio streams, HLS (`.m3u8`), and DASH (`.mpd`) manifests automatically.
* **On-Device YouTube Extraction (`YoutubeExtractor.kt`)**: Extracts streams directly on Android using **NewPipeExtractor**, muxing high-resolution video and audio tracks locally via FFmpeg with automatic expired-URL refresh.
* **Ad-Blocker, Anti-Fingerprinting & Reader Mode**: Fast-path host blocking with filter updates, WebView anti-fingerprinting, Force Dark Mode, Tab Groups, Incognito sessions, and per-domain UserScripts / custom CSS.

### 🎨 5. "Signal Deck" Cockpit UI
* **5 Themes**: Cyber Blue, AMOLED Pure Black, Emerald Matrix, Aurora Violet, and Light Deck.
* **Live Telemetry**: Real-time speed sparklines, torrent piece maps, per-file progress bars, and home screen widgets.
* **Multilingual & RTL**: English, العربية, Deutsch, Español, and Français.

## 📱 Android-Native Integration

- **Translucent Quick Share Overlay (`QuickShareActivity`)**: Share any link from Chrome, YouTube, or Telegram to **XDM Quick Download** to queue immediately without leaving your current app.
- **Quick Settings Tile (`DmxQuickSettingsTile`)**: Live active download count and speed right in the Android notification shade with 1-tap **Pause All / Resume All / Paste & Download**.
- **Launcher App Shortcuts (`shortcuts.xml`)**: Long-press the XDM icon for *Paste & Download*, *Pause All*, *Resume All*, and *Settings*.
- **Android Power & Thermal Guard (`Settings → Advanced`)**: Live battery temperature monitoring (`BatteryManager.EXTRA_TEMPERATURE`), automatic thermal throttling, low-battery pause cutoff, charge-only mode, instant Gallery **`MediaScanner`** indexing on completion, and an **OEM Auto-Start** launcher for Realme/ColorOS, Xiaomi/HyperOS, Samsung, Huawei/Honor, and Vivo.
- **Home Screen Widgets & SAF/MediaStore**: Multi-size live dashboard widgets, Scoped Storage / SAF directory support, and Android 15+ Foreground Service (`dataSync`) checkpointing.

## 🏛️ Architecture & Project Structure

```text
XDM/
├── lib/
│   ├── core/
│   │   ├── app_theme.dart                      # Signal Deck design tokens & themes
│   │   ├── domain/                             # Pure-Dart parsers (cURL, Batch Pattern, state machine)
│   │   ├── interfaces/                         # Engine & native torrent ports
│   │   └── services/
│   │       ├── engine/                         # HttpTransferJob, HlsDashDownloader, SSRFGuard
│   │       ├── torrent/                        # LibtorrentNativeImpl, TorrentStreamingServer, TorrentStreamManager
│   │       ├── rss/                            # RssFeedService (RSS 2.0 / Atom + regex + GUID dedup)
│   │       ├── power_automation_coordinator.dart # Live Speed Profiles & RSS background coordinator
│   │       ├── android_system_bridge.dart      # Battery temp, ThermalGuardPolicy, OEM Auto-Start, MediaScanner
│   │       ├── domain_rule_store.dart          # Per-domain rules & auto-unarchive config
│   │       ├── post_download_processor.dart    # Zip/Tar/Gzip/Bzip2/XZ auto-extractor
│   │       ├── speed_profile_scheduler.dart    # Scheduled bandwidth profiles
│   │       ├── backup_restore_service.dart     # PBKDF2 + AES-256-GCM backup/restore
│   │       └── remote_api_service.dart         # Embedded Web UI & Bearer-authenticated REST API
│   ├── features/
│   │   ├── add_download/                       # Add dialog (cURL, Batch, Duplicate check, YouTube)
│   │   ├── browser/                            # Multi-tab WebView, AdBlock, sniffer, UserScripts
│   │   ├── details/                            # Chunk inspector, piece map, speed graphs
│   │   ├── downloads/                          # DownloadProvider, DownloadOrchestrator, cards
│   │   ├── settings/                           # Modular settings + Power/RSS/Domain/Remote/Android screens
│   │   └── torrent_create/                     # In-app .torrent creator
│   └── shared/                                 # Reusable DMX design system & widgets
├── android/app/src/main/kotlin/com/xdm/downloadmanager/
│   ├── MainActivity.kt                         # Platform channels (SAF, MediaScanner, Thermal, OEM Auto-Start)
│   ├── DmxQuickSettingsTile.kt                 # Android Quick Settings TileService
│   ├── QuickShareActivity.kt                   # Translucent Share Sheet Quick Download overlay
│   ├── YoutubeExtractor.kt                     # On-device NewPipeExtractor bridge
│   └── widget/                                 # Android Home Screen Widgets
├── landing/                                    # Landing website
├── xdm-firefox/                                # Companion Firefox Android extension
└── docs/                                       # Technical architecture & protocol docs
```

## 🛠️ Tech Stack

| Component | Library / Framework | Description |
| :--- | :--- | :--- |
| **Framework** | Flutter 3.x / Dart 3.0+ | Cross-platform UI (`material_ui`, `cupertino_ui`) |
| **State & DI** | `provider` + `get_it` | Reactive state management & service locator |
| **Database & Storage** | `drift` (SQLite) + `shared_preferences` + `hive` | Relational task store & fast preference storage |
| **Networking** | `dio` | Multi-stream HTTP/HTTPS client with proxy & header control |
| **Download Engine** | Dart Isolates + `HttpTransferJob` | Multi-threaded range downloads & CRC32 journal |
| **BitTorrent** | `libtorrent_dart` (`^1.2.1`) | Native libtorrent 2.0.11 bindings via Dart Native Assets |
| **Web Browser** | `flutter_inappwebview` | Chromium WebView with AdBlock, sniffer & UserScripts |
| **Media Processing** | `ffmpeg_kit_flutter_new_min` + NewPipeExtractor | On-device stream extraction & lossless muxing |
| **Security & Archives** | `pointycastle` + `encrypt` + `flutter_secure_storage` + `archive` | PBKDF2 + AES-256-GCM backups & auto-unarchive |

## 🚀 Getting Started

### Prerequisites
- [Flutter SDK](https://flutter.dev/docs/get-started/install) (Dart `>= 3.0.0 < 4.0.0`)
- Android SDK (min API 21+ / target API 35+)
- JDK 17+

### Clone & Run
```bash
git clone https://github.com/DevEslam1/XDM.git
cd XDM
flutter pub get
flutter run
```

### Build Production Split APKs (Signed & Compressed)
```bash
flutter build apk --release --split-per-abi --android-project-arg=compressJniLibs=true
```
Compiled APKs are generated under `build/app/outputs/flutter-apk/`:
- `app-arm64-v8a-release.apk`
- `app-armeabi-v7a-release.apk`
- `app-x86_64-release.apk`

## 📖 Technical Documentation

- 🏗️ [**Clean Architecture & Layer Rules**](ARCHITECTURE.md) — Layer boundaries, platform subsystems, and background coordinators.
- 🚀 [**Download Engine Architecture**](docs/DOWNLOAD_ENGINE.md) — Chunk splitting, CRC32 journal, Domain Rules, HLS/DASH, and Auto-Unarchive.
- 🧲 [**Torrent Support & Streaming**](docs/TORRENT_SUPPORT.md) — `libtorrent_dart` 2.0.11 features, sequential streaming server, RSS regex, and per-torrent limits.
- ⚙️ [**Torrent Engine Architecture**](docs/TORRENT_ARCHITECTURE.md) — Native FFI layer, fast-resume persistence, and seeding policies.
- 🔄 [**Background Execution Architecture**](docs/BACKGROUND_ARCHITECTURE.md) — Android 15+ FGS checkpoints, WorkManager, `PowerAutomationCoordinator`, and Thermal Guard.
- 🔐 [**Security Model**](docs/SECURITY_MODEL.md) — AES-256-GCM backups, Remote API auth, streaming server isolation, and release signing gates.
- ♿ [**Accessibility Guide**](docs/ACCESSIBILITY.md) — Screen reader semantics, font scaling, and motion preferences.
- 🍏 [**iOS Platform Spec**](docs/IOS_PLATFORM.md) — URLSession background transfers and WidgetKit integration.
- 🔒 [**Privacy Policy**](PRIVACY_POLICY.md) — Local-first data handling and permissions.

## 🤝 Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines on branches, code style, and pull requests.

## 📄 License

This project is licensed under the **MIT License** — see the [LICENSE](LICENSE) file for details.

## 👨‍💻 Author

**Eslam Mahmoud** — *Mobile & Software Development Engineer*

- 🌐 **GitHub**: [@DevEslam1](https://github.com/DevEslam1)
- 💼 **LinkedIn**: [linkedin.com/in/deveslam-mahmoud](https://linkedin.com/in/deveslam-mahmoud)
- 📧 **Email**: xdev.eslam@gmail.com