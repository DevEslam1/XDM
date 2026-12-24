import 'dart:io';

import 'package:dmx/features/browser/models/browser_tab.dart';
import 'package:dmx/features/browser/services/ad_blocker_delegate.dart';
import 'package:dmx/features/browser/services/ad_blocker_service.dart';
import 'package:dmx/features/browser/services/adblock_filter_updater.dart';
import 'package:dmx/features/browser/services/custom_adblock_store.dart';
import 'package:dmx/features/browser/services/element_picker_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AdBlockerService service;
  late AdBlockFilterUpdater updater;
  late CustomAdBlockStore customStore;

  Future<void> injectFilters(List<String> lines) async {
    final dir = Directory.systemTemp.createTempSync('adblock_test');
    final file = File('${dir.path}/filters.txt')
      ..writeAsStringSync(lines.join('\n'));
    await updater.parseFilterFile(file, FilterType.ads);
    dir.deleteSync(recursive: true);
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    service = AdBlockerService.instance;
    updater = AdBlockFilterUpdater();
    customStore = CustomAdBlockStore.instance;
    await service.init();
    await Future<void>.delayed(Duration.zero);
  });

  setUp(() async {
    await service.setEnabled(true);
    service.resetStats();
    await customStore.setUseCustomOnly(false);
    for (final host in customStore.hosts.toList()) {
      await customStore.removeHost(host);
    }
    for (final rule in service.customRules.toList()) {
      await service.removeCustomRule(rule);
    }
    for (final domain in updater.userAllowListedDomains.toList()) {
      updater.removeAllowListDomain(domain);
    }
    service.refresh();
  });

  group('AdBlockerService static helpers', () {
    test('extractHostAndPath handles all input shapes and trailing dots', () {
      expect(AdBlockerService.extractHostAndPath(''), ('', ''));
      expect(AdBlockerService.extractHostAndPath('https://EXAMPLE.com./a?b=1'),
          ('example.com', '/a'));
      expect(AdBlockerService.extractHostAndPath('//host.com/path'),
          ('host.com', '/path'));
      expect(AdBlockerService.extractHostAndPath('host.com:8080/x'),
          ('host.com', '/x'));
      expect(AdBlockerService.extractHostAndPath('host.com/x'),
          ('host.com', '/x'));
      expect(AdBlockerService.extractHostAndPath('host.com'), ('host.com', ''));
      expect(AdBlockerService.extractHostAndPath('http://[').$1, 'http');
      expect(AdBlockerService.extractHostAndPath('//[').$1, '');
    });

    test('isLikelyDownloadUrl recognises downloads and ignores pages', () {
      expect(AdBlockerService.isLikelyDownloadUrl(''), isFalse);
      expect(AdBlockerService.isLikelyDownloadUrl('magnet:?xt=urn:btih:x'),
          isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/file.apk'),
          isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/f.zip?x=1'),
          isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/f.zip&x=1'),
          isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/f.zip#frag'),
          isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/dl?file=.zip'),
          isTrue);
      expect(
          AdBlockerService.isLikelyDownloadUrl(
              'https://a.com/x?filename=foo.zip'),
          isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/download/x'),
          isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/downloads/x'),
          isTrue);
      expect(
          AdBlockerService.isLikelyDownloadUrl('https://a.com/dl/x'), isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/getfile?id=1'),
          isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/files/x'),
          isTrue);
      expect(
          AdBlockerService.isLikelyDownloadUrl('https://a.com/download_file'),
          isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/x?download=1'),
          isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/x&download=1'),
          isTrue);
      expect(
          AdBlockerService.isLikelyDownloadUrl(
              'https://a.com/x?action=download'),
          isTrue);
      expect(
          AdBlockerService.isLikelyDownloadUrl('https://a.com/x?dl=1'), isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/x?dl=true'),
          isTrue);
      expect(AdBlockerService.isLikelyDownloadUrl('https://a.com/article'),
          isFalse);
    });

    test('isYoutubePage handles null, empty, spoofed and malformed input', () {
      expect(AdBlockerService.isYoutubePage(null), isFalse);
      expect(AdBlockerService.isYoutubePage(''), isFalse);
      expect(AdBlockerService.isYoutubePage('https://www.youtube.com/watch'),
          isTrue);
      expect(AdBlockerService.isYoutubePage('https://youtu.be/abc'), isTrue);
      expect(AdBlockerService.isYoutubePage('https://notyoutube.com/watch'),
          isFalse);
      expect(AdBlockerService.isYoutubePage('https://example.com'), isFalse);
      expect(AdBlockerService.isYoutubePage('http://['), isFalse);
    });

    test('getRegistrableDomain and isSameSite resolve parent domains', () {
      expect(AdBlockerService.getRegistrableDomain(''), '');
      expect(
          AdBlockerService.getRegistrableDomain('example.com'), 'example.com');
      expect(AdBlockerService.getRegistrableDomain('a.b.example.com'),
          'example.com');
      expect(
          AdBlockerService.getRegistrableDomain('news.bbc.co.uk'), 'bbc.co.uk');
      expect(AdBlockerService.isSameSite('', 'a.com'), isFalse);
      expect(AdBlockerService.isSameSite('a.com', 'a.com'), isTrue);
      expect(AdBlockerService.isSameSite('sub.a.com', 'a.com'), isTrue);
      expect(AdBlockerService.isSameSite('a.com', 'b.com'), isFalse);
    });
  });

  group('AdBlockerService state and listeners', () {
    test('resetStats clears counters and domains', () {
      service.shouldBlockUrl('https://doubleclick.net/ad.js');
      expect(service.blockedCount, greaterThan(0));
      expect(service.blockedDomains, isNotEmpty);

      service.resetStats();
      expect(service.blockedCount, 0);
      expect(service.blockedDomains, isEmpty);
    });

    test('refresh notifies listeners and tolerates throwing listeners', () {
      var notified = 0;
      void good() => notified++;
      service.addListener(good);
      service.addListener(good);
      service.addListener(() => throw Exception('listener boom'));

      service.refresh();
      expect(notified, 1);

      service.removeListener(good);
      service.refresh();
      expect(notified, 1);
    });

    test('blockedCountNotifier mirrors blockedCount', () {
      var observed = -1;
      service.blockedCountNotifier.addListener(() {
        observed = service.blockedCountNotifier.value;
      });
      service.shouldBlockUrl('https://doubleclick.net/ad.js');
      expect(observed, service.blockedCount);
    });

    test('bumpGen and dynamicDomainsJson refresh the payload', () async {
      await customStore.addHosts('dynamic.example.com');
      final first = service.dynamicDomainsJson;
      expect(first, contains('dynamic.example.com'));
      expect(service.dynamicDomainsJson, same(first));

      service.bumpGen();
      final second = service.dynamicDomainsJson;
      expect(second, contains('dynamic.example.com'));
    });
  });

  group('AdBlockerService css/js & scriptlet generation', () {
    test('cssRules, earlyJs and antiDetectJs are empty when disabled',
        () async {
      await service.setEnabled(false);
      expect(service.isEnabled, isFalse);
      expect(service.cssRules, '');
      expect(service.earlyJs, '');
      expect(service.antiDetectJs, '');
      expect(service.scriptletJs, '');
      expect(service.cssRulesForUrl('https://example.com'), '');
      expect(service.scriptletJsForUrl('https://example.com'), '');
      expect(service.contentBlockers, isEmpty);
      await service.setEnabled(true);
    });

    test('cssRules contains selectors, custom rules and protection css',
        () async {
      await service.addCustomRule('#my-ad { display:none }');
      final css = service.cssRules;
      expect(css, contains('.adsbygoogle'));
      expect(css, contains('#my-ad { display:none }'));
      expect(css, isNot(contains('display: revert')));
      expect(css, contains('visibility: visible !important'));
    });

    test('earlyJs and antiDetectJs contain the expected guards', () {
      expect(service.earlyJs, contains('window.open'));
      expect(service.antiDetectJs, contains('window.fetch'));
      expect(service.antiDetectJs, contains('XMLHttpRequest'));
    });

    test('cssRulesForUrl merges safe host cosmetic rules and honours Site Shield',
        () async {
      await injectFilters(['##.ad-banner', '##.download-thing']);
      final css = service.cssRulesForUrl('https://example.com/news');
      expect(css, contains('.ad-banner'));
      expect(css, isNot(contains('.download-thing')));

      // Turning off Site Shield on example.com disables CSS cosmetic hiding there
      updater.addAllowListDomain('example.com');
      expect(service.cssRulesForUrl('https://sub.example.com/news'), isEmpty);
      updater.removeAllowListDomain('example.com');

      expect(service.cssRulesForUrl(''), contains('.adsbygoogle'));
      expect(service.cssRulesForUrl('not-a-url'), contains('.adsbygoogle'));
    });

    test(
        'scriptletJs and scriptletJsForUrl build calls safely and reject prototype pollution',
        () async {
      await injectFilters([
        '##+js(abort-on-property-read, foo.bar)',
        '##+js(aopw, baz)',
        '##+js(abort-on-property-write, qux)',
        '##+js(aopb, quux)',
        '##+js(set-constant, canRunAds, true)',
        '##+js(set-constant, a, false)',
        '##+js(set-constant, b, null)',
        '##+js(set-constant, c, undefined)',
        '##+js(set-constant, d, noopfunc)',
        '##+js(set-constant, e, truefunc)',
        '##+js(set-constant, f, falsefunc)',
        '##+js(set-constant, g, 42)',
        '##+js(set-constant, h, "str")',
        '##+js(set-constant, __proto__.polluted, true)',
        '##+js(set-constant, Object.prototype.bad, true)',
        '##+js(no-settimeout-if, ads)',
        '##+js(no-setinterval-if, /popunder/i)',
        '##+js(addeventlistener-defuser, click, ads)',
        '##+js(json-prune, a b)',
        '##+js(noeval)',
        '##+js(prevent-fetch, /ads/)',
        '##+js(no-xhr-if, /tracker/)',
        'site-only.example##+js(set-constant, siteFlag, true)',
        '##+js(unknown-scriptlet)',
      ]);

      final js = service.scriptletJs;
      expect(js, contains('_xdmAbortOnRead'));
      expect(js, contains('_xdmAbortOnWrite'));
      expect(js, contains('_xdmSetConstant'));
      expect(js, contains('function(){return false;}'));
      expect(js, contains('_xdmNoTimeoutIf'));
      expect(js, contains('_xdmNoIntervalIf'));
      expect(js, contains('_xdmDefuseListener'));
      expect(js, contains('_xdmJsonPrune'));
      expect(js, contains('_xdmNoEval'));
      expect(js, contains('_xdmPreventFetch'));
      expect(js, contains('_xdmPreventXhr'));
      expect(js, isNot(contains('__proto__.polluted')));
      expect(js, isNot(contains('Object.prototype.bad')));

      // Site-scoped scriptlet executes on matching host, not on unrelated hosts
      final siteJs =
          service.scriptletJsForUrl('https://sub.site-only.example/page');
      expect(siteJs, contains('siteFlag'));
      final otherJs = service.scriptletJsForUrl('https://unrelated.example/');
      expect(otherJs, isNot(contains('siteFlag')));
    });
  });

  group('AdBlockerService pattern matching & ReDoS guard', () {
    test('matchesPatternCached short-circuits on recorded blocked domains', () {
      service.shouldBlockUrl('https://doubleclick.net/ad.js');
      expect(
        service.matchesPatternCached('https://doubleclick.net/ad.js', const []),
        isTrue,
      );
    });

    test('matchesPatternCached rejects unsafe ReDoS and invalid patterns', () {
      expect(
          service.matchesPatternCached('https://a.com', ['a' * 201]), isFalse);
      expect(
          service.matchesPatternCached('https://a.com', ['*' * 11]), isFalse);
      expect(
          service.matchesPatternCached('https://a.com', [r'(a+)+$']), isFalse);
      expect(
          service.matchesPatternCached('https://a.com', [r'(a+){2,}']), isFalse);
      expect(
          service.matchesPatternCached('https://a.com', [r'.*.*foo']), isFalse);
      expect(service.matchesPatternCached('https://a.com', ['[']), isFalse);
    });

    test('matchesPatternCached matches and caches valid patterns', () {
      const url = 'https://example.com/adserver/track';
      expect(service.matchesPatternCached(url, ['.*adserver.*']), isTrue);
      expect(service.matchesPatternCached(url, ['.*adserver.*']), isTrue);
      expect(service.matchesPatternCached(url, ['.*nomatch.*']), isFalse);
    });

    test('compiled pattern cache evicts cleanly without ConcurrentModificationError',
        () {
      const url = 'https://example.com/page';
      for (var i = 0; i < 650; i++) {
        expect(
          () => service.matchesPatternCached(url, ['nomatch_p$i']),
          returnsNormally,
        );
      }
      expect(service.matchesPatternCached(url, ['.*page.*']), isTrue);
    });
  });

  group('AdBlockerService & AdBlockerDelegate Site Shield contract (#12)', () {
    test('isUserAllowListed distinguishes user Site Shield from filter @@ rules',
        () async {
      await injectFilters(['@@||filter-excepted.example^']);
      expect(service.isAllowListed('filter-excepted.example'), isTrue);
      expect(service.isUserAllowListed('filter-excepted.example'), isFalse);

      updater.addAllowListDomain('https://User-Site.com:8443/path');
      expect(service.isUserAllowListed('user-site.com'), isTrue);
      expect(service.isUserAllowListed('https://sub.user-site.com/a'), isTrue);

      // Subresources on a user-allowlisted pageUrl must NOT be blocked
      final delegate = AdBlockerDelegate(service: service);
      expect(
        delegate.shouldBlock(
          'https://doubleclick.net/ad.js',
          pageUrl: 'https://sub.user-site.com/watch',
        ),
        isFalse,
      );
      expect(
        delegate.shouldBlock(
          'https://doubleclick.net/ad.js',
          pageUrl: 'https://normal-site.com/watch',
        ),
        isTrue,
      );

      //Delegate injection methods safely no-op on null controller / allowlisted tab
      final tab = BrowserTab(
        id: 't1',
        url: 'https://user-site.com',
        title: 'User Site',
      );
      expect(() => delegate.injectAntiDetect(tab), returnsNormally);
      expect(() => delegate.injectEarly(tab), returnsNormally);
      expect(() => delegate.injectInto(tab), returnsNormally);

      updater.removeAllowListDomain('user-site.com');
      expect(service.isUserAllowListed('user-site.com'), isFalse);
    });
  });

  group('ElementPickerService safety & mobile HUD (#17)', () {
    test('rejects bare HTML tags and root containers to prevent page nuking',
        () {
      for (final unsafe in [
        'body',
        'html',
        'div',
        'span',
        'main',
        'section',
        'iframe',
        '*',
        '#app',
        '#root',
        '#__next',
      ]) {
        expect(ElementPickerService.sanitizeSelector(unsafe), isEmpty);
        expect(ElementPickerService.blockRule(unsafe), isEmpty);
      }

      expect(
        ElementPickerService.blockRule('div.ad-slot > iframe[src*="ads"]'),
        'div.ad-slot > iframe[src*="ads"] { display: none !important; }',
      );
      expect(ElementPickerService.cancelScript,
          contains('window.__xdmPickerCleanup'));
      expect(ElementPickerService.pickerScript, contains('elementsFromPoint'));
      expect(ElementPickerService.pickerScript, contains('position:fixed'));
    });
  });

  group('AdBlockerService custom rules & shouldBlockUrl', () {
    test('add and remove custom rules with validation', () async {
      await service.addCustomRule('   ');
      expect(service.customRules, isEmpty);

      await service.addCustomRule('#ad { display:none }');
      await service.addCustomRule('#ad { display:none }');
      expect(service.customRules.length, 1);

      await service.removeCustomRule('#does-not-exist');
      expect(service.customRules.length, 1);

      await service.removeCustomRule('#ad { display:none }');
      expect(service.customRules, isEmpty);
    });

    test('custom-only mode blocks only custom hosts', () async {
      await customStore.addHosts('custom-ad.com');
      await customStore.setUseCustomOnly(true);
      service.refresh();

      expect(service.shouldBlockUrl('https://custom-ad.com/x'), isTrue);
      expect(service.shouldBlockUrl('https://doubleclick.net/x'), isFalse);
      expect(service.shouldBlockUrl('https://unknown.com/x'), isFalse);

      await customStore.setUseCustomOnly(false);
      service.refresh();
    });

    test('never blocks download urls', () {
      expect(service.shouldBlockUrl('https://example.com/file.apk'), isFalse);
      expect(service.shouldBlockUrl('https://example.com/file.zip'), isFalse);
    });

    test('blocks dedicated ad networks, scoped domain rules, and url paths',
        () async {
      await injectFilters([
        '/adserver/track',
        r'||scoped-tracker.org^$domain=news.site.org',
      ]);
      expect(service.shouldBlockUrl('https://doubleclick.net/ad.js'), isTrue);
      expect(
        service.shouldBlockUrl('https://example.com/adserver/track'),
        isTrue,
      );
      expect(
        service.shouldBlockUrl(
          'https://scoped-tracker.org/p.js',
          pageUrl: 'https://sub.news.site.org/article',
        ),
        isTrue,
      );
      expect(
        service.shouldBlockUrl(
          'https://scoped-tracker.org/p.js',
          pageUrl: 'https://other.site.org/article',
        ),
        isFalse,
      );
    });

    test('recordBlockedRequest tracks hosts and caps the set', () {
      service.resetStats();
      service.recordBlockedRequest('https://tracker.example.com/pixel');
      expect(service.blockedDomains, contains('tracker.example.com'));

      for (var i = 0; i < 1005; i++) {
        service.recordBlockedRequest('https://host$i.example.com/x');
      }
      expect(service.blockedDomains.length, lessThanOrEqualTo(1000));
      expect(service.blockedCount, greaterThanOrEqualTo(1005));
    });
  });
}
