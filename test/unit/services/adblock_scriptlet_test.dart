import 'package:dmx/features/browser/services/ad_blocker_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AdBlockerService scriptlet argument splitting & target validation', () {
    test('isValidScriptletTarget accepts valid chains and blocks prototype pollution',
        () {
      expect(AdBlockerService.isValidScriptletTarget('google_ad_client'), isTrue);
      expect(AdBlockerService.isValidScriptletTarget('adsbygoogle.loaded'), isTrue);
      expect(AdBlockerService.isValidScriptletTarget(r'$custom_var._prop'), isTrue);

      expect(AdBlockerService.isValidScriptletTarget(''), isFalse);
      expect(AdBlockerService.isValidScriptletTarget('123bad'), isFalse);
      expect(
        AdBlockerService.isValidScriptletTarget('target; fetch("https://evil.com")'),
        isFalse,
      );
      expect(AdBlockerService.isValidScriptletTarget('foo.bar()'), isFalse);
      expect(AdBlockerService.isValidScriptletTarget('__proto__.polluted'), isFalse);
      expect(
        AdBlockerService.isValidScriptletTarget('Object.prototype.toString'),
        isFalse,
      );
      expect(
        AdBlockerService.isValidScriptletTarget('a.constructor.b'),
        isFalse,
      );
    });

    test('splitScriptletArgs handles escaped and quoted commas accurately', () {
      expect(
        AdBlockerService.splitScriptletArgs('set-constant, canRunAds, true'),
        ['set-constant', 'canRunAds', 'true'],
      );
      expect(
        AdBlockerService.splitScriptletArgs(r'set-constant, msg, "a, b"'),
        ['set-constant', 'msg', '"a, b"'],
      );
      expect(
        AdBlockerService.splitScriptletArgs(r'no-settimeout-if, a\,b'),
        ['no-settimeout-if', 'a,b'],
      );
    });

    test('isSafeRegexPattern rejects catastrophic backtracking constructs', () {
      expect(AdBlockerService.isSafeRegexPattern('.*adserver.*'), isTrue);
      expect(AdBlockerService.isSafeRegexPattern(r'(a+)+$'), isFalse);
      expect(AdBlockerService.isSafeRegexPattern(r'(a*)*b'), isFalse);
      expect(AdBlockerService.isSafeRegexPattern(r'(a+){2,}'), isFalse);
      expect(AdBlockerService.isSafeRegexPattern(r'.*.*banner'), isFalse);
    });
  });
}
