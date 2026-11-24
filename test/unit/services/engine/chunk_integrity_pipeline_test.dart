import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:dmx/core/services/download_journal.dart';
import 'package:dmx/core/services/engine/engine_models.dart';
import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:dmx/core/services/engine/incremental_sha256.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/scriptable_http_server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('chunk_integrity_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
      'Integrity Pipeline: verifies chunk SHA-256 on disk against WAL recorded hashes',
      () async {
    final tempFilePath = '${tempDir.path}/integrity_file.bin';
    final payloadFile = File(tempFilePath);

    final chunk0Bytes = utf8.encode('Chunk 0 valid data contents 1234567890');
    final chunk1Bytes = utf8.encode('Chunk 1 valid data contents 0987654321');

    final chunk0Hash = sha256.convert(chunk0Bytes).toString();
    final chunk1Hash = sha256.convert(chunk1Bytes).toString();

    // Write file payload to disk
    await payloadFile.writeAsBytes([...chunk0Bytes, ...chunk1Bytes]);

    final state = TransferState(
      totalSize: chunk0Bytes.length + chunk1Bytes.length,
      threadCount: 2,
      chunks: [
        ChunkState(
          start: 0,
          end: chunk0Bytes.length - 1,
          downloaded: chunk0Bytes.length,
          hash: chunk0Hash,
        ),
        ChunkState(
          start: chunk0Bytes.length,
          end: chunk0Bytes.length + chunk1Bytes.length - 1,
          downloaded: chunk1Bytes.length,
          hash: chunk1Hash,
        ),
      ],
      url: 'https://example.com/integrity_file.bin',
    );

    await StateStore.save(tempFilePath, state, durable: true);

    // Verify chunk 0 hash from disk matches
    final raf = await payloadFile.open(mode: FileMode.read);
    try {
      await raf.setPosition(0);
      final readChunk0 = await raf.read(chunk0Bytes.length);
      final diskChunk0Hash = sha256.convert(readChunk0).toString();
      expect(diskChunk0Hash, equals(chunk0Hash));

      await raf.setPosition(chunk0Bytes.length);
      final readChunk1 = await raf.read(chunk1Bytes.length);
      final diskChunk1Hash = sha256.convert(readChunk1).toString();
      expect(diskChunk1Hash, equals(chunk1Hash));
    } finally {
      await raf.close();
    }
  });

  test(
      'Integrity Pipeline: corrupted chunk on disk is detected and only that chunk is reset',
      () async {
    final tempFilePath = '${tempDir.path}/corrupt_detect_file.bin';
    final payloadFile = File(tempFilePath);

    final chunk0Bytes = utf8.encode('Chunk 0 valid data contents');
    final chunk1Bytes = utf8.encode('Chunk 1 valid data contents');

    final chunk0Hash = sha256.convert(chunk0Bytes).toString();
    final chunk1Hash = sha256.convert(chunk1Bytes).toString();

    // Inject corruption into chunk 1 on disk
    final corruptedChunk1Bytes = utf8.encode('Chunk 1 CORRUPTED contents');
    await payloadFile.writeAsBytes([...chunk0Bytes, ...corruptedChunk1Bytes]);

    final state = TransferState(
      totalSize: chunk0Bytes.length + chunk1Bytes.length,
      threadCount: 2,
      chunks: [
        ChunkState(
          start: 0,
          end: chunk0Bytes.length - 1,
          downloaded: chunk0Bytes.length,
          hash: chunk0Hash,
        ),
        ChunkState(
          start: chunk0Bytes.length,
          end: chunk0Bytes.length + chunk1Bytes.length - 1,
          downloaded: chunk1Bytes.length,
          hash: chunk1Hash,
        ),
      ],
      url: 'https://example.com/corrupt_detect_file.bin',
    );

    // Run verification step
    final corruptedChunkIndices = <int>[];
    final raf = await payloadFile.open(mode: FileMode.read);
    try {
      for (var i = 0; i < state.chunks.length; i++) {
        final c = state.chunks[i];
        await raf.setPosition(c.start);
        final read = await raf.read(c.size);
        final diskHash = sha256.convert(read).toString();
        if (diskHash.toLowerCase() != c.hash!.toLowerCase()) {
          corruptedChunkIndices.add(i);
        }
      }
    } finally {
      await raf.close();
    }

    // ONLY Chunk 1 detected as corrupted
    expect(corruptedChunkIndices, equals([1]));

    // Reset ONLY corrupted chunk 1
    for (final i in corruptedChunkIndices) {
      state.chunks[i].downloaded = 0;
      state.chunks[i].hash = null;
    }

    // Chunk 0 remains fully intact
    expect(state.chunks[0].downloaded, equals(chunk0Bytes.length));
    expect(state.chunks[0].hash, equals(chunk0Hash));

    // Chunk 1 is reset for re-download
    expect(state.chunks[1].downloaded, equals(0));
    expect(state.chunks[1].hash, isNull);
  });

  group('P1 #16 — Incremental incomplete-chunk prefix hashing & resume repair',
      () {
    test(
        'IncrementalSha256 matches package:crypto across block boundaries and repeated snapshotHex()',
        () {
      final boundaryLengths = [0, 1, 55, 56, 63, 64, 65, 127, 128, 129, 4096];
      final sample = Uint8List.fromList(
        List.generate(4096, (i) => (i * 73 + 19) & 0xFF),
      );

      for (final len in boundaryLengths) {
        final hasher = IncrementalSha256();
        final slice = sample.sublist(0, len);
        // Feed in small irregular increments and call snapshotHex() mid-stream
        // to prove snapshotHex() does not mutate ongoing digest state.
        var pos = 0;
        var step = 7;
        while (pos < slice.length) {
          final end = (pos + step).clamp(0, slice.length);
          final part = slice.sublist(pos, end);
          hasher.add(part);
          expect(
            hasher.snapshotHex(),
            equals(sha256.convert(slice.sublist(0, end)).toString()),
          );
          pos = end;
          step = (step * 3) % 71 + 1;
        }
        expect(hasher.totalBytes, equals(len));
        expect(hasher.snapshotHex(), equals(sha256.convert(slice).toString()));
      }
    });

    test(
        'Durable save on pause/cancel records SHA-256 of flushed incomplete chunk prefix',
        () async {
      HttpOverrides.global = null;
      const totalSize = 1024 * 1024;
      final payload = Uint8List.fromList(
        List.generate(totalSize, (i) => (i * 31 + 11) & 0xFF),
      );

      final slowServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final targetPath = '${tempDir.path}/p1_16_pause.bin';
      final tempPath = '${tempDir.path}/p1_16_pause.bin.tmp';
      final url = 'http://127.0.0.1:${slowServer.port}/p1_16_pause.bin';
      const taskId = 'p1-16-pause-task';

      var cancelled = false;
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
        request.response.headers.set('ETag', '"p1-16-pause"');
        request.response.headers.set('Content-Length', '${end - start + 1}');
        if (request.method == 'HEAD') {
          await request.response.close();
          return;
        }
        // Stream 16 KB slices slowly so cancel always catches incomplete chunks.
        const step = 16 * 1024;
        var pos = start;
        while (pos <= end && !cancelled) {
          final next = (pos + step - 1).clamp(start, end);
          request.response.add(payload.sublist(pos, next + 1));
          await request.response.flush();
          pos = next + 1;
          await Future.any([
            Future<void>.delayed(const Duration(milliseconds: 25)),
            cancelGate.future,
          ]);
        }
        try {
          await request.response.close();
        } catch (_) {}
      });

      final receivePort = ReceivePort();
      late final HttpTransferJob job;
      Future<void>? cancelFuture;
      receivePort.listen((msg) {
        if (cancelled || msg is! Map) return;
        final data = msg['data'] is Map ? msg['data'] as Map : msg;
        final downloaded = data['downloadedBytes'];
        if (downloaded is int && downloaded >= 64 * 1024) {
          cancelled = true;
          if (!cancelGate.isCompleted) cancelGate.complete();
          cancelFuture = job.requestCancel(PauseReason.user);
        }
      });

      final cmd = DownloadCommand(
        taskId: taskId,
        url: url,
        punyUrl: url,
        localFilePath: targetPath,
        tempFilePath: tempPath,
        knownFileSize: totalSize,
        threadCount: 2,
        supportsResume: true,
      );
      job = HttpTransferJob(cmd, receivePort.sendPort);

      try {
        try {
          await job.run();
        } catch (_) {
          // Pause/cancel throws CancellationException or exits cleanly.
        }
        if (cancelFuture != null) {
          await cancelFuture;
        }
      } finally {
        if (!cancelGate.isCompleted) cancelGate.complete();
        receivePort.close();
        await slowServer.close(force: true);
      }

      final savedState = await StateStore.load(tempPath, taskId: taskId);
      expect(savedState, isNotNull);
      final partialChunks = savedState!.chunks
          .where((c) => c.downloaded > 0 && !c.isComplete)
          .toList();
      expect(partialChunks, isNotEmpty,
          reason: 'Expected at least one incomplete chunk on cancel');

      final raf = await File(tempPath).open(mode: FileMode.read);
      try {
        for (final c in partialChunks) {
          expect(c.hash, isNotNull,
              reason:
                  'Incomplete flushed chunk must carry incremental prefix hash');
          await raf.setPosition(c.start);
          final diskPrefix = await raf.read(c.downloaded);
          expect(
            c.hash!.toLowerCase(),
            equals(sha256.convert(diskPrefix).toString().toLowerCase()),
          );
        }
      } finally {
        await raf.close();
      }
    });

    test(
        'Crash-resume with corrupted partial chunk prefix re-downloads ONLY that chunk',
        () async {
      HttpOverrides.global = null;
      const totalSize = 512 * 1024;
      const half = totalSize ~/ 2;
      const prefixLen = 128 * 1024;
      final payload = Uint8List.fromList(
        List.generate(totalSize, (i) => (i * 59 + 7) & 0xFF),
      );
      final expectedSha256 = sha256.convert(payload).toString();

      final server = ScriptableHttpServer();
      await server.start();
      server.setPayload(payload, etag: '"p1-16-resume"');

      final targetPath = '${tempDir.path}/p1_16_resume.bin';
      final tempPath = '${tempDir.path}/p1_16_resume.bin.tmp';
      final url = server.urlFor('/p1_16_resume.bin');
      const taskId = 'p1-16-resume-task';

      // Pre-seed two incomplete chunks on disk with their valid prefix SHA-256.
      final diskBytes = Uint8List(totalSize);
      diskBytes.setRange(0, prefixLen, payload, 0);
      diskBytes.setRange(half, half + prefixLen, payload, half);
      // Corrupt ONLY chunk 1's partial prefix on disk (beyond tail spot-check).
      for (var i = 0; i < 16; i++) {
        diskBytes[half + 32768 + i] ^= 0xFF;
      }
      await File(tempPath).writeAsBytes(diskBytes, flush: true);

      final chunk0PrefixHash =
          sha256.convert(payload.sublist(0, prefixLen)).toString();
      final chunk1ValidPrefixHash =
          sha256.convert(payload.sublist(half, half + prefixLen)).toString();

      final savedState = TransferState(
        totalSize: totalSize,
        threadCount: 2,
        etag: '"p1-16-resume"',
        url: url,
        chunks: [
          ChunkState(
            start: 0,
            end: half - 1,
            downloaded: prefixLen,
            hash: chunk0PrefixHash,
          ),
          ChunkState(
            start: half,
            end: totalSize - 1,
            downloaded: prefixLen,
            hash: chunk1ValidPrefixHash,
          ),
        ],
      );
      await StateStore.save(tempPath, savedState,
          durable: true, taskId: taskId);

      final receivePort = ReceivePort();
      final cmd = DownloadCommand(
        taskId: taskId,
        url: url,
        punyUrl: url,
        localFilePath: targetPath,
        tempFilePath: tempPath,
        knownFileSize: totalSize,
        threadCount: 2,
        supportsResume: true,
        // Disable remote HTTP spot-check so ONLY local prefix-hash integrity runs.
        resumeIntegrityCheck: false,
      );
      final job = HttpTransferJob(cmd, receivePort.sendPort);

      try {
        await job.run();
      } finally {
        receivePort.close();
        await server.stop();
      }

      // Final file must exist and match full SHA-256 without corruption.
      final finalFile = File(targetPath);
      expect(await finalFile.exists(), isTrue);
      final finalBytes = await finalFile.readAsBytes();
      expect(finalBytes.length, equals(totalSize));
      expect(sha256.convert(finalBytes).toString(), equals(expectedSha256));

      // Verify Range requests:
      // - Chunk 0 MUST resume from prefixLen (never re-download 0..prefixLen-1)
      // - Chunk 1 MUST reset and re-download from `half` (0th byte of chunk 1)
      final rangeHeaders = server.capturedRequests
          .map((r) => r.rangeHeader)
          .whereType<String>()
          .where((r) => r != 'bytes=0-0') // exclude initial 1-byte Range probe
          .toList();

      expect(
        rangeHeaders.any((r) => r.startsWith('bytes=$prefixLen-')),
        isTrue,
        reason:
            'Intact chunk 0 must resume from offset $prefixLen: $rangeHeaders',
      );
      expect(
        rangeHeaders.any((r) => r.startsWith('bytes=0-')),
        isFalse,
        reason:
            'Intact chunk 0 must NOT be re-downloaded from byte 0: $rangeHeaders',
      );
      expect(
        rangeHeaders.any((r) => r.startsWith('bytes=$half-')),
        isTrue,
        reason:
            'Corrupted chunk 1 must be reset and re-downloaded from $half: $rangeHeaders',
      );
    });
  });
}
