# Gate G — Invariant Comment Traceability (`lib/core/**` -> `test/**`)

Every `FIX`/`F`/`B`/`P0`/`P1`/`P2`/`H`/`M`/`SEC`/`NEW`/`C` invariant comment in `lib/core/**` is mapped below to its named regression test(s) in `test/**`.

## 1. Production 10/10 Hardening Findings (#1–#29)

| # | Sev | Component | Commit SHA | Invariant Tag in `lib/core/**` | Named Regression Test(s) |
|---|---|---|---|---|---|
| 1 | P0 | `UserScriptManager` / `ScriptInjector` | `81c01c35` | `FIX P0 #1` (`user_script_manager.dart:331`) | `test/core/services/user_script_sandbox_test.dart` |
| 2 | P0 | `PositionalFileWriter` / `MappedFileWriter` | `f4e8d9fd` | `FIX P0-1 (#2)` (`positional_file_writer.dart:165,178,224,785`) | `test/unit/services/positional_file_writer_test.dart` |
| 3 | P0 | `MirrorFailover` / `HttpTransferJob` | `f68043a5` | `FIX P0 #3 / C1` (`mirror_selector.dart:502`), `FIX 16 (P0 #3)` (`http_transfer_job.dart:2555,3277`) | `test/core/services/mirror/mirror_selector_test.dart`, `test/unit/services/engine/http_transfer_job_test.dart` |
| 4 | P0 | `SingleInstanceService` / `TickManager` | `03e9313d` | `FIX-P0-4` (`single_instance_service.dart:200`) | `test/unit/services/single_instance_service_test.dart` |
| 5 | P0 | `BandwidthGovernor` / `DownloadIsolatePool` / `HttpTransferJob` | `1e58ae4a`, `302b0bfe` | `FIX P0-5` (`bandwidth_governor.dart:201`, `download_isolate_pool.dart:715`) | `test/core/services/bandwidth_p0_5_test.dart`, `test/unit/services/engine/http_transfer_job_test.dart` |
| 6 | P0 | `AppDatabase` (`v_download_task_summary` v29) | `d961db10` | `FIX-P0-6` (`app_database.dart:1149`) | `test/unit/services/sqlite_json_probe_test.dart`, `test/database_migration_v1_to_v27_test.dart` |
| 7 | P0 | `MagnetParser` & callers | `0d0c96f5` | `FIX(7)` (`magnet_parser.dart:108`, `url_utils.dart`, `share_url_handler.dart`, `torrent_resume_store.dart`, `site_intelligence_service.dart`) | `test/core/domain/magnet_parser_golden_test.dart` |
| 8 | P0 | `TlsSpkiPinning` / `XdmBackendClient` | `b30f1082` | `FIX P0 #8` (`tls_spki_pinning.dart:9`, `xdm_backend_client.dart:836`) | `test/core/services/xdm_backend_tls_test.dart` |
| 9 | P1 | `deleteDownloadParts` / `cleanupOrphanFiles` | `e45a93f4` | `FIX P1 #9` (`download_engine.dart:327`, `file_utils.dart`) | `test/core/utils/file_utils_test.dart`, `test/download_engine_new_behavior_test.dart` |
| 10 | P1 | `FrameWatchdog` | `e15608d4` | `FIX-P1-10 (Task 3.5)` (`frame_watchdog.dart:45`) | `test/core/services/frame_watchdog_test.dart` |
| 11 | P1 | `AppLockService` | `f0b7e9d5` | `FIX P1 #11` (`app_lock_service.dart:139,195,298`) | `test/core/services/app_lock_service_test.dart` |
| 12 | P1 | `BackgroundService` | `51e89d1f` | `FIX-P1-12` (`background_service.dart:696`) | `test/core/services/background_service_test.dart` |
| 13 | P1 | `WidgetDataBridge` | `d484ba63` | `FIX-P1-13` (`widget_data_bridge.dart:461`) | `test/unit/services/widget_data_bridge_test.dart` |
| 14 | P1 | `FFmpegMuxService` | `af95eb51` | `FIX P1-14` (`ffmpeg_mux_service.dart:69`) | `test/core/services/ffmpeg_mux_service_test.dart` |
| 15 | P1 | `DioClientPool` / `engine_utils` | `071b515d` | `FIX P1-15` (`dio_client_pool.dart:305`, `engine_utils.dart:320`) | `test/core/services/dio_client_pool_test.dart` |
| 16 | P1 | `IncrementalSha256` / `HttpTransferJob` | `95671e30` | `P1 #16` (`http_transfer_job.dart:396,1596,1937,1965,2339,3763`) | `test/unit/services/engine/chunk_integrity_pipeline_test.dart` |
| 17 | P1 | `LibtorrentNativeImpl` / `TorrentResumeStore` | `c4a3187a` | `FIX(17)` (`libtorrent_native_impl.dart:404`) | `test/core/services/torrent/libtorrent_native_impl_test.dart` |
| 18 | P1 | `DesktopUpdateService` | `b91f538e` | `FIX P1 #18` (`desktop_update_service.dart:102,326`) | `test/core/services/desktop_update_service_security_test.dart` |
| 19 | P1 | `NativeTorrentPumpClient` / `LibtorrentNativeImpl` | `1fb0e493` | `FIX(19)` (`libtorrent_native_impl.dart:16`, `native_torrent_pump.dart:15`) | `test/core/services/torrent/native_torrent_pump_test.dart` |
| 20a | P1 | `YoutubeService` / `TimestampedLruMap` | `017db919` | `FIX P1-20a` (`youtube_service.dart:43`) | `test/core/services/youtube_service_backend_test.dart` |
| 20b | P1 | `SharedPrefsBatcher` / `LoggingService` | `171ce983` | `FIX-P1-20b` (`shared_prefs_batcher.dart:109`, `logging_service.dart:216`) | `test/core/services/shared_prefs_batcher_test.dart`, `test/core/services/logging_service_test.dart`, `test/unit/services/logging_file_rotation_test.dart` |
| 21 | P2 | `ConnectionWarmer` | `8ddd63ee` | `FIX P2-21` (`connection_warmer.dart:58`) | `test/core/services/engine/connection_warmer_test.dart` |
| 22 | P2 | `IncrementalStateEncoder` | `d167a0cc` | `FIX P2 #22` (`transfer_state.dart:414`) | `test/core/services/transfer_state_test.dart` |
| 23 | P2 | `SsrfGuard` | `229e55af` | `FIX P2 #23` (`ssrf_guard.dart:70,144`) | `test/core/services/engine/ssrf_guard_test.dart` |
| 24 | P2 | `ChecksumService` | `01876b81` | `FIX P2 #24` (`checksum_service.dart:123`) | `test/unit/services/checksum_service_test.dart` |
| 25 | P2 | `scanTorrentFilesOnDisk` / `BencodeDecoder` / normalizer | `c428df95` | `FIX(25)` (`file_utils.dart:280`, `torrent_download_handler.dart:3004`) | `test/core/services/torrent/scan_torrent_files_gate_d_test.dart` |
| 26 | P2 | `UndoService` / `HomeSectionHeader` | `2c819d8a` | `FIX-P2-26` (`undo_service.dart:42,45`) | `test/core/services/undo_service_test.dart` |
| 27 | P2 | `XdmBackendClient` | `3e814195` | `FIX P2 #27` (`xdm_backend_client.dart:30,419,540,604`) | `test/unit/services/xdm_backend_client_test.dart` |
| 28 | P2 | `app_fr.dart` / l10n | `e096e240` | `FIX-P2-28` (`lib/core/utils/l10n/app_fr.dart:397`) | `test/unit/services/l10n_test.dart` |
| 29 | P2 | `unknownLengthEofIsTrustworthy` / `HttpTransferJob` | `ad2398bf` | `P2 #29` (`engine_utils.dart`, `http_transfer_job.dart`) | `test/core/services/engine/engine_utils_eof_test.dart` |

## 2. Gate G Gap Closure (Pre-Existing Invariants Covered in `test/core/regression_fix_tags_gate_g_test.dart` & `redirect_guard_test.dart`)

| Invariant Tag | Location in `lib/core/**` | Named Regression Test |
|---|---|---|
| `B24` | `lib/core/services/engine/torrent_download_handler.dart:2719,2761,2782` | `test/core/regression_fix_tags_gate_g_test.dart` |
| `FIX(P2.5)` | `lib/core/services/engine/engine_models.dart:146` | `test/core/regression_fix_tags_gate_g_test.dart` |
| `FIX-4.4` | `lib/core/services/engine/engine_utils.dart:374` | `test/core/regression_fix_tags_gate_g_test.dart` |
| `FIX C-4` | `lib/core/services/download_engine.dart:102` | `test/core/regression_fix_tags_gate_g_test.dart` |
| `FIX-2.10` | `lib/core/services/mirror/mirror_registry.dart:375,387` | `test/core/regression_fix_tags_gate_g_test.dart` |
| `FIX` (`updateThreadCount`) | `lib/core/services/engines/http_download_engine.dart:221` | `test/core/regression_fix_tags_gate_g_test.dart` |
| `FIX` (`_tabs` cap) | `lib/core/services/redirect_guard.dart:142` | `test/core/services/redirect_guard_test.dart` |

## 3. Additional Legacy Invariants Mapped Across `lib/core/**`

- **Persistence, Journal & Writers**: `FIX-1` (`database_service_test.dart`), `FIX P0-9` (`database_service_test.dart`), `FIX-C1` / `FIX-C2` / `FIX M-11` / `FIX-3` / `FIX(M-24)` / `FIX P1-4` / `F26` / `M3` (`download_journal_test.dart`, `download_journal_m3_test.dart`), `F23` / `FIX(C-1)` / `FIX(C-2)` / `FIX(C-4)` (`positional_file_writer_test.dart`), `FIX P0-3/P0-4` / `FIX-2` / `FIX-4` / `FIX-M12` / `B9` / `B15` / `B22` / `B23` (`torrent_resume_store_test.dart`, `torrent_resume_store_fix_batch_test.dart`).
- **HTTP Engine & Failover**: `F4` / `F6` / `F8` / `F9` / `F10` / `F11` / `F12` / `F13` / `F14` / `F15` / `F16` / `F17` / `F18` / `F21` / `F24` / `F25` / `F26` / `FIX 1`–`FIX 16` / `FIX(C-3)` / `FIX(CORRUPT-RESUME)` / `FIX(H-1)` / `FIX(journal-init)` / `H1` (`http_transfer_job_test.dart`, `http_transfer_job_branches_test.dart`, `http_transfer_job_delay_cap_test.dart`, `http_transfer_job_extra2_test.dart`, `http_resume_correctness_test.dart`, `gate_b_chunk_math_fingerprint_test.dart`, `gate_c_fault_injection_test.dart`, `gate_f_windows_sharing_violation_test.dart`).
- **Torrent Engine**: `B1`–`B25`, `FIX(C1..C6)`, `FIX(H-8)`, `FIX(H-11)`, `FIX(H-14)`, `FIX(M6-b)`, `FIX(P2.6)`, `FIX(P2.6.10)`, `FIX(N3)`, `FIX(N7)`, `FIX v2.0.0-Bug8`, `FIX v2.0.0-BugFiles` (`torrent_download_handler_test.dart`, `torrent_download_handler_extra_test.dart`, `torrent_download_handler_branches_test.dart`, `torrent_handler_fix_batch_test.dart`, `torrent_service_ffi_test.dart`, `fake_torrent_native_test.dart`, `torrent_watchdog_manager_test.dart`, `download_progress_handler_test.dart`).
- **Security, Network & Lifecycle**: `FIX-0.1` / `SEC-1` (`xdm_backend_tls_test.dart`, `remediation_master_test.dart`), `FIX SEC-2` / `FIX S-4` / `FIX-S3` / `FIX-7.3` / `FIX(9)` (`remote_api_service_test.dart`), `FIX-S4` (`single_instance_service_test.dart`), `FIX: P0-03` / `FIX: P0-04` / `FIX-02` / `FIX-03` / `FIX-F` (`background_service_test.dart`), `FIX-H9` / `FIX-H10` / `FIX(M-20)` / `FIX(M-21)` (`frame_watchdog_test.dart`, `performance_monitor_test.dart`, `power_monitor_test.dart`), `FIX P1-18` / `FIX Y-01` / `FIX-H4` / `FIX(H-21)` (`youtube_service_backend_test.dart`, `xdm_backend_client_extra_test.dart`), `FIX(H-20)` (`localization_test.dart`), `M4` (`database_migration_v1_to_v27_test.dart`, `torrent_session_settings_test.dart`).
