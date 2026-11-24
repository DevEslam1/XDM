import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dmx/core/services/download_journal.dart';
import 'package:dmx/core/services/engine/engine_models.dart';
import 'package:dmx/core/services/engine/http_transfer_job.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/scriptable_http_server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Gate F (Windows) — rename sharing-violation resilience', () {
    late Directory tempDir;

    setUp(() async {
      HttpOverrides.global = null;
      tempDir = await Directory.systemTemp.createTemp('gate_f_win_rename_');
    });

    tearDown(() async {
      StateStore.instance.renameOverrideForTesting = null;
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    FileSystemException sharingViolation(String path) => FileSystemException(
          'Cannot rename file',
          path,
          const OSError(
            'The process cannot access the file because it is being used by another process.',
            32,
          ),
        );

    test(
        'StateStore.save recovers from Windows errno 32 sharing violation via .tmp2 fallback',
        () async {
      final tempPath = '${tempDir.path}/win_state_tmp2.bin.tmp';
      const taskId = 'win-f-tmp2';
      final initialState = TransferState(
        totalSize: 4096,
        threadCount: 1,
        chunks: [ChunkState(start: 0, end: 4095, downloaded: 1024)],
        url: 'https://example.com/win.bin',
      );
      await StateStore.save(tempPath, initialState,
          durable: true, taskId: taskId);

      // Fail primary .tmp rename with Windows errno 32, allow .tmp2 rename.
      var renameCalls = 0;
      StateStore.instance.renameOverrideForTesting = (src, dst) async {
        renameCalls++;
        if (renameCalls == 1) {
          throw sharingViolation(dst);
        }
        await src.rename(dst);
      };

      final updated = initialState.clone()
        ..chunks[0].downloaded = 3072
        ..etag = '"win-v2"';
      await StateStore.save(tempPath, updated, durable: true, taskId: taskId);

      expect(renameCalls, equals(2));
      final loaded = await StateStore.load(tempPath, taskId: taskId);
      expect(loaded, isNotNull);
      expect(loaded!.chunks.single.downloaded, equals(3072));
      expect(loaded.etag, equals('"win-v2"'));
      final targetPath = StateStore.instance.pathFor(tempPath, taskId: taskId);
      expect(await File('$targetPath.tmp').exists(), isFalse);
      expect(await File('$targetPath.tmp2').exists(), isFalse);
    });

    test(
        'StateStore.save recovers when BOTH .tmp and .tmp2 renames hit Windows errno 32',
        () async {
      final tempPath = '${tempDir.path}/win_state_direct.bin.tmp';
      const taskId = 'win-f-direct';
      final initialState = TransferState(
        totalSize: 4096,
        threadCount: 1,
        chunks: [ChunkState(start: 0, end: 4095, downloaded: 512)],
        url: 'https://example.com/win2.bin',
      );
      await StateStore.save(tempPath, initialState,
          durable: true, taskId: taskId);

      var renameCalls = 0;
      StateStore.instance.renameOverrideForTesting = (src, dst) async {
        renameCalls++;
        throw sharingViolation(dst);
      };

      final updated = initialState.clone()..chunks[0].downloaded = 4096;
      await StateStore.save(tempPath, updated, durable: true, taskId: taskId);

      expect(renameCalls, equals(2));
      final loaded = await StateStore.load(tempPath, taskId: taskId);
      expect(loaded, isNotNull);
      expect(loaded!.chunks.single.downloaded, equals(4096));
    });

    test(
        'HttpTransferJob._finalize retries transient Windows errno 32 rename sharing violations',
        () async {
      const totalSize = 64 * 1024;
      final payload = Uint8List.fromList(
        List.generate(totalSize, (i) => (i * 19 + 5) & 0xFF),
      );
      final expectedSha256 = sha256.convert(payload).toString();

      final server = ScriptableHttpServer();
      await server.start();
      server.setPayload(payload, etag: '"win-finalize-retry"');

      final targetPath = '${tempDir.path}/win_finalize_retry.bin';
      final tempPath = '${tempDir.path}/win_finalize_retry.bin.tmp';
      final url = server.urlFor('/win_finalize_retry.bin');
      final receivePort = ReceivePort();

      final job = HttpTransferJob(
        DownloadCommand(
          taskId: 'win-finalize-retry',
          url: url,
          punyUrl: url,
          localFilePath: targetPath,
          tempFilePath: tempPath,
          knownFileSize: totalSize,
          threadCount: 1,
          supportsResume: true,
        ),
        receivePort.sendPort,
      );

      var renameAttempts = 0;
      job.finalizeRenameOverrideForTesting = (src, dst) async {
        renameAttempts++;
        if (renameAttempts <= 2) {
          throw sharingViolation(dst);
        }
        await File(src).rename(dst);
      };

      try {
        await job.run();
      } finally {
        receivePort.close();
        await server.stop();
      }

      expect(renameAttempts, equals(3));
      expect(await File(targetPath).exists(), isTrue);
      expect(await File(tempPath).exists(), isFalse);
      expect(
        sha256.convert(await File(targetPath).readAsBytes()).toString(),
        equals(expectedSha256),
      );
    });

    test(
        'HttpTransferJob._finalize falls back to verified stream copy when Windows errno 32 persists across all 5 retries',
        () async {
      const totalSize = 64 * 1024;
      final payload = Uint8List.fromList(
        List.generate(totalSize, (i) => (i * 29 + 3) & 0xFF),
      );
      final expectedSha256 = sha256.convert(payload).toString();

      final server = ScriptableHttpServer();
      await server.start();
      server.setPayload(payload, etag: '"win-finalize-copy"');

      final targetPath = '${tempDir.path}/win_finalize_copy.bin';
      final tempPath = '${tempDir.path}/win_finalize_copy.bin.tmp';
      final url = server.urlFor('/win_finalize_copy.bin');
      final receivePort = ReceivePort();

      final job = HttpTransferJob(
        DownloadCommand(
          taskId: 'win-finalize-copy',
          url: url,
          punyUrl: url,
          localFilePath: targetPath,
          tempFilePath: tempPath,
          knownFileSize: totalSize,
          threadCount: 1,
          supportsResume: true,
        ),
        receivePort.sendPort,
      );

      var renameAttempts = 0;
      job.finalizeRenameOverrideForTesting = (src, dst) async {
        renameAttempts++;
        throw sharingViolation(dst);
      };

      try {
        await job.run();
      } finally {
        receivePort.close();
        await server.stop();
      }

      expect(renameAttempts, equals(5));
      expect(await File(targetPath).exists(), isTrue);
      expect(await File(tempPath).exists(), isFalse);
      expect(
        sha256.convert(await File(targetPath).readAsBytes()).toString(),
        equals(expectedSha256),
      );
    });
  });
}
