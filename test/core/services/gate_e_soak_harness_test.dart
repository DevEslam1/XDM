import 'package:dmx/core/domain/torrent_models.dart';
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dmx/core/domain/torrent_models.dart';
import 'package:dmx/core/interfaces/i_torrent_native.dart';
import 'package:dmx/core/services/background_timer_manager.dart';
import 'package:dmx/core/services/dio_client_pool.dart';
import 'package:dmx/core/services/download_engine.dart';
import 'package:dmx/core/services/download_journal.dart';
import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:dmx/core/services/power_monitor.dart';
import 'package:dmx/core/services/resource_probe.dart';
import 'package:dmx/core/services/torrent/libtorrent_native_impl.dart';
import 'package:dmx/core/services/torrent/native_torrent_pump.dart';
import 'package:dmx/core/utils/timer_registry.dart';
import 'package:flutter_test/flutter_test.dart';

NativePumpSessionBackend _createSoakPumpBackend() => _SoakPumpBackend();

class _SoakPumpBackend implements NativePumpSessionBackend {
  final Map<int, String> _names = {};
  int _tick = 0;

  @override
  String open({
    required String listenInterface,
    required NativeBtConfig config,
  }) =>
      '2.0.11-gate-e-soak';

  @override
  void close() {
    _names.clear();
  }

  @override
  void configureSession(NativeBtConfig config) {}

  @override
  void setDownloadLimit(int bps) {}

  @override
  void setUploadLimit(int bps) {}

  @override
  Future<void> setProxy({
    required String host,
    required int port,
    required int type,
    String? username,
    String? password,
  }) async {}

  @override
  void addMagnet({
    required int externalId,
    required String magnetUri,
    required String savePath,
    required bool streamOnly,
    required List<int>? resumeData,
    required String initialName,
    required String infoHashV1,
    required String infoHashV2,
  }) {
    _names[externalId] = initialName.isNotEmpty ? initialName : 'SoakTorrent';
  }

  @override
  void addTorrentFile({
    required int externalId,
    required String filePath,
    required String savePath,
    required bool streamOnly,
    required List<int>? resumeData,
    required String initialName,
    required String infoHashV1,
    required String infoHashV2,
  }) {}

  @override
  void removeTorrent(int id, {required bool deleteFiles}) {
    _names.remove(id);
  }

  @override
  void pauseTorrent(int id, {required bool graceful}) {}

  @override
  void resumeTorrent(int id) {}

  @override
  void recheckTorrent(int id) {}

  @override
  bool moveStorage(int id, String newPath, {int flags = 0}) => false;
  @override
  void setTorrentDownloadLimit(int id, int bps) {}
  @override
  void setTorrentUploadLimit(int id, int bps) {}

  @override
  void setFilePriorities(int id, List<int> priorities) {}

  @override
  void addTracker(int id, String trackerUrl, int tier) {}

  @override
  void removeTracker(int id, String trackerUrl) {}

  @override
  List<NativeTrackerInfo> getTrackers(int id) => const [];

  @override
  void announceNow(int id) {}

  @override
  void setSequentialDownload(int id, bool enabled) {}

  @override
  void setSuperSeeding(int id, bool enabled) {}

  @override
  void setPieceDeadline(int id, int pieceIndex, int deadlineMs) {}

  @override
  void setPeerPollingEnabled(int id, bool enabled) {}

  @override
  List<PeerConnectionQuality> getPeersNow(int id) => const [];

  @override
  void addWebSeed(int id, String url) {}

  @override
  void removeWebSeed(int id, String url) {}

  @override
  List<String> getWebSeeds(int id) => const [];

  @override
  List<int>? saveResumeData(int id) => null;

  @override
  NativePumpSnapshot poll(int sequence) {
    _tick++;
    final sw = Stopwatch()..start();
    final statuses = <int, NativeTorrentStatus>{};
    for (final entry in _names.entries) {
      final progress = (_tick * 0.1).clamp(0.0, 1.0);
      statuses[entry.key] = NativeTorrentStatus(
        id: entry.key,
        name: entry.value,
        savePath: '/tmp/downloads',
        errorMsg: '',
        state: progress >= 1.0 ? 5 : 2,
        stateLabel: progress >= 1.0 ? 'seeding' : 'downloading',
        progress: progress,
        downloadRate: 64000,
        uploadRate: 8000,
        totalDone: (1024 * 1024 * progress).round(),
        totalWanted: 1024 * 1024,
        totalWantedDone: (1024 * 1024 * progress).round(),
        totalUploaded: 0,
        numPeers: 4,
        numSeeds: 2,
        isPaused: false,
        isFinished: progress >= 1.0,
        hasMetadata: true,
        queuePosition: 0,
      );
    }
    sw.stop();
    return NativePumpSnapshot(
      statuses: statuses,
      files: const {},
      peers: const {},
      alerts: const [],
      sequence: sequence,
      pollDurationUs: sw.elapsedMicroseconds,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Gate E — Accelerated live ResourceProbe soak harness', () {
    test(
        '3 concurrent HTTP transfers + 1 torrent session across fg -> bg -> screen-off transitions',
        () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final prevFg = DownloadEngine.appInForeground;
      final prevScreenOff = PowerMonitor.screenOff;

      final baselineTimerRegistryCount = TimerRegistry.activeCount;
      final baselineBgTimers =
          BackgroundTimerManager.instance.totalActiveTimers;

      final probe = ResourceProbe.instance;
      probe.stop();
      probe.clear();

      final tempDir =
          await Directory.systemTemp.createTemp('gate_e_soak_harness_');
      final pool = DioClientPool();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);

      // 3 deterministic payloads: large multi-thread, small, and retrying
      final largePayload = Uint8List.fromList(
        List.generate(512 * 1024, (i) => (i * 31 + 3) & 0xFF),
      );
      final smallPayload = Uint8List.fromList(
        List.generate(32 * 1024, (i) => (i * 17 + 5) & 0xFF),
      );
      final retryPayload = Uint8List.fromList(
        List.generate(128 * 1024, (i) => (i * 13 + 9) & 0xFF),
      );
      var retryFailOnce = true;

      server.listen((HttpRequest req) async {
        final path = req.uri.path;
        if (path == '/retry.bin' && retryFailOnce && req.method == 'GET') {
          retryFailOnce = false;
          req.response.statusCode = HttpStatus.serviceUnavailable;
          await req.response.close();
          return;
        }
        final data = switch (path) {
          '/large.bin' => largePayload,
          '/small.bin' => smallPayload,
          '/retry.bin' => retryPayload,
          _ => smallPayload,
        };
        final rangeHeader = req.headers.value('range');
        var start = 0;
        var end = data.length - 1;
        if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
          final parts = rangeHeader.substring(6).split('-');
          start = int.parse(parts[0]);
          if (parts.length > 1 && parts[1].isNotEmpty) {
            end = int.parse(parts[1]);
          }
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers
              .set('Content-Range', 'bytes $start-$end/${data.length}');
        } else {
          req.response.statusCode = HttpStatus.ok;
        }
        req.response.headers.set('Accept-Ranges', 'bytes');
        req.response.headers.set('ETag', '"gate-e-$path"');
        req.response.headers.set('Content-Length', '${end - start + 1}');
        if (req.method != 'HEAD') {
          req.response.add(data.sublist(start, end + 1));
        }
        await req.response.close();
      });

      final soakSw = Stopwatch()..start();
      final nativeTorrent = LibtorrentNativeImpl(
        pumpBackendFactory: _createSoakPumpBackend,
      );
      final acquiredClients = <Dio>[];
      final receivePorts = <ReceivePort>[];

      try {
        DownloadEngine.markForeground();
        PowerMonitor.screenOff = false;

        probe.start(interval: const Duration(milliseconds: 100));
        final startSample = probe.sampleNow();

        // Register soak timers in both TimerRegistry and BackgroundTimerManager
        TimerRegistry.register(
          'gate_e_soak_ui_tick',
          Timer.periodic(const Duration(milliseconds: 150), (_) {}),
        );
        BackgroundTimerManager.instance.register(
          id: 'gate_e_soak_bg_persistence',
          baseInterval: const Duration(milliseconds: 200),
          callback: () {},
          category: TimerCategory.persistence,
        );
        BackgroundTimerManager.instance.register(
          id: 'gate_e_soak_bg_ui',
          baseInterval: const Duration(milliseconds: 200),
          callback: () {},
          category: TimerCategory.ui,
        );

        // Start 1 native torrent session on dedicated pump isolate
        await nativeTorrent.init(
            pollInterval: const Duration(milliseconds: 100));
        final torrentId = nativeTorrent.addMagnet(
          'magnet:?xt=urn:btih:3333333333333333333333333333333333333333&dn=SoakTorrent',
          tempDir.path,
        );
        expect(torrentId, greaterThan(0));
        expect(LibtorrentNativeImpl.activeIsolateCountForTesting, equals(1));

        // Phase 1 (foreground): launch 3 concurrent HTTP transfers via DioClientPool
        Future<void> runHttpTransfer(
          String id,
          String route,
          Uint8List expected,
          int threads,
        ) async {
          final url = 'http://127.0.0.1:${server.port}$route';
          final client = pool.acquireClient(url: url);
          acquiredClients.add(client);
          pool.registerDownload(client, id);
          final rp = ReceivePort();
          receivePorts.add(rp);
          final job = HttpTransferJob(
            DownloadCommand(
              taskId: id,
              url: url,
              punyUrl: url,
              localFilePath: '${tempDir.path}/$id.bin',
              tempFilePath: '${tempDir.path}/$id.bin.tmp',
              knownFileSize: expected.length,
              threadCount: threads,
              supportsResume: true,
            ),
            rp.sendPort,
          );
          try {
            await client.head<void>(url);
            await job.run();
          } finally {
            pool.unregisterDownload(client, id);
            pool.releaseClient(client);
          }
          final actual = await File('${tempDir.path}/$id.bin').readAsBytes();
          expect(
            sha256.convert(actual).toString(),
            equals(sha256.convert(expected).toString()),
          );
        }

        final transfersFuture = Future.wait([
          runHttpTransfer('soak_large', '/large.bin', largePayload, 4),
          runHttpTransfer('soak_small', '/small.bin', smallPayload, 1),
          runHttpTransfer('soak_retry', '/retry.bin', retryPayload, 2),
        ]);

        // Phase 2 (foreground -> background, screen active)
        await Future<void>.delayed(const Duration(milliseconds: 350));
        probe.sampleNow();
        DownloadEngine.markBackground();
        await Future<void>.delayed(const Duration(milliseconds: 350));
        probe.sampleNow();

        // Phase 3 (background -> screen-off)
        PowerMonitor.screenOff = true;
        await Future<void>.delayed(const Duration(milliseconds: 350));
        probe.sampleNow();

        await transfersFuture;

        // Exercise a StateStore + DownloadJournal cycle during soak & measure bytes
        final journalSamplePath = '${tempDir.path}/soak_journal_probe.bin.tmp';
        final jPath =
            StateStore.journalPathFor(journalSamplePath, taskId: 'soak-j');
        final journal = DownloadJournal(jPath);
        await journal.open();
        await journal.writeInit(2, 1024);
        await journal.recordChunkProgress(0, 512, force: true);
        await journal.close();

        // Phase 4 (restore foreground + clean teardown)
        PowerMonitor.screenOff = false;
        DownloadEngine.markForeground();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final endSample = probe.sampleNow();
        soakSw.stop();

        // Clean up soak timers, torrent isolate, and pool clients
        TimerRegistry.unregister('gate_e_soak_ui_tick');
        BackgroundTimerManager.instance.cancel('gate_e_soak_bg_persistence');
        BackgroundTimerManager.instance.cancel('gate_e_soak_bg_ui');
        await nativeTorrent.dispose();
        await pool.dispose();
        probe.stop();

        // Assertions: baseline timer counts, zero leaked isolates/clients, RSS & journal budgets
        expect(TimerRegistry.activeCount, equals(baselineTimerRegistryCount));
        expect(
          BackgroundTimerManager.instance.totalActiveTimers,
          equals(baselineBgTimers),
        );
        expect(LibtorrentNativeImpl.activeIsolateCountForTesting, equals(0));
        expect(pool.activeClientsCount, equals(0));
        expect(pool.reservedClientsCount, equals(0));

        final rssDriftBytes = (endSample.rssBytes - startSample.rssBytes).abs();
        expect(
          rssDriftBytes,
          lessThanOrEqualTo(20 * 1024 * 1024),
          reason:
              'RSS drift ${rssDriftBytes / (1024 * 1024)} MB exceeded 20 MB',
        );

        var totalJournalBytes = 0;
        await for (final entity in tempDir.list()) {
          if (entity is File &&
              (entity.path.endsWith('.journal') ||
                  entity.path.endsWith('.dmxstate'))) {
            totalJournalBytes += await entity.length();
          }
        }
        final elapsedMinutes =
            (soakSw.elapsedMilliseconds / 60000.0).clamp(1 / 60.0, 60.0);
        final journalBytesPerMin = totalJournalBytes / elapsedMinutes;
        expect(
          journalBytesPerMin,
          lessThan(2 * 1024 * 1024),
          reason:
              'Journal write rate ${journalBytesPerMin.toStringAsFixed(0)} B/min exceeded 2MB/min',
        );

        // Export ResourceProbe CSV to docs/soak_report.csv
        final csv = probe.exportCsv();
        expect(probe.sampleCount, greaterThanOrEqualTo(4));
        expect(csv, contains(ResourceProbeSample.csvHeader()));

        final reportFile = File('docs/soak_report.csv');
        await reportFile.parent.create(recursive: true);
        await reportFile.writeAsString(csv, flush: true);
        expect(await reportFile.exists(), isTrue);
      } finally {
        probe.stop();
        for (final rp in receivePorts) {
          rp.close();
        }
        TimerRegistry.unregister('gate_e_soak_ui_tick');
        BackgroundTimerManager.instance.cancel('gate_e_soak_bg_persistence');
        BackgroundTimerManager.instance.cancel('gate_e_soak_bg_ui');
        await nativeTorrent.dispose();
        await pool.dispose();
        await server.close(force: true);
        DownloadEngine.appInForeground = prevFg;
        PowerMonitor.screenOff = prevScreenOff;
        HttpOverrides.global = prevOverrides;
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });
}
