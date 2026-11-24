import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:dmx/core/services/download_journal.dart';
import 'package:dmx/core/services/engine/engine_models.dart';
import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:dmx/core/services/engines/http_download_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group(
      'Gate B — Chunk plan / split / reconcile math (10,000 randomized cases)',
      () {
    test(
        'ChunkScheduler.plan satisfies sum invariant, no overlap, no holes across 10,000 cases',
        () {
      final rng = math.Random(20261124);

      // Include edge sizes first, then 10,000 randomized (totalSize, threadCount)
      final cases = <(int, int)>[
        (0, 1),
        (0, 8),
        (1, 1),
        (1, 16),
        (1023, 4),
        (ChunkScheduler.minSizeForMultithread - 1, 8),
        (ChunkScheduler.minSizeForMultithread, 8),
        (ChunkScheduler.minSizeForMultithread + 1, 32),
        (10 * 1024 * 1024 * 1024 + 777, 32),
      ];
      for (var i = cases.length; i < 10000; i++) {
        // Mix small (< 512 KB), medium (512 KB..64 MB), and large (multi-GB) sizes
        final bucket = i % 4;
        final totalSize = switch (bucket) {
          0 => rng.nextInt(ChunkScheduler.minSizeForMultithread + 4096),
          1 => ChunkScheduler.minSizeForMultithread + rng.nextInt(16 << 20),
          2 => (1 << 28) + rng.nextInt(1 << 30),
          _ => 1 + rng.nextInt(8192),
        };
        final threadCount = 1 + rng.nextInt(64);
        cases.add((totalSize, threadCount));
      }

      for (var idx = 0; idx < cases.length; idx++) {
        final (totalSize, threadCount) = cases[idx];
        final chunks = ChunkScheduler.plan(
          totalSize: totalSize,
          threadCount: threadCount,
        );

        expect(chunks, isNotEmpty, reason: 'case $idx');
        if (totalSize == 0) {
          expect(chunks.length, equals(1), reason: 'case $idx');
          expect(chunks.single.start, equals(0));
          expect(chunks.single.end, equals(-1));
          expect(chunks.single.isIndeterminate, isTrue);
          continue;
        }

        expect(chunks.first.start, equals(0), reason: 'case $idx');
        expect(chunks.last.end, equals(totalSize - 1), reason: 'case $idx');

        var sum = 0;
        for (var cIdx = 0; cIdx < chunks.length; cIdx++) {
          final c = chunks[cIdx];
          expect(c.size, greaterThanOrEqualTo(1),
              reason: 'case $idx chunk $cIdx');
          expect(c.downloaded, equals(0), reason: 'case $idx chunk $cIdx');
          if (cIdx > 0) {
            expect(
              c.start,
              equals(chunks[cIdx - 1].end + 1),
              reason: 'hole or overlap at case $idx chunk $cIdx',
            );
          }
          sum += c.size;
        }
        expect(sum, equals(totalSize),
            reason: 'sum invariant failed at case $idx');
      }
    });

    test(
        'ChunkScheduler.trySplitChunk preserves partition, downloaded bytes, and thresholds across 10,000 cases',
        () {
      final rng = math.Random(9001);

      for (var idx = 0; idx < 10000; idx++) {
        final start = rng.nextInt(1 << 28);
        final size = 1 + rng.nextInt(ChunkScheduler.minSplitThreshold * 4);
        final end = start + size - 1;
        final downloaded = rng.nextInt(size + 1);
        final chunk =
            ChunkState(start: start, end: end, downloaded: downloaded);

        final remaining = size - downloaded;
        final split = ChunkScheduler.trySplitChunk(chunk);

        if (remaining < ChunkScheduler.minSplitThreshold) {
          expect(split, isNull, reason: 'case $idx remaining=$remaining');
        } else {
          expect(split, isNotNull, reason: 'case $idx remaining=$remaining');
          final (left, right) = split!;
          expect(left.start, equals(chunk.start), reason: 'case $idx');
          expect(right.end, equals(chunk.end), reason: 'case $idx');
          expect(left.end + 1, equals(right.start),
              reason: 'hole or overlap at case $idx');
          expect(left.size, greaterThanOrEqualTo(1));
          expect(right.size, greaterThanOrEqualTo(1));
          expect(left.size + right.size, equals(chunk.size),
              reason: 'sum mismatch at case $idx');
          expect(left.downloaded, equals(chunk.downloaded),
              reason: 'left downloaded changed at case $idx');
          expect(right.downloaded, equals(0),
              reason: 'right downloaded non-zero at case $idx');
          expect(left.downloaded, lessThanOrEqualTo(left.size),
              reason: 'left downloaded exceeded split boundary at case $idx');
        }
      }
    });

    test(
        'reconcileChunksWithDisk never over-credits beyond disk length across 10,000 randomized states',
        () async {
      final rng = math.Random(777);
      final receivePort = ReceivePort();
      final job = HttpTransferJob(
        const DownloadCommand(
          taskId: 'gate-b-reconcile',
          url: 'https://example.com/file.bin',
          punyUrl: 'https://example.com/file.bin',
          localFilePath: '/tmp/out.bin',
          tempFilePath: '/tmp/out.bin.tmp',
          knownFileSize: 1024,
          threadCount: 4,
          supportsResume: true,
        ),
        receivePort.sendPort,
      );

      try {
        for (var idx = 0; idx < 10000; idx++) {
          final totalSize = ChunkScheduler.minSizeForMultithread +
              rng.nextInt(16 * 1024 * 1024);
          final threadCount = 1 + rng.nextInt(8);
          final chunks = ChunkScheduler.plan(
            totalSize: totalSize,
            threadCount: threadCount,
          );
          final priorDownloaded = <int>[];
          for (final c in chunks) {
            c.downloaded = rng.nextInt(c.size + 1);
            priorDownloaded.add(c.downloaded);
          }
          final state = TransferState(
            totalSize: totalSize,
            threadCount: threadCount,
            chunks: chunks,
          );
          final actualLen = rng.nextInt(totalSize + 4096);
          job.reconcileChunksWithDisk(state, actualLen);

          for (var i = 0; i < state.chunks.length; i++) {
            final c = state.chunks[i];
            expect(c.downloaded, greaterThanOrEqualTo(0), reason: 'case $idx');
            expect(c.downloaded, lessThanOrEqualTo(priorDownloaded[i]),
                reason: 'case $idx chunk $i grew');
            if (actualLen <= c.start) {
              expect(c.downloaded, equals(0),
                  reason: 'case $idx chunk $i past EOF not zeroed');
            } else if (c.downloaded > 0) {
              expect(c.start + c.downloaded, lessThanOrEqualTo(actualLen),
                  reason: 'case $idx chunk $i credited unwritten bytes');
            }
          }
        }
      } finally {
        receivePort.close();
      }
    });
  });

  group('Gate B — StateStore fingerprint & structural dedup', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('gate_b_fp_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('computeFingerprint distinguishes every tracked structural field', () {
      TransferState makeState() => TransferState(
            totalSize: 10000,
            threadCount: 2,
            status: DmxStateStatus.active,
            url: 'https://cdn1.example.com/a.bin',
            etag: '"v1"',
            lastModified: 'Mon, 01 Jan 2026 00:00:00 GMT',
            pauseReason: null,
            chunks: [
              ChunkState(start: 0, end: 4999, downloaded: 1000),
              ChunkState(start: 5000, end: 9999, downloaded: 500),
            ],
          );

      final base = makeState();
      final baseFp = StateStore.computeFingerprint(base);
      expect(StateStore.computeFingerprint(makeState()), equals(baseFp));

      expect(
        StateStore.computeFingerprint(
            makeState()..status = DmxStateStatus.paused),
        isNot(equals(baseFp)),
      );
      expect(
        StateStore.computeFingerprint(makeState()..totalSize = 10001),
        isNot(equals(baseFp)),
      );
      expect(
        StateStore.computeFingerprint(makeState()..threadCount = 4),
        isNot(equals(baseFp)),
      );
      expect(
        StateStore.computeFingerprint(
            makeState()..url = 'https://cdn2.example.com/a.bin'),
        isNot(equals(baseFp)),
      );
      expect(
        StateStore.computeFingerprint(makeState()..etag = '"v2"'),
        isNot(equals(baseFp)),
      );
      expect(
        StateStore.computeFingerprint(
            makeState()..lastModified = 'Tue, 02 Jan 2026 00:00:00 GMT'),
        isNot(equals(baseFp)),
      );
      expect(
        StateStore.computeFingerprint(
            makeState()..pauseReason = PauseReason.user),
        isNot(equals(baseFp)),
      );
      // Equal total downloadedBytes, different per-chunk distribution
      final shifted = makeState();
      shifted.chunks[0].downloaded = 1200;
      shifted.chunks[1].downloaded = 300;
      expect(
        StateStore.computeFingerprint(shifted),
        isNot(equals(baseFp)),
      );
    });

    test(
        'StateStore.save deduplicates identical non-durable writes and bypasses on status/durable change',
        () async {
      final tempPath = '${tempDir.path}/dedup_test.bin.tmp';
      const taskId = 'dedup-task-1';
      final state = TransferState(
        totalSize: 2048,
        threadCount: 2,
        chunks: [
          ChunkState(start: 0, end: 1023, downloaded: 256),
          ChunkState(start: 1024, end: 2047, downloaded: 128),
        ],
        url: 'https://example.com/dedup.bin',
      );

      var diskWrites = 0;
      StateStore.instance.saveFaultHookForTesting = (stage) async {
        if (stage == 'after_rename') diskWrites++;
      };
      try {
        // First durable save lands on disk
        await StateStore.save(tempPath, state, durable: true, taskId: taskId);
        expect(diskWrites, equals(1));

        // Non-durable repeat of structurally identical state is deduped (0 extra writes)
        await StateStore.save(tempPath, state.clone(),
            durable: false, taskId: taskId);
        expect(diskWrites, equals(1));

        // Status transition to paused triggers durable write even with durable=false
        final paused = state.clone()..status = DmxStateStatus.paused;
        await StateStore.save(tempPath, paused, durable: false, taskId: taskId);
        expect(diskWrites, equals(2));

        // Explicit durable write with new progress always persists
        paused.chunks[0].downloaded = 512;
        paused.status = DmxStateStatus.active;
        await StateStore.save(tempPath, paused, durable: true, taskId: taskId);
        expect(diskWrites, equals(3));
      } finally {
        StateStore.instance.saveFaultHookForTesting = null;
        await StateStore.remove(tempPath, taskId: taskId);
      }
    });
  });
}
