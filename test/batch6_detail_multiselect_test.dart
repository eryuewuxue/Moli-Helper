// Batch6: ① 书架详情与扩展详情同一共享骨架（同尺寸同数据量级
// 截图并排 + 几何一致断言）② 扩展详情删平铺目录，目录按钮开
// 阅读器 ContentsSheet 选章进阅读（未入架先入架）③ 扩展页右上
// 多选入口恢复（checklist 图标）+ 底栏动作保留。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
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
import 'package:moli_reader/features/reader/contents_sheet.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/book_cover.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _bookId = 'https://example.com/book/1';

String _script(String id, String name) =>
    '''
var config = {
  id: "$id", name: "$name", version: "1.0.0", type: "book",
  description: "演示扩展", icon: "📚",
  categories: [{ id: "hot", title: "热门总榜" }]
};
async function search(key, page) {
  return [{ id: "$_bookId", title: "茉莉与旧书页", author: "沈知白" }];
}
async function explore(categoryId, filters, page) {
  return [{ id: "$_bookId", title: "茉莉与旧书页", author: "沈知白" }];
}
async function getDetail(item) {
  return { ...item, kind: "玄幻", wordCount: 123456, score: 9.1,
    latest: "第30章 夜话",
    intro: "旧书页里夹着一朵干茉莉，少年循着花香走进江湖，也走回故乡。\\n这是一个关于书、江湖与归途的故事。" };
}
async function getChapters(item) {
  var out = [];
  for (var i = 1; i <= 30; i++) {
    out.push({ id: "https://example.com/ch/" + i, title: "章节标题第" + i + "回" });
  }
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
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$name').writeAsBytes(bytes!.buffer.asUint8List());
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

  void setSize(WidgetTester tester) {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> seedLocalBook() async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: _bookId,
            title: '茉莉与旧书页',
            author: const Value('沈知白'),
            format: 'txt',
            fileName: '茉莉与旧书页.txt',
            totalWords: const Value(123456),
            addedAt: 1000,
          ),
        );
    for (var i = 0; i < 30; i++) {
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: _bookId,
              idx: i,
              title: '章节标题第${i + 1}回',
              blocksJson: '[]',
              wordCount: const Value(4000),
            ),
          );
    }
    await repo.saveProgress(
      bookId: _bookId,
      chapterIndex: 12,
      blockIndex: 0,
      charOffset: 0,
      percent: 0.42,
      finished: false,
    );
    await controller.reload();
  }

  testWidgets('两详情同一骨架截图 + 扩展目录走阅读器抽屉选章', (tester) async {
    setSize(tester);
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script('com.demo.big', '大书城'));
    });
    const item = ExtensionItem(
      id: _bookId,
      title: '茉莉与旧书页',
      author: '沈知白',
      latest: '第30章 夜话',
    );

    // ---- 扩展详情 ----
    await tester.pumpWidget(
      wrap(ExtensionDetailPage(extension: ext, item: item)),
    );
    // 等详情+目录加载完（真 QuickJS 异步）。
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining('共 30 章').evaluate().isNotEmpty) break;
    }
    expect(find.textContaining('共 30 章'), findsOneWidget);
    expect(find.text('详情'), findsOneWidget);
    // 平铺目录已删：章节标题不在详情页正文出现。
    expect(find.text('章节标题第1回'), findsNothing);
    expect(find.text('章节标题第2回'), findsNothing);
    expect(find.byType(MoliBookDetailScaffold), findsOneWidget);
    final extCover = tester.getRect(find.byType(BookCover).first);
    final extTitle = tester.getTopLeft(find.text('茉莉与旧书页').first);
    final extToc = tester.getRect(
      find.byKey(const ValueKey('extension-detail-toc')),
    );
    final extRead = tester.getRect(
      find.byKey(const ValueKey('extension-detail-read')),
    );
    await _shoot(tester, 'batch6-detail-extension.png');

    // ---- 书架详情（同数据量级） ----
    await tester.runAsync(seedLocalBook);
    await tester.pumpWidget(
      wrap(BookDetailScreen(bookId: _bookId, onRead: (_) {})),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('详情'), findsOneWidget);
    expect(find.byType(MoliBookDetailScaffold), findsOneWidget);
    expect(find.text('章节标题第1回'), findsNothing);
    // 详情正文不再重复查看书签/编辑书籍行（书签在目录页签、
    // 编辑在右上多功能菜单）。
    expect(find.byKey(const ValueKey('detail-bookmarks-link')), findsNothing);
    expect(find.byKey(const ValueKey('detail-edit-link')), findsNothing);
    // 几何一致：封面尺寸/位置、书名位置、底栏目录/阅读位置。
    final shelfCover = tester.getRect(find.byType(BookCover).first);
    final shelfTitle = tester.getTopLeft(find.text('茉莉与旧书页').first);
    final shelfToc = tester.getRect(
      find.byKey(const ValueKey('detail-toc-button')),
    );
    final shelfRead = tester.getRect(
      find.byKey(const ValueKey('detail-read-button')),
    );
    expect(shelfCover, extCover);
    expect(shelfTitle.dx, closeTo(extTitle.dx, 0.6));
    expect(shelfTitle.dy, closeTo(extTitle.dy, 0.6));
    expect(shelfToc, extToc);
    expect(shelfRead, extRead);
    await _shoot(tester, 'batch6-detail-shelf.png');

    // 本地目录同样走阅读器 ContentsSheet。
    await tester.tap(find.byKey(const ValueKey('detail-toc-button')));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byType(ContentsSheet).evaluate().isNotEmpty) break;
    }
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ContentsSheet), findsOneWidget);
    expect(find.text('章节标题第13回'), findsWidgets);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    // 占位光圈无限动画，pumpAndSettle 永不结束，固定时长等关闭动画。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ContentsSheet), findsNothing);

    // ---- 扩展目录：未入架点目录 -> 入架 + 阅读器目录抽屉选章 ----
    // 先移除本地种子书，回到未入架状态（同 id）。
    // 删除前必须交替真实等待 + pump 排空：详情页/目录抽屉在
    // 假异步区发起的 Drift 查询，其完成回调也排在假区并占着
    // Drift 串行执行锁；若直接 runAsync 等删除，期间不 pump，
    // 回调永不执行，deleteBook 排在锁后死等（多版全量在此
    // 挂起的根因，单独复现 180 秒不返回）。
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(() async {
      await repo.deleteBook(_bookId);
      await controller.reload();
    });
    await tester.pumpWidget(
      wrap(ExtensionDetailPage(extension: ext, item: item)),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining('共 30 章').evaluate().isNotEmpty) break;
    }
    var onShelf = true;
    await tester.runAsync(() async {
      onShelf = await store.isOnShelf(ext.config.id, item.id);
    });
    expect(onShelf, isFalse);
    await tester.tap(find.byKey(const ValueKey('extension-detail-toc')));
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 150));
      if (find.byType(ContentsSheet).evaluate().isNotEmpty) break;
    }
    expect(find.byType(ContentsSheet), findsOneWidget);
    expect(find.text('章节标题第1回'), findsOneWidget);
    await tester.runAsync(() async {
      onShelf = await store.isOnShelf(ext.config.id, item.id);
    });
    expect(onShelf, isFalse, reason: '目录/阅读只建预览记录，不自动入架');
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await _shoot(tester, 'batch6-detail-extension-toc.png');
    // 选第 3 章进阅读器。
    await tester.tap(find.text('章节标题第3回'));
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byType(ReaderScreen).evaluate().isNotEmpty) break;
    }
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final reader = tester.widget<ReaderScreen>(find.byType(ReaderScreen));
    expect(reader.initialChapter, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('扩展页左上扩展工具入口可见 + 管理页底栏动作', (tester) async {
    setSize(tester);
    await tester.runAsync(() async {
      await store.importScript(_script('com.demo.a', '大书城'));
      await store.importScript(_script('com.demo.b', '小书屋'));
      await store.importScript(_script('com.demo.c', '旧书摊'));
    });
    await tester.pumpWidget(wrap(const ExtensionDiscoverPage()));
    await tester.pump(const Duration(milliseconds: 400));
    // 入口常驻可见，图标与我的工具一致。
    final entry = find.byKey(const ValueKey('extension-tools'));
    expect(entry, findsOneWidget);
    expect(
      find.descendant(of: entry, matching: find.byIcon(Icons.widgets_rounded)),
      findsOneWidget,
    );
    await _shoot(tester, 'batch6-extension-multiselect-entry.png');

    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('扩展管理'), findsOneWidget);
    expect(find.text('扩展分组'), findsOneWidget);
    await tester.tap(find.text('扩展管理'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('extension-selection-bar')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('extension-manage-com.demo.a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('extension-manage-com.demo.b')));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 / 3 个'), findsOneWidget);
    for (final label in ['选择全部', '移动分组', '删除', '启用', '停用']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('整组上移'), findsNothing);
    expect(find.text('整组下移'), findsNothing);
    await _shoot(tester, 'batch6-extension-multiselect.png');
    expect(tester.takeException(), isNull);
  });
}
