import 'package:dmx/features/browser/services/adblock_filter_updater.dart';
import 'package:dmx/features/browser/services/filter_line_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FilterLineParser Tests', () {
    test('Parses network blocking ABP domain rules', () {
      final lines = ['||doubleclick.net^', '||ads.google.com^'];
      final res = FilterLineParser.parse(lines, FilterType.ads);

      expect(res.blocked.contains('doubleclick.net'), isTrue);
      expect(res.blocked.contains('ads.google.com'), isTrue);
    });

    test('Parses global exception rules without over-whitelisting scoped ones',
        () {
      final lines = [
        '@@||whitelist.com^',
        r'@@||doubleclick.net^$domain=news.example.com',
        '@@||adnxs.com^/safe-pixel.gif',
        r'@@||publisher.org^$elemhide',
        r'@@||tracker.net^$image',
      ];
      final res = FilterLineParser.parse(lines, FilterType.ads);

      expect(res.excepted, contains('whitelist.com'));
      // Scoped or partial exceptions must NOT globally whitelist ad networks!
      expect(res.excepted, isNot(contains('doubleclick.net')));
      expect(res.excepted, isNot(contains('adnxs.com')));
      expect(res.excepted, isNot(contains('publisher.org')));
      expect(res.excepted, isNot(contains('tracker.net')));
      expect(
        res.domainScopedExceptions['news.example.com'],
        contains('doubleclick.net'),
      );
      expect(res.elemhideExemptDomains, contains('publisher.org'));
    });

    test('Respects \$domain=, \$badfilter, \$~third-party and \$popup on blocks',
        () {
      final lines = [
        r'||scoped-ad.net^$domain=blog.example.com|forum.example.com',
        r'||negated-ad.net^$domain=~trusted.example.com',
        '||revoked.net^',
        r'||revoked.net^$badfilter',
        r'||firstparty-only.net^$~third-party',
        r'||popup-host.net^$popup,third-party',
        '||github.com^',
        '0.0.0.0 0.0.0.0 localhost ad-tracker.io',
      ];
      final res = FilterLineParser.parse(lines, FilterType.ads);

      expect(res.blocked, isNot(contains('scoped-ad.net')));
      expect(
        res.domainScopedBlocks['blog.example.com'],
        contains('scoped-ad.net'),
      );
      expect(
        res.domainScopedBlocks['forum.example.com'],
        contains('scoped-ad.net'),
      );

      expect(res.blocked, contains('negated-ad.net'));
      expect(
        res.domainScopedExceptions['trusted.example.com'],
        contains('negated-ad.net'),
      );

      expect(res.blocked, isNot(contains('revoked.net')));
      expect(res.blocked, isNot(contains('firstparty-only.net')));
      expect(res.blocked, isNot(contains('popup-host.net')));
      expect(res.blocked, isNot(contains('github.com')));
      expect(res.blocked, isNot(contains('0.0.0.0')));
      expect(res.blocked, isNot(contains('localhost')));
      expect(res.blocked, contains('ad-tracker.io'));
    });

    test('Parses cosmetic rules and filters procedural / invalid CSS selectors',
        () {
      final lines = [
        'example.com##.ad-banner',
        '##.global-ad',
        'example.com##div:has-text(/Sponsored/)',
        'example.com##div:-abp-has(.sponsor)',
        'example.com##.ad:style(height: 0px !important)',
        'example.com#?#.extended-ad',
        r'example.com#$#.injected { color: red; }',
        '##body',
        '##*',
        '##.broken{color:red}',
      ];
      final res = FilterLineParser.parse(lines, FilterType.ads);

      expect(
          res.siteCosmeticRules['example.com']?.contains('.ad-banner'), isTrue);
      expect(res.cosmeticRules.contains('.global-ad'), isTrue);

      // Procedural and breakout selectors must never pollute CSS rules
      expect(res.siteCosmeticRules['example.com'], hasLength(1));
      expect(res.cosmeticRules, hasLength(1));
    });

    test(
        'Separates site scriptlet rules from CSS cosmetic rules and handles #@#+js (B27)',
        () {
      final lines = [
        'example.com##+js(set-constant, canRunAds, true)',
        '~allow.example.com##+js(noeval)',
        '##+js(abort-on-property-read, I10c)',
        'sub.example.com#@#+js(set-constant, canRunAds, true)',
      ];
      final res = FilterLineParser.parse(lines, FilterType.ads);

      // Scriptlets go into siteScriptletRules, NEVER siteCosmeticRules!
      expect(
        res.siteScriptletRules['example.com']
            ?.contains('set-constant, canRunAds, true'),
        isTrue,
      );
      expect(res.siteCosmeticRules['example.com'], isNull);
      expect(
        res.scriptletRules.contains('abort-on-property-read, I10c'),
        isTrue,
      );
      expect(res.scriptletRules.contains('noeval'), isTrue);
      expect(res.scriptletExceptions['allow.example.com'], contains('noeval'));
      expect(
        res.scriptletExceptions['sub.example.com'],
        contains('set-constant, canRunAds, true'),
      );
    });

    test('Quote-aware parentheses balance validator', () {
      expect(FilterLineParser.areParensBalanced('##+js(set, a, (b))'), isTrue);
      expect(
          FilterLineParser.areParensBalanced('##+js(set, a, "(unclosed")'),
          isTrue);
      expect(FilterLineParser.areParensBalanced('##+js(set, a, (b)'), isFalse);
      expect(FilterLineParser.areParensBalanced(')('), isFalse);
    });

    test('Ignores comment lines and metadata', () {
      final lines = [
        '! This is a comment',
        '[Adblock Plus 2.0]',
        '# Comment line'
      ];
      final res = FilterLineParser.parse(lines, FilterType.ads);

      expect(res.blocked.isEmpty, isTrue);
      expect(res.cosmeticRules.isEmpty, isTrue);
      expect(res.scriptletRules.isEmpty, isTrue);
    });
  });
}
