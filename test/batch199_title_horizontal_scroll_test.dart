// batch199：扩展/扩展+等二级页顶部标题药丸长标题可左右滑动，
// 不省略号截断；短标题仍居中。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/moli_floating_page.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _longTitle = '3D无修正｜我的合租女室友是不是过于淫荡了｜圣诞特别篇修正版';

Widget _page(String title) => MaterialApp(
  theme: MoliTheme.light(),
  home: RepaintBoundary(
    key: const ValueKey('shot199'),
    child: MoliFloatingScaffold(
      title: title,
      trailing: [
        IconButton(
          key: const ValueKey('extension-plus-refresh'),
          icon: const Icon(Icons.refresh_rounded),
          onPressed: () {},
        ),
      ],
      body: const Center(child: Text('内容')),
    ),
  ),
);

void main() {
  testWidgets('长标题可左右滑动、无省略号 + 截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_page(_longTitle));
    await tester.pump();

    final scroll = find.byKey(const ValueKey('floating-title-scroll'));
    expect(scroll, findsOneWidget);
    final text = tester.widget<Text>(find.text(_longTitle));
    expect(text.overflow, isNull);
    expect(text.softWrap, isFalse);

    final state = tester.state<ScrollableState>(
      find.descendant(of: scroll, matching: find.byType(Scrollable)),
    );
    expect(state.position.maxScrollExtent, greaterThan(0));
    expect(state.position.pixels, 0);

    await tester.drag(scroll, const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(state.position.pixels, greaterThan(0));

    // 截图：滑到中段的长标题药丸（返回/标题/刷新同真机布局）。
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot199')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(_outDir).createSync(recursive: true);
      File('$_outDir/batch199-title-horizontal-scroll.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });

  testWidgets('短标题仍居中、不可滚', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_page('一个APP'));
    await tester.pump();
    final scroll = find.byKey(const ValueKey('floating-title-scroll'));
    final state = tester.state<ScrollableState>(
      find.descendant(of: scroll, matching: find.byType(Scrollable)),
    );
    expect(state.position.maxScrollExtent, 0);
    final textCenter = tester.getCenter(find.text('一个APP'));
    final scrollCenter = tester.getCenter(scroll);
    expect((textCenter.dx - scrollCenter.dx).abs(), lessThan(1));
  });
}
