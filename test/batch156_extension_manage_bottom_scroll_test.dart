// batch156：扩展管理底部动作横滑；按钮大小 batch160 起与我的管理一致。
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

  testWidgets('底部按钮横滑，滑到末尾停用可点截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await store.importScript(_script('t.one', '甲扩展'));
      await store.importScript(_script('t.two', '乙扩展'));
      await store.importScript(_script('t.three', '丙扩展'));
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot156'), child: navigator),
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

    final scroll = find.byKey(
      const ValueKey('extension-manage-actions-scroll'),
    );
    expect(scroll, findsOneWidget);
    expect(
      tester.widget<SingleChildScrollView>(scroll).scrollDirection,
      Axis.horizontal,
    );

    const keys = [
      'extension-multi-select-all',
      'extension-multi-move-group',
      'extension-multi-delete',
      'extension-multi-enable',
      'extension-multi-disable',
    ];
    for (final key in keys) {
      final action = find.byKey(ValueKey(key));
      expect(action, findsOneWidget);
      expect(tester.getSize(action).width, closeTo(81.25, 0.01));
      final icon = tester.widget<Icon>(
        find.descendant(of: action, matching: find.byType(Icon)),
      );
      expect(icon.size, 16);
    }
    // 按钮总宽超过底栏，末尾停用初始不在可视区内。
    final bar = find.byKey(const ValueKey('extension-selection-bar'));
    expect(
      tester.getCenter(find.byKey(ValueKey(keys.last))).dx,
      greaterThan(tester.getRect(bar).right),
    );

    await tester.tap(find.byKey(ValueKey(keys.first)));
    await tester.pump();
    expect(find.text('已选 3 / 3 个'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot156')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch156-extension-manage-bottom-scroll.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    await tester.drag(scroll, const Offset(-260, 0));
    await tester.pumpAndSettle();
    final disable = find.byKey(ValueKey(keys.last));
    expect(
      tester.getRect(disable).right,
      lessThanOrEqualTo(tester.getRect(bar).right),
    );
    await tester.tap(disable);
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if ((await store.list()).every((e) => !e.enabled)) break;
    }
    expect((await store.list()).every((e) => !e.enabled), isTrue);
    expect(tester.takeException(), isNull);
  });
}
