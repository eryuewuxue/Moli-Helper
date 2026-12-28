import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _script = '''
var config = { id: "com.demo.batch8", name: "演示书城", version: "1.0.0",
  type: "book", description: "演示", icon: "📚",
  search: { placeholder: "搜书名", hotKeywords: ["斗破苍穹", "凡人修仙传"] },
  categories: [{ id: "hot", title: "热门" }] };
async function search(key, page) {
  return [{ id: "1", title: "茉莉与旧书页", author: "沈知白" }];
}
async function explore(c, f, page) { return search("", page); }
async function getDetail(item) {
  return { ...item, kind: "玄幻", latest: "第30章", intro: "旧书页里夹着一朵干茉莉。" };
}
async function getChapters(item) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(chapter, item) { return "正文"; }
''';

Future<void> _shoot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File(
      '$_outDir/$name',
    ).writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;
  late LibraryController controller;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Widget wrap(Widget child) => MultiProvider(
    providers: [
      Provider<ExtensionStore>.value(value: store),
      ChangeNotifierProvider<LibraryController>.value(value: controller),
    ],
    child: MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, navigator) =>
          RepaintBoundary(key: const ValueKey('shot'), child: navigator),
      home: child,
    ),
  );

  testWidgets('batch8 截图：详情预览/聚合搜索/单扩展搜索', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    await tester.pumpWidget(
      wrap(
        ExtensionDetailPage(
          extension: ext,
          item: const ExtensionItem(id: '1', title: '茉莉与旧书页', author: '沈知白'),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await _shoot(tester, 'batch8-detail-preview.png');
    expect(find.byKey(const ValueKey('extension-detail-read')), findsOneWidget);

    await tester.pumpWidget(wrap(const ShelfSearchScreen()));
    await tester.pump(const Duration(milliseconds: 400));
    await _shoot(tester, 'batch8-aggregate-search.png');

    await tester.pumpWidget(wrap(ExtensionSearchPage(extension: ext)));
    await tester.pump(const Duration(milliseconds: 400));
    await _shoot(tester, 'batch8-single-search.png');
    expect(find.text('热门搜索'), findsNothing);
  });
}
