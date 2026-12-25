import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

/// Reader page physics tuned for deliberate-but-light flicks.
///
/// Flutter's stock pager uses a soft spring and a platform-scaled
/// velocity threshold. On a phone that reads as initial drag lag
/// followed by a slow, damped settle. The reader keeps the same
/// page-by-page contract, but lowers those barriers and uses a
/// critically damped, faster spring: short flicks commit sooner and
/// the page reaches its resting position without the long tail.
class MoliPageScrollPhysics extends PageScrollPhysics {
  const MoliPageScrollPhysics({super.parent = const ClampingScrollPhysics()});

  /// Short flicks still count as a deliberate page turn.
  @override
  double get minFlingVelocity => 18;

  /// Recognises a slow deliberate swipe released with a little speed.
  /// Unlike the stock tolerance this barrier does not rise with DPR.
  @override
  Tolerance toleranceFor(ScrollMetrics metrics) =>
      const Tolerance(velocity: 4, distance: 0.25);

  /// Near-critical damping with roughly 3.8x the stock stiffness.
  @override
  SpringDescription get spring =>
      SpringDescription.withDampingRatio(mass: 0.5, stiffness: 380, ratio: 1.0);

  @override
  MoliPageScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return MoliPageScrollPhysics(
      parent: buildParent(ancestor) ?? const ClampingScrollPhysics(),
    );
  }
}
