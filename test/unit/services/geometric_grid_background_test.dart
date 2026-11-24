import 'package:dmx/features/downloads/widgets/download_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StatusChipPulseDriver Ref Counting & Lifecycle (U-01)', () {
    late StatusChipPulseDriver driver;

    setUp(() {
      driver = StatusChipPulseDriver.instance;
      StatusChipPulseDriver.stopAll();
    });

    test('addRef and removeRef safely manage pulse lifecycle without throwing',
        () {
      driver.addRef();
      driver.addRef();
      driver.removeRef();
      driver.removeRef();
      // Extra removeRef must be safely clamped and never throw.
      driver.removeRef();
      expect(driver.value.value, inInclusiveRange(0.0, 1.0));
    });

    test('lifecycle paused/resumed pauses and restarts pulse driver cleanly',
        () {
      driver.addRef();
      driver.didChangeAppLifecycleState(AppLifecycleState.paused);
      StatusChipPulseDriver.stopAll();

      driver.didChangeAppLifecycleState(AppLifecycleState.resumed);
      driver.restartIfActive();

      driver.removeRef();
      expect(driver.value.value, inInclusiveRange(0.0, 1.0));
    });
  });
}
