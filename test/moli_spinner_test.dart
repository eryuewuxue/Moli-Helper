import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';

void main() {
  test('all in-app loading spinners share a 500ms period', () {
    // batch261: user-final 500ms/turn, one-third arc.
    expect(moliSpinnerPeriod, const Duration(milliseconds: 500));
  });

  testWidgets('MoliSpinner turns at constant speed, one turn per 500ms', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: MoliSpinner())),
      ),
    );
    expect(find.byType(MoliSpinner), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    // Isolated layer: ticking rotation must never repaint its surroundings.
    expect(
      find.descendant(
        of: find.byType(MoliSpinner),
        matching: find.byType(RepaintBoundary),
      ),
      findsOneWidget,
    );

    final spinnerTurn = find.descendant(
      of: find.byType(MoliSpinner),
      matching: find.byType(RotationTransition),
    );
    final rotation = tester.widget<RotationTransition>(spinnerTurn);
    final start = rotation.turns.value;
    // Quarter turn per 125ms, evenly spaced: constant speed, no easing.
    await tester.pump(const Duration(milliseconds: 125));
    expect(rotation.turns.value - start, closeTo(0.25, 0.02));
    await tester.pump(const Duration(milliseconds: 125));
    expect(rotation.turns.value - start, closeTo(0.5, 0.02));
    await tester.pump(const Duration(milliseconds: 250));
    expect((rotation.turns.value - start).abs(), lessThan(0.02));
  });
}
