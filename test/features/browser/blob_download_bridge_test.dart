import 'dart:convert';
import 'dart:io';

import 'package:dmx/features/browser/services/blob_download_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;
  late BlobDownloadBridge bridge;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('blob_bridge_test_');
    bridge = BlobDownloadBridge();
  });

  tearDown(() async {
    await bridge.dispose();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('BlobDownloadBridge', () {
    test('detects blob: and data: URLs case-insensitively', () {
      expect(BlobDownloadBridge.isBlobOrDataUrl('blob:https://example.com/123'),
          isTrue);
      expect(BlobDownloadBridge.isBlobOrDataUrl('BLOB:https://a.com/x'), isTrue);
      expect(
          BlobDownloadBridge.isBlobOrDataUrl('data:text/plain;base64,SGVsbG8='),
          isTrue);
      expect(BlobDownloadBridge.isBlobOrDataUrl('https://example.com/a.zip'),
          isFalse);
      expect(BlobDownloadBridge.isBlobOrDataUrl('magnet:?xt=urn:btih:abc'),
          isFalse);
    });

    test('saves base64 data: URI to file atomically', () async {
      final payload = base64Encode(utf8.encode('Hello XDM World!'));
      final res = await bridge.saveDataUri(
        dataUri: 'data:text/plain;base64,$payload',
        targetDirectory: tempDir.path,
        suggestedName: 'greeting.txt',
      );

      expect(res.success, isTrue);
      expect(res.fileName, 'greeting.txt');
      expect(res.byteCount, 16);
      expect(res.mimeType, 'text/plain');
      expect(File(res.filePath!).readAsStringSync(), 'Hello XDM World!');
      expect(File('${res.filePath!}.part').existsSync(), isFalse);
    });

    test('saves percent-encoded data: URI and infers extension from MIME',
        () async {
      final res = await bridge.saveDataUri(
        dataUri: 'data:application/json,{"ok"%3Atrue}',
        targetDirectory: tempDir.path,
        suggestedName: 'config',
      );

      expect(res.success, isTrue);
      expect(res.fileName, 'config.json');
      expect(File(res.filePath!).readAsStringSync(), '{"ok":true}');
    });

    test('streams chunked blob: transfer and renames .part to final file',
        () async {
      final prepared = await bridge.prepareBlobTransfer(
        targetDirectory: tempDir.path,
        suggestedName: 'archive.zip',
        mimeType: 'application/zip',
      );

      final part1 = utf8.encode('PK_HEADER_');
      final part2 = utf8.encode('PAYLOAD_END');

      await bridge.handleJsMessage(jsonEncode({
        'transferId': prepared.transferId,
        'type': 'start',
        'size': part1.length + part2.length,
        'mime': 'application/zip',
      }));
      await bridge.handleJsMessage(jsonEncode({
        'transferId': prepared.transferId,
        'type': 'chunk',
        'data': base64Encode(part1),
      }));
      await bridge.handleJsMessage(jsonEncode({
        'transferId': prepared.transferId,
        'type': 'chunk',
        'data': base64Encode(part2),
      }));
      await bridge.handleJsMessage(jsonEncode({
        'transferId': prepared.transferId,
        'type': 'end',
      }));

      final res = await prepared.future;
      expect(res.success, isTrue);
      expect(res.fileName, 'archive.zip');
      expect(res.byteCount, part1.length + part2.length);
      expect(File(res.filePath!).readAsStringSync(), 'PK_HEADER_PAYLOAD_END');
      expect(File('${res.filePath!}.part').existsSync(), isFalse);
    });

    test('rejects blob: transfer exceeding 500 MB cap and cleans up .part',
        () async {
      final prepared = await bridge.prepareBlobTransfer(
        targetDirectory: tempDir.path,
        suggestedName: 'huge.bin',
      );

      await bridge.handleJsMessage(jsonEncode({
        'transferId': prepared.transferId,
        'type': 'start',
        'size': BlobDownloadBridge.maxBytes + 1,
      }));

      final res = await prepared.future;
      expect(res.success, isFalse);
      expect(res.errorMessage, contains('500 MB'));
      expect(tempDir.listSync(), isEmpty);
    });

    test('cleans up .part file on JS error message', () async {
      final prepared = await bridge.prepareBlobTransfer(
        targetDirectory: tempDir.path,
        suggestedName: 'broken.pdf',
        mimeType: 'application/pdf',
      );

      await bridge.handleJsMessage(jsonEncode({
        'transferId': prepared.transferId,
        'type': 'error',
        'error': 'Failed to fetch',
      }));

      final res = await prepared.future;
      expect(res.success, isFalse);
      expect(res.errorMessage, 'Failed to fetch');
      expect(tempDir.listSync(), isEmpty);
    });
  });
}
