# XDM BitTorrent Support & Power Features

## Overview
XDM integrates **`libtorrent_dart: ^1.2.1`** (native **libtorrent 2.0.11** via Dart Native Assets) through `TorrentService` and `LibtorrentNativeImpl`, advertising `TorrentNativeCapabilities.v2011()` for full P2P BitTorrent v1/v2 and magnet downloads.

## Active Capabilities
1. **Magnet Enrichment & Fast-Resume Persistence**:
   - Enriches tracker-less magnet links with open bootstrap trackers and resolves metadata with timeout/retry handling.
   - `TorrentResumeStore` persists native `.resume` blobs (up to 16 MB, atomic temp-file swap) and selective `filePriorities` keyed by SHA-256 of the info-hash/source URL.
   - Pausing during metadata fetch cleanly preserves `metadataPending: true` rather than failing the task.
2. **Stream While Downloading (`TorrentStreamingServer` & `TorrentStreamManager`)**:
   - Localhost-only (`127.0.0.1`) HTTP Range server secured with a random 128-bit session token and canonical path containment.
   - Automatically enables sequential download mode (`setSequentialDownload`), boosts target file priority (`prioritizeFile`), and schedules lookahead piece deadlines (`setPieceDeadline`) for smooth seeking in VLC / MX Player.
3. **RSS Regex Auto-Downloader (`RssFeedService` + `PowerAutomationCoordinator`)**:
   - Pure-Dart RSS 2.0 & Atom parser polling enabled feeds every 15 minutes.
   - Supports case-insensitive Include/Exclude regex filters, min/max byte size limits, custom save folders, persistent seen-GUID deduplication (up to 2,000 entries), and a live **Test Feed** preview in `Settings → BitTorrent → RSS Regex Auto-Downloader`.
4. **Per-Torrent Speed Limits & Auto-Move on Complete**:
   - Native per-torrent download and upload caps (`setTorrentDownloadLimit` / `setTorrentUploadLimit`) accessible from any torrent card's long-press menu (`Torrent Speed Limit`).
   - Configurable **Auto-Move Completed Torrents** (`Settings → BitTorrent`) relocates finished torrents via native `moveStorage`.
5. **Selective Files, Trackers, Peers & `.torrent` Creator**:
   - Disk-verified per-file progress (`getAccurateFileProgress`), per-file priority control, live piece map strip, tracker management & force reannounce, peer inspection, SOCKS5/HTTP proxy support, IP blocklist filtering, and in-app `.torrent` creation.
6. **Smart Queue & Seeding Policies**:
   - Enforces `maxActiveTorrents`, `maxActiveDownloads`, `maxActiveSeeds`, `shareRatioLimit`, `seedOnlyWhenCharging`, and `seedOnlyOnWifi` via `TorrentSeedingManager`.
