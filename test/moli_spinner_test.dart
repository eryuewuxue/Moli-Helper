import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';

void main() {
  test('all in-app loading spinners share a 100ms period', () {
    expect(moliSpinnerPeriod, const Duration(milliseconds: 100));
  });

  testWidgets('MoliSpinner completes a full turn every 100ms', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: MoliSpinner())),
      ),
    );
    expect(find.byType(MoliSpinner), findsOneWidget);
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
    await tester.pump(const Duration(milliseconds: 50));
    final half = rotation.turns.value;
    expect((half - start).abs(), greaterThan(0.4));
    await tester.pump(const Duration(milliseconds: 50));
    final full = rotation.turns.value;
    expect((full - start).abs(), lessThan(0.05));
  });
}
