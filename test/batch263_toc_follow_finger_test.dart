// batch263/267：右侧拖动条跟手（手指到哪目录到哪、松手
// 立即停）；目录页面本身恢复正常滚动物理与惯性滑行
// （batch267 用户真机反馈页面卡手，跟手只指滑动条）。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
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
        // 与软件一致的统一滚动物理（安卓 Clamping + 惯性）。
        scrollBehavior: const MoliScrollBehavior(),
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

  testWidgets('目录列表不写死物理，走软件统一滚动口径', (tester) async {
    await pumpToc(tester);
    final list = tester.widget<ListView>(
      find.byKey(const ValueKey('toc-list')),
    );
    expect(
      list.physics,
      isNull,
      reason: '不自创物理，继承 MoliScrollBehavior（安卓 Clamping 带惯性）',
    );
  });

  testWidgets('快速甩目录，松手后惯性滑行再停下', (tester) async {
    final controller = await pumpToc(tester);
    await tester.fling(
      find.byKey(const ValueKey('toc-list')),
      const Offset(0, -300),
      3000,
    );
    await tester.pump();
    final atRelease = controller.offset;
    expect(atRelease, greaterThan(0), reason: '拖动本身跟手移动');
    // 松手后惯性继续滑行：offset 明显继续增大。
    await tester.pump(const Duration(milliseconds: 200));
    final gliding = controller.offset;
    expect(
      gliding,
      greaterThan(atRelease + 50),
      reason: '松手后按速度惯性滑行，不是停在手指离开处',
    );
    // 滑行最终停下，不无限滚。
    await tester.pumpAndSettle();
    final settled = controller.offset;
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.offset, closeTo(settled, 0.5), reason: '惯性滑行丝滑停下');
    expect(settled, greaterThan(gliding), reason: '停下位置在滑行之后');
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
