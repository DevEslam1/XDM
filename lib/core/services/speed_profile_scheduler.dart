import 'dart:convert';

import 'package:dmx/core/services/bandwidth_governor.dart';
import 'package:dmx/core/services/quiet_hours.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A scheduled bandwidth profile that overrides download/upload limits during
/// a time window on selected days of the week (`1 = Mon` .. `7 = Sun`).
///
/// A limit of `0` means **unlimited**, allowing nighttime profiles to lift a
/// daytime speed cap cleanly.
class SpeedProfile {
  final String id;
  final String name;
  final String startTime; // "HH:mm"
  final String endTime; // "HH:mm"
  final Set<int> daysOfWeek; // 1 (Mon) .. 7 (Sun); empty = every day
  final int downloadLimitBps; // 0 = unlimited
  final int uploadLimitBps; // 0 = unlimited
  final bool enabled;

  const SpeedProfile({
    required this.id,
    required this.name,
    required this.startTime,
    required this.endTime,
    this.daysOfWeek = const {1, 2, 3, 4, 5, 6, 7},
    required this.downloadLimitBps,
    this.uploadLimitBps = 0,
    this.enabled = true,
  });

  /// Returns `true` if this profile is active at [now].
  ///
  /// For midnight-wrapping windows (e.g. `23:00` -> `07:00`), times after
  /// midnight (`00:00` .. `06:59`) are checked against the *previous* day's
  /// weekday so a Friday-night rule correctly runs into Saturday morning.
  bool isActiveAt(DateTime now) {
    if (!enabled) return false;
    final inWindow = QuietHours.isInQuietHours(
      start: startTime,
      end: endTime,
      now: now,
    );
    if (!inWindow) return false;

    if (daysOfWeek.isEmpty) return true;

    final startMin = _parseMinutes(startTime);
    final endMin = _parseMinutes(endTime);
    if (startMin == null || endMin == null) return false;

    final currentMin = now.hour * 60 + now.minute;
    final wrapsMidnight = startMin > endMin;
    if (wrapsMidnight && currentMin < endMin) {
      // After midnight portion belongs to the previous day's schedule.
      final prevDay = now.subtract(const Duration(days: 1)).weekday;
      return daysOfWeek.contains(prevDay);
    }
    return daysOfWeek.contains(now.weekday);
  }

  static int? _parseMinutes(String hhmm) {
    final parts = hhmm.trim().split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return null;
    }
    return h * 60 + m;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'startTime': startTime,
        'endTime': endTime,
        'daysOfWeek': daysOfWeek.toList()..sort(),
        'downloadLimitBps': downloadLimitBps,
        'uploadLimitBps': uploadLimitBps,
        'enabled': enabled,
      };

  factory SpeedProfile.fromJson(Map<String, dynamic> json) {
    final rawDays = (json['daysOfWeek'] as List?)
            ?.map((e) => (e as num).toInt())
            .where((d) => d >= 1 && d <= 7)
            .toSet() ??
        const {1, 2, 3, 4, 5, 6, 7};
    return SpeedProfile(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      startTime: json['startTime'] as String? ?? '00:00',
      endTime: json['endTime'] as String? ?? '00:00',
      daysOfWeek: rawDays,
      downloadLimitBps:
          ((json['downloadLimitBps'] as num?)?.toInt() ?? 0).clamp(0, 1 << 50),
      uploadLimitBps:
          ((json['uploadLimitBps'] as num?)?.toInt() ?? 0).clamp(0, 1 << 50),
      enabled: json['enabled'] as bool? ?? true,
    );
  }
}

class EffectiveSpeedLimits {
  final int downloadLimitBps;
  final int uploadLimitBps;
  final SpeedProfile? activeProfile;

  const EffectiveSpeedLimits({
    required this.downloadLimitBps,
    required this.uploadLimitBps,
    this.activeProfile,
  });
}

/// Evaluates scheduled [SpeedProfile]s and applies the active bandwidth limits
/// to [BandwidthGovernor] (and optionally BitTorrent upload/download limits).
class SpeedProfileScheduler {
  static const String _storeKey = 'xdm_speed_profiles_v1';

  /// Resolves the active speed limits at [now]. The first matching enabled
  /// profile wins and unconditionally replaces [fallbackDownloadBps] /
  /// [fallbackUploadBps] — including when the profile specifies `0` (unlimited).
  static EffectiveSpeedLimits resolve({
    required List<SpeedProfile> profiles,
    required int fallbackDownloadBps,
    int fallbackUploadBps = 0,
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    for (final profile in profiles) {
      if (profile.isActiveAt(ts)) {
        return EffectiveSpeedLimits(
          downloadLimitBps: profile.downloadLimitBps,
          uploadLimitBps: profile.uploadLimitBps,
          activeProfile: profile,
        );
      }
    }
    return EffectiveSpeedLimits(
      downloadLimitBps: fallbackDownloadBps < 0 ? 0 : fallbackDownloadBps,
      uploadLimitBps: fallbackUploadBps < 0 ? 0 : fallbackUploadBps,
    );
  }

  /// Resolves and applies the active download limit directly to [governor].
  static EffectiveSpeedLimits applyToGovernor({
    required BandwidthGovernor governor,
    required List<SpeedProfile> profiles,
    required int fallbackDownloadBps,
    int fallbackUploadBps = 0,
    DateTime? now,
  }) {
    final resolved = resolve(
      profiles: profiles,
      fallbackDownloadBps: fallbackDownloadBps,
      fallbackUploadBps: fallbackUploadBps,
      now: now,
    );
    governor.setGlobalLimit(resolved.downloadLimitBps);
    return resolved;
  }

  Future<List<SpeedProfile>> loadProfiles() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storeKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((e) => SpeedProfile.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveProfiles(List<SpeedProfile> profiles) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _storeKey,
      jsonEncode(profiles.map((p) => p.toJson()).toList()),
    );
  }
}
