// 编辑源码真机复现：手指在编辑框上上下滑，整页必须跟着滚动
// （旧实现 TextField 吞掉纵向拖拽，页面不动）；
// 同时点按放光标、长按选词、编辑输入不受影响。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(int fillerLines) {
  final b = StringBuffer()
    ..writeln('var config = { name: "滑动演示", version: "1.0.0", type: "book" };');
  for (var i = 1; i <= fillerLines; i++) {
    b.writeln('// 第 $i 行注释，在编辑框上上下滑整页滚动');
  }
  b
    ..writeln('async function search(key, page) { return []; }')
    ..writeln('async function explore(c, f, p) { return []; }')
    ..writeln('async function getDetail(item) { return item; }')
    ..writeln('async function getChapters(item) { return []; }')
    ..writeln('async function getContent(chapter, item) { return "正文"; }');
  return b.toString();
}

void main() {
  testWidgets('编辑框上上下滑整页滚动，点按/编辑不受影响', (tester) async {
    tester.view.physicalSize = const Size(824, 1830);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final ext = await tester.runAsync(() => store.importScript(_script(300)));
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          child: ExtensionSourceEditPage(extension: ext!, store: store),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(1000));
    expect(scrollable.position.pixels, 0);

    // 真机路径：先点进编辑框（获焦、键盘弹起），再手指慢拖上滑。
    final fieldRect = tester.getRect(
      find.byKey(const ValueKey('extension-terminal-source')),
    );
    // 起点放在右侧快速定位层覆盖区内（距右缘 100，轨道在最右 32）。
    final start = Offset(412 - 100, 600);
    await tester.tapAt(start);
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(start);
    // 真机手指起步常斜滑：横向漂移先过阈值，随后转为竖直上滑。
    for (var i = 0; i < 3; i++) {
      await gesture.moveBy(const Offset(10, -6));
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var i = 0; i < 16; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    final afterUp = scrollable.position.pixels;
    expect(afterUp, greaterThan(150), reason: '编辑框上上滑整页没动');

    // 截图：滑到中间状态。
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byType(RepaintBoundary).first,
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(_outDir).createSync(recursive: true);
      File('$_outDir/batch23-source-edit-scroll.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });

    // 下滑回顶部方向。
    await tester.dragFrom(start, const Offset(0, 320));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, lessThan(afterUp - 100));

    // 长按选词后拖动是扩选，不接管滚动（页面不动、选区非空）。
    final beforeLongPress = scrollable.position.pixels;
    final lp = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 700));
    // 长按判定用指针事件时间戳（batch274），测试显式给时间戳。
    await lp.moveBy(
      const Offset(0, -120),
      timeStamp: const Duration(milliseconds: 700),
    );
    await tester.pump();
    await lp.up(timeStamp: const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, closeTo(beforeLongPress, 1));

    // 点按编辑框放光标 + 输入，编辑功能正常。
    await tester.tapAt(Offset(fieldRect.left + 80, 420));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('extension-terminal-source')),
      '${_script(3)}// 编辑后\n',
    );
    await tester.pumpAndSettle();
    expect(find.text('未保存'), findsOneWidget);
  });
}
