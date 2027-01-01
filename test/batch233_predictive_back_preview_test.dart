// batch233: predictive-back preview was almost invisible.
//
// The theme used the framework shared-element predictive-back
// transition (outgoing page scales to 0.90 and shifts by about
// screenWidth/20), so at 60% gesture progress only a ~5% strip
// of the previous page showed. Full-screen pages must use the
// full-screen predictive-back preview: past the commit point
// the outgoing page fades away and the previous page is fully
// revealed, while push / programmatic pop keep FadeForwards.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/moli_page_route.dart';

Future<void> _backGesture(
  WidgetTester tester,
  String method, [
  Map<String, dynamic>? arguments,
]) async {
  final data = const StandardMethodCodec().encodeMethodCall(
    MethodCall(method, arguments),
  );
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    data,
    (_) {},
  );
}

Future<BuildContext> _pushSecondPage(WidgetTester tester) async {
  late BuildContext homeContext;
  await tester.pumpWidget(
    MaterialApp(
      theme: MoliTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            homeContext = context;
            return const ColoredBox(
              color: Colors.blue,
              child: Center(child: Text('上一页')),
            );
          },
        ),
      ),
    ),
  );
  unawaited(
    Navigator.of(homeContext).push(
      MoliPageRoute<void>(
        builder: (_) => const Scaffold(
          body: ColoredBox(
            color: Colors.red,
            child: Center(child: Text('当前页')),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.text('当前页'), findsOneWidget);
  return homeContext;
}

void main() {
  testWidgets('预返回过提交点后上一页完整露出', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pushSecondPage(tester);

    await _backGesture(tester, 'startBackGesture', const {
      'touchOffset': <double>[5.0, 400.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await _backGesture(tester, 'updateBackGestureProgress', const {
      'touchOffset': <double>[220.0, 400.0],
      'progress': 0.6,
      'swipeEdge': 0,
    });
    // Let the 100ms commit-point fade finish.
    await tester.pump(const Duration(milliseconds: 150));

    // The outgoing page must be (nearly) fully faded so the
    // previous page preview is actually visible, not a sliver.
    final opacities = tester
        .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
        .map((w) => w.opacity)
        .toList();
    expect(opacities, contains(0.0), reason: 'outgoing page fades out');
    expect(find.text('上一页'), findsOneWidget);

    // Cancel: current page comes back, nothing popped.
    await _backGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('当前页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预返回提交只退一页', (tester) async {
    await _pushSecondPage(tester);
    await _backGesture(tester, 'startBackGesture', const {
      'touchOffset': <double>[5.0, 300.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await _backGesture(tester, 'updateBackGestureProgress', const {
      'touchOffset': <double>[220.0, 300.0],
      'progress': 0.6,
      'swipeEdge': 0,
    });
    await tester.pump();
    await _backGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('当前页'), findsNothing);
    expect(find.text('上一页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('Android 转场仍是预返回 builder 且时长统一', () {
    final builder =
        MoliTheme.light().pageTransitionsTheme.builders[TargetPlatform.android];
    expect(builder, isA<PredictiveBackPageTransitionsBuilder>());
    expect(builder!.transitionDuration, MoliMotion.pageTransition);
  });
}
