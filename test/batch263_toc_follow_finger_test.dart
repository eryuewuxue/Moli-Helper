// batch263：目录滚动跟手无惯性——列表松手不甩动，
// 右侧拖动条手指到哪目录到哪、松手立即停。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/contents_sheet.dart';

void main() {
  Future<ScrollController> pumpToc(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final metas = [
      for (var i = 0; i < 200; i++)
        ChapterMeta(index: i, title: '第${i + 1}章 标题', wordCount: 1000),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: TocChaptersView(
            metas: metas,
            currentIndex: 0,
            fallbackTitle: '示例书',
            onSelect: (_) {},
            onToggleOrder: () {},
            onRefresh: () async {},
          ),
        ),
      ),
    );
    await tester.pump();
    return tester
        .widget<ListView>(find.byKey(const ValueKey('toc-list')))
        .controller!;
  }

  testWidgets('目录列表用跟手物理，松手无惯性模拟', (tester) async {
    final controller = await pumpToc(tester);
    final list = tester.widget<ListView>(
      find.byKey(const ValueKey('toc-list')),
    );
    expect(list.physics, isA<TocFollowFingerScrollPhysics>());
    final physics = list.physics! as TocFollowFingerScrollPhysics;
    expect(
      physics.createBallisticSimulation(controller.position, 2000),
      isNull,
      reason: '松手速度再大也不产生惯性滑行',
    );
    expect(
      physics.createBallisticSimulation(controller.position, -2000),
      isNull,
    );
  });

  testWidgets('快速甩目录，松手后位置不再自己滑', (tester) async {
    final controller = await pumpToc(tester);
    await tester.fling(
      find.byKey(const ValueKey('toc-list')),
      const Offset(0, -300),
      3000,
    );
    await tester.pump();
    final atRelease = controller.offset;
    expect(atRelease, greaterThan(0), reason: '拖动本身跟手移动');
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      controller.offset,
      closeTo(atRelease, 0.5),
      reason: '松手后无惯性，停在手指离开处',
    );
  });

  testWidgets('拖动条跟手到位，松手立即停', (tester) async {
    final controller = await pumpToc(tester);
    final bar = tester.getRect(find.byKey(const ValueKey('toc-dragbar')));
    final gesture = await tester.startGesture(
      Offset(bar.center.dx, bar.top + 30),
    );
    await gesture.moveTo(Offset(bar.center.dx, bar.bottom - 20));
    // 不等帧循环：手指到位当下目录已到位（旧版限速滑行做不到）。
    expect(
      controller.offset,
      greaterThan(controller.position.maxScrollExtent * 0.9),
      reason: '拖动条跟手，不限速滑行',
    );
    final atRelease = controller.offset;
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.offset, closeTo(atRelease, 0.5), reason: '松手立即停，不继续滑向目标');
  });
}
