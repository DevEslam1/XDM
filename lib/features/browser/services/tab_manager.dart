import 'dart:async';
import 'dart:convert';

import 'package:dmx/core/services/logging_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/services/database/app_database.dart';
import '../../../core/services/database_service.dart';
import '../../settings/provider/settings_provider.dart';
import '../models/browser_tab.dart';

/// Signature matching the screen's `_createNewTab` factory.
typedef CreateTabCallback = BrowserTab Function({
  String initialUrl,
  bool isIncognito,
  String? id,
  bool autoLoad,
  TabOrigin origin,
});

class _TabSaveSnapshot {
  final Map<String, dynamic> prefsData;
  final List<SavedBrowserTab> dbTabs;

  const _TabSaveSnapshot({
    required this.prefsData,
    required this.dbTabs,
  });
}

/// Refactored ChangeNotifier owning open tabs, active index, background tab loading,
/// atomic state mutations, and tab persistence.
class TabManager extends ChangeNotifier {
  static final _log = Logger('TabManager');

  TabManager({
    required this.isActive,
    required this.createTab,
    required this.resolveDatabase,
    required this.fallbackTitle,
    required this.cleanupTabState,
    required this.syncUrlController,
    required this.updateNavState,
    required this.settingsProvider,
  });

  /// Injected SettingsProvider reference.
  final SettingsProvider settingsProvider;

  /// Whether the host screen is still mounted.
  final bool Function() isActive;

  /// Builds a fully wired tab (kept on the screen — see [CreateTabCallback]).
  final CreateTabCallback createTab;

  /// Lazily resolves the database service.
  final DatabaseService Function() resolveDatabase;

  /// Localized title for restored blank tabs.
  final String Function() fallbackTitle;

  /// Clears per-tab detection state.
  final void Function(String tabId) cleanupTabState;

  /// Syncs the address bar with the active tab after a switch or restore.
  final VoidCallback syncUrlController;

  /// Refreshes back/forward navigation state.
  final VoidCallback updateNavState;

  final List<BrowserTab> _tabs = [];
  int _currentIndex = 0;
  final List<String> _tabIdHistory = [];
  bool _isDisposed = false;

  bool get isDisposed => _isDisposed;

  /// Maximum allowed background ad/popup tabs before auto-eviction.
  final int _maxUnvisitedAdTabs = 3;

  /// In-flight page load timers registered by the screen.
  final List<Timer> pendingTimers = [];
  final Set<String> _disposedTabIds = {};

  /// Validates that a persisted URL is safe to restore (`about:blank`, empty,
  /// or valid `http`/`https` with a non-empty host).
  static bool isSafeRestoredUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty || trimmed == 'about:blank') return true;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    final scheme = uri.scheme.toLowerCase();
    return scheme == 'http' || scheme == 'https';
  }

  void _safeNotifyListeners() {
    if (_isDisposed) return;
    notifyListeners();
  }

  void _recordDisposedTabId(String id) {
    _disposedTabIds.add(id);
    if (_disposedTabIds.length > 300) {
      _disposedTabIds.remove(_disposedTabIds.first);
    }
  }

  void _pushTabHistory(BrowserTab? tab) {
    if (tab == null || tab.isIncognito) return;
    if (_tabIdHistory.isEmpty || _tabIdHistory.last != tab.id) {
      _tabIdHistory.add(tab.id);
      if (_tabIdHistory.length > 50) {
        _tabIdHistory.removeAt(0);
      }
    }
  }

  void _disposeTabControllers(BrowserTab tab) {
    try {
      tab.controller?.dispose();
    } catch (e, st) {
      LoggingService.logger('TabManager').warning('Operation failed', e, st);
    }
    final ptr = tab.pullToRefreshController;
    tab.controller = null;
    tab.pullToRefreshController = null;
    if (ptr != null) {
      // Defer PullToRefreshController disposal until after the current frame so
      // any mounted InAppWebView unmounts and disposes it first without
      // triggering "AndroidPullToRefreshController was used after being disposed".
      try {
        final binding = WidgetsBinding.instance;
        binding.addPostFrameCallback((_) {
          try {
            ptr.dispose();
          } catch (_) {}
        });
        binding.ensureVisualUpdate();
      } catch (_) {
        try {
          ptr.dispose();
        } catch (e, st) {
          LoggingService.logger('TabManager')
              .warning('PullToRefresh dispose failed', e, st);
        }
      }
    }
  }

  void _schedulePostFrameTabDispose(BrowserTab tab) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposedTabIds.contains(tab.id)) {
        _recordDisposedTabId(tab.id);
        try {
          tab.dispose();
        } catch (e, st) {
          LoggingService.logger('TabManager')
              .warning('Post-frame tab dispose failed', e, st);
        }
      }
    });
  }

  List<BrowserTab> get tabs => List.unmodifiable(_tabs);
  int get currentIndex => _currentIndex;
  set currentIndex(int value) {
    if (_isDisposed) return;
    if (value >= 0 && value < _tabs.length) {
      _currentIndex = value;
      _tabs[value].lastVisitedAt = DateTime.now().millisecondsSinceEpoch;
      _safeNotifyListeners();
    }
  }

  BrowserTab? get activeTab =>
      (_currentIndex >= 0 && _currentIndex < _tabs.length)
          ? _tabs[_currentIndex]
          : null;

  /// Switches active tab smoothly by index.
  void switchToTab(int index) {
    if (_isDisposed ||
        index < 0 ||
        index >= _tabs.length ||
        index == _currentIndex) {
      return;
    }
    final oldTab = activeTab;
    // FIX P0-10: Don't leak incognito tab order via _tabIdHistory.
    _pushTabHistory(oldTab);
    _currentIndex = index;
    _tabs[index].lastVisitedAt = DateTime.now().millisecondsSinceEpoch;
    evictInactiveTabs();
    _safeNotifyListeners();
    syncUrlController();
    updateNavState();
  }

  /// Evicts inactive tab controllers to keep memory footprint bounded.
  /// Never evicts active, home, audio-playing, or actively downloading tabs.
  void evictInactiveTabs({int keepRecentCount = 3}) {
    if (_isDisposed) return;
    final activeId = activeTab?.id;
    final recentIds = <String>{};
    if (activeId != null) recentIds.add(activeId);
    for (final id in _tabIdHistory.reversed) {
      if (recentIds.length >= keepRecentCount) break;
      recentIds.add(id);
    }

    for (final tab in _tabs) {
      if (recentIds.contains(tab.id) ||
          tab.isHome ||
          tab.isPlayingAudio ||
          tab.isDownloading ||
          tab.isPinned) {
        continue;
      }
      if (!tab.isSuspended ||
          tab.controller != null ||
          tab.pullToRefreshController != null) {
        _disposeTabControllers(tab);
        tab.isLoading = false;
        tab.isTimedOut = false;
        tab.isSuspended = true;
        _log.info('Evicted background WebView controller for tab ${tab.id}');
      }
    }
  }

  /// Switches active tab relative to current index (e.g. +1, -1).
  void switchToTabRelative(int offset) {
    if (_isDisposed || _tabs.length <= 1) return;
    final newIndex =
        ((_currentIndex + offset) % _tabs.length + _tabs.length) % _tabs.length;
    switchToTab(newIndex);
  }

  /// Opens a new tab with optional background loading logic.
  static const int defaultMaxTabs = 12;
  static const int maxTabs = 12;

  int get effectiveMaxTabs => settingsProvider.maxTabs.clamp(1, 100);

  /// Closes all inactive non-downloading tabs to release memory under system memory pressure.
  void onMemoryPressure() {
    if (_isDisposed) return;
    _log.warning(
        '[TabManager] Handling memory pressure: closing inactive tabs');
    final activeId = activeTab?.id;
    final inactiveIds = _tabs
        .where((t) => t.id != activeId && !t.isDownloading && !t.isPinned)
        .map((t) => t.id)
        .toList();
    for (final id in inactiveIds) {
      closeTab(id);
    }
  }

  /// Atomically evicts the oldest LRU inactive tab without firing intermediate
  /// notifications before the replacement tab is inserted.
  /// Prefers evicting tabs that are not playing audio or downloading.
  void _evictLruTabIfNeeded() {
    final cap = effectiveMaxTabs;
    if (_tabs.length < cap) return;
    final prevActiveId = activeTab?.id;
    final inactive = _tabs.where((t) => t.id != prevActiveId && !t.isPinned).toList();
    if (inactive.isEmpty) return;

    final idleCandidates =
        inactive.where((t) => !t.isPlayingAudio && !t.isDownloading).toList();
    final pool = idleCandidates.isNotEmpty ? idleCandidates : inactive;
    pool.sort((a, b) => a.lastVisitedAt.compareTo(b.lastVisitedAt));
    final oldest = pool.first;

    _log.info(
        '[TabManager] Evicting LRU tab ${oldest.id} (${oldest.title.isNotEmpty ? oldest.title : oldest.url}) due to max tab cap ($cap)');

    final targetIndex = _tabs.indexWhere((t) => t.id == oldest.id);
    if (targetIndex == -1) return;

    _disposeTabControllers(oldest);
    cleanupTabState(oldest.id);
    _tabs.removeAt(targetIndex);
    _tabIdHistory.removeWhere((id) => id == oldest.id);

    if (_tabs.isEmpty) {
      _currentIndex = 0;
    } else if (prevActiveId != null) {
      final restoredIdx = _tabs.indexWhere((t) => t.id == prevActiveId);
      _currentIndex = restoredIdx != -1
          ? restoredIdx
          : _currentIndex.clamp(0, _tabs.length - 1);
    } else {
      _currentIndex = _currentIndex.clamp(0, _tabs.length - 1);
    }

    _schedulePostFrameTabDispose(oldest);
  }

  void openInNewTab(
    String url, {
    bool switchToTab = false,
    TabOrigin origin = TabOrigin.userDirect,
    bool isIncognito = false,
  }) {
    if (_isDisposed || !isActive() || url.isEmpty) return;

    // 1. Evict stale background ad/popup tabs atomically before adding
    _evictStaleAdTabsInternal();

    // 2. Evict LRU inactive tab if tab cap is reached
    _evictLruTabIfNeeded();

    // 3. Construct the new tab
    final oldActive = activeTab;
    final newTab = createTab(
      initialUrl: url,
      isIncognito: isIncognito,
      origin: origin,
    );
    _tabs.add(newTab);

    // 4. Update current index if switching or keep focus on active tab
    if (switchToTab) {
      if (oldActive != null && oldActive.id != newTab.id) {
        _pushTabHistory(oldActive);
      }
      newTab.lastVisitedAt = DateTime.now().millisecondsSinceEpoch;
      _currentIndex = _tabs.length - 1;
      syncUrlController();
      updateNavState();
    } else if (oldActive != null) {
      final idx = _tabs.indexWhere((t) => t.id == oldActive.id);
      if (idx != -1) _currentIndex = idx;
    }

    _safeNotifyListeners();
    saveTabs();
  }

  /// Directly adds a tab instance created outside TabManager.
  void addTab(BrowserTab tab, {bool switchToTab = true}) {
    if (_isDisposed) return;
    _evictLruTabIfNeeded();
    final oldActive = activeTab;
    _tabs.add(tab);
    if (switchToTab) {
      if (oldActive != null && oldActive.id != tab.id) {
        _pushTabHistory(oldActive);
      }
      tab.lastVisitedAt = DateTime.now().millisecondsSinceEpoch;
      _currentIndex = _tabs.length - 1;
      syncUrlController();
      updateNavState();
    } else if (oldActive != null) {
      final idx = _tabs.indexWhere((t) => t.id == oldActive.id);
      if (idx != -1) _currentIndex = idx;
    }
    _safeNotifyListeners();
    saveTabs();
  }

  /// Toggles the pinned state of [tabId]. Pinned tabs are kept at the start of
  /// the tab strip and protected from accidental close and LRU eviction.
  bool togglePinTab(String tabId) {
    if (_isDisposed) return false;
    final idx = _tabs.indexWhere((t) => t.id == tabId);
    if (idx == -1) return false;
    final activeId = activeTab?.id;
    final tab = _tabs[idx];
    tab.isPinned = !tab.isPinned;

    // Reorder so pinned tabs stay grouped at the start of the list.
    _tabs.removeAt(idx);
    if (tab.isPinned) {
      int insertAt = 0;
      while (insertAt < _tabs.length && _tabs[insertAt].isPinned) {
        insertAt++;
      }
      _tabs.insert(insertAt, tab);
    } else {
      int firstUnpinned = 0;
      while (firstUnpinned < _tabs.length && _tabs[firstUnpinned].isPinned) {
        firstUnpinned++;
      }
      _tabs.insert(firstUnpinned, tab);
    }

    if (activeId != null) {
      final restoredIdx = _tabs.indexWhere((t) => t.id == activeId);
      if (restoredIdx != -1) _currentIndex = restoredIdx;
    }
    _safeNotifyListeners();
    saveTabs();
    return tab.isPinned;
  }

  /// Restores a recently closed tab (e.g. from the 3-second Undo snackbar),
  /// inserting it near [insertAtIndex] and switching to it.
  BrowserTab? restoreClosedTab({
    required String url,
    String title = '',
    bool isIncognito = false,
    bool isPinned = false,
    int? insertAtIndex,
  }) {
    if (_isDisposed || !isActive()) return null;
    if (!isSafeRestoredUrl(url)) return null;
    final oldActive = activeTab;
    final restored = createTab(
      initialUrl: url,
      isIncognito: isIncognito,
      origin: TabOrigin.userDirect,
    );
    if (title.isNotEmpty) restored.title = title;
    restored.isPinned = isPinned;
    restored.lastVisitedAt = DateTime.now().millisecondsSinceEpoch;

    final clampedIdx = (insertAtIndex ?? _tabs.length).clamp(0, _tabs.length);
    _tabs.insert(clampedIdx, restored);
    if (oldActive != null && oldActive.id != restored.id) {
      _pushTabHistory(oldActive);
    }
    _currentIndex = clampedIdx;
    _safeNotifyListeners();
    syncUrlController();
    updateNavState();
    saveTabs();
    return restored;
  }

  /// Closes a tab by ID with atomic state update and smooth LRU/adjacent fallback.
  /// Pinned tabs are protected unless [force] is true.
  void closeTab(String tabId, {bool force = false}) {
    if (_isDisposed) return;
    final targetIndex = _tabs.indexWhere((t) => t.id == tabId);
    if (targetIndex == -1) return;

    final prevActiveId = activeTab?.id;
    final isClosingActive = targetIndex == _currentIndex;
    final closingTab = _tabs[targetIndex];
    if (closingTab.isPinned && !force) return;

    // Dispose WebView controllers BEFORE removing from list (PERF-6)
    _disposeTabControllers(closingTab);
    cleanupTabState(closingTab.id);

    // Atomic removal and index recalculation
    _tabs.removeAt(targetIndex);
    _tabIdHistory.removeWhere((id) => id == tabId);

    if (_tabs.isEmpty) {
      final fallback = createTab();
      fallback.lastVisitedAt = DateTime.now().millisecondsSinceEpoch;
      _tabs.add(fallback);
      _currentIndex = 0;
    } else if (isClosingActive) {
      int nextIndex = -1;
      while (_tabIdHistory.isNotEmpty) {
        final lastId = _tabIdHistory.removeLast();
        final idx = _tabs.indexWhere((t) => t.id == lastId);
        if (idx != -1) {
          nextIndex = idx;
          break;
        }
      }
      if (nextIndex == -1) {
        nextIndex = targetIndex.clamp(0, _tabs.length - 1);
      }
      _currentIndex = nextIndex;
      _tabs[_currentIndex].lastVisitedAt =
          DateTime.now().millisecondsSinceEpoch;
    } else if (prevActiveId != null) {
      final restoredIdx = _tabs.indexWhere((t) => t.id == prevActiveId);
      if (restoredIdx != -1) {
        _currentIndex = restoredIdx;
      } else if (targetIndex < _currentIndex) {
        _currentIndex = (_currentIndex - 1).clamp(0, _tabs.length - 1);
      } else {
        _currentIndex = _currentIndex.clamp(0, _tabs.length - 1);
      }
    }

    _safeNotifyListeners();
    syncUrlController();
    updateNavState();
    saveTabs();

    _schedulePostFrameTabDispose(closingTab);
  }

  /// Clears all open tabs and resets state.
  void clearAllTabs() {
    for (final timer in List<Timer>.from(pendingTimers)) {
      try {
        timer.cancel();
      } catch (_) {}
    }
    pendingTimers.clear();

    for (final tab in List<BrowserTab>.from(_tabs)) {
      _disposeTabControllers(tab);
      cleanupTabState(tab.id);
      if (!_disposedTabIds.contains(tab.id)) {
        _recordDisposedTabId(tab.id);
        try {
          tab.dispose();
        } catch (e, st) {
          LoggingService.logger('TabManager')
              .warning('Operation failed', e, st);
        }
      }
    }
    _tabs.clear();
    _currentIndex = 0;
    _tabIdHistory.clear();
    _safeNotifyListeners();
  }

  /// Safely evicts stale unvisited ad/popup tabs without interrupting the active tab.
  void evictStaleAdTabs() {
    if (_isDisposed) return;
    if (_evictStaleAdTabsInternal()) {
      _safeNotifyListeners();
      saveTabs();
    }
  }

  bool _evictStaleAdTabsInternal() {
    final prevActiveId = activeTab?.id;
    final candidates = _tabs
        .where((t) =>
            (t.origin == TabOrigin.adOrPopup ||
                t.origin == TabOrigin.redirect) &&
            t.id != prevActiveId &&
            !t.isPlayingAudio &&
            !t.isDownloading &&
            !t.isPinned)
        .toList()
      ..sort((a, b) => a.lastVisitedAt.compareTo(b.lastVisitedAt));

    bool mutated = false;
    while (candidates.length >= _maxUnvisitedAdTabs) {
      final oldest = candidates.removeAt(0);
      _log.info('[TabManager] Evicting stale background ad tab: ${oldest.url}');
      final evictedIndex = _tabs.indexOf(oldest);
      if (evictedIndex == -1) continue;
      _disposeTabControllers(oldest);
      cleanupTabState(oldest.id);
      _tabs.removeAt(evictedIndex);
      _tabIdHistory.removeWhere((id) => id == oldest.id);
      mutated = true;

      if (_tabs.isEmpty) {
        _currentIndex = 0;
      } else if (prevActiveId != null) {
        final activeIdx = _tabs.indexWhere((t) => t.id == prevActiveId);
        if (activeIdx != -1) {
          _currentIndex = activeIdx;
        } else if (evictedIndex < _currentIndex) {
          _currentIndex = (_currentIndex - 1).clamp(0, _tabs.length - 1);
        } else if (_currentIndex >= _tabs.length) {
          _currentIndex = _tabs.length - 1;
        }
      }
      _schedulePostFrameTabDispose(oldest);
    }
    return mutated;
  }

  void delayed(Duration duration, VoidCallback callback) {
    if (_isDisposed) return;
    late Timer timer;
    timer = Timer(duration, () {
      pendingTimers.remove(timer);
      if (_isDisposed) return;
      callback();
    });
    pendingTimers.add(timer);
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    final hadPendingSave = _saveTabsDebounce?.isActive ?? false;
    _saveTabsDebounce?.cancel();
    _saveTabsDebounce = null;
    if (hadPendingSave && _tabs.isNotEmpty) {
      // Flush pending debounced snapshot before tearing down tabs.
      unawaited(_enqueueSnapshotWrite(_captureSnapshot()));
    }
    _isDisposed = true;
    for (final timer in List<Timer>.from(pendingTimers)) {
      try {
        timer.cancel();
      } catch (_) {}
    }
    pendingTimers.clear();
    for (final tab in _tabs) {
      if (!_disposedTabIds.contains(tab.id)) {
        _recordDisposedTabId(tab.id);
        try {
          tab.dispose();
        } catch (_) {}
      }
    }
    super.dispose();
  }

  Timer? _saveTabsDebounce;
  _TabSaveSnapshot? _pendingSnapshot;
  Future<void>? _activeSaveFuture;

  /// Debounced save: batches frequent tab state changes (e.g. scrolling, switching).
  Future<void> saveTabs() async {
    if (_isDisposed) return;
    _saveTabsDebounce?.cancel();
    _saveTabsDebounce = Timer(const Duration(milliseconds: 300), () {
      if (_isDisposed) return;
      unawaited(saveTabsImmediately());
    });
  }

  /// Captures an immutable snapshot of non-incognito tabs synchronously so that
  /// subsequent synchronous `clearAllTabs()` / `dispose()` calls during shutdown
  /// never race with async persistence.
  _TabSaveSnapshot _captureSnapshot() {
    final normalTabs = _tabs.where((t) => !t.isIncognito).toList();
    final tabsData = normalTabs
        .map(
          (tab) => {
            'id': tab.id,
            'url': tab.url,
            'title': tab.title,
            'isIncognito': false,
            'isPinned': tab.isPinned,
          },
        )
        .toList();

    final active = activeTab;
    final String? activeTabId;
    if (active != null && !active.isIncognito) {
      activeTabId = active.id;
    } else if (normalTabs.isNotEmpty) {
      activeTabId = normalTabs.last.id;
    } else {
      activeTabId = null;
    }

    final prefsData = <String, dynamic>{
      'tabs': tabsData,
      'activeTabId': activeTabId,
      'savedAt': DateTime.now().toIso8601String(),
    };

    final dbTabs = <SavedBrowserTab>[];
    for (var i = 0; i < normalTabs.length; i++) {
      final tab = normalTabs[i];
      dbTabs.add(
        SavedBrowserTab(
          id: tab.id,
          url: tab.url,
          title: tab.title,
          isActive: tab.id == activeTabId,
          position: i,
          createdAt: tab.createdAtMs,
          lastVisitedAt: tab.lastVisitedAt,
          faviconUrl: tab.faviconUrl,
          isPinned: tab.isPinned,
        ),
      );
    }

    return _TabSaveSnapshot(prefsData: prefsData, dbTabs: dbTabs);
  }

  /// Saves tabs to database and SharedPreferences immediately without debounce.
  Future<void> saveTabsImmediately() async {
    _saveTabsDebounce?.cancel();
    _saveTabsDebounce = null;
    final snapshot = _captureSnapshot();
    await _enqueueSnapshotWrite(snapshot);
  }

  Future<void> _enqueueSnapshotWrite(_TabSaveSnapshot snapshot) {
    _pendingSnapshot = snapshot;
    if (_activeSaveFuture != null) {
      return _activeSaveFuture!;
    }
    final future = _drainSnapshotWrites();
    _activeSaveFuture = future;
    return future;
  }

  Future<void> _drainSnapshotWrites() async {
    try {
      while (_pendingSnapshot != null) {
        final current = _pendingSnapshot!;
        _pendingSnapshot = null;
        await _writeSnapshot(current);
      }
    } finally {
      _activeSaveFuture = null;
    }
  }

  Future<void> _writeSnapshot(_TabSaveSnapshot snapshot) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('browser_tabs', jsonEncode(snapshot.prefsData));

      final db = resolveDatabase();
      if (db.isInitialized) {
        await db.saveOpenTabs(snapshot.dbTabs);
      } else {
        _log.warning(
            'Database is not initialized. Tabs saved to SharedPreferences only.');
      }
    } catch (e) {
      _log.warning('Failed to save tabs: $e');
    }
  }

  Future<void> restoreTabs() async {
    if (_isDisposed) return;
    int attempts = 0;
    while (attempts < 2) {
      attempts++;
      try {
        await _performRestoreTabs();
        return;
      } catch (e, st) {
        _log.severe(
            '[TabManager] restoreTabs failed (attempt $attempts)', e, st);
        if (attempts < 2) {
          await Future.delayed(const Duration(milliseconds: 500));
        }
      }
    }

    if (_isDisposed || !isActive()) return;
    _disposeAllTabs();
    final fallback = createTab();
    _tabs
      ..clear()
      ..add(fallback);
    _currentIndex = 0;
    _safeNotifyListeners();
  }

  void _disposeAllTabs() {
    for (final tab in _tabs) {
      if (_disposedTabIds.contains(tab.id)) continue;
      _recordDisposedTabId(tab.id);
      cleanupTabState(tab.id);
      try {
        tab.dispose();
      } catch (e, st) {
        _log.warning('[TabManager] disposeAllTabs failed', e, st);
      }
    }
  }

  Future<void> _performRestoreTabs() async {
    if (_isDisposed || !isActive()) return;
    try {
      final db = resolveDatabase();
      if (db.isInitialized) {
        final saved = await db.loadAndClearOpenTabs();
        if (saved.isNotEmpty && !_isDisposed && isActive()) {
          await applyRestoredTabs(saved);
          if (_tabs.isNotEmpty) {
            return;
          }
        }
      }
    } catch (e) {
      _log.warning('[Browser] Drift restore failed: $e');
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final String? tabsJson = prefs.getString('browser_tabs');
      if (tabsJson != null &&
          tabsJson.isNotEmpty &&
          !_isDisposed &&
          isActive()) {
        final restoredTitle = fallbackTitle();
        final Map<String, dynamic> decodedData = jsonDecode(tabsJson);
        final List<dynamic> decoded =
            decodedData['tabs'] as List<dynamic>? ?? [];
        final String? activeTabId = decodedData['activeTabId'] as String?;
        final List<BrowserTab> loadedTabs = [];
        for (final item in decoded) {
          if (item is Map<String, dynamic>) {
            final url = item['url']?.toString() ?? 'about:blank';
            final title = item['title']?.toString() ?? restoredTitle;
            final id = item['id']?.toString();
            final isIncognito = item['isIncognito'] as bool? ?? false;
            if (isIncognito) continue;
            if (!isSafeRestoredUrl(url)) {
              _log.warning('[Browser] Skipping unsafe restored URL: $url');
              continue;
            }
            final tab = createTab(
              initialUrl: url,
              isIncognito: false,
              id: id,
              autoLoad: false,
            );
            tab.title = title;
            tab.isPinned = item['isPinned'] as bool? ?? false;
            loadedTabs.add(tab);
          }
        }
        if (loadedTabs.isNotEmpty && !_isDisposed && isActive()) {
          int activeIdx = 0;
          if (activeTabId != null) {
            final idx = loadedTabs.indexWhere((t) => t.id == activeTabId);
            if (idx != -1) activeIdx = idx;
          }
          for (var i = 0; i < loadedTabs.length; i++) {
            if (i != activeIdx && !loadedTabs[i].isHome) {
              loadedTabs[i].isSuspended = true;
            }
          }
          _disposeAllTabs();
          _tabs
            ..clear()
            ..addAll(loadedTabs);
          _currentIndex = activeIdx.clamp(0, _tabs.length - 1);
          _safeNotifyListeners();
          syncUrlController();
          updateNavState();
          loadRestoredTabs();
          return;
        }
      }
    } catch (e) {
      _log.warning('[Browser] SharedPreferences restore failed: $e');
    }

    if (_isDisposed || !isActive()) return;
    _disposeAllTabs();
    final fallback = createTab();
    _tabs
      ..clear()
      ..add(fallback);
    _currentIndex = 0;
    _safeNotifyListeners();
  }

  Future<void> applyRestoredTabs(List<SavedBrowserTab> saved) async {
    if (_isDisposed) return;
    _disposeAllTabs();

    String? activeTabId;
    for (final row in saved) {
      if (row.isActive) {
        activeTabId = row.id;
        break;
      }
    }

    final newTabs = <BrowserTab>[];
    for (var i = 0; i < saved.length; i++) {
      final row = saved[i];
      if (!isSafeRestoredUrl(row.url)) {
        _log.warning('[Browser] Skipping unsafe DB restored URL: ${row.url}');
        continue;
      }
      final isBlank = row.url.trim().isEmpty || row.url.trim() == 'about:blank';
      final tab = createTab(
        initialUrl: isBlank ? 'about:blank' : row.url.trim(),
        id: row.id.isNotEmpty ? row.id : null,
        isIncognito: false,
        autoLoad: false,
      );
      if (row.title.isNotEmpty) tab.title = row.title;
      if (row.faviconUrl != null && row.faviconUrl!.isNotEmpty) {
        tab.faviconUrl = row.faviconUrl;
      }
      if (row.lastVisitedAt > 0) {
        tab.lastVisitedAt = row.lastVisitedAt;
      }
      tab.isPinned = row.isPinned;
      newTabs.add(tab);
    }

    if (_isDisposed || !isActive()) return;

    if (newTabs.isEmpty) {
      final fallback = createTab();
      _tabs
        ..clear()
        ..add(fallback);
      _currentIndex = 0;
      _safeNotifyListeners();
      syncUrlController();
      updateNavState();
      return;
    }

    int activeIdx = 0;
    if (activeTabId != null) {
      final idx = newTabs.indexWhere((t) => t.id == activeTabId);
      if (idx != -1) activeIdx = idx;
    }
    for (var i = 0; i < newTabs.length; i++) {
      if (i != activeIdx) {
        newTabs[i].isSuspended = true;
      }
    }

    _tabs
      ..clear()
      ..addAll(newTabs);
    _currentIndex = activeIdx.clamp(0, _tabs.length - 1);
    _safeNotifyListeners();
    if (_tabs.isNotEmpty) {
      syncUrlController();
      updateNavState();
    }
    loadRestoredTabs();
  }

  void loadRestoredTabs() {
    if (_isDisposed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Future.delayed(const Duration(milliseconds: 100), () {
        if (_isDisposed || !isActive()) return;
        final active = activeTab;
        if (active != null && active.url.isNotEmpty && !active.isHome) {
          if (active.controller != null) {
            try {
              active.controller
                  ?.loadUrl(urlRequest: URLRequest(url: WebUri(active.url)));
            } catch (e) {
              _log.warning('[Browser] Restored active tab load error: $e');
            }
          }
        }
      });
    });
  }
}
