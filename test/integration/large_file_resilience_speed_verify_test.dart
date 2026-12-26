import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dmx/core/services/checksum_service.dart';
import 'package:dmx/core/services/download_journal.dart';
import 'package:dmx/core/services/engine/engine_models.dart';
import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:flutter_test/flutter_test.dart';

/// Deterministic, position-dependent payload generator.
/// Any 1-byte offset shift, gap, overlap, or wrong-file write immediately
/// changes the SHA-256 digest.
Uint8List _generatePayload(int size, {int seed = 131}) {
  final data = Uint8List(size);
  for (var i = 0; i < size; i++) {
    data[i] = ((i * seed) ^ (i >> 8) ^ (i >> 16)) & 0xFF;
  }
  return data;
}

/// Real local HTTP server supporting Range requests, multiple valid/invalid
/// routes, optional bandwidth pacing, and simulated mid-transfer stalls.
class _StressHttpServer {
  final Uint8List validPayload;
  final Uint8List wrongContentPayload;
  final String validEtag = '"stress-valid-etag-v1"';

  HttpServer? _server;
  int? bytesPerSecondLimit;
  bool stallTransfers = false;

  _StressHttpServer({
    required this.validPayload,
    Uint8List? wrongContentPayload,
  }) : wrongContentPayload = wrongContentPayload ??
            _generatePayload(validPayload.length, seed: 251);

  int get port => _server!.port;

  String url(String path) => 'http://127.0.0.1:$port$path';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handleRequest);
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final path = req.uri.path;
    try {
      if (path == '/bad-404') {
        req.response.statusCode = HttpStatus.notFound;
        req.response.write('Not Found');
        await req.response.close();
        return;
      }
      if (path == '/bad-503') {
        req.response.statusCode = HttpStatus.serviceUnavailable;
        req.response.write('Service Temporarily Unavailable');
        await req.response.close();
        return;
      }
      if (path == '/bad-html') {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set('Content-Type', 'text/html; charset=utf-8');
        const body = '<html><body><h1>Link Expired - Please Login</h1></body></html>';
        req.response.headers.set('Content-Length', '${body.length}');
        req.response.write(body);
        await req.response.close();
        return;
      }
      if (path == '/wrong-size') {
        final small = _generatePayload(validPayload.length ~/ 2, seed: 77);
        await _serveBytes(req, small, etag: '"wrong-size-etag"');
        return;
      }
      if (path == '/wrong-content') {
        await _serveBytes(
          req,
          wrongContentPayload,
          etag: '"wrong-content-etag"',
        );
        return;
      }
      // All /v1/*, /v2/*, /v3/*, /valid/* routes serve the exact same valid file
      await _serveBytes(req, validPayload, etag: validEtag);
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _serveBytes(
    HttpRequest req,
    Uint8List payload, {
    required String etag,
  }) async {
    final total = payload.length;
    final range = req.headers.value('range');
    var start = 0;
    var end = total - 1;
    var isPartial = false;

    if (range != null && range.startsWith('bytes=')) {
      final parts = range.substring(6).split('-');
      start = int.parse(parts[0]);
      if (parts.length > 1 && parts[1].isNotEmpty) {
        end = int.parse(parts[1]);
      }
      if (end >= total) end = total - 1;
      isPartial = true;
    }

    final length = end - start + 1;
    req.response.statusCode =
        isPartial ? HttpStatus.partialContent : HttpStatus.ok;
    req.response.headers.set('Accept-Ranges', 'bytes');
    req.response.headers.set('Content-Type', 'application/octet-stream');
    req.response.headers.set('ETag', etag);
    req.response.headers.set('Content-Length', '$length');
    if (isPartial) {
      req.response.headers.set('Content-Range', 'bytes $start-$end/$total');
    }

    if (req.method == 'HEAD') {
      await req.response.close();
      return;
    }

    const chunkSize = 64 * 1024;
    var cursor = start;
    final sw = Stopwatch()..start();
    var sentThisReq = 0;

    while (cursor <= end) {
      while (stallTransfers) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final nextEnd = (cursor + chunkSize - 1).clamp(cursor, end);
      final slice = Uint8List.sublistView(payload, cursor, nextEnd + 1);
      req.response.add(slice);
      await req.response.flush();
      final sliceLen = slice.length;
      cursor = nextEnd + 1;
      sentThisReq += sliceLen;

      final limit = bytesPerSecondLimit;
      if (limit != null && limit > 0) {
        final expectedMs = (sentThisReq * 1000.0) / limit;
        final actualMs = sw.elapsedMilliseconds.toDouble();
        if (expectedMs > actualMs) {
          await Future<void>.delayed(
            Duration(milliseconds: (expectedMs - actualMs).round()),
          );
        }
      }
    }
    await req.response.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  group('Large-File Resilience, Link Update Recovery, Speed & Verification E2E',
      () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('xdm_large_stress_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      '32 MB multi-threaded download with 5 pause/resume cycles completes with exact SHA-256 and post-download verification',
      () async {
        const totalSize = 32 * 1024 * 1024; // 32 MB
        final payload = _generatePayload(totalSize, seed: 131);
        final expectedSha = sha256.convert(payload).toString();

        final server = _StressHttpServer(validPayload: payload);
        // Pace at ~2.5 MB/s per connection so pause triggers reliably mid-stream
        server.bytesPerSecondLimit = 2500 * 1024;
        await server.start();

        final targetPath = '${tempDir.path}/large_32mb.bin';
        final tempPath = '$targetPath.tmp';
        final url = server.url('/v1/large_32mb.bin');
        const taskId = 'stress-32mb-pause-resume';

        final pauseTargets = <int>[
          (totalSize * 0.15).round(),
          (totalSize * 0.35).round(),
          (totalSize * 0.55).round(),
          (totalSize * 0.75).round(),
          (totalSize * 0.90).round(),
        ];

        var sawVerifyingMessage = false;
        var pauseCount = 0;

        try {
          // Run 5 pause/resume cycles
          for (final targetBytes in pauseTargets) {
            final rp = ReceivePort();
            final job = HttpTransferJob(
              DownloadCommand(
                taskId: taskId,
                url: url,
                punyUrl: url,
                localFilePath: targetPath,
                tempFilePath: tempPath,
                knownFileSize: totalSize,
                threadCount: 8,
                supportsResume: true,
              ),
              rp.sendPort,
            );

            var cancelIssued = false;
            final sub = rp.listen((msg) {
              if (msg is Map && msg['type'] == 'progress') {
                final data = msg['data'] as Map? ?? const {};
                final dl = (data['downloadedBytes'] as num?)?.toInt() ?? 0;
                if (!cancelIssued && dl >= targetBytes) {
                  cancelIssued = true;
                  pauseCount++;
                  job.requestCancel();
                }
              }
            });

            try {
              await job.run();
            } on DioException catch (e) {
              if (e.type != DioExceptionType.cancel) rethrow;
            }
            await sub.cancel();
            rp.close();

            // Verify durable state exists and did NOT finalize prematurely
            final saved = await StateStore.load(tempPath, taskId: taskId);
            expect(saved, isNotNull,
                reason: 'State must persist after pause #$pauseCount');
            expect(saved!.downloadedBytes, greaterThan(0));
            expect(await File(targetPath).exists(), isFalse);
          }

          // Final resume to 100% completion (unthrottled for speed)
          server.bytesPerSecondLimit = null;
          final rp = ReceivePort();
          final finalJob = HttpTransferJob(
            DownloadCommand(
              taskId: taskId,
              url: url,
              punyUrl: url,
              localFilePath: targetPath,
              tempFilePath: tempPath,
              knownFileSize: totalSize,
              threadCount: 8,
              supportsResume: true,
            ),
            rp.sendPort,
          );
          final sub = rp.listen((msg) {
            if (msg is Map && msg['type'] == 'progress') {
              final data = msg['data'] as Map? ?? const {};
              final sm = data['statusMessage'] as String?;
              if (sm != null && sm.toLowerCase().contains('verifying')) {
                sawVerifyingMessage = true;
              }
            }
          });

          await finalJob.run();
          await sub.cancel();
          rp.close();
        } finally {
          await server.stop();
        }

        expect(pauseCount, equals(5));
        expect(sawVerifyingMessage, isTrue,
            reason: 'Post-download integrity verification phase must run');
        final outFile = File(targetPath);
        expect(await outFile.exists(), isTrue);
        expect(await outFile.length(), equals(totalSize));

        final actualSha = await ChecksumService.sha256File(targetPath);
        expect(actualSha, equals(expectedSha),
            reason: '32 MB file after 5 pause/resumes must match SHA-256 100%');
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      '24 MB download survives repeated mid-download link updates AND 6 broken/wrong links without hanging or corrupting data',
      () async {
        const totalSize = 24 * 1024 * 1024; // 24 MB
        final payload = _generatePayload(totalSize, seed: 173);
        final expectedSha = sha256.convert(payload).toString();

        final server = _StressHttpServer(validPayload: payload);
        server.bytesPerSecondLimit = 2500 * 1024;
        await server.start();

        // Bind & immediately close a socket to guarantee a refused/dead port
        final deadSocket = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final deadPort = deadSocket.port;
        await deadSocket.close(force: true);

        final targetPath = '${tempDir.path}/link_update_24mb.bin';
        final tempPath = '$targetPath.tmp';
        const taskId = 'stress-24mb-link-update';

        Future<void> runUntilBytes(String url, int stopAtBytes) async {
          final rp = ReceivePort();
          final job = HttpTransferJob(
            DownloadCommand(
              taskId: taskId,
              url: url,
              punyUrl: url,
              localFilePath: targetPath,
              tempFilePath: tempPath,
              knownFileSize: totalSize,
              threadCount: 8,
              supportsResume: true,
            ),
            rp.sendPort,
          );
          var cancelled = false;
          final sub = rp.listen((msg) {
            if (msg is Map && msg['type'] == 'progress') {
              final data = msg['data'] as Map? ?? const {};
              final dl = (data['downloadedBytes'] as num?)?.toInt() ?? 0;
              if (!cancelled && dl >= stopAtBytes) {
                cancelled = true;
                job.requestCancel();
              }
            }
          });
          try {
            await job.run();
          } on DioException catch (e) {
            if (e.type != DioExceptionType.cancel) rethrow;
          }
          await sub.cancel();
          rp.close();
        }

        try {
          // Phase 1: Download ~25% from /v1/file.bin
          await runUntilBytes(
            server.url('/v1/file.bin?token=t1'),
            (totalSize * 0.25).round(),
          );
          final stateAfterP1 = await StateStore.load(tempPath, taskId: taskId);
          expect(stateAfterP1, isNotNull);
          final bytesAfterP1 = stateAfterP1!.downloadedBytes;
          expect(bytesAfterP1, greaterThan(0));

          // Phase 2: Inject 6 broken / wrong links — EVERY ONE must fail fast
          // (under 15s) and MUST NOT corrupt saved bytes or overwrite valid URL/ETag.
          final badUrls = <String>[
            server.url('/bad-404'),
            server.url('/bad-503'),
            server.url('/bad-html'),
            server.url('/wrong-size'),
            server.url('/wrong-content'),
            'http://127.0.0.1:$deadPort/dead-host.bin',
          ];

          for (final badUrl in badUrls) {
            final rp = ReceivePort();
            final badJob = HttpTransferJob(
              DownloadCommand(
                taskId: taskId,
                url: badUrl,
                punyUrl: badUrl,
                localFilePath: targetPath,
                tempFilePath: tempPath,
                knownFileSize: totalSize,
                threadCount: 8,
                supportsResume: true,
              ),
              rp.sendPort,
            );
            final sw = Stopwatch()..start();
            var threw = false;
            try {
              await badJob.run().timeout(const Duration(seconds: 20));
            } catch (_) {
              threw = true;
            } finally {
              rp.close();
            }
            sw.stop();

            expect(threw, isTrue,
                reason: 'Bad link $badUrl must fail cleanly');
            expect(sw.elapsed.inSeconds, lessThan(20),
                reason: 'Bad link $badUrl must fail fast without hanging');

            // Verify partial progress is 100% preserved
            final stateAfterBad =
                await StateStore.load(tempPath, taskId: taskId);
            expect(stateAfterBad, isNotNull);
            expect(stateAfterBad!.downloadedBytes, equals(bytesAfterP1),
                reason:
                    'Bad link $badUrl must NOT lose or corrupt partial progress');
          }

          // Phase 3: Update to fresh valid URL /v2/file.bin?token=t2 and download to ~65%
          await runUntilBytes(
            server.url('/v2/file.bin?token=t2'),
            (totalSize * 0.65).round(),
          );
          final stateAfterP3 = await StateStore.load(tempPath, taskId: taskId);
          expect(stateAfterP3!.downloadedBytes, greaterThan(bytesAfterP1));

          // Phase 4: Inject one more bad link mid-way (/bad-503)
          {
            final rp = ReceivePort();
            final badJob = HttpTransferJob(
              DownloadCommand(
                taskId: taskId,
                url: server.url('/bad-503'),
                punyUrl: server.url('/bad-503'),
                localFilePath: targetPath,
                tempFilePath: tempPath,
                knownFileSize: totalSize,
                threadCount: 8,
                supportsResume: true,
              ),
              rp.sendPort,
            );
            await expectLater(
              badJob.run().timeout(const Duration(seconds: 20)),
              throwsA(isA<Object>()),
            );
            rp.close();
          }

          // Phase 5: Update to /v3/file.bin?token=t3 and finish to 100%
          server.bytesPerSecondLimit = null;
          final rp = ReceivePort();
          final finalJob = HttpTransferJob(
            DownloadCommand(
              taskId: taskId,
              url: server.url('/v3/file.bin?token=t3'),
              punyUrl: server.url('/v3/file.bin?token=t3'),
              localFilePath: targetPath,
              tempFilePath: tempPath,
              knownFileSize: totalSize,
              threadCount: 8,
              supportsResume: true,
            ),
            rp.sendPort,
          );
          await finalJob.run();
          rp.close();
        } finally {
          await server.stop();
        }

        final outFile = File(targetPath);
        expect(await outFile.exists(), isTrue);
        expect(await outFile.length(), equals(totalSize));

        final actualSha = await ChecksumService.sha256File(targetPath);
        expect(actualSha, equals(expectedSha),
            reason:
                '24 MB file after 6 bad links & 2 valid link updates must match SHA-256 100%');
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'Displayed speed matches actual throughput within 25% and decays toward 0 B/s during a stall',
      () async {
        // 8 MB file across 4 threads, paced at 512 KB/s per thread => ~2.0 MB/s aggregate
        const totalSize = 8 * 1024 * 1024;
        final payload = _generatePayload(totalSize, seed: 97);
        final expectedSha = sha256.convert(payload).toString();

        final server = _StressHttpServer(validPayload: payload);
        server.bytesPerSecondLimit = 512 * 1024; // 512 KB/s per thread
        await server.start();

        final targetPath = '${tempDir.path}/speed_accuracy_8mb.bin';
        final tempPath = '$targetPath.tmp';
        final url = server.url('/v1/speed_test.bin');
        const taskId = 'stress-speed-accuracy';

        final steadySpeeds = <double>[];
        double? peakBeforeStall;
        double? minDuringStall;
        var stallTriggered = false;
        var stallEnded = false;

        final rp = ReceivePort();
        final sw = Stopwatch()..start();

        final sub = rp.listen((msg) {
          if (msg is Map && msg['type'] == 'progress') {
            final data = msg['data'] as Map? ?? const {};
            final dl = (data['downloadedBytes'] as num?)?.toInt() ?? 0;
            final speed = (data['speed'] as num?)?.toDouble() ?? 0.0;
            final progress = dl / totalSize;

            // Collect steady-state speeds between 15% and 55% (before stall)
            if (!stallTriggered && progress >= 0.15 && progress <= 0.55 && speed > 0) {
              steadySpeeds.add(speed);
              if (peakBeforeStall == null || speed > peakBeforeStall!) {
                peakBeforeStall = speed;
              }
            }

            // Trigger a 2.6-second server stall at 60% progress to verify decay
            if (!stallTriggered && progress >= 0.60) {
              stallTriggered = true;
              server.stallTransfers = true;
              Future<void>.delayed(const Duration(milliseconds: 2600), () {
                server.stallTransfers = false;
                stallEnded = true;
              });
            } else if (stallTriggered && !stallEnded) {
              if (minDuringStall == null || speed < minDuringStall!) {
                minDuringStall = speed;
              }
            }
          }
        });

        try {
          final job = HttpTransferJob(
            DownloadCommand(
              taskId: taskId,
              url: url,
              punyUrl: url,
              localFilePath: targetPath,
              tempFilePath: tempPath,
              knownFileSize: totalSize,
              threadCount: 4,
              supportsResume: true,
            ),
            rp.sendPort,
          );
          await job.run();
        } finally {
          sw.stop();
          await sub.cancel();
          rp.close();
          await server.stop();
        }

        // Verify SHA-256 first
        expect(await ChecksumService.sha256File(targetPath), equals(expectedSha));

        // Verify steady-state reported speed matches expected ~2.0 MB/s (4 * 512 KB/s)
        expect(steadySpeeds, isNotEmpty,
            reason: 'Should collect multiple steady-state speed samples');
        steadySpeeds.sort();
        final medianSpeed = steadySpeeds[steadySpeeds.length ~/ 2];
        const expectedAggregateBps = 4 * 512 * 1024.0; // ~2.097 MB/s

        // Median reported speed should be within +/- 25% of the actual paced rate
        expect(medianSpeed, greaterThan(expectedAggregateBps * 0.75),
            reason: 'Displayed speed ($medianSpeed B/s) too low vs actual ~$expectedAggregateBps B/s');
        expect(medianSpeed, lessThan(expectedAggregateBps * 1.25),
            reason: 'Displayed speed ($medianSpeed B/s) too high vs actual ~$expectedAggregateBps B/s');

        // Verify stall decay: during 2.6s stall (window is 2.0s), speed must decay sharply
        expect(peakBeforeStall, isNotNull);
        expect(minDuringStall, isNotNull,
            reason: 'Speed ticker must keep emitting during a stall');
        expect(minDuringStall!, lessThan(peakBeforeStall! * 0.25),
            reason:
                'During 2.6s stall, speed ($minDuringStall B/s) must decay well below peak ($peakBeforeStall B/s)');
      },
      timeout: const Timeout(Duration(minutes: 1)),
    );

    test(
      'Post-download integrity gate rejects a truncated temp file instead of marking complete',
      () async {
        const totalSize = 2 * 1024 * 1024;
        final payload = _generatePayload(totalSize, seed: 53);

        final server = _StressHttpServer(validPayload: payload);
        await server.start();

        final targetPath = '${tempDir.path}/corrupt_truncated.bin';
        final tempPath = '$targetPath.tmp';
        final url = server.url('/v1/corrupt.bin');
        const taskId = 'stress-corrupt-detect';

        // Write a truncated temp file (missing last 4096 bytes) + a lying state
        // that claims all chunks are 100% downloaded.
        await File(tempPath).writeAsBytes(
          Uint8List.sublistView(payload, 0, totalSize - 4096),
          flush: true,
        );
        final lyingState = TransferState(
          url: url,
          totalSize: totalSize,
          threadCount: 1,
          etag: server.validEtag,
          status: DmxStateStatus.paused,
          chunks: [
            ChunkState(
              start: 0,
              end: totalSize - 1,
              downloaded: totalSize,
            ),
          ],
        );
        await StateStore.save(tempPath, lyingState,
            durable: true, taskId: taskId);

        final rp = ReceivePort();
        final job = HttpTransferJob(
          DownloadCommand(
            taskId: taskId,
            url: url,
            punyUrl: url,
            localFilePath: targetPath,
            tempFilePath: tempPath,
            knownFileSize: totalSize,
            threadCount: 1,
            supportsResume: true,
          ),
          rp.sendPort,
        );

        try {
          // Either the engine detects the truncated disk size and rejects with
          // DownloadIntegrityException, OR it self-heals by re-downloading the
          // missing bytes and produces a 100% valid SHA-256 file.
          // In NO case may a truncated/corrupt file exist at targetPath!
          try {
            await job.run();
            // If it self-healed and completed, the final file MUST be 100% intact!
            expect(await File(targetPath).length(), equals(totalSize));
            expect(
              await ChecksumService.sha256File(targetPath),
              equals(sha256.convert(payload).toString()),
            );
          } catch (e) {
            expect(await File(targetPath).exists(), isFalse,
                reason: 'Failed integrity check must not leave corrupt final file');
          }
        } finally {
          rp.close();
          await server.stop();
        }
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );
  });
}
