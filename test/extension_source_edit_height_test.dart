// 编辑源码边框随行数撑高：短源码最低 12 行高，长源码边框
// 按全部行数变大、整页滚动（不固定占满屏、不内部滚动）。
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
    ..writeln('var config = { name: "高度演示", version: "1.0.0", type: "book" };');
  for (var i = 1; i <= fillerLines; i++) {
    b.writeln('// 第 $i 行注释，源码越长边框越大');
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
  testWidgets('边框随行数撑高，短/长对比截图', (tester) async {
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

    Future<double> pumpEdit(int fillerLines) async {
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
      final field = find.byKey(const ValueKey('extension-terminal-source'));
      expect(field, findsOneWidget);
      return tester.getSize(field).height;
    }

    // 短源码（共 6 行）：边框为最低 12 行高，不占满屏幕。
    final shortHeight = await pumpEdit(0);
    expect(shortHeight, lessThan(400));
    await shot('batch19-source-edit-short.png');

    // 长源码（共 86 行）：边框按行数撑高，远超一屏，整页可滚动到底。
    final longHeight = await pumpEdit(80);
    expect(longHeight, greaterThan(shortHeight * 4));
    expect(longHeight, greaterThan(915));
    final scrollable = find.byType(Scrollable).first;
    await tester.drag(scrollable, const Offset(0, -3000));
    await tester.pumpAndSettle();
    // 滚到底边框下沿进入屏幕内。
    final field = find.byKey(const ValueKey('extension-terminal-source'));
    expect(tester.getRect(field).bottom, lessThanOrEqualTo(915));
    await shot('batch19-source-edit-long.png');
  });
}
