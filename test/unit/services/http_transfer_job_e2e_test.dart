import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dmx/core/services/checksum_service.dart';
import 'package:dmx/core/services/engine/engine_models.dart';
import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('HttpTransferJob real loopback E2E', () {
    late Directory tempDir;
    late HttpServer server;
    late ReceivePort receivePort;

    // 2 MiB deterministic payload so multi-segment range requests exercise
    // real concurrent chunking and journal writes cleanly and fast.
    final payload = Uint8List.fromList(
      List<int>.generate(2 * 1024 * 1024, (i) => (i * 31 + 17) & 0xFF),
    );
    const strongEtag = '"e2e-strong-etag-v1"';

    var dropFirstRangeRequest = false;
    var rangeRequestCount = 0;
    var return429 = false;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('xdm_http_e2e_');
      receivePort = ReceivePort();
      dropFirstRangeRequest = false;
      rangeRequestCount = 0;
      return429 = false;

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        final res = req.response;
        if (return429) {
          res.statusCode = HttpStatus.tooManyRequests;
          res.headers.set('Retry-After', '1');
          res.write('rate limited');
          await res.close();
          return;
        }

        res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        res.headers.set(HttpHeaders.etagHeader, strongEtag);
        res.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');

        if (req.method == 'HEAD') {
          res.statusCode = HttpStatus.ok;
          res.headers.set(HttpHeaders.contentLengthHeader, '${payload.length}');
          await res.close();
          return;
        }

        final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
        if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
          rangeRequestCount++;
          final parts = rangeHeader.substring(6).split('-');
          final start = int.parse(parts[0]);
          final end = parts.length > 1 && parts[1].isNotEmpty
              ? int.parse(parts[1])
              : payload.length - 1;
          final slice = payload.sublist(start, end + 1);

          res.statusCode = HttpStatus.partialContent;
          res.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${payload.length}',
          );
          res.headers.set(HttpHeaders.contentLengthHeader, '${slice.length}');

          if (dropFirstRangeRequest && rangeRequestCount == 1) {
            // Detach before headers are flushed, send valid 206 headers + only
            // 16 KiB of body, then abruptly destroy the TCP socket to exercise
            // real mid-stream retry & resume integrity!
            final socket = await res.detachSocket(writeHeaders: false);
            final partial = slice.sublist(0, slice.length > 16384 ? 16384 : slice.length);
            socket.write(
              'HTTP/1.1 206 Partial Content\r\n'
              'Content-Range: bytes $start-$end/${payload.length}\r\n'
              'Content-Length: ${slice.length}\r\n'
              'Accept-Ranges: bytes\r\n'
              'ETag: $strongEtag\r\n'
              'Connection: close\r\n\r\n',
            );
            socket.add(partial);
            await socket.flush();
            socket.destroy();
            return;
          }

          res.add(slice);
          await res.close();
          return;
        }

        res.statusCode = HttpStatus.ok;
        res.headers.set(HttpHeaders.contentLengthHeader, '${payload.length}');
        res.add(payload);
        await res.close();
      });
    });

    tearDown(() async {
      receivePort.close();
      await server.close(force: true);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('downloads 2 MiB payload with multi-segment 206 Range and matches SHA-256 byte-for-byte', () async {
      final url = 'http://127.0.0.1:${server.port}/payload.bin';
      final localPath = p.join(tempDir.path, 'payload.bin');
      final tempPath = '$localPath.dmxpart';

      final expectedFile = File(p.join(tempDir.path, 'expected.bin'));
      await expectedFile.writeAsBytes(payload);
      final expectedSha = await ChecksumService.sha256File(expectedFile.path);

      final events = <Map<String, dynamic>>[];
      final doneCompleter = Completer<Map<String, dynamic>>();
      receivePort.listen((msg) {
        if (msg is Map) {
          final m = Map<String, dynamic>.from(msg);
          events.add(m);
          if ((m['type'] == 'done' || m['type'] == 'error') &&
              !doneCompleter.isCompleted) {
            doneCompleter.complete(m);
          }
        }
      });

      final cmd = DownloadCommand(
        taskId: 'e2e-multi-range',
        url: url,
        punyUrl: url,
        tempFilePath: tempPath,
        localFilePath: localPath,
        knownFileSize: payload.length,
        supportsResume: true,
        threadCount: 4,
      );

      final job = HttpTransferJob(cmd, receivePort.sendPort, jobId: 'job-1');
      await job.run();

      final terminal = await doneCompleter.future
          .timeout(const Duration(seconds: 15));
      expect(terminal['type'], 'done', reason: 'Terminal event: $terminal');
      expect(await File(localPath).exists(), isTrue);
      expect(await File(localPath).length(), payload.length);

      final actualSha = await ChecksumService.sha256File(localPath);
      expect(actualSha, expectedSha);
      expect(rangeRequestCount, greaterThanOrEqualTo(1));
    });

    test('recovers cleanly from a mid-stream socket drop with identical final SHA-256', () async {
      dropFirstRangeRequest = true;

      final url = 'http://127.0.0.1:${server.port}/resumable.bin';
      final localPath = p.join(tempDir.path, 'resumable.bin');
      final tempPath = '$localPath.dmxpart';

      final expectedFile = File(p.join(tempDir.path, 'expected_resume.bin'));
      await expectedFile.writeAsBytes(payload);
      final expectedSha = await ChecksumService.sha256File(expectedFile.path);

      final doneCompleter = Completer<Map<String, dynamic>>();
      receivePort.listen((msg) {
        if (msg is Map) {
          final m = Map<String, dynamic>.from(msg);
          if ((m['type'] == 'done' || m['type'] == 'error') &&
              !doneCompleter.isCompleted) {
            doneCompleter.complete(m);
          }
        }
      });

      final cmd = DownloadCommand(
        taskId: 'e2e-drop-resume',
        url: url,
        punyUrl: url,
        tempFilePath: tempPath,
        localFilePath: localPath,
        knownFileSize: payload.length,
        supportsResume: true,
        threadCount: 2,
      );

      final job = HttpTransferJob(cmd, receivePort.sendPort, jobId: 'job-2');
      await job.run();

      final terminal = await doneCompleter.future
          .timeout(const Duration(seconds: 15));
      expect(terminal['type'], 'done', reason: 'Terminal event: $terminal');
      final actualSha = await ChecksumService.sha256File(localPath);
      expect(actualSha, expectedSha);
    });
  });
}
