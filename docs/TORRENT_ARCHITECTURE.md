# DMX BitTorrent Architecture

This document describes the design, native FFI layer, lifecycle state machine, and persistence strategy of the BitTorrent subsystem in DMX.

```
┌─────────────────────────────────────────────────────────────────┐
│                    Torrent Session Lifecycle                    │
└─────────────────────────────────────────────────────────────────┘
                              │
     ┌────────────────────────┴────────────────────────┐
     ▼                                                 ▼
[Magnet URL]                                     [.torrent File]
     │                                                 │
     ▼                                                 ▼
[fetchingMetadata] ───► [allocating] ───► [verifying] ───► [downloading]
                              ▲                                   │
                              │ (Fast-Resume / Degraded Snapshot) ▼
                              └────────────────────────────── [completed]
                                                                  │
                                                                  ▼
                                                              [seeding]
```

## 1. Core Abstractions & FFI Interface
- **`ITorrentService` / `TorrentService` (FFI)**: Unifying contract and session manager backed by `LibtorrentNativeImpl`.
- **`LibtorrentNativeImpl`**: Currently pinned to **`libtorrent_flutter: 1.9.2` (ABI 1)** across `pubspec.yaml` and `ios/LocalPodspecs/libtorrent_flutter.podspec`.
- **`TorrentDownloadHandler`**: Orchestrates add/re-add, metadata fetch races, pause-before-save budgets, degraded-snapshot recovery rechecks, and per-file priority restoration.
- **`_AppLifecycleObserver` (`lib/main.dart`)**: Tracks only actively running torrents auto-paused on backgrounding (`_autoPausedTorrentIds`) so foregrounding never unpauses user- or policy-paused torrents.

## 2. Fast-Resume & Per-File Durability
- **`TorrentResumeStore`**: Keys artifacts by SHA-256 of the info-hash/source URL (never process-local `torrentId`), writes blob-first then meta-second with atomic temp-file rename and SHA-256 verification (16 MB cap).
- **Degraded Snapshots (ABI 1 / `1.9.2`)**: Because `1.9.2` lacks `lt_save_resume_data`, `saveDegradedAll` / `saveAndWait(degradedFallback: true)` persists:
  - Per-file metadata rows (`files`)
  - Selective file priorities (`filePriorities`), restored on resume/re-add via `loadFilePrioritiesForSource`
  - Piece bitfields and counts (`piecesBitfield`, `piecesTotal`, `piecesDone`)
  - Magnet metadata-pending pause intent (`metadataPending: true`), preventing dropped pauses during metadata resolution
- **iOS Native Mirror**: `XDMTorrentBackgroundManager` persists resume blobs under the App Group container (`group.com.dmx.app/torrent_resume`), keyed by sanitized `infoHash`, capped at 16 MB, using atomic `replaceItemAt`.

## 3. Ratio Enforcement & Power Awareness
- `SeedingPolicy` limits uploads by maximum ratio (default 2.0), max duration, and network type (e.g., Wi-Fi only, while charging only).

## 4. ABI-2 Upgrade Checklist (`libtorrent_flutter` 2.x)
Before bumping `libtorrent_flutter` past `1.9.2`:
1. Build Android `.so`, iOS `.xcframework`, and desktop native libraries against the ABI-2 bridge.
2. Run `python3 tool/verify_libtorrent_abi.py <path-to-native-libs>` and require exit code `0` (all 17 required symbols present).
3. Update `pubspec.yaml` and `ios/LocalPodspecs/libtorrent_flutter.podspec` to the exact same version.
4. Enable the corresponding capability flags in `TorrentService` (`resumeDataSupported`, `fileProgressSupported`, `filePrioritiesSupported`, `trackersSupported`, `reannounceSupported`, etc.) and remove the degraded-only warning.
