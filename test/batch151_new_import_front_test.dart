// batch151：刚导入文件排宝藏最前（最近阅读按打开/加入较新者）；
// 同类：新导入扩展排扩展列表最前，覆盖更新保位。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

String _script(String id, String name) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门" }] };
async function search(key, page) { return []; }
async function explore(categoryId, filters, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('moli_batch151');
    addTearDown(() => dir.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => dir.path,
        );
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Future<void> seed(
    String id,
    String title, {
    required int addedAt,
    int? lastOpenedAt,
  }) async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: id,
            title: title,
            author: const Value('作者'),
            format: 'txt',
            fileName: '$id.txt',
            addedAt: addedAt,
            lastOpenedAt: Value(lastOpenedAt),
          ),
        );
  }

  testWidgets('刚导入未打开排最前并截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await seed('old', '昨天读的书', addedAt: 100, lastOpenedAt: 900);
    await seed('older', '上周读的书', addedAt: 50, lastOpenedAt: 500);
    await seed('new', '刚导入的新书', addedAt: 1000);
    await controller.reload();
    expect(controller.visibleItems.map((e) => e.book.id), [
      'new',
      'old',
      'older',
    ]);
    expect((await repo.listShelf()).map((e) => e.book.id), [
      'new',
      'old',
      'older',
    ]);

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: const RepaintBoundary(
          key: ValueKey('shot151'),
          child: MoliApp(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot151')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch151-new-import-front.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });

  test('新导入扩展排最前，覆盖更新保位', () async {
    final store = ExtensionStore(repo);
    await store.importScript(_script('com.demo.a', '甲扩展'));
    await store.importScript(_script('com.demo.b', '乙扩展'));
    expect((await store.list()).map((e) => e.config.id), [
      'com.demo.b',
      'com.demo.a',
    ]);
    await store.importScript(_script('com.demo.a', '甲扩展新版'));
    expect((await store.list()).map((e) => e.config.id), [
      'com.demo.b',
      'com.demo.a',
    ]);
  });
}
