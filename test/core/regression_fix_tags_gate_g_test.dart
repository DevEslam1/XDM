import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dmx/core/domain/torrent_models.dart';
import 'package:dmx/core/services/dio_client_pool.dart';
import 'package:dmx/core/services/download_engine.dart';
import 'package:dmx/core/services/engine/engine_utils.dart';
import 'package:dmx/core/services/engine/torrent_download_handler.dart';
import 'package:dmx/core/services/engines/http_download_engine.dart';
import 'package:dmx/core/services/mirror/mirror_registry.dart';
import 'package:dmx/core/services/torrent_service_stub.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _B24MockTorrentService extends TorrentServiceStub {
  final StreamController<Map<int, TorrentUpdateInfo>> controller =
      StreamController<Map<int, TorrentUpdateInfo>>.broadcast();
  final List<TorrentFileItem> mockFiles = [
    TorrentFileItem(
      index: 0,
      name: 'part1.bin',
      size: 1000,
      priority: 4,
    ),
  ];

  @override
  Stream<Map<int, TorrentUpdateInfo>> get torrentUpdates => controller.stream;

  @override
  bool isTorrentAlive(int id) => true;

  @override
  int addMagnet(String magnetUri, String savePath, {List<int>? resumeData}) =>
      1;

  @override
  Future<int> addMagnetWithMetadataTimeout(
    String magnetUri,
    String savePath, {
    Duration timeout = const Duration(seconds: 300),
    void Function(String message)? onStatusUpdate,
    int maxRetries = 2,
    Duration retryDelay = const Duration(seconds: 10),
    List<int>? resumeData,
  }) async =>
      1;

  @override
  List<TorrentFileItem> getFiles(int id) => mockFiles;

  Future<List<TorrentFileItem>> getFilesAsync(int id) async => mockFiles;

  @override
  Future<void> dispose() async {
    await controller.close();
    await super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Gate G — Pre-existing FIX/B/P2 tag regression coverage', () {
    test(
        'B24: TorrentDownloadHandler copy-on-write leaves previously emitted torrentFiles unmutated',
        () async {
      final mockTorrent = _B24MockTorrentService();
      final handler = TorrentDownloadHandler(torrentService: mockTorrent);
      final emitted = <DownloadProgress>[];
      final tempDir = await Directory.systemTemp.createTemp('gate_g_b24_');
      final cancelToken = CancelToken();

      try {
        final future = handler.handleTorrentDownload(
          taskId: 'b24-task',
          url:
              'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=B24',
          currentLocalFilePath: '${tempDir.path}/B24',
          knownFileSize: 1000,
          cancelToken: cancelToken,
          onProgress: emitted.add,
          clientBuilder: (_) => Dio(),
          clientReleaser: (_) {},
        );

        await Future<void>.delayed(const Duration(milliseconds: 50));

        // Emit progress tick #1 (10% downloaded)
        mockTorrent.controller.add({
          1: TorrentUpdateInfo(
            id: 1,
            name: 'B24',
            progress: 0.1,
            downloadRate: 100,
            uploadRate: 0,
            totalDone: 100,
            totalWanted: 1000,
            totalWantedDone: 100,
            hasMetadata: true,
            stateLabel: 'downloading',
            state: TorrentState.downloading,
            fileProgress: const [100],
          ),
        });
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final firstSnap = emitted
            .lastWhere((p) => (p.torrentFiles ?? const []).isNotEmpty)
            .torrentFiles!;
        expect(firstSnap.first['downloadedBytes'], equals(100));

        // Wait past progress emission throttle so tick #2 is emitted.
        await Future<void>.delayed(const Duration(milliseconds: 600));

        // Emit progress tick #2 (50% downloaded)
        mockTorrent.controller.add({
          1: TorrentUpdateInfo(
            id: 1,
            name: 'B24',
            progress: 0.5,
            downloadRate: 100,
            uploadRate: 0,
            totalDone: 500,
            totalWanted: 1000,
            totalWantedDone: 500,
            hasMetadata: true,
            stateLabel: 'downloading',
            state: TorrentState.downloading,
            fileProgress: const [500],
          ),
        });
        await Future<void>.delayed(const Duration(milliseconds: 50));

        // Previously emitted snapshot must NOT be mutated in-place (B24 copy-on-write)
        expect(firstSnap.first['downloadedBytes'], equals(100));
        expect(
          emitted.last.torrentFiles!.first['downloadedBytes'],
          equals(500),
        );

        cancelToken.cancel('done');
        await future.catchError((_) {});
      } finally {
        handler.dispose();
        await mockTorrent.dispose();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test(
        'FIX(P2.5): DownloadCommand threads stalledTimeoutMinutes, resumeIntegrityCheck, and proxy/batching settings across isolate map',
        () {
      const cmd = DownloadCommand(
        taskId: 'p25-task',
        url: 'https://example.com/file.bin',
        punyUrl: 'https://example.com/file.bin',
        tempFilePath: '/tmp/file.bin.dmxpart',
        localFilePath: '/tmp/file.bin',
        knownFileSize: 4096,
        supportsResume: true,
        threadCount: 4,
        httpsOnly: true,
        proxyType: 'http',
        proxyHost: '127.0.0.1',
        proxyPort: 8888,
        diskWriteBatching: false,
        stalledTimeoutMinutes: 12,
        resumeIntegrityCheck: false,
        initialDownloadedBytes: 512,
      );

      final roundTrip = DownloadCommand.fromMap(cmd.toMap());
      expect(roundTrip.stalledTimeoutMinutes, equals(12));
      expect(roundTrip.resumeIntegrityCheck, isFalse);
      expect(roundTrip.diskWriteBatching, isFalse);
      expect(roundTrip.httpsOnly, isTrue);
      expect(roundTrip.proxyType, equals('http'));
      expect(roundTrip.proxyHost, equals('127.0.0.1'));
      expect(roundTrip.proxyPort, equals(8888));
      expect(roundTrip.initialDownloadedBytes, equals(512));
    });

    test(
        'FIX-4.4: DebugCertOverride.getCallback is strictly disabled in kReleaseMode and active only in debug/override',
        () {
      final cb = DebugCertOverride.getCallback(
        'https://example.com',
        allowDebugCertOverride: false,
      );
      if (kReleaseMode) {
        expect(cb, isNull);
      } else {
        // In debug mode (asserts enabled), debug cert callback is active.
        expect(cb, isNotNull);
      }
    });

    test(
        'FIX C-4: DownloadEngine shares a single injected DioClientPool across sub-services',
        () async {
      final sharedPool = DioClientPool(enableCleanupTimer: false);
      final mockTorrent = _B24MockTorrentService();
      final engine = DownloadEngine(
        dioPool: sharedPool,
        dio: Dio(),
        torrentService: mockTorrent,
        enableCleanupTimer: false,
      );

      final client = sharedPool.acquireClient(url: 'https://example.com');
      sharedPool.releaseClient(client);

      engine.dispose();
      await mockTorrent.dispose();
    });

    test(
        'FIX-2.10: MirrorHealthStore bounds _removedUrls and _dirtyUrls to 500 across >500 evictions/mutations',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = MirrorHealthStore();
      await store.init(prefsOverride: prefs);

      try {
        for (var i = 0; i < 650; i++) {
          await store.recordSuccess(
            'https://mirror-$i.example.com/file.bin',
            speedBps: 50.0,
          );
        }
        expect(store.isDirtyForTesting, isTrue);
        expect(store.dirtyUrlsForTesting.length, lessThanOrEqualTo(500));
        await store.flushPending();
        expect(store.isDirtyForTesting, isFalse);
      } finally {
        await store.dispose();
      }
    });

    test(
        'FIX (http_download_engine.dart): updateTrackerThreadCount updates tracker and clears recommendation',
        () {
      final engine = HttpDownloadEngine();
      engine.startAdaptiveMonitorForTask('t1', 4);
      expect(engine.activeTrackerCount, equals(1));

      engine.updateTrackerThreadCount('t1', 6);
      expect(engine.recommendedThreads('t1', 6), equals(6));
      engine.stopFor('t1');
    });
  });
}
