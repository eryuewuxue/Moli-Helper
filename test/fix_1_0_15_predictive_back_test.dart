// 1.0.15: sheet/dialog predictive-back preview (scheme A);
// 1.0.16: true unification — sheets and dialogs are pushed
// non-opaque PageRoutes with MaterialRouteTransitionMixin
// (MaterialPageRoute's own mixin; its constructor asserts
// opaque), so the framework's own
// PredictiveBackPageTransitionsBuilder detector previews,
// rebounds on cancel and pops once on commit, exactly like a
// full page. The 1.0.15 gesture forwarder into a popup route
// is deleted. No hand-written transform/scale/curve may exist
// (the 1.0.14-deleted preview layer fought the route reverse
// animation — never restore).
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/widgets/moli_dialog.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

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

Future<void> _startBack(WidgetTester tester) =>
    _backGesture(tester, 'startBackGesture', const <String, dynamic>{
      'touchOffset': <double>[5.0, 300.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });

Future<void> _updateBack(WidgetTester tester, double progress) =>
    _backGesture(tester, 'updateBackGestureProgress', <String, dynamic>{
      'touchOffset': <double>[5.0 + 300.0 * progress, 340.0],
      'progress': progress,
      'swipeEdge': 0,
    });

Future<BuildContext> _pumpHome(WidgetTester tester) async {
  late BuildContext pageContext;
  await tester.pumpWidget(
    MaterialApp(
      theme: MoliTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            pageContext = context;
            return const Text('底层页');
          },
        ),
      ),
    ),
  );
  return pageContext;
}

void main() {
  group('接线扫描：页面路由统一、无手写动画', () {
    test('抽屉/弹窗都是非不透明页面路由，无转发器/弹窗路由残留', () {
      final lib = Directory('lib');
      for (final entity in lib.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        // Directory.listSync returns '\' separators on Windows.
        final path = entity.path.replaceAll('\\', '/');
        // Nobody claims the back gesture by hand: the framework
        // detector owns it. Sole exception (1.0.19):
        // moli_page_route overrides the route callbacks to log
        // and drop the animation-completed gate.
        if (!path.endsWith('widgets/moli_page_route.dart') &&
            // batch233: the one full-screen predictive-back
            // detector lives in the theme builder.
            !path.endsWith('core/app_theme.dart') &&
            // 1.0.21: main.dart debug-only delivery observer,
            // never claims (returns false).
            !path.endsWith('lib/main.dart')) {
          expect(
            source,
            isNot(contains('handleStartBackGesture')),
            reason: '${entity.path} claims the back gesture itself',
          );
        }
        expect(
          source.contains('showModalBottomSheet<') ||
              source.contains('showModalBottomSheet('),
          isFalse,
          reason: '${entity.path} bypasses showMoliSheet',
        );
        expect(
          source,
          isNot(contains('showDialog<')),
          reason: '${entity.path} bypasses showMoliDialog',
        );
        expect(
          source,
          isNot(contains('showDialog(')),
          reason: '${entity.path} bypasses showMoliDialog',
        );
        expect(
          source,
          isNot(contains('MoliPredictiveBackForwarder')),
          reason: '${entity.path} keeps the deleted forwarder',
        );
        expect(
          source,
          isNot(contains('sheetAnimationStyle')),
          reason: '${entity.path} keeps the deleted sheet token',
        );
      }
      final sheet = File('lib/widgets/moli_sheet.dart').readAsStringSync();
      expect(sheet, contains('class MoliSheetRoute<T>'));
      expect(sheet, contains('extends PageRoute<T>'));
      expect(
        sheet.replaceAll(RegExp(r'\s+'), ' '),
        contains('with MaterialRouteTransitionMixin<T>'),
      );
      expect(sheet, contains('bool get opaque => false'));
      // No post-construction opaque flip to bypass the
      // MaterialPageRoute assert.
      expect(sheet, isNot(contains('_opaque')));
      final dialog = File('lib/widgets/moli_dialog.dart').readAsStringSync();
      expect(dialog, contains('class MoliDialogRoute<T>'));
      expect(dialog, contains('extends PageRoute<T>'));
      expect(dialog, contains('with MaterialRouteTransitionMixin<T>'));
      expect(dialog, contains('bool get opaque => false'));
      expect(dialog, isNot(contains('_opaque')));
      // Negative: no hand-written preview transform/scale/curve/
      // spring in either entry — predictive back is the framework
      // page route's. The sheet alone may carry the handle
      // drag-to-dismiss release motion (framework
      // AnimationController + Easing.standard + Transform.translate
      // following the finger); the dialog stays fully banned.
      for (final banned in [
        'Transform.scale',
        'Transform.rotate',
        'ScaleTransition',
        'SlideTransition',
        'FadeTransition',
        'AnimatedBuilder',
        'SpringSimulation',
        'Matrix4',
        'Curves.',
        'Cubic(',
        '_SheetBackGesture',
      ]) {
        expect(
          sheet,
          isNot(contains(banned)),
          reason: 'hand-written preview residual: $banned',
        );
      }
      expect(sheet, contains('Easing.standard'));
      expect('Transform.translate'.allMatches(sheet).length, 1);
      expect('AnimationController('.allMatches(sheet).length, 1);
      for (final banned in [
        'Transform',
        'Easing.',
        'ScaleTransition',
        'SlideTransition',
        'FadeTransition',
        'AnimatedBuilder',
        'AnimationController',
        'SpringSimulation',
        'Matrix4',
        'Curves.',
        'Cubic(',
        '_SheetBackGesture',
      ]) {
        expect(
          dialog,
          isNot(contains(banned)),
          reason: 'hand-written preview residual: $banned',
        );
      }
    });
  });

  group('抽屉预返回跟手（框架控制器）', () {
    testWidgets('慢滑跟手预览、取消回弹、提交只关抽屉', (tester) async {
      final pageContext = await _pumpHome(tester);
      ModalRoute<dynamic>? sheetRoute;
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (sheetContext) {
            sheetRoute = ModalRoute.of(sheetContext);
            return const SizedBox(height: 220, child: Text('抽屉'));
          },
        ),
      );
      await tester.pumpAndSettle();
      final homeY = tester.getTopLeft(find.text('抽屉')).dy;
      final homeWidth = tester.getRect(find.text('抽屉')).width;
      expect(sheetRoute!.animation!.value, closeTo(1, 0.001));

      // Slow slide: the framework predictive-back preview
      // follows the finger (route controller seeks to
      // 1 - progress, page shrinks/shifts toward the edge).
      await _startBack(tester);
      await tester.pump();
      for (final progress in [0.2, 0.45]) {
        await _updateBack(tester, progress);
        await tester.pump();
        expect(
          sheetRoute!.animation!.value,
          closeTo(1 - progress, 0.001),
          reason: 'route controller seeks to 1 - progress',
        );
      }
      expect(
        tester.getRect(find.text('抽屉')).width,
        lessThan(homeWidth),
        reason: 'framework preview shrinks the sheet page',
      );

      // Cancel: framework rebounds to exactly home, sheet stays.
      await _backGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsOneWidget);
      expect(tester.getTopLeft(find.text('抽屉')).dy, closeTo(homeY, 1));
      expect(sheetRoute!.animation!.value, closeTo(1, 0.001));

      // Commit: one pop, sheet gone, page untouched.
      await _startBack(tester);
      await _updateBack(tester, 0.45);
      await tester.pump();
      await _backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsNothing);
      expect(find.text('底层页'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('嵌套抽屉只有顶层跟手、提交只关顶层', (tester) async {
      final pageContext = await _pumpHome(tester);
      ModalRoute<dynamic>? parentRoute;
      ModalRoute<dynamic>? childRoute;
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (sheetContext) {
            parentRoute = ModalRoute.of(sheetContext);
            return SizedBox(
              height: 260,
              child: TextButton(
                onPressed: () => showMoliSheet<void>(
                  context: sheetContext,
                  builder: (childContext) {
                    childRoute = ModalRoute.of(childContext);
                    return const SizedBox(height: 200, child: Text('子抽屉'));
                  },
                ),
                child: const Text('父抽屉'),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('父抽屉'));
      await tester.pumpAndSettle();

      await _startBack(tester);
      await _updateBack(tester, 0.45);
      await tester.pump();
      expect(
        childRoute!.animation!.value,
        closeTo(0.55, 0.001),
        reason: 'top sheet route follows the finger',
      );
      expect(
        parentRoute!.animation!.value,
        closeTo(1, 0.001),
        reason: 'covered sheet route must not claim the gesture',
      );

      await _backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('子抽屉'), findsNothing);
      expect(find.text('父抽屉'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('按键事件不认领：不动、提交走框架 pop 一次', (tester) async {
      final pageContext = await _pumpHome(tester);
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 220, child: Text('抽屉')),
        ),
      );
      await tester.pumpAndSettle();
      final homeY = tester.getTopLeft(find.text('抽屉')).dy;

      // Back-button event: zero touch offset at progress 0.
      await _backGesture(tester, 'startBackGesture', const <String, dynamic>{
        'touchOffset': <double>[0.0, 0.0],
        'progress': 0.0,
        'swipeEdge': 0,
      });
      await _updateBack(tester, 0.45);
      await tester.pump();
      expect(
        tester.getTopLeft(find.text('抽屉')).dy,
        closeTo(homeY, 1),
        reason: 'button event is never claimed, card unmoved',
      );
      await _backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsNothing);
      expect(find.text('底层页'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('弹窗预返回跟手（页面路由）', () {
    testWidgets('慢滑跟手、取消回弹、提交只关弹窗', (tester) async {
      final pageContext = await _pumpHome(tester);
      ModalRoute<dynamic>? dialogRoute;
      unawaited(
        showMoliDialog<void>(
          context: pageContext,
          builder: (dialogContext) {
            dialogRoute = ModalRoute.of(dialogContext);
            return const AlertDialog(content: Text('弹窗'));
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('弹窗'), findsOneWidget);
      expect(dialogRoute!.animation!.value, closeTo(1, 0.001));

      await _startBack(tester);
      await _updateBack(tester, 0.45);
      await tester.pump();
      expect(
        dialogRoute!.animation!.value,
        closeTo(0.55, 0.001),
        reason: 'dialog route controller seeks to 1 - progress',
      );
      expect(find.text('弹窗'), findsOneWidget);

      await _backGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('弹窗'), findsOneWidget);
      expect(dialogRoute!.animation!.value, closeTo(1, 0.001));

      await _startBack(tester);
      await _updateBack(tester, 0.45);
      await tester.pump();
      await _backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('弹窗'), findsNothing);
      expect(find.text('底层页'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('确认弹窗同样跟手（showMoliConfirmDialog 走统一入口）', (tester) async {
      final pageContext = await _pumpHome(tester);
      unawaited(
        showMoliConfirmDialog(pageContext, title: '删除？', content: '确认删除'),
      );
      await tester.pumpAndSettle();
      expect(find.text('确认删除'), findsOneWidget);
      await _startBack(tester);
      await _updateBack(tester, 0.45);
      await tester.pump();
      expect(find.text('确认删除'), findsOneWidget);
      await _backGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('确认删除'), findsOneWidget);
      await _startBack(tester);
      await _updateBack(tester, 0.45);
      await tester.pump();
      await _backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('确认删除'), findsNothing);
      expect(find.text('底层页'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('翻页动画占亮度位置（1.0.15 追加）', () {
    testWidgets('在原亮度位置、亮度入口已删、不藏折叠、四种翻页方式', (tester) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var current = const ReaderSettings();
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ReaderInterfacePanel(
                settings: current,
                onChanged: (next) => setState(() => current = next),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // In the deleted 亮度 section's place: below 页面与背景,
      // above 更多排版, visible without expanding the fold.
      // The panel brightness entry is gone entirely.
      expect(find.text('翻页动画'), findsOneWidget);
      expect(find.text('滑动'), findsOneWidget);
      expect(find.text('亮度'), findsNothing);
      expect(find.text('跟随系统'), findsNothing);
      expect(
        tester.getTopLeft(find.text('翻页动画')).dy,
        greaterThan(tester.getTopLeft(find.text('页面与背景')).dy),
      );
      await tester.ensureVisible(find.text('更多排版'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('翻页动画')).dy,
        lessThan(tester.getTopLeft(find.text('更多排版')).dy),
      );
      // Honest现状: PageTurnMode ships slide only, and the panel
      // says so instead of inventing dead options.
      expect(PageTurnMode.values.length, 5);
      for (final label in ['覆盖', '滚动', '无动画']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.textContaining('目前只有滑动一种'), findsNothing);
      expect(find.text('边距 · 信息'), findsOneWidget);
      expect(find.textContaining('边距 · 信息 · 翻页动画'), findsNothing);
      // Expanding 更多排版 no longer reveals a second copy.
      await tester.tap(find.text('更多排版'));
      await tester.pumpAndSettle();
      expect(find.text('翻页动画'), findsOneWidget);
      expect(find.text('滑动'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
