// 编辑源码快速定位滚轮：长源码右侧拖拽按比例跳转，
// 拖动中气泡显示行号/百分比；短源码不显示滚轮。

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';


String _script(int fillerLines) {
  final b = StringBuffer()
    ..writeln('var config = { name: "滚轮演示", version: "1.0.0", type: "book" };');
  for (var i = 1; i <= fillerLines; i++) {
    b.writeln('// 第 $i 行注释，拖右侧滚轮快速定位');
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
  testWidgets('batch320 按下手柄不跳、拖动等距等增量跟手', (tester) async {
    tester.view.physicalSize = const Size(824, 1830);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script(600));
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ExtensionSourceEditPage(extension: ext, store: store),
      ),
    );
    await tester.pumpAndSettle();
    final thumb = find.byKey(const ValueKey('extension-source-fast-scroll'));
    final trackRect = tester.getRect(thumb);
    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(scrollable.position.pixels, 0);
    // 手柄初始在轨道顶部，按下手柄内不跳。
    final start = Offset(trackRect.center.dx, trackRect.top + 10);
    final gesture = await tester.startGesture(start);
    await tester.pump();
    expect(scrollable.position.pixels, 0);
    await gesture.moveBy(const Offset(0, 100));
    await tester.pump();
    final first = scrollable.position.pixels;
    expect(first, greaterThan(0));
    await gesture.moveBy(const Offset(0, 100));
    await tester.pump();
    final second = scrollable.position.pixels;
    // 等距拖动等增量：手柄跟手指 1:1 线性。
    expect(second - first, closeTo(first, 2));
    expect(
      find.byKey(const ValueKey('extension-source-scroll-bubble')),
      findsOneWidget,
    );
    await gesture.up();
    await tester.pumpAndSettle();
  });
}
