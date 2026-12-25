// 1.0.16: edge-blur resume still flashed on device in 1.0.15.
// Two causes: easeOutCubic spent 58% of the 220ms fade in its
// first 55ms, and the blur layers' tint stacked on top of the
// resident tint so total edge brightness moved one way through
// the whole resume. Fix: 400ms on framework Easing.standard,
// plus a cross-fade — resident tint alpha R(t) trades against
// the layers' tint so total edge tint alpha is constant at
// every progress value, suspended state included:
//
//   R(t) = 1 − (1 − R₀)·Π(1 − aᵢ) / Π(1 − aᵢ·t)
//
// (R₀ = 0.52 light / 0.62 dark; a = 0.26/0.42, dark-boosted
// ×1.12.) These tests pin the formula, the suspended-state
// compensation in the real widget tree, and the actual rendered
// edge brightness frame by frame over a saturated blue cover.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' show Easing;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';

const _blue = Color(0xFF1565E8);
const _tint = Color(0xFFF4F8FF);

Widget _scene({
  required bool fromTop,
  required bool blurEnabled,
  bool isDark = false,
  Key? boundaryKey,
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: RepaintBoundary(
      key: boundaryKey,
      child: Stack(
        children: [
          const ColoredBox(color: _blue, child: SizedBox.expand()),
          Positioned(
            left: 0,
            right: 0,
            top: fromTop ? 0 : null,
            bottom: fromTop ? null : 0,
            height: 120,
            child: EdgeBlurBand(
              fromTop: fromTop,
              tint: _tint,
              isDark: isDark,
              blurEnabled: blurEnabled,
            ),
          ),
        ],
      ),
    ),
  );
}

/// Edge alpha of the resident (last) tint gradient in the band.
double _residentEdgeAlpha(WidgetTester tester, {required bool fromTop}) {
  final boxes = tester
      .widgetList<DecoratedBox>(
        find.descendant(
          of: find.byType(EdgeBlurBand),
          matching: find.byType(DecoratedBox),
        ),
      )
      .toList();
  final gradient =
      (boxes.last.decoration as BoxDecoration).gradient! as LinearGradient;
  return (fromTop ? gradient.colors.first : gradient.colors.last).a;
}

void main() {
  test('restore duration unified 250ms (1.0.19)', () {
    expect(EdgeBlurBand.restoreDuration, const Duration(milliseconds: 250));
  });

  test('residentTintAlpha: endpoints, constant total, monotonic', () {
    // t=1 rest = pre-1.0.16 resident alpha; t=0 = equivalent
    // stacked alpha 1−(1−R₀)(1−a₁)(1−a₂).
    expect(
      EdgeBlurBand.residentTintAlpha(progress: 1, isDark: false),
      closeTo(0.52, 1e-9),
    );
    expect(
      EdgeBlurBand.residentTintAlpha(progress: 0, isDark: false),
      closeTo(0.793984, 1e-6),
    );
    expect(
      EdgeBlurBand.residentTintAlpha(progress: 1, isDark: true),
      closeTo(0.62, 1e-9),
    );
    expect(
      EdgeBlurBand.residentTintAlpha(progress: 0, isDark: true),
      closeTo(0.857355, 1e-6),
    );

    for (final isDark in [false, true]) {
      final boost = isDark ? 1.12 : 1.0;
      final a1 = 0.26 * boost;
      final a2 = 0.42 * boost;
      final restTotal =
          1 -
          (1 - EdgeBlurBand.residentTintAlpha(progress: 1, isDark: isDark)) *
              (1 - a1) *
              (1 - a2);
      var previous = double.infinity;
      for (var i = 0; i <= 20; i++) {
        final t = i / 20;
        final r = EdgeBlurBand.residentTintAlpha(progress: t, isDark: isDark);
        // Total edge tint alpha never moves: this is the
        // anti-flash invariant.
        final total = 1 - (1 - r) * (1 - a1 * t) * (1 - a2 * t);
        expect(total, closeTo(restTotal, 1e-9), reason: 't=$t dark=$isDark');
        // Resident hands over to the layers monotonically.
        expect(r, lessThanOrEqualTo(previous));
        previous = r;
      }
    }
  });

  test('residentTintAlpha profile: rest shape unchanged, suspended '
      'profile equals resting total tint per position', () {
    // t=1 reproduces the original three-stop resident gradient
    // (0.52 × shape 1/0.69/0.38/0.19/0) at the solved stops.
    for (final (y, expected) in [
      (0.0, 0.52),
      (0.25, 0.3588),
      (0.5, 0.1976),
      (0.75, 0.0988),
      (1.0, 0.0),
    ]) {
      expect(
        EdgeBlurBand.residentTintAlpha(
          progress: 1,
          isDark: false,
          bandFraction: y,
        ),
        closeTo(expected, 1e-9),
        reason: 'rest y=$y',
      );
    }
    // t=0 (suspended): resident alone carries the resting total
    // tint at that position, layer gradient/mask shapes included
    // (hand-computed: y=0.5 → 1−(1−0.1976)(1−0.26·0.38·0.909);
    // y=0.75 → 1−(1−0.0988)(1−0.26·0.19·0.455)). A single
    // edge-alpha cross-fade overshot these by ~0.032 alpha.
    expect(
      EdgeBlurBand.residentTintAlpha(
        progress: 0,
        isDark: false,
        bandFraction: 0.5,
      ),
      closeTo(0.2697, 1e-4),
    );
    expect(
      EdgeBlurBand.residentTintAlpha(
        progress: 0,
        isDark: false,
        bandFraction: 0.75,
      ),
      closeTo(0.1190, 1e-4),
    );
    // Profile stays monotonic from edge to inner end at both
    // endpoints, light and dark (no bright/dark banding).
    for (final isDark in [false, true]) {
      for (final t in [0.0, 0.5, 1.0]) {
        var previous = double.infinity;
        for (final y in [0.0, 0.25, 0.5, 0.75, 1.0]) {
          final alpha = EdgeBlurBand.residentTintAlpha(
            progress: t,
            isDark: isDark,
            bandFraction: y,
          );
          expect(alpha, lessThanOrEqualTo(previous));
          previous = alpha;
        }
      }
    }
  });

  test('per-frame steps at 60fps over 400ms Easing.standard are small', () {
    var maxDt = 0.0;
    var maxResidentStep = 0.0;
    var previousT = Easing.standard.transform(0);
    // No first-frame jump: standard easing starts from rest
    // (easeOutCubic's first 60fps frame was Δt≈0.21).
    expect(Easing.standard.transform(1 / 24), lessThan(0.05));
    for (var i = 1; i <= 24; i++) {
      final t = Easing.standard.transform(i / 24);
      final dt = t - previousT;
      if (dt > maxDt) maxDt = dt;
      for (final isDark in [false, true]) {
        final step =
            (EdgeBlurBand.residentTintAlpha(progress: t, isDark: isDark) -
                    EdgeBlurBand.residentTintAlpha(
                      progress: previousT,
                      isDark: isDark,
                    ))
                .abs();
        if (step > maxResidentStep) maxResidentStep = step;
      }
      previousT = t;
    }
    // Measured: Δt≈0.156, |ΔR|≈0.031 (light), sigma-40 step ≈6.2.
    // Total edge alpha step is 0 by construction (test above);
    // these bound how fast blur itself arrives.
    expect(maxDt, lessThanOrEqualTo(0.16));
    expect(maxResidentStep, lessThanOrEqualTo(0.035));
    expect(40 * maxDt, lessThanOrEqualTo(6.5));
  });

  testWidgets('suspended band carries compensated resident tint, '
      'rest carries base, suspend re-compensates same frame', (tester) async {
    for (final fromTop in [true, false]) {
      for (final isDark in [false, true]) {
        final compensated = EdgeBlurBand.residentTintAlpha(
          progress: 0,
          isDark: isDark,
        );
        final base = EdgeBlurBand.residentTintAlpha(
          progress: 1,
          isDark: isDark,
        );

        // Scrolling (suspended): no backdrop layers, resident
        // gradient already at the compensated alpha — the edge
        // looks like the resting edge, just unblurred.
        await tester.pumpWidget(
          _scene(fromTop: fromTop, blurEnabled: false, isDark: isDark),
        );
        await tester.pump();
        expect(find.byType(BackdropFilter), findsNothing);
        expect(
          _residentEdgeAlpha(tester, fromTop: fromTop),
          closeTo(compensated, 1e-6),
          reason: 'suspended fromTop=$fromTop dark=$isDark',
        );

        // Resume settles at the resting resident alpha.
        await tester.pumpWidget(
          _scene(fromTop: fromTop, blurEnabled: true, isDark: isDark),
        );
        await tester.pumpAndSettle();
        expect(
          _residentEdgeAlpha(tester, fromTop: fromTop),
          closeTo(base, 1e-6),
          reason: 'rest fromTop=$fromTop dark=$isDark',
        );

        // Suspend again: compensation is back on the first frame,
        // no brightness step while scrolling starts.
        await tester.pumpWidget(
          _scene(fromTop: fromTop, blurEnabled: false, isDark: isDark),
        );
        await tester.pump();
        expect(find.byType(BackdropFilter), findsNothing);
        expect(
          _residentEdgeAlpha(tester, fromTop: fromTop),
          closeTo(compensated, 1e-6),
          reason: 're-suspended fromTop=$fromTop dark=$isDark',
        );
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('pixel probe: edge brightness over saturated blue moves '
      '≤6/255 per frame through resume, first≈last', (tester) async {
    tester.view.physicalSize = const Size(200, 240);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const boundaryKey = ValueKey('scene');
    // Sampled rows inside the 120px top band: the solved profile
    // stops (edge/quarter/mid/three-quarter) plus the midpoints
    // between them, where linear interpolation approximates.
    const rows = [2, 15, 30, 45, 60, 75, 90, 105];
    final luminance = <int, List<double>>{for (final y in rows) y: []};

    Future<void> capture() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(boundaryKey),
      );
      final bytes = await tester.runAsync<ByteData?>(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data;
      });
      expect(bytes, isNotNull);
      final rgba = bytes!.buffer.asUint8List();
      const width = 200;
      for (final y in rows) {
        final i = (y * width + 100) * 4;
        // Rec. 709 luma, 0–255 scale.
        luminance[y]!.add(
          0.2126 * rgba[i] + 0.7152 * rgba[i + 1] + 0.0722 * rgba[i + 2],
        );
      }
    }

    // Suspended over the blue cover, then resume frame by frame
    // at 60fps through the 400ms fade. The cover is a flat field,
    // so sigma itself contributes nothing to these pixels — what
    // is measured is exactly the tint-brightness path that
    // flashed in 1.0.15 (sigma step is bounded in the formula
    // test above).
    await tester.pumpWidget(
      _scene(fromTop: true, blurEnabled: false, boundaryKey: boundaryKey),
    );
    await tester.pump();
    await capture();

    await tester.pumpWidget(
      _scene(fromTop: true, blurEnabled: true, boundaryKey: boundaryKey),
    );
    await tester.pump();
    await capture();
    for (var frame = 0; frame < 24; frame++) {
      await tester.pump(const Duration(microseconds: 16667));
      await capture();
    }
    await tester.pumpAndSettle();
    await capture();
    expect(tester.binding.hasScheduledFrame, isFalse);

    for (final y in rows) {
      final series = luminance[y]!;
      var maxStep = 0.0;
      for (var i = 1; i < series.length; i++) {
        final step = (series[i] - series[i - 1]).abs();
        if (step > maxStep) maxStep = step;
      }
      expect(
        maxStep,
        lessThanOrEqualTo(6),
        reason: 'row y=$y max per-frame luma step $maxStep, series $series',
      );
      expect(
        (series.last - series.first).abs(),
        lessThanOrEqualTo(6),
        reason: 'row y=$y first ${series.first} last ${series.last}',
      );
    }
    expect(tester.takeException(), isNull);
  });
}
