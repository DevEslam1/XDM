import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dmx/core/domain/torrent_models.dart';
import 'package:dmx/core/services/engine/engine_models.dart';
import 'package:dmx/core/services/engine/torrent_download_handler.dart';
import 'package:dmx/core/services/engine/torrent_file_normalizer.dart';
import 'package:dmx/core/services/torrent_service_stub.dart';
import 'package:dmx/core/utils/bencode_decoder.dart';
import 'package:dmx/core/utils/file_utils.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _HeuristicGateFakeTorrentService extends TorrentServiceStub {
  final StreamController<Map<int, TorrentUpdateInfo>> controller;
  final List<TorrentFileItem> fileItems;
  int nextId = 77;

  _HeuristicGateFakeTorrentService(this.controller, this.fileItems);

  @override
  bool get isSupported => true;
  @override
  bool get isInitialized => true;
  @override
  Stream<Map<int, TorrentUpdateInfo>> get torrentUpdates => controller.stream;
  @override
  int addMagnet(String magnetUri, String savePath, {List<int>? resumeData}) =>
      nextId;
  @override
  bool isTorrentAlive(int id) => true;
  @override
  List<TorrentFileItem> getFiles(int id) => fileItems;
  @override
  Future<void> pauseTorrent(int id) async {}
  @override
  void removeTorrent(int id,
      {bool deleteFiles = false, bool deleteResumeData = false}) {}
}

String _bencodeString(String s) => '${utf8.encode(s).length}:$s';

Uint8List _buildV2FileTreeTorrent(Map<String, dynamic> tree) {
  String encodeNode(dynamic node) {
    if (node is int) return 'i${node}e';
    if (node is String) return _bencodeString(node);
    if (node is Map<String, dynamic>) {
      final keys = node.keys.toList()..sort();
      final sb = StringBuffer('d');
      for (final k in keys) {
        sb.write(_bencodeString(k));
        sb.write(encodeNode(node[k]));
      }
      sb.write('e');
      return sb.toString();
    }
    throw ArgumentError('Unsupported node: $node');
  }

  final info = {
    'file tree': tree,
    'meta version': 2,
    'name': 'v2_corpus',
  };
  final root = {'info': info};
  return Uint8List.fromList(utf8.encode(encodeNode(root)));
}

Uint8List _buildV1MultiFileTorrent(List<List<String>> paths) {
  final sb = StringBuffer('d4:infod5:filesl');
  for (final segs in paths) {
    sb.write('d6:lengthi128e4:pathl');
    for (final seg in segs) {
      sb.write(_bencodeString(seg));
    }
    sb.write('ee');
  }
  sb.write(
      'e4:name4:root12:piece lengthi32768e6:pieces20:aaaaaaaaaaaaaaaaaaaaee');
  return Uint8List.fromList(utf8.encode(sb.toString()));
}

Uint8List _buildSingleFileTorrent(String name) {
  final sb = StringBuffer('d4:infod6:lengthi256e4:name');
  sb.write(_bencodeString(name));
  sb.write('12:piece lengthi32768e6:pieces20:aaaaaaaaaaaaaaaaaaaaee');
  return Uint8List.fromList(utf8.encode(sb.toString()));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FIX(25): scanTorrentFilesOnDisk heuristic & completion-gate isolation',
      () {
    test(
        'all disk-scan heuristics set progressEstimated=true and isComplete=false',
        () {
      final tmp = Directory.systemTemp.createTempSync('dmx_fix25_scan_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      // 1. Partial file (< declared length, non-zero head)
      File(p.join(tmp.path, 'partial.bin'))
          .writeAsBytesSync(List<int>.filled(40, 7));
      // 2. Full-length head+tail non-zero file (still unverified by piece hash)
      File(p.join(tmp.path, 'full_probe.bin'))
          .writeAsBytesSync(List<int>.filled(100, 9));
      // 3. Large file with non-zero head and zero tail (50% heuristic)
      final big = List<int>.filled(10000, 0)..fillRange(0, 4096, 5);
      File(p.join(tmp.path, 'half.bin')).writeAsBytesSync(big);
      // 4. Pre-allocated zero file
      File(p.join(tmp.path, 'prealloc.bin'))
          .writeAsBytesSync(List<int>.filled(100, 0));
      // 5. Stored downloadedBytes without authoritative non-estimated flag
      File(p.join(tmp.path, 'stored_unverified.bin'))
          .writeAsBytesSync(List<int>.filled(100, 3));

      final scan = scanTorrentFilesOnDisk(tmp.path, [
        {'name': 'partial.bin', 'length': 100},
        {'name': 'full_probe.bin', 'length': 100},
        {'name': 'half.bin', 'length': 10000},
        {'name': 'prealloc.bin', 'length': 100},
        {
          'name': 'stored_unverified.bin',
          'length': 100,
          'downloadedBytes': 100
        },
        {'name': 'absent.bin', 'length': 100},
      ]);

      expect(scan.files[0]['downloadedBytes'], 40);
      expect(scan.files[1]['downloadedBytes'], 100);
      expect(scan.files[2]['downloadedBytes'], 5000);
      expect(scan.files[3]['downloadedBytes'], 0);
      expect(scan.files[4]['downloadedBytes'], 100);
      expect(scan.files[5]['downloadedBytes'], 0);

      for (final f in scan.files) {
        expect(f['progressSource'], 'disk-scan');
        expect(f['progressEstimated'], isTrue,
            reason: '${f['name']} must carry progressEstimated=true');
        expect(f['isComplete'], isFalse,
            reason: '${f['name']} must never be marked isComplete=true');
      }
    });

    test('TorrentFileNormalizer never marks heuristic/disk-scan files complete',
        () {
      final tmp = Directory.systemTemp.createTempSync('dmx_fix25_norm_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      File(p.join(tmp.path, 'movie.mkv'))
          .writeAsBytesSync(List<int>.filled(1024, 1));

      final scan = scanTorrentFilesOnDisk(tmp.path, [
        {'name': 'movie.mkv', 'length': 1024, 'isComplete': true},
      ]);
      final normalized =
          TorrentFileNormalizer.normalizeTorrentFileList(scan.files);

      expect(normalized.total, 1);
      expect(normalized.done, 0,
          reason: 'Heuristic disk-scan rows must never count as completed');
      expect(normalized.hasEstimated, isTrue);
      expect(normalized.normalizedFiles.single['isComplete'], isFalse);
      expect(normalized.normalizedFiles.single['progressEstimated'], isTrue);
    });

    test(
        'TorrentDownloadHandler completion gate rejects heuristic disk-scan files',
        () async {
      final tmp = Directory.systemTemp.createTempSync('dmx_fix25_gate_');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => tmp.path,
      );
      addTearDown(() async {
        messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      File(p.join(tmp.path, 'payload.bin'))
          .writeAsBytesSync(List<int>.filled(1000, 4));
      final scan = scanTorrentFilesOnDisk(tmp.path, [
        {'name': 'payload.bin', 'length': 1000, 'selected': true},
      ]);

      final controller =
          StreamController<Map<int, TorrentUpdateInfo>>.broadcast();
      final fakeService = _HeuristicGateFakeTorrentService(controller, [
        TorrentFileItem(
          index: 0,
          name: 'payload.bin',
          size: 1000,
          downloadedBytes: 1000,
          selected: true,
        ),
      ]);
      final handler = TorrentDownloadHandler(torrentService: fakeService);
      final emitted = <DownloadProgress>[];
      final cancel = CancelToken();

      final future = handler.handleTorrentDownload(
        taskId: 'fix25-gate',
        torrentId: 77,
        url: 'magnet:?xt=urn:btih:2525252525252525252525252525252525252525',
        currentLocalFilePath: p.join(tmp.path, 'payload.bin'),
        knownFileSize: 1000,
        cancelToken: cancel,
        clientBuilder: (_) => Dio(),
        clientReleaser: (d) => d.close(force: true),
        onProgress: emitted.add,
        getTorrentFiles: () => scan.files,
      );

      await Future<void>.delayed(const Duration(milliseconds: 40));

      // Even if torrent-level progress reads 1.0 while still downloading,
      // heuristic disk-scan rows must block premature completion.
      controller.add({
        77: TorrentUpdateInfo(
          id: 77,
          name: 'payload',
          progress: 1.0,
          downloadRate: 0,
          uploadRate: 0,
          totalDone: 1000,
          totalWanted: 1000,
          totalWantedDone: 1000,
          hasMetadata: true,
          state: TorrentState.downloading,
          isPaused: false,
          stateLabel: 'downloading',
        ),
      });
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(
        emitted.where((e) =>
            e.cycleState == CycleState.completed ||
            e.cycleState == CycleState.seeding),
        isEmpty,
        reason: 'Heuristic disk-scan files must never trigger completion',
      );

      // Authoritative seeding with real native fileProgress completes cleanly.
      controller.add({
        77: TorrentUpdateInfo(
          id: 77,
          name: 'payload',
          progress: 1.0,
          downloadRate: 0,
          uploadRate: 0,
          totalDone: 1000,
          totalWanted: 1000,
          totalWantedDone: 1000,
          hasMetadata: true,
          state: TorrentState.seeding,
          isPaused: false,
          stateLabel: 'seeding',
          fileProgress: const [1000],
        ),
      });
      await future.timeout(const Duration(seconds: 2));
      await controller.close();

      expect(
        emitted.where((e) =>
            e.cycleState == CycleState.completed ||
            e.cycleState == CycleState.seeding),
        isNotEmpty,
      );
    });
  });

  group(
      'Gate D: Path-traversal corpus for torrent file trees & scanTorrentFilesOnDisk',
      () {
    test('scanTorrentFilesOnDisk blocks full Gate D traversal corpus', () {
      final rootParent =
          Directory.systemTemp.createTempSync('dmx_gate_d_parent_');
      final saveRoot = Directory(p.join(rootParent.path, 'save_root'))
        ..createSync();
      final outsideDir = Directory(p.join(rootParent.path, 'outside'))
        ..createSync();
      final outsideFile = File(p.join(outsideDir.path, 'secret.bin'))
        ..writeAsBytesSync(List<int>.filled(256, 42));
      final validFile = File(p.join(saveRoot.path, 'sub', 'legit.bin'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(List<int>.filled(64, 1));

      addTearDown(() {
        if (rootParent.existsSync()) rootParent.deleteSync(recursive: true);
      });

      final traversalCorpus = <String>[
        '../outside/secret.bin',
        '..\\outside\\secret.bin',
        'sub/../../outside/secret.bin',
        'sub\\..\\..\\outside\\secret.bin',
        '../save_root_sibling/secret.bin',
        '/etc/passwd',
        '\\Windows\\System32\\cmd.exe',
        '//server/share/secret.bin',
        '\\\\server\\share\\secret.bin',
        'C:\\outside\\secret.bin',
        'C:/outside/secret.bin',
        'D:secret.bin',
        outsideFile.path,
        'legit.bin\x00../../outside/secret.bin',
        '%2e%2e/outside/secret.bin',
        '..%2foutside%2fsecret.bin',
        '%2e%2e%5coutside%5csecret.bin',
        'sub/.. /../outside/secret.bin',
        '.',
        '..',
      ];

      for (final malicious in traversalCorpus) {
        expect(
          isSafeTorrentRelPath(saveRoot.path, malicious),
          isFalse,
          reason: 'Gate D failed to reject traversal path "$malicious"',
        );
      }

      expect(isSafeTorrentRelPath(saveRoot.path, 'sub/legit.bin'), isTrue);

      final scan = scanTorrentFilesOnDisk(saveRoot.path, [
        for (final bad in traversalCorpus) {'name': bad, 'length': 256},
        {'name': 'sub/legit.bin', 'length': 128},
      ]);

      // Only legit.bin (64 bytes) may be scanned; every traversal entry must be 0.
      expect(scan.total, 64);
      for (var i = 0; i < traversalCorpus.length; i++) {
        expect(
          scan.files[i]['downloadedBytes'],
          0,
          reason:
              'Traversal entry "${traversalCorpus[i]}" leaked bytes from disk',
        );
      }
      expect(scan.files.last['downloadedBytes'], 64);
      expect(validFile.existsSync(), isTrue);

      // Optional symlink escape check (when OS grants symlink creation).
      final linkPath = p.join(saveRoot.path, 'escape_link.bin');
      try {
        Link(linkPath).createSync(outsideFile.path);
        expect(isSafeTorrentRelPath(saveRoot.path, 'escape_link.bin'), isFalse);
        final symScan = scanTorrentFilesOnDisk(saveRoot.path, [
          {'name': 'escape_link.bin', 'length': 256},
        ]);
        expect(symScan.total, 0);
      } on FileSystemException {
        // Unprivileged Windows environments may disallow symlink creation.
      }
    });

    test(
        'BencodeDecoder.parseTorrentBytes sanitizes v1, v2 file tree, and single-file Gate D corpus',
        () {
      final root = Directory.systemTemp.createTempSync('dmx_gate_d_bencode_');
      addTearDown(() {
        if (root.existsSync()) root.deleteSync(recursive: true);
      });

      // 1. v1 multi-file traversal corpus
      final v1Bytes = _buildV1MultiFileTorrent([
        ['..', '..', 'etc', 'passwd'],
        ['..\\..\\Windows', 'evil.dll'],
        ['C:', 'Users', 'Public', 'pwn.exe'],
        ['D:relative.txt'],
        ['/etc', 'shadow'],
        ['sub/../../escape', 'a.bin'],
        ['null\x00byte.txt'],
        ['..', '..'],
      ]);
      final v1Meta = BencodeDecoder.parseTorrentBytes(v1Bytes);
      expect(v1Meta, isNotNull);
      for (final f in (v1Meta!['files'] as List)) {
        final name = (f as Map)['name'] as String;
        expect(
          isSafeTorrentRelPath(root.path, name),
          isTrue,
          reason: 'Unsafe v1 parsed path leaked: "$name"',
        );
      }

      // 2. v2 BEP-52 file tree traversal corpus
      final v2Bytes = _buildV2FileTreeTorrent({
        '..': {
          '..': {
            'secret.txt': {
              '': {'length': 100}
            },
          },
        },
        'C:': {
          'pwn.exe': {
            '': {'length': 200}
          },
        },
        '/etc': {
          'passwd': {
            '': {'length': 50}
          },
        },
        'bad\x00dir': {
          'ok.bin': {
            '': {'length': 30}
          },
        },
      });
      final v2Meta = BencodeDecoder.parseTorrentBytes(v2Bytes);
      expect(v2Meta, isNotNull);
      for (final f in (v2Meta!['files'] as List)) {
        final name = (f as Map)['name'] as String;
        expect(
          isSafeTorrentRelPath(root.path, name),
          isTrue,
          reason: 'Unsafe v2 parsed path leaked: "$name"',
        );
      }

      // 3. Single-file torrent name traversal corpus
      for (final maliciousName in [
        '../../etc/cron.d/pwn',
        '..\\..\\Windows\\pwn.exe',
        'C:\\Windows\\System32\\pwn.exe',
        'evil\x00.txt',
        '..',
      ]) {
        final singleMeta = BencodeDecoder.parseTorrentBytes(
            _buildSingleFileTorrent(maliciousName));
        expect(singleMeta, isNotNull);
        final fileName =
            ((singleMeta!['files'] as List).single as Map)['name'] as String;
        expect(
          isSafeTorrentRelPath(root.path, fileName),
          isTrue,
          reason: 'Unsafe single-file parsed name leaked: "$fileName"',
        );
      }
    });
  });
}
