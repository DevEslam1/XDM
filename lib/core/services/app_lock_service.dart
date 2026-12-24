import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dmx/core/services/logging_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:synchronized/synchronized.dart';

import '../utils/crypto_utils.dart';
import 'crash_reporting_service.dart';

class AppLockService {
  static final Lock _verifyLock = Lock();
  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static const String _pinKey = 'xdm_app_lock_pin';
  static const String _saltKey = 'xdm_app_lock_salt';
  static const String _enabledKey = 'xdm_app_lock_enabled';
  static const String _failedAttemptsKey = 'xdm_app_lock_failed_attempts';
  static const String _lockoutLevelKey = 'xdm_app_lock_lockout_level';
  static const String _lockedUntilKey = 'xdm_app_lock_locked_until';
  static const String _lockedUntilMonotonicKey =
      'xdm_app_lock_locked_until_monotonic';
  static const String _lockoutDurationKey = 'xdm_app_lock_lockout_duration';
  static const String _lockoutStartElapsedKey = 'xdm_app_lock_start_elapsed';

  static const MethodChannel _monotonicChannel =
      MethodChannel('com.dmx.app/monotonic_clock');
  static const MethodChannel _securityChannel =
      MethodChannel('com.dmx.app/security');

  /// Toggles Android FLAG_SECURE so app-switcher thumbnails and screenshots
  /// cannot capture sensitive download lists or PIN input while locked.
  static Future<void> setSecureFlag(bool enabled) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _securityChannel.invokeMethod<bool>(
        'setSecureFlag',
        {'enabled': enabled},
      );
    } catch (e) {
      _log.warning('Failed to set FLAG_SECURE=$enabled: $e');
    }
  }
  static final _log = LoggingService.logger('AppLockService');

  static int? _monotonicLockoutStartMs;
  static int? _totalLockoutDurationMs;
  static int _lastObservedTimeMs = 0;

  @visibleForTesting
  static int? mockMonotonicTimeMs;

  @visibleForTesting
  static int get lastObservedTimeMs => _lastObservedTimeMs;

  @visibleForTesting
  static set lastObservedTimeMs(int v) => _lastObservedTimeMs = v;

  static final Stopwatch _fallbackStopwatch = Stopwatch()..start();

  static Future<int> getMonotonicTimeMs() async {
    if (mockMonotonicTimeMs != null) return mockMonotonicTimeMs!;
    try {
      final val = await _monotonicChannel.invokeMethod<int>('elapsedRealtime');
      if (val != null && val > 0) return val;
    } catch (_) {}
    return _fallbackStopwatch.elapsedMilliseconds;
  }

  /// Detects clock jumps > 60s backward and validates monotonic state.
  static Future<void> validateMonotonicConsistency() async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (_lastObservedTimeMs > 0 && (_lastObservedTimeMs - nowMs) > 60000) {
      _log.warning(
        'Detected backwards clock jump of ${_lastObservedTimeMs - nowMs}ms.',
      );
      unawaited(CrashReportingService.addBreadcrumb(
        'Detected backwards clock jump of ${_lastObservedTimeMs - nowMs}ms.',
        category: 'security',
        data: {'jumpMs': _lastObservedTimeMs - nowMs},
      ));
    }
    _lastObservedTimeMs = nowMs;
  }

  @visibleForTesting
  static void resetMonotonicState() {
    _monotonicLockoutStartMs = null;
    _totalLockoutDurationMs = null;
    mockMonotonicTimeMs = null;
    _lastObservedTimeMs = 0;
  }

  static Future<bool> isLockEnabled() async {
    final enabled = await _storage.read(key: _enabledKey);
    return enabled == 'true';
  }

  static String _generateRandomSalt() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return base64Encode(bytes);
  }

  static Future<void> setPin(String pin) async {
    return _verifyLock.synchronized(() async {
      final salt = _generateRandomSalt();
      await _storage.write(key: _saltKey, value: salt);
      final hashed = hashSecret(pin, salt: salt);
      await _storage.write(key: _pinKey, value: hashed);
      await _storage.write(key: _enabledKey, value: 'true');
      await resetFailedAttempts();
    });
  }

  static Future<bool> verifyPin(String pin) async {
    return _verifyLock.synchronized(() async {
      if (await lockoutRemaining() > Duration.zero) return false;

      final storedPin = await _storage.read(key: _pinKey);
      final salt = await _storage.read(key: _saltKey);

      if (storedPin == null || salt == null) {
        return false;
      }

      bool matches = false;
      if (storedPin.startsWith('pbkdf2:')) {
        final hashedInput = hashSecret(pin, salt: salt);
        matches = timingSafeEqual(storedPin, hashedInput);
      } else {
        // Legacy SHA-256 fallback check for transparent upgrade
        final stretchedInput = legacyStretchedHash(pin, salt: salt);
        final legacyInput = legacyHashSecret(pin, salt: salt);
        if (timingSafeEqual(storedPin, stretchedInput) ||
            timingSafeEqual(storedPin, legacyInput)) {
          matches = true;
          // Transparently upgrade to PBKDF2 format
          final upgradedHash = hashSecret(pin, salt: salt);
          await _storage.write(key: _pinKey, value: upgradedHash);
        }
      }

      if (matches) {
        await resetFailedAttempts();
        return true;
      }
      await _registerFailedAttempt();
      return false;
    });
  }

  /// FIX P1 #11: Lockout expiry must NOT reset the escalation level. Previously
  /// every expiry path called [resetFailedAttempts], which deleted
  /// `_lockoutLevelKey`, so an attacker waiting out each 30s lockout was never
  /// escalated to 60/120/300/600/900s. The level is now persisted across
  /// expiry (and across restarts/reboots) and is reset ONLY by a successful
  /// PIN ([verifyPin]), [setPin] or [disableLock].
  static Future<Duration> lockoutRemaining() async {
    await validateMonotonicConsistency();
    final currentMono = await getMonotonicTimeMs();

    // 1. Monotonic in-memory check (immune to clock changes during process runtime)
    if (_monotonicLockoutStartMs != null && _totalLockoutDurationMs != null) {
      if (currentMono < _monotonicLockoutStartMs!) {
        // Device reboot detected: elapsedRealtime reset to 0
        _monotonicLockoutStartMs = null;
        _totalLockoutDurationMs = null;
      } else {
        final elapsedSinceStart = currentMono - _monotonicLockoutStartMs!;
        final remainingMs =
            max(0, _totalLockoutDurationMs! - elapsedSinceStart);
        if (remainingMs <= 0) {
          await _clearActiveLockout();
          return Duration.zero;
        }
        return Duration(milliseconds: remainingMs);
      }
    }

    // 2. Storage check across process restarts
    final rawDuration = await _storage.read(key: _lockoutDurationKey);
    final rawStartElapsed = await _storage.read(key: _lockoutStartElapsedKey);
    final totalDurationMs = int.tryParse(rawDuration ?? '');
    final startElapsed = int.tryParse(rawStartElapsed ?? '');

    if (totalDurationMs == null || startElapsed == null) {
      return Duration.zero;
    }

    if (currentMono >= startElapsed) {
      final elapsedSinceStart = currentMono - startElapsed;
      final remainingMs = max(0, totalDurationMs - elapsedSinceStart);
      if (remainingMs <= 0) {
        await _clearActiveLockout();
        return Duration.zero;
      }
      _monotonicLockoutStartMs = startElapsed;
      _totalLockoutDurationMs = totalDurationMs;
      return Duration(milliseconds: remainingMs);
    } else {
      // Monotonic clock reset (e.g. device reboot): fallback to wall-clock deadline
      final rawLockedUntil = await _storage.read(key: _lockedUntilKey);
      final lockedUntilWall = int.tryParse(rawLockedUntil ?? '');
      if (lockedUntilWall != null) {
        final wallRemaining =
            lockedUntilWall - DateTime.now().millisecondsSinceEpoch;
        if (wallRemaining > 0) {
          // FIX P1 #11 (Gate D): A wall clock rolled BACK after reboot must not
          // extend the lockout beyond its original duration; cap it.
          final cappedMs = min(wallRemaining, totalDurationMs);
          // Rebase onto the new monotonic epoch so subsequent checks are
          // immune to later wall-clock changes. Start is written before the
          // (shorter) duration so a crash between writes fails closed.
          _monotonicLockoutStartMs = currentMono;
          _totalLockoutDurationMs = cappedMs;
          await _storage.write(
            key: _lockoutStartElapsedKey,
            value: currentMono.toString(),
          );
          await _storage.write(
            key: _lockoutDurationKey,
            value: cappedMs.toString(),
          );
          return Duration(milliseconds: cappedMs);
        }
      }
      await _clearActiveLockout();
      return Duration.zero;
    }
  }

  /// Clears the ACTIVE lockout window (timers/deadlines) while preserving the
  /// persisted escalation level (FIX P1 #11). The failed-attempt counter was
  /// already reset to 0 when the lockout began.
  static Future<void> _clearActiveLockout() async {
    _monotonicLockoutStartMs = null;
    _totalLockoutDurationMs = null;
    await _storage.delete(key: _lockedUntilKey);
    await _storage.delete(key: _lockedUntilMonotonicKey);
    await _storage.delete(key: _lockoutDurationKey);
    await _storage.delete(key: _lockoutStartElapsedKey);
  }

  static int _lockoutSecondsForLevel(int level) {
    switch (level) {
      case 1:
        return 30;
      case 2:
        return 60;
      case 3:
        return 120;
      case 4:
        return 300;
      case 5:
        return 600;
      default:
        return 900;
    }
  }

  static Future<void> _registerFailedAttempt() async {
    final attempts = int.tryParse(
          await _storage.read(key: _failedAttemptsKey) ?? '',
        ) ??
        0;
    final nextAttempts = attempts + 1;

    if (nextAttempts < 5) {
      await _storage.write(
        key: _failedAttemptsKey,
        value: nextAttempts.toString(),
      );
      return;
    }

    final level = int.tryParse(
          await _storage.read(key: _lockoutLevelKey) ?? '',
        ) ??
        0;
    final nextLevel = level + 1;
    final seconds = _lockoutSecondsForLevel(nextLevel);
    final durationMs = seconds * 1000;
    final monoNow = await getMonotonicTimeMs();
    final lockedUntilMonotonic = monoNow + durationMs;
    final lockedUntilWall = DateTime.now().millisecondsSinceEpoch + durationMs;

    _monotonicLockoutStartMs = monoNow;
    _totalLockoutDurationMs = durationMs;

    await _storage.write(key: _failedAttemptsKey, value: '0');
    await _storage.write(key: _lockoutLevelKey, value: nextLevel.toString());
    await _storage.write(
      key: _lockoutDurationKey,
      value: durationMs.toString(),
    );
    await _storage.write(
      key: _lockoutStartElapsedKey,
      value: monoNow.toString(),
    );
    await _storage.write(
      key: _lockedUntilMonotonicKey,
      value: lockedUntilMonotonic.toString(),
    );
    await _storage.write(
      key: _lockedUntilKey,
      value: lockedUntilWall.toString(),
    );
  }

  /// Fully resets failed attempts AND the escalation level. Must only be called
  /// on a successful PIN, [setPin] or [disableLock] (FIX P1 #11).
  static Future<void> resetFailedAttempts() async {
    _monotonicLockoutStartMs = null;
    _totalLockoutDurationMs = null;
    await _storage.delete(key: _failedAttemptsKey);
    await _storage.delete(key: _lockoutLevelKey);
    await _storage.delete(key: _lockedUntilKey);
    await _storage.delete(key: _lockedUntilMonotonicKey);
    await _storage.delete(key: _lockoutDurationKey);
    await _storage.delete(key: _lockoutStartElapsedKey);
  }

  static Future<void> disableLock() async {
    await _storage.delete(key: _pinKey);
    await _storage.delete(key: _saltKey);
    await _storage.write(key: _enabledKey, value: 'false');
    await resetFailedAttempts();
  }

  static Completer<bool>? _activeAuthCompleter;

  /// Authenticates using the configured [authAction] callback.
  /// If an authentication request is already in-flight, subsequent concurrent calls
  /// await and share the same active authentication result without spawning multiple prompts (E1).
  static Future<bool> authenticate(
      {Future<bool> Function()? authAction}) async {
    if (!await isLockEnabled()) return true;

    if (_activeAuthCompleter != null) {
      return _activeAuthCompleter!.future;
    }

    final completer = Completer<bool>();
    _activeAuthCompleter = completer;

    try {
      final result = authAction != null ? await authAction() : false;
      completer.complete(result);
      return result;
    } catch (e, st) {
      LoggingService.logger('AppLockService')
          .warning('Authentication action threw error', e, st);
      completer.complete(false);
      return false;
    } finally {
      _activeAuthCompleter = null;
    }
  }
}
