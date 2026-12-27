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
import 'package:moli_reader/features/library/stats_screen.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _script = '''
var config = {
  id: "com.demo.books", name: "示例书城", version: "1.0.0", type: "book",
  description: "纯 JS 扩展演示", icon: "📚",
  categories: [{ id: "hot", title: "热门" }, { id: "new", title: "最新" }],
  search: { placeholder: "搜书名或作者", hotKeywords: ["斗破苍穹"] },
  buttons: [{ id: "hi", place: "detail.actions", label: "打招呼" }]
};
const BOOKS = [
  { id: "1", title: "斗破苍穹", author: "天蚕土豆", kind: "玄幻", latest: "第1663章", intro: "这里是属于斗气的世界，没有花俏艳丽的魔法，有的，仅仅是繁衍到巅峰的斗气！" },
  { id: "2", title: "诡秘之主", author: "爱潜水的乌贼", kind: "奇幻", latest: "完结" },
  { id: "3", title: "剑来", author: "烽火戏诸侯", kind: "仙侠", latest: "连载中" }
];
async function search(key, page) { return BOOKS; }
async function explore(categoryId, filters, page) { return BOOKS; }
async function getDetail(item) { return { ...item, sections: [{ title: "相关推荐", items: [BOOKS[1]] }] }; }
async function getChapters(item) {
  return Array.from({length: 30}, (_, i) => ({ id: "c" + i, title: "第" + (i+1) + "章 示例章节" }));
}
async function getContent(chapter, item) { return "正文示例。"; }
''';

const _script2 = '''
var config = {
  id: "com.demo2.books", name: "演示书库", version: "1.0.0", type: "book",
  description: "第二个扩展", icon: "📖",
  categories: [{ id: "hot", title: "热门" }],
  search: { placeholder: "搜书名或作者", hotKeywords: [] }
};
async function search(key, page) {
  return [
    { id: "9", title: "斗破苍穹", author: "天蚕土豆", kind: "玄幻", latest: "完结" },
    { id: "10", title: "斗破苍穹外传", author: "天蚕土豆", kind: "玄幻" }
  ];
}
async function explore(categoryId, filters, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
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
  testWidgets('extension discover/home/detail/search screenshots', (
    tester,
  ) async {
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
      await store.importScript(_script2);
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

    await tester.pumpWidget(wrap(const ExtensionDiscoverPage(), 'disc'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('我的扩展'), findsOneWidget);
    expect(find.text('示例书城'), findsOneWidget);
    expect(find.text('演示书库'), findsOneWidget);
    await _shoot(tester, 'disc', 'extension-page.png');

    // 右下 + 与「我的」页同一个导入抽屉（无管理/布局/分类）
    await tester.tap(find.byKey(const ValueKey('extension-plus')));
    await tester.pumpAndSettle();
    expect(find.text('扩展管理'), findsNothing);
    expect(find.text('扩展布局'), findsNothing);
    expect(find.text('扩展分类'), findsNothing);
    expect(find.text('导入本地书籍'), findsOneWidget);
    expect(find.text('导入 JS 扩展'), findsOneWidget);
    await _shoot(tester, 'disc', 'extension-drawer.png');
    await tester.tap(find.text('导入 JS 扩展'));
    await tester.pumpAndSettle();
    expect(find.text('从文件导入 .js'), findsOneWidget);
    expect(find.text('粘贴代码导入'), findsOneWidget);
    await _shoot(tester, 'disc', 'extension-import.png');
    // 悬浮头无 AppBar 返回钮，用系统返回。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // 聚合搜索：同书两来源合并
    await tester.pumpWidget(
      wrap(const ExtensionAggregateSearchPage(initialQuery: '斗破苍穹'), 'agg'),
    );
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('斗破苍穹'), findsWidgets);
    expect(find.text('示例书城'), findsWidgets);
    expect(find.text('演示书库'), findsWidgets);
    await _shoot(tester, 'agg', 'extension-aggregate.png');

    // 统计标题
    await tester.pumpWidget(wrap(StatsScreen(repository: repo), 'stats'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('我的统计'), findsOneWidget);
    await _shoot(tester, 'stats', 'stats-my-title.png');

    await tester.pumpWidget(wrap(ExtensionHomePage(extension: ext), 'home'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('斗破苍穹'), findsWidgets);
    await _shoot(tester, 'home', 'extension-home.png');

    await tester.pumpWidget(
      wrap(
        ExtensionDetailPage(
          extension: ext,
          item: const ExtensionItem(
            id: '1',
            title: '斗破苍穹',
            author: '天蚕土豆',
            kind: '玄幻',
            latest: '第1663章',
            intro: '这里是属于斗气的世界，没有花俏艳丽的魔法，有的，仅仅是繁衍到巅峰的斗气！',
          ),
        ),
        'detail',
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('开始阅读'), findsOneWidget);
    await _shoot(tester, 'detail', 'extension-detail.png');

    await tester.pumpWidget(
      wrap(ExtensionSearchPage(extension: ext), 'search'),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('斗破苍穹'), findsWidgets);
    await _shoot(tester, 'search', 'extension-search.png');
  });
}
