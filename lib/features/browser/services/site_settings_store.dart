import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

class SiteSettings {
  final bool? desktopMode;
  final bool? adBlockEnabled;
  final double? zoomLevel;
  final bool? javascriptEnabled;
  final bool? popupsAllowed;
  final List<String>? customCss;
  final List<String>? customJs;

  const SiteSettings({
    this.desktopMode,
    this.adBlockEnabled,
    this.zoomLevel,
    this.javascriptEnabled,
    this.popupsAllowed,
    this.customCss,
    this.customJs,
  });

  SiteSettings copyWith({
    bool? desktopMode,
    bool clearDesktopMode = false,
    bool? adBlockEnabled,
    bool clearAdBlockEnabled = false,
    double? zoomLevel,
    bool clearZoomLevel = false,
    bool? javascriptEnabled,
    bool clearJavascriptEnabled = false,
    bool? popupsAllowed,
    bool clearPopupsAllowed = false,
    List<String>? customCss,
    List<String>? customJs,
  }) =>
      SiteSettings(
        desktopMode:
            clearDesktopMode ? null : (desktopMode ?? this.desktopMode),
        adBlockEnabled: clearAdBlockEnabled
            ? null
            : (adBlockEnabled ?? this.adBlockEnabled),
        zoomLevel: clearZoomLevel ? null : (zoomLevel ?? this.zoomLevel),
        javascriptEnabled: clearJavascriptEnabled
            ? null
            : (javascriptEnabled ?? this.javascriptEnabled),
        popupsAllowed:
            clearPopupsAllowed ? null : (popupsAllowed ?? this.popupsAllowed),
        customCss: customCss ?? this.customCss,
        customJs: customJs ?? this.customJs,
      );

  Map<String, dynamic> toJson() => {
        if (desktopMode != null) 'desktopMode': desktopMode,
        if (adBlockEnabled != null) 'adBlockEnabled': adBlockEnabled,
        if (zoomLevel != null && zoomLevel!.isFinite) 'zoomLevel': zoomLevel,
        if (javascriptEnabled != null) 'javascriptEnabled': javascriptEnabled,
        if (popupsAllowed != null) 'popupsAllowed': popupsAllowed,
        if (customCss != null) 'customCss': customCss,
        if (customJs != null) 'customJs': customJs,
      };

  factory SiteSettings.fromJson(Map<String, dynamic> json) {
    final rawZoom = (json['zoomLevel'] as num?)?.toDouble();
    return SiteSettings(
      desktopMode: json['desktopMode'] as bool?,
      adBlockEnabled: json['adBlockEnabled'] as bool?,
      zoomLevel: (rawZoom != null && rawZoom.isFinite) ? rawZoom : null,
      javascriptEnabled: json['javascriptEnabled'] as bool?,
      popupsAllowed: json['popupsAllowed'] as bool?,
      customCss: (json['customCss'] as List?)?.cast<String>(),
      customJs: (json['customJs'] as List?)?.cast<String>(),
    );
  }
}

class SiteSettingsStore {
  static const _storeKey = 'browser_site_settings';

  Map<String, SiteSettings>? _cache;
  final Lock _lock = Lock();

  /// Normalizes any URL, host:port, IPv6 `[::1]:8080`, or trailing-dot host
  /// (`example.com.`) into a canonical lowercase hostname key.
  static String normalizeHost(String hostOrUrl) {
    var s = hostOrUrl.trim().toLowerCase();
    if (s.isEmpty) return '';

    if (s.contains('://')) {
      try {
        final uri = Uri.parse(s);
        if (uri.host.isNotEmpty) {
          s = uri.host.toLowerCase();
          if (s.contains(':') && !s.startsWith('[')) {
            s = '[$s]';
          }
        } else {
          s = s.split('://').last;
        }
      } catch (_) {
        s = s.split('://').last;
      }
    } else if (s.startsWith('//')) {
      s = s.substring(2);
    }

    for (final sep in const ['/', '?', '#']) {
      final idx = s.indexOf(sep);
      if (idx != -1) s = s.substring(0, idx);
    }

    final atIdx = s.lastIndexOf('@');
    if (atIdx != -1) {
      s = s.substring(atIdx + 1);
    }

    if (s.startsWith('[')) {
      final closeIdx = s.indexOf(']');
      if (closeIdx != -1) {
        s = s.substring(0, closeIdx + 1);
      }
    } else if (s.indexOf(':') == s.lastIndexOf(':') && s.contains(':')) {
      s = s.substring(0, s.indexOf(':'));
    } else if (s.contains(':')) {
      s = '[$s]';
    }

    s = s.trim();
    while (s.endsWith('.')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  Future<Map<String, SiteSettings>> _loadUnlocked() async {
    if (_cache != null) return _cache!;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storeKey);
    if (raw == null || raw.isEmpty) {
      _cache = {};
      return _cache!;
    }
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final loaded = <String, SiteSettings>{};
      for (final entry in map.entries) {
        final normKey = normalizeHost(entry.key);
        if (normKey.isNotEmpty && entry.value is Map<String, dynamic>) {
          loaded[normKey] =
              SiteSettings.fromJson(entry.value as Map<String, dynamic>);
        }
      }
      _cache = loaded;
    } catch (e, st) {
      Logger('site_settings_store')
          .warning('[site_settings_store] operation failed', e, st);
      _cache = {};
    }
    return _cache!;
  }

  Future<void> _persistUnlocked(Map<String, SiteSettings> all) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = jsonEncode(all.map((k, v) => MapEntry(k, v.toJson())));
    await prefs.setString(_storeKey, raw);
  }

  /// Resolves settings for [host] (accepts URL or host), checking exact host
  /// first and falling back up parent domains (`www.example.com` -> `example.com`).
  Future<SiteSettings> getForHost(String host) async {
    final norm = normalizeHost(host);
    if (norm.isEmpty) return const SiteSettings();

    return _lock.synchronized(() async {
      final all = await _loadUnlocked();
      final exact = all[norm];
      if (exact != null) return exact;

      if (!norm.startsWith('[')) {
        final parts = norm.split('.');
        for (var i = 1; i < parts.length - 1; i++) {
          final parent = parts.sublist(i).join('.');
          final inherited = all[parent];
          if (inherited != null) return inherited;
        }
      }
      return const SiteSettings();
    });
  }

  Future<void> saveForHost(String host, SiteSettings settings) async {
    final norm = normalizeHost(host);
    if (norm.isEmpty) return;

    return _lock.synchronized(() async {
      final all = await _loadUnlocked();
      all[norm] = settings;
      await _persistUnlocked(all);
    });
  }

  Future<void> updateForHost(String host, SiteSettings settings) =>
      saveForHost(host, settings);

  Future<void> removeForHost(String host) async {
    final norm = normalizeHost(host);
    if (norm.isEmpty) return;

    return _lock.synchronized(() async {
      final all = await _loadUnlocked();
      if (all.remove(norm) != null) {
        await _persistUnlocked(all);
      }
    });
  }

  Future<double> getZoom(String host) async {
    final settings = await getForHost(host);
    return settings.zoomLevel ?? 1.0;
  }

  Future<void> setZoom(String host, double level) async {
    if (!level.isFinite) return;
    final settings = await getForHost(host);
    await saveForHost(host, settings.copyWith(zoomLevel: level));
  }

  void clearCache() {
    _cache = null;
  }

  /// Exports all site settings as a JSON-serializable map for backup/restore.
  Future<Map<String, dynamic>> exportAll() async {
    return _lock.synchronized(() async {
      final map = await _loadUnlocked();
      return {
        for (final entry in map.entries) entry.key: entry.value.toJson(),
      };
    });
  }

  /// Imports site settings from a backup map.
  Future<void> importAll(
    Map<String, dynamic> data, {
    bool replaceExisting = false,
  }) async {
    await _lock.synchronized(() async {
      final map =
          replaceExisting ? <String, SiteSettings>{} : await _loadUnlocked();
      for (final entry in data.entries) {
        final normKey = normalizeHost(entry.key);
        if (normKey.isNotEmpty && entry.value is Map) {
          map[normKey] = SiteSettings.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
        }
      }
      _cache = map;
      final prefs = await SharedPreferences.getInstance();
      final payload = <String, dynamic>{
        for (final entry in map.entries) entry.key: entry.value.toJson(),
      };
      await prefs.setString(_storeKey, jsonEncode(payload));
    });
  }
}
