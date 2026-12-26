import 'dart:convert';

import 'package:dmx/features/browser/services/site_settings_store.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

/// Per-domain download automation rule (custom save folder, thread cap,
/// per-task speed limit, auto-unarchive, and default headers).
class DomainRule {
  final String host;
  final String? savePath;
  final int? threadCount;
  final int? speedLimitKbps;
  final bool autoUnarchive;
  final bool deleteArchiveAfterExtract;
  final String? category;
  final Map<String, String> customHeaders;

  const DomainRule({
    required this.host,
    this.savePath,
    this.threadCount,
    this.speedLimitKbps,
    this.autoUnarchive = false,
    this.deleteArchiveAfterExtract = false,
    this.category,
    this.customHeaders = const {},
  });

  DomainRule copyWith({
    String? host,
    String? savePath,
    int? threadCount,
    int? speedLimitKbps,
    bool? autoUnarchive,
    bool? deleteArchiveAfterExtract,
    String? category,
    Map<String, String>? customHeaders,
  }) =>
      DomainRule(
        host: host ?? this.host,
        savePath: savePath ?? this.savePath,
        threadCount: threadCount ?? this.threadCount,
        speedLimitKbps: speedLimitKbps ?? this.speedLimitKbps,
        autoUnarchive: autoUnarchive ?? this.autoUnarchive,
        deleteArchiveAfterExtract:
            deleteArchiveAfterExtract ?? this.deleteArchiveAfterExtract,
        category: category ?? this.category,
        customHeaders: customHeaders ?? this.customHeaders,
      );

  Map<String, dynamic> toJson() => {
        'host': host,
        if (savePath != null && savePath!.isNotEmpty) 'savePath': savePath,
        if (threadCount != null && threadCount! > 0) 'threadCount': threadCount,
        if (speedLimitKbps != null && speedLimitKbps! >= 0)
          'speedLimitKbps': speedLimitKbps,
        'autoUnarchive': autoUnarchive,
        'deleteArchiveAfterExtract': deleteArchiveAfterExtract,
        if (category != null && category!.isNotEmpty) 'category': category,
        if (customHeaders.isNotEmpty) 'customHeaders': customHeaders,
      };

  factory DomainRule.fromJson(Map<String, dynamic> json) {
    final rawHeaders = json['customHeaders'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        if (k is String && v is String && k.isNotEmpty) {
          headers[k] = v;
        }
      });
    }
    return DomainRule(
      host: (json['host'] as String? ?? '').trim().toLowerCase(),
      savePath: json['savePath'] as String?,
      threadCount: (json['threadCount'] as num?)?.toInt(),
      speedLimitKbps: (json['speedLimitKbps'] as num?)?.toInt(),
      autoUnarchive: json['autoUnarchive'] as bool? ?? false,
      deleteArchiveAfterExtract:
          json['deleteArchiveAfterExtract'] as bool? ?? false,
      category: json['category'] as String?,
      customHeaders: Map.unmodifiable(headers),
    );
  }
}

/// Persistent store for per-domain download rules.
///
/// Supports both exact host matches (`cdn.example.com`) and wildcard subdomain
/// rules (`*.example.com`), always preferring exact matches over wildcards.
class DomainRuleStore {
  static const String _storeKey = 'xdm_domain_rules_v1';
  static final Logger _log = Logger('domain_rule_store');

  static Map<String, DomainRule>? _cache;
  static final Lock _lock = Lock();

  /// Clears the shared in-memory cache so the next read reloads from disk.
  static void invalidateCache() {
    _cache = null;
  }

  static String normalizeRuleHost(String hostOrUrl) {
    final trimmed = hostOrUrl.trim().toLowerCase();
    if (trimmed.startsWith('*.')) {
      final base = SiteSettingsStore.normalizeHost(trimmed.substring(2));
      return base.isEmpty ? '' : '*.$base';
    }
    return SiteSettingsStore.normalizeHost(trimmed);
  }

  Future<Map<String, DomainRule>> _loadUnlocked() async {
    if (_cache != null) return _cache!;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storeKey);
    if (raw == null || raw.isEmpty) {
      _cache = {};
      return _cache!;
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final loaded = <String, DomainRule>{};
      for (final entry in decoded.entries) {
        final key = normalizeRuleHost(entry.key);
        if (key.isNotEmpty && entry.value is Map<String, dynamic>) {
          loaded[key] = DomainRule.fromJson(
            entry.value as Map<String, dynamic>,
          ).copyWith(host: key);
        }
      }
      _cache = loaded;
    } catch (e, st) {
      _log.warning('[DomainRuleStore] Failed to load rules', e, st);
      _cache = {};
    }
    return _cache!;
  }

  Future<void> _saveUnlocked(Map<String, DomainRule> rules) async {
    final prefs = await SharedPreferences.getInstance();
    final payload = <String, dynamic>{
      for (final entry in rules.entries) entry.key: entry.value.toJson(),
    };
    await prefs.setString(_storeKey, jsonEncode(payload));
  }

  /// Adds or updates a [DomainRule] keyed by its normalized host.
  Future<void> setRule(DomainRule rule) async {
    final key = normalizeRuleHost(rule.host);
    if (key.isEmpty) return;
    await _lock.synchronized(() async {
      final map = await _loadUnlocked();
      map[key] = rule.copyWith(host: key);
      await _saveUnlocked(map);
    });
  }

  /// Removes the rule for [hostOrUrl].
  Future<void> removeRule(String hostOrUrl) async {
    final key = normalizeRuleHost(hostOrUrl);
    if (key.isEmpty) return;
    await _lock.synchronized(() async {
      final map = await _loadUnlocked();
      if (map.remove(key) != null) {
        await _saveUnlocked(map);
      }
    });
  }

  /// Returns all configured domain rules.
  Future<List<DomainRule>> listRules() async {
    return _lock.synchronized(() async {
      final map = await _loadUnlocked();
      return List.unmodifiable(map.values);
    });
  }

  /// Matches the most specific rule for [urlOrHost]:
  /// 1. Exact host match (`files.example.com`)
  /// 2. Longest matching wildcard suffix (`*.example.com` before `*.com`)
  Future<DomainRule?> matchRule(String urlOrHost) async {
    final host = SiteSettingsStore.normalizeHost(urlOrHost);
    if (host.isEmpty) return null;

    return _lock.synchronized(() async {
      final map = await _loadUnlocked();
      final exact = map[host];
      if (exact != null) return exact;

      DomainRule? bestWildcard;
      var bestLen = -1;
      for (final entry in map.entries) {
        final pattern = entry.key;
        if (!pattern.startsWith('*.')) continue;
        final suffix = pattern.substring(1); // `.example.com`
        final bareDomain = pattern.substring(2); // `example.com`
        if (host == bareDomain || host.endsWith(suffix)) {
          if (suffix.length > bestLen) {
            bestLen = suffix.length;
            bestWildcard = entry.value;
          }
        }
      }
      return bestWildcard;
    });
  }

  /// Exports all rules as a JSON-serializable map for backup/restore.
  Future<Map<String, dynamic>> exportAll() async {
    return _lock.synchronized(() async {
      final map = await _loadUnlocked();
      return {
        for (final entry in map.entries) entry.key: entry.value.toJson(),
      };
    });
  }

  /// Imports rules from a backup map, optionally merging with existing rules.
  Future<void> importAll(
    Map<String, dynamic> data, {
    bool replaceExisting = false,
  }) async {
    await _lock.synchronized(() async {
      final map = replaceExisting ? <String, DomainRule>{} : await _loadUnlocked();
      for (final entry in data.entries) {
        final key = normalizeRuleHost(entry.key);
        if (key.isEmpty || entry.value is! Map) continue;
        final raw = Map<String, dynamic>.from(entry.value as Map);
        map[key] = DomainRule.fromJson(raw).copyWith(host: key);
      }
      _cache = map;
      await _saveUnlocked(map);
    });
  }

  /// Clears in-memory cache (useful in tests after resetting SharedPreferences).
  void clearCache() {
    _cache = null;
  }
}
