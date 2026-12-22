# iOS Torrent Background Handling

## Storage Architecture: App Group File Storage
Resume blobs are stored as files inside the shared App Group container (`group.com.dmx.app/torrent_resume`), falling back to Application Support if unavailable:
- Keyed by sanitized `infoHash` string (with backwards-compatible fallback for numeric `torrentId`).
- Size cap: **16 MB** (`16 * 1024 * 1024`), matching Dart's `TorrentResumeStore`.
- Crash-safe writes via temp file + `FileManager.default.replaceItemAt`.

## Lifecycle Flow
1. **App enters background**: `XDMTorrentBackgroundManager.shared.appDidEnterBackground` schedules `BGProcessingTask` (`com.dmx.app.torrent.refresh`) and notifies Flutter over `com.dmx.app/torrent_background` (`onTorrentsPaused`), where `_AppLifecycleObserver` records only actively running torrents in `_autoPausedTorrentIds` and saves resume data.
2. **App returns to foreground**: Cancels pending `BGProcessingTask` and invokes `onTorrentsResumed`; `_AppLifecycleObserver._resumeTorrents()` unpauses only `_autoPausedTorrentIds`.
