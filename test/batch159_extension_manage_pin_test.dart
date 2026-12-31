// batch159：扩展管理工具栏加置顶/置底，选中整组移动并持久化。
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

const _outDir = '/home/hatch/workspace/your_files/screenshots';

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
  late AppDatabase db;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = ExtensionStore(LibraryRepository(db));
  });
  tearDown(() => db.close());

  Future<List<String>> ids() async => [
    for (final e in await store.list()) e.config.id,
  ];

  testWidgets('选中置顶置底整组移动保相对顺序并落盘截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await store.importScript(_script('t.one', '甲扩展'));
      await store.importScript(_script('t.two', '乙扩展'));
      await store.importScript(_script('t.three', '丙扩展'));
      await store.importScript(_script('t.four', '丁扩展'));
      // 新导入排最前，固定初始顺序再验置顶/置底。
      await store.reorder(['t.one', 't.two', 't.three', 't.four']);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot159'), child: navigator),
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
    expect(find.text('扩展管理'), findsOneWidget);

    // 未选中时置顶/置底禁用。
    for (final key in [
      'extension-multi-pin-top',
      'extension-multi-pin-bottom',
    ]) {
      final button = tester.widget<InkWell>(find.byKey(ValueKey(key)));
      expect(button.onTap, isNull);
      expect(
        tester.getSize(find.byKey(ValueKey(key))).width,
        closeTo(81.25, 0.01),
      );
    }

    // 选丙、甲（点选顺序与列表顺序不同），置顶后按列表相对顺序甲、丙在前。
    await tester.tap(find.byKey(const ValueKey('extension-manage-t.three')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('extension-manage-t.one')));
    await tester.pump();
    expect(find.text('已选 2 / 4 个'), findsOneWidget);

    // 横滑工具栏到末尾露出置顶/置底再截图。
    final scroll = find.byKey(
      const ValueKey('extension-manage-actions-scroll'),
    );
    await tester.drag(scroll, const Offset(-420, 0));
    await tester.pumpAndSettle();
    final bar = find.byKey(const ValueKey('extension-selection-bar'));
    expect(
      tester
          .getRect(find.byKey(const ValueKey('extension-multi-pin-bottom')))
          .right,
      lessThanOrEqualTo(tester.getRect(bar).right + 1),
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot159')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch159-extension-manage-pin.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    await tester.tap(find.byKey(const ValueKey('extension-multi-pin-top')));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if ((await ids()).join() == 't.one,t.three,t.two,t.four') break;
    }
    expect(await ids(), ['t.one', 't.three', 't.two', 't.four']);
    expect(find.text('共 4 个扩展，点按选择'), findsOneWidget);

    // 再选甲置底，落到最后且其余相对顺序不变。
    await tester.tap(find.byKey(const ValueKey('extension-manage-t.one')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('extension-multi-pin-bottom')));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if ((await ids()).join() == 't.three,t.two,t.four,t.one') break;
    }
    expect(await ids(), ['t.three', 't.two', 't.four', 't.one']);
    expect(tester.takeException(), isNull);
  });
}
