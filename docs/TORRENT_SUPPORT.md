# XDM Torrent Architecture & Features

## Overview
XDM integrates `libtorrent_flutter` **1.9.2 (ABI 1)** via FFI with explicit capability gating and degraded-snapshot persistence for P2P torrent and magnet link downloads. Advanced ABI-2 features remain cleanly gated until rebuilt `libtorrent_flutter` 2.x binaries pass `tool/verify_libtorrent_abi.py`.

## Current Capabilities (Active on `1.9.2` / ABI 1)
1. **Magnet Enrichment & Metadata Resolution**:
   - `TorrentService._enrichMagnetWithTrackersIfNeeded` appends default open trackers to tracker-less magnets so metadata can resolve even when DHT bootstrap is stubbed in `1.9.2`.
   - `addMagnetWithMetadataTimeout` resolves metadata with retry logic and status notifications.
   - Pausing during metadata fetch cleanly persists `metadataPending: true` in `TorrentResumeStore` and transitions the task to `CycleState.paused` (rather than failing as `Cancelled`).

2. **Crash-Safe Resume & Selective File Priority Persistence**:
   - `TorrentResumeStore` persists `meta.json` and `.resume` blobs (up to 16 MB) keyed by SHA-256 of the info-hash/source URL.
   - On `1.9.2`, `_AppLifecycleObserver._saveTorrentState()` calls `TorrentResumeStore.saveDegradedAll(...)` to record piece bitfields, file rows, and selective `filePriorities`.
   - Selective `filePriorities` are persisted on change and restored automatically on resume/re-add via `loadFilePrioritiesForSource`.
   - Foreground resume only unpauses torrents tracked in `_autoPausedTorrentIds` (never user- or policy-paused items).

3. **Torrent Queue & Smart Seeding Rules**:
   - `SettingsProvider` defines `maxActiveTorrents`, `maxActiveDownloads`, `maxActiveSeeds`, `seedOnlyWhenCharging`, and `seedOnlyOnWifi`.
   - `SeedingPolicy` enforces ratio limits (`shareRatioLimit`) and max seeding durations.

4. **Disk-Verified Per-File Progress**:
   - `getAccurateFileProgress` probes actual bytes on disk to detect sparse/zero-filled pre-allocated files before reporting completion.

## Gated Features (Pending `libtorrent_flutter` 2.x / ABI-2 Binaries)
The following are implemented in Dart/UI layers and gated `false` in `TorrentService` until the native binary exports the required ABI-2 symbols:
- Native fast-resume blobs (`lt_save_resume_data`, `lt_load_resume_data`, `lt_add_magnet_resume`, `lt_add_torrent_file_resume`)
- Native per-file progress & priorities query (`lt_get_file_progress`, `lt_get_file_priorities`)
- Tracker governance & manual reannounce (`lt_get_trackers`, `lt_add_tracker`, `lt_remove_tracker`, `lt_force_reannounce`)
- Sequential download, piece deadlines, and super-seeding (`lt_set_sequential_download`, `lt_set_piece_deadline`, `lt_set_super_seeding`)
- Torrent creation, proxy config, IP blocklist filter, and peer inspection (`lt_create_torrent`, `lt_set_proxy`, `lt_load_ip_filter`, `lt_get_peers`)

## Verifying ABI-2 Native Binaries
Run the CI gate script against compiled Android `.so`, iOS `.xcframework`, or desktop libraries:
```bash
python3 tool/verify_libtorrent_abi.py path/to/native/libs
```
Exit code `0` confirms all 17 required ABI-2 symbols are exported.
