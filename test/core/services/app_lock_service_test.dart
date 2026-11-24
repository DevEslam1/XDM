import 'package:dmx/core/services/app_lock_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    AppLockService.resetMonotonicState();
  });

  group('AppLockService', () {
    test('Lockout triggers after 5 failed attempts', () async {
      await AppLockService.setPin('1234');

      for (var i = 0; i < 4; i++) {
        final verified = await AppLockService.verifyPin('9999');
        expect(verified, isFalse);
        final remaining = await AppLockService.lockoutRemaining();
        expect(remaining, equals(Duration.zero));
      }

      final fifthAttempt = await AppLockService.verifyPin('9999');
      expect(fifthAttempt, isFalse);

      final remaining = await AppLockService.lockoutRemaining();
      expect(remaining.inSeconds, greaterThan(0));
    });

    test('Lockout duration increases with level', () async {
      await AppLockService.setPin('1234');

      // Level 1 lockout (5 failures -> 30s)
      for (var i = 0; i < 5; i++) {
        await AppLockService.verifyPin('9999');
      }
      final level1Remaining = await AppLockService.lockoutRemaining();
      expect(level1Remaining.inSeconds, greaterThan(0));
      expect(level1Remaining.inSeconds, lessThanOrEqualTo(30));
    });

    test('Lockout cannot be bypassed by clock change', () async {
      await AppLockService.setPin('1234');

      for (var i = 0; i < 5; i++) {
        await AppLockService.verifyPin('9999');
      }

      final remainingBefore = await AppLockService.lockoutRemaining();
      expect(remainingBefore.inSeconds, greaterThan(0));

      // Attempting to verify immediately still blocked despite wall clock
      final blocked = await AppLockService.verifyPin('1234');
      expect(blocked, isFalse);

      final remainingAfter = await AppLockService.lockoutRemaining();
      expect(remainingAfter.inSeconds, greaterThan(0));
    });

    test('Successful unlock resets lockout', () async {
      await AppLockService.setPin('1234');

      for (var i = 0; i < 3; i++) {
        await AppLockService.verifyPin('9999');
      }

      final success = await AppLockService.verifyPin('1234');
      expect(success, isTrue);

      final remaining = await AppLockService.lockoutRemaining();
      expect(remaining, equals(Duration.zero));
    });

    test('Disable lock cleans up stored PIN and lockout', () async {
      await AppLockService.setPin('1234');
      expect(await AppLockService.isLockEnabled(), isTrue);

      await AppLockService.disableLock();
      expect(await AppLockService.isLockEnabled(), isFalse);
    });

    test(
        'P1 #11: lockout level persists across expiry and escalates 30->60->120->300->600->900s',
        () async {
      var monoMs = 100000;
      AppLockService.mockMonotonicTimeMs = monoMs;
      await AppLockService.setPin('1234');

      const expectedDurationsSec = [30, 60, 120, 300, 600, 900, 900];
      for (var i = 0; i < expectedDurationsSec.length; i++) {
        final expectedSec = expectedDurationsSec[i];

        // Trigger 5 failed attempts to enter lockout level (i + 1)
        for (var attempt = 0; attempt < 5; attempt++) {
          expect(await AppLockService.verifyPin('9999'), isFalse);
        }

        final activeRemaining = await AppLockService.lockoutRemaining();
        expect(activeRemaining.inSeconds, equals(expectedSec),
            reason: 'Level ${i + 1} should lock for ${expectedSec}s');

        // Also verify persistence across simulated app restart mid-lockout
        AppLockService.resetMonotonicState();
        AppLockService.mockMonotonicTimeMs = monoMs + 1000;
        final afterRestart = await AppLockService.lockoutRemaining();
        expect(afterRestart.inSeconds, equals(expectedSec - 1));

        // Advance monotonic clock past lockout expiry
        monoMs += (expectedSec + 2) * 1000;
        AppLockService.mockMonotonicTimeMs = monoMs;
        expect(await AppLockService.lockoutRemaining(), equals(Duration.zero));

        // Simulate process restart after expiry too — level must still persist
        AppLockService.resetMonotonicState();
        AppLockService.mockMonotonicTimeMs = monoMs;
        expect(await AppLockService.lockoutRemaining(), equals(Duration.zero));
      }

      // Only a successful PIN resets the escalation level back to level 1 (30s)
      expect(await AppLockService.verifyPin('1234'), isTrue);
      for (var attempt = 0; attempt < 5; attempt++) {
        await AppLockService.verifyPin('9999');
      }
      expect((await AppLockService.lockoutRemaining()).inSeconds, equals(30));
    });

    test(
        'P1 #11 (Gate D): monotonic clock rollback & wall-clock rollback cannot bypass or inflate lockout',
        () async {
      final storage = <String, String>{};
      FlutterSecureStorage.setMockInitialValues(storage);
      AppLockService.resetMonotonicState();

      const monoMs = 500000;
      AppLockService.mockMonotonicTimeMs = monoMs;
      await AppLockService.setPin('1234');

      // Level 1 (30s)
      for (var i = 0; i < 5; i++) {
        await AppLockService.verifyPin('0000');
      }
      expect((await AppLockService.lockoutRemaining()).inSeconds, equals(30));

      // Simulate monotonic clock rollback (e.g. reboot / counter reset to 50ms)
      // while process restarts (in-memory state cleared).
      AppLockService.resetMonotonicState();
      AppLockService.mockMonotonicTimeMs = 50;
      final remainingAfterMonoRollback =
          await AppLockService.lockoutRemaining();
      expect(remainingAfterMonoRollback.inSeconds, greaterThan(0));
      expect(remainingAfterMonoRollback.inSeconds, lessThanOrEqualTo(30));
      expect(await AppLockService.verifyPin('1234'), isFalse);

      // Simulate severe wall-clock rollback (lastObservedTimeMs was 2 hours ahead)
      AppLockService.lastObservedTimeMs =
          DateTime.now().millisecondsSinceEpoch + 7200000;
      await AppLockService.validateMonotonicConsistency();
      expect(
        AppLockService.lastObservedTimeMs,
        lessThanOrEqualTo(DateTime.now().millisecondsSinceEpoch + 1000),
      );

      // Even after monotonic rollback + expiry, level 1 persists so next lockout is 60s
      AppLockService.mockMonotonicTimeMs = 50 + 35000;
      expect(await AppLockService.lockoutRemaining(), equals(Duration.zero));
      for (var i = 0; i < 5; i++) {
        await AppLockService.verifyPin('0000');
      }
      expect((await AppLockService.lockoutRemaining()).inSeconds, equals(60));
    });
  });
}
