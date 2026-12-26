import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Recommended runtime action computed by [ThermalGuardPolicy].
enum ThermalGuardAction {
  normal,
  throttleHalf,
  pauseAll,
}

/// Persisted user configuration for Android battery & thermal protection.
class ThermalGuardConfig {
  final bool enabled;
  final double maxBatteryTempC;
  final int minBatteryPercent;
  final bool chargeOnlyMode;
  final bool autoScanMedia;

  const ThermalGuardConfig({
    this.enabled = true,
    this.maxBatteryTempC = 41.0,
    this.minBatteryPercent = 15,
    this.chargeOnlyMode = false,
    this.autoScanMedia = true,
  });

  ThermalGuardConfig copyWith({
    bool? enabled,
    double? maxBatteryTempC,
    int? minBatteryPercent,
    bool? chargeOnlyMode,
    bool? autoScanMedia,
  }) {
    return ThermalGuardConfig(
      enabled: enabled ?? this.enabled,
      maxBatteryTempC: maxBatteryTempC ?? this.maxBatteryTempC,
      minBatteryPercent: minBatteryPercent ?? this.minBatteryPercent,
      chargeOnlyMode: chargeOnlyMode ?? this.chargeOnlyMode,
      autoScanMedia: autoScanMedia ?? this.autoScanMedia,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'maxBatteryTempC': maxBatteryTempC,
        'minBatteryPercent': minBatteryPercent,
        'chargeOnlyMode': chargeOnlyMode,
        'autoScanMedia': autoScanMedia,
      };

  factory ThermalGuardConfig.fromJson(Map<String, dynamic> json) {
    return ThermalGuardConfig(
      enabled: json['enabled'] as bool? ?? true,
      maxBatteryTempC:
          ((json['maxBatteryTempC'] as num?)?.toDouble() ?? 41.0)
              .clamp(35.0, 50.0),
      minBatteryPercent:
          ((json['minBatteryPercent'] as num?)?.toInt() ?? 15).clamp(0, 50),
      chargeOnlyMode: json['chargeOnlyMode'] as bool? ?? false,
      autoScanMedia: json['autoScanMedia'] as bool? ?? true,
    );
  }
}

/// Pure-Dart policy engine deciding whether active transfers should run at full
/// speed, throttle down to cool the battery, or pause completely.
class ThermalGuardPolicy {
  const ThermalGuardPolicy._();

  static const double coolDownHysteresisC = 1.5;

  static ThermalGuardAction evaluate({
    required ThermalGuardConfig config,
    required double? batteryTempC,
    required int batteryLevel,
    required bool isCharging,
    ThermalGuardAction previousAction = ThermalGuardAction.normal,
  }) {
    if (!config.enabled) return ThermalGuardAction.normal;

    if (config.chargeOnlyMode && !isCharging) {
      return ThermalGuardAction.pauseAll;
    }

    if (!isCharging &&
        config.minBatteryPercent > 0 &&
        batteryLevel > 0 &&
        batteryLevel <= config.minBatteryPercent) {
      return ThermalGuardAction.pauseAll;
    }

    if (batteryTempC != null) {
      final pauseThreshold = previousAction == ThermalGuardAction.pauseAll
          ? config.maxBatteryTempC + 3.0 - coolDownHysteresisC
          : config.maxBatteryTempC + 3.0;
      if (batteryTempC >= pauseThreshold) {
        return ThermalGuardAction.pauseAll;
      }
      final throttleThreshold =
          previousAction != ThermalGuardAction.normal
              ? config.maxBatteryTempC - coolDownHysteresisC
              : config.maxBatteryTempC;
      if (batteryTempC >= throttleThreshold) {
        return ThermalGuardAction.throttleHalf;
      }
    }

    return ThermalGuardAction.normal;
  }
}

/// Android system integration bridge:
/// - Battery temperature telemetry (`BatteryManager.EXTRA_TEMPERATURE`)
/// - OEM Auto-Start / Background Restriction settings launcher
/// - Instant MediaScanner indexing for completed media files
/// - Persistent [ThermalGuardConfig] storage
class AndroidSystemBridge {
  static const MethodChannel _thermalChannel =
      MethodChannel('com.dmx.app/thermal');
  static const MethodChannel _powerChannel =
      MethodChannel('com.dmx.app/power');
  static const MethodChannel _mediaChannel =
      MethodChannel('com.dmx.app/media');

  static const String _configKey = 'xdm_android_thermal_guard_v1';

  static const Set<String> _mediaExtensions = {
    '.mp4',
    '.mkv',
    '.webm',
    '.mov',
    '.m4v',
    '.avi',
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.gif',
    '.heic',
    '.mp3',
    '.m4a',
    '.flac',
    '.ogg',
    '.wav',
    '.opus',
    '.aac',
  };

  static bool isMediaFile(String path) {
    final lower = path.trim().toLowerCase();
    for (final ext in _mediaExtensions) {
      if (lower.endsWith(ext)) return true;
    }
    return false;
  }

  static Future<ThermalGuardConfig> loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_configKey);
    if (raw == null || raw.isEmpty) return const ThermalGuardConfig();
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return ThermalGuardConfig.fromJson(map);
    } catch (_) {
      return const ThermalGuardConfig();
    }
  }

  static Future<void> saveConfig(ThermalGuardConfig config) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_configKey, jsonEncode(config.toJson()));
  }

  /// Reads current battery temperature in Celsius on Android, or `null` when
  /// unavailable / on non-Android platforms.
  static Future<double?> getBatteryTemperatureC() async {
    if (!Platform.isAndroid) return null;
    try {
      final val = await _thermalChannel.invokeMethod<num>(
        'getBatteryTemperatureC',
      );
      return val?.toDouble();
    } catch (_) {
      return null;
    }
  }

  /// Returns device manufacturer & model metadata for OEM guidance.
  static Future<Map<String, String>> getDeviceOemInfo() async {
    if (!Platform.isAndroid) {
      return const {'manufacturer': '', 'brand': '', 'model': ''};
    }
    try {
      final raw = await _powerChannel.invokeMapMethod<String, dynamic>(
        'getDeviceOemInfo',
      );
      return {
        'manufacturer': (raw?['manufacturer'] as String?) ?? '',
        'brand': (raw?['brand'] as String?) ?? '',
        'model': (raw?['model'] as String?) ?? '',
      };
    } catch (_) {
      return const {'manufacturer': '', 'brand': '', 'model': ''};
    }
  }

  /// Opens the manufacturer-specific Auto-Start / Background Activity settings
  /// screen on Realme/Oppo/OnePlus (ColorOS), Xiaomi (MIUI/HyperOS), Samsung,
  /// Huawei/Honor, or Vivo, falling back to App Info.
  static Future<bool> openOemAutoStartSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _powerChannel.invokeMethod<bool>(
        'openOemAutoStartSettings',
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Triggers Android's `MediaScannerConnection` so completed videos, images,
  /// and audio files appear immediately in Gallery and music players.
  static Future<bool> scanMediaFile(String filePath) async {
    if (!Platform.isAndroid || filePath.trim().isEmpty) return false;
    if (!isMediaFile(filePath)) return false;
    try {
      final config = await loadConfig();
      if (!config.autoScanMedia) return false;
      final ok = await _mediaChannel.invokeMethod<bool>(
        'scanMedia',
        {'path': filePath},
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
