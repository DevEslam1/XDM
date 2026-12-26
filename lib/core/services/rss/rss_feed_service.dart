import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

/// Parsed entry from an RSS 2.0 `<item>` or Atom `<entry>`.
class RssItem {
  final String guid;
  final String title;
  final String downloadUrl;
  final int sizeBytes;
  final DateTime? publishedAt;
  final String? description;

  const RssItem({
    required this.guid,
    required this.title,
    required this.downloadUrl,
    this.sizeBytes = 0,
    this.publishedAt,
    this.description,
  });
}

/// Regex and size filter rule for automatically enqueueing matching RSS items.
class RssAutoDownloadRule {
  final String id;
  final String name;
  final String feedUrl;
  final String includeRegex;
  final String? excludeRegex;
  final int? minSizeBytes;
  final int? maxSizeBytes;
  final String? savePath;
  final String? category;
  final bool enabled;

  const RssAutoDownloadRule({
    required this.id,
    required this.name,
    required this.feedUrl,
    required this.includeRegex,
    this.excludeRegex,
    this.minSizeBytes,
    this.maxSizeBytes,
    this.savePath,
    this.category,
    this.enabled = true,
  });

  bool matches(RssItem item) {
    if (!enabled) return false;
    if (item.downloadUrl.isEmpty) return false;

    if (includeRegex.trim().isNotEmpty) {
      try {
        final inc = RegExp(includeRegex, caseSensitive: false);
        if (!inc.hasMatch(item.title)) return false;
      } on FormatException {
        return false;
      }
    }

    if (excludeRegex != null && excludeRegex!.trim().isNotEmpty) {
      try {
        final exc = RegExp(excludeRegex!, caseSensitive: false);
        if (exc.hasMatch(item.title)) return false;
      } on FormatException {
        return false;
      }
    }

    if (minSizeBytes != null && minSizeBytes! > 0) {
      if (item.sizeBytes <= 0 || item.sizeBytes < minSizeBytes!) return false;
    }

    if (maxSizeBytes != null && maxSizeBytes! > 0) {
      if (item.sizeBytes > maxSizeBytes!) return false;
    }

    return true;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'feedUrl': feedUrl,
        'includeRegex': includeRegex,
        if (excludeRegex != null) 'excludeRegex': excludeRegex,
        if (minSizeBytes != null) 'minSizeBytes': minSizeBytes,
        if (maxSizeBytes != null) 'maxSizeBytes': maxSizeBytes,
        if (savePath != null) 'savePath': savePath,
        if (category != null) 'category': category,
        'enabled': enabled,
      };

  factory RssAutoDownloadRule.fromJson(Map<String, dynamic> json) =>
      RssAutoDownloadRule(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        feedUrl: json['feedUrl'] as String? ?? '',
        includeRegex: json['includeRegex'] as String? ?? '',
        excludeRegex: json['excludeRegex'] as String?,
        minSizeBytes: (json['minSizeBytes'] as num?)?.toInt(),
        maxSizeBytes: (json['maxSizeBytes'] as num?)?.toInt(),
        savePath: json['savePath'] as String?,
        category: json['category'] as String?,
        enabled: json['enabled'] as bool? ?? true,
      );
}

class RssMatch {
  final RssAutoDownloadRule rule;
  final RssItem item;

  const RssMatch({required this.rule, required this.item});
}

/// Pure-Dart RSS 2.0 & Atom feed parser + regex auto-downloader with
/// persistent seen-GUID deduplication.
class RssFeedService {
  static const String _rulesKey = 'xdm_rss_rules_v1';
  static const String _seenGuidsKey = 'xdm_rss_seen_guids_v1';
  static const int _maxSeenGuids = 2000;

  /// Parses an RSS 2.0 or Atom XML string into a list of [RssItem]s.
  static List<RssItem> parseFeedXml(String xml) {
    final items = <RssItem>[];
    if (xml.trim().isEmpty) return items;

    // 1. RSS 2.0 `<item>...</item>` blocks.
    final rssItemPattern = RegExp(
      r'<item\b[^>]*>([\s\S]*?)</item>',
      caseSensitive: false,
    );
    for (final match in rssItemPattern.allMatches(xml)) {
      final block = match.group(1) ?? '';
      final parsed = _parseRssItemBlock(block);
      if (parsed != null) items.add(parsed);
    }

    // 2. Atom `<entry>...</entry>` blocks if no RSS items found.
    if (items.isEmpty) {
      final atomEntryPattern = RegExp(
        r'<entry\b[^>]*>([\s\S]*?)</entry>',
        caseSensitive: false,
      );
      for (final match in atomEntryPattern.allMatches(xml)) {
        final block = match.group(1) ?? '';
        final parsed = _parseAtomEntryBlock(block);
        if (parsed != null) items.add(parsed);
      }
    }

    return items;
  }

  /// Evaluates [items] from [feedUrl] against [rules], skipping already-seen
  /// GUIDs, persisting newly matched GUIDs, and returning matched items.
  static final Lock _seenLock = Lock();

  Future<List<RssMatch>> evaluateAndRecordMatches({
    required String feedUrl,
    required List<RssItem> items,
    required List<RssAutoDownloadRule> rules,
    bool recordSeen = true,
  }) {
    return _seenLock.synchronized(() async {
      final applicableRules = rules
          .where((r) => r.enabled && r.feedUrl.trim() == feedUrl.trim())
          .toList();
      if (applicableRules.isEmpty || items.isEmpty) return const [];

      final seen = await loadSeenGuids();
      final matches = <RssMatch>[];
      final localSeen = <String>{};

      for (final item in items) {
        if (item.guid.isEmpty ||
            seen.contains(item.guid) ||
            localSeen.contains(item.guid)) {
          continue;
        }
        for (final rule in applicableRules) {
          if (rule.matches(item)) {
            matches.add(RssMatch(rule: rule, item: item));
            localSeen.add(item.guid);
            if (recordSeen) {
              seen.add(item.guid);
            }
            break;
          }
        }
      }

      if (recordSeen && matches.isNotEmpty) {
        await saveSeenGuids(seen);
      }
      return matches;
    });
  }

  Future<void> markGuidsSeen(Iterable<String> guids) {
    return _seenLock.synchronized(() async {
      final nonEmpty = guids.where((g) => g.isNotEmpty).toList();
      if (nonEmpty.isEmpty) return;
      final seen = await loadSeenGuids();
      seen.addAll(nonEmpty);
      await saveSeenGuids(seen);
    });
  }

  Future<List<RssAutoDownloadRule>> loadRules() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_rulesKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((e) => RssAutoDownloadRule.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveRules(List<RssAutoDownloadRule> rules) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _rulesKey,
      jsonEncode(rules.map((r) => r.toJson()).toList()),
    );
  }

  Future<Set<String>> loadSeenGuids() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_seenGuidsKey) ?? const <String>[];
    return list.toSet();
  }

  Future<void> saveSeenGuids(Set<String> guids) async {
    final prefs = await SharedPreferences.getInstance();
    final list = guids.toList();
    final trimmed = list.length > _maxSeenGuids
        ? list.sublist(list.length - _maxSeenGuids)
        : list;
    await prefs.setStringList(_seenGuidsKey, trimmed);
  }

  static RssItem? _parseRssItemBlock(String block) {
    final title = _extractTagText(block, 'title') ?? '';
    final guidRaw = _extractTagText(block, 'guid');
    final linkRaw = _extractTagText(block, 'link');
    final description = _extractTagText(block, 'description');
    final pubDateRaw = _extractTagText(block, 'pubDate');

    // Check `<enclosure url="..." length="..." type="..."/>`
    String? enclosureUrl;
    int sizeBytes = 0;
    final encMatch = RegExp(
      r'<enclosure\b([^>]*)/?>',
      caseSensitive: false,
    ).firstMatch(block);
    if (encMatch != null) {
      final attrs = encMatch.group(1) ?? '';
      enclosureUrl = _extractAttr(attrs, 'url');
      final lenStr = _extractAttr(attrs, 'length');
      sizeBytes = int.tryParse(lenStr ?? '') ?? 0;
    }

    // Also support `<torrent:contentLength>` / `<nyaa:size>` style byte tags.
    if (sizeBytes <= 0) {
      final contentLen = _extractTagText(block, 'torrent:contentLength') ??
          _extractTagText(block, 'contentLength');
      sizeBytes = int.tryParse(contentLen ?? '') ?? 0;
    }

    // Prefer magnet URI in link/enclosure/description, otherwise enclosure or link.
    String downloadUrl = '';
    if (enclosureUrl != null && enclosureUrl.isNotEmpty) {
      downloadUrl = enclosureUrl;
    } else if (linkRaw != null && linkRaw.isNotEmpty) {
      downloadUrl = linkRaw;
    }
    if (!downloadUrl.toLowerCase().startsWith('magnet:?')) {
      final magnetInDesc = _extractMagnet(description ?? '');
      if (magnetInDesc != null) {
        downloadUrl = magnetInDesc;
      }
    }

    final guid = (guidRaw != null && guidRaw.isNotEmpty)
        ? guidRaw
        : (downloadUrl.isNotEmpty ? downloadUrl : title);
    if (guid.isEmpty || downloadUrl.isEmpty) return null;

    return RssItem(
      guid: guid,
      title: title,
      downloadUrl: downloadUrl,
      sizeBytes: sizeBytes,
      publishedAt: _tryParseDate(pubDateRaw),
      description: description,
    );
  }

  static RssItem? _parseAtomEntryBlock(String block) {
    final title = _extractTagText(block, 'title') ?? '';
    final idRaw = _extractTagText(block, 'id');
    final updatedRaw =
        _extractTagText(block, 'updated') ?? _extractTagText(block, 'published');
    final summary = _extractTagText(block, 'summary') ??
        _extractTagText(block, 'content');

    String downloadUrl = '';
    int sizeBytes = 0;
    final linkPattern = RegExp(r'<link\b([^>]*)/?>', caseSensitive: false);
    for (final m in linkPattern.allMatches(block)) {
      final attrs = m.group(1) ?? '';
      final href = _extractAttr(attrs, 'href');
      if (href == null || href.isEmpty) continue;
      final rel = (_extractAttr(attrs, 'rel') ?? '').toLowerCase();
      final len = int.tryParse(_extractAttr(attrs, 'length') ?? '') ?? 0;
      if (rel == 'enclosure' || downloadUrl.isEmpty) {
        downloadUrl = href;
        if (len > 0) sizeBytes = len;
        if (rel == 'enclosure') break;
      }
    }

    final guid = (idRaw != null && idRaw.isNotEmpty) ? idRaw : downloadUrl;
    if (guid.isEmpty || downloadUrl.isEmpty) return null;

    return RssItem(
      guid: guid,
      title: title,
      downloadUrl: downloadUrl,
      sizeBytes: sizeBytes,
      publishedAt: _tryParseDate(updatedRaw),
      description: summary,
    );
  }

  static String? _extractTagText(String block, String tag) {
    final escaped = RegExp.escape(tag);
    final match = RegExp(
      '<$escaped\\b[^>]*>([\\s\\S]*?)</$escaped>',
      caseSensitive: false,
    ).firstMatch(block);
    if (match == null) return null;
    var raw = match.group(1)!.trim();
    final cdata = RegExp(r'^<!\[CDATA\[([\s\S]*?)\]\]>$').firstMatch(raw);
    if (cdata != null) {
      raw = cdata.group(1)!.trim();
    }
    return _decodeXmlEntities(raw);
  }

  static String? _extractAttr(String attrs, String name) {
    final escaped = RegExp.escape(name);
    final match = RegExp(
      '$escaped\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')',
      caseSensitive: false,
    ).firstMatch(attrs);
    if (match == null) return null;
    final val = match.group(1) ?? match.group(2) ?? '';
    return _decodeXmlEntities(val.trim());
  }

  static String? _extractMagnet(String text) {
    final match = RegExp(r'magnet:\?[^\s"<>\x27]+', caseSensitive: false)
        .firstMatch(text);
    return match != null ? _decodeXmlEntities(match.group(0)!) : null;
  }

  static String _decodeXmlEntities(String input) {
    return input
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'");
  }

  static DateTime? _tryParseDate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final trimmed = raw.trim();
    final iso = DateTime.tryParse(trimmed);
    if (iso != null) return iso;
    try {
      return HttpDate.parse(trimmed);
    } on FormatException {
      return null;
    }
  }
}
