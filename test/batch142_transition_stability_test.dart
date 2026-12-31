// batch142: 全页面进入/退出稳定性。
// ① EdgeBlurBand 路由自停：入场/退场/被盖住期间零
//    BackdropFilter，落定后模糊恢复（此前只有根页与阅读器
//    有门，二级页转场每帧重糊最多八层）。
// ② 抽屉手柄拖动只动 Transform，内容 builder 不重跑。
// ③ waitForRouteReturn 等退场播完才放行返回后刷新。
// ④ 入场重活延迟与根页非活跃不预加载（源码契约）。
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';
import 'package:moli_reader/widgets/moli_page_route.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

Widget _page(String label, {VoidCallback? onTap}) {
  return Scaffold(
    body: Stack(
      children: [
        Center(
          child: TextButton(onPressed: onTap, child: Text(label)),
        ),
        const Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: 120,
          child: EdgeBlurBand(fromTop: true, tint: Color(0xFFF4F8FF)),
        ),
        const Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 120,
          child: EdgeBlurBand(fromTop: false, tint: Color(0xFFF4F8FF)),
        ),
      ],
    ),
  );
}

int _backdropCount(WidgetTester tester) =>
    tester.widgetList(find.byType(BackdropFilter)).length;

void main() {
  testWidgets('转场期间零模糊层，落定恢复，被盖住的页也不糊', (tester) async {
    late BuildContext homeContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (context) {
            homeContext = context;
            return _page(
              '底层',
              onTap: () =>
                  Navigator.of(context)
                      .push(MoliPageRoute<void>(builder: (_) => _page('上层'))),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 落定的底层：上下两带各两层。
    expect(_backdropCount(tester), 4);

    await tester.tap(find.text('底层'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    // 入场中途：进入页与离开页都不糊。
    expect(_backdropCount(tester), 0);

    await tester.pumpAndSettle();
    // 落定后上层恢复 4 层；被盖住的底层保持零层（不白糊）。
    expect(_backdropCount(tester), 4);
    expect(find.text('上层'), findsOneWidget);

    // 退场中途同样零层，落定后底层恢复。
    Navigator.of(homeContext).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(_backdropCount(tester), 0);
    await tester.pumpAndSettle();
    expect(_backdropCount(tester), 4);
  });

  testWidgets('抽屉拖动不重建内容', (tester) async {
    late BuildContext homeContext;
    var builds = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              homeContext = context;
              return const Text('底层');
            },
          ),
        ),
      ),
    );
    unawaited(
      showMoliSheet<void>(
        context: homeContext,
        builder: (_) {
          builds++;
          return const SizedBox(height: 240, child: Text('抽屉内容'));
        },
      ),
    );
    await tester.pumpAndSettle();
    final settledBuilds = builds;
    expect(settledBuilds, greaterThan(0));

    final handle = find.byKey(const ValueKey('moli-sheet-handle'));
    final gesture = await tester.startGesture(tester.getCenter(handle));
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(0, 12));
      await tester.pump();
    }
    // 拖动全程内容 builder 一次都不重跑，只动 Transform。
    expect(builds, settledBuilds);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('抽屉内容'), findsOneWidget);
  });

  testWidgets('waitForRouteReturn 等退场播完', (tester) async {
    late BuildContext homeContext;
    var returned = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (context) {
            homeContext = context;
            return _page(
              '底层',
              onTap: () async {
                await Navigator.of(context)
                    .push(MoliPageRoute<void>(builder: (_) => _page('上层')));
                await waitForRouteReturn(context);
                returned = true;
              },
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('底层'));
    await tester.pumpAndSettle();
    Navigator.of(homeContext).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    // 退场中途：刷新还没放行。
    expect(returned, isFalse);
    await tester.pumpAndSettle();
    expect(returned, isTrue);
  });

  test('入场重活延迟与根页非活跃不预加载（源码契约）', () {
    String read(String path) => File(path).readAsStringSync();
    for (final path in [
      'lib/features/library/highlights_screen.dart',
      'lib/features/library/bookmarks_list.dart',
      'lib/features/reader/contents_sheet.dart',
      'lib/features/library/shelf_search_screen.dart',
      'lib/features/reader/tts_screen.dart',
      'lib/features/reader/book_search_screen.dart',
    ]) {
      expect(
        read(path),
        contains('waitForRouteTransition(context)'),
        reason: path,
      );
    }
    expect(
      read('lib/features/library/stats_screen.dart'),
      contains('if (widget.active) _load();'),
    );
    expect(
      read('lib/features/library/settings_screen.dart'),
      contains('if (widget.active) _load();'),
    );
    expect(
      read('lib/features/library/library_screen.dart'),
      contains('waitForRouteReturn(context)'),
    );
    // 路由层缓存 + 抽屉拖动通知器。
    expect(
      read('lib/widgets/moli_page_route.dart'),
      contains('RepaintBoundary(child: Builder(builder: builder))'),
    );
    expect(
      read('lib/widgets/moli_sheet.dart'),
      contains('ValueNotifier<double> _dragDy'),
    );
  });
}
