import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'download_engine.dart';
import 'power_monitor.dart';
import 'service_registry.dart';

enum TickPriority {
  /// Always runs (e.g. critical state flush, shutdown handlers).
  critical,

  /// Runs when screen is on OR there are active downloads.
  normal,

  /// Runs only when the screen is ON and the app is in foreground.
  ambient,
}

typedef TickCallback = void Function(DateTime timestamp);

class _TickSubscriber {
  final String id;
  final Duration interval;
  final TickPriority priority;
  final TickCallback callback;
  DateTime lastRun;

  _TickSubscriber({
    required this.id,
    required this.interval,
    required this.priority,
    required this.callback,
  }) : lastRun = DateTime.fromMillisecondsSinceEpoch(0);
}

/// Global centralized timer manager that consolidates periodic timers across
/// the app to reduce CPU context switches and conserve battery.
class TickManager implements DisposableService {
  static final _log = Logger('TickManager');
  static final TickManager instance = TickManager._();
  TickManager._() {
    ServiceRegistry.register(this);
    _screenSub = PowerMonitor.screenStateStream.listen((screenOn) {
      _onPowerStateChanged();
    });
    DownloadEngine.appInForegroundNotifier.addListener(_onPowerStateChanged);
  }

  StreamSubscription<bool>? _screenSub;
  final Map<String, _TickSubscriber> _subscribers = {};
  Timer? _heartbeatTimer;

  bool _isPaused = false;

  @visibleForTesting
  DateTime Function() clockForTesting = DateTime.now;

  @visibleForTesting
  void triggerHeartbeatForTesting() {
    final timer = _heartbeatTimer;
    if (timer != null) {
      _onHeartbeat(timer);
    } else {
      _onHeartbeat(_DummyTimer());
    }
  }

  void _startHeartbeat() {
    if (_subscribers.isEmpty) {
      _heartbeatTimer?.cancel();
      _heartbeatTimer = null;
      return;
    }
    _heartbeatTimer?.cancel();
    final isBg = DownloadEngine.isInBackground || PowerMonitor.screenOff;
    final resolution =
        isBg ? const Duration(seconds: 5) : const Duration(seconds: 1);
    _heartbeatTimer = Timer.periodic(resolution, _onHeartbeat);
  }

  void registerTick({
    required String id,
    required Duration interval,
    required TickPriority priority,
    required TickCallback callback,
  }) {
    _subscribers[id] = _TickSubscriber(
      id: id,
      interval: interval,
      priority: priority,
      callback: callback,
    );
    if (_heartbeatTimer == null) {
      _startHeartbeat();
    }
  }

  void unregisterTick(String id) {
    _subscribers.remove(id);
    if (_subscribers.isEmpty) {
      _heartbeatTimer?.cancel();
      _heartbeatTimer = null;
    }
  }

  void _onPowerStateChanged() {
    if (_subscribers.isEmpty) return;
    _startHeartbeat();
    if (_heartbeatTimer != null) {
      _onHeartbeat(_heartbeatTimer!);
    }
  }

  void _onHeartbeat(Timer timer) {
    if (_isPaused) return;

    final now = clockForTesting();
    final screenOff = PowerMonitor.screenOff;
    final hasActive = DownloadEngine.hasActiveDownloads;
    final isForeground = DownloadEngine.appInForeground;

    for (final sub in _subscribers.values) {
      // Check priority eligibility
      switch (sub.priority) {
        case TickPriority.critical:
          break; // Always eligible
        case TickPriority.normal:
          if (screenOff && !hasActive) {
            continue; // Skip normal ticks when screen is off and no active downloads
          }
          break;
        case TickPriority.ambient:
          if (screenOff || !isForeground || !hasActive) {
            continue; // Skip ambient UI updates
          }
          break;
      }

      if (now.difference(sub.lastRun) >= sub.interval) {
        sub.lastRun = now;
        try {
          sub.callback(now);
        } catch (e, st) {
          _log.warning('Tick callback error for ${sub.id}', e, st);
        }
      }
    }
  }

  @visibleForTesting
  void pause() {
    _isPaused = true;
  }

  @visibleForTesting
  void resume() {
    _isPaused = false;
  }

  @override
  Future<void> dispose() async {
    ServiceRegistry.unregister(this);
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _screenSub?.cancel();
    _screenSub = null;
    DownloadEngine.appInForegroundNotifier.removeListener(_onPowerStateChanged);
    _subscribers.clear();
  }
}

class _DummyTimer implements Timer {
  @override
  void cancel() {}
  @override
  bool get isActive => false;
  @override
  int get tick => 0;
}
