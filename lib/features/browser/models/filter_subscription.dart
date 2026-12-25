/// Represents a user-added custom AdBlock filter list subscription (e.g.
/// EasyList Arabic or AdGuard Annoyances).
class FilterSubscription {
  final String id;
  final String name;
  final String url;
  final bool enabled;
  final int lastUpdatedMs;
  final int ruleCount;
  final String? lastError;

  const FilterSubscription({
    required this.id,
    required this.name,
    required this.url,
    this.enabled = true,
    this.lastUpdatedMs = 0,
    this.ruleCount = 0,
    this.lastError,
  });

  FilterSubscription copyWith({
    String? name,
    String? url,
    bool? enabled,
    int? lastUpdatedMs,
    int? ruleCount,
    String? lastError,
    bool clearError = false,
  }) {
    return FilterSubscription(
      id: id,
      name: name ?? this.name,
      url: url ?? this.url,
      enabled: enabled ?? this.enabled,
      lastUpdatedMs: lastUpdatedMs ?? this.lastUpdatedMs,
      ruleCount: ruleCount ?? this.ruleCount,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'enabled': enabled,
        'lastUpdatedMs': lastUpdatedMs,
        'ruleCount': ruleCount,
        'lastError': lastError,
      };

  factory FilterSubscription.fromJson(Map<String, dynamic> json) {
    return FilterSubscription(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      url: json['url']?.toString() ?? '',
      enabled: json['enabled'] as bool? ?? true,
      lastUpdatedMs: (json['lastUpdatedMs'] as num?)?.toInt() ?? 0,
      ruleCount: (json['ruleCount'] as num?)?.toInt() ?? 0,
      lastError: json['lastError']?.toString(),
    );
  }

  /// Curated HTTPS filter list presets users can subscribe to with one tap.
  static const List<({String name, String nameAr, String url})> presets = [
    (
      name: 'EasyList Arabic (Liste AR)',
      nameAr: 'قائمة الإعلانات العربية (Liste AR)',
      url: 'https://easylist-downloads.adblockplus.org/liste_ar.txt',
    ),
    (
      name: 'AdGuard Annoyances',
      nameAr: 'إزعاجات AdGuard (نوافذ منبثقة وإشعارات)',
      url: 'https://filters.adtidy.org/extension/ublock/filters/14.txt',
    ),
    (
      name: 'uBlock Annoyances',
      nameAr: 'إزعاجات uBlock',
      url:
          'https://ublockorigin.github.io/uAssets/filters/annoyances-others.txt',
    ),
    (
      name: 'Fanboy Cookie Notices',
      nameAr: 'إخفاء إشعارات ملفات الارتباط (Cookies)',
      url: 'https://secure.fanboy.co.nz/fanboy-cookiemonster.txt',
    ),
  ];
}
