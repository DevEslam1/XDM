import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:dmx/core/services/engine/engine_models.dart';
import 'package:dmx/core/services/engine/engine_utils.dart';
import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Headers h(Map<String, List<String>> m) => Headers.fromMap(m);

  group('unknownLengthEofIsTrustworthy (M-3)', () {
    test('a zero-byte result is never a completed file, whatever the framing',
        () {
      expect(
          unknownLengthEofIsTrustworthy(
              h({
                'transfer-encoding': ['chunked']
              }),
              0),
          isFalse);
      expect(unknownLengthEofIsTrustworthy(h({}), 0), isFalse);
    });

    test('chunked framing is a trustworthy terminator', () {
      expect(
          unknownLengthEofIsTrustworthy(
              h({
                'transfer-encoding': ['chunked']
              }),
              1024),
          isTrue);
      // dio lowercases header names, but assert case-insensitivity explicitly.
      expect(
          unknownLengthEofIsTrustworthy(
              h({
                'Transfer-Encoding': ['Chunked']
              }),
              1024),
          isTrue);
    });

    test('an explicit Connection: close is a trustworthy graceful close', () {
      expect(
          unknownLengthEofIsTrustworthy(
              h({
                'connection': ['close']
              }),
              1024),
          isTrue);
    });

    test('a present Content-Length header is a trustworthy delimiter', () {
      expect(
          unknownLengthEofIsTrustworthy(
              h({
                'content-length': ['1024']
              }),
              1024),
          isTrue);
    });

    test('keep-alive with no length and no chunked cannot be trusted', () {
      expect(unknownLengthEofIsTrustworthy(h({}), 1024), isFalse);
      expect(
          unknownLengthEofIsTrustworthy(
              h({
                'connection': ['keep-alive']
              }),
              1024),
          isFalse,
          reason: 'no completion signal → possible truncation → reject');
    });
  });

  group('unknownLengthEofIsTrustworthy trust matrix (P2 #29)', () {
    test(
        'accepts HTTP/1.1 and HTTP/1.0 close-delimited clean EOF without Connection: close',
        () {
      expect(
        unknownLengthEofIsTrustworthy(
          h({}),
          4096,
          httpVersion: '1.1',
          socketClosedCleanly: true,
        ),
        isTrue,
      );
      expect(
        unknownLengthEofIsTrustworthy(
          h({}),
          4096,
          httpVersion: '1.0',
          socketClosedCleanly: true,
        ),
        isTrue,
      );
    });

    test('rejects HTTP/1.1 when socketClosedCleanly is false or HTTP/2 is used',
        () {
      expect(
        unknownLengthEofIsTrustworthy(
          h({}),
          4096,
          httpVersion: '1.1',
          socketClosedCleanly: false,
        ),
        isFalse,
      );
      expect(
        unknownLengthEofIsTrustworthy(
          h({}),
          4096,
          httpVersion: '2.0',
          socketClosedCleanly: true,
        ),
        isFalse,
      );
    });

    test('rejects explicit Connection: keep-alive even on HTTP/1.1 clean EOF',
        () {
      expect(
        unknownLengthEofIsTrustworthy(
          h({
            'connection': ['keep-alive'],
          }),
          4096,
          httpVersion: '1.1',
          socketClosedCleanly: true,
        ),
        isFalse,
      );
    });

    test(
        'E2E: HttpTransferJob completes on real HTTP/1.1 close-delimited server without Connection: close',
        () async {
      HttpOverrides.global = null;
      final bodyBytes =
          utf8.encode('HTTP/1.1 close-delimited body payload ' * 64);
      final serverSocket =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final tempDir =
          await Directory.systemTemp.createTemp('p2_29_close_delimited_');

      serverSocket.listen((socket) async {
        // Drain request headers briefly before replying
        socket.listen((_) {}, onError: (_) {});
        const rawResponse =
            'HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n\r\n';
        socket.add(ascii.encode(rawResponse));
        socket.add(bodyBytes);
        await socket.flush();
        await socket.close();
      });

      final targetPath = '${tempDir.path}/close_delimited.bin';
      final tempPath = '${tempDir.path}/close_delimited.bin.tmp';
      final url = 'http://127.0.0.1:${serverSocket.port}/stream.bin';
      final receivePort = ReceivePort();

      final cmd = DownloadCommand(
        taskId: 'p2-29-close-delimited',
        url: url,
        punyUrl: url,
        localFilePath: targetPath,
        tempFilePath: tempPath,
        knownFileSize: 0,
        threadCount: 1,
        supportsResume: false,
      );
      final job = HttpTransferJob(cmd, receivePort.sendPort);

      try {
        await job.run();
        final outFile = File(targetPath);
        expect(await outFile.exists(), isTrue);
        expect(await outFile.readAsBytes(), equals(bodyBytes));
      } finally {
        receivePort.close();
        await serverSocket.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });
}
