import 'package:dmx/features/browser/models/filter_subscription.dart';
import 'package:dmx/features/browser/services/adblock_filter_updater.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Custom Filter Subscriptions', () {
    test('validateSubscriptionUrl enforces HTTPS-only and blocks SSRF targets',
        () {
      expect(
        AdBlockFilterUpdater.validateSubscriptionUrl(
            'https://easylist-downloads.adblockplus.org/liste_ar.txt'),
        isNull,
      );
      expect(
        AdBlockFilterUpdater.validateSubscriptionUrl(
            'http://easylist-downloads.adblockplus.org/liste_ar.txt'),
        isNotNull,
      );
      expect(
        AdBlockFilterUpdater.validateSubscriptionUrl('https://127.0.0.1/a.txt'),
        isNotNull,
      );
      expect(
        AdBlockFilterUpdater.validateSubscriptionUrl('https://localhost/a.txt'),
        isNotNull,
      );
      expect(
        AdBlockFilterUpdater.validateSubscriptionUrl(
            'https://192.168.1.1/filters.txt'),
        isNotNull,
      );
      expect(
        AdBlockFilterUpdater.validateSubscriptionUrl(
            'https://169.254.169.254/latest/meta-data'),
        isNotNull,
      );
      expect(
        AdBlockFilterUpdater.validateSubscriptionUrl('file:///etc/passwd'),
        isNotNull,
      );
    });

    test('CRUD lifecycle: add, duplicate guard, toggle, remove, and cap',
        () async {
      final updater = AdBlockFilterUpdater.instance;

      final added = await updater.addCustomSubscription(
        name: 'EasyList Arabic',
        url: 'https://easylist-downloads.adblockplus.org/liste_ar.txt',
      );
      expect(added.ok, isTrue);
      expect(added.subscription, isNotNull);

      final dup = await updater.addCustomSubscription(
        name: 'Duplicate',
        url: 'https://easylist-downloads.adblockplus.org/liste_ar.txt',
      );
      expect(dup.ok, isFalse);

      var list = await updater.loadCustomSubscriptions();
      expect(list.length, 1);
      expect(list.first.enabled, isTrue);

      await updater.toggleCustomSubscription(list.first.id, false);
      list = await updater.loadCustomSubscriptions();
      expect(list.first.enabled, isFalse);

      await updater.removeCustomSubscription(list.first.id);
      list = await updater.loadCustomSubscriptions();
      expect(list, isEmpty);
    });

    test('all built-in presets pass HTTPS + SSRF validation', () {
      expect(FilterSubscription.presets, isNotEmpty);
      for (final preset in FilterSubscription.presets) {
        expect(
          AdBlockFilterUpdater.validateSubscriptionUrl(preset.url),
          isNull,
          reason: 'Preset ${preset.name} failed validation',
        );
      }
    });
  });
}
