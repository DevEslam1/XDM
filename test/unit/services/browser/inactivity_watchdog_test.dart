import 'package:dmx/features/browser/models/browser_tab.dart';
import 'package:dmx/features/browser/services/inactivity_watchdog.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';

class _TrackingController implements InAppWebViewController {
  final List<String> evaluatedScripts = [];

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    evaluatedScripts.add(source);
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('InactivityWatchdog Tests [Browser 10/10]', () {
    test('resetTimer disarms when unmounted and re-arms on onResumed', () {
      fakeAsync((async) {
        final watchdog = InactivityWatchdog();
        var fired = 0;

        watchdog.resetTimer(isMounted: false, onTimeout: () => fired++);
        expect(watchdog.needsRearm, isTrue);
        async.elapse(const Duration(minutes: 6));
        expect(fired, 0);

        watchdog.onResumed();
        expect(watchdog.needsRearm, isFalse);
        async.elapse(const Duration(minutes: 5, seconds: 1));
        expect(fired, 1);
        watchdog.dispose();
      });
    });

    test(
        'hibernate suspends idle background tabs and skips active, audio, downloading, and home tabs',
        () {
      final watchdog = InactivityWatchdog();
      final activeCtrl = _TrackingController();
      final idleCtrl = _TrackingController();
      final audioCtrl = _TrackingController();
      final dlCtrl = _TrackingController();

      final activeTab = BrowserTab(
          id: 'active', url: 'https://active.com', controller: activeCtrl);
      final idleTab = BrowserTab(
          id: 'idle',
          url: 'https://idle.com',
          isLoading: true,
          controller: idleCtrl);
      final audioTab = BrowserTab(
        id: 'audio',
        url: 'https://music.com',
        isPlayingAudio: true,
        controller: audioCtrl,
      );
      final dlTab = BrowserTab(
        id: 'dl',
        url: 'https://dl.com',
        isDownloading: true,
        controller: dlCtrl,
      );
      final homeTab = BrowserTab(id: 'home', url: '');

      var cancelledScans = false;
      var savedTabs = false;

      watchdog.hibernate(
        isMounted: true,
        tabs: [activeTab, idleTab, audioTab, dlTab, homeTab],
        currentTabIndex: 0,
        cancelScanTimers: () => cancelledScans = true,
        saveTabs: () => savedTabs = true,
      );

      expect(watchdog.isHibernating, isTrue);
      expect(cancelledScans, isTrue);
      expect(savedTabs, isTrue);

      expect(activeTab.isSuspended, isFalse);
      expect(idleTab.isSuspended, isTrue);
      expect(idleTab.isLoading, isFalse);
      expect(audioTab.isSuspended, isFalse);
      expect(audioCtrl.evaluatedScripts, isEmpty);
      expect(dlTab.isSuspended, isFalse);
      expect(dlCtrl.evaluatedScripts, isEmpty);
      expect(homeTab.isSuspended, isFalse);

      watchdog.dispose();
    });

    test(
        'handleAppLifecycleState ignores transient inactive and pauses only non-audio tabs on paused',
        () {
      final watchdog = InactivityWatchdog();
      final normalCtrl = _TrackingController();
      final audioCtrl = _TrackingController();

      final normalTab =
          BrowserTab(id: 't1', url: 'https://v.com', controller: normalCtrl);
      final audioTab = BrowserTab(
        id: 't2',
        url: 'https://radio.com',
        isPlayingAudio: true,
        controller: audioCtrl,
      );

      watchdog.handleAppLifecycleState(
        state: AppLifecycleState.inactive,
        tabs: [normalTab, audioTab],
        resetInactivityTimer: () {},
      );
      expect(normalCtrl.evaluatedScripts, isEmpty);

      watchdog.handleAppLifecycleState(
        state: AppLifecycleState.paused,
        tabs: [normalTab, audioTab],
        resetInactivityTimer: () {},
      );
      expect(normalCtrl.evaluatedScripts, isNotEmpty);
      expect(audioCtrl.evaluatedScripts, isEmpty);

      watchdog.resumeTabMedia(normalTab);
      expect(normalCtrl.evaluatedScripts.length, 2);
      watchdog.dispose();
    });

    test('clearTab safely handles un-tracked or tracked tab IDs', () {
      final watchdog = InactivityWatchdog();
      expect(() => watchdog.clearTab('tab_non_existent'), returnsNormally);
      watchdog.dispose();
    });
  });
}
