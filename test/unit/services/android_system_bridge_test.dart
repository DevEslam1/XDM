import 'package:dmx/core/services/android_system_bridge.dart';
import 'package:dmx/core/services/widget_deep_link.dart';
import 'package:dmx/features/settings/screens/android_power_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ThermalGuardPolicy', () {
    const cfg = ThermalGuardConfig(
      enabled: true,
      maxBatteryTempC: 41.0,
      minBatteryPercent: 15,
      chargeOnlyMode: false,
    );

    test('returns normal under safe temperature and battery', () {
      expect(
        ThermalGuardPolicy.evaluate(
          config: cfg,
          batteryTempC: 35.5,
          batteryLevel: 65,
          isCharging: false,
        ),
        ThermalGuardAction.normal,
      );
    });

    test('throttles when battery temperature reaches threshold', () {
      expect(
        ThermalGuardPolicy.evaluate(
          config: cfg,
          batteryTempC: 41.5,
          batteryLevel: 65,
          isCharging: false,
        ),
        ThermalGuardAction.throttleHalf,
      );
    });

    test('pauses all when battery temperature exceeds threshold + 3C', () {
      expect(
        ThermalGuardPolicy.evaluate(
          config: cfg,
          batteryTempC: 44.2,
          batteryLevel: 80,
          isCharging: true,
        ),
        ThermalGuardAction.pauseAll,
      );
    });

    test('pauses all when unplugged below minBatteryPercent', () {
      expect(
        ThermalGuardPolicy.evaluate(
          config: cfg,
          batteryTempC: 34.0,
          batteryLevel: 12,
          isCharging: false,
        ),
        ThermalGuardAction.pauseAll,
      );
      expect(
        ThermalGuardPolicy.evaluate(
          config: cfg,
          batteryTempC: 34.0,
          batteryLevel: 12,
          isCharging: true,
        ),
        ThermalGuardAction.normal,
      );
    });

    test('enforces charge-only mode when unplugged', () {
      final chargeOnly = cfg.copyWith(chargeOnlyMode: true);
      expect(
        ThermalGuardPolicy.evaluate(
          config: chargeOnly,
          batteryTempC: 33.0,
          batteryLevel: 90,
          isCharging: false,
        ),
        ThermalGuardAction.pauseAll,
      );
      expect(
        ThermalGuardPolicy.evaluate(
          config: chargeOnly,
          batteryTempC: 33.0,
          batteryLevel: 90,
          isCharging: true,
        ),
        ThermalGuardAction.normal,
      );
    });
  });

  test('AndroidSystemBridge detects media files & persists config', () async {
    expect(AndroidSystemBridge.isMediaFile('/storage/movie.mp4'), isTrue);
    expect(AndroidSystemBridge.isMediaFile('/storage/song.flac'), isTrue);
    expect(AndroidSystemBridge.isMediaFile('/storage/photo.webp'), isTrue);
    expect(AndroidSystemBridge.isMediaFile('/storage/app.apk'), isFalse);

    const custom = ThermalGuardConfig(
      enabled: true,
      maxBatteryTempC: 43.0,
      minBatteryPercent: 20,
      chargeOnlyMode: true,
      autoScanMedia: false,
    );
    await AndroidSystemBridge.saveConfig(custom);
    final loaded = await AndroidSystemBridge.loadConfig();
    expect(loaded.maxBatteryTempC, 43.0);
    expect(loaded.minBatteryPercent, 20);
    expect(loaded.chargeOnlyMode, isTrue);
    expect(loaded.autoScanMedia, isFalse);
  });

  test('WidgetDeepLinkHandler validates quick_add & paste_download routes', () {
    expect(
      WidgetDeepLinkHandler.isValidDeepLink(
        'dmx://quick_add?url=https%3A%2F%2Fexample.com%2Ffile.zip',
      ),
      isTrue,
    );
    expect(
      WidgetDeepLinkHandler.isValidDeepLink('dmx://paste_download'),
      isTrue,
    );
  });

  testWidgets('AndroidPowerScreen renders thermal and OEM controls',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AndroidPowerScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Android Power & Thermal Guard'), findsOneWidget);
    expect(find.text('Enable Thermal & Battery Guard'), findsOneWidget);
    expect(find.text('Instant Gallery Indexing'), findsOneWidget);
    expect(find.text('OEM Background / Auto-Start'), findsOneWidget);
  });
}
