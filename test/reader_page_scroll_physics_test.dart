import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/reader/moli_page_scroll_physics.dart';

void main() {
  group('reader page-turn physics', () {
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 1200,
      pixels: 75,
      viewportDimension: 300,
      devicePixelRatio: 3,
      axisDirection: AxisDirection.right,
    );

    test('lowers the flick barrier while retaining clamping', () {
      const tuned = MoliPageScrollPhysics();
      const stock = PageScrollPhysics(parent: ClampingScrollPhysics());

      expect(tuned.minFlingVelocity, lessThan(stock.minFlingVelocity));
      expect(
        tuned.toleranceFor(metrics).velocity,
        lessThan(stock.toleranceFor(metrics).velocity),
      );
      expect(tuned.parent, isA<ClampingScrollPhysics>());
    });

    test('uses a stiffer critically damped settle spring', () {
      const tuned = MoliPageScrollPhysics();
      const stock = PageScrollPhysics(parent: ClampingScrollPhysics());

      expect(tuned.spring.stiffness, greaterThan(stock.spring.stiffness));
      expect(
        tuned.spring.damping,
        closeTo(
          2 * math.sqrt(tuned.spring.mass * tuned.spring.stiffness),
          0.001,
        ),
      );
    });

    test('a released flick reaches its page earlier than stock', () {
      const tuned = MoliPageScrollPhysics();
      const stock = PageScrollPhysics(parent: ClampingScrollPhysics());
      final tunedSim = tuned.createBallisticSimulation(metrics, 100)!;
      final stockSim = stock.createBallisticSimulation(metrics, 100)!;
      const target = 300.0;

      expect(tunedSim.x(1.2), closeTo(target, 0.3));
      expect(stockSim.x(1.2), closeTo(target, 0.3));
      expect(
        (tunedSim.x(0.1) - target).abs(),
        lessThan((stockSim.x(0.1) - target).abs()),
      );
    });
  });
}
