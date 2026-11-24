import 'package:dmx/features/browser/models/browser_tab.dart';
import 'package:dmx/features/browser/screens/browser_screen.dart';
import 'package:dmx/features/browser/services/element_picker_service.dart';
import 'package:dmx/features/browser/services/site_settings_store.dart';
import 'package:dmx/features/browser/services/tab_manager.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_services.dart';
import '../../helpers/test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    setupTestPluginMocks();
    SharedPreferences.setMockInitialValues({});
  });

  group('Browser Functional Fixes Unit Tests', () {
    test(
        'BrowserTab and BrowserTabWebViewState onFindResultReceived callback wires cleanly',
        () {
      final tab = BrowserTab(id: 'tab-find', url: 'https://example.com');
      int tabOrdinal = -1;
      int tabTotal = -1;
      bool tabDone = false;

      tab.onFindResultReceived = (ordinal, total, isDone) {
        tabOrdinal = ordinal;
        tabTotal = total;
        tabDone = isDone;
      };

      expect(tab.onFindResultReceived, isNotNull);
      tab.onFindResultReceived!(4, 10, true);

      expect(tabOrdinal, equals(4));
      expect(tabTotal, equals(10));
      expect(tabDone, isTrue);

      tab.dispose();
    });

    test('TabManager ChangeNotifier dispatches notifications on mutations', () {
      final settings = SettingsProvider();
      final database = FakeDatabaseService();

      int notificationsCount = 0;
      final tabManager = TabManager(
        isActive: () => true,
        createTab: ({
          String initialUrl = 'about:blank',
          bool isIncognito = false,
          String? id,
          bool autoLoad = true,
          TabOrigin origin = TabOrigin.userDirect,
        }) =>
            BrowserTab(
          id: id ?? 'test-${DateTime.now().microsecondsSinceEpoch}',
          url: initialUrl,
          isIncognito: isIncognito,
          origin: origin,
        ),
        resolveDatabase: () => database,
        fallbackTitle: () => 'New Tab',
        cleanupTabState: (_) {},
        syncUrlController: () {},
        updateNavState: () {},
        settingsProvider: settings,
      );

      tabManager.addListener(() {
        notificationsCount++;
      });

      tabManager.openInNewTab('https://flutter.dev', switchToTab: true);
      expect(notificationsCount, greaterThan(0));

      final prevCount = notificationsCount;
      tabManager.openInNewTab('https://dart.dev', switchToTab: true);
      expect(notificationsCount, greaterThan(prevCount));

      final prevCount2 = notificationsCount;
      tabManager.switchToTab(0);
      expect(notificationsCount, greaterThan(prevCount2));

      final prevCount3 = notificationsCount;
      tabManager.closeTab(tabManager.tabs.last.id);
      expect(notificationsCount, greaterThan(prevCount3));

      tabManager.dispose();
    });

    test('BrowserTab incognito tab properties prevent accidental state leakage',
        () {
      final incognitoTab = BrowserTab(
        id: 'incog-1',
        url: 'https://secret.example.com',
        isIncognito: true,
      );

      expect(incognitoTab.isIncognito, isTrue);
      expect(incognitoTab.identity.isIncognito, isTrue);

      final regularTab = BrowserTab(
        id: 'reg-1',
        url: 'https://public.example.com',
        isIncognito: false,
      );

      expect(regularTab.isIncognito, isFalse);
      expect(regularTab.identity.isIncognito, isFalse);

      incognitoTab.dispose();
      regularTab.dispose();
    });

    test('BrowserJsMessage preserves exact channel payload', () {
      const msg = BrowserJsMessage(message: '{"action":"cancel"}');
      expect(msg.message, '{"action":"cancel"}');
    });

    test('Disposed BrowserTab ignores late WebView state mutations safely', () {
      final tab = BrowserTab(id: 'disp-1', url: 'https://example.com');
      tab.dispose();
      expect(tab.isDisposed, isTrue);

      // Late callbacks after tab close must not throw assertion errors
      expect(() {
        tab.progress = 0.75;
        tab.isLoading = true;
        tab.canGoBack = true;
        tab.canGoForward = true;
        tab.hasError = true;
        tab.errorDescription = 'ERR_CONNECTION_RESET';
        tab.isTimedOut = true;
        tab.updateUrl('https://other.example.com');
      }, returnsNormally);
    });

    test(
        'Active audio and downloading tabs are protected from background ad eviction',
        () {
      final settings = SettingsProvider();
      final database = FakeDatabaseService();
      final tabManager = TabManager(
        isActive: () => true,
        createTab: ({
          String initialUrl = 'about:blank',
          bool isIncognito = false,
          String? id,
          bool autoLoad = true,
          TabOrigin origin = TabOrigin.userDirect,
        }) =>
            BrowserTab(
          id: id ?? 'tab-${DateTime.now().microsecondsSinceEpoch}',
          url: initialUrl,
          isIncognito: isIncognito,
          origin: origin,
        ),
        resolveDatabase: () => database,
        fallbackTitle: () => 'New Tab',
        cleanupTabState: (_) {},
        syncUrlController: () {},
        updateNavState: () {},
        settingsProvider: settings,
      );

      final userTab =
          BrowserTab(id: 'user-1', url: 'https://example.com', isHome: false);
      final audioAdTab = BrowserTab(
        id: 'ad-audio',
        url: 'https://radio.example.com',
        origin: TabOrigin.adOrPopup,
      )..isPlayingAudio = true;
      final dlAdTab = BrowserTab(
        id: 'ad-dl',
        url: 'https://cdn.example.com/file.zip',
        origin: TabOrigin.adOrPopup,
      )..isDownloading = true;

      tabManager.addTab(audioAdTab, switchToTab: false);
      tabManager.addTab(dlAdTab, switchToTab: false);
      tabManager.addTab(userTab, switchToTab: true);

      tabManager.evictInactiveTabs(keepRecentCount: 1);
      expect(audioAdTab.isSuspended, isFalse);
      expect(dlAdTab.isSuspended, isFalse);

      tabManager.dispose();
    });

    test(
        'ElementPickerService cancelScript and per-host SiteSettingsStore customCss integrate cleanly',
        () async {
      expect(ElementPickerService.cancelScript, isNotEmpty);
      final cssRule = ElementPickerService.blockRule('.ad-banner');
      expect(cssRule, contains('.ad-banner'));

      final store = SiteSettingsStore();
      await store.updateForHost(
        'news.example.com',
        SiteSettings(customCss: [cssRule]),
      );
      final loaded = await store.getForHost('news.example.com');
      expect(loaded.customCss, contains(cssRule));
    });
  });
}
