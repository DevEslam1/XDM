import 'dart:async';
import 'dart:io';

import 'package:battery_plus/battery_plus.dart';
import 'package:dmx/core/services/background_gate.dart';
import 'package:dmx/core/services/device_tier.dart';
import 'package:dmx/core/services/download_journal.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';

/// Thermal status categories.
enum ThermalStatus { none, fair, moderate, severe, critical }

/// Battery saver operating modes.
enum BatterySaverMode {
  off,
  moderate,
  aggressive;

  bool get isAggressive => this == BatterySaverMode.aggressive;
  bool get isModerate => this == BatterySaverMode.moderate;
  bool get isOff => this == BatterySaverMode.off;
}

/// Central power intelligence. Every subsystem reads from here.
class PowerMonitor {
  static final _log = Logger('PowerMonitor');
  static final Battery _battery = Battery();
  static const _channel = MethodChannel('com.dmx.app/thermal');

  static const int kBatterySaverAggressiveThreshold = 20;
  static const int kBatterySaverModerateThreshold = 40;
  static const int kBatterySaverRestoreThreshold = 30;
  static const int kThermalLimitedMaxThreads = 2;

  static BatteryState _state = BatteryState.unknown;
  static int _level = 100;
  static ThermalStatus _thermal = ThermalStatus.none;
  static StreamSubscription? _sub;
  static Timer? _thermalTimer;
  static bool _screenOn = true;
  static bool isAppForegrounded = true;

  /// Notifies subscribers immediately whenever [batterySaverMode] changes.
  static final ValueNotifier<BatterySaverMode> batterySaverModeNotifier =
      ValueNotifier<BatterySaverMode>(BatterySaverMode.off);

  /// Notifies subscribers immediately whenever [throttleFactor] changes.
  static final ValueNotifier<double> throttleFactorNotifier =
      ValueNotifier<double>(1.0);

  /// Notifies subscribers immediately whenever [isCharging] changes.
  static final ValueNotifier<bool> isChargingNotifier =
      ValueNotifier<bool>(false);

  static bool thermalThreadLimitingEnabled = true;
  static bool powerBandwidthThrottlingEnabled = true;

  static StreamController<bool> _screenStateController =
      StreamController<bool>.broadcast();
  static Stream<bool> get screenStateStream {
    if (_screenStateController.isClosed) {
      _screenStateController = StreamController<bool>.broadcast();
    }
    return _screenStateController.stream;
  }

  static BatteryState get batteryState => _state;
  static int get batteryLevel => _level;
  static ThermalStatus get thermal => _thermal;
  static bool get isCharging =>
      _state == BatteryState.charging || _state == BatteryState.full;
  static bool get screenOff => !_screenOn;
  @visibleForTesting
  static set screenOff(bool val) => _screenOn = !val;

  static bool? _isLowEndDeviceCache;
  static bool get isLowEndDevice {
    if (_isLowEndDeviceCache != null) return _isLowEndDeviceCache!;
    try {
      if (kIsWeb) return false;
      // FIX(M-21): Consult DeviceTierService which accounts for both RAM and CPU cores.
      return _isLowEndDeviceCache = DeviceTierService.current.isLowEnd;
    } catch (_) {
      try {
        return _isLowEndDeviceCache = (Platform.numberOfProcessors <= 2);
      } catch (_) {
        return false;
      }
    }
  }

  @visibleForTesting
  static set isLowEndDevice(bool val) => _isLowEndDeviceCache = val;

  @visibleForTesting
  static void setLowEndDevice(bool val) => _isLowEndDeviceCache = val;

  static BatterySaverMode? _lastSaverMode;

  static BatterySaverMode get batterySaverMode {
    if (_thermal == ThermalStatus.severe ||
        _thermal == ThermalStatus.critical) {
      _lastSaverMode = BatterySaverMode.aggressive;
      return BatterySaverMode.aggressive;
    }
    if (isCharging) {
      _lastSaverMode = BatterySaverMode.off;
      return BatterySaverMode.off;
    }
    if (_level < kBatterySaverAggressiveThreshold) {
      _lastSaverMode = BatterySaverMode.aggressive;
    } else if (_level < kBatterySaverModerateThreshold) {
      // Moderate band [20, 40). Once in aggressive mode, hold it until the
      // battery climbs back above the restore threshold to avoid flapping.
      if (_lastSaverMode == BatterySaverMode.aggressive &&
          _level < kBatterySaverRestoreThreshold) {
        _lastSaverMode = BatterySaverMode.aggressive;
      } else {
        _lastSaverMode = BatterySaverMode.moderate;
      }
    } else {
      _lastSaverMode = BatterySaverMode.off;
    }
    return _lastSaverMode!;
  }

  static bool get isLowPowerMode => batterySaverMode != BatterySaverMode.off;

  /// Thermal and battery-aware thread limiter.
  static int get maxAllowedThreads {
    if (thermalThreadLimitingEnabled &&
        (_thermal == ThermalStatus.severe ||
            _thermal == ThermalStatus.critical)) {
      return kThermalLimitedMaxThreads;
    }
    if (batterySaverMode == BatterySaverMode.aggressive) {
      return 1;
    }
    return 16;
  }

  static bool _hasActiveDownloads = false;

  static void setDownloadActive(bool active) {
    if (_hasActiveDownloads != active) {
      _hasActiveDownloads = active;
      _startThermalTimer();
    }
  }

  static void setScreenOn(bool on) {
    if (_screenOn != on) {
      _screenOn = on;
      if (!_screenStateController.isClosed) {
        _screenStateController.add(on);
      }
      _notifyThrottleFactor();
      _startThermalTimer();
      if (!on) {
        unawaited(
          DownloadJournal.flushAllActive().catchError((Object e) {
            _log.fine('[Power] flushAllActive on screen off failed: $e');
          }),
        );
      }
    }
  }

  @visibleForTesting
  static void setBatteryLevelForTesting(int level) {
    _level = level;
    _lastSaverMode = null;
    _notifyThrottleFactor();
  }

  @visibleForTesting
  static void setBatteryStateForTesting(BatteryState state) {
    _state = state;
    _lastSaverMode = null;
    _notifyThrottleFactor();
  }

  @visibleForTesting
  static void setThermalStatusForTesting(ThermalStatus status) {
    _thermal = status;
    _notifyThrottleFactor();
  }

  static void _notifyThrottleFactor() {
    batterySaverModeNotifier.value = batterySaverMode;
    throttleFactorNotifier.value = throttleFactor;
    isChargingNotifier.value = isCharging;
  }

  static double _thermalGuardFactor = 1.0;

  /// Applies an explicit thermal-guard throttle factor (e.g. 0.5 when battery
  /// temperature exceeds the user's ThermalGuardConfig threshold, 1.0 normal).
  static void setThermalGuardFactor(double factor) {
    final clamped = factor.clamp(0.1, 1.0);
    if ((clamped - _thermalGuardFactor).abs() < 0.001) return;
    _thermalGuardFactor = clamped;
    _notifyThrottleFactor();
  }

  /// Master "aggression" scalar: 1.0 = full power, 0.3 = conserve hard.
  static double get throttleFactor {
    if (!powerBandwidthThrottlingEnabled) return _thermalGuardFactor;
    var f = 1.0;
    if (!isCharging) {
      if (_level < kBatterySaverAggressiveThreshold) {
        f *= 0.5;
      } else if (_level < kBatterySaverModerateThreshold) {
        f *= 0.75;
      }
    }
    // When screen is off + thermal is moderate or worse, be more conservative
    final effectiveThermal = (screenOff && _thermal == ThermalStatus.moderate)
        ? ThermalStatus.severe
        : _thermal;

    switch (effectiveThermal) {
      case ThermalStatus.critical:
        f *= 0.3;
        break;
      case ThermalStatus.severe:
        f *= 0.5;
        break;
      case ThermalStatus.moderate:
        f *= 0.7;
        break;
      default:
        break;
    }
    f *= _thermalGuardFactor;
    // Only apply the moderate 0.6 floor when thermal stress is not actively
    // demanding a stricter slowdown.
    final hasThermalStress =
        effectiveThermal.index >= ThermalStatus.moderate.index ||
            _thermalGuardFactor < 1.0;
    final double floor =
        (!hasThermalStress && batterySaverMode == BatterySaverMode.moderate)
            ? 0.6
            : 0.3;
    return f.clamp(floor, 1.0);
  }

  static Future<void> init() async {
    try {
      _powerChannel.setMethodCallHandler((call) async {
        if (call.method == 'screenStateChanged') {
          final on = call.arguments as bool? ?? true;
          setScreenOn(on);
        }
      });
      await updateScreenStateFromPlatform();
    } catch (e) {
      _log.warning('[Power] Screen state listener init failed: $e');
    }
    try {
      _sub = _battery.onBatteryStateChanged.listen((s) {
        _state = s;
        _notifyThrottleFactor();
        _log.info('[Power] State: $s');
      });
      _level = await _battery.batteryLevel;
      _notifyThrottleFactor();
    } catch (e) {
      _log.warning('[Power] Battery listener init failed: $e');
    }
    try {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onThermalStatusChanged') {
          final status = call.arguments as String?;
          if (status != null) {
            applyThermalStatusString(status);
          }
        }
      });
    } catch (e) {
      _log.warning('[Power] Thermal push listener init failed: $e');
    }
    await _pollThermalOnce();
    _startThermalTimer();
  }

  /// Applies a platform thermal status string immediately (used by Android 10+
  /// PowerManager.OnThermalStatusChangedListener push callbacks and tests).
  static void applyThermalStatusString(String status) {
    final next = ThermalStatus.values.firstWhere(
      (t) => t.name == status,
      orElse: () => ThermalStatus.none,
    );
    if (next == _thermal) return;
    _thermal = next;
    _notifyThrottleFactor();
    _startThermalTimer();
    _log.info('[Power] Thermal push update: $_thermal');
  }

  static Future<void> _pollThermalOnce() async {
    if (kIsWeb) return;
    final prevThermal = _thermal;
    try {
      if (Platform.isAndroid) {
        final status = await _channel.invokeMethod<String>('getThermalStatus');
        if (status != null) {
          _thermal = ThermalStatus.values.firstWhere(
            (t) => t.name == status,
            orElse: () => ThermalStatus.none,
          );
        }
      } else if (Platform.isIOS) {
        final raw = await _channel.invokeMethod<int>('getThermalStatus');
        if (raw != null) {
          _thermal = switch (raw) {
            0 => ThermalStatus.none,
            1 => ThermalStatus.fair,
            2 => ThermalStatus.severe,
            3 => ThermalStatus.critical,
            _ => ThermalStatus.none,
          };
        }
      }
      _level = await _battery.batteryLevel;
      _notifyThrottleFactor();
      if (_thermal != prevThermal) {
        _startThermalTimer();
      }
    } catch (e) {
      _log.info('[PowerMonitor] thermal poll skipped: $e');
    }
  }

  /// Poll thermal status periodically (native bridge on Android/iOS).
  /// Adaptive intervals:
  /// - Active download + thermal stress (throttleFactor < 0.8): 15s
  /// - Active download normal: 60s
  /// - No active downloads: 120s
  static void _startThermalTimer() {
    _thermalTimer?.cancel();

    // Stop if no active downloads
    if (!_hasActiveDownloads) return;

    final int intervalSeconds;
    if (PowerMonitor.screenOff || !isAppForegrounded) {
      intervalSeconds =
          _thermal.index >= ThermalStatus.moderate.index ? 45 : 120;
    } else if (_thermal.index >= ThermalStatus.moderate.index) {
      // Respond promptly to thermal stress instead of slowing via adaptInterval.
      intervalSeconds = 15;
    } else {
      intervalSeconds = BackgroundGate.adaptInterval(
        const Duration(seconds: 60),
      ).inSeconds;
    }

    _thermalTimer = Timer.periodic(Duration(seconds: intervalSeconds), (_) {
      if (PowerMonitor.screenOff && !_hasActiveDownloads) return;
      _pollThermalOnce();
    });
  }

  @visibleForTesting
  static void setBatteryForTesting({
    required int level,
    required BatteryState state,
  }) {
    _level = level;
    _state = state;
    _lastSaverMode = null;
    _notifyThrottleFactor();
  }

  @visibleForTesting
  static void setThermalForTesting(ThermalStatus thermal) {
    _thermal = thermal;
    _notifyThrottleFactor();
  }

  static const _powerChannel = MethodChannel('com.dmx.app/power');

  /// Prompts the user to exempt the app from battery optimizations (Android).
  /// Silent no-op when unsupported or rejected by the platform.
  static Future<void> requestIgnoreBatteryOptimizations() async {
    if (!Platform.isAndroid) return;
    try {
      await _powerChannel.invokeMethod<void>(
        'requestIgnoreBatteryOptimizations',
      );
    } catch (e) {
      _log.info('[Power] ignore-battery-optimizations prompt skipped: $e');
    }
  }

  static Future<void> updateScreenStateFromPlatform() async {
    if (kIsWeb) return;
    try {
      final res = await _powerChannel.invokeMethod<bool>('isScreenOn');
      if (res != null) {
        setScreenOn(res);
      }
    } catch (_) {}
  }

  // FIX-1.3: Close StreamControllers and cancel timers on dispose
  static void dispose() {
    _sub?.cancel();
    _sub = null;
    _thermalTimer?.cancel();
    _thermalTimer = null;
    if (!_screenStateController.isClosed) {
      _screenStateController.close();
    }
  }
}
