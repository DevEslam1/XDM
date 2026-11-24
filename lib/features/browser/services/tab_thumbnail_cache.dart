import 'dart:collection';
import 'dart:typed_data';

/// Memory-capped LRU cache for browser tab viewport thumbnails.
///
/// Enforces a hard cap of [maxEntries] (default 8) and strictly refuses to
/// store or return thumbnails for incognito tabs.
class TabThumbnailCache {
  static const int defaultMaxEntries = 8;

  final int maxEntries;
  final LinkedHashMap<String, Uint8List> _entries =
      LinkedHashMap<String, Uint8List>();

  TabThumbnailCache({this.maxEntries = defaultMaxEntries})
      : assert(maxEntries > 0, 'maxEntries must be positive');

  int get length => _entries.length;

  bool get isEmpty => _entries.isEmpty;

  List<String> get keys => List<String>.unmodifiable(_entries.keys);

  bool containsKey(String tabId) => _entries.containsKey(tabId);

  /// Stores [bytes] for [tabId], updating its recency and evicting the oldest
  /// entry if the cache exceeds [maxEntries].
  ///
  /// Returns `false` without storing when [isIncognito] is `true` or [bytes]
  /// is empty. Any pre-existing entry for an incognito [tabId] is removed.
  bool put(
    String tabId,
    Uint8List bytes, {
    required bool isIncognito,
  }) {
    if (isIncognito) {
      _entries.remove(tabId);
      return false;
    }
    if (bytes.isEmpty) return false;

    _entries.remove(tabId);
    _entries[tabId] = Uint8List.fromList(bytes);

    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    return true;
  }

  /// Reads the cached thumbnail for [tabId] and promotes it to most-recently
  /// used. Returns `null` for incognito tabs or cache misses.
  Uint8List? get(String tabId, {bool isIncognito = false}) {
    if (isIncognito) return null;
    final existing = _entries.remove(tabId);
    if (existing == null) return null;
    _entries[tabId] = existing;
    return existing;
  }

  /// Non-mutating read safe for use inside `build()` methods.
  Uint8List? peek(String tabId, {bool isIncognito = false}) {
    if (isIncognito) return null;
    return _entries[tabId];
  }

  void remove(String tabId) {
    _entries.remove(tabId);
  }

  void clear() {
    _entries.clear();
  }
}
