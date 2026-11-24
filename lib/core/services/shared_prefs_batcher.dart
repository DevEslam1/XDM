import 'dart:async';
import 'package:dmx/core/services/download_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

/// Debounces and batches high-frequency SharedPreferences mutations into periodic writes.
class SharedPrefsBatcher {
  SharedPrefsBatcher();
  static final SharedPrefsBatcher instance = SharedPrefsBatcher();

  static final _log = Logger('SharedPrefsBatcher');
  final Lock _lock = Lock();
  final Map<String, dynamic> _pendingWrites = {};
  final Set<String> _pendingRemovals = {};
  Timer? _flushTimer;
  bool _disposed = false;

  @visibleForTesting
  Future<SharedPreferences> Function()? prefsProviderForTesting;

  @visibleForTesting
  int get pendingWriteCountForTesting => _pendingWrites.length;

  @visibleForTesting
  int get pendingRemovalCountForTesting => _pendingRemovals.length;

  void setString(String key, String value) => _stage(key, value);
  void setInt(String key, int value) => _stage(key, value);
  void setBool(String key, bool value) => _stage(key, value);
  void setDouble(String key, double value) => _stage(key, value);
  void setStringList(String key, List<String> value) =>
      _stage(key, List<String>.from(value));

  void remove(String key) {
    _lock.synchronized(() {
      _pendingWrites.remove(key);
      _pendingRemovals.add(key);
      _scheduleFlush();
    });
  }

  void _stage(String key, dynamic value) {
    _lock.synchronized(() {
      _pendingRemovals.remove(key);
      _pendingWrites[key] = value;
      _scheduleFlush();
    });
  }

  void _scheduleFlush() {
    final interval = DownloadEngine.isInBackground
        ? const Duration(seconds: 120)
        : const Duration(seconds: 30);
    _flushTimer ??= Timer(interval, () {
      flush();
    });
  }

  SharedPreferences? _cachedPrefs;

  Future<void> flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;

    Map<String, dynamic> toWrite = {};
    Set<String> toRemove = {};

    await _lock.synchronized(() {
      if (_pendingWrites.isEmpty && _pendingRemovals.isEmpty) return;
      toWrite = Map<String, dynamic>.from(_pendingWrites);
      toRemove = Set<String>.from(_pendingRemovals);
      _pendingWrites.clear();
      _pendingRemovals.clear();
    });

    if (toWrite.isEmpty && toRemove.isEmpty) return;

    final remainingRemovals = Set<String>.from(toRemove);
    final remainingWrites = Map<String, dynamic>.from(toWrite);

    try {
      final prefs = _cachedPrefs ??= await (prefsProviderForTesting?.call() ??
          SharedPreferences.getInstance());
      for (final key in toRemove) {
        await prefs.remove(key);
        remainingRemovals.remove(key);
      }
      for (final entry in toWrite.entries) {
        final key = entry.key;
        final val = entry.value;
        if (val is String) {
          await prefs.setString(key, val);
        } else if (val is int) {
          await prefs.setInt(key, val);
        } else if (val is bool) {
          await prefs.setBool(key, val);
        } else if (val is double) {
          await prefs.setDouble(key, val);
        } else if (val is List<String>) {
          await prefs.setStringList(key, val);
        }
        remainingWrites.remove(key);
      }
      _log.fine(
          '[SharedPrefsBatcher] Successfully flushed ${toWrite.length} writes and ${toRemove.length} removals');
    } catch (e, st) {
      // FIX-P1-20b: Requeue un-flushed writes/removals on flush failure so
      // transient SharedPreferences errors never lose staged updates.
      _log.warning('[SharedPrefsBatcher] Flush failed: $e', e, st);
      await _lock.synchronized(() {
        for (final key in remainingRemovals) {
          if (!_pendingWrites.containsKey(key)) {
            _pendingRemovals.add(key);
          }
        }
        for (final entry in remainingWrites.entries) {
          if (!_pendingWrites.containsKey(entry.key) &&
              !_pendingRemovals.contains(entry.key)) {
            _pendingWrites[entry.key] = entry.value;
          }
        }
        if (!_disposed &&
            (_pendingWrites.isNotEmpty || _pendingRemovals.isNotEmpty)) {
          _scheduleFlush();
        }
      });
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await flush();
    _flushTimer?.cancel();
    _flushTimer = null;
  }
}
