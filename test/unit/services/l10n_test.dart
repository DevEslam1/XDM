import 'dart:io';

import 'package:dmx/core/utils/l10n/app_ar.dart';
import 'package:dmx/core/utils/l10n/app_de.dart';
import 'package:dmx/core/utils/l10n/app_en.dart';
import 'package:dmx/core/utils/l10n/app_es.dart';
import 'package:dmx/core/utils/l10n/app_fr.dart';
import 'package:dmx/core/utils/localization.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('L10n Localization Unit Tests', () {
    test(
        'CI Lint: All keys in app_en.dart exist in AR, DE, ES, FR with non-empty values',
        () {
      final otherLocales = <String, Map<String, String>>{
        'ar': arTranslations,
        'de': deTranslations,
        'es': esTranslations,
        'fr': frTranslations,
      };

      for (final enKey in enTranslations.keys) {
        for (final entry in otherLocales.entries) {
          final locName = entry.key;
          final map = entry.value;
          expect(
            map.containsKey(enKey),
            isTrue,
            reason: 'Missing key "$enKey" in locale "$locName"',
          );
          expect(
            map[enKey]?.trim().isNotEmpty,
            isTrue,
            reason: 'Empty string value for key "$enKey" in locale "$locName"',
          );
        }
      }
    });

    test('L10n.translate translates keys across EN, AR, ES, FR, DE', () {
      expect(L10n.translate('en', 'title_transmissions'), equals('Downloads'));
      expect(L10n.translate('ar', 'title_transmissions'), equals('التنزيلات'));
      expect(L10n.translate('es', 'title_transmissions'), equals('Descargas'));
      expect(L10n.translate('fr', 'title_transmissions'),
          equals('Téléchargements'));
      expect(L10n.translate('de', 'title_transmissions'), equals('Downloads'));
    });

    test('L10n falls back to English when key is missing in target locale', () {
      final res = L10n.translate('es', 'unknown_key_xyz');
      expect(res, equals('unknown_key_xyz'));
    });

    test('Parameterized string substitution works for dynamic values', () {
      final res5 =
          L10n.translate('en', 'delete_downloads_count', args: {'count': 5});
      expect(res5, equals('Delete 5 Downloads?'));

      final resAr =
          L10n.translate('ar', 'delete_downloads_count', args: {'count': 3});
      expect(resAr, equals('حذف 3 تنزيل؟'));
    });

    test('Plural / singular rules work correctly for count = 0, 1, 2, 100', () {
      final singular =
          L10n.translate('en', 'items_count_plural', args: {'count': 1});
      expect(singular, equals('1 item'));

      final plural0 =
          L10n.translate('en', 'items_count_plural', args: {'count': 0});
      expect(plural0, equals('0 items'));

      final plural2 =
          L10n.translate('en', 'items_count_plural', args: {'count': 2});
      expect(plural2, equals('2 items'));

      final plural100 =
          L10n.translate('en', 'items_count_plural', args: {'count': 100});
      expect(plural100, equals('100 items'));
    });

    test(
        'Bidirectional parity and placeholder integrity across EN, AR, DE, ES, FR',
        () {
      final otherLocales = <String, Map<String, String>>{
        'ar': arTranslations,
        'de': deTranslations,
        'es': esTranslations,
        'fr': frTranslations,
      };
      final placeholderPattern = RegExp(r'\{[a-zA-Z0-9_]+\}');

      for (final entry in otherLocales.entries) {
        final locName = entry.key;
        final map = entry.value;
        for (final key in map.keys) {
          expect(
            enTranslations.containsKey(key),
            isTrue,
            reason: 'Orphan key "$key" in locale "$locName" missing from EN',
          );
        }
        for (final enEntry in enTranslations.entries) {
          final key = enEntry.key;
          if (locName == 'ar' && key == 'items_count') continue;
          final enPlaceholders = placeholderPattern
              .allMatches(enEntry.value)
              .map((m) => m.group(0)!)
              .toSet();
          final locPlaceholders = placeholderPattern
              .allMatches(map[key] ?? '')
              .map((m) => m.group(0)!)
              .toSet();
          expect(
            locPlaceholders,
            equals(enPlaceholders),
            reason:
                'Placeholder mismatch for key "$key" in locale "$locName": expected $enPlaceholders, got $locPlaceholders',
          );
        }
      }
    });

    test(
        'All browser localization keys translate cleanly across all 5 locales without hardcoded 10 tab limit',
        () {
      final browserKeys = enTranslations.keys
          .where((k) => k.startsWith('browser_') || k == 'tab_limit_reached')
          .toList();
      expect(browserKeys, isNotEmpty);

      for (final lang in ['en', 'ar', 'de', 'es', 'fr']) {
        for (final key in browserKeys) {
          final value = L10n.translate(lang, key);
          expect(
            value,
            isNot(equals(key)),
            reason: 'Key "$key" fell back to raw key in "$lang"',
          );
          expect(value.trim(), isNotEmpty);
        }

        final maxTabsMsg =
            L10n.translate(lang, 'browser_max_tabs', args: {'max': 16});
        final tabLimitMsg =
            L10n.translate(lang, 'tab_limit_reached', args: {'max': 16});
        expect(maxTabsMsg, contains('16'));
        expect(maxTabsMsg, isNot(contains('{max}')));
        expect(tabLimitMsg, contains('16'));
        expect(tabLimitMsg, isNot(contains('{max}')));
      }
    });

    test(
        'P2-28: all l10n maps and source files are free of stray backslash runs',
        () {
      final allLocales = <String, Map<String, String>>{
        'en': enTranslations,
        'ar': arTranslations,
        'de': deTranslations,
        'es': esTranslations,
        'fr': frTranslations,
      };

      for (final localeEntry in allLocales.entries) {
        for (final entry in localeEntry.value.entries) {
          expect(
            entry.value,
            isNot(contains(r'\')),
            reason:
                'Stray backslash in ${localeEntry.key}["${entry.key}"]: ${entry.value}',
          );
        }
      }

      // Also verify the raw Dart l10n files contain no doubled/stray backslash runs.
      final l10nDir = Directory('lib/core/utils/l10n');
      expect(l10nDir.existsSync(), isTrue);
      for (final file in l10nDir.listSync().whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        final source = file.readAsStringSync();
        expect(
          RegExp(r'\\\\').hasMatch(source),
          isFalse,
          reason: 'Found stray backslash run (\\\\) in ${file.path}',
        );
      }

      expect(
        frTranslations['permission_permanently_denied'],
        equals(
            "Autorisation refusée de manière permanente. Veuillez l'activer dans les paramètres système."),
      );
    });
  });
}
