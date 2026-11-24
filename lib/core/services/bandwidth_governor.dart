import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:synchronized/synchronized.dart';

import 'power_monitor.dart';
import 'torrent_service.dart';

/// A token-bucket bandwidth governor.
///
/// This class is safe to use per-download or per-engine.
/// In the current DMX architecture it is typically used per HTTP download job,
/// while the effective per-task limit is supplied by the engine.
class BandwidthGovernor {
  /// Special limit value indicating no bandwidth restriction (unlimited).
  static const int unlimited = 0;

  int _globalBytesPerSecond;
  int _activeConsumers = 0;

  double _burstFactor;
  final _TokenBucket _globalBucket = _TokenBucket();
  final Lock _tokenLock = Lock();
  // FIX-08: Change from 50ms to 16ms for 60fps refill precision
  int _lastRefillMs = 0;
  static const int _minRefillIntervalMs = 16;

  /// Milliseconds since epoch of the most recent refill. Testing hook.
  @visibleForTesting
  int get lastRefillMsForTesting => _lastRefillMs;

  final double? _fixedThrottleFactor;

  BandwidthGovernor([
    this._globalBytesPerSecond = 0,
    double burstFactor = 1.5,
    double? throttleFactor,
  ])  : _burstFactor = burstFactor.clamp(1.0, 1.5),
        _fixedThrottleFactor = throttleFactor?.clamp(0.05, 1.0) {
    PowerMonitor.throttleFactorNotifier.addListener(onPowerStateChanged);
  }

  /// Refills tokens whenever power/battery throttling state changes.
  void onPowerStateChanged() => _refill();

  /// Periodically drops domain states that have been idle for > 10 min so the
  /// in-memory map cannot grow unbounded on long-running jobs.
  Timer? _domainCleanupTimer;

  @visibleForTesting
  Timer? get domainCleanupTimerForTesting => _domainCleanupTimer;

  bool _disposed = false;
  bool get isDisposed => _disposed;

  void _startDomainCleanup() {
    if (_disposed) return;
    _domainCleanupTimer?.cancel();
    _domainCleanupTimer = Timer.periodic(
      const Duration(minutes: 5),
      (_) => _cleanupStaleDomainStates(),
    );
    // FIX: a TickManager tick used to be registered here too, so the cleanup
    // ran twice per interval. The raw timer stays (tests assert on it and
    // dispose/unregisterConsumer both cancel it); the duplicate tick is gone.
  }

  void _cleanupStaleDomainStates() {
    if (_disposed || _domainStates.isEmpty) return;
    final cutoff = DateTime.now().subtract(const Duration(minutes: 10));
    _domainStates.removeWhere((_, state) => state.lastUpdated.isBefore(cutoff));
  }

  /// Releases all per-task and per-domain tracking state and cancels timers.
  void dispose() {
    _disposed = true;
    PowerMonitor.throttleFactorNotifier.removeListener(onPowerStateChanged);
    _domainCleanupTimer?.cancel();
    _domainCleanupTimer = null;
    _taskLimits.clear();
    _taskBuckets.clear();
    _domainStates.clear();
  }

  /// Live throttle factor derived from current battery and power policy
  /// (or the explicit isolate-passed factor inside spawned worker isolates).
  double get throttleFactor =>
      _fixedThrottleFactor ?? PowerMonitor.throttleFactor;

  /// True when power monitoring is active and throttling bandwidth.
  bool get powerThrottleActive => throttleFactor < 1.0;

  int get globalBytesPerSecond => _globalBytesPerSecond;

  int get activeConsumers => _activeConsumers;

  double get burstFactor => _burstFactor;

  /// Clamps burst allowance to 1.0 (strict) - 1.5x (S-01 burst clamp).
  void setBurstFactor(double factor) {
    _burstFactor = factor.clamp(1.0, 1.5);
  }

  bool get isUnlimited => _globalBytesPerSecond <= 0 || _activeConsumers <= 0;

  int get perConsumerBytesPerSecond {
    if (_globalBytesPerSecond <= 0 || _activeConsumers <= 0) return 0;
    final consumers = max(1, _activeConsumers);
    final baseShare = _globalBytesPerSecond ~/ consumers;
    return (baseShare * throttleFactor).round();
  }

  /// Updates the global limit at runtime.
  void setGlobalLimit(int bytesPerSecond) {
    _globalBytesPerSecond = bytesPerSecond <= 0 ? 0 : bytesPerSecond;
  }

  /// Alias used by newer engine code.
  void updateLimit(int bytesPerSecond) => setGlobalLimit(bytesPerSecond);

  /// Alias kept for compatibility.
  void setLimit(int bytesPerSecond) => setGlobalLimit(bytesPerSecond);

  /// Registers a consumer.
  void registerConsumer() {
    if (_disposed) return;
    _activeConsumers++;
    if (_activeConsumers == 1) {
      _startDomainCleanup();
    }
  }

  /// Unregisters a consumer.
  void unregisterConsumer() {
    if (_activeConsumers > 0) {
      _activeConsumers--;
      if (_activeConsumers == 0) {
        _domainCleanupTimer?.cancel();
        _domainCleanupTimer = null;
      }
    }
  }

  final Map<String, int> _taskLimits = {};
  final Map<String, _TokenBucket> _taskBuckets = {};

  void setTaskLimit(String taskId, int limit) {
    _taskLimits[taskId] = limit;
    _taskBuckets.putIfAbsent(taskId, _TokenBucket.new);
  }

  void removeTaskLimit(String taskId) {
    _taskLimits.remove(taskId);
    _taskBuckets.remove(taskId);
  }

  int? getTaskLimit(String taskId) {
    return _taskLimits[taskId];
  }

  /// Returns how many milliseconds the caller should sleep before writing
  /// [bytes] to stay within the configured limit.
  // FIX 10/10: Guard token bucket with Lock to prevent async yield races.
  Future<int> acquire(int bytes, {String? taskId}) async {
    return _tokenLock
        .synchronized(() => acquireNonBlocking(bytes, taskId: taskId));
  }

  /// Returns any remaining clamped sleep delay (ms) for an active deficit
  /// without deducting additional bytes, for callers that sleep externally
  /// (e.g. cancellable isolate delays) and loop across the 1s clamp.
  Future<int> acquireRemaining({String? taskId}) async {
    return _tokenLock.synchronized(
      () => remainingWaitNonBlocking(taskId: taskId),
    );
  }

  /// Blocking variant of [acquire] that loops in <=1s clamped steps until
  /// all token debt from [bytes] is repaid, returning total waited milliseconds.
  Future<int> acquireBlocking(int bytes, {String? taskId}) async {
    if (bytes <= 0) return 0;
    var totalWaitedMs = 0;
    var waitMs = await _tokenLock.synchronized(
      () => acquireNonBlocking(bytes, taskId: taskId),
    );
    while (waitMs > 0 && !_disposed) {
      await Future<void>.delayed(Duration(milliseconds: waitMs));
      totalWaitedMs += waitMs;
      if (_disposed) break;
      waitMs = await _tokenLock.synchronized(
        () => remainingWaitNonBlocking(taskId: taskId),
      );
    }
    return totalWaitedMs;
  }

  /// Non-blocking variant of [acquire] for probe requests. Returns the required wait
  /// in milliseconds without suspending execution.
  // FIX P0-5: Unified single debt model for task and global buckets (retains
  // negative deficit across calls, refills over elapsed sleep, avoids double-
  // counting burst allowance, and preserves the 1s per-step clamp).
  int acquireNonBlocking(int bytes, {String? taskId}) {
    if (bytes <= 0) return 0;

    int waitMs = 0;
    if (taskId != null && _taskLimits.containsKey(taskId)) {
      final rawLimit = _taskLimits[taskId]!;
      final taskLimit = (rawLimit * throttleFactor).round();
      // FIX P1-1: Unlimited (0) must not throttle. Previously returned 1000ms,
      // capping throughput to ~pieceSize/s instead of unlimited.
      if (taskLimit > 0) {
        final bucket = _taskBuckets.putIfAbsent(taskId, _TokenBucket.new);
        waitMs = _consumeBucket(bucket, taskLimit, bytes);
      }
    }

    if (!isUnlimited) {
      final share = perConsumerBytesPerSecond;
      final globalWait = share <= 0
          ? _maxThrottleWaitMs
          : _consumeBucket(_globalBucket, share, bytes, isGlobal: true);
      if (globalWait > waitMs) waitMs = globalWait;
    }
    return waitMs;
  }

  /// Non-blocking check for remaining wait on any outstanding token deficit
  /// after an elapsed sleep, without deducting additional bytes.
  int remainingWaitNonBlocking({String? taskId}) {
    int waitMs = 0;
    if (taskId != null && _taskLimits.containsKey(taskId)) {
      final rawLimit = _taskLimits[taskId]!;
      final taskLimit = (rawLimit * throttleFactor).round();
      if (taskLimit > 0) {
        final bucket = _taskBuckets[taskId];
        if (bucket != null) {
          waitMs = _remainingBucketWait(bucket, taskLimit);
        }
      }
    }

    if (!isUnlimited) {
      final share = perConsumerBytesPerSecond;
      final globalWait = share <= 0
          ? _maxThrottleWaitMs
          : _remainingBucketWait(_globalBucket, share, isGlobal: true);
      if (globalWait > waitMs) waitMs = globalWait;
    }
    return waitMs;
  }

  static const int _maxThrottleWaitMs = 1000;

  int _consumeBucket(
    _TokenBucket bucket,
    int rateBps,
    int bytes, {
    bool isGlobal = false,
  }) {
    _refillBucket(bucket, rateBps, isGlobal: isGlobal);
    if (rateBps <= 0) return 0;
    bucket.tokens -= bytes;
    if (bucket.tokens < 0) {
      final deficit = -bucket.tokens;
      final waitMs = (deficit / rateBps * 1000.0).ceil();
      return waitMs.clamp(0, _maxThrottleWaitMs);
    }
    return 0;
  }

  int _remainingBucketWait(
    _TokenBucket bucket,
    int rateBps, {
    bool isGlobal = false,
  }) {
    _refillBucket(bucket, rateBps, isGlobal: isGlobal);
    if (rateBps <= 0) return 0;
    if (bucket.tokens < 0) {
      final deficit = -bucket.tokens;
      final waitMs = (deficit / rateBps * 1000.0).ceil();
      return waitMs.clamp(0, _maxThrottleWaitMs);
    }
    return 0;
  }

  void _refill() {
    _refillBucket(_globalBucket, perConsumerBytesPerSecond, isGlobal: true);
  }

  void _refillBucket(
    _TokenBucket bucket,
    int rateBps, {
    bool isGlobal = false,
  }) {
    final now = DateTime.now();
    final elapsedUs = now.difference(bucket.lastRefill).inMicroseconds;
    if (elapsedUs <= 0) return;

    // Preserve FIX-08 (16ms refill throttle for unthrottled bursts on global
    // bucket) while always refilling when paying off a deficit (< 0).
    if (isGlobal &&
        bucket.tokens >= 0 &&
        elapsedUs < _minRefillIntervalMs * 1000) {
      return;
    }

    bucket.lastRefill = now;
    if (isGlobal) {
      _lastRefillMs = now.millisecondsSinceEpoch;
    }

    if (rateBps <= 0) {
      bucket.tokens = 0;
      return;
    }

    final newTokens = rateBps * (elapsedUs / 1000000.0);
    bucket.tokens = min(bucket.tokens + newTokens, rateBps * _burstFactor);
  }

  // ---------------------------------------------------------------------------
  // Per-Domain Bandwidth Tracking
  // ---------------------------------------------------------------------------
  final Map<String, _DomainState> _domainStates = {};

  void reportDomainSpeed(String domain, double bytesPerSecond) {
    if (domain.isEmpty) return;
    final state = _domainStates.putIfAbsent(domain, () => _DomainState());
    state.updateSpeed(bytesPerSecond);
  }

  double getAverageSpeedForDomain(String domain) {
    return _domainStates[domain]?.averageSpeed ?? 0.0;
  }
}

class _TokenBucket {
  double tokens = 0.0;
  DateTime lastRefill = DateTime.now().subtract(const Duration(seconds: 1));
}

class _DomainState {
  final Queue<double> _speedHistory = Queue<double>();
  DateTime lastUpdated = DateTime.now();

  double get averageSpeed => _speedHistory.isEmpty
      ? 0
      : _speedHistory.reduce((a, b) => a + b) / _speedHistory.length;

  void updateSpeed(double speed) {
    _speedHistory.add(speed);
    lastUpdated = DateTime.now();
    if (_speedHistory.length > 20) {
      _speedHistory.removeFirst();
    }
  }
}

/// Cross-engine bandwidth arbitration between HTTP downloads and Torrent swarms (Phase 5.4).
class BandwidthArbiter {
  BandwidthArbiter({BandwidthGovernor? httpGovernor})
      : _httpGovernor = httpGovernor ?? BandwidthGovernor();

  final BandwidthGovernor _httpGovernor;

  BandwidthGovernor get httpGovernor => _httpGovernor;

  /// Arbitrates [totalLimitBps] fairly between active HTTP downloads and Torrent downloads.
  /// Returns a tuple of `(httpLimitBps, torrentLimitBps)`.
  (int, int) arbitrate({
    required int httpActiveCount,
    required int torrentActiveCount,
    required int totalLimitBps,
  }) {
    if (totalLimitBps <= 0) {
      _httpGovernor.setGlobalLimit(0);
      TorrentService.setDownloadLimit(0);
      TorrentService.setUploadLimit(0);
      return (0, 0); // Unlimited
    }

    if (httpActiveCount <= 0 && torrentActiveCount <= 0) {
      TorrentService.setDownloadLimit(0);
      TorrentService.setUploadLimit(0);
      return (0, 0);
    }

    int httpShare;
    int torrentShare;

    if (httpActiveCount > 0 && torrentActiveCount > 0) {
      // Dynamic 70/30 split when both engines are active
      httpShare = (totalLimitBps * 0.70).toInt();
      torrentShare = totalLimitBps - httpShare;
    } else if (httpActiveCount > 0) {
      httpShare = totalLimitBps;
      torrentShare = 0;
    } else {
      httpShare = 0;
      torrentShare = totalLimitBps;
    }

    // Apply HTTP share to HTTP governor
    _httpGovernor.setGlobalLimit(httpShare);
    TorrentService.setDownloadLimit(torrentShare);
    TorrentService.setUploadLimit(torrentShare);

    return (httpShare, torrentShare);
  }
}
