# XDM Torrent Engine Architecture

This document describes the native FFI layer, lifecycle state machine, and resume architecture of XDM's BitTorrent engine.

## 1. Native Engine (`libtorrent_dart: ^1.2.1`)
- **`ITorrentService` / `TorrentService` (FFI)**: Unifying session manager backed by `LibtorrentNativeImpl`.
- **`LibtorrentNativeImpl`**: Uses **`libtorrent_dart`** (libtorrent 2.0.11 via Dart Native Assets) advertising `TorrentNativeCapabilities.v2011()` (16/19 features active: native fast-resume, per-file progress, trackers, sequential download, piece deadlines, super-seeding, proxy, peer inspection, torrent creation, DHT, uTP, UPnP, NAT-PMP, IPv6, LSD, encryption).
- **`_AppLifecycleObserver` (`lib/main.dart`)**: Tracks only actively running torrents in `_autoPausedTorrentIds` and listens to `com.dmx.app/torrent_background` (`onTorrentsPaused` / `onTorrentsResumed`) on iOS.

## 2. Fast-Resume & Per-File Durability
- **`TorrentResumeStore`**: Keys artifacts by SHA-256 of the info-hash/source URL (16 MB cap, atomic temp-file swap) and persists `filePriorities` via `saveFilePrioritiesForSource` / `loadFilePrioritiesForSource`.
- **iOS Native Mirror**: `XDMTorrentBackgroundManager` persists resume blobs under the App Group container (`group.com.dmx.app/torrent_resume`), keyed by sanitized `infoHash`, capped at 16 MB, using atomic `replaceItemAt`.

## 3. Ratio Enforcement & Power Awareness
- `TorrentSeedingManager` enforces maximum ratio (`shareRatioLimit`), max duration, Wi-Fi-only, charging-only, and respects user-paused state.
