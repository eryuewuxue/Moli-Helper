// batch237: predictive back is the stock framework
// shared-element preview again. The batch233 full-screen
// variant was reverted at the user's call (the small preview
// was occasional; the variant janked badly). The occasional
// tiny preview is addressed natively: the back-callback
// refresh cycle now runs only on the false->true edge, not
// on every Navigator history change.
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
  testWidgets('预返回原转场预览跟手且取消回弹', (tester) async {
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
    await tester.pump();

    // Stock shared-element preview: current page shrinks and
    // shifts, previous page shows around it, nothing fades
    // fully out before commit.
    expect(find.text('上一页'), findsOneWidget);
    expect(find.text('当前页'), findsOneWidget);
    final transforms = tester
        .widgetList<Transform>(find.byType(Transform))
        .map((w) => w.transform.storage[0])
        .toList();
    expect(
      transforms.any((scale) => scale > 0.85 && scale < 1.0),
      isTrue,
      reason: 'outgoing page scales down with the gesture',
    );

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
