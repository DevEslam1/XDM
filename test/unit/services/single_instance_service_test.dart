import 'dart:io';

import 'package:dmx/core/services/power_monitor.dart';
import 'package:dmx/core/services/single_instance_service.dart';
import 'package:dmx/core/services/tick_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late File tokenFile;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('single_instance_test_');
    tokenFile = File('${tempDir.path}/test_instance.token');
  });

  tearDown(() async {
    PowerMonitor.setScreenOn(true);
    TickManager.instance.clockForTesting = DateTime.now;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('SingleInstanceService Unit Tests', () {
    test('Two instances: second detects primary and exits', () async {
      final primary =
          SingleInstanceService.createForTest(customTokenFile: tokenFile);
      final isPrimary1 = await primary.initialize([]);
      expect(isPrimary1, isTrue);
      expect(await tokenFile.exists(), isTrue);

      final secondary =
          SingleInstanceService.createForTest(customTokenFile: tokenFile);
      final isPrimary2 =
          await secondary.initialize(['https://example.com/test.iso']);
      expect(isPrimary2, isFalse);

      primary.dispose();
      secondary.dispose();
    });

    test('Primary dies (no heartbeat / stale): second promotes itself',
        () async {
      // Simulate dead primary with stale heartbeat timestamp (100 seconds ago)
      final staleTimestamp = DateTime.now()
          .subtract(const Duration(seconds: 100))
          .millisecondsSinceEpoch;
      await tokenFile.writeAsString('staleToken\n37128\n$staleTimestamp');

      final secondary =
          SingleInstanceService.createForTest(customTokenFile: tokenFile);
      final isPrimary = await secondary.initialize([]);
      expect(isPrimary, isTrue);

      secondary.dispose();
    });

    test('Token file is cleaned up on dispose', () async {
      final service =
          SingleInstanceService.createForTest(customTokenFile: tokenFile);
      await service.initialize([]);
      expect(await tokenFile.exists(), isTrue);

      service.dispose();
      expect(await tokenFile.exists(), isFalse);
    });

    test(
        'P0-4: simulated screen-off for 20 min keeps heartbeat fresh so second launch does not become primary',
        () async {
      PowerMonitor.setScreenOn(false);
      var fakeNow = DateTime(2026, 1, 1, 12, 0, 0);
      TickManager.instance.clockForTesting = () => fakeNow;

      final primary = SingleInstanceService.createForTest(
        customTokenFile: tokenFile,
        clock: () => fakeNow,
      );
      final isPrimary1 = await primary.initialize([]);
      expect(isPrimary1, isTrue);

      // Simulate 20 minutes of screen-off in 30-second steps.
      for (var i = 0; i < 40; i++) {
        fakeNow = fakeNow.add(const Duration(seconds: 30));
        TickManager.instance.triggerHeartbeatForTesting();
        await primary.flushPendingHeartbeatForTesting();
      }

      final secondary = SingleInstanceService.createForTest(
        customTokenFile: tokenFile,
        clock: () => fakeNow,
      );
      final isPrimary2 = await secondary.initialize([]);
      expect(isPrimary2, isFalse,
          reason:
              'Primary heartbeat must remain unscaled (TickPriority.critical) during screen-off');

      secondary.dispose();
      await primary.flushPendingHeartbeatForTesting();
      primary.dispose();
    });

    test('FIX-S4: token file persists well-formed token, port, and timestamp',
        () async {
      final service = SingleInstanceService.createForTest(
        customTokenFile: tokenFile,
      );
      expect(await service.initialize([]), isTrue);

      final contents = (await tokenFile.readAsString()).trim().split('\n');
      expect(contents, hasLength(3));
      expect(contents[0], isNotEmpty);
      expect(int.tryParse(contents[1]), isPositive);
      expect(int.tryParse(contents[2]), isPositive);

      service.dispose();
    });
  });
}
