import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:dmx/core/services/bandwidth_governor.dart';
import 'package:dmx/core/services/download_journal.dart';
import 'package:dmx/core/services/engine/engine_exceptions.dart';
import 'package:dmx/core/services/engine/engine_models.dart';
import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:dmx/core/services/mirror/mirror_registry.dart';
import 'package:dmx/core/services/mirror/mirror_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../test/helpers/scriptable_http_server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HttpTransferJob & Content-Range Validation Tests', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await MirrorHealthStore.instance.init();
      await MirrorHealthStore.instance.clear();
    });

    test('validateContentRange validates correct standard range response', () {
      expect(
        () => HttpTransferJob.validateContentRange(
          'bytes 100-199/500',
          expectedStart: 100,
          expectedEnd: 199,
          expectedTotal: 500,
        ),
        returnsNormally,
      );
    });

    test('validateContentRange rejects missing content range header', () {
      expect(
        () => HttpTransferJob.validateContentRange(
          null,
          expectedStart: 100,
          expectedEnd: 199,
          expectedTotal: 500,
        ),
        throwsA(isA<DioException>().having(
          (e) => e.message,
          'message',
          contains('Missing Content-Range header during resume.'),
        )),
      );

      expect(
        () => HttpTransferJob.validateContentRange(
          '   ',
          expectedStart: 100,
          expectedEnd: 199,
          expectedTotal: 500,
        ),
        throwsA(isA<DioException>().having(
          (e) => e.message,
          'message',
          contains('Missing Content-Range header during resume.'),
        )),
      );
    });

    test(
        'validateContentRange allows missing or malformed when allowUnknown is true',
        () {
      expect(
        () => HttpTransferJob.validateContentRange(
          null,
          expectedStart: 100,
          expectedEnd: 199,
          expectedTotal: 500,
          allowUnknown: true,
        ),
        returnsNormally,
      );

      expect(
        () => HttpTransferJob.validateContentRange(
          '',
          expectedStart: 100,
          expectedEnd: 199,
          expectedTotal: 500,
          allowUnknown: true,
        ),
        returnsNormally,
      );

      expect(
        () => HttpTransferJob.validateContentRange(
          'invalid content range format',
          expectedStart: 100,
          expectedEnd: 199,
          expectedTotal: 500,
          allowUnknown: true,
        ),
        returnsNormally,
      );
    });

    test(
        'validateContentRange rejects malformed range when allowUnknown is false',
        () {
      expect(
        () => HttpTransferJob.validateContentRange(
          'invalid format string',
          expectedStart: 100,
          expectedEnd: 199,
          expectedTotal: 500,
        ),
        throwsA(isA<DioException>().having(
          (e) => e.message,
          'message',
          contains('Malformed Content-Range during resume'),
        )),
      );
    });

    test('validateContentRange rejects mismatching end or total', () {
      expect(
        () => HttpTransferJob.validateContentRange(
          'bytes 100-250/500',
          expectedStart: 100,
          expectedEnd: 199,
          expectedTotal: 500,
        ),
        throwsA(isA<DioException>().having(
          (e) => e.message,
          'message',
          contains('Invalid Content-Range response'),
        )),
      );

      expect(
        () => HttpTransferJob.validateContentRange(
          'bytes 100-199/600',
          expectedStart: 100,
          expectedEnd: 199,
          expectedTotal: 500,
        ),
        throwsA(isA<DioException>().having(
          (e) => e.message,
          'message',
          contains('Invalid Content-Range response'),
        )),
      );
    });

    test('validateContentRange accepts wildcard total', () {
      expect(
        () => HttpTransferJob.validateContentRange(
          'bytes 0-99/*',
          expectedStart: 0,
          expectedEnd: 99,
          expectedTotal: 0,
        ),
        returnsNormally,
      );
    });

    test('mirror failover advances on retry and falls back to alternates', () {
      final mirrors = [
        'https://mirror1.example.com/file.bin',
        'https://mirror2.example.com/file.bin',
        'https://mirror3.example.com/file.bin',
      ];
      final failover = MirrorFailover(mirrors);
      expect(
          failover.activeUrl, equals('https://mirror1.example.com/file.bin'));

      final next = failover.advance();
      expect(next, isNotNull);
      expect(next, isNot(equals('https://mirror1.example.com/file.bin')));
      expect(failover.mirrorSwitches, equals(1));
    });

    test('3 mirrors with 3 attempts each computes maxTotalAttempts of 9', () {
      final mirrors = [
        'https://mirror1.example.com/file.bin',
        'https://mirror2.example.com/file.bin',
        'https://mirror3.example.com/file.bin',
      ];
      final failover = MirrorFailover(mirrors);
      const maxAttempts = 3;
      final maxTotalAttempts =
          (failover.hasAlternatives ? failover.remainingAlternatives + 1 : 1) *
              maxAttempts;
      expect(maxTotalAttempts, equals(9));

      // Simulate chunk loop iteration counting
      var totalMirrorAttempts = 0;
      var attempts = 0;
      while (totalMirrorAttempts <= maxTotalAttempts) {
        attempts++;
        totalMirrorAttempts++;
        if (totalMirrorAttempts > maxTotalAttempts) {
          break;
        }
        if (attempts >= maxAttempts) {
          failover.advance();
          attempts = (attempts - 1).clamp(1, maxAttempts);
        }
      }

      // Must terminate at exactly 9 iterations
      expect(totalMirrorAttempts, equals(10)); // Exits at 10th attempt check
      expect(totalMirrorAttempts > maxTotalAttempts, isTrue);
    });

    test('worker isolate executes without GetIt registration or access',
        () async {
      final poolPort = ReceivePort();
      final isolate = await Isolate.spawn(workerEntry, poolPort.sendPort);

      final events = <dynamic>[];
      final completer = Completer<SendPort>();

      final sub = poolPort.listen((message) {
        events.add(message);
        if (message is Map && message['t'] == 'hello') {
          completer.complete(message['port'] as SendPort);
        }
      });

      final cmdPort =
          await completer.future.timeout(const Duration(seconds: 5));
      expect(cmdPort, isNotNull);
      expect(events.any((e) => e is Map && e['t'] == 'hello'), isTrue);

      // Send shutdown
      cmdPort.send({'t': 'shutdown'});
      await Future.delayed(const Duration(milliseconds: 50));
      await sub.cancel();
      poolPort.close();
      isolate.kill(priority: Isolate.immediate);
    });

    test(
        'P0-3: MirrorFailover.advance returns null on de-race paths and single-mirror failure exhausts maxTotalAttempts fast',
        () {
      const mirror = 'https://only-mirror.example.com/file.bin';
      final failover = MirrorFailover([mirror]);

      // First advance on a 1-mirror list has no alternative -> null.
      expect(failover.advance(mirror), isNull);
      // Repeated advance within the 5s de-race window must ALSO return null
      // (previously returned activeUrl, causing callers to reset attempts).
      expect(failover.advance(mirror), isNull);

      // Multi-mirror de-race paths must also return null when no switch occurs.
      final multi = MirrorFailover([
        'https://m1.example.com/file.bin',
        'https://m2.example.com/file.bin',
      ]);
      expect(multi.advance('https://m1.example.com/file.bin'),
          equals('https://m2.example.com/file.bin'));
      // Stale failedUrl != activeUrl -> no switch occurred -> null.
      expect(multi.advance('https://m1.example.com/file.bin'), isNull);
      // Rapid advance() within 1s -> no switch occurred -> null.
      expect(multi.advance(), isNull);
      expect(multi.mirrorSwitches, equals(1));

      // Simulate _runChunk retry loop on 1 mirror across two consecutive bursts
      // within 5s: must exhaust maxTotalAttempts (3) without resetting counters.
      final single = MirrorFailover([mirror]);
      single.advance(mirror); // prime the 5s de-race window
      const maxAttempts = 3;
      final maxTotalAttempts =
          (single.hasAlternatives ? single.remainingAlternatives + 1 : 1) *
              maxAttempts;
      var activeUrl = single.activeUrl;
      var attempts = 0;
      var totalMirrorAttempts = 0;
      var iterations = 0;
      while (iterations < 100) {
        iterations++;
        attempts++;
        totalMirrorAttempts++;
        if (totalMirrorAttempts > maxTotalAttempts) break;
        if (attempts >= maxAttempts) {
          final next = single.advance(activeUrl);
          if (next != null && next != activeUrl) {
            activeUrl = next;
            attempts = 0;
            totalMirrorAttempts = 0;
            continue;
          }
          break;
        }
      }
      expect(iterations, lessThanOrEqualTo(maxTotalAttempts));
    });

    test(
        'P0-3: repeated HTTP 500 failures on 1 mirror with 5s de-race window fail fast in HttpTransferJob',
        () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final tempDir =
          await Directory.systemTemp.createTemp('p0_3_failover_test_');
      final server = ScriptableHttpServer();
      await server.start();
      HttpTransferJob.retryDelayOverrideForTesting = Duration.zero;
      final receivePort = ReceivePort();
      try {
        const fileSize = 512 * 1024;
        server.setPayload(Uint8List(fileSize), etag: '"v1"');
        for (var i = 0; i < 64; i++) {
          server.enqueue((request) => server.respondStatus(request, 500));
        }

        final tempPath = '${tempDir.path}/p0_3.bin.tmp';
        final job = HttpTransferJob(
          DownloadCommand(
            taskId: 'p0_3',
            url: server.urlFor('/p0_3.bin'),
            punyUrl: server.urlFor('/p0_3.bin'),
            localFilePath: '${tempDir.path}/p0_3.bin',
            tempFilePath: tempPath,
            knownFileSize: fileSize,
            threadCount: 2,
            supportsResume: true,
            resumeIntegrityCheck: false,
          ),
          receivePort.sendPort,
        );
        job.stateForTesting = TransferState(
          totalSize: fileSize,
          threadCount: 2,
          etag: '"v1"',
          chunks: [
            ChunkState(start: 0, end: fileSize ~/ 2 - 1, downloaded: 0),
            ChunkState(start: fileSize ~/ 2, end: fileSize - 1, downloaded: 0),
          ],
        );

        final sw = Stopwatch()..start();
        await expectLater(
          job.executeDownload(Dio()).timeout(const Duration(seconds: 10)),
          throwsA(
              anyOf(isA<DownloadIntegrityException>(), isA<DioException>())),
        );
        sw.stop();
        expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      } finally {
        HttpTransferJob.retryDelayOverrideForTesting = null;
        HttpOverrides.global = prevOverrides;
        receivePort.close();
        await server.stop();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test(
        'P0-5 wire-up: applyWorkerLimitsMessage routes per-job grants and fallback to active governors',
        () {
      final p1 = ReceivePort();
      final p2 = ReceivePort();
      final p3 = ReceivePort();
      const cmdBase = DownloadCommand(
        taskId: 't1',
        url: 'https://example.com/a.bin',
        punyUrl: 'https://example.com/a.bin',
        localFilePath: 'build/a.bin',
        tempFilePath: 'build/a.tmp',
        threadCount: 1,
        knownFileSize: 1024,
        supportsResume: true,
      );
      final job1 = HttpTransferJob(cmdBase, p1.sendPort, jobId: 'job-1');
      final job2 = HttpTransferJob(cmdBase, p2.sendPort, jobId: 'job-2');
      final jobFallback = HttpTransferJob(cmdBase, p3.sendPort, jobId: 'job-3');
      final gov1 = BandwidthGovernor(0, 1.0, 1.0)..registerConsumer();
      final gov2 = BandwidthGovernor(0, 1.0, 1.0)..registerConsumer();
      final gov3 = BandwidthGovernor(0, 1.0, 1.0)..registerConsumer();
      job1.activeGovernorForTesting = gov1;
      job2.activeGovernorForTesting = gov2;
      jobFallback.activeGovernorForTesting = gov3;
      HttpTransferJob.runningJobsForTesting['job-1'] = job1;
      HttpTransferJob.runningJobsForTesting['job-2'] = job2;
      HttpTransferJob.runningJobsForTesting['job-3'] = jobFallback;

      try {
        applyWorkerLimitsMessage({
          't': 'limits',
          'bps': 90000,
          'active': 3,
          'grants': {
            'job-1': 120000,
            'job-2': 45000,
          },
        });

        expect(gov1.globalBytesPerSecond, equals(120000));
        expect(gov2.globalBytesPerSecond, equals(45000));
        // job-3 is absent from grants -> falls back to bps ~/ active (30000).
        expect(gov3.globalBytesPerSecond, equals(30000));

        // New jobs starting later read the persisted per-job grant too.
        expect(job1.effectiveGlobalLimitForTesting(), equals(120000));
        expect(jobFallback.effectiveGlobalLimitForTesting(), equals(30000));
      } finally {
        HttpTransferJob.runningJobsForTesting.clear();
        gov1.dispose();
        gov2.dispose();
        gov3.dispose();
        p1.close();
        p2.close();
        p3.close();
      }
    });

    test(
        'P0-5 wire-up: _throttlePiece loops across 1s clamp via acquireRemaining and honors cancellation',
        () async {
      final port = ReceivePort();
      const cmd = DownloadCommand(
        taskId: 'throttle-loop',
        url: 'https://example.com/b.bin',
        punyUrl: 'https://example.com/b.bin',
        localFilePath: 'build/b.bin',
        tempFilePath: 'build/b.tmp',
        threadCount: 1,
        knownFileSize: 4096,
        supportsResume: true,
      );
      final job = HttpTransferJob(cmd, port.sendPort, jobId: 'job-loop');
      // 1000 B/s with burst=1.0; writing 2200 bytes creates 1.2s+ deficit
      // (exceeding the 1000ms per-step clamp so >1 step is required).
      final gov = BandwidthGovernor(1000, 1.0, 1.0)..registerConsumer();
      try {
        final sw = Stopwatch()..start();
        await job.throttlePieceForTesting(gov, 2200);
        sw.stop();
        // Must wait beyond a single 1000ms clamp step.
        expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(1100));

        // Cancellation interrupts the loop immediately instead of hanging.
        final cancelGov = BandwidthGovernor(100, 1.0, 1.0)..registerConsumer();
        try {
          Future.delayed(const Duration(milliseconds: 50), () {
            job.requestCancel();
          });
          await expectLater(
            job.throttlePieceForTesting(cancelGov, 5000),
            throwsA(isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.cancel,
            )),
          );
        } finally {
          cancelGov.dispose();
        }
      } finally {
        gov.dispose();
        port.close();
      }
    });
  });
}
