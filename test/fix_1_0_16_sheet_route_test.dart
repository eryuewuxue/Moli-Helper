// 1.0.16: sheets and dialogs are pushed non-opaque page routes
// carrying MaterialRouteTransitionMixin (the mixin
// MaterialPageRoute itself is built from; its constructor
// asserts opaque, so it cannot be subclassed for this) — true
// predictive-back unification — and
// the shelf's 划线与笔记 / 备份 top buttons are deleted (both
// entries live in 设置）. Contract pinned here: route type +
// opaque, scrim tap closes with null and blocks the page
// underneath, return values, nested sheets close one layer at
// a time, keyboard inset lifts and caps the card without
// overflow, dialog scrim closes, shelf buttons gone.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/moli_dialog.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

Future<BuildContext> _pumpHome(
  WidgetTester tester, {
  VoidCallback? onUnderTap,
}) async {
  late BuildContext pageContext;
  await tester.pumpWidget(
    MaterialApp(
      theme: MoliTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            pageContext = context;
            return Align(
              alignment: Alignment.topCenter,
              child: TextButton(
                onPressed: onUnderTap,
                child: const Text('底层按钮'),
              ),
            );
          },
        ),
      ),
    ),
  );
  return pageContext;
}

/// Product of every FadeTransition/Opacity ancestor's alpha —
/// what the eye actually gets. The 1.0.16 route bug faded the
/// page under a sheet/dialog to 0 through its secondary
/// animation (FadeForwards uses FadeTransition, not Opacity).
double _effectiveOpacity(WidgetTester tester, Finder finder) {
  var opacity = 1.0;
  for (final element in tester.elementList(
    find.ancestor(of: finder, matching: find.byType(FadeTransition)),
  )) {
    opacity *= (element.widget as FadeTransition).opacity.value;
  }
  for (final element in tester.elementList(
    find.ancestor(of: finder, matching: find.byType(Opacity)),
  )) {
    opacity *= (element.widget as Opacity).opacity;
  }
  return opacity;
}

void main() {
  group('抽屉页面路由契约', () {
    testWidgets('路由是 PageRoute+mixin 且 opaque 为 false', (tester) async {
      final pageContext = await _pumpHome(tester);
      ModalRoute<dynamic>? route;
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (sheetContext) {
            route = ModalRoute.of(sheetContext);
            return const SizedBox(height: 200, child: Text('抽屉'));
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(route, isA<MoliSheetRoute<void>>());
      expect(route, isA<PageRoute<void>>());
      expect(route, isA<MaterialRouteTransitionMixin<void>>());
      expect(route, isNot(isA<MaterialPageRoute<void>>()));
      expect(route!.opaque, isFalse);
      expect(route!.barrierColor, isNull);
      expect(route!.barrierLabel, '关闭');
      expect(route!.barrierDismissible, isTrue);
      expect(route!.maintainState, isTrue);
      // The page underneath stays in the tree (non-opaque).
      expect(find.text('底层按钮'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('预返回转场跟手：控制器 seek、取消回弹、提交只关抽屉', (tester) async {
      Future<void> backGesture(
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

      final pageContext = await _pumpHome(tester);
      ModalRoute<dynamic>? route;
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (sheetContext) {
            route = ModalRoute.of(sheetContext);
            return const SizedBox(height: 200, child: Text('抽屉'));
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(route!.animation!.value, closeTo(1, 0.001));
      final homeWidth = tester.getRect(find.text('抽屉')).width;

      await backGesture('startBackGesture', const <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      });
      await backGesture('updateBackGestureProgress', const <String, dynamic>{
        'touchOffset': <double>[140.0, 340.0],
        'progress': 0.45,
        'swipeEdge': 0,
      });
      await tester.pump();
      // The mixin route runs the theme PredictiveBack builder:
      // the framework detector seeks the route controller to
      // 1 - progress and shrinks the sheet page, exactly like a
      // full page — no hand-written preview.
      expect(route!.animation!.value, closeTo(0.55, 0.001));
      expect(tester.getRect(find.text('抽屉')).width, lessThan(homeWidth));

      await backGesture('cancelBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsOneWidget);
      expect(route!.animation!.value, closeTo(1, 0.001));

      await backGesture('startBackGesture', const <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      });
      await backGesture('updateBackGestureProgress', const <String, dynamic>{
        'touchOffset': <double>[140.0, 340.0],
        'progress': 0.45,
        'swipeEdge': 0,
      });
      await tester.pump();
      await backGesture('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsNothing);
      expect(find.text('底层按钮'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('点 scrim 关闭返回 null，且挡住底层页点按', (tester) async {
      var underTaps = 0;
      final pageContext = await _pumpHome(
        tester,
        onUnderTap: () => underTaps++,
      );
      Object? result = '未完成';
      unawaited(
        showMoliSheet<String>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 200, child: Text('抽屉')),
        ).then((value) => result = value),
      );
      await tester.pumpAndSettle();
      // Tap where the underlying button sits: the scrim takes
      // the tap (closes), the button never sees it.
      await tester.tapAt(tester.getCenter(find.text('底层按钮')));
      await tester.pumpAndSettle();
      expect(underTaps, 0);
      expect(find.text('抽屉'), findsNothing);
      expect(result, isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('返回值语义不变：pop 值即 future 值', (tester) async {
      final pageContext = await _pumpHome(tester);
      final future = showMoliSheet<String>(
        context: pageContext,
        builder: (sheetContext) => SizedBox(
          height: 200,
          child: TextButton(
            onPressed: () => Navigator.of(sheetContext).pop('选中'),
            child: const Text('选我'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('选我'));
      await tester.pumpAndSettle();
      expect(await future, '选中');
    });

    testWidgets('嵌套抽屉点 scrim 只关顶层', (tester) async {
      final pageContext = await _pumpHome(tester);
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (sheetContext) => SizedBox(
            height: 260,
            child: TextButton(
              onPressed: () => showMoliSheet<void>(
                context: sheetContext,
                builder: (_) => const SizedBox(height: 200, child: Text('子抽屉')),
              ),
              child: const Text('父抽屉'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('父抽屉'));
      await tester.pumpAndSettle();
      expect(find.text('子抽屉'), findsOneWidget);
      await tester.tapAt(const Offset(400, 40));
      await tester.pumpAndSettle();
      expect(find.text('子抽屉'), findsNothing);
      expect(find.text('父抽屉'), findsOneWidget);
      await tester.tapAt(const Offset(400, 40));
      await tester.pumpAndSettle();
      expect(find.text('父抽屉'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('浮动卡几何：左右/底 10 边距、35% 最小高', (tester) async {
      final pageContext = await _pumpHome(tester);
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 40, child: Text('小抽屉')),
        ),
      );
      await tester.pumpAndSettle();
      // Default test surface is 800x600; the card caps at the
      // 680 drawer maxWidth, centred, inside the 10dp margins.
      final card = tester.getRect(
        find
            .ancestor(of: find.text('小抽屉'), matching: find.byType(Material))
            .first,
      );
      expect(card.left, closeTo(70, 0.5));
      expect(card.right, closeTo(730, 0.5));
      expect(card.bottom, closeTo(590, 0.5));
      // ConstrainedBox minHeight is 35% of 600 = 210 including
      // the 10dp bottom padding, so the card itself is 200.
      expect(card.height, closeTo(200, 1));
    });

    testWidgets('键盘 inset：面板上移且高度封顶不溢出', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final pageContext = await _pumpHome(tester);
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 600, child: Text('高抽屉')),
        ),
      );
      await tester.pumpAndSettle();
      Rect cardRect() => tester.getRect(
        find
            .ancestor(of: find.text('高抽屉'), matching: find.byType(Material))
            .first,
      );
      expect(cardRect().bottom, closeTo(790, 0.5));

      // Keyboard up 400: card floats above it, maxHeight caps
      // to the 400 left, top never leaves the screen.
      tester.view.viewInsets = const FakeViewPadding(bottom: 400);
      await tester.pumpAndSettle();
      var card = cardRect();
      expect(card.bottom, closeTo(390, 0.5));
      expect(card.top, greaterThanOrEqualTo(0));
      expect(card.height, lessThanOrEqualTo(400));
      expect(tester.takeException(), isNull);

      // Keyboard nearly full-screen: even the 35% floor caps
      // to the 100 available instead of overflowing.
      tester.view.viewInsets = const FakeViewPadding(bottom: 700);
      await tester.pumpAndSettle();
      card = cardRect();
      expect(card.bottom, closeTo(90, 0.5));
      expect(card.top, greaterThanOrEqualTo(0));
      expect(card.height, lessThanOrEqualTo(100));
      expect(tester.takeException(), isNull);
    });
  });

  group('抽屉手柄下拉关闭', () {
    final handle = find.byKey(const ValueKey('moli-sheet-handle'));

    Future<Object?> openSheet(WidgetTester tester) async {
      final pageContext = await _pumpHome(tester);
      Object? result = '未完成';
      unawaited(
        showMoliSheet<String>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 200, child: Text('抽屉')),
        ).then((value) => result = value),
      );
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('手柄下拉超过面板高25%关闭返回null', (tester) async {
      final pageContext = await _pumpHome(tester);
      Object? result = '未完成';
      unawaited(
        showMoliSheet<String>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 200, child: Text('抽屉')),
        ).then((value) => result = value),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(handle).height, 48);
      final cardHeight = tester
          .getRect(
            find
                .ancestor(of: find.text('抽屉'), matching: find.byType(Material))
                .first,
          )
          .height;
      final beforeTop = tester.getRect(find.text('抽屉')).top;
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await gesture.moveBy(Offset(0, cardHeight * 0.3));
      await tester.pump();
      // Card follows the finger 1:1 before release: the single
      // moveBy lands in onUpdate in full (the handle zone has
      // no competing recognizer, and dragStartBehavior.down
      // replays pre-acceptance travel), no slop dead zone.
      expect(
        tester.getRect(find.text('抽屉')).top - beforeTop,
        closeTo(cardHeight * 0.3, 0.5),
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsNothing);
      expect(result, isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('手柄小幅下拉未达阈值回弹不关闭', (tester) async {
      await openSheet(tester);
      final before = tester.getRect(find.text('抽屉'));
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump();
      // Exact 1:1 displacement proves onUpdate really ran with
      // the full delta, not a slop-clipped remainder.
      expect(
        tester.getRect(find.text('抽屉')).top - before.top,
        closeTo(30, 0.5),
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsOneWidget);
      expect(tester.getRect(find.text('抽屉')).top, closeTo(before.top, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('手柄快速下甩关闭', (tester) async {
      // Tall card: 80dp travel stays under the 25% distance
      // threshold, so only the fling velocity can dismiss.
      final pageContext = await _pumpHome(tester);
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 400, child: Text('抽屉')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.fling(handle, const Offset(0, 80), 2000);
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('手柄上甩速度否决：位移过阈值仍回弹不关闭', (tester) async {
      // Tall card (threshold ~112dp): end the drag at 120dp —
      // past the distance threshold — but with a fast upward
      // velocity (< -700dp/s), which must veto the dismiss.
      final pageContext = await _pumpHome(tester);
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 400, child: Text('抽屉')),
        ),
      );
      await tester.pumpAndSettle();
      final beforeTop = tester.getRect(find.text('抽屉')).top;
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await gesture.moveBy(
        const Offset(0, 160),
        timeStamp: const Duration(milliseconds: 200),
      );
      await gesture.moveBy(
        const Offset(0, -20),
        timeStamp: const Duration(milliseconds: 216),
      );
      await gesture.moveBy(
        const Offset(0, -20),
        timeStamp: const Duration(milliseconds: 232),
      );
      await tester.pump();
      expect(
        tester.getRect(find.text('抽屉')).top - beforeTop,
        closeTo(120, 0.5),
      );
      await gesture.up(timeStamp: const Duration(milliseconds: 240));
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsOneWidget);
      expect(tester.getRect(find.text('抽屉')).top, closeTo(beforeTop, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('scrim静止alpha0.34且随拖动线性下降', (tester) async {
      await openSheet(tester);
      // The route's own barrier is colourless; the in-page
      // scrim is the ModalBarrier carrying a colour.
      double scrimAlpha() => tester
          .widget<ModalBarrier>(
            find.byWidgetPredicate((w) => w is ModalBarrier && w.color != null),
          )
          .color!
          .a;
      expect(scrimAlpha(), closeTo(0.34, 0.001));
      final cardHeight = tester
          .getRect(
            find
                .ancestor(of: find.text('抽屉'), matching: find.byType(Material))
                .first,
          )
          .height;
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await gesture.moveBy(Offset(0, cardHeight / 2));
      await tester.pump();
      // Half the card height travelled -> half the scrim alpha.
      expect(scrimAlpha(), closeTo(0.17, 0.005));
      await gesture.moveBy(Offset(0, cardHeight / 2));
      await tester.pump();
      expect(scrimAlpha(), closeTo(0, 0.005));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('内容区滚动不误触关闭', (tester) async {
      final pageContext = await _pumpHome(tester);
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (_) => SizedBox(
            height: 240,
            child: ListView.builder(
              itemCount: 30,
              itemBuilder: (_, i) => SizedBox(height: 40, child: Text('行$i')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.drag(find.text('行2'), const Offset(0, -160));
      await tester.pumpAndSettle();
      expect(find.text('行0'), findsNothing);
      expect(handle, findsOneWidget);
      // Dragging content downward at the top also stays open.
      await tester.drag(find.byType(ListView), const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(handle, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('下拉关闭动画中点scrim只关一层不双pop', (tester) async {
      await openSheet(tester);
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await gesture.moveBy(const Offset(0, 120));
      await tester.pump();
      await gesture.up();
      // Mid slide-out (250ms): scrim tap pops the sheet first;
      // the release animation completing must not pop again.
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(400, 40));
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsNothing);
      expect(find.text('底层按钮'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('下拉关闭动画中点push按钮不复活隐形抽屉', (tester) async {
      final pageContext = await _pumpHome(tester);
      var pushes = 0;
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (sheetContext) => SizedBox(
            height: 200,
            child: Align(
              alignment: Alignment.topCenter,
              child: TextButton(
                onPressed: () {
                  pushes++;
                  Navigator.of(sheetContext).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          const Scaffold(body: Center(child: Text('新页'))),
                    ),
                  );
                },
                child: const Text('打开新页'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(tester.getCenter(handle));
      // 70dp clears the 25% threshold (~62dp) while keeping the
      // top-aligned button's centre on screen, so the tap below
      // genuinely hits it unless absorbed.
      await gesture.moveBy(const Offset(0, 70));
      await tester.pump();
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 50));
      final buttonCentre = tester.getCenter(find.text('打开新页'));
      expect(buttonCentre.dy, lessThan(600));
      await tester.tapAt(buttonCentre);
      await tester.pumpAndSettle();
      expect(pushes, 0);
      expect(find.text('新页'), findsNothing);
      expect(find.text('打开新页'), findsNothing);
      expect(find.text('底层按钮'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('预压push按钮后下拉关闭不复活隐形抽屉', (tester) async {
      final pageContext = await _pumpHome(tester);
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (sheetContext) => SizedBox(
            height: 200,
            child: Align(
              alignment: Alignment.topCenter,
              child: TextButton(
                onPressed: () => Navigator.of(sheetContext).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        const Scaffold(body: Center(child: Text('新页'))),
                  ),
                ),
                child: const Text('打开新页'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Finger one pre-presses the push button; finger two drags
      // the handle closed; releasing finger one mid-slide-out
      // pushes a page over the sheet. The dismiss must still
      // remove the sheet route underneath, not resurrect it.
      final prePress = await tester.startGesture(
        tester.getCenter(find.text('打开新页')),
      );
      final drag = await tester.startGesture(tester.getCenter(handle));
      await drag.moveBy(const Offset(0, 120));
      await tester.pump();
      await drag.up();
      await tester.pump(const Duration(milliseconds: 50));
      await prePress.up();
      await tester.pumpAndSettle();
      expect(find.text('新页'), findsOneWidget);
      Navigator.of(tester.element(find.text('新页'))).pop();
      await tester.pumpAndSettle();
      expect(find.text('打开新页'), findsNothing);
      expect(find.text('底层按钮'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('嵌套抽屉手柄下拉只关顶层', (tester) async {
      final pageContext = await _pumpHome(tester);
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (sheetContext) => SizedBox(
            height: 260,
            child: TextButton(
              onPressed: () => showMoliSheet<void>(
                context: sheetContext,
                builder: (_) => const SizedBox(height: 200, child: Text('子抽屉')),
              ),
              child: const Text('父抽屉'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('父抽屉'));
      await tester.pumpAndSettle();
      expect(handle, findsNWidgets(2));
      final gesture = await tester.startGesture(tester.getCenter(handle.last));
      await gesture.moveBy(const Offset(0, 120));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('子抽屉'), findsNothing);
      expect(find.text('父抽屉'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('弹窗页面路由契约', () {
    testWidgets('路由是 PageRoute+mixin 且 opaque 为 false，scrim 关闭返回 null', (
      tester,
    ) async {
      final pageContext = await _pumpHome(tester);
      ModalRoute<dynamic>? route;
      Object? result = '未完成';
      unawaited(
        showMoliDialog<String>(
          context: pageContext,
          builder: (dialogContext) {
            route = ModalRoute.of(dialogContext);
            return const AlertDialog(content: Text('弹窗'));
          },
        ).then((value) => result = value),
      );
      await tester.pumpAndSettle();
      expect(route, isA<MoliDialogRoute<String>>());
      expect(route, isA<PageRoute<String>>());
      expect(route, isA<MaterialRouteTransitionMixin<String>>());
      expect(route, isNot(isA<MaterialPageRoute<String>>()));
      expect(route!.opaque, isFalse);
      expect(route!.barrierColor, isNull);
      expect(route!.barrierLabel, '关闭');
      expect(route!.barrierDismissible, isTrue);
      expect(route!.maintainState, isTrue);
      expect(find.text('弹窗'), findsOneWidget);
      await tester.tapAt(const Offset(40, 40));
      await tester.pumpAndSettle();
      expect(find.text('弹窗'), findsNothing);
      expect(result, isNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('确认弹窗取消/确认返回值不变', (tester) async {
      final pageContext = await _pumpHome(tester);
      final cancelled = showMoliConfirmDialog(
        pageContext,
        title: '删除？',
        content: '确认删除',
      );
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(40, 40));
      await tester.pumpAndSettle();
      expect(await cancelled, isFalse);

      final confirmed = showMoliConfirmDialog(
        pageContext,
        title: '删除？',
        content: '确认删除',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(await confirmed, isTrue);
    });
  });

  group('底层页面不淡出（canTransitionFrom）', () {
    testWidgets('抽屉打开后底层opacity≈1且不位移，预返回期间同样', (tester) async {
      final pageContext = await _pumpHome(tester);
      final under = find.text('底层按钮');
      final before = tester.getRect(under);
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 200, child: Text('抽屉')),
        ),
      );
      await tester.pumpAndSettle();
      expect(_effectiveOpacity(tester, under), closeTo(1, 0.01));
      expect(tester.getRect(under).left, closeTo(before.left, 0.5));

      Future<void> backGesture(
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

      await backGesture('startBackGesture', const <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      });
      await backGesture('updateBackGestureProgress', const <String, dynamic>{
        'touchOffset': <double>[140.0, 340.0],
        'progress': 0.45,
        'swipeEdge': 0,
      });
      await tester.pump();
      // Preview reveals the page underneath: it must be there.
      expect(_effectiveOpacity(tester, under), closeTo(1, 0.01));
      expect(tester.getRect(under).left, closeTo(before.left, 0.5));
      await backGesture('cancelBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('弹窗打开后底层opacity≈1且不位移', (tester) async {
      final pageContext = await _pumpHome(tester);
      final under = find.text('底层按钮');
      final before = tester.getRect(under);
      unawaited(
        showMoliDialog<void>(
          context: pageContext,
          builder: (_) => const AlertDialog(content: Text('弹窗')),
        ),
      );
      await tester.pumpAndSettle();
      expect(_effectiveOpacity(tester, under), closeTo(1, 0.01));
      expect(tester.getRect(under).left, closeTo(before.left, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('嵌套抽屉打开后父抽屉opacity≈1且不位移', (tester) async {
      final pageContext = await _pumpHome(tester);
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (sheetContext) => SizedBox(
            height: 260,
            child: TextButton(
              onPressed: () => showMoliSheet<void>(
                context: sheetContext,
                builder: (_) => const SizedBox(height: 200, child: Text('子抽屉')),
              ),
              child: const Text('父抽屉'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final parent = find.text('父抽屉');
      final before = tester.getRect(parent);
      await tester.tap(parent);
      await tester.pumpAndSettle();
      expect(find.text('子抽屉'), findsOneWidget);
      expect(_effectiveOpacity(tester, parent), closeTo(1, 0.01));
      expect(tester.getRect(parent).left, closeTo(before.left, 0.5));
      expect(tester.takeException(), isNull);
    });
  });

  group('书架顶部按钮与版本', () {
    test('书架无划线与笔记/备份按钮及专属回调，设置页入口保留', () {
      final shelf = File('lib/features/library/library_screen.dart')
          .readAsStringSync();
      for (final gone in [
        '划线与笔记',
        '数据备份与恢复',
        'onBackup',
        'onHighlights',
        '_onBackupRestored',
        "import 'backup_actions.dart'",
        "import 'highlights_screen.dart'",
      ]) {
        expect(shelf, isNot(contains(gone)), reason: 'shelf keeps $gone');
      }
      // Import stays on the shelf; both deleted entries live in
      // 设置 (backup restore there reloads the shelf through
      // onDataChanged and re-reads appearance in _load).
      expect(shelf, contains('导入书籍'));
      final settings = File('lib/features/library/settings_screen.dart')
          .readAsStringSync();
      expect(settings, contains('数据备份与恢复'));
      expect(settings, contains('划线、笔记与书签'));
    });

    test('版本升至 1.1.0+110 且关于页标签同步', () {
      expect(
        File('pubspec.yaml').readAsStringSync(),
        contains('version: 1.1.0+110'),
      );
      expect(MoliAppInfo.versionLabel, '1.1.0');
    });
  });
}
