// 1.0.15: EdgeBlurBand resume must not hard-cut. Scrolling
// drops both BackdropFilter layers (heat/frame fix, kept);
// when blur returns over a saturated blue cover the two sigma
// layers switching on in one frame read as a flash. Resume
// now fades sigma 0→full over 220ms ease-out, then stops.
// The band is shared by shelf and reader, so both orientations
// are exercised here. (1.0.16 retuned the fade to 400ms
// Easing.standard + tint cross-fade; timings below updated,
// brightness assertions live in fix_1_0_16_blur_test.dart.)
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';

Widget _band({required bool fromTop, required bool blurEnabled}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Stack(
      children: [
        const ColoredBox(color: Color(0xFF1565E8), child: SizedBox.expand()),
        Positioned(
          left: 0,
          right: 0,
          top: fromTop ? 0 : null,
          bottom: fromTop ? null : 0,
          height: 120,
          child: EdgeBlurBand(
            fromTop: fromTop,
            tint: const Color(0xFFF4F8FF),
            blurEnabled: blurEnabled,
          ),
        ),
      ],
    ),
  );
}

List<ui.ImageFilter> _filters(WidgetTester tester) => tester
    .widgetList<BackdropFilter>(find.byType(BackdropFilter))
    .map((w) => w.filter!)
    .toList();

void main() {
  for (final fromTop in [true, false]) {
    testWidgets('blur resume fades in (fromTop=$fromTop): scrolling zero '
        'layers, intermediate sigma, settle full, no resident ticker', (
      tester,
    ) async {
      // Scrolling: no BackdropFilter at all (zero backdrop cost).
      await tester.pumpWidget(_band(fromTop: fromTop, blurEnabled: false));
      await tester.pump();
      expect(find.byType(BackdropFilter), findsNothing);

      // Resume: first frame is not full strength.
      await tester.pumpWidget(_band(fromTop: fromTop, blurEnabled: true));
      await tester.pump();
      // Mid-fade (~half of 200ms): layers exist at intermediate
      // sigma — neither absent nor the full 16/40.
      await tester.pump(const Duration(milliseconds: 100));
      final mid = _filters(tester);
      expect(mid, hasLength(2));
      for (final filter in mid) {
        expect(filter, isNot(ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16)));
        expect(filter, isNot(ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40)));
        expect(filter, isNot(ui.ImageFilter.blur(sigmaX: 0, sigmaY: 0)));
      }

      // Settle: full sigma layers, animation stopped (no
      // resident ticker — pumpAndSettle returns and no frame
      // stays scheduled).
      await tester.pumpAndSettle();
      final full = _filters(tester);
      expect(full, hasLength(2));
      expect(full, contains(ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16)));
      expect(full, contains(ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40)));
      expect(tester.binding.hasScheduledFrame, isFalse);

      // Suspend again: layers drop instantly, first frame.
      await tester.pumpWidget(_band(fromTop: fromTop, blurEnabled: false));
      await tester.pump();
      expect(find.byType(BackdropFilter), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('initially enabled band is full strength, no fade', (
    tester,
  ) async {
    await tester.pumpWidget(_band(fromTop: true, blurEnabled: true));
    await tester.pump();
    final full = _filters(tester);
    expect(full, contains(ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16)));
    expect(full, contains(ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40)));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
