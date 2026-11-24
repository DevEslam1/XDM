import 'package:dio/dio.dart';
import 'package:dmx/core/services/engine/download_progress_handler.dart';
import 'package:dmx/core/services/engine/engine_exceptions.dart';
import 'package:dmx/core/services/engine/engine_models.dart';
import 'package:dmx/core/services/engine/engine_utils.dart';
import 'package:dmx/core/services/engines/http_download_engine.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

DownloadProgressHandler buildHandler({
  ValueChangedProgress? onProgress,
  CancelToken? cancelToken,
  bool isTorrent = false,
  YtStreamKind? ytStreamKind,
  int? ytCounterpartSize,
  int? ytCounterpartDownloadedBytes,
  int Function()? interval,
  int lastDownloadedBytes = 0,
  int lastFileSize = 0,
  List<Map<String, dynamic>>? Function()? getTorrentFiles,
}) {
  return DownloadProgressHandler(
    taskId: 'task-1',
    onProgress: onProgress ?? (_) {},
    cancelToken: cancelToken ?? CancelToken(),
    resolvedFileName: 'file.bin',
    resolvedSupportsResume: true,
    ytStreamKind: ytStreamKind,
    ytCounterpartSize: ytCounterpartSize,
    ytCounterpartDownloadedBytes: ytCounterpartDownloadedBytes,
    isTorrent: isTorrent,
    getEffectiveIntervalMs: interval ?? () => 0,
    lastDownloadedBytes: lastDownloadedBytes,
    lastFileSize: lastFileSize,
    getTorrentFiles: getTorrentFiles,
  );
}

void main() {
  group('DownloadProgressHandler basics', () {
    test('emits a non-torrent progress update', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(onProgress: emitted.add);
      addTearDown(handler.dispose);

      await handler.handleWorkerProgress({
        'downloadedBytes': 100,
        'fileSize': 1000,
        'speed': 12.5,
        'eta': 30,
        'statusMessage': 'Downloading',
        'supportsResume': false,
      });

      expect(emitted, isNotEmpty);
      final last = emitted.last;
      expect(last.downloadedBytes, 100);
      expect(last.fileSize, 1000);
      expect(last.speed, 12.5);
      expect(last.eta, 30);
      expect(last.cycleState, CycleState.downloading);
      expect(last.supportsResume, isFalse);
      expect(last.fileName, 'file.bin');
    });

    test('cancel token forces paused cycle and paused emission passes through',
        () async {
      final emitted = <DownloadProgress>[];
      final token = CancelToken()..cancel('user');
      final handler = buildHandler(onProgress: emitted.add, cancelToken: token);
      addTearDown(handler.dispose);

      await handler.handleWorkerProgress({
        'downloadedBytes': 10,
        'fileSize': 100,
        'statusMessage': 'Downloading',
      });
      expect(emitted.last.cycleState, CycleState.paused);
    });

    test('emit suppresses non-paused progress when cancelled', () {
      final emitted = <DownloadProgress>[];
      final token = CancelToken()..cancel('user');
      final handler = buildHandler(onProgress: emitted.add, cancelToken: token);
      addTearDown(handler.dispose);

      handler.emit(const DownloadProgress(
        downloadedBytes: 1,
        fileSize: 10,
        speed: 0,
        eta: null,
        cycleState: CycleState.downloading,
      ));
      expect(emitted, isEmpty);

      handler.emit(const DownloadProgress(
        downloadedBytes: 1,
        fileSize: 10,
        speed: 0,
        eta: null,
        cycleState: CycleState.paused,
      ));
      expect(emitted, hasLength(1));
    });

    test('markDone and handleEngineMessage set the finalized flag', () {
      final handler = buildHandler();
      addTearDown(handler.dispose);
      handler.markDone();
      expect(handler.selfActuallyFinalizedForTesting, isTrue);

      final handler2 = buildHandler();
      addTearDown(handler2.dispose);
      handler2.handleEngineMessage(EngineMessageType.done);
      expect(handler2.selfActuallyFinalizedForTesting, isTrue);
      handler2.handleEngineMessage(EngineMessageType.progress);
      expect(handler2.selfActuallyFinalizedForTesting, isTrue);
    });

    test('deriveCycleState delegates to the resolver', () {
      expect(DownloadProgressHandler.deriveCycleState('seeding', false, false),
          CycleState.seeding);
      expect(DownloadProgressHandler.deriveCycleState(null, true, false),
          CycleState.paused);
    });

    test('dispose is idempotent', () {
      final handler = buildHandler();
      handler.dispose();
      handler.dispose();
    });
  });

  group('cycle-state sources and flags', () {
    test('accepts a CycleState instance and a String name', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(onProgress: emitted.add);
      addTearDown(handler.dispose);

      await handler.handleWorkerProgress({
        'downloadedBytes': 1,
        'fileSize': 10,
        'cycleState': CycleState.verifying,
      });
      expect(emitted.last.cycleState, CycleState.verifying);

      await handler.handleWorkerProgress({
        'downloadedBytes': 2,
        'fileSize': 10,
        'cycleState': 'completed',
      });
      expect(emitted.last.cycleState, CycleState.completed);
      expect(handler.selfActuallyFinalizedForTesting, isTrue);
    });

    test('done / isDone / selfActuallyFinalized flags are honored', () async {
      final handler = buildHandler();
      addTearDown(handler.dispose);
      await handler.handleWorkerProgress({
        'downloadedBytes': 1,
        'fileSize': 10,
        'statusMessage': 'Downloading',
        'done': true,
      });
      expect(handler.selfActuallyFinalizedForTesting, isTrue);
    });

    test('pauseReason string and enum are parsed', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(onProgress: emitted.add);
      addTearDown(handler.dispose);

      await handler.handleWorkerProgress({
        'downloadedBytes': 1,
        'fileSize': 10,
        'statusMessage': 'Paused',
        'pauseReason': 'batterySaver',
      });
      expect(emitted.last.pauseReason, PauseReason.batterySaver);

      await handler.handleWorkerProgress({
        'downloadedBytes': 2,
        'fileSize': 10,
        'statusMessage': 'Paused',
        'pauseReason': PauseReason.diskFull,
      });
      expect(emitted.last.pauseReason, PauseReason.diskFull);
    });
  });

  group('chunk details', () {
    test('parses chunkDetails and changes the fingerprint', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(onProgress: emitted.add);
      addTearDown(handler.dispose);

      await handler.handleWorkerProgress({
        'downloadedBytes': 50,
        'fileSize': 100,
        'statusMessage': 'Downloading',
        'totalChunks': 2,
        'completedChunks': 1,
        'chunkDetails': [
          {
            'index': 0,
            'start': 0,
            'end': 49,
            'downloaded': 50,
            'size': 50,
            'ratio': 1.0
          },
          {
            'index': 1,
            'start': 50,
            'end': 99,
            'downloaded': 0,
            'size': 50,
            'ratio': 0.0
          },
        ],
      });

      expect(emitted.last.chunkDetails, isNotNull);
      expect(emitted.last.totalChunks, 2);
      expect(emitted.last.completedChunks, 1);
      expect(handler.chunkFingerprint, isNot(0));
    });

    test('unchanged chunk hash suppresses re-emitting chunk details', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(onProgress: emitted.add);
      addTearDown(handler.dispose);

      final chunks = [
        {
          'index': 0,
          'start': 0,
          'end': 49,
          'downloaded': 50,
          'size': 50,
          'ratio': 1.0
        },
      ];
      await handler.handleWorkerProgress({
        'downloadedBytes': 50,
        'fileSize': 100,
        'statusMessage': 'Downloading',
        'chunkDetails': chunks,
      });
      expect(emitted.last.chunkDetails, isNotNull);

      await handler.handleWorkerProgress({
        'downloadedBytes': 51,
        'fileSize': 100,
        'statusMessage': 'Downloading',
        'chunkDetails': chunks,
      });
      expect(emitted.last.chunkDetails, isNull);
    });
  });

  group('torrent progress', () {
    test('uses totalWanted/totalWantedDone and normalizes files', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(
        onProgress: emitted.add,
        isTorrent: true,
        getTorrentFiles: () => [
          {'name': 'a.bin', 'length': 1000, 'downloadedBytes': 500},
        ],
      );
      addTearDown(handler.dispose);

      await handler.handleWorkerProgress({
        'downloadedBytes': 1,
        'fileSize': 1,
        'totalWanted': 1000,
        'totalWantedDone': 500,
        'statusMessage': 'Downloading',
        'torrentFiles': [
          {'name': 'a.bin', 'length': 1000, 'downloadedBytes': 500},
        ],
      });

      final last = emitted.last;
      expect(last.fileSize, 1000);
      expect(last.downloadedBytes, 500);
      expect(last.torrentFiles, isNotNull);
      expect(last.totalFiles, 1);
      expect(last.completedFiles, 0);
    });

    test('empty-but-invalid torrent files keep prior state', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(onProgress: emitted.add, isTorrent: true);
      addTearDown(handler.dispose);

      await handler.handleWorkerProgress({
        'downloadedBytes': 0,
        'fileSize': 0,
        'totalWanted': 0,
        'statusMessage': 'Downloading',
        'torrentFiles': ['not-a-map'],
      });
      expect(emitted.last.torrentFiles, isNull);
    });

    test(
        'attaches torrentFiles only when downloadedBytes or completion changes',
        () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(onProgress: emitted.add, isTorrent: true);
      addTearDown(handler.dispose);

      // Initial arrival attaches normalized torrentFiles.
      await handler.handleWorkerProgress({
        'downloadedBytes': 500,
        'fileSize': 1000,
        'totalWanted': 1000,
        'totalWantedDone': 500,
        'statusMessage': 'Downloading',
        'torrentFiles': [
          {
            'name': 'a.bin',
            'length': 1000,
            'downloadedBytes': 500,
            'speed': 10.0,
          },
        ],
      });
      expect(emitted, hasLength(1));
      expect(emitted.last.torrentFiles, isNotNull);
      final initialFingerprint = handler.torrentFilesFingerprint;
      expect(initialFingerprint, isNot(0));

      // Subsequent update with identical downloadedBytes & completion
      // (only per-file speed changed) suppresses torrentFiles payload.
      handler.lastProgressEmitTime =
          DateTime.now().subtract(const Duration(milliseconds: 600));
      await handler.handleWorkerProgress({
        'downloadedBytes': 500,
        'fileSize': 1000,
        'totalWanted': 1000,
        'totalWantedDone': 500,
        'statusMessage': 'Downloading',
        'torrentFiles': [
          {
            'name': 'a.bin',
            'length': 1000,
            'downloadedBytes': 500,
            'speed': 99.0,
          },
        ],
      });
      expect(emitted, hasLength(2));
      expect(emitted.last.torrentFiles, isNull);
      expect(handler.torrentFilesFingerprint, equals(initialFingerprint));

      // Subsequent update omitting torrentFiles also keeps torrentFiles null.
      handler.lastProgressEmitTime =
          DateTime.now().subtract(const Duration(milliseconds: 600));
      await handler.handleWorkerProgress({
        'downloadedBytes': 500,
        'fileSize': 1000,
        'totalWanted': 1000,
        'totalWantedDone': 500,
        'statusMessage': 'Downloading',
      });
      expect(emitted, hasLength(3));
      expect(emitted.last.torrentFiles, isNull);

      // Changing downloadedBytes updates fingerprint and re-attaches files.
      handler.lastProgressEmitTime =
          DateTime.now().subtract(const Duration(milliseconds: 600));
      await handler.handleWorkerProgress({
        'downloadedBytes': 1000,
        'fileSize': 1000,
        'totalWanted': 1000,
        'totalWantedDone': 1000,
        'statusMessage': 'Downloading',
        'torrentFiles': [
          {
            'name': 'a.bin',
            'length': 1000,
            'downloadedBytes': 1000,
            'progressEstimated': true,
          },
        ],
      });
      expect(emitted, hasLength(4));
      expect(emitted.last.torrentFiles, isNotNull);
      expect(emitted.last.torrentFiles!.first['downloadedBytes'], 1000);
      expect(emitted.last.torrentFiles!.first['isComplete'], isFalse);
      final estimatedFingerprint = handler.torrentFilesFingerprint;
      expect(estimatedFingerprint, isNot(initialFingerprint));

      // Changing completion status alone (same downloadedBytes=1000) updates
      // fingerprint and re-attaches files.
      handler.lastProgressEmitTime =
          DateTime.now().subtract(const Duration(milliseconds: 600));
      await handler.handleWorkerProgress({
        'downloadedBytes': 1000,
        'fileSize': 1000,
        'totalWanted': 1000,
        'totalWantedDone': 1000,
        'statusMessage': 'Downloading',
        'torrentFiles': [
          {
            'name': 'a.bin',
            'length': 1000,
            'downloadedBytes': 1000,
            'progressEstimated': false,
          },
        ],
      });
      expect(emitted, hasLength(5));
      expect(emitted.last.torrentFiles, isNotNull);
      expect(emitted.last.torrentFiles!.first['isComplete'], isTrue);
      expect(handler.torrentFilesFingerprint, isNot(estimatedFingerprint));
    });

    test('file count change within throttle window forces immediate emit', () {
      fakeAsync((async) {
        final emitted = <DownloadProgress>[];
        final handler = buildHandler(onProgress: emitted.add, isTorrent: true);

        handler.handleWorkerProgress({
          'downloadedBytes': 0,
          'fileSize': 1000,
          'totalWanted': 1000,
          'totalWantedDone': 0,
          'statusMessage': 'Downloading',
          'torrentFiles': [
            {'name': 'a.bin', 'length': 1000, 'downloadedBytes': 0},
          ],
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(1));
        expect(emitted.last.torrentFiles, hasLength(1));

        // 100ms later (inside 500ms torrent throttle window), adding a file
        // changes file count -> substantial delta emits immediately.
        async.elapse(const Duration(milliseconds: 100));
        handler.handleWorkerProgress({
          'downloadedBytes': 0,
          'fileSize': 1000,
          'totalWanted': 1000,
          'totalWantedDone': 0,
          'statusMessage': 'Downloading',
          'torrentFiles': [
            {'name': 'a.bin', 'length': 500, 'downloadedBytes': 0},
            {'name': 'b.bin', 'length': 500, 'downloadedBytes': 0},
          ],
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(2));
        expect(emitted.last.torrentFiles, hasLength(2));

        handler.dispose();
      });
    });
  });

  group('throttling', () {
    test(
        'throttled torrentFiles update is not lost when overwritten before timer flushes',
        () {
      fakeAsync((async) {
        final emitted = <DownloadProgress>[];
        final handler = buildHandler(onProgress: emitted.add, isTorrent: true);

        // T=0: immediate initial emission.
        handler.handleWorkerProgress({
          'downloadedBytes': 0,
          'fileSize': 2000,
          'totalWanted': 2000,
          'totalWantedDone': 0,
          'statusMessage': 'Downloading',
          'torrentFiles': [
            {'name': 'a.bin', 'length': 2000, 'downloadedBytes': 0},
          ],
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(1));
        expect(emitted.last.torrentFiles!.first['downloadedBytes'], 0);

        // T=100ms: small downloadedBytes change is throttled into _pendingProgress.
        async.elapse(const Duration(milliseconds: 100));
        handler.handleWorkerProgress({
          'downloadedBytes': 100,
          'fileSize': 2000,
          'totalWanted': 2000,
          'totalWantedDone': 100,
          'statusMessage': 'Downloading',
          'torrentFiles': [
            {'name': 'a.bin', 'length': 2000, 'downloadedBytes': 100},
          ],
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(1));

        // T=200ms: another throttled update with identical file bytes overwrites
        // _pendingProgress; unemitted torrentFiles must still be preserved.
        async.elapse(const Duration(milliseconds: 100));
        handler.handleWorkerProgress({
          'downloadedBytes': 100,
          'fileSize': 2000,
          'totalWanted': 2000,
          'totalWantedDone': 100,
          'statusMessage': 'Downloading',
          'torrentFiles': [
            {'name': 'a.bin', 'length': 2000, 'downloadedBytes': 100},
          ],
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(1));

        // T=600ms: throttle timer flushes _pendingProgress WITH torrentFiles.
        async.elapse(const Duration(milliseconds: 550));
        async.flushMicrotasks();
        expect(emitted, hasLength(2));
        expect(emitted.last.torrentFiles, isNotNull);
        expect(emitted.last.torrentFiles!.first['downloadedBytes'], 100);

        // T=1200ms: unchanged update after flush now emits null torrentFiles.
        handler.lastProgressEmitTime =
            DateTime.now().subtract(const Duration(milliseconds: 600));
        handler.handleWorkerProgress({
          'downloadedBytes': 100,
          'fileSize': 2000,
          'totalWanted': 2000,
          'totalWantedDone': 100,
          'statusMessage': 'Downloading',
          'torrentFiles': [
            {'name': 'a.bin', 'length': 2000, 'downloadedBytes': 100},
          ],
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(3));
        expect(emitted.last.torrentFiles, isNull);

        handler.dispose();
      });
    });

    test(
        'throttled chunkDetails update is not lost when overwritten before timer flushes',
        () {
      fakeAsync((async) {
        final emitted = <DownloadProgress>[];
        final handler =
            buildHandler(onProgress: emitted.add, interval: () => 1000);

        handler.handleWorkerProgress({
          'downloadedBytes': 10,
          'fileSize': 100,
          'statusMessage': 'Downloading',
          'chunkDetails': [
            {'index': 0, 'start': 0, 'end': 99, 'downloaded': 10, 'size': 100},
          ],
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(1));
        expect(emitted.last.chunkDetails, isNotNull);

        async.elapse(const Duration(milliseconds: 100));
        handler.handleWorkerProgress({
          'downloadedBytes': 20,
          'fileSize': 100,
          'statusMessage': 'Downloading',
          'chunkDetails': [
            {'index': 0, 'start': 0, 'end': 99, 'downloaded': 20, 'size': 100},
          ],
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(1));

        async.elapse(const Duration(milliseconds: 100));
        handler.handleWorkerProgress({
          'downloadedBytes': 20,
          'fileSize': 100,
          'statusMessage': 'Downloading',
          'chunkDetails': [
            {'index': 0, 'start': 0, 'end': 99, 'downloaded': 20, 'size': 100},
          ],
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(1));

        async.elapse(const Duration(milliseconds: 1050));
        async.flushMicrotasks();
        expect(emitted, hasLength(2));
        expect(emitted.last.chunkDetails, isNotNull);
        expect(emitted.last.chunkDetails!.first.downloaded, 20);

        handler.lastProgressEmitTime =
            DateTime.now().subtract(const Duration(milliseconds: 1100));
        handler.handleWorkerProgress({
          'downloadedBytes': 20,
          'fileSize': 100,
          'statusMessage': 'Downloading',
          'chunkDetails': [
            {'index': 0, 'start': 0, 'end': 99, 'downloaded': 20, 'size': 100},
          ],
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(3));
        expect(emitted.last.chunkDetails, isNull);

        handler.dispose();
      });
    });
    test('pending progress is emitted on dispose', () async {
      final emitted = <DownloadProgress>[];
      final handler =
          buildHandler(onProgress: emitted.add, interval: () => 100000);
      await handler.handleWorkerProgress({
        'downloadedBytes': 100,
        'fileSize': 1000,
        'statusMessage': 'Downloading',
      });
      expect(emitted, hasLength(1));

      await handler.handleWorkerProgress({
        'downloadedBytes': 200,
        'fileSize': 1000,
        'statusMessage': 'Downloading',
      });
      expect(emitted, hasLength(1), reason: 'throttled');

      handler.dispose();
      expect(emitted, hasLength(2));
      expect(emitted.last.downloadedBytes, 200);
    });

    test('throttle timer eventually flushes the pending progress', () {
      fakeAsync((async) {
        final emitted = <DownloadProgress>[];
        final handler =
            buildHandler(onProgress: emitted.add, interval: () => 1000);

        handler.handleWorkerProgress({
          'downloadedBytes': 100,
          'fileSize': 1000,
          'statusMessage': 'Downloading',
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(1));

        handler.handleWorkerProgress({
          'downloadedBytes': 200,
          'fileSize': 1000,
          'statusMessage': 'Downloading',
        });
        async.flushMicrotasks();
        expect(emitted, hasLength(1));

        async.elapse(const Duration(milliseconds: 1100));
        async.flushMicrotasks();
        expect(emitted, hasLength(2));
        expect(emitted.last.downloadedBytes, 200);
        handler.dispose();
      });
    });
  });

  group('URL expiration', () {
    test('first two expirations are recoverable, third is terminal', () {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(onProgress: emitted.add);
      addTearDown(handler.dispose);

      handler.handleUrlExpired();
      expect(handler.urlExpireCountForTesting, 1);
      handler.handleUrlExpired();
      expect(handler.urlExpireCountForTesting, 2);

      expect(() => handler.handleUrlExpired(),
          throwsA(isA<DownloadIntegrityException>()));
      expect(emitted.last.cycleState, CycleState.failed);
    });

    test('a stale window resets the counter', () {
      final handler = buildHandler();
      addTearDown(handler.dispose);
      handler.urlExpireCountForTesting = 2;
      handler.urlExpireWindowStartForTesting =
          DateTime.now().subtract(const Duration(minutes: 10));
      handler.handleUrlExpired();
      expect(handler.urlExpireCountForTesting, 1);
    });
  });

  group('YouTube counterpart coordination', () {
    test('counterpart wait exceeding the budget emits updatingLinks', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(
        onProgress: emitted.add,
        ytStreamKind: YtStreamKind.video,
        ytCounterpartSize: 100,
        ytCounterpartDownloadedBytes: 0,
      );
      addTearDown(handler.dispose);
      handler.counterpartWaitStartForTesting =
          DateTime.now().subtract(const Duration(minutes: 6));

      await expectLater(
        handler.handleWorkerProgress(
          {
            'downloadedBytes': 10,
            'fileSize': 100,
            'statusMessage': 'Downloading',
          },
          isCounterpartUnregistered: true,
        ),
        throwsA(isA<UrlExpiredException>()),
      );
      expect(
          emitted.any((p) => p.cycleState == CycleState.updatingLinks), isTrue);
    });

    test('counterpart done with self done transitions to merging', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(
        onProgress: emitted.add,
        ytStreamKind: YtStreamKind.video,
        lastDownloadedBytes: 100,
        lastFileSize: 100,
      );
      addTearDown(handler.dispose);

      await handler.handleWorkerProgress(
        {
          'downloadedBytes': 100,
          'fileSize': 100,
          'ytCounterpartSize': 100,
          'ytCounterpartDownloadedBytes': 100,
          'statusMessage': 'Downloading',
        },
        isCounterpartUnregistered: true,
      );
      expect(emitted.last.cycleState, CycleState.merging);
    });

    test('completion gate blocks completion until counterpart is done',
        () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(
        onProgress: emitted.add,
        ytStreamKind: YtStreamKind.video,
      );
      addTearDown(handler.dispose);

      await handler.handleWorkerProgress({
        'downloadedBytes': 100,
        'fileSize': 100,
        'cycleState': 'completed',
        'ytCounterpartSize': 100,
        'ytCounterpartDownloadedBytes': 50,
      });
      expect(emitted.last.cycleState, isNot(CycleState.completed));
    });

    test('counterpart override from live byte maps is applied', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(onProgress: emitted.add);
      addTearDown(handler.dispose);

      final taskIds = TimestampedLruMap<String, String>()..['task-1'] = 'cp-1';
      final live = TimestampedLruMap<String, int>()..['cp-1'] = 42;

      await handler.handleProgress(
        {
          'downloadedBytes': 10,
          'fileSize': 100,
          'statusMessage': 'Downloading'
        },
        ytCounterpartTaskIds: taskIds,
        ytLiveBytes: live,
      );
      expect(emitted.last.ytCounterpartDownloadedBytes, 42);
    });
  });

  group('adaptive threads', () {
    test('records a speed sample when enabled', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(onProgress: emitted.add);
      addTearDown(handler.dispose);
      final engine = HttpDownloadEngine();

      await handler.handleWorkerProgress(
        {
          'downloadedBytes': 100,
          'fileSize': 1000,
          'speed': 5.0,
          'statusMessage': 'Downloading',
        },
        adaptiveThreads: true,
        effectiveThreadCount: 4,
        httpEngine: engine,
      );
      expect(emitted, isNotEmpty);
    });
  });

  group('disposed guard', () {
    test('post-dispose worker progress is dropped', () async {
      final emitted = <DownloadProgress>[];
      final handler = buildHandler(onProgress: emitted.add);
      handler.dispose();
      await handler.handleWorkerProgress({
        'downloadedBytes': 1,
        'fileSize': 10,
        'statusMessage': 'Downloading',
      });
      expect(emitted, isEmpty);
    });
  });
}
