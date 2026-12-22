# iOS Torrent Background Behavior

## iOS Limitation
iOS does NOT allow arbitrary background code execution for P2P protocols. `libtorrent` runs in-process and CANNOT continue downloading when the app is suspended.

## Storage Architecture: App Group File Storage
Resume blobs are stored as files (not `UserDefaults`) inside the shared App Group container (`group.com.dmx.app/torrent_resume`), falling back to Application Support if the container is unavailable:
- Files are keyed by a **sanitized `infoHash` string** (with backwards-compatible fallback for numeric `torrentId` callers).
- Size cap is **16 MB** (`16 * 1024 * 1024`), matching Dart's `TorrentResumeStore`.
- Writes are crash-safe using a temp file + `FileManager.default.replaceItemAt` (atomic swap instead of remove-then-move).

## Lifecycle Flow
1. **App enters background:**
   - `XDMTorrentBackgroundManager.shared.appDidEnterBackground` saves active torrent IDs, schedules the `BGProcessingTask` (`com.dmx.app.torrent.refresh`, 15-min interval), and invokes `onTorrentsPaused`.
   - `AppDelegate` forwards `onTorrentsPaused` to Flutter over the `com.dmx.app/torrent_background` `MethodChannel` on the main thread.
   - `_AppLifecycleObserver._saveTorrentState()` records only actively running torrents in `_autoPausedTorrentIds` and persists a degraded snapshot (`saveDegradedAll`) including file rows, piece bitfields, and selective `filePriorities`.

2. **App returns to foreground:**
   - Cancels any pending `BGProcessingTask` and forwards `onTorrentsResumed` over `com.dmx.app/torrent_background`.
   - `_AppLifecycleObserver._resumeTorrents()` resumes **only** torrents in `_autoPausedTorrentIds` (never user-paused or seeding-policy-paused torrents).

3. **BGProcessingTask fires (every 15 min):**
   - Reschedules the next background refresh task and marks the task completed cleanly.

## Version Alignment & ABI-2 Readiness
- `ios/LocalPodspecs/libtorrent_flutter.podspec` is pinned to **`1.9.2`**, matching `pubspec.yaml`.
- Before upgrading the iOS `.xcframework` to `2.x`, verify all 17 ABI-2 symbols with:
  ```bash
  python3 tool/verify_libtorrent_abi.py path/to/libtorrent_flutter.xcframework
  ```
