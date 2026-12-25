import 'dart:convert';
import 'dart:io';

import 'package:dmx/core/services/background_scheduler.dart';
import 'package:dmx/core/services/backup_restore_service.dart';
import 'package:dmx/core/services/bandwidth_governor.dart';
import 'package:dmx/core/services/checksum_service.dart';
import 'package:dmx/core/services/domain_rule_store.dart';
import 'package:dmx/core/services/remote_api_service.dart';
import 'package:dmx/core/services/speed_profile_scheduler.dart';
import 'package:dmx/features/downloads/models/download_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('RemoteApiService Web UI & REST API', () {
    final tasks = <Map<String, dynamic>>[];
    final pausedIds = <String>[];
    final resumedIds = <String>[];
    final deletedIds = <String>[];

    setUp(() async {
      tasks.clear();
      pausedIds.clear();
      resumedIds.clear();
      deletedIds.clear();
      RemoteApiService.enabled = true;
      await RemoteApiService.start(
        getTasks: () async => tasks,
        pauseTask: (id) async => pausedIds.add(id),
        resumeTask: (id) async => resumedIds.add(id),
        deleteTask: (id) async => deletedIds.add(id),
        addTask: (url, {String? fileName}) async {
          const id = '11111111-1111-1111-1111-111111111111';
          tasks.add({
            'id': id,
            'url': url,
            'fileName': fileName ?? 'remote.bin',
            'status': 'queued',
            'fileSize': 100,
            'downloadedBytes': 0,
          });
          return id;
        },
      );
    });

    tearDown(() async {
      RemoteApiService.stop();
      RemoteApiService.enabled = false;
    });

    test('serves hardened HTML dashboard at GET / and enforces Bearer auth on /api/tasks', () async {
      final port = RemoteApiService.activePort;
      final token = RemoteApiService.activeToken!;
      expect(port, greaterThan(0));
      expect(token, isNotEmpty);

      final client = HttpClient();
      try {
        // 1. GET / serves HTML dashboard without leaking the Bearer token
        final uiReq = await client.get('127.0.0.1', port, '/');
        final uiRes = await uiReq.close();
        expect(uiRes.statusCode, HttpStatus.ok);
        expect(uiRes.headers.contentType?.mimeType, 'text/html');
        expect(uiRes.headers.value('x-frame-options'), 'DENY');
        expect(uiRes.headers.value('x-content-type-options'), 'nosniff');
        expect(uiRes.headers.value('content-security-policy'), isNotNull);
        final html = await uiRes.transform(utf8.decoder).join();
        expect(html, contains('XDM Remote Control'));
        expect(html, isNot(contains(token)));

        // 2. Unauthenticated GET /api/tasks -> 401
        final unauthReq = await client.get('127.0.0.1', port, '/api/tasks');
        final unauthRes = await unauthReq.close();
        expect(unauthRes.statusCode, HttpStatus.unauthorized);
        await unauthRes.drain<void>();

        // 3. Authenticated POST /api/tasks -> 201 Created
        final postReq = await client.post('127.0.0.1', port, '/api/tasks');
        postReq.headers.set('Authorization', 'Bearer $token');
        postReq.write(jsonEncode({'url': 'https://example.com/file.zip'}));
        final postRes = await postReq.close();
        expect(postRes.statusCode, HttpStatus.created);
        final createdBody = jsonDecode(
          await postRes.transform(utf8.decoder).join(),
        ) as Map<String, dynamic>;
        final createdId = createdBody['id'] as String;
        expect(createdId, '11111111-1111-1111-1111-111111111111');

        // 4. Invalid URL on POST /api/tasks -> 400
        final badReq = await client.post('127.0.0.1', port, '/api/tasks');
        badReq.headers.set('Authorization', 'Bearer $token');
        badReq.write(jsonEncode({'url': 'javascript:alert(1)'}));
        final badRes = await badReq.close();
        expect(badRes.statusCode, HttpStatus.badRequest);
        await badRes.drain<void>();

        // 5. Pause / Resume / Delete task
        final pauseReq = await client.post(
          '127.0.0.1',
          port,
          '/api/tasks/$createdId/pause',
        );
        pauseReq.headers.set('Authorization', 'Bearer $token');
        final pauseRes = await pauseReq.close();
        expect(pauseRes.statusCode, HttpStatus.ok);
        await pauseRes.drain<void>();
        expect(pausedIds, [createdId]);

        final delReq = await client.delete(
          '127.0.0.1',
          port,
          '/api/tasks/$createdId/delete',
        );
        delReq.headers.set('Authorization', 'Bearer $token');
        final delRes = await delReq.close();
        expect(delRes.statusCode, HttpStatus.ok);
        await delRes.drain<void>();
        expect(deletedIds, [createdId]);
      } finally {
        client.close(force: true);
      }
    });
  });

  group('SpeedProfileScheduler', () {
    test('nighttime unlimited (0) profile overrides daytime cap across midnight wrap', () {
      const profiles = [
        SpeedProfile(
          id: 'night',
          name: 'Night Unlimited',
          startTime: '23:00',
          endTime: '07:00',
          daysOfWeek: {DateTime.friday}, // Friday night -> Saturday 07:00
          downloadLimitBps: 0,
        ),
        SpeedProfile(
          id: 'work',
          name: 'Work Hours',
          startTime: '09:00',
          endTime: '17:00',
          daysOfWeek: {DateTime.monday, DateTime.tuesday},
          downloadLimitBps: 256 * 1024,
        ),
      ];

      // Saturday 02:00 belongs to Friday's midnight-wrapping profile -> unlimited (0)
      final sat2am = DateTime(2026, 12, 26, 2, 0); // 2026-12-26 is Saturday
      final nightRes = SpeedProfileScheduler.resolve(
        profiles: profiles,
        fallbackDownloadBps: 500 * 1024,
        now: sat2am,
      );
      expect(nightRes.activeProfile?.id, 'night');
      expect(nightRes.downloadLimitBps, 0);

      // Sunday 02:00 does NOT match Friday's schedule -> fallback 500 KB/s
      final sun2am = DateTime(2026, 12, 27, 2, 0);
      final fallbackRes = SpeedProfileScheduler.resolve(
        profiles: profiles,
        fallbackDownloadBps: 500 * 1024,
        now: sun2am,
      );
      expect(fallbackRes.activeProfile, isNull);
      expect(fallbackRes.downloadLimitBps, 500 * 1024);

      // Verify applyToGovernor sets global limit cleanly
      final gov = BandwidthGovernor();
      final applied = SpeedProfileScheduler.applyToGovernor(
        governor: gov,
        profiles: profiles,
        fallbackDownloadBps: 500 * 1024,
        now: sat2am,
      );
      expect(applied.downloadLimitBps, 0);
      expect(applied.activeProfile?.id, 'night');
      expect(gov.globalBytesPerSecond, 0);
    });
  });

  group('BackupRestoreService', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({
        'defaultThreadCount': 8,
        'xdm_proxy_password': 'super-secret-password',
      });
    });

    test('exports unencrypted JSON stripping secrets, verifies SHA-256, and normalizes active tasks to paused', () async {
      await DomainRuleStore().setRule(
        const DomainRule(host: 'cdn.example.com', threadCount: 10),
      );
      final now = DateTime.now();
      final activeTask = DownloadTask(
        id: 'task-1',
        fileName: 'iso.bin',
        url: 'https://cdn.example.com/iso.bin',
        fileSize: 1024,
        downloadedBytes: 512,
        category: 'Other',
        status: DownloadStatus.downloading,
        savePath: '/downloads',
        localFilePath: '/downloads/iso.bin',
        tempFilePath: '/downloads/iso.bin.dmxpart',
        threadCount: 4,
        createdAt: now,
        updatedAt: now,
      );

      final service = BackupRestoreService();
      final raw = await service.exportBackup(tasks: [activeTask]);
      expect(raw, isNot(contains('super-secret-password')));

      final parsed = service.parseBackup(raw);
      expect(parsed.settings['defaultThreadCount'], 8);
      expect(parsed.settings.containsKey('xdm_proxy_password'), isFalse);
      expect(parsed.tasks.length, 1);
      expect(parsed.tasks.first.status, DownloadStatus.paused);

      // Tampering with JSON must fail SHA-256 check
      final tampered = raw.replaceFirst('"defaultThreadCount":8', '"defaultThreadCount":9');
      expect(
        () => service.parseBackup(tampered),
        throwsA(isA<BackupRestoreException>()),
      );
    });

    test('encrypts and decrypts backup with PBKDF2 + AES-256-GCM and rejects wrong passphrase', () async {
      final service = BackupRestoreService();
      final encryptedJson = await service.exportBackup(
        passphrase: 'correct-horse-battery-staple',
      );
      expect(encryptedJson, isNot(contains('defaultThreadCount')));

      final decrypted = service.parseBackup(
        encryptedJson,
        passphrase: 'correct-horse-battery-staple',
      );
      expect(decrypted.settings['defaultThreadCount'], 8);

      expect(
        () => service.parseBackup(encryptedJson, passphrase: 'wrong-passphrase'),
        throwsA(isA<BackupRestoreException>()),
      );
    });
  });

  group('ChecksumService', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('xdm_checksum_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('computes and verifies SHA-256, SHA-1, MD5 and parses RFC 9530 digest headers', () async {
      final file = File(p.join(tempDir.path, 'hello.txt'));
      await file.writeAsBytes(utf8.encode('hello world'));

      final sha256 = await ChecksumService.sha256File(file.path);
      final sha1 = await ChecksumService.sha1File(file.path);
      final md5 = await ChecksumService.md5File(file.path);

      expect(
        sha256,
        'b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9',
      );
      expect(sha1, '2aae6c35c94fcfb415dbe95f408b9ce91ee846ed');
      expect(md5, '5eb63bbbe01eeed093cb22bb8f5acdc3');

      expect(await ChecksumService.verify(file.path, sha256, 'sha256'), isTrue);
      expect(await ChecksumService.verify(file.path, '0000', 'sha256'), isFalse);

      // RFC 9530 Repr-Digest / Digest header priority: sha-256 > sha-1 > md5
      final parsed = ChecksumService.parseDigestHeader(
        'md5=:XrY7u+Ae7tCTyyK7j1rNww==:, sha-256=:uU0nuZNNPgilLlLX2n2r+sSE7+N6U4DukIj3rOLvzek=:',
      );
      expect(parsed, isNotNull);
      expect(parsed!.key, 'sha256');
      expect(parsed.value, sha256);
    });
  });

  group('BackgroundScheduler', () {
    tearDown(() {
      BackgroundScheduler.instance.dispose();
    });

    test('registers, fires periodic task, and unregisters cleanly', () async {
      var runs = 0;
      final scheduler = BackgroundScheduler.instance;
      scheduler.registerTask(
        'test-tick',
        const Duration(milliseconds: 60),
        () {
          runs++;
        },
      );
      expect(scheduler.isActive, isTrue);
      expect(scheduler.taskCount, 1);

      await Future<void>.delayed(const Duration(milliseconds: 160));
      expect(runs, greaterThanOrEqualTo(1));

      scheduler.unregisterTask('test-tick');
      expect(scheduler.taskCount, 0);
      expect(scheduler.isActive, isFalse);

      scheduler.scheduleBackgroundSync(delay: const Duration(seconds: 30));
      expect(scheduler.hasPendingBackgroundSync, isTrue);
      scheduler.cancelBackgroundSync();
      expect(scheduler.hasPendingBackgroundSync, isFalse);
    });
  });
}
