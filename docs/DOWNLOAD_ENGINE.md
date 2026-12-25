# XDM Download Engine Architecture & Hardening

## Overview
The XDM Download Engine is a multi-threaded, resilient HTTP/HTTPS and HLS/DASH download pipeline with CRC32 journal integrity, adaptive segmentation, per-domain rules, automatic archive extraction, scheduled bandwidth governance, and crash-safe recovery.

## Core Capabilities
1. **Isolate Pool & Adaptive Segmentation (`DownloadIsolatePool`, `HttpTransferJob`)**:
   - Executes segmented HTTP downloads off the UI thread using `dio` with up to 16 parallel byte-range chunks.
   - Probes `Accept-Ranges` and response metadata before allocating concurrent segments, falling back cleanly to single-stream downloads when ranges are unsupported.
2. **Journal Integrity (CRC32 Checksum)**:
   - Progress events are persisted to append-only `.journal` files wrapped with bitwise CRC32 checksums (`{"d": payload, "c": crc32}`).
   - Corrupted tail records are safely skipped on recovery without losing valid chunk progress.
3. **Per-Domain Rules & Auto-Unarchive (`DomainRuleStore`, `PostDownloadProcessor`)**:
   - Supports exact-host and wildcard (`*.example.com`) rules specifying save folder, thread count, speed cap, category, custom HTTP headers, and post-download archive extraction (`.zip`, `.tar`, `.gz`, `.bz2`, `.xz`) with optional source archive deletion and path-traversal protection.
4. **Input Power Tools (`CurlParser`, `BatchPatternExpander`, `DuplicateDetector`)**:
   - Parses raw `curl` commands (URL, `-H` headers, `-b` cookies, `-A` User-Agent, `-u` Basic Auth, `-e` Referer).
   - Expands bracketed numeric/alpha sequences (`[001-100]`, `[a-z]`) into batch download queues.
   - Detects duplicate URLs and filenames prior to enqueueing.
5. **Bandwidth Governance & Smart Speed Profiles (`BandwidthGovernor`, `SpeedProfileScheduler`)**:
   - Token-bucket throttling with global limits, per-task caps, and scheduled day/time speed profiles (including midnight-wrapping `0 = Unlimited` windows) evaluated every minute by `PowerAutomationCoordinator`.
6. **Native HLS & DASH Pipeline (`HlsDashDownloader` + FFmpeg)**:
   - Parses `.m3u8` and `.mpd` manifests directly in Dart, downloads media segments concurrently, and multiplexes video/audio streams losslessly via `ffmpeg_kit_flutter_new_min`.
7. **Orphan File Cleanup & Media Indexing**:
   - Cleans `.dmxpart`, `.dmxstate`, `.journal`, `.audio`, `.merged.*`, and `.part*` artifacts on cancellation/cleanup.
   - Triggers Android `MediaScannerConnection` via `AndroidSystemBridge` upon completion so downloaded media appears immediately in Gallery and media players.
