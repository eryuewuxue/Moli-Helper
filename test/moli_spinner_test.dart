import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';

void main() {
  test('all in-app loading spinners share a 200ms period', () {
    // batch235: half the old 100ms speed, user-final 200ms/turn.
    expect(moliSpinnerPeriod, const Duration(milliseconds: 200));
  });

  testWidgets('MoliSpinner turns at constant speed, one turn per 200ms', (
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
    // Quarter turn per 50ms, evenly spaced: constant speed, no easing.
    await tester.pump(const Duration(milliseconds: 50));
    expect(rotation.turns.value - start, closeTo(0.25, 0.02));
    await tester.pump(const Duration(milliseconds: 50));
    expect(rotation.turns.value - start, closeTo(0.5, 0.02));
    await tester.pump(const Duration(milliseconds: 100));
    expect((rotation.turns.value - start).abs(), lessThan(0.02));
  });
}
