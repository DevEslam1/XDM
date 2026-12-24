import 'dart:convert';
import 'dart:math' as math;

import 'package:dmx/core/app_theme.dart';
import 'package:dmx/core/services/background_scheduler.dart';
import 'package:dmx/core/services/download_journal.dart';
import 'package:dmx/core/services/power_monitor.dart';
import 'package:dmx/core/utils/bounded_lru_cache.dart';
import 'package:dmx/shared/design/dmx_semantics.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = math.max(la, lb);
  final darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  group('Design System WCAG AA Contrast & AMOLED Harmony', () {
    test('AppTheme.inkOn guarantees >= 4.5:1 WCAG AA on all dark & light accents', () {
      const accents = [
        AppTheme.neonBlue,
        AppTheme.neonGreen,
        AppTheme.neonAmber,
        AppTheme.neonRed,
        AppTheme.neonViolet,
        AppTheme.accentMagenta,
        AppTheme.lightNeonBlue,
        AppTheme.lightNeonGreen,
        AppTheme.lightNeonAmber,
        AppTheme.lightNeonRed,
        AppTheme.lightNeonViolet,
        AppTheme.lightAccentMagenta,
      ];
      for (final accent in accents) {
        final ink = AppTheme.inkOn(accent);
        final ratio = _contrastRatio(accent, ink);
        expect(ratio, greaterThanOrEqualTo(4.5),
            reason: 'Accent $accent with ink $ink had contrast $ratio < 4.5');
      }
    });

    test('Dark & AMOLED ColorScheme.onError has >= 4.5:1 contrast on error', () {
      for (final theme in [AppTheme.darkTheme, AppTheme.amoledTheme, AppTheme.lightTheme]) {
        final ratio = _contrastRatio(
          theme.colorScheme.error,
          theme.colorScheme.onError,
        );
        expect(ratio, greaterThanOrEqualTo(4.5),
            reason: 'Theme error/onError contrast was $ratio');
      }
    });

    test('DmxSemantics APK category uses lightAccentMagenta in light mode (>= 4.5:1 on white)', () {
      final lightApk = DmxSemantics.categoryColorForDark('apk', false);
      expect(lightApk, equals(AppTheme.lightAccentMagenta));
      expect(_contrastRatio(lightApk, Colors.white), greaterThanOrEqualTo(4.5));

      final darkApk = DmxSemantics.categoryColorForDark('apk', true);
      expect(darkApk, equals(AppTheme.accentMagenta));
    });
  });

  group('Disk Write I/O & RAM Efficiency Primitives', () {
    test('DownloadJournal lookup-table CRC32 matches IEEE 802.3 standard vector', () {
      // Standard IEEE CRC32 check value for ASCII "123456789" is 0xCBF43926
      final check = DownloadJournal.crc32(utf8.encode('123456789'));
      expect(check, equals(0xCBF43926));
    });

    test('BoundedLruCache.containsKey does not extend TTL on repeated checks', () async {
      final cache = BoundedLruCache<String, int>(
        maxCapacity: 8,
        ttl: const Duration(milliseconds: 60),
      );
      cache.put('k', 42);
      expect(cache.containsKey('k'), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(cache.containsKey('k'), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 35));
      expect(cache.containsKey('k'), isFalse);
    });
  });

  group('Thermal Push & Background Scheduler Hardening', () {
    tearDown(() {
      PowerMonitor.setThermalStatusForTesting(ThermalStatus.none);
      PowerMonitor.thermalThreadLimitingEnabled = true;
      BackgroundScheduler.instance.cancelBackgroundSync();
    });

    test('PowerMonitor.applyThermalStatusString updates thermal & maxAllowedThreads immediately', () {
      PowerMonitor.setThermalStatusForTesting(ThermalStatus.none);
      expect(PowerMonitor.maxAllowedThreads, equals(16));

      PowerMonitor.applyThermalStatusString('severe');
      expect(PowerMonitor.thermal, equals(ThermalStatus.severe));
      expect(PowerMonitor.maxAllowedThreads, equals(PowerMonitor.kThermalLimitedMaxThreads));

      PowerMonitor.applyThermalStatusString('none');
      expect(PowerMonitor.thermal, equals(ThermalStatus.none));
      expect(PowerMonitor.maxAllowedThreads, equals(16));
    });

    test('BackgroundScheduler.scheduleBackgroundSync tracks and cancels pending timer cleanly', () {
      BackgroundScheduler.instance.cancelBackgroundSync();
      expect(BackgroundScheduler.instance.hasPendingBackgroundSync, isFalse);

      BackgroundScheduler.instance.scheduleBackgroundSync(
        delay: const Duration(minutes: 10),
      );
      expect(BackgroundScheduler.instance.hasPendingBackgroundSync, isTrue);

      BackgroundScheduler.instance.cancelBackgroundSync();
      expect(BackgroundScheduler.instance.hasPendingBackgroundSync, isFalse);
    });
  });
}
