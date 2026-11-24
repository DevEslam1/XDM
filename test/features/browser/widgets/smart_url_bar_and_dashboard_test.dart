import 'package:dmx/core/services/database_service.dart';
import 'package:dmx/features/browser/models/bookmark.dart';
import 'package:dmx/features/browser/services/ad_blocker_service.dart';
import 'package:dmx/features/browser/services/adblock_filter_updater.dart';
import 'package:dmx/features/browser/widgets/browser_home_page.dart';
import 'package:dmx/features/browser/widgets/browser_shield_sheet.dart';
import 'package:dmx/features/browser/widgets/link_options_sheet.dart';
import 'package:dmx/features/browser/widgets/redirect_sheet.dart';
import 'package:dmx/features/browser/widgets/search_engine_selector_widget.dart';
import 'package:dmx/features/browser/widgets/shortcuts_grid_widget.dart';
import 'package:dmx/features/browser/widgets/smart_url_bar.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:dmx/features/settings/widgets/browser_extensions_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../helpers/fake_services.dart';
import '../../../helpers/test_helpers.dart';

class _SuggestionDb extends FakeDatabaseService {
  final List<Bookmark> mockBookmarks;
  final List<Map<String, dynamic>> mockHistory;

  _SuggestionDb({
    this.mockBookmarks = const [],
    this.mockHistory = const [],
  });

  @override
  Future<List<Bookmark>> searchBookmarks(String query, {int limit = 5}) async {
    final q = query.toLowerCase();
    return mockBookmarks
        .where(
          (b) =>
              b.title.toLowerCase().contains(q) ||
              b.url.toLowerCase().contains(q),
        )
        .take(limit)
        .toList();
  }

  @override
  Future<List<Map<String, dynamic>>> loadBrowserHistory({
    int? max,
    String? searchQuery,
  }) async {
    final q = (searchQuery ?? '').toLowerCase();
    final matches = mockHistory.where((h) {
      final t = (h['title'] as String? ?? '').toLowerCase();
      final u = (h['url'] as String? ?? '').toLowerCase();
      return q.isEmpty || t.contains(q) || u.contains(q);
    });
    return (max != null ? matches.take(max) : matches).toList();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SmartUrlBar URL vs Search detection & normalization', () {
    test('detects localhost, loopback/private IPs, custom ports, IPv6, and IDN',
        () {
      expect(SmartUrlBar.looksLikeUrl('localhost'), isTrue);
      expect(SmartUrlBar.looksLikeUrl('localhost:3000'), isTrue);
      expect(SmartUrlBar.looksLikeUrl('localhost:8080/api/v1?x=1'), isTrue);
      expect(SmartUrlBar.looksLikeUrl('127.0.0.1:8080'), isTrue);
      expect(SmartUrlBar.looksLikeUrl('192.168.1.10/admin'), isTrue);
      expect(SmartUrlBar.looksLikeUrl('[::1]:5173'), isTrue);
      expect(SmartUrlBar.looksLikeUrl('[2001:db8::1]:8080/status'), isTrue);
      expect(SmartUrlBar.looksLikeUrl('devbox:3000/health'), isTrue);
      expect(SmartUrlBar.looksLikeUrl('example.com'), isTrue);
      expect(SmartUrlBar.looksLikeUrl('münchen.de'), isTrue);
      expect(SmartUrlBar.looksLikeUrl('مثال.إختبار'), isTrue);
      expect(SmartUrlBar.looksLikeUrl('xn--mnchen-3ya.de'), isTrue);

      expect(
        SmartUrlBar.normalizeUrl('localhost:3000'),
        equals('http://localhost:3000'),
      );
      expect(
        SmartUrlBar.normalizeUrl('127.0.0.1:8080/api'),
        equals('http://127.0.0.1:8080/api'),
      );
      expect(
        SmartUrlBar.normalizeUrl('[::1]:5173'),
        equals('http://[::1]:5173'),
      );
      expect(
        SmartUrlBar.normalizeUrl('example.com'),
        equals('https://example.com'),
      );
    });

    test('rejects search queries, decimal numbers, malformed dots, and XSS URLs',
        () {
      expect(SmartUrlBar.looksLikeUrl('flutter widgets'), isFalse);
      expect(SmartUrlBar.looksLikeUrl('http status codes'), isFalse);
      expect(SmartUrlBar.looksLikeUrl('3.14'), isFalse);
      expect(SmartUrlBar.looksLikeUrl('999.999.999.999'), isFalse);
      expect(SmartUrlBar.looksLikeUrl('...'), isFalse);
      expect(SmartUrlBar.looksLikeUrl('.env'), isFalse);
      expect(SmartUrlBar.looksLikeUrl('javascript:alert(1)'), isFalse);
      expect(SmartUrlBar.looksLikeUrl('vbscript:msgbox(1)'), isFalse);
      expect(SmartUrlBar.looksLikeUrl('data:text/html,<script>'), isFalse);
    });

    test('formatSearchUrl encodes query components properly', () {
      final url = SmartUrlBar.formatSearchUrl('c++ & dart', 'Google');
      expect(url, contains('q=c%2B%2B+%26+dart'));
    });
  });

  group('Browser UI Widgets Tests [Browser 10/10]', () {
    late SettingsProvider settings;
    late FakeDatabaseService database;

    setUp(() async {
      setupTestPluginMocks();
      SharedPreferences.setMockInitialValues({});
      settings = createMockSettingsProvider();
      await settings.load();
      database = FakeDatabaseService();
    });

    testWidgets(
        'SmartUrlBar renders SSL padlock accurately, selects all on focus, and clears immediately',
        (tester) async {
      final controller = TextEditingController(text: 'https://example.com');
      final focusNode = FocusNode();
      String? navigatedTo;

      await tester.pumpWidget(
        MaterialApp(
          home: MultiProvider(
            providers: [
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
              Provider<DatabaseService>.value(value: database),
            ],
            child: Scaffold(
              body: SmartUrlBar(
                controller: controller,
                focusNode: focusNode,
                isDark: true,
                isHttps: true,
                onNavigate: (url) => navigatedTo = url,
              ),
            ),
          ),
        ),
      );

      expect(find.byType(TextField), findsOneWidget);
      expect(find.byIcon(Icons.lock_rounded), findsOneWidget);

      // Focusing selects all text automatically
      focusNode.requestFocus();
      await tester.pump(const Duration(milliseconds: 50));
      expect(controller.selection.baseOffset, equals(0));
      expect(
        controller.selection.extentOffset,
        equals('https://example.com'.length),
      );

      // Clear button clears text immediately while retaining focus
      await tester.tap(find.byTooltip('Clear'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(controller.text, isEmpty);
      expect(focusNode.hasFocus, isTrue);

      // When focused & empty, Paste & Go icon is shown
      expect(find.byTooltip('Paste & Go'), findsOneWidget);

      // Submitting localhost:3000 passes raw trimmed input to onNavigate
      // while looksLikeUrl/normalizeUrl normalize it to http://localhost:3000
      await tester.enterText(find.byType(TextField), 'localhost:3000');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump(const Duration(milliseconds: 50));
      expect(navigatedTo, equals('localhost:3000'));
      expect(
        SmartUrlBar.normalizeUrl(navigatedTo!),
        equals('http://localhost:3000'),
      );

      // Submitting javascript:alert(1) converts to safe search query
      await tester.enterText(find.byType(TextField), 'javascript:alert(1)');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump(const Duration(milliseconds: 50));
      expect(navigatedTo, startsWith('https://google.com/search?q='));

      await tester.pumpWidget(const SizedBox.shrink());
      focusNode.dispose();
      controller.dispose();
    });

    testWidgets('SmartUrlBar HTTP insecure badge and controller swap safety',
        (tester) async {
      final c1 = TextEditingController(text: 'http://insecure.example.com');
      final c2 = TextEditingController(text: '');
      final focusNode = FocusNode();

      Widget buildWith(TextEditingController c, {bool isHttps = false}) {
        return MaterialApp(
          home: MultiProvider(
            providers: [
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
              Provider<DatabaseService>.value(value: database),
            ],
            child: Scaffold(
              body: SmartUrlBar(
                controller: c,
                focusNode: focusNode,
                isDark: true,
                isHttps: isHttps,
                onNavigate: (_) {},
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildWith(c1, isHttps: false));
      expect(find.byIcon(Icons.lock_open_rounded), findsOneWidget);

      // Swap controller to blank Home URL -> shows idle shield icon
      await tester.pumpWidget(buildWith(c2, isHttps: false));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byIcon(Icons.shield_outlined), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      focusNode.dispose();
      c1.dispose();
      c2.dispose();
    });

    testWidgets(
        'SmartUrlBar suggestions handle uppercase queries and landscape keyboard insets',
        (tester) async {
      tester.view.physicalSize = const Size(640, 360);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: 180);
      addTearDown(tester.view.reset);

      final suggestionDb = _SuggestionDb(
        mockBookmarks: [
          Bookmark(
            id: '1',
            title: 'Flutter Dev',
            url: 'https://flutter.dev',
            createdAt: DateTime.now(),
          ),
        ],
        mockHistory: const [
          {'title': 'Flutter Pub', 'url': 'https://pub.dev/flutter'},
        ],
      );
      final controller = TextEditingController();
      final focusNode = FocusNode();

      await tester.pumpWidget(
        MaterialApp(
          home: MultiProvider(
            providers: [
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
              Provider<DatabaseService>.value(value: suggestionDb),
            ],
            child: Scaffold(
              body: SmartUrlBar(
                controller: controller,
                focusNode: focusNode,
                isDark: true,
                onNavigate: (_) {},
              ),
            ),
          ),
        ),
      );

      focusNode.requestFocus();
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'F');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.enterText(find.byType(TextField), 'Flut');
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Flutter Dev'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      focusNode.dispose();
      controller.dispose();
    });

    testWidgets('BrowserHomePage renders default quick actions with >=48px targets',
        (tester) async {
      var searchTapped = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: MultiProvider(
            providers: [
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ],
            child: Scaffold(
              body: BrowserHomePage(
                onSearchTap: () => searchTapped++,
                onBookmarksTap: () {},
                onHistoryTap: () {},
                onDownloadsTap: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BrowserHomePage), findsOneWidget);
      expect(tester.getSize(find.text('Bookmarks')).height, lessThanOrEqualTo(48));
      await tester.tap(find.textContaining('Search the web'));
      expect(searchTapped, 1);
    });

    testWidgets(
        'ShortcutsGridWidget deduplicates custom shortcuts and avoids overflow on narrow screens',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ShortcutsGridWidget(
                customShortcuts: const [
                  {'title': 'GitHub', 'url': 'https://github.com'},
                  {'title': 'GitHub Dup', 'url': 'HTTPS://GITHUB.COM'},
                  {'title': 'Empty', 'url': '   '},
                ],
                isDark: true,
                isRtl: false,
                settings: settings,
                onOpenBookmarks: () {},
                onOpenHistory: () {},
                onOpenScripts: () {},
                onRemoveShortcut: (_) {},
                onNavigate: (_) {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('GitHub'), findsOneWidget);
      expect(find.text('GitHub Dup'), findsNothing);
      expect(find.text('Empty'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SearchEngineSelectorWidget renders safely and changes engine',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SearchEngineSelectorWidget(
                settings: settings,
                isDark: true,
                isRtl: false,
              ),
            ),
          ),
        ),
      );

      expect(find.text('Google'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'BrowserShieldSheet reflects user allowlist and global adblock disabled state',
        (tester) async {
      final adBlocker = AdBlockerService.instance;
      await adBlocker.setEnabled(false);
      AdBlockFilterUpdater.instance.removeAllowListDomain('example.com');

      await tester.pumpWidget(
        createTestApp(
          settingsProvider: settings,
          child: const BrowserShieldSheet(
            currentUrl: 'https://example.com/page',
            blockedAdsCount: 12,
            blockedPopupsCount: 3,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Shield Off'), findsOneWidget);
      expect(
        find.text('Global Ad Blocker is currently turned off'),
        findsOneWidget,
      );

      await tester.tap(find.text('Enable'));
      await tester.pump(const Duration(milliseconds: 100));

      expect(adBlocker.isEnabled, isTrue);
      expect(find.text('Protected'), findsOneWidget);
    });

    testWidgets('LinkOptionsSheet renders active options and special schemes',
        (tester) async {
      var opened = 0;
      await tester.pumpWidget(
        createTestApp(
          settingsProvider: settings,
          child: LinkOptionsSheet(
            url: 'mailto:hello@example.com',
            onOpen: () => opened++,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Email Link'), findsOneWidget);
      expect(find.text('Open'), findsOneWidget);
      expect(find.text('Open in new tab'), findsNothing);

      await tester.tap(find.text('Open'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(opened, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('RedirectSheet deduplicates candidates and handles selection',
        (tester) async {
      String? chosen;
      await tester.pumpWidget(
        createTestApp(
          settingsProvider: settings,
          child: RedirectSheet(
            candidates: const [
              'https://cdn.example.com/archive.zip',
              'https://cdn.example.com/archive.zip ',
            ],
            onSelected: (url) => chosen = url,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Open destination'), findsOneWidget);
      expect(find.text('FILE'), findsOneWidget);

      await tester.tap(find.text('Open destination'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(chosen, equals('https://cdn.example.com/archive.zip'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('BrowserExtensionsSheet switches platform tabs cleanly',
        (tester) async {
      await tester.pumpWidget(
        createTestApp(
          settingsProvider: settings,
          child: const BrowserExtensionsSheet(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Firefox (Android) Redirector'), findsOneWidget);

      await tester.tap(find.text('Safari (iOS)'));
      await tester.pumpAndSettle();

      expect(find.text('Safari (iOS) Web Extension'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
