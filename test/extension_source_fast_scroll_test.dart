// 编辑源码快速定位滚轮：长源码右侧拖拽按比例跳转，
// 拖动中气泡显示行号/百分比；短源码不显示滚轮。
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

const _outDir = '/home/hatch/workspace/your_files/screenshots';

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
  testWidgets('长源码拖滚轮快速定位并显示行号气泡', (tester) async {
    tester.view.physicalSize = const Size(824, 1830);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));

    Future<void> shot(String name) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byType(RepaintBoundary).first,
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        Directory(_outDir).createSync(recursive: true);
        File('$_outDir/$name').writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }

    Future<void> pumpEdit(int fillerLines) async {
      late InstalledExtension ext;
      await tester.runAsync(() async {
        ext = await store.importScript(_script(fillerLines));
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: RepaintBoundary(
            child: ExtensionSourceEditPage(
              key: ValueKey('edit-$fillerLines'),
              extension: ext,
              store: store,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    // 短源码不超一屏：无滚轮。
    await pumpEdit(0);
    expect(
      find.byKey(const ValueKey('extension-source-fast-scroll')),
      findsNothing,
    );

    // 长源码（306 行）：滚轮出现，初始在顶部。
    await pumpEdit(300);
    final thumb = find.byKey(const ValueKey('extension-source-fast-scroll'));
    expect(thumb, findsOneWidget);
    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(scrollable.position.pixels, 0);
    final maxExtent = scrollable.position.maxScrollExtent;
    expect(maxExtent, greaterThan(1000));

    // 按住滚轮拖到轨道约 60% 处：页面同步跳到约 60%，气泡显示行号。
    final trackRect = tester.getRect(thumb);
    final gesture = await tester.startGesture(
      Offset(trackRect.center.dx, trackRect.top + 30),
    );
    await gesture.moveTo(
      Offset(trackRect.center.dx, trackRect.top + trackRect.height * 0.6),
    );
    await tester.pump();
    final fraction = scrollable.position.pixels / maxExtent;
    expect(fraction, greaterThan(0.45));
    expect(fraction, lessThan(0.75));
    final bubble = find.byKey(const ValueKey('extension-source-scroll-bubble'));
    expect(bubble, findsOneWidget);
    expect(find.textContaining('行 ·'), findsOneWidget);
    expect(find.textContaining('%'), findsOneWidget);
    await shot('batch20-source-edit-fast-scroll.png');
    await gesture.up();
    await tester.pumpAndSettle();
    // 松手气泡消失，位置保留。
    expect(bubble, findsNothing);
    expect(scrollable.position.pixels / maxExtent, closeTo(fraction, 0.01));

    // 点轨道顶部快速回顶。
    await tester.tapAt(Offset(trackRect.center.dx, trackRect.top + 6));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, lessThan(maxExtent * 0.1));
  });
}
