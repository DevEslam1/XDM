import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dmx/core/services/download_journal.dart';
import 'package:dmx/core/services/engine/engine_models.dart';
import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:dmx/core/services/engine/incremental_sha256.dart';
import 'package:dmx/core/services/positional_file_writer.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/scriptable_http_server.dart';

class _InjectedCrash implements Exception {
  _InjectedCrash(this.stage);
  final String stage;
  @override
  String toString() => 'InjectedCrash($stage)';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group(
      'Gate C — Deterministic fault injection at save/pause/finalize await points',
      () {
    late Directory tempDir;

    setUp(() async {
      HttpOverrides.global = null;
      tempDir = await Directory.systemTemp.createTemp('gate_c_await_faults_');
    });

    tearDown(() async {
      StateStore.instance.saveFaultHookForTesting = null;
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test(
        'StateStore.save crash at before_tmp_write, after_tmp_write, after_rename preserves valid durable state',
        () async {
      final tempPath = '${tempDir.path}/save_faults.bin.tmp';
      const taskId = 'gate-c-save-faults';

      final baseline = TransferState(
        totalSize: 8192,
        threadCount: 2,
        chunks: [
          ChunkState(start: 0, end: 4095, downloaded: 1024),
          ChunkState(start: 4096, end: 8191, downloaded: 512),
        ],
        url: 'https://example.com/fault.bin',
      );
      await StateStore.save(tempPath, baseline, durable: true, taskId: taskId);

      for (final stage in [
        'before_tmp_write',
        'after_tmp_write',
        'after_rename'
      ]) {
        final next = baseline.clone()
          ..chunks[0].downloaded = 2048
          ..chunks[1].downloaded = 1024;
        StateStore.instance.saveFaultHookForTesting = (hit) async {
          if (hit == stage) {
            throw _InjectedCrash(stage);
          }
        };

        await StateStore.save(tempPath, next, durable: true, taskId: taskId);
        StateStore.instance.saveFaultHookForTesting = null;

        final recovered = await StateStore.load(tempPath, taskId: taskId);
        expect(recovered, isNotNull, reason: 'State lost at $stage');
        if (stage == 'after_rename') {
          expect(recovered!.downloadedBytes, equals(3072));
        } else {
          // Before atomic rename, committed state remains strictly at baseline (never half-written JSON).
          expect(recovered!.downloadedBytes, equals(1536));
        }
        baseline.chunks[0].downloaded = recovered.chunks[0].downloaded;
        baseline.chunks[1].downloaded = recovered.chunks[1].downloaded;
      }
      await StateStore.remove(tempPath, taskId: taskId);
    });

    test(
        'HttpTransferJob._finalize crash before and after rename recovers cleanly without corrupting final output',
        () async {
      const totalSize = 64 * 1024;
      final payload = Uint8List.fromList(
        List.generate(totalSize, (i) => (i * 37 + 13) & 0xFF),
      );
      final expectedSha = sha256.convert(payload).toString();

      // 1. Crash BEFORE rename -> temp file remains intact with full payload, recovery run finalizes cleanly.
      {
        final server = ScriptableHttpServer();
        await server.start();
        server.setPayload(payload, etag: '"gate-c-fin-1"');
        final targetPath = '${tempDir.path}/fin_before.bin';
        final tempPath = '${tempDir.path}/fin_before.bin.tmp';
        final url = server.urlFor('/fin_before.bin');
        final rp1 = ReceivePort();

        final job1 = HttpTransferJob(
          DownloadCommand(
            taskId: 'gate-c-fin-before',
            url: url,
            punyUrl: url,
            localFilePath: targetPath,
            tempFilePath: tempPath,
            knownFileSize: totalSize,
            threadCount: 1,
            supportsResume: true,
          ),
          rp1.sendPort,
        );
        job1.finalizeFaultHookForTesting = (stage) async {
          if (stage == 'before_finalize_rename') {
            throw _InjectedCrash(stage);
          }
        };

        try {
          await expectLater(job1.run(), throwsA(isA<Object>()));
        } finally {
          rp1.close();
        }
        // Temp payload is intact before rename occurred.
        expect(await File(tempPath).exists(), isTrue);
        expect(await File(targetPath).exists(), isFalse);

        // Resume completes without corruption.
        final rp2 = ReceivePort();
        final job2 = HttpTransferJob(
          DownloadCommand(
            taskId: 'gate-c-fin-before',
            url: url,
            punyUrl: url,
            localFilePath: targetPath,
            tempFilePath: tempPath,
            knownFileSize: totalSize,
            threadCount: 1,
            supportsResume: true,
          ),
          rp2.sendPort,
        );
        try {
          await job2.run();
        } finally {
          rp2.close();
          await server.stop();
        }
        expect(
          sha256.convert(await File(targetPath).readAsBytes()).toString(),
          equals(expectedSha),
        );
      }

      // 2. Crash AFTER rename -> final file on disk already matches expected SHA-256.
      {
        final server = ScriptableHttpServer();
        await server.start();
        server.setPayload(payload, etag: '"gate-c-fin-2"');
        final targetPath = '${tempDir.path}/fin_after.bin';
        final tempPath = '${tempDir.path}/fin_after.bin.tmp';
        final url = server.urlFor('/fin_after.bin');
        final rp = ReceivePort();

        final job = HttpTransferJob(
          DownloadCommand(
            taskId: 'gate-c-fin-after',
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
        job.finalizeFaultHookForTesting = (stage) async {
          if (stage == 'after_finalize_rename') {
            throw _InjectedCrash(stage);
          }
        };
        try {
          await expectLater(job.run(), throwsA(isA<Object>()));
        } finally {
          rp.close();
          await server.stop();
        }
        expect(await File(targetPath).exists(), isTrue);
        expect(
          sha256.convert(await File(targetPath).readAsBytes()).toString(),
          equals(expectedSha),
        );
      }
    });

    test(
        'Pause path (requestCancel) never credits buffered unwritten bytes and resumes to exact SHA-256',
        () async {
      const totalSize = 1024 * 1024;
      final payload = Uint8List.fromList(
        List.generate(totalSize, (i) => (i * 17 + 29) & 0xFF),
      );
      final expectedSha = sha256.convert(payload).toString();

      final slowServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final targetPath = '${tempDir.path}/pause_gate_c.bin';
      final tempPath = '${tempDir.path}/pause_gate_c.bin.tmp';
      final url = 'http://127.0.0.1:${slowServer.port}/pause_gate_c.bin';
      const taskId = 'gate-c-pause';

      var paused = false;
      final cancelGate = Completer<void>();
      slowServer.listen((request) async {
        final range = request.headers.value('range');
        var start = 0;
        var end = totalSize - 1;
        if (range != null && range.startsWith('bytes=')) {
          final parts = range.substring(6).split('-');
          start = int.parse(parts[0]);
          if (parts.length > 1 && parts[1].isNotEmpty) {
            end = int.parse(parts[1]);
          }
          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers
              .set('Content-Range', 'bytes $start-$end/$totalSize');
        } else {
          request.response.statusCode = HttpStatus.ok;
        }
        request.response.headers.set('Accept-Ranges', 'bytes');
        request.response.headers.set('ETag', '"gate-c-pause"');
        request.response.headers.set('Content-Length', '${end - start + 1}');
        if (request.method == 'HEAD') {
          await request.response.close();
          return;
        }
        const step = 16 * 1024;
        var pos = start;
        while (pos <= end && !paused) {
          final next = (pos + step - 1).clamp(start, end);
          request.response.add(payload.sublist(pos, next + 1));
          await request.response.flush();
          pos = next + 1;
          if (pos - start >= 192 * 1024 && !paused) {
            // Hold stream open mid-chunk until pause triggers (with 5s safety cap
            // so the server handler never keeps handles open on failure).
            await Future.any([
              cancelGate.future,
              Future<void>.delayed(const Duration(seconds: 5)),
            ]);
            break;
          }
          await Future.any([
            Future<void>.delayed(const Duration(milliseconds: 20)),
            cancelGate.future,
          ]);
        }
        try {
          await request.response.close();
        } catch (_) {}
      });

      final rp1 = ReceivePort();
      late final HttpTransferJob job1;
      Future<void>? cancelFuture;
      rp1.listen((msg) {
        if (paused || msg is! Map) return;
        final data = msg['data'] is Map ? msg['data'] as Map : msg;
        final dl = data['downloadedBytes'];
        if (dl is int && dl >= 48 * 1024) {
          paused = true;
          if (!cancelGate.isCompleted) cancelGate.complete();
          cancelFuture = job1.requestCancel(PauseReason.user);
        }
      });

      job1 = HttpTransferJob(
        DownloadCommand(
          taskId: taskId,
          url: url,
          punyUrl: url,
          localFilePath: targetPath,
          tempFilePath: tempPath,
          knownFileSize: totalSize,
          threadCount: 2,
          supportsResume: true,
        ),
        rp1.sendPort,
      );

      try {
        try {
          await job1.run();
        } catch (_) {}
        if (cancelFuture != null) await cancelFuture;
      } finally {
        if (!cancelGate.isCompleted) cancelGate.complete();
        rp1.close();
      }

      final saved = await StateStore.load(tempPath, taskId: taskId);
      expect(saved, isNotNull);
      final raf = await File(tempPath).open(mode: FileMode.read);
      try {
        for (final c in saved!.chunks) {
          if (c.downloaded > 0) {
            await raf.setPosition(c.start);
            final diskSlice = await raf.read(c.downloaded);
            expect(
              diskSlice,
              equals(payload.sublist(c.start, c.start + c.downloaded)),
              reason: 'Saved state credited unwritten or mismatched bytes',
            );
          }
        }
      } finally {
        await raf.close();
      }

      // Resume to completion on unthrottled server.
      paused = false;
      await slowServer.close(force: true);
      final resumeServer = ScriptableHttpServer();
      await resumeServer.start();
      resumeServer.setPayload(payload, etag: '"gate-c-pause"');
      final resumeUrl = resumeServer.urlFor('/pause_gate_c.bin');
      final rp2 = ReceivePort();
      final job2 = HttpTransferJob(
        DownloadCommand(
          taskId: taskId,
          url: resumeUrl,
          punyUrl: resumeUrl,
          localFilePath: targetPath,
          tempFilePath: tempPath,
          knownFileSize: totalSize,
          threadCount: 2,
          supportsResume: true,
        ),
        rp2.sendPort,
      );
      try {
        await job2.run();
      } finally {
        rp2.close();
        await resumeServer.stop();
      }
      expect(
        sha256.convert(await File(targetPath).readAsBytes()).toString(),
        equals(expectedSha),
      );
    });
  });

  group('Gate C — 500 randomized crash-resume verification runs', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('gate_c_500_runs_');
    });

    tearDown(() async {
      StateStore.instance.saveFaultHookForTesting = null;
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test(
        '500 randomized crash/resume cycles lose <= 1 journal delta, credit 0 unwritten bytes, and yield 0 corrupted final files',
        timeout: const Timeout(Duration(minutes: 2)),
        timeout: const Timeout(Duration(minutes: 2)), () async {
      final rng = math.Random(20260405);
      final dummyPort = ReceivePort();

      try {
        for (var run = 0; run < 500; run++) {
          final threadCount = 1 + (run % 4);
          final totalSize = 4096 + rng.nextInt(12 * 1024);
          final payload = Uint8List.fromList(
            List.generate(totalSize, (i) => ((i * 31) ^ run) & 0xFF),
          );
          final expectedSha = sha256.convert(payload).toString();

          final tempPath = '${tempDir.path}/run_$run.bin.tmp';
          final finalPath = '${tempDir.path}/run_$run.bin';
          final taskId = 'gate-c-run-$run';

          // Build equal-partition chunk layout matching runtime multi-chunk layout
          final part = totalSize ~/ threadCount;
          final chunks = List<ChunkState>.generate(threadCount, (i) {
            final start = i * part;
            final end =
                (i == threadCount - 1) ? totalSize - 1 : start + part - 1;
            return ChunkState(start: start, end: end);
          });
          final state = TransferState(
            totalSize: totalSize,
            threadCount: threadCount,
            chunks: chunks,
            url: 'https://example.com/run_$run.bin',
          );

          final hashers = <int, IncrementalSha256>{};
          final journalPath = StateStore.instance.journalPathFor(
            tempPath,
            taskId: taskId,
          );
          final journal = DownloadJournal(journalPath);
          await journal.open();
          await journal.writeInit(threadCount, totalSize);

          final crashPhase = run % 6;
          final writer = await PositionalFileWriter.open(
            tempPath,
            totalSize: totalSize,
            threadCount: threadCount,
            bufferSize: 512,
          );
          writer.onBytesFlushed = (idx, _, bytes) {
            (hashers[idx] ??= IncrementalSha256()).add(bytes);
          };

          var lastDeltaBytes = 0;
          try {
            // Stream deterministic randomized slices into writer until crash point
            final steps = 2 + rng.nextInt(5);
            for (var s = 0; s < steps; s++) {
              final cIdx = rng.nextInt(chunks.length);
              final c = chunks[cIdx];
              final rem = c.size - c.downloaded;
              if (rem <= 0) continue;
              final writeLen =
                  math.min(rem, 128 + rng.nextInt(math.max(1, rem ~/ 2 + 1)));
              final slice = payload.sublist(
                c.start + c.downloaded,
                c.start + c.downloaded + writeLen,
              );
              await writer.write(cIdx, c.start + c.downloaded, slice);
              c.downloaded += writeLen;
              lastDeltaBytes = writeLen;

              if (s < steps - 1 || crashPhase >= 1) {
                await writer.flushBuffers();
                final flushed = writer.snapshotFlushedHighWater();
                final durHash = hashers[cIdx]?.snapshotHex();
                final durDl = ((flushed[cIdx] ?? c.start) - c.start)
                    .clamp(0, c.downloaded);
                if (crashPhase != 0) {
                  await journal.recordChunkProgress(
                    cIdx,
                    durDl,
                    hash: durHash,
                    force: true,
                  );
                }
              }

              if (s == steps - 1) {
                if (crashPhase == 1) {
                  StateStore.instance.saveFaultHookForTesting = (st) async {
                    if (st == 'before_tmp_write') throw _InjectedCrash(st);
                  };
                } else if (crashPhase == 2) {
                  StateStore.instance.saveFaultHookForTesting = (st) async {
                    if (st == 'after_tmp_write') throw _InjectedCrash(st);
                  };
                } else if (crashPhase == 4) {
                  StateStore.instance.saveFaultHookForTesting = (st) async {
                    if (st == 'after_rename') throw _InjectedCrash(st);
                  };
                }

                if (crashPhase != 0 && crashPhase != 3) {
                  // Persist durability-clamped snapshot just like HttpTransferJob
                  final flushed = writer.snapshotFlushedHighWater();
                  final clamped = state.clone();
                  for (var i = 0; i < clamped.chunks.length; i++) {
                    final hw = flushed[i];
                    final durableDl = hw == null
                        ? 0
                        : (hw - clamped.chunks[i].start)
                            .clamp(0, clamped.chunks[i].size);
                    clamped.chunks[i].downloaded = durableDl;
                    clamped.chunks[i].hash = hashers[i]?.snapshotHex();
                  }
                  try {
                    await StateStore.save(tempPath, clamped,
                        durable: true, taskId: taskId);
                  } catch (_) {}
                }
              }
            }
          } finally {
            StateStore.instance.saveFaultHookForTesting = null;
            await writer.close();
            await journal.close();
          }

          // Simulate abrupt torn trailing journal record (incomplete JSON / bad CRC)
          if (crashPhase == 4 && await File(journalPath).exists()) {
            await File(journalPath).writeAsString(
              '{"t":"chunk","i":0,"b":9999999,"c":0}\n{"t":"chunk","i":0,"b":',
              mode: FileMode.append,
              flush: true,
            );
          }
          int? corruptedChunk;
          if (crashPhase == 5) {
            final nonEmpty = [
              for (var i = 0; i < chunks.length; i++)
                if ((hashers[i]?.totalBytes ?? 0) > 0) i,
            ];
            if (nonEmpty.isNotEmpty) {
              corruptedChunk = nonEmpty[rng.nextInt(nonEmpty.length)];
              final rafCorrupt =
                  await File(tempPath).open(mode: FileMode.writeOnlyAppend);
              try {
                final badOffset = chunks[corruptedChunk].start;
                await rafCorrupt.setPosition(badOffset);
                await rafCorrupt.writeByte(payload[badOffset] ^ 0xFF);
                await rafCorrupt.flush();
              } finally {
                await rafCorrupt.close();
              }
            }
          }

          // Recovery phase: load snapshot, replay journal, reconcile disk length, verify SHA-256 hashes
          final loaded = await StateStore.load(tempPath, taskId: taskId) ??
              TransferState(
                totalSize: totalSize,
                threadCount: threadCount,
                chunks: [
                  for (final c in chunks)
                    ChunkState(start: c.start, end: c.end, downloaded: 0),
                ],
                url: state.url,
              );
          final jRec = await DownloadJournal.recoverWithDetails(journalPath);
          if (jRec != null) {
            for (var i = 0; i < loaded.chunks.length; i++) {
              if (i < jRec.chunkBytes.length &&
                  jRec.chunkBytes[i] > loaded.chunks[i].downloaded) {
                loaded.chunks[i].downloaded = jRec.chunkBytes[i];
              }
              final jHash = jRec.chunkHashes[i];
              if (jHash != null) {
                loaded.chunks[i].hash = jHash;
              }
            }
          }

          final actualLen = await File(tempPath).length();
          final tempJob = HttpTransferJob(
            DownloadCommand(
              taskId: taskId,
              url: state.url!,
              punyUrl: state.url!,
              localFilePath: finalPath,
              tempFilePath: tempPath,
              knownFileSize: totalSize,
              threadCount: threadCount,
              supportsResume: true,
            ),
            dummyPort.sendPort,
          );
          tempJob.reconcileChunksWithDisk(loaded, actualLen);

          // Verify partial prefix hashes & reset ONLY corrupted chunk (P1 #16)
          final checkRaf = await File(tempPath).open(mode: FileMode.read);
          try {
            for (var i = 0; i < loaded.chunks.length; i++) {
              final c = loaded.chunks[i];
              if (c.downloaded > 0 && c.hash != null) {
                await checkRaf.setPosition(c.start);
                final diskPrefix = await checkRaf.read(c.downloaded);
                final actualHash = sha256.convert(diskPrefix).toString();
                if (actualHash.toLowerCase() != c.hash!.toLowerCase()) {
                  c.downloaded = 0;
                  c.hash = null;
                }
              }
            }
          } finally {
            await checkRaf.close();
          }

          if (corruptedChunk != null) {
            expect(loaded.chunks[corruptedChunk].downloaded, equals(0),
                reason: 'Run $run failed to reset corrupted chunk');
          }

          // Invariant 1: NEVER credit unwritten or mismatched bytes on resume
          final diskSnapshot = await File(tempPath).readAsBytes();
          var flushedTotal = 0;
          for (var i = 0; i < chunks.length; i++) {
            flushedTotal += hashers[i]?.totalBytes ?? 0;
          }
          for (var i = 0; i < loaded.chunks.length; i++) {
            final c = loaded.chunks[i];
            if (c.downloaded > 0) {
              expect(
                diskSnapshot.sublist(c.start, c.start + c.downloaded),
                equals(payload.sublist(c.start, c.start + c.downloaded)),
                reason: 'Run $run chunk $i credited unwritten/corrupt bytes',
              );
            }
          }
          expect(loaded.downloadedBytes, lessThanOrEqualTo(flushedTotal),
              reason: 'Run $run credited more bytes than flushed');

          // Invariant 2: When no unbuffered pre-journal drop or intentional disk corruption occurred,
          // resume never loses > 1 journal delta beyond flushed frontier.
          if (crashPhase != 0 && corruptedChunk == null) {
            expect(
              flushedTotal - loaded.downloadedBytes,
              lessThanOrEqualTo(lastDeltaBytes + 512),
              reason: 'Run $run lost more than 1 journal delta',
            );
          }

          // Resume remaining bytes to completion and finalize
          final resumeWriter = await PositionalFileWriter.openForResume(
            tempPath,
            threadCount: threadCount,
            totalSize: totalSize,
            bufferSize: 512,
          );
          try {
            for (var i = 0; i < loaded.chunks.length; i++) {
              final c = loaded.chunks[i];
              if (c.downloaded < c.size) {
                final tail = payload.sublist(c.start + c.downloaded, c.end + 1);
                await resumeWriter.write(i, c.start + c.downloaded, tail);
              }
            }
            await resumeWriter.flushAll();
          } finally {
            await resumeWriter.close();
          }
          await File(tempPath).rename(finalPath);

          // Invariant 3: 0 corrupted final files across 500 runs
          final finalBytes = await File(finalPath).readAsBytes();
          expect(
            sha256.convert(finalBytes).toString(),
            equals(expectedSha),
            reason: 'Run $run produced corrupted final file',
          );

          await File(finalPath).delete();
          await StateStore.remove(tempPath, taskId: taskId);
          if (await File(journalPath).exists()) {
            await File(journalPath).delete();
          }
        }
      } finally {
        dummyPort.close();
      }
    });
  });
}
