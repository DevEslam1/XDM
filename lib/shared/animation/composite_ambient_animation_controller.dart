import '../../features/downloads/widgets/download_card.dart';
import 'ambient_animation_coordinator.dart';

/// Production implementation coordinating the single ref-counted
/// [StatusChipPulseDriver] pulse authority.
class CompositeAmbientAnimationController
    implements AmbientAnimationController {
  const CompositeAmbientAnimationController();

  @override
  void stopAll() {
    StatusChipPulseDriver.stopAll();
  }

  @override
  void restartIfMounted() {
    StatusChipPulseDriver.instance.restartIfActive();
  }

  @override
  void restartIfActive() {
    StatusChipPulseDriver.instance.restartIfActive();
  }
}
