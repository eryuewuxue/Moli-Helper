// Batch7: ① 阅读器主菜单顶部下章节原网址胶囊 ② 同书书架/扩展
// 详情信息一致 ③ 扩展页多选钮随滚（ShelfRoundAction 42dp）
// ④ 长按整组拖动纯函数 ⑤ 登录块在分类块右边同行不重叠。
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
import 'package:moli_reader/features/library/shelf_tools.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _bookId = 'https://example.com/book/1';

String _script(String id, String name, {bool login = false}) =>
    '''
var config = {
  id: "$id", name: "$name", version: "1.0.0", type: "book",
  description: "演示扩展", icon: "📚",
  categories: [{ id: "hot", title: "热门总榜" }]
  ${login ? ', login: { title: "账号登录", fields: [{ id: "u", type: "text", label: "账号" }] }' : ''}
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
    intro: "旧书页里夹着一朵干茉莉，少年循着花香走进江湖，也走回故乡。" };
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
    LibraryRepository.extensionChapterFetcher = store.fetchChapterText;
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

  test('insertSelectedGroup 长按整组拖动落位', () {
    expect(insertSelectedGroup(['a', 'b', 'c', 'd', 'e'], {'b', 'd'}, 1, 3), [
      'a',
      'c',
      'b',
      'd',
      'e',
    ]);
    expect(insertSelectedGroup(['a', 'b', 'c', 'd', 'e'], {'b', 'd'}, 3, 0), [
      'b',
      'd',
      'a',
      'c',
      'e',
    ]);
    expect(insertSelectedGroup(['a', 'b'], {'a', 'b'}, 0, 1), ['a', 'b']);
  });

  testWidgets('多选钮随滚 + 登录块在分类右边 + 同书两详情一致 + 阅读器网址', (tester) async {
    setSize(tester);
    late InstalledExtension ext;
    late InstalledExtension loginExt;
    await tester.runAsync(() async {
      ext = await store.importScript(_script('com.demo.big', '大书城'));
      loginExt = await store.importScript(
        _script('com.demo.login', '登录书城', login: true),
      );
      for (var i = 0; i < 8; i++) {
        await store.importScript(_script('com.demo.x$i', '扩展$i'));
      }
    });

    // ---- 扩展页多选钮：ShelfRoundAction 42dp，随页面滚动移动 ----
    await tester.pumpWidget(wrap(const ExtensionDiscoverPage()));
    await tester.pump(const Duration(milliseconds: 400));
    final multi = find.byKey(const ValueKey('extension-multi-select'));
    expect(multi, findsOneWidget);
    expect(tester.getSize(multi), const Size(42, 42));
    expect(find.byType(ShelfRoundAction), findsOneWidget);
    final beforeY = tester.getTopLeft(multi).dy;
    await _shoot(tester, 'batch7-extension-page.png');
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -300));
    await tester.pumpAndSettle();
    final after = find.byKey(const ValueKey('extension-multi-select'));
    if (after.evaluate().isNotEmpty) {
      expect(tester.getTopLeft(after).dy, lessThan(beforeY - 100));
    }

    // ---- 扩展首页登录行：分类块右边、同行、不与搜索重叠 ----
    await tester.pumpWidget(wrap(ExtensionHomePage(extension: loginExt)));
    await tester.pump(const Duration(milliseconds: 600));
    final login = find.byKey(const ValueKey('extension-home-login'));
    final category = find.byKey(const ValueKey('extension-home-category'));
    final search = find.byKey(const ValueKey('extension-home-search'));
    expect(login, findsOneWidget);
    expect(category, findsOneWidget);
    final loginRect = tester.getRect(login);
    final catRect = tester.getRect(category);
    final searchRect = tester.getRect(search);
    expect(loginRect.left, greaterThanOrEqualTo(catRect.right));
    expect(loginRect.top, closeTo(catRect.top, 1));
    expect(loginRect.height, closeTo(catRect.height, 1));
    expect(loginRect.overlaps(searchRect), isFalse);
    await _shoot(tester, 'batch7-extension-home-login.png');

    // ---- 同书两详情信息一致 ----
    const item = ExtensionItem(
      id: _bookId,
      title: '茉莉与旧书页',
      author: '沈知白',
      kind: '玄幻',
      wordCount: 123456,
      score: 9.1,
      latest: '第30章 夜话',
      intro: '旧书页里夹着一朵干茉莉，少年循着花香走进江湖，也走回故乡。',
    );
    late String shelfId;
    await tester.runAsync(() async {
      final chapters = await store.getChapters(ext, item);
      shelfId = await store.addToShelf(ext, item, chapters);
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
    expect(find.byKey(const ValueKey('detail-author')), findsOneWidget);
    expect(find.text('玄幻'), findsOneWidget);
    expect(find.textContaining('最新：第30章 夜话'), findsOneWidget);
    expect(find.text('来源：大书城'), findsOneWidget);
    expect(find.textContaining('旧书页里夹着一朵干茉莉'), findsOneWidget);
    await _shoot(tester, 'batch7-detail-extension.png');

    await tester.pumpWidget(
      wrap(BookDetailScreen(bookId: shelfId, onRead: (_) {})),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('detail-author')), findsOneWidget);
    expect(find.text('玄幻'), findsOneWidget);
    expect(find.textContaining('最新：第30章 夜话'), findsOneWidget);
    expect(find.text('来源：大书城'), findsOneWidget);
    expect(find.textContaining('旧书页里夹着一朵干茉莉'), findsOneWidget);
    await _shoot(tester, 'batch7-detail-shelf.png');

    // ---- 阅读器主菜单顶部下章节网址胶囊 ----
    final book = await tester.runAsync(() => repo.getBook(shelfId));
    await tester.pumpWidget(wrap(ReaderScreen(book: book!, repository: repo)));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining('正文内容').evaluate().isNotEmpty) break;
    }
    // 点屏幕中央唤出主菜单：以胶囊祖先 AnimatedOpacity=1 为准
    // （菜单可能初始可见，盲点会把它关掉）。
    bool menuShown() {
      final capsule = find.byKey(const ValueKey('reader-chapter-url'));
      if (capsule.evaluate().isEmpty) return false;
      final opacity = find.ancestor(
        of: capsule,
        matching: find.byType(AnimatedOpacity),
      );
      if (opacity.evaluate().isEmpty) return true;
      return opacity.evaluate().every(
        (e) => (e.widget as AnimatedOpacity).opacity == 1,
      );
    }

    for (var i = 0; i < 4 && !menuShown(); i++) {
      await tester.tapAt(const Offset(206, 450));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump(const Duration(milliseconds: 600));
    }
    final urlCapsule = find.byKey(const ValueKey('reader-chapter-url'));
    expect(urlCapsule, findsOneWidget);
    expect(find.textContaining('https://example.com/ch/1'), findsOneWidget);
    await _shoot(tester, 'batch7-reader-url.png');
    expect(tester.takeException(), isNull);
  });
}
