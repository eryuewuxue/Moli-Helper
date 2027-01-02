// Batch11/21: 详情页任何入口显示一致——同一本已入架扩展书，
// 扩展入口与书架入口同分区（简介；阅读进度/书籍档案/查看书签/
// 编辑书籍正文行已删，编辑在右上菜单、书签在目录页签）、同竖三点、同多功能抽屉
// 项序且无清除 Cookie/初始化扩展（该项已移终端页，batch235 改名）。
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
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _script = '''
var config = { id: "com.demo.batch11", name: "演示书城", version: "1.0.0",
  type: "book", description: "演示", icon: "📚",
  categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) { return explore("", {}, page); }
async function explore(c, f, page) {
  return [{ id: "b1", title: "茉莉与旧书页", author: "沈知白" }];
}
async function getDetail(item) {
  return { ...item, kind: "玄幻", tags: ["江湖", "成长", "治愈"],
    wordCount: 123456, score: 9.1,
    latest: "第30章 夜话",
    intro: "旧书页里夹着一朵干茉莉，少年循着花香走进江湖，也走回故乡。" };
}
async function getChapters(item) {
  var out = [];
  for (var i = 1; i <= 30; i++) out.push({ id: "c" + i, title: "第" + i + "章" });
  return out;
}
async function getContent(chapter, item) { return "正文内容，茉莉花开。"; }
''';

Future<void> _shoot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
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

  const menuLabels = ['继续寻宝', '刷新详情与目录', '复制链接', '编辑书籍', '置顶', '移除书架'];

  Future<List<String>> openDrawerAndCollect(
    WidgetTester tester,
    Key moreKey,
    String shot,
  ) async {
    expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
    expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
    await tester.tap(find.byKey(moreKey));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.text('清除 Cookie'), findsNothing);
    expect(find.text('初始化扩展'), findsNothing);
    final labels = <String>[
      for (final label in menuLabels)
        if (find.text(label).evaluate().isNotEmpty) label,
    ];
    await _shoot(tester, shot);
    // 点抽屉外关闭。
    await tester.tapAt(const Offset(206, 80));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    return labels;
  }

  testWidgets('batch11 两入口详情一致截图 + 竖三点抽屉无清除 Cookie/初始化扩展', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late InstalledExtension ext;
    late String shelfId;
    const item = ExtensionItem(id: 'b1', title: '茉莉与旧书页', author: '沈知白');
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
      final detail = await store.getDetail(ext, item);
      final chapters = await store.getChapters(ext, detail);
      shelfId = await store.addToShelf(ext, detail, chapters);
      await repo.saveProgress(
        bookId: shelfId,
        chapterIndex: 12,
        blockIndex: 0,
        charOffset: 0,
        percent: 0.42,
        finished: false,
      );
      await controller.reload();
    });

    // ---- 扩展入口 ----
    await tester.pumpWidget(
      wrap(ExtensionDetailPage(extension: ext, item: item)),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byKey(const ValueKey('detail-tags')).evaluate().isNotEmpty)
        break;
    }
    expect(find.text('阅读进度'), findsNothing);
    expect(find.text('书籍档案'), findsNothing);
    expect(find.byKey(const ValueKey('detail-bookmarks-link')), findsNothing);
    expect(find.text('查看书签'), findsNothing);
    expect(find.byKey(const ValueKey('detail-edit-link')), findsNothing);
    expect(find.text('编辑书籍'), findsNothing);
    // 居中排版：封面 124×170，书名/作者/来源/简介中心对齐页心。
    expect(
      tester.getSize(find.byKey(const ValueKey('detail-cover'))),
      const Size(124, 170),
    );
    for (final k in [
      'detail-cover',
      'detail-title',
      'detail-author',
      'detail-source',
      'detail-intro',
    ]) {
      expect(
        tester.getCenter(find.byKey(ValueKey(k))).dx,
        closeTo(206, 1),
        reason: k,
      );
    }
    expect(find.byKey(const ValueKey('detail-tags')), findsOneWidget);
    expect(find.text('江湖'), findsOneWidget);
    expect(
      tester.getCenter(find.byKey(const ValueKey('detail-tags'))).dx,
      closeTo(206, 1),
    );
    await _shoot(tester, 'batch23-detail-extension.png');
    final extLabels = await openDrawerAndCollect(
      tester,
      const ValueKey('extension-detail-more'),
      'batch11-detail-extension-drawer.png',
    );
    expect(extLabels, menuLabels);

    // ---- 书架入口（同一本书）----
    await tester.pumpWidget(
      wrap(BookDetailScreen(bookId: shelfId, onRead: (_) {})),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byKey(const ValueKey('detail-tags')).evaluate().isNotEmpty)
        break;
    }
    expect(find.text('阅读进度'), findsNothing);
    expect(find.text('书籍档案'), findsNothing);
    expect(find.byKey(const ValueKey('detail-bookmarks-link')), findsNothing);
    expect(find.text('查看书签'), findsNothing);
    expect(find.byKey(const ValueKey('detail-edit-link')), findsNothing);
    expect(find.text('编辑书籍'), findsNothing);
    expect(
      tester.getSize(find.byKey(const ValueKey('detail-cover'))),
      const Size(124, 170),
    );
    for (final k in [
      'detail-cover',
      'detail-title',
      'detail-author',
      'detail-source',
      'detail-intro',
    ]) {
      expect(
        tester.getCenter(find.byKey(ValueKey(k))).dx,
        closeTo(206, 1),
        reason: k,
      );
    }
    expect(find.byKey(const ValueKey('detail-tags')), findsOneWidget);
    expect(find.text('江湖'), findsOneWidget);
    expect(
      tester.getCenter(find.byKey(const ValueKey('detail-tags'))).dx,
      closeTo(206, 1),
    );
    await _shoot(tester, 'batch23-detail-shelf.png');
    final shelfLabels = await openDrawerAndCollect(
      tester,
      const ValueKey('detail-more-button'),
      'batch11-detail-shelf-drawer.png',
    );
    expect(shelfLabels, extLabels);
  });
}
