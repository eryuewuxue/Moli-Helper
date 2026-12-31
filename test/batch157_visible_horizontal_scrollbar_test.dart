// batch157：分组横滑（宝藏/扩展共用 MoliGroupRow）与扩展管理
// 底部动作横滑都加常显滑动条，滑块随拖动移动。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/widgets/moli_group_row.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String boundaryKey, String file) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(boundaryKey)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$file').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

String _script(String id, String name) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "book" };
async function search(key, page) { return []; }
async function explore(categoryId, filters, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

void main() {
  testWidgets('分组行滑动条常显，拖动后滑块右移截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final entries = [
      for (final (i, label) in [
        '全部',
        '小说',
        '漫画',
        '音频',
        '视频',
        '聚合',
        '我的收藏一',
        '我的收藏二',
        '我的收藏三',
      ].indexed)
        MoliGroupEntry(
          key: 'fixed:$i',
          label: label,
          count: i,
          icon: Icons.apps_rounded,
          fixed: i < 6,
        ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot157a'), child: navigator),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.fromLTRB(18, 80, 18, 0),
            child: MoliGroupRow(
              entries: entries,
              selectedKey: 'fixed:0',
              onSelect: (_) {},
              pillKeyOf: (entry) => ValueKey('pill-${entry.key}'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final bar = find.byKey(const ValueKey('moli-group-row-scrollbar'));
    expect(bar, findsOneWidget);
    final track = tester.getRect(bar);
    expect(track.height, 4);
    // 滑块是轨道唯一子级（Positioned），溢出时比轨道窄、靠左。
    final thumb = find.descendant(
      of: bar,
      matching: find.byKey(const ValueKey('moli-horizontal-scrollbar-thumb')),
    );
    expect(thumb, findsOneWidget);
    final before = tester.getRect(thumb);
    expect(before.width, lessThan(track.width));
    expect(before.left, track.left);

    await _shot(tester, 'shot157a', 'batch157-group-row-scrollbar.png');

    await tester.drag(
      find.byKey(const ValueKey('pill-fixed:0')),
      const Offset(-220, 0),
    );
    await tester.pumpAndSettle();
    final after = tester.getRect(thumb);
    expect(after.left, greaterThan(before.left));
    expect(after.right, lessThanOrEqualTo(track.right + 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('扩展管理底部栏滑动条常显截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    await tester.runAsync(() async {
      await store.importScript(_script('t.one', '甲扩展'));
      await store.importScript(_script('t.two', '乙扩展'));
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot157b'), child: navigator),
        home: ExtensionManagePage(store: store),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('甲扩展').evaluate().isNotEmpty) break;
    }
    await tester.pump();
    await tester.pump();

    final bar = find.byKey(
      const ValueKey('extension-manage-actions-scrollbar'),
    );
    expect(bar, findsOneWidget);
    final track = tester.getRect(bar);
    expect(track.height, 4);
    final thumb = find.descendant(
      of: bar,
      matching: find.byKey(const ValueKey('moli-horizontal-scrollbar-thumb')),
    );
    expect(thumb, findsOneWidget);
    expect(tester.getRect(thumb).width, lessThan(track.width));

    await _shot(tester, 'shot157b', 'batch157-extension-manage-scrollbar.png');

    final before = tester.getRect(thumb);
    await tester.drag(
      find.byKey(const ValueKey('extension-manage-actions-scroll')),
      const Offset(-220, 0),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(thumb).left, greaterThan(before.left));
    expect(tester.takeException(), isNull);
  });
}
