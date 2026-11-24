import 'dart:async';

import 'package:dmx/core/services/background_scheduler.dart';
import 'package:dmx/core/services/background_service.dart';
import 'package:dmx/core/services/download_engine.dart';
import 'package:dmx/core/services/ios_background_service.dart';
import 'package:dmx/core/services/notification_service.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeNotificationService extends Fake implements NotificationService {
  bool timeoutNoticeShown = false;

  @override
  Future<void> showTimeoutNotice({
    int notificationId = 9001,
    String? title,
    String? body,
    String languageCode = 'en',
  }) async {
    timeoutNoticeShown = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    BackgroundService.testMode = true;
    BackgroundService.resetActiveDownloadCountForTesting();
    await BackgroundService.resetWakeLockState();
  });

  tearDown(() async {
    BackgroundService.clockForTesting = DateTime.now;
    BackgroundService.lastScheduledDataSyncDelayForTesting = null;
    BackgroundService.dataSyncTimeoutHookForTesting = null;
    BackgroundService.onDataSyncTimeout = null;
    IosBackgroundService.onBackgroundExpiration = null;
    BackgroundService.resetActiveDownloadCountForTesting();
    await BackgroundService.stop(force: true);
    await BackgroundService.resetWakeLockState();
    BackgroundService.testMode = false;
  });

  group('BackgroundService Active Download & Task Tracking (FIX-01)', () {
    test('setDownloadActive is idempotent per taskId', () async {
      expect(BackgroundService.activeDownloadCountForTesting, equals(0));
      expect(BackgroundService.activeTaskIdsForTesting, isEmpty);

      // Add task 1
      await BackgroundService.setDownloadActive(true, 'task-1');
      expect(BackgroundService.activeDownloadCountForTesting, equals(1));
      expect(BackgroundService.activeTaskIdsForTesting, contains('task-1'));

      // Add task 1 again (idempotent)
      await BackgroundService.setDownloadActive(true, 'task-1');
      expect(BackgroundService.activeDownloadCountForTesting, equals(1));
      expect(BackgroundService.activeTaskIdsForTesting.length, equals(1));

      // Add task 2
      await BackgroundService.setDownloadActive(true, 'task-2');
      expect(BackgroundService.activeDownloadCountForTesting, equals(2));
      expect(BackgroundService.activeTaskIdsForTesting,
          containsAll(['task-1', 'task-2']));

      // Remove task 1
      await BackgroundService.setDownloadActive(false, 'task-1');
      expect(BackgroundService.activeDownloadCountForTesting, equals(1));
      expect(BackgroundService.activeTaskIdsForTesting, contains('task-2'));
      expect(
          BackgroundService.activeTaskIdsForTesting, isNot(contains('task-1')));

      // Remove task 1 again (idempotent)
      await BackgroundService.setDownloadActive(false, 'task-1');
      expect(BackgroundService.activeDownloadCountForTesting, equals(1));

      // Remove task 2
      await BackgroundService.setDownloadActive(false, 'task-2');
      expect(BackgroundService.activeDownloadCountForTesting, equals(0));
      expect(BackgroundService.activeTaskIdsForTesting, isEmpty);
    });

    test('reconcileActiveTaskIds replaces the active set exactly', () async {
      await BackgroundService.setDownloadActive(true, 'task-a');
      await BackgroundService.setDownloadActive(true, 'task-b');
      expect(BackgroundService.activeDownloadCountForTesting, equals(2));

      // Reconcile down to a single task; stale ids must be dropped.
      await BackgroundService.reconcileActiveTaskIds({'task-b'});
      expect(BackgroundService.activeDownloadCountForTesting, equals(1));
      expect(BackgroundService.activeTaskIdsForTesting, {'task-b'});

      // Reconcile to empty releases everything.
      await BackgroundService.reconcileActiveTaskIds(const {});
      expect(BackgroundService.activeDownloadCountForTesting, equals(0));
      expect(BackgroundService.activeTaskIdsForTesting, isEmpty);
    });

    test('reconcileActiveTaskIds adds new tasks and keeps shared ids',
        () async {
      await BackgroundService.setDownloadActive(true, 'task-a');
      await BackgroundService.reconcileActiveTaskIds({'task-a', 'task-c'});
      expect(BackgroundService.activeDownloadCountForTesting, equals(2));
      expect(
        BackgroundService.activeTaskIdsForTesting,
        containsAll(['task-a', 'task-c']),
      );
    });

    test('taskId is required and tracked independently', () async {
      // Each taskId is tracked independently so a task-tracked false can
      // always decrement the exact task that incremented the count.
      await BackgroundService.setDownloadActive(true, 'task-x');
      await BackgroundService.setDownloadActive(true, 'task-y');
      expect(BackgroundService.activeDownloadCountForTesting, equals(2));

      await BackgroundService.setDownloadActive(false, 'task-x');
      expect(BackgroundService.activeDownloadCountForTesting, equals(1));

      await BackgroundService.setDownloadActive(false, 'task-y');
      expect(BackgroundService.activeDownloadCountForTesting, equals(0));
    });
  });

  group('BackgroundService DataSync Timer & Gate F Paths (P1-12)', () {
    test(
        'P1-12: double-start at T+4h schedules dataSync timeout for T+5h55 (remaining 1h55)',
        () {
      fakeAsync((async) {
        var fakeNow = DateTime(2026, 1, 1, 0, 0, 0);
        BackgroundService.clockForTesting = () => fakeNow;
        var timedOut = false;
        BackgroundService.dataSyncTimeoutHookForTesting = () async {
          timedOut = true;
        };

        unawaited(BackgroundService.start());
        async.flushMicrotasks();
        expect(
          BackgroundService.lastScheduledDataSyncDelayForTesting,
          equals(const Duration(hours: 5, minutes: 55)),
        );

        // Advance 4 hours — must NOT time out yet.
        fakeNow = fakeNow.add(const Duration(hours: 4));
        async.elapse(const Duration(hours: 4));
        expect(timedOut, isFalse);

        // Double-start at T+4h: timer must be scheduled for remaining 1h55m.
        unawaited(BackgroundService.start());
        async.flushMicrotasks();
        expect(
          BackgroundService.lastScheduledDataSyncDelayForTesting,
          equals(const Duration(hours: 1, minutes: 55)),
        );

        // At T+5h54m, still not fired.
        fakeNow = fakeNow.add(const Duration(hours: 1, minutes: 54));
        async.elapse(const Duration(hours: 1, minutes: 54));
        expect(timedOut, isFalse);

        // At T+5h55m, timeout fires.
        fakeNow = fakeNow.add(const Duration(minutes: 1));
        async.elapse(const Duration(minutes: 1));
        expect(timedOut, isTrue);
      });
    });

    test(
        'P1-12: restart after elapsed >= 5h55 clamps delay to zero and fires immediately',
        () {
      fakeAsync((async) {
        var fakeNow = DateTime(2026, 1, 1, 0, 0, 0);
        BackgroundService.clockForTesting = () => fakeNow;
        var timedOut = false;
        BackgroundService.dataSyncTimeoutHookForTesting = () async {
          timedOut = true;
        };

        unawaited(BackgroundService.start());
        async.flushMicrotasks();

        // Simulate clock jump past 5h55 before a second start() call.
        fakeNow = fakeNow.add(const Duration(hours: 6));
        unawaited(BackgroundService.start());
        async.flushMicrotasks();
        expect(
          BackgroundService.lastScheduledDataSyncDelayForTesting,
          equals(Duration.zero),
        );
        async.elapse(Duration.zero);
        expect(timedOut, isTrue);
      });
    });

    test('FIX-P0-04: stop(force: false) refuses while downloads are active',
        () async {
      await BackgroundService.start();
      expect(BackgroundService.dataSyncSessionStartTimeForTesting, isNotNull);

      await BackgroundService.setDownloadActive(true, 'active-guard');
      await BackgroundService.stop(force: false);
      expect(BackgroundService.dataSyncSessionStartTimeForTesting, isNotNull);

      await BackgroundService.stop(force: true);
      expect(BackgroundService.dataSyncSessionStartTimeForTesting, isNull);
    });

    test(
        'Gate F: Android 15 handleFgsTimeout pauses tasks, notifies, and schedules retry',
        () async {
      var paused = false;
      final fakeNotifier = _FakeNotificationService();
      await BackgroundService.handleFgsTimeout(
        onPauseActiveTasks: () async {
          paused = true;
        },
        notificationService: fakeNotifier,
      );

      expect(paused, isTrue);
      expect(fakeNotifier.timeoutNoticeShown, isTrue);
      BackgroundScheduler.instance.stopTimer();
    });

    test(
        'Gate F: dataSync timeout triggers onDataSyncTimeout and marks background',
        () async {
      DownloadEngine.markForeground();
      var paused = false;
      BackgroundService.onDataSyncTimeout = () async {
        paused = true;
      };
      await BackgroundService.setDownloadActive(true, 'fgs-timeout-task');
      await BackgroundService.start();

      await BackgroundService.triggerDataSyncTimeoutForTesting();

      expect(paused, isTrue);
      expect(BackgroundService.dataSyncSessionStartTimeForTesting, isNull);
      expect(DownloadEngine.isInBackground, isTrue);
      DownloadEngine.markForeground();
      BackgroundScheduler.instance.stopTimer();
    });

    test(
        'Gate F: iOS BGTask expiration handles both onTaskExpired and onExpiration',
        () async {
      var expirations = 0;
      IosBackgroundService.onBackgroundExpiration = () async {
        expirations++;
      };

      await IosBackgroundService.handleMethodCall(
        const MethodCall('onTaskExpired'),
      );
      await IosBackgroundService.handleMethodCall(
        const MethodCall('onExpiration'),
      );

      expect(expirations, equals(2));
    });
  });
}
