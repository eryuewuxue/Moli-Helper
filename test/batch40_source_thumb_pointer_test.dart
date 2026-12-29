// 源码滚轮真机拖不动修复：原始指针事件绕过手势竞技场，
// 小步增量拖动内容跟随、气泡显示、命中区 48dp。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';

void main() {
  testWidgets('滚轮小步拖动跟随并显示行号气泡', (tester) async {
    tester.view.physicalSize = const Size(824, 1830);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final b = StringBuffer()
      ..writeln('var config = { name: "滚轮", version: "1.0.0", type: "book" };');
    for (var i = 1; i <= 400; i++) {
      b.writeln('// 第 $i 行');
    }
    b.writeln('async function search(k,p){return [];}');
    b.writeln('async function explore(c,f,p){return [];}');
    b.writeln('async function getDetail(i){return i;}');
    b.writeln('async function getChapters(i){return [];}');
    b.writeln('async function getContent(c,i){return "x";}');
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(b.toString());
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          child: ExtensionSourceEditPage(extension: ext, store: store),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final thumb = find.byKey(const ValueKey('extension-source-fast-scroll'));
    expect(thumb, findsOneWidget);
    final rect = tester.getRect(thumb);
    expect(rect.width, 48);
    final pos = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    final maxExtent = pos.maxScrollExtent;
    // 真机式小步拖动：每步 40dp，共 8 步，位置单调跟随。
    final g = await tester.startGesture(Offset(rect.center.dx, rect.top + 20));
    var last = pos.pixels;
    for (var i = 1; i <= 8; i++) {
      await g.moveTo(Offset(rect.center.dx, rect.top + 20 + i * 40));
      await tester.pump();
      expect(pos.pixels, greaterThan(last));
      last = pos.pixels;
    }
    expect(
      find.byKey(const ValueKey('extension-source-scroll-bubble')),
      findsOneWidget,
    );
    expect(find.textContaining('行 ·'), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byType(RepaintBoundary).first,
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File(
        '/home/hatch/workspace/your_files/screenshots/batch40-source-thumb-drag.png',
      ).writeAsBytesSync(bytes!.buffer.asUint8List());
    });
    await g.up();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('extension-source-scroll-bubble')),
      findsNothing,
    );
    expect(pos.pixels, lessThan(maxExtent));
  });
}
