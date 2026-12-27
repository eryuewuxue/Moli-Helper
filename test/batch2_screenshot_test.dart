import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/search_history.dart';
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _script = '''
var config = {
  id: "com.demo.books", name: "示例书城", version: "1.0.0", type: "book",
  description: "纯 JS 扩展演示", icon: "📚",
  categories: [{ id: "hot", title: "热门总榜" }, { id: "new", title: "最新上架" }],
  search: { placeholder: "搜书名或作者", hotKeywords: ["斗破苍穹"] },
  login: { title: "示例书城", fields: [
    { id: "user", type: "text", label: "账号" },
    { id: "pass", type: "password", label: "密码" }
  ] }
};
const BOOKS = [
  { id: "1", title: "斗破苍穹", author: "天蚕土豆", kind: "玄幻", latest: "第1663章" },
  { id: "2", title: "诡秘之主", author: "爱潜水的乌贼", kind: "奇幻", latest: "完结" },
  { id: "3", title: "剑来", author: "烽火戏诸侯", kind: "仙侠", latest: "连载中" }
];
async function search(key, page) { return BOOKS; }
async function explore(categoryId, filters, page) { return BOOKS; }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文示例。"; }
''';

Future<void> _shoot(WidgetTester tester, String key, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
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
  testWidgets('batch2 screenshots', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final store = ExtensionStore(repo);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);

    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
      await SearchHistoryStore.instance.load(repo);
      await SearchHistoryStore.instance.add('诡秘之主');
      await SearchHistoryStore.instance.add('斗破苍穹');
      await repo.insertParsedBook(
        ParsedBook(
          id: 'edit-book',
          title: '茉莉测试书',
          author: '作者',
          format: 'txt',
          fileName: 'test.txt',
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [
                for (var i = 0; i < 16; i++)
                  ContentBlock.paragraph('茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，窗外的雨声一阵一阵。'),
              ],
            ),
          ],
        ),
      );
    });

    Widget wrap(Widget child, String key) => MultiProvider(
      providers: [
        ChangeNotifierProvider<LibraryController>.value(value: controller),
        Provider<ExtensionStore>.value(value: store),
      ],
      child: MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: ValueKey(key), child: navigator),
        home: child,
      ),
    );

    // 扩展页：右下悬浮搜索/+
    await tester.pumpWidget(wrap(const ExtensionDiscoverPage(), 'disc'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('extension-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('extension-plus')), findsOneWidget);
    await _shoot(tester, 'disc', 'batch2-extension-page.png');

    // + 抽屉与「我的」页同一个导入抽屉：大标题+功能项无小字
    await tester.tap(find.byKey(const ValueKey('extension-plus')));
    await tester.pumpAndSettle();
    expect(find.text('导入本地书籍'), findsOneWidget);
    expect(find.text('导入 JS 扩展'), findsOneWidget);
    await _shoot(tester, 'disc', 'batch2-extension-drawer.png');
    await tester.tapAt(const Offset(206, 120));
    await tester.pumpAndSettle();

    // 扩展首页悬浮层 + 登录蓝块
    await tester.pumpWidget(wrap(ExtensionHomePage(extension: ext), 'home'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('extension-home-login')), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
    await _shoot(tester, 'home', 'batch2-extension-home.png');

    // 搜索页：历史长按多选
    await tester.pumpWidget(wrap(const ShelfSearchScreen(), 'shelf'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.longPress(
      find.byKey(const ValueKey('shelf-search-history-斗破苍穹')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('shelf-search-history-delete')),
      findsOneWidget,
    );
    await _shoot(tester, 'shelf', 'batch2-search-history.png');
    await tester.tap(find.byKey(const ValueKey('shelf-search-history-cancel')));
    await tester.pumpAndSettle();

    // 搜索范围抽屉
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope')));
    await tester.pumpAndSettle();
    expect(find.text('搜索范围'), findsWidgets);
    await _shoot(tester, 'shelf', 'batch2-search-scope.png');
    await tester.tapAt(const Offset(206, 120));
    await tester.pumpAndSettle();

    // 编辑正文恢复原文
    final book = await repo.getBook('edit-book');
    await tester.pumpWidget(
      wrap(ReaderScreen(book: book!, repository: repo), 'reader'),
    );
    Future<void> settle([int ms = 600]) async {
      var remaining = ms;
      while (remaining > 0) {
        final step = remaining > 50 ? 50 : remaining;
        await tester.pump(Duration(milliseconds: step));
        remaining -= step;
      }
      await tester.pump(const Duration(milliseconds: 60));
    }

    await settle(400);
    await tester.tapAt(const Offset(206, 450));
    await settle();
    await tester.tap(find.byKey(const ValueKey('reader-more')));
    await settle();
    await tester.tap(find.byKey(const ValueKey('reader-edit-content')));
    await settle();
    expect(find.byKey(const ValueKey('reader-edit-restore')), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('reader-edit-field')),
      '改动后的正文。',
    );
    await tester.pump();
    await _shoot(tester, 'reader', 'batch2-edit-restore.png');
  });
}
