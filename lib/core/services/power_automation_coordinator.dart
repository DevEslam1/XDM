import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dmx/core/services/android_system_bridge.dart';
import 'package:dmx/core/services/bandwidth_governor.dart';
import 'package:dmx/core/services/logging_service.dart';
import 'package:dmx/core/services/power_monitor.dart';
import 'package:dmx/core/services/rss/rss_feed_service.dart';
import 'package:dmx/core/services/speed_profile_scheduler.dart';
import 'package:dmx/core/services/torrent_service.dart';
import 'package:logging/logging.dart';

typedef RssEnqueueCallback = Future<void> Function({
  required String url,
  String? name,
  String? savePath,
  String? category,
});

/// Coordinates live background execution of:
/// 1. [SpeedProfileScheduler] — evaluates scheduled bandwidth profiles every
///    minute (and immediately on demand) and applies active limits to
///    [BandwidthGovernor] and [TorrentService].
/// 2. [RssFeedService] — polls enabled RSS/Atom feeds periodically, matches
///    unseen GUIDs against regex/size rules, and enqueues new downloads.
class PowerAutomationCoordinator {
  static final Logger _log = LoggingService.logger('PowerAutomation');
  static PowerAutomationCoordinator? _instance;

  static PowerAutomationCoordinator? get instance => _instance;

  final int Function() _getFallbackDownloadBps;
  final int Function() _getFallbackUploadBps;
  final RssEnqueueCallback _onEnqueueDownload;
  final SpeedProfileScheduler _speedScheduler;
  final RssFeedService _rssService;
  final BandwidthGovernor _governor;
  final Future<String> Function(String url)? _feedFetcher;
  final void Function(int downloadBps, int uploadBps)? _applyTorrentLimits;
  final Future<void> Function()? _onThermalPauseAll;
  ThermalGuardAction _lastThermalGuardAction = ThermalGuardAction.normal;

  Timer? _speedTimer;
  Timer? _rssTimer;
  bool _started = false;
  bool _pollingRss = false;
  bool _applyingSpeed = false;
  bool _hadActiveProfile = false;
  SpeedProfile? _activeProfile;

  SpeedProfile? get activeProfile => _activeProfile;
  bool get isRunning => _started;

  PowerAutomationCoordinator({
    required int Function() getFallbackDownloadBps,
    required int Function() getFallbackUploadBps,
    required RssEnqueueCallback onEnqueueDownload,
    SpeedProfileScheduler? speedScheduler,
    RssFeedService? rssService,
    BandwidthGovernor? governor,
    Future<String> Function(String url)? feedFetcher,
    void Function(int downloadBps, int uploadBps)? applyTorrentLimits,
    Future<void> Function()? onThermalPauseAll,
  })  : _getFallbackDownloadBps = getFallbackDownloadBps,
        _getFallbackUploadBps = getFallbackUploadBps,
        _onEnqueueDownload = onEnqueueDownload,
        _speedScheduler = speedScheduler ?? SpeedProfileScheduler(),
        _rssService = rssService ?? RssFeedService(),
        _governor = governor ?? BandwidthGovernor(),
        _feedFetcher = feedFetcher,
        _applyTorrentLimits = applyTorrentLimits,
        _onThermalPauseAll = onThermalPauseAll;

  /// Starts periodic speed-profile ticks and RSS feed polling.
  /// Pass [skipInFlutterTest] = `false` in unit tests that want to exercise
  /// live timers explicitly.
  void start({
    Duration speedTickInterval = const Duration(minutes: 1),
    Duration rssPollInterval = const Duration(minutes: 15),
    bool skipInFlutterTest = true,
  }) {
    if (_started) return;
    if (skipInFlutterTest && Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    _started = true;
    _instance = this;

    unawaited(applySpeedProfilesNow());
    unawaited(evaluateThermalGuardNow());
    _speedTimer = Timer.periodic(speedTickInterval, (_) {
      unawaited(applySpeedProfilesNow());
      unawaited(evaluateThermalGuardNow());
    });

    // Slight startup delay before the first RSS network poll so initial UI
    // load stays completely smooth.
    _rssTimer = Timer(const Duration(seconds: 15), () {
      if (!_started) return;
      unawaited(pollRssNow());
      _rssTimer = Timer.periodic(rssPollInterval, (_) {
        unawaited(pollRssNow());
      });
    });
  }

  /// Evaluates saved [SpeedProfile]s at [now] and updates [BandwidthGovernor]
  /// and BitTorrent limits immediately.
  Future<EffectiveSpeedLimits?> applySpeedProfilesNow({DateTime? now}) async {
    if (_applyingSpeed) return null;
    _applyingSpeed = true;
    try {
      final profiles = await _speedScheduler.loadProfiles();
      final fallbackDl = _getFallbackDownloadBps();
      final fallbackUl = _getFallbackUploadBps();

      final resolved = SpeedProfileScheduler.applyToGovernor(
        governor: _governor,
        profiles: profiles,
        fallbackDownloadBps: fallbackDl,
        fallbackUploadBps: fallbackUl,
        now: now,
      );

      final isNowActive = resolved.activeProfile != null;
      _activeProfile = resolved.activeProfile;

      // Apply torrent download/upload caps whenever a profile is active or
      // when transitioning back out of a profile to restore fallback caps.
      if (isNowActive || _hadActiveProfile) {
        final applyLimits = _applyTorrentLimits;
        if (applyLimits != null) {
          applyLimits(
            resolved.downloadLimitBps,
            resolved.uploadLimitBps,
          );
        } else if (TorrentService.isInitialized) {
          TorrentService.setDownloadLimit(resolved.downloadLimitBps);
          TorrentService.setUploadLimit(resolved.uploadLimitBps);
        }
      }
      _hadActiveProfile = isNowActive;
      return resolved;
    } catch (e) {
      _log.warning('[PowerAutomation] applySpeedProfilesNow failed: $e');
      return null;
    } finally {
      _applyingSpeed = false;
    }
  }

  /// Evaluates the user's [ThermalGuardConfig] against live battery level,
  /// charging state, and Android battery temperature, applying throttling or
  /// pausing active transfers as configured.
  Future<ThermalGuardAction> evaluateThermalGuardNow() async {
    try {
      final config = await AndroidSystemBridge.loadConfig();
      if (!config.enabled) {
        PowerMonitor.setThermalGuardFactor(1.0);
        _lastThermalGuardAction = ThermalGuardAction.normal;
        return ThermalGuardAction.normal;
      }
      final tempC = Platform.isAndroid
          ? await AndroidSystemBridge.getBatteryTemperatureC()
          : null;
      final action = ThermalGuardPolicy.evaluate(
        config: config,
        batteryTempC: tempC,
        batteryLevel: PowerMonitor.batteryLevel,
        isCharging: PowerMonitor.isCharging,
        previousAction: _lastThermalGuardAction,
      );
      if (action == ThermalGuardAction.pauseAll) {
        PowerMonitor.setThermalGuardFactor(0.5);
        if (_lastThermalGuardAction != ThermalGuardAction.pauseAll) {
          _log.warning(
            '[ThermalGuard] Pausing active downloads (temp=${tempC ?? "n/a"}C, '
            'battery=${PowerMonitor.batteryLevel}%, charging=${PowerMonitor.isCharging})',
          );
        }
        // Re-enforce pauseAll every tick while overheated/low-battery so any
        // newly started or resumed transfer is also paused.
        await _onThermalPauseAll?.call();
      } else if (action == ThermalGuardAction.throttleHalf) {
        PowerMonitor.setThermalGuardFactor(0.5);
      } else {
        PowerMonitor.setThermalGuardFactor(1.0);
      }
      _lastThermalGuardAction = action;
      return action;
    } catch (e) {
      _log.fine('[ThermalGuard] Evaluation skipped: $e');
      return ThermalGuardAction.normal;
    }
  }

  /// Fetches all unique enabled RSS feeds, evaluates regex/size rules, and
  /// enqueues any newly matched items. Returns the count of enqueued items.
  Future<int> pollRssNow() async {
    if (_pollingRss) return 0;
    _pollingRss = true;
    var enqueuedCount = 0;
    try {
      final rules = await _rssService.loadRules();
      final enabledRules =
          rules.where((r) => r.enabled && r.feedUrl.trim().isNotEmpty).toList();
      if (enabledRules.isEmpty) return 0;

      final uniqueFeeds =
          enabledRules.map((r) => r.feedUrl.trim()).toSet().toList();

      for (final feedUrl in uniqueFeeds) {
        try {
          final xml = await _fetchFeedXml(feedUrl);
          if (xml.trim().isEmpty) continue;
          final items = RssFeedService.parseFeedXml(xml);
          if (items.isEmpty) continue;

          final matches = await _rssService.evaluateAndRecordMatches(
            feedUrl: feedUrl,
            items: items,
            rules: enabledRules,
            recordSeen: false,
          );
          final succeededGuids = <String>[];
          for (final match in matches) {
            try {
              await _onEnqueueDownload(
                url: match.item.downloadUrl,
                name: match.item.title.isNotEmpty ? match.item.title : null,
                savePath: match.rule.savePath,
                category: match.rule.category,
              );
              succeededGuids.add(match.item.guid);
              enqueuedCount++;
            } catch (e) {
              _log.warning(
                '[PowerAutomation] Failed to enqueue RSS item "${match.item.title}": $e',
              );
            }
          }
          if (succeededGuids.isNotEmpty) {
            await _rssService.markGuidsSeen(succeededGuids);
          }
        } catch (e) {
          _log.fine('[PowerAutomation] RSS poll skipped for $feedUrl: $e');
        }
      }
      return enqueuedCount;
    } finally {
      _pollingRss = false;
    }
  }

  Future<String> _fetchFeedXml(String url) async {
    final fetcher = _feedFetcher;
    if (fetcher != null) {
      return fetcher(url);
    }
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 20),
        responseType: ResponseType.plain,
      ),
    );
    try {
      final resp = await dio.get<String>(url);
      return resp.data ?? '';
    } finally {
      dio.close();
    }
  }

  void dispose() {
    _started = false;
    _speedTimer?.cancel();
    _speedTimer = null;
    _rssTimer?.cancel();
    _rssTimer = null;
    if (identical(_instance, this)) {
      _instance = null;
    }
  }
}
