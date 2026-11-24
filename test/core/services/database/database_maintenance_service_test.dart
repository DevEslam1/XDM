import 'package:dmx/core/services/database/app_database.dart';
import 'package:dmx/core/services/database/services/database_maintenance_service.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingInterceptor extends QueryInterceptor {
  final List<String> customStatements = [];
  final List<String> selectStatements = [];
  final List<List<Object?>> selectArgs = [];
  int? mockWalLogPages;
  Future<void> Function(QueryExecutor executor, String statement)?
      onAfterCustomStatement;

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    customStatements.add(statement);
    await executor.runCustom(statement, args);
    await onAfterCustomStatement?.call(executor, statement);
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    selectStatements.add(statement);
    selectArgs.add(args);
    if (mockWalLogPages != null &&
        statement.contains('PRAGMA wal_checkpoint(PASSIVE)')) {
      return [
        {'busy': 0, 'log': mockWalLogPages!, 'checkpointed': 0},
      ];
    }
    return executor.runSelect(statement, args);
  }

  int get activeDownloadCountQueryCount => selectStatements
      .where((s) => s.contains('COUNT(') && s.contains('download_tasks'))
      .length;

  void clearRecorded() {
    customStatements.clear();
    selectStatements.clear();
    selectArgs.clear();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DatabaseMaintenanceService', () {
    late AppDatabase db;
    late DatabaseMaintenanceService service;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      service = DatabaseMaintenanceService(db);
    });

    tearDown(() async {
      service.dispose();
      await db.close();
    });

    Future<void> insertTask({required String id, required String status}) {
      return db.into(db.downloadTasks).insert(
            DownloadTasksCompanion.insert(
              id: id,
              fileName: '$id.bin',
              url: 'https://example.com/$id',
              category: 'c',
              status: status,
              savePath: '/s',
              localFilePath: '/s',
              tempFilePath: '/s.tmp',
              threadCount: 1,
              createdAt: 0,
              updatedAt: 0,
            ),
          );
    }
    test('start and dispose wire up power listeners', () {
      service.start();
      service.dispose();
    });

    test('the maintenance tick runs on the heartbeat', () async {
      service.start();
      // The heartbeat fires after ~1s; the epoch lastRun makes the callback
      // eligible on the first beat.
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(service.maintenanceRuns, greaterThanOrEqualTo(1));
    });

    test('runs a standard maintenance cycle and increments the counter',
        () async {
      expect(service.maintenanceRuns, 0);
      await service.runPeriodicMaintenanceForTesting();
      expect(service.maintenanceRuns, 1);
    });

    test('runs the WAL truncate branch on the sixth cycle', () async {
      service.maintenanceRuns = 5;
      await service.runPeriodicMaintenanceForTesting();
      expect(service.maintenanceRuns, 6);
    });

    test('runs the vacuum / optimize branch on the twelfth cycle', () async {
      service.maintenanceRuns = 11;
      await service.runPeriodicMaintenanceForTesting();
      expect(service.maintenanceRuns, 12);
    });

    test('runs the full VACUUM branch every 720 cycles', () async {
      service.maintenanceRuns = 719;
      await service.runPeriodicMaintenanceForTesting();
      expect(service.maintenanceRuns, 720);
    });

    test(
        'skips wal_checkpoint while downloads are active and not on a '
        '4th cycle', () async {
      await insertTask(id: 'active', status: 'downloading');
      service.maintenanceRuns = 1;
      await service.runPeriodicMaintenanceForTesting();
      expect(service.maintenanceRuns, 2);
    });

    test('still checkpoints on a 4th cycle even with active downloads',
        () async {
      await insertTask(id: 'active', status: 'downloading');
      service.maintenanceRuns = 3;
      await service.runPeriodicMaintenanceForTesting();
      expect(service.maintenanceRuns, 4);
    });

    test('caches the active-downloads probe between runs', () async {
      await insertTask(id: 'active', status: 'downloading');
      await service.runPeriodicMaintenanceForTesting();
      // Insert more rows; the cached probe should still report the same.
      await insertTask(id: 'active2', status: 'downloading');
      await service.runPeriodicMaintenanceForTesting();
      expect(service.maintenanceRuns, 2);
    });

    test('counts only DownloadStatus.downloading tasks via Drift query',
        () async {
      expect(
        await service.checkActiveDownloadsForTesting(bypassCache: true),
        isFalse,
      );

      for (final status in DownloadStatus.values) {
        if (status == DownloadStatus.downloading) continue;
        await insertTask(id: 'task_${status.name}', status: status.name);
      }

      expect(
        await service.checkActiveDownloadsForTesting(bypassCache: true),
        isFalse,
      );

      await insertTask(
        id: 'task_downloading',
        status: DownloadStatus.downloading.name,
      );
      expect(
        await service.checkActiveDownloadsForTesting(bypassCache: true),
        isTrue,
      );
    });

    test('bypassCache refreshes stale active-download cache in both directions',
        () async {
      expect(await service.checkActiveDownloadsForTesting(), isFalse);

      await insertTask(
        id: 'dl1',
        status: DownloadStatus.downloading.name,
      );
      expect(await service.checkActiveDownloadsForTesting(), isFalse);
      expect(
        await service.checkActiveDownloadsForTesting(bypassCache: true),
        isTrue,
      );
      expect(await service.checkActiveDownloadsForTesting(), isTrue);

      await (db.update(db.downloadTasks)..where((t) => t.id.equals('dl1')))
          .write(
        DownloadTasksCompanion(status: Value(DownloadStatus.completed.name)),
      );
      expect(await service.checkActiveDownloadsForTesting(), isTrue);
      expect(
        await service.checkActiveDownloadsForTesting(bypassCache: true),
        isFalse,
      );
      expect(await service.checkActiveDownloadsForTesting(), isFalse);
    });
  });

  group('DatabaseMaintenanceService bypassCache before heavy DB ops', () {
    late _RecordingInterceptor interceptor;
    late AppDatabase interceptedDb;
    late DatabaseMaintenanceService interceptedService;

    Future<void> insertInterceptedTask({
      required String id,
      required String status,
    }) {
      return interceptedDb.into(interceptedDb.downloadTasks).insert(
            DownloadTasksCompanion.insert(
              id: id,
              fileName: '$id.bin',
              url: 'https://example.com/$id',
              category: 'c',
              status: status,
              savePath: '/s',
              localFilePath: '/s',
              tempFilePath: '/s.tmp',
              threadCount: 1,
              createdAt: 0,
              updatedAt: 0,
            ),
          );
    }

    setUp(() {
      interceptor = _RecordingInterceptor();
      interceptedDb = AppDatabase.forTesting(
        NativeDatabase.memory().interceptWith(interceptor),
      );
      interceptedService = DatabaseMaintenanceService(interceptedDb);
    });

    tearDown(() async {
      interceptedService.dispose();
      await interceptedDb.close();
    });

    test('lightweight PASSIVE checkpoint keeps using cached active count',
        () async {
      await interceptedService.runPeriodicMaintenanceForTesting();
      expect(interceptor.activeDownloadCountQueryCount, 1);

      await insertInterceptedTask(
        id: 'dl1',
        status: DownloadStatus.downloading.name,
      );
      interceptor.clearRecorded();

      await interceptedService.runPeriodicMaintenanceForTesting();
      expect(interceptor.activeDownloadCountQueryCount, 0);
      expect(
        interceptor.selectStatements,
        contains('PRAGMA wal_checkpoint(PASSIVE)'),
      );
    });

    test('skips PRAGMA wal_checkpoint(TRUNCATE) when bypassCache finds active download',
        () async {
      interceptor.mockWalLogPages = 2000;
      // Populate cache with false (no active downloads).
      await interceptedService.runPeriodicMaintenanceForTesting();
      expect(
        await interceptedService.checkActiveDownloadsForTesting(),
        isFalse,
      );

      // Start a download while cache still says false.
      await insertInterceptedTask(
        id: 'dl1',
        status: DownloadStatus.downloading.name,
      );
      interceptedService.maintenanceRuns = 5;
      interceptor.clearRecorded();

      await interceptedService.runPeriodicMaintenanceForTesting();
      expect(interceptedService.maintenanceRuns, 6);
      // Fresh check ran before TRUNCATE and blocked it.
      expect(interceptor.activeDownloadCountQueryCount, 1);
      expect(
        interceptor.customStatements,
        isNot(contains('PRAGMA wal_checkpoint(TRUNCATE)')),
      );
      expect(
        await interceptedService.checkActiveDownloadsForTesting(),
        isTrue,
      );
    });

    test('runs PRAGMA wal_checkpoint(TRUNCATE) when bypassCache finds no active downloads',
        () async {
      interceptor.mockWalLogPages = 2000;
      interceptedService.maintenanceRuns = 5;
      interceptor.clearRecorded();

      await interceptedService.runPeriodicMaintenanceForTesting();
      expect(interceptedService.maintenanceRuns, 6);
      expect(
        interceptor.customStatements,
        contains('PRAGMA wal_checkpoint(TRUNCATE)'),
      );
    });

    test('skips incremental_vacuum(50) when bypassCache finds active download',
        () async {
      // Populate cache with false.
      await interceptedService.runPeriodicMaintenanceForTesting();
      await insertInterceptedTask(
        id: 'dl1',
        status: DownloadStatus.downloading.name,
      );
      interceptedService.maintenanceRuns = 11;
      interceptor.clearRecorded();

      await interceptedService.runPeriodicMaintenanceForTesting();
      expect(interceptedService.maintenanceRuns, 12);
      expect(interceptor.activeDownloadCountQueryCount, 1);
      expect(
        interceptor.customStatements,
        isNot(contains('PRAGMA incremental_vacuum(50)')),
      );
    });

    test('re-checks with bypassCache right before VACUUM and skips if download starts',
        () async {
      // Populate cache with false.
      await interceptedService.runPeriodicMaintenanceForTesting();
      interceptedService.maintenanceRuns = 719;
      interceptor.clearRecorded();

      var injected = false;
      interceptor.onAfterCustomStatement = (executor, statement) async {
        if (!injected && statement == 'PRAGMA incremental_vacuum(50)') {
          injected = true;
          await executor.runInsert(
            'INSERT INTO download_tasks '
            '(id, file_name, url, category, status, save_path, local_file_path, temp_file_path, thread_count, created_at, updated_at) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            [
              'dl_during_vacuum',
              'dl.bin',
              'https://example.com/dl',
              'c',
              DownloadStatus.downloading.name,
              '/s',
              '/s',
              '/s.tmp',
              1,
              0,
              0,
            ],
          );
        }
      };

      await interceptedService.runPeriodicMaintenanceForTesting();
      expect(interceptedService.maintenanceRuns, 720);
      expect(injected, isTrue);
      // One bypassCache check before incremental_vacuum(50) + one right before VACUUM.
      expect(interceptor.activeDownloadCountQueryCount, 2);
      expect(
        interceptor.customStatements,
        contains('PRAGMA incremental_vacuum(50)'),
      );
      expect(interceptor.customStatements, isNot(contains('VACUUM')));
      expect(interceptor.customStatements, isNot(contains('ANALYZE')));
    });

    test('runs full VACUUM and ANALYZE on cycle 720 when no downloads are active',
        () async {
      await interceptedService.runPeriodicMaintenanceForTesting();
      interceptedService.maintenanceRuns = 719;
      interceptor.clearRecorded();

      await interceptedService.runPeriodicMaintenanceForTesting();
      expect(interceptedService.maintenanceRuns, 720);
      expect(interceptor.activeDownloadCountQueryCount, 2);
      expect(
        interceptor.customStatements,
        containsAllInOrder([
          'PRAGMA incremental_vacuum(50)',
          'PRAGMA foreign_key_check',
          'VACUUM',
          'ANALYZE',
        ]),
      );
    });
  });
}
