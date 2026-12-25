import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../domain/torrent_models.dart';

class TrackerManager extends ChangeNotifier {
  static const List<String> defaultTrackers = [
    'udp://tracker.opentrackr.org:1337/announce',
    'udp://open.stealth.si:80/announce',
    'udp://tracker.torrent.eu.org:451/announce',
    'udp://tracker.birkenwald.de:6969/announce',
    'udp://tracker.moeking.me:6969/announce',
    'udp://explodie.org:6969/announce',
    'udp://tracker1.bt.moack.co.kr:80/announce',
    'udp://tracker.dler.org:6969/announce',
    'udp://open.demonii.com:1337/announce',
    'udp://tracker.openbittorrent.com:80/announce',
    // Reliable HTTP/HTTPS trackers for restrictive cellular/carrier NATs
    // where UDP trackers are blocked or rate-limited.
    'https://tracker.tamersunion.org:443/announce',
    'https://tracker.gbitt.info:443/announce',
    'https://tr.burnabyhighstar.com:443/announce',
    'http://tracker.opentrackr.org:1337/announce',
    'http://tracker.openbittorrent.com:80/announce',
  ];

  static const String publicTrackerFeedUrl =
      'https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_best.txt';
  static const String _prefsDynamicTrackersKey = 'xdm_dynamic_public_trackers';
  static const String _prefsDynamicTrackersUpdatedMsKey =
      'xdm_dynamic_public_trackers_updated_ms';
  static const int _maxDynamicTrackers = 40;

  static final List<String> _dynamicTrackers = <String>[];
  static DateTime? _lastDynamicRefresh;

  /// Combined, deduplicated list of built-in [defaultTrackers] plus any
  /// cached/refreshed public trackers.
  static List<String> get effectiveDefaultTrackers {
    if (_dynamicTrackers.isEmpty) return defaultTrackers;
    final seen = <String>{};
    final merged = <String>[];
    for (final url in defaultTrackers) {
      if (seen.add(url)) merged.add(url);
    }
    for (final url in _dynamicTrackers) {
      if (seen.add(url)) merged.add(url);
    }
    return List.unmodifiable(merged);
  }

  @visibleForTesting
  static void resetDynamicTrackersForTesting() {
    _dynamicTrackers.clear();
    _lastDynamicRefresh = null;
  }

  /// Parses a newline-separated tracker feed, keeping only valid UDP/HTTP/HTTPS
  /// tracker announce URLs.
  static List<String> parseTrackerFeed(String rawText) {
    final seen = <String>{};
    final result = <String>[];
    for (final rawLine in rawText.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      if (!line.startsWith('udp://') &&
          !line.startsWith('http://') &&
          !line.startsWith('https://')) {
        continue;
      }
      final uri = Uri.tryParse(line);
      if (uri == null || uri.host.isEmpty) continue;
      if (seen.add(line)) {
        result.add(line);
        if (result.length >= _maxDynamicTrackers) break;
      }
    }
    return result;
  }

  /// Loads cached dynamic trackers from [SharedPreferences] and refreshes from
  /// [feedUrl] if stale (older than [maxAge]) or [force] is true.
  static Future<int> refreshPublicTrackers({
    Future<String> Function(Uri uri)? fetcher,
    String feedUrl = publicTrackerFeedUrl,
    Duration maxAge = const Duration(days: 7),
    bool force = false,
    DateTime? now,
  }) async {
    final currentTime = now ?? DateTime.now();
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
      if (_dynamicTrackers.isEmpty) {
        final cached = prefs.getStringList(_prefsDynamicTrackersKey);
        final updatedMs = prefs.getInt(_prefsDynamicTrackersUpdatedMsKey);
        if (cached != null && cached.isNotEmpty) {
          _dynamicTrackers
            ..clear()
            ..addAll(cached.take(_maxDynamicTrackers));
        }
        if (updatedMs != null && updatedMs > 0) {
          _lastDynamicRefresh =
              DateTime.fromMillisecondsSinceEpoch(updatedMs);
        }
      }
    } catch (_) {}

    if (!force &&
        _lastDynamicRefresh != null &&
        currentTime.difference(_lastDynamicRefresh!) < maxAge &&
        _dynamicTrackers.isNotEmpty) {
      return _dynamicTrackers.length;
    }

    try {
      final uri = Uri.parse(feedUrl);
      final body = fetcher != null
          ? await fetcher(uri)
          : await _defaultFetchText(uri);
      final parsed = parseTrackerFeed(body);
      if (parsed.isNotEmpty) {
        _dynamicTrackers
          ..clear()
          ..addAll(parsed);
        _lastDynamicRefresh = currentTime;
        try {
          await prefs?.setStringList(_prefsDynamicTrackersKey, parsed);
          await prefs?.setInt(
            _prefsDynamicTrackersUpdatedMsKey,
            currentTime.millisecondsSinceEpoch,
          );
        } catch (_) {}
        return parsed.length;
      }
    } catch (_) {}

    return _dynamicTrackers.length;
  }

  static Future<String> _defaultFetchText(Uri uri) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(uri);
      final res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException('HTTP ${res.statusCode}', uri: uri);
      }
      final chunks = await res.fold<List<int>>(
        <int>[],
        (prev, element) => prev..addAll(element),
      );
      return String.fromCharCodes(chunks);
    } finally {
      client.close(force: true);
    }
  }

  final Map<int, List<TorrentTrackerInfo>> _trackersByTorrent = {};
  final Map<String, DateTime> _lastAnnounceTime = {};
  static const Duration minAnnounceInterval = Duration(seconds: 15);

  bool canAnnounce(String trackerUrl) {
    final last = _lastAnnounceTime[trackerUrl];
    if (last == null) return true;
    return DateTime.now().difference(last) >= minAnnounceInterval;
  }

  void recordAnnounce(String trackerUrl) {
    _lastAnnounceTime[trackerUrl] = DateTime.now();
    _cleanupStaleAnnounceTimes();
  }

  void _cleanupStaleAnnounceTimes() {
    final now = DateTime.now();
    if (_lastAnnounceTime.length > 500) {
      _lastAnnounceTime
          .removeWhere((_, time) => now.difference(time).inMinutes > 30);
      while (_lastAnnounceTime.length > 300) {
        _lastAnnounceTime.remove(_lastAnnounceTime.keys.first);
      }
    }
  }

  void removeTorrent(int torrentId) {
    _trackersByTorrent.remove(torrentId);
    _cleanupStaleAnnounceTimes();
    notifyListeners();
  }

  List<TorrentTrackerInfo> getTrackers(int torrentId) {
    return List.unmodifiable(_trackersByTorrent[torrentId] ?? []);
  }

  double trackerHealthScore(TorrentTrackerInfo tracker) {
    if (tracker.status == TrackerStatus.working) return 1.0;
    if (tracker.status == TrackerStatus.updating) return 0.5;
    return 0.0;
  }

  void autoAddDefaultsIfSparse(int torrentId) {
    final list = _trackersByTorrent.putIfAbsent(torrentId, () => []);
    if (list.length < 3) {
      for (final url in effectiveDefaultTrackers) {
        if (!list.any((t) => t.url == url)) {
          list.add(TorrentTrackerInfo(
            url: url,
            status: TrackerStatus.updating,
            message: 'Auto-added default tracker',
          ));
        }
      }
      notifyListeners();
    }
  }

  void autoReannounceFailing(int torrentId) {
    final list = _trackersByTorrent[torrentId];
    if (list != null) {
      bool modified = false;
      final now = DateTime.now();
      for (var i = 0; i < list.length; i++) {
        if (list[i].status == TrackerStatus.notWorking &&
            canAnnounce(list[i].url)) {
          _lastAnnounceTime[list[i].url] = now;
          list[i] = list[i].copyWith(
            status: TrackerStatus.updating,
            message: 'Auto-reannouncing failing tracker...',
          );
          modified = true;
        }
      }
      if (modified) notifyListeners();
    }
  }

  void setTrackers(int torrentId, List<TorrentTrackerInfo> trackers) {
    _trackersByTorrent[torrentId] = List.from(trackers);
    if ((_trackersByTorrent[torrentId]?.length ?? 0) < 3) {
      autoAddDefaultsIfSparse(torrentId);
    } else {
      notifyListeners();
    }
  }

  bool addTracker(int torrentId, String trackerUrl) {
    final trimmed = trackerUrl.trim();
    if (trimmed.isEmpty) return false;
    if (!trimmed.startsWith('http://') &&
        !trimmed.startsWith('https://') &&
        !trimmed.startsWith('udp://')) {
      return false;
    }

    final list = _trackersByTorrent.putIfAbsent(torrentId, () => []);
    if (list.any((t) => t.url == trimmed)) return false;

    list.add(TorrentTrackerInfo(
      url: trimmed,
      status: TrackerStatus.updating,
      message: 'Announcing...',
    ));
    _lastAnnounceTime[trimmed] = DateTime.now();
    notifyListeners();
    return true;
  }

  void removeTracker(int torrentId, String trackerUrl) {
    final list = _trackersByTorrent[torrentId];
    if (list != null) {
      list.removeWhere((t) => t.url == trackerUrl);
      notifyListeners();
    }
  }

  bool reannounce(int torrentId, {bool force = false}) {
    final list = _trackersByTorrent[torrentId];
    if (list != null) {
      bool anyUpdated = false;
      final now = DateTime.now();
      for (var i = 0; i < list.length; i++) {
        final url = list[i].url;
        if (force || canAnnounce(url)) {
          _lastAnnounceTime[url] = now;
          list[i] = list[i].copyWith(
            status: TrackerStatus.updating,
            message: 'Manual announce queued...',
          );
          anyUpdated = true;
        }
      }
      if (anyUpdated) {
        notifyListeners();
        return true;
      }
    }
    return false;
  }
}
