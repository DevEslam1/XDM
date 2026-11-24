import 'dart:async';

import 'package:dmx/core/services/logging_service.dart';
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';

import '../models/browser_tab.dart';

/// Manages inactivity timer, background hibernation, memory pressure, and
/// app lifecycle media pausing for the XDM browser feature.
class InactivityWatchdog {
  static final _log = Logger('InactivityWatchdog');

  static const Duration inactivityDuration = Duration(minutes: 5);

  Timer? _inactivityTimer;
  bool _isHibernating = false;

  bool get isHibernating => _isHibernating;

  // FIX: Persist the last onTimeout + re-arm flag when resetTimer is called
  // with isMounted == false so we can re-schedule on resume instead of
  // permanently disarming.
  VoidCallback? _pendingOnTimeout;
  bool _needsRearm = false;

  bool get needsRearm => _needsRearm;

  /// Resets the 5-minute inactivity timer.
  void resetTimer({
    required bool isMounted,
    required VoidCallback onTimeout,
  }) {
    _inactivityTimer?.cancel();
    _inactivityTimer = null;
    if (_isHibernating) {
      _isHibernating = false;
      _log.warning(
          '[BrowserWatchdog] Browser active — resuming inactivity watchdog.');
    }
    if (!isMounted) {
      // Was disarmed because widget was not mounted — remember to re-arm
      // on next onResumed() instead of permanently staying idle.
      _needsRearm = true;
      _pendingOnTimeout = onTimeout;
      _log.fine(
          '[BrowserWatchdog] resetTimer disarmed (not mounted), will re-arm on resume.');
      return;
    }
    _needsRearm = false;
    _pendingOnTimeout = onTimeout;
    _inactivityTimer = Timer(inactivityDuration, () {
      onTimeout();
    });
  }

  /// Re-arms the inactivity timer if it was previously disarmed due to
  /// isMounted == false. Should be called from AppLifecycleState.resumed
  /// (or widget didChangeAppLifecycleState) so the watchdog resumes after
  /// backgrounding.
  void onResumed() {
    if (_isHibernating) {
      _isHibernating = false;
      _log.warning(
          '[BrowserWatchdog] Browser resumed — clearing hibernation flag.');
    }
    if (_needsRearm && _pendingOnTimeout != null) {
      _log.fine('[BrowserWatchdog] Re-arming inactivity timer on resume.');
      _inactivityTimer?.cancel();
      final cb = _pendingOnTimeout!;
      _needsRearm = false;
      _inactivityTimer = Timer(inactivityDuration, () {
        cb();
      });
    } else if (_inactivityTimer == null &&
        _pendingOnTimeout != null &&
        !_isHibernating) {
      // Edge: timer was cancelled externally but we still have a pending callback.
      _log.fine(
          '[BrowserWatchdog] Re-scheduling idle timer on resume (no active timer).');
      final cb = _pendingOnTimeout!;
      _inactivityTimer = Timer(inactivityDuration, () {
        cb();
      });
    }
  }

  final Set<String> _pausedByInactivityTabIds = {};

  /// Pauses video/audio elements on [tab].
  void pauseTabMedia(BrowserTab tab) {
    if (tab.isHome || tab.isDisposed) return;
    try {
      _pausedByInactivityTabIds.add(tab.id);
      tab.controller
          ?.evaluateJavascript(
            source:
                "try { document.querySelectorAll('video,audio').forEach(function(m){ if(!m.paused) { m.__pausedByXdm = true; m.pause(); } }); } catch(e){}",
          )
          .catchError((_) => null);
    } catch (e) {
      _log.warning('[Browser] Pause media error: $e');
    }
  }

  /// Resumes media elements on [tab] if they were paused by inactivity.
  void resumeTabMedia(BrowserTab tab) {
    // FIX(B12): resumeTabMedia already removes the id via remove(); this also
    // releases the paused flag so a future hibernate can re-pause cleanly.
    if (!tab.isHome &&
        !tab.isDisposed &&
        _pausedByInactivityTabIds.remove(tab.id)) {
      try {
        tab.controller
            ?.evaluateJavascript(
              source:
                  "try { document.querySelectorAll('video,audio').forEach(function(m){ if(m.__pausedByXdm) { delete m.__pausedByXdm; m.play(); } }); } catch(e){}",
            )
            .catchError((_) => null);
      } catch (e) {
        _log.warning('[Browser] Resume media error: $e');
      }
    }
  }

  /// FIX(B12): Drops [tabId] from the paused set without resuming media.
  /// Called when a tab is closed so stale ids never leak or mis-resume.
  void clearTab(String tabId) {
    _pausedByInactivityTabIds.remove(tabId);
  }

  /// Returns true if [tab] is eligible to be hibernated in the background.
  static bool canHibernateTab(BrowserTab tab, {required bool isActiveTab}) {
    if (isActiveTab) return false;
    if (tab.isHome || tab.isDisposed) return false;
    if (tab.isPlayingAudio || tab.isDownloading) return false;
    return true;
  }

  /// Executes background hibernation cleanup on inactivity timeout or memory pressure.
  void hibernate({
    required bool isMounted,
    required List<BrowserTab> tabs,
    required int currentTabIndex,
    required VoidCallback cancelScanTimers,
    required VoidCallback saveTabs,
  }) {
    if (!isMounted || _isHibernating) return;
    _isHibernating = true;
    _log.warning(
      '[BrowserWatchdog] 5 minutes of inactivity reached. Cleaning up browser services & background tab resources to save RAM and battery.',
    );

    for (var i = 0; i < tabs.length; i++) {
      final tab = tabs[i];
      final isActiveTab = i == currentTabIndex;
      // Never interrupt tabs actively playing background audio or downloading.
      if (tab.isPlayingAudio || tab.isDownloading || tab.isDisposed) {
        continue;
      }
      if (!isActiveTab) {
        pauseTabMedia(tab);
      }
      if (canHibernateTab(tab, isActiveTab: isActiveTab)) {
        try {
          tab.controller
              ?.evaluateJavascript(source: 'try { window.stop(); } catch(e){}')
              .catchError((_) => null);
        } catch (e, st) {
          LoggingService.logger('InactivityWatchdog')
              .warning('Operation failed', e, st);
        }
        tab.isLoading = false;
        tab.isTimedOut = false;
        tab.isSuspended = true;
      }
    }

    cancelScanTimers();
    saveTabs();
  }

  /// Handles AppLifecycleState transitions (resumed vs paused/hidden).
  void handleAppLifecycleState({
    required AppLifecycleState state,
    required List<BrowserTab> tabs,
    required VoidCallback resetInactivityTimer,
  }) {
    if (state == AppLifecycleState.resumed) {
      onResumed();
      resetInactivityTimer();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      for (final tab in tabs) {
        if (!tab.isPlayingAudio && !tab.isDownloading) {
          pauseTabMedia(tab);
        }
      }
    }
  }

  void dispose() {
    _inactivityTimer?.cancel();
    _inactivityTimer = null;
    _pendingOnTimeout = null;
    _needsRearm = false;
    _pausedByInactivityTabIds.clear();
  }
}
