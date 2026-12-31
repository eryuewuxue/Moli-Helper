// batch160：扩展管理底部按钮与「我的管理」同大小（宽/高/图标/字号），
// 多出的动作横滑露出，滑动条保留。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/shelf_tools.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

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
  late LibraryRepository repo;
  late LibraryController controller;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    store = ExtensionStore(repo);
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  testWidgets('扩展管理底部按钮与我的管理同大小并截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'a',
            title: '茉莉与旧书页',
            author: const Value('沈知白'),
            format: 'txt',
            fileName: 'a.txt',
            addedAt: 1000,
          ),
        );
    await controller.reload();
    await tester.runAsync(() async {
      await store.importScript(_script('t.one', '甲扩展'));
      await store.importScript(_script('t.two', '乙扩展'));
    });

    Widget app(Widget home) => ChangeNotifierProvider<LibraryController>.value(
      value: controller,
      child: MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot160'), child: navigator),
        home: home,
      ),
    );

    // 我的管理：量「移动分组」胶囊按钮。
    await tester.pumpWidget(
      app(ShelfManagePage(controller: controller, onDetail: (_) {})),
    );
    await tester.pump(const Duration(milliseconds: 150));
    final shelfButton = find.ancestor(
      of: find.text('移动分组'),
      matching: find.byType(Material),
    );
    final shelfSize = tester.getSize(shelfButton.first);
    final shelfIcon = tester.widget<Icon>(
      find.descendant(of: shelfButton.first, matching: find.byType(Icon)),
    );
    final shelfText = tester.widget<Text>(find.text('移动分组'));

    // 扩展管理：量同名按钮，必须同宽同高同图标同字号。
    await tester.pumpWidget(app(ExtensionManagePage(store: store)));
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('甲扩展').evaluate().isNotEmpty) break;
    }
    expect(find.text('扩展管理'), findsOneWidget);
    final extButton = find.byKey(const ValueKey('extension-multi-move-group'));
    expect(tester.getSize(extButton), shelfSize);
    final extIcon = tester.widget<Icon>(
      find.descendant(of: extButton, matching: find.byType(Icon)),
    );
    expect(extIcon.size, shelfIcon.size);
    final extText = tester.widget<Text>(
      find.descendant(of: extButton, matching: find.byType(Text)),
    );
    expect(extText.style?.fontSize, shelfText.style?.fontSize);
    expect(extText.style?.fontWeight, shelfText.style?.fontWeight);

    // 七个动作同宽，末尾置底初始在栏外、横滑可达，滑动条常显。
    const keys = [
      'extension-multi-select-all',
      'extension-multi-move-group',
      'extension-multi-delete',
      'extension-multi-enable',
      'extension-multi-disable',
      'extension-multi-pin-top',
      'extension-multi-pin-bottom',
    ];
    for (final key in keys) {
      expect(tester.getSize(find.byKey(ValueKey(key))), shelfSize);
    }
    final bar = find.byKey(const ValueKey('extension-selection-bar'));
    expect(
      tester.getRect(find.byKey(ValueKey(keys.last))).left,
      greaterThan(tester.getRect(bar).right),
    );
    expect(
      find.byKey(const ValueKey('extension-manage-actions-scrollbar')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(ValueKey(keys.first)));
    await tester.pump();
    expect(find.text('已选 2 / 2 个'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot160')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch160-extension-manage-button-size.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    expect(tester.takeException(), isNull);
  });
}
