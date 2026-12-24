import 'dart:async';

import 'package:dmx/core/services/logging_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/url_utils.dart';

class ClipboardService {
  static final ClipboardService _instance = ClipboardService._internal();
  factory ClipboardService() => _instance;
  ClipboardService._internal();

  static const _secureStorage = FlutterSecureStorage();
  String? _lastCheckedUrl;
  DateTime? _lastCheckedTime;
  bool _initialized = false;
  int _initAttempts = 0;
  bool _clipboardMonitoringDegraded = false;
  bool get clipboardMonitoringDegraded => _clipboardMonitoringDegraded;
  static final ValueNotifier<bool> monitoringDegradedNotifier =
      ValueNotifier<bool>(false);

  /// When true, secure-storage reads/writes are skipped entirely. Used by
  /// tests where the flutter_secure_storage platform channel is unavailable.
  @visibleForTesting
  static bool bypassSecureStorage = false;

  Completer<void>? _initCompleter;

  /// Lazy init triggered when a downloadable URL is detected.
  Future<void> _initIfNeeded() async {
    if (_initialized) return;
    if (_initCompleter != null) {
      return _initCompleter!.future;
    }
    _initCompleter = Completer<void>();
    try {
      await _initWithBackoff();
    } finally {
      if (!_initCompleter!.isCompleted) {
        _initCompleter!.complete();
      }
    }
  }

  /// Initializes from secure storage with a single 1.5s timeout per attempt and
  /// exponential backoff between attempts (max 3 attempts).
  Future<void> _initWithBackoff() async {
    while (!_initialized && _initAttempts < 3) {
      _initAttempts++;
      try {
        await _doInit().timeout(const Duration(milliseconds: 1500));
      } catch (e) {
        LoggingService.logger('ClipboardService').warning(
          '[ClipboardService] initialization attempt $_initAttempts failed or timed out: $e',
        );
        if (!_initialized && _initAttempts < 3) {
          await Future<void>.delayed(
            Duration(milliseconds: 100 * (1 << _initAttempts)),
          );
        }
      }
    }
    if (!_initialized) {
      LoggingService.logger('ClipboardService').warning(
        '[ClipboardService] Max initialization attempts reached. Halting init retries.',
      );
      _clipboardMonitoringDegraded = true;
      monitoringDegradedNotifier.value = true;
      // Mark as initialized to stop further attempts; dedupe uses memory state.
      _initialized = true;
    }
  }

  Future<void> _doInit() async {
    if (_initialized) return;
    if (bypassSecureStorage) {
      _initialized = true;
      return;
    }
    try {
      _lastCheckedUrl = await _secureStorage.read(key: 'clipboard_last_url');
      final timeMsStr = await _secureStorage.read(key: 'clipboard_last_time');
      final timeMs = int.tryParse(timeMsStr ?? '');
      if (timeMs != null) {
        _lastCheckedTime = DateTime.fromMillisecondsSinceEpoch(timeMs);
      }
    } catch (e) {
      debugPrint('ClipboardService error reading secure storage: $e');
    }
    _initialized = true;
  }

  bool? _cachedMonitoringEnabled;
  DateTime _lastPrefRead = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _lastClipboardReadAttempt;
  static const Duration _minClipboardReadInterval = Duration(seconds: 3);
  static const String dismissedHashPrefKey =
      'clipboard_last_dismissed_url_hash';
  static const String dismissedHashesPrefKey =
      'clipboard_dismissed_url_hashes';
  static const int _maxDismissedUrlHashes = 10;

  bool _suppressedForSession = false;
  final List<String> _dismissedUrlHashes = [];
  bool _dismissedHashesLoaded = false;

  bool get isSuppressedForSession => _suppressedForSession;

  /// Suppresses clipboard prompts for the remainder of the current app session.
  void suppressForSession([bool suppressed = true]) {
    _suppressedForSession = suppressed;
  }

  /// Stable deterministic 64-bit FNV-1a hex hash for URL dismissal tracking
  /// without storing raw URLs in SharedPreferences.
  static String hashUrl(String url) {
    final normalized = url.trim();
    var hash = 0xcbf29ce484222325;
    const prime = 0x100000001b3;
    for (final codeUnit in normalized.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * prime) & 0x7fffffffffffffff;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }

  Future<void> _ensureDismissedHashesLoaded() async {
    if (_dismissedHashesLoaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final storedList = prefs.getStringList(dismissedHashesPrefKey);
      if (storedList != null) {
        for (final item in storedList) {
          if (item.isNotEmpty && !_dismissedUrlHashes.contains(item)) {
            _dismissedUrlHashes.add(item);
          }
        }
      }
      final legacy = prefs.getString(dismissedHashPrefKey);
      if (legacy != null &&
          legacy.isNotEmpty &&
          !_dismissedUrlHashes.contains(legacy)) {
        _dismissedUrlHashes.insert(0, legacy);
      }
      if (_dismissedUrlHashes.length > _maxDismissedUrlHashes) {
        _dismissedUrlHashes.removeRange(
          _maxDismissedUrlHashes,
          _dismissedUrlHashes.length,
        );
      }
      _dismissedHashesLoaded = true;
    } catch (_) {}
  }

  /// Persists the hash of [url] (up to 10 recent dismissed URLs) so dismissed
  /// links are not immediately re-prompted when switching clipboard entries.
  Future<void> dismissUrl(String url) async {
    final h = hashUrl(url);
    await _ensureDismissedHashesLoaded();
    _dismissedUrlHashes.remove(h);
    _dismissedUrlHashes.insert(0, h);
    if (_dismissedUrlHashes.length > _maxDismissedUrlHashes) {
      _dismissedUrlHashes.removeRange(
        _maxDismissedUrlHashes,
        _dismissedUrlHashes.length,
      );
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(dismissedHashPrefKey, h);
      await prefs.setStringList(dismissedHashesPrefKey, _dismissedUrlHashes);
    } catch (e) {
      LoggingService.logger('ClipboardService').info(
        '[ClipboardService] dismissed URL hash persist skipped: $e',
      );
    }
  }

  /// Returns `true` if [url] matches any of the recently dismissed URL hashes.
  Future<bool> isUrlDismissed(String url) async {
    final h = hashUrl(url);
    if (_dismissedUrlHashes.contains(h)) return true;
    await _ensureDismissedHashesLoaded();
    return _dismissedUrlHashes.contains(h);
  }

  /// Resets in-memory dedup and rate-limit state for deterministic testing.
  @visibleForTesting
  void resetForTesting() {
    _lastCheckedUrl = null;
    _lastCheckedTime = null;
    _lastClipboardReadAttempt = null;
    _cachedMonitoringEnabled = null;
    _lastPrefRead = DateTime.fromMillisecondsSinceEpoch(0);
    _initialized = false;
    _initAttempts = 0;
    _initCompleter = null;
    _clipboardMonitoringDegraded = false;
    _suppressedForSession = false;
    _dismissedUrlHashes.clear();
    _dismissedHashesLoaded = false;
    monitoringDegradedNotifier.value = false;
  }

  Future<String?> checkClipboardForUrl() async {
    if (_suppressedForSession) return null;
    final now = DateTime.now();
    if (_lastClipboardReadAttempt != null &&
        now.difference(_lastClipboardReadAttempt!) <
            _minClipboardReadInterval) {
      return null;
    }
    _lastClipboardReadAttempt = now;

    try {
      if (_cachedMonitoringEnabled == null ||
          now.difference(_lastPrefRead).inSeconds >= 60) {
        final prefs = await SharedPreferences.getInstance();
        _cachedMonitoringEnabled =
            prefs.getBool('clipboard_monitoring_enabled') ?? false;
        _lastPrefRead = now;
      }
      if (!(_cachedMonitoringEnabled ?? false)) return null;

      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim();

      if (text != null &&
          (isHttpUrl(text) || isMagnetUrl(text) || isTorrentFileUrl(text))) {
        final lower = text.toLowerCase();
        if (lower.startsWith('javascript:') ||
            lower.startsWith('data:') ||
            lower.startsWith('vbscript:')) {
          return null;
        }

        if (await isUrlDismissed(text)) {
          return null;
        }

        // One-shot lazy init, triggered only after first URL detection.
        await _initIfNeeded();

        final now = DateTime.now();
        if (text == _lastCheckedUrl && _lastCheckedTime != null) {
          final elapsed = now.difference(_lastCheckedTime!);
          if (elapsed < const Duration(seconds: 30)) {
            return null;
          }
          _lastCheckedTime = now;
          unawaited(_writeLastChecked(now, url: text));
          return text;
        }

        _lastCheckedUrl = text;
        _lastCheckedTime = now;
        unawaited(_writeLastChecked(now, url: text));
        return text;
      }
    } catch (e) {
      debugPrint('ClipboardService error checking URL: $e');
    }
    return null;
  }

  Future<void> markAsChecked(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty ||
        (!isHttpUrl(trimmed) &&
            !isMagnetUrl(trimmed) &&
            !isTorrentFileUrl(trimmed))) {
      return;
    }

    _lastCheckedUrl = trimmed;
    _lastCheckedTime = DateTime.now();

    try {
      await _writeLastChecked(_lastCheckedTime!, url: trimmed);
    } catch (e) {
      debugPrint('ClipboardService error saving last URL: $e');
    }
  }

  Future<void> _writeLastChecked(DateTime now, {String? url}) async {
    if (bypassSecureStorage) return;
    try {
      if (url != null) {
        await _secureStorage.write(key: 'clipboard_last_url', value: url);
      }
      await _secureStorage.write(
        key: 'clipboard_last_time',
        value: '${now.millisecondsSinceEpoch}',
      );
    } catch (e) {
      LoggingService.logger('ClipboardService').info(
        '[ClipboardService] last-checked URL persist skipped: $e',
      );
    }
  }
}
