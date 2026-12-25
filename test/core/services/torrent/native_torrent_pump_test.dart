import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dmx/core/domain/torrent_models.dart';
import 'package:dmx/core/interfaces/i_torrent_native.dart';
import 'package:dmx/core/services/torrent/libtorrent_native_impl.dart';
import 'package:dmx/core/services/torrent/native_torrent_pump.dart';
import 'package:flutter_test/flutter_test.dart';

NativePumpSessionBackend _create10kPumpBackend() => _Huge10kPumpBackend();

class _Huge10kPumpBackend implements NativePumpSessionBackend {
  static const int fileCount = 10000;
  static const int pieceCount = 2000;
  static const int peerCount = 32;

  final Map<int, String> _names = {};
  final Set<int> _filesSent = {};
  final Map<int, List<int>> _priorities = {};
  final Set<int> _prioritiesSent = {};
  late final List<NativeFileInfo> _files;
  late final List<PeerConnectionQuality> _peers;
  late final List<bool> _pieces;
  int _tick = 0;

  @override
  String open({
    required String listenInterface,
    required NativeBtConfig config,
  }) {
    _files = List<NativeFileInfo>.generate(
      fileCount,
      (i) => NativeFileInfo(
        index: i,
        name: 'chunk_$i.bin',
        path: 'pack/sub_${i ~/ 100}/chunk_$i.bin',
        size: 1024 * 1024,
        isStreamable: false,
      ),
      growable: false,
    );
    _peers = List<PeerConnectionQuality>.generate(
      peerCount,
      (i) => PeerConnectionQuality(
        ip: '10.0.0.${i + 1}',
        port: 6881 + i,
        client: 'libtorrent/2.0.11',
        downloadSpeed: 50000.0 + i * 100,
        uploadSpeed: 10000.0,
        progress: 0.5,
        isSeed: i.isEven,
        isEncrypted: true,
        isOutgoing: true,
      ),
      growable: false,
    );
    _pieces = List<bool>.generate(
      pieceCount,
      (i) => i < pieceCount ~/ 2,
      growable: false,
    );
    return '2.0.11-pump-test';
  }

  @override
  void close() {
    _names.clear();
    _filesSent.clear();
    _priorities.clear();
    _prioritiesSent.clear();
  }

  @override
  void configureSession(NativeBtConfig config) {}

  @override
  void setDownloadLimit(int bps) {}

  @override
  void setUploadLimit(int bps) {}

  @override
  Future<void> setProxy({
    required String host,
    required int port,
    required int type,
    String? username,
    String? password,
  }) async {}

  @override
  void addMagnet({
    required int externalId,
    required String magnetUri,
    required String savePath,
    required bool streamOnly,
    required List<int>? resumeData,
    required String initialName,
    required String infoHashV1,
    required String infoHashV2,
  }) {
    _names[externalId] =
        initialName.isNotEmpty ? initialName : 'Huge10kTorrent';
    _priorities[externalId] = Int32List(fileCount)..fillRange(0, fileCount, 4);
  }

  @override
  void addTorrentFile({
    required int externalId,
    required String filePath,
    required String savePath,
    required bool streamOnly,
    required List<int>? resumeData,
    required String initialName,
    required String infoHashV1,
    required String infoHashV2,
  }) {
    _names[externalId] =
        initialName.isNotEmpty ? initialName : 'Huge10kTorrent';
    _priorities[externalId] = Int32List(fileCount)..fillRange(0, fileCount, 4);
  }

  @override
  void removeTorrent(int id, {required bool deleteFiles}) {
    _names.remove(id);
    _filesSent.remove(id);
    _priorities.remove(id);
    _prioritiesSent.remove(id);
  }

  @override
  void pauseTorrent(int id, {required bool graceful}) {}

  @override
  void resumeTorrent(int id) {}

  @override
  void recheckTorrent(int id) {}

  @override
  bool moveStorage(int id, String newPath, {int flags = 0}) => false;
  @override
  void setTorrentDownloadLimit(int id, int bps) {}
  @override
  void setTorrentUploadLimit(int id, int bps) {}

  @override
  void setFilePriorities(int id, List<int> priorities) {
    _priorities[id] = Int32List.fromList(priorities);
    _prioritiesSent.remove(id);
  }

  @override
  void addTracker(int id, String trackerUrl, int tier) {}

  @override
  void removeTracker(int id, String trackerUrl) {}

  @override
  List<NativeTrackerInfo> getTrackers(int id) => const [];

  @override
  void announceNow(int id) {}

  @override
  void setSequentialDownload(int id, bool enabled) {}

  @override
  void setSuperSeeding(int id, bool enabled) {}

  @override
  void setPieceDeadline(int id, int pieceIndex, int deadlineMs) {}

  @override
  void setPeerPollingEnabled(int id, bool enabled) {}

  @override
  List<PeerConnectionQuality> getPeersNow(int id) => const [];

  @override
  void addWebSeed(int id, String url) {}

  @override
  void removeWebSeed(int id, String url) {}

  @override
  List<String> getWebSeeds(int id) => const [];

  @override
  List<int>? saveResumeData(int id) => const [1, 2, 3, 4];

  @override
  NativePumpSnapshot poll(int sequence) {
    final sw = Stopwatch()..start();
    _tick++;
    final isolateName = Isolate.current.debugName ?? '';
    final statuses = <int, NativeTorrentStatus>{};
    final filesOut = <int, List<NativeFileInfo>>{};
    final peersOut = <int, List<PeerConnectionQuality>>{};
    final unchangedPriorities = <int>{};

    for (final entry in _names.entries) {
      final id = entry.key;
      if (_filesSent.add(id)) {
        filesOut[id] = _files;
      }

      final fileProgress = Int64List(fileCount);
      final delta = _tick * 4096;
      for (var i = 0; i < fileCount; i++) {
        fileProgress[i] = (delta + i) % (1024 * 1024);
      }

      List<int> priorities = const [];
      if (_prioritiesSent.add(id)) {
        priorities = _priorities[id] ?? const [];
      } else {
        unchangedPriorities.add(id);
      }

      statuses[id] = NativeTorrentStatus(
        id: id,
        name: entry.value,
        savePath: '/tmp/downloads',
        errorMsg: '',
        state: 2,
        stateLabel: 'Downloading ($isolateName)',
        progress: ((_tick % 100) / 100.0).clamp(0.0, 1.0),
        downloadRate: 1024 * 1024,
        uploadRate: 128 * 1024,
        totalDone: _tick * 65536,
        totalWanted: fileCount * 1024 * 1024,
        totalWantedDone: _tick * 65536,
        totalUploaded: _tick * 8192,
        numPeers: peerCount,
        numSeeds: peerCount ~/ 2,
        numPieces: pieceCount,
        piecesDone: pieceCount ~/ 2,
        pieces: _pieces,
        isPaused: false,
        isFinished: false,
        hasMetadata: true,
        queuePosition: 0,
        fileProgress: fileProgress,
        filePriorities: priorities,
        infoHashV1: '1111111111111111111111111111111111111111',
      );
      peersOut[id] = _peers;
    }

    sw.stop();
    final alerts = _tick == 1
        ? [
            NativeAlertEvent(
              type: TorrentAlertType.metadataReceived,
              alertCode: 38,
              torrentId: _names.keys.isNotEmpty ? _names.keys.first : -1,
              message: 'polled-on:$isolateName',
              timestamp: DateTime.now(),
            ),
          ]
        : const <NativeAlertEvent>[];

    return NativePumpSnapshot(
      statuses: statuses,
      files: filesOut,
      peers: peersOut,
      alerts: alerts,
      unchangedPrioritiesIds: unchangedPriorities,
      sequence: sequence,
      pollDurationUs: sw.elapsedMicroseconds,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FIX(19): Native torrent polling isolate & jank gate', () {
    test(
        'runs polling on dedicated native-pump isolate and keeps UI p95 < 16ms at 60Hz for 10k files',
        () async {
      expect(LibtorrentNativeImpl.activeIsolateCountForTesting, 0);

      final native = LibtorrentNativeImpl(
        pumpBackendFactory: _create10kPumpBackend,
      );
      await native.init(pollInterval: const Duration(milliseconds: 16));
      expect(LibtorrentNativeImpl.activeIsolateCountForTesting, 1);
      expect(native.libraryVersion, '2.0.11-pump-test');

      final alerts = <NativeAlertEvent>[];
      final alertSub = native.alertStream.listen(alerts.add);

      final uiSnapshotUs = <int>[];
      final done = Completer<void>();
      late final StreamSubscription<Map<int, NativeTorrentStatus>> statusSub;

      final id = native.addMagnet(
        'magnet:?xt=urn:btih:1111111111111111111111111111111111111111&dn=Huge10kTorrent',
        '/tmp/downloads',
      );
      expect(id, greaterThan(0));

      statusSub = native.statusStream.listen((statuses) {
        final sw = Stopwatch()..start();
        final st = statuses[id];
        if (st != null) {
          // Exercise synchronous UI-isolate snapshot reads on every 60Hz frame.
          final cachedFiles = native.getFiles(id);
          final cachedProgress = native.getFileProgress(id);
          final cachedPriorities = native.getFilePriorities(id);
          expect(cachedFiles.length, _Huge10kPumpBackend.fileCount);
          expect(cachedProgress.length, _Huge10kPumpBackend.fileCount);
          expect(cachedPriorities.length, _Huge10kPumpBackend.fileCount);
        }
        sw.stop();
        uiSnapshotUs.add(sw.elapsedMicroseconds);
        if (uiSnapshotUs.length >= 60 && !done.isCompleted) {
          done.complete();
        }
      });

      await done.future.timeout(const Duration(seconds: 10));
      await statusSub.cancel();
      await alertSub.cancel();

      // Verify polling executed inside the dedicated pump isolate, not main.
      final st = native.getTorrentStatus(id);
      expect(st, isNotNull);
      expect(st!.stateLabel, contains('dmx_native_torrent_pump'));
      expect(alerts.any((a) => a.message.contains('dmx_native_torrent_pump')),
          isTrue);

      // Verify peers and pieces were polled off-isolate and cached cleanly.
      final peers = await native.getPeers(id);
      expect(peers.length, _Huge10kPumpBackend.peerCount);
      expect(st.pieces.length, _Huge10kPumpBackend.pieceCount);
      expect(st.piecesDone, _Huge10kPumpBackend.pieceCount ~/ 2);

      // Verify 60Hz UI-isolate processing budget: p95 < 16ms (16,000 us).
      final sorted = List<int>.from(uiSnapshotUs)..sort();
      final p95Index = ((sorted.length - 1) * 0.95).ceil();
      final p95Us = sorted[p95Index];
      final p95Ms = p95Us / 1000.0;
      expect(
        p95Ms,
        lessThan(16.0),
        reason:
            'UI-isolate 10k-file snapshot processing p95=${p95Ms.toStringAsFixed(3)}ms must stay < 16ms',
      );

      // Verify zero leaked isolates on dispose.
      await native.dispose();
      expect(LibtorrentNativeImpl.activeIsolateCountForTesting, 0);
    });

    test('zero leaked isolates across repeated init/dispose lifecycles',
        () async {
      expect(LibtorrentNativeImpl.activeIsolateCountForTesting, 0);

      for (var i = 0; i < 3; i++) {
        final native = LibtorrentNativeImpl(
          pumpBackendFactory: _create10kPumpBackend,
        );
        await native.init(pollInterval: const Duration(milliseconds: 50));
        expect(LibtorrentNativeImpl.activeIsolateCountForTesting, 1);
        native.addMagnet(
          'magnet:?xt=urn:btih:2222222222222222222222222222222222222222',
          '/tmp/downloads_$i',
        );
        await native.dispose();
        expect(LibtorrentNativeImpl.activeIsolateCountForTesting, 0);
      }
    });
  });
}
