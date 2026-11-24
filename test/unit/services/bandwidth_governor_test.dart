import 'package:battery_plus/battery_plus.dart';
import 'package:dmx/core/services/bandwidth_governor.dart';
import 'package:dmx/core/services/download_engine.dart';
import 'package:dmx/core/services/power_monitor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BandwidthGovernor Tests', () {
    test('initialization and burst factor clamping', () {
      final gov1 = BandwidthGovernor(1000, 0.5);
      expect(gov1.burstFactor, 1.0); // clamped to 1.0

      final gov2 = BandwidthGovernor(1000, 5.0);
      expect(gov2.burstFactor, 1.5); // clamped to 1.5 (S-01 burst clamp)

      final gov3 = BandwidthGovernor(1000, 2.5);
      expect(gov3.burstFactor, 1.5); // clamped to 1.5 (S-01 burst clamp)
    });

    test('setBurstFactor clamping', () {
      final gov = BandwidthGovernor(1000, 2.0);
      gov.setBurstFactor(0.1);
      expect(gov.burstFactor, 1.0);

      gov.setBurstFactor(10.0);
      expect(gov.burstFactor, 1.5); // S-01 burst clamp
    });

    test('isUnlimited behavior', () {
      final gov = BandwidthGovernor(0);
      expect(gov.isUnlimited, isTrue);

      gov.setGlobalLimit(1000);
      expect(gov.isUnlimited, isTrue); // no consumers

      gov.registerConsumer();
      expect(gov.isUnlimited, isFalse);

      gov.unregisterConsumer();
      expect(gov.isUnlimited, isTrue);
    });

    test('perConsumerBytesPerSecond calculates correctly', () {
      final gov = BandwidthGovernor(10000);
      expect(gov.perConsumerBytesPerSecond, 0);

      gov.registerConsumer();
      expect(gov.perConsumerBytesPerSecond, greaterThan(0));

      gov.registerConsumer();
      expect(gov.perConsumerBytesPerSecond, greaterThan(0));
    });

    test('acquire returns 0 immediately if unlimited or non-positive bytes',
        () async {
      final gov = BandwidthGovernor(0);
      expect(await gov.acquire(0), 0);
      expect(await gov.acquire(-10), 0);
      expect(await gov.acquire(100), 0);
    });

    test('acquire limits bandwidth and returns expected wait time', () async {
      final gov = BandwidthGovernor(1000);
      gov.registerConsumer();

      // Acquire 2000 bytes. With 1000 bytes/sec limit, we should expect a delay.
      final waitMs = await gov.acquire(2000);
      expect(waitMs, greaterThan(0));
    });

    test('domain speed reporting and average calculations', () {
      final gov = BandwidthGovernor(0);
      expect(gov.getAverageSpeedForDomain('example.com'), 0.0);

      gov.reportDomainSpeed('example.com', 100.0);
      gov.reportDomainSpeed('example.com', 200.0);
      expect(gov.getAverageSpeedForDomain('example.com'), 150.0);

      gov.reportDomainSpeed('', 300.0); // empty domain should be ignored
      expect(gov.getAverageSpeedForDomain(''), 0.0);

      // Verify rotation after 20 entries
      for (int i = 0; i < 25; i++) {
        gov.reportDomainSpeed('example.com', 10.0);
      }
      expect(gov.getAverageSpeedForDomain('example.com'), 10.0);
    });

    test('task-level limits combine with global share and 0 is unlimited',
        () async {
      // FIX P1-1: Task limit 0 must not throttle (returns 0ms when global is 0).
      final unlimitedGov = BandwidthGovernor(0);
      unlimitedGov.setTaskLimit('task1', 0);
      expect(await unlimitedGov.acquire(2000, taskId: 'task1'), equals(0));
      unlimitedGov.dispose();

      // When both global and task limits are set, global cap still applies.
      final gov = BandwidthGovernor(1000, 1.0, 1.0);
      gov.registerConsumer();

      final normalWait = await gov.acquire(2000);
      expect(normalWait, greaterThan(0));

      gov.setTaskLimit('task1', 0);
      // Task limit 0 imposes no extra per-task cap, so global limit governs.
      expect(await gov.acquire(2000, taskId: 'task1'), equals(1000));

      // Tighter task limit (500 B/s) dominates when global limit is generous.
      final looseGlobalGov = BandwidthGovernor(10000, 1.0, 1.0);
      looseGlobalGov.registerConsumer();
      looseGlobalGov.setTaskLimit('task2', 500);
      final taskWait = await looseGlobalGov.acquire(1000, taskId: 'task2');
      expect(taskWait, equals(1000));

      looseGlobalGov.removeTaskLimit('task2');
      final fallbackWait = await looseGlobalGov.acquire(1000, taskId: 'task2');
      expect(fallbackWait, equals(0));
      looseGlobalGov.dispose();
      gov.dispose();
    });

    test('perConsumerBytesPerSecond reflects throttleFactor = 0.5', () {
      PowerMonitor.setBatteryStateForTesting(BatteryState.discharging);
      PowerMonitor.setBatteryLevelForTesting(15);
      final gov = BandwidthGovernor(10000);
      gov.registerConsumer();
      // Base share = 10000. Throttle factor = 0.5. Result = 5000.
      expect(gov.perConsumerBytesPerSecond, equals(5000));
      gov.dispose();
      PowerMonitor.setBatteryLevelForTesting(100);
      PowerMonitor.setBatteryStateForTesting(BatteryState.unknown);
    });

    test('powerThrottleActive returns true when throttleFactor < 1.0', () {
      PowerMonitor.setBatteryStateForTesting(BatteryState.discharging);
      PowerMonitor.setBatteryLevelForTesting(35);
      final gov = BandwidthGovernor(10000);
      expect(gov.powerThrottleActive, isTrue);
      gov.dispose();
      PowerMonitor.setBatteryLevelForTesting(100);
      PowerMonitor.setBatteryStateForTesting(BatteryState.unknown);
    });

    test('Battery saver aggressive -> maxJobsPerWorker = 1', () {
      final pool = DownloadIsolatePool(size: 2);
      PowerMonitor.setBatteryStateForTesting(BatteryState.discharging);
      PowerMonitor.setBatteryLevelForTesting(15);
      expect(pool.maxJobsPerWorker, equals(1));
      PowerMonitor.setBatteryLevelForTesting(100);
      PowerMonitor.setBatteryStateForTesting(BatteryState.unknown);
      expect(pool.maxJobsPerWorker, equals(2));
      pool.shutdown();
    });
  });
}
