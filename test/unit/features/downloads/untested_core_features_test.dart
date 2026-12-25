import 'dart:async';
import 'dart:io';

import 'package:dmx/core/domain/torrent_models.dart';
import 'package:dmx/core/interfaces/i_torrent_native.dart';
import 'package:dmx/core/services/database_service.dart';
import 'package:dmx/core/services/torrent/fake_torrent_native.dart';
import 'package:dmx/core/services/torrent_service_ffi.dart';
import 'package:dmx/features/downloads/data/drift_task_repository.dart';
import 'package:dmx/features/downloads/data/drift_task_snapshot_store.dart';
import 'package:dmx/features/downloads/domain/commands/download_commands.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:dmx/features/downloads/provider/torrent_provider.dart';
import 'package:dmx/features/downloads/services/download_engine_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../helpers/fake_download_engine.dart';
import '../../../helpers/fake_torrent_service.dart';

DownloadTask _makeTask(
  String id, {
  String url = 'https://example.com/file.zip',
  DownloadStatus status = DownloadStatus.queued,
  int? torrentId,
}) {
  final now = DateTime.now();
  return DownloadTask(
    id: id,
    url: url,
    fileName: '$id.zip',
    category: 'Archive',
    fileSize: 1024 * 1024,
    downloadedBytes: 0,
    savePath: '/tmp',
    localFilePath: '/tmp/$id.zip',
    tempFilePath: '/tmp/$id.zip.part',
    threadCount: 4,
    status: status,
    createdAt: now,
    updatedAt: now,
    torrentId: torrentId,
  );
}

TorrentUpdateInfo _makeTorrentInfo(int id, {String name = 'Ubuntu', double progress = 0.5}) {
  final done = (1024 * 1024 * progress).round();
  return TorrentUpdateInfo(
    id: id,
    name: name,
    progress: progress,
    downloadRate: 1024 * 500,
    uploadRate: 0,
    totalDone: done,
    totalWanted: 1024 * 1024,
    totalWantedDone: done,
    numPeers: 10,
    numSeeds: 4,
    stateLabel: 'Downloading',
    isPaused: false,
    hasMetadata: true,
  );
}

class _ExactStreamTorrentService extends FakeITorrentService {
  final StreamController<Map<int, TorrentUpdateInfo>> _ctrl =
      StreamController<Map<int, TorrentUpdateInfo>>.broadcast();

  @override
  Stream<Map<int, TorrentUpdateInfo>> get torrentUpdates => _ctrl.stream;

  void pushExactUpdate(Map<int, TorrentUpdateInfo> snapshot) {
    _ctrl.add(snapshot);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TaskStateMapper', () {
    test('maps every CycleState exhaustively to DownloadStatus and DomainDownloadState', () {
      for (final cycle in CycleState.values) {
        final status = TaskStateMapper.toDownloadStatus(cycle);
        final domain = TaskStateMapper.cycleStateToDomain(cycle);
        expect(status, isA<DownloadStatus>());
        expect(domain, isA<DomainDownloadState>());
      }

      expect(TaskStateMapper.toDownloadStatus(CycleState.merging), DownloadStatus.merging);
      expect(TaskStateMapper.toDownloadStatus(CycleState.seeding), DownloadStatus.completed);
      expect(TaskStateMapper.toDownloadStatus(CycleState.updatingLinks), DownloadStatus.paused);
      expect(TaskStateMapper.toDownloadStatus(CycleState.failed), DownloadStatus.failed);
      expect(TaskStateMapper.cycleStateToDomain(CycleState.retrying), DomainDownloadState.retrying);
    });

    test('round-trips DownloadStatus <-> DomainDownloadState and DownloadStatus -> CycleState', () {
      for (final status in DownloadStatus.values) {
        final domain = TaskStateMapper.downloadStatusToDomain(status);
        expect(TaskStateMapper.domainToDownloadStatus(domain), status);
        expect(TaskStateMapper.toCycleState(status), isA<CycleState>());
      }

      expect(
        TaskStateMapper.domainToDownloadStatus(DomainDownloadState.idle),
        DownloadStatus.queued,
      );
      expect(
        TaskStateMapper.domainToDownloadStatus(DomainDownloadState.completing),
        DownloadStatus.completed,
      );
    });
  });

  group('TorrentProvider', () {
    late _ExactStreamTorrentService fakeService;
    late TorrentProvider provider;

    setUp(() {
      fakeService = _ExactStreamTorrentService();
      provider = TorrentProvider(torrentService: fakeService);
    });

    tearDown(() {
      provider.dispose();
    });

    test('registers, retrieves, updates, and unregisters torrent stats cleanly', () {
      var notifications = 0;
      provider.addListener(() => notifications++);

      provider.registerTorrentId('task-1', 42);
      expect(provider.torrentIds['task-1'], 42);
      expect(provider.getStatsForTask('task-1'), isNull);

      final info = _makeTorrentInfo(42, progress: 0.4);
      provider.updateStats(info);
      expect(provider.getStatsForTask('task-1')?.progress, 0.4);
      expect(provider.activeTorrents.length, 1);

      provider.unregisterTorrentId('task-1');
      expect(provider.torrentIds.containsKey('task-1'), isFalse);
      expect(provider.getStatsForTask('task-1'), isNull);
      expect(provider.latestStats.containsKey(42), isFalse);
      expect(notifications, 3);
    });

    test('startListening subscribes once, prunes removed torrents, and stops after dispose', () async {
      provider.startListening();
      // Duplicate call is a safe no-op
      provider.startListening();

      fakeService.pushExactUpdate({
        1: _makeTorrentInfo(1, progress: 0.25),
        2: _makeTorrentInfo(2, progress: 0.75),
      });
      await Future<void>.delayed(Duration.zero);
      expect(provider.latestStats.keys, containsAll([1, 2]));

      // Subsequent update drops id=2 -> provider prunes stale entry
      fakeService.pushExactUpdate({
        1: _makeTorrentInfo(1, progress: 0.5),
      });
      await Future<void>.delayed(Duration.zero);
      expect(provider.latestStats.keys, [1]);
      expect(provider.latestStats[1]?.progress, 0.5);

      provider.dispose();
      // Post-dispose mutations are safe no-ops
      provider.registerTorrentId('task-x', 99);
      provider.updateStats(_makeTorrentInfo(99));
      expect(provider.torrentIds.containsKey('task-x'), isFalse);
    });
  });

  group('DownloadEngineAdapter', () {
    late FakeIDownloadEngine fakeEngine;
    late FakeTorrentNative fakeNative;
    late Map<String, DownloadTask> tasks;
    late int pumpCount;
    late DownloadEngineAdapter adapter;

    setUp(() async {
      fakeEngine = FakeIDownloadEngine();
      fakeNative = FakeTorrentNative();
      TorrentService.setNativeForTesting(fakeNative);
      await TorrentService.init();

      tasks = {
        'http-1': _makeTask('http-1'),
        'tor-1': _makeTask(
          'tor-1',
          url: 'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
          torrentId: 11,
        ),
      };
      fakeNative.seedTorrent(
        id: 11,
        name: 'Linux',
        files: const [
          NativeFileInfo(index: 0, name: 'linux.iso', path: 'linux.iso', size: 2048, isStreamable: false),
        ],
      );

      pumpCount = 0;
      adapter = DownloadEngineAdapter(
        downloadEngine: fakeEngine,
        findTask: (id) => tasks[id],
        saveTask: (t) async => tasks[t.id] = t,
        pumpQueueCallback: () => pumpCount++,
        torrentIdForTask: (id) => tasks[id]?.torrentId,
      );
    });

    tearDown(() {
      TorrentService.setNativeForTesting(FakeTorrentNative());
    });

    test('startEngineTask, retryEngineTask, pumpQueue, and handleNetworkChanged trigger queue pump', () async {
      await adapter.startEngineTask('http-1');
      await adapter.retryEngineTask('http-1');
      await adapter.pumpQueue();
      await adapter.handleNetworkChanged(isConnected: true, isWifi: true);
      expect(pumpCount, 4);

      // Unknown task does not trigger start pump
      await adapter.startEngineTask('does-not-exist');
      expect(pumpCount, 4);
    });

    test('pauseEngineTask and deleteEngineTask route torrent tasks to TorrentService', () async {
      await adapter.pauseEngineTask('tor-1', userInitiated: true);
      expect(fakeNative.getTorrentStatus(11)?.isPaused, isTrue);

      await adapter.deleteEngineTask('tor-1', deleteFiles: false);
      expect(fakeNative.getTorrentStatus(11), isNull);

      // Safe no-op for missing task
      await adapter.pauseEngineTask('missing');
      await adapter.cancelEngineTask('missing');
    });
  });

  group('DriftTaskRepository & DriftTaskSnapshotStore (in-memory Drift DB)', () {
    late Directory tempDir;
    late DriftTaskRepository repo;

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = await Directory.systemTemp.createTemp('xdm_drift_repo_test_');
      await DatabaseService.instance.init(testPath: tempDir.path);
      repo = DriftTaskRepository(DatabaseService.instance);
    });

    tearDownAll(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('CRUD, saveAll, deleteMany, watchTask, and watchAll work against real Drift DB', () async {
      final t1 = _makeTask('d1');
      final t2 = _makeTask('d2');
      final t3 = _makeTask('d3');

      await repo.save(t1);
      expect((await repo.getById('d1'))?.id, 'd1');

      await repo.saveAll([t2, t3]);
      final all = await repo.getAll();
      expect(all.map((t) => t.id), containsAll(['d1', 'd2', 'd3']));

      final watchedOne = await repo.watchTask('d2').first;
      expect(watchedOne.id, 'd2');

      final watchedAll = await repo.watchAll().first;
      expect(watchedAll.length, greaterThanOrEqualTo(3));

      await repo.deleteMany(['d1', 'd2']);
      expect(await repo.getById('d1'), isNull);
      expect(await repo.getById('d2'), isNull);
      expect(await repo.getById('d3'), isNotNull);

      await repo.delete('d3');
      expect(await repo.getById('d3'), isNull);
    });

    test('DriftTaskSnapshotStore persists state transitions and deletes snapshots', () async {
      final tasks = <String, DownloadTask>{
        's1': _makeTask('s1', status: DownloadStatus.downloading).copyWith(
          speed: 500000,
          errorMessage: 'transient error',
        ),
      };
      await repo.save(tasks['s1']!);

      final store = DriftTaskSnapshotStore(
        databaseService: DatabaseService.instance,
        findTask: (id) => tasks[id],
        onTaskUpdated: (updated) => tasks[updated.id] = updated,
      );

      // Pause transition zeroes speed and marks pausedByUser
      await store.onTaskStateChanged(
        's1',
        DomainDownloadState.downloading,
        DomainDownloadState.paused,
        const PauseTask('s1', userInitiated: true),
        pauseReason: 'user',
      );
      final pausedDb = await repo.getById('s1');
      expect(pausedDb?.status, DownloadStatus.paused);
      expect(pausedDb?.speed, 0.0);
      expect(pausedDb?.pausedByUser, isTrue);

      // Completed transition clears error and sets completedAt
      await store.onTaskStateChanged(
        's1',
        DomainDownloadState.downloading,
        DomainDownloadState.completed,
        const StartTask('s1'),
      );
      final completedDb = await repo.getById('s1');
      expect(completedDb?.status, DownloadStatus.completed);
      expect(completedDb?.errorMessage, isNull);
      expect(completedDb?.completedAt, isNotNull);

      // Delete snapshot removes row from DB
      await store.deleteTaskSnapshot('s1');
      expect(await repo.getById('s1'), isNull);
    });
  });
}
