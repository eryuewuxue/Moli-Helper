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
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/library/stats_screen.dart';
import 'package:moli_reader/features/onboarding/welcome_flow.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _script = '''
var config = {
  id: "com.demo.big", name: "大书城", version: "1.0.0", type: "book",
  description: "演示扩展", icon: "📚",
  categories: [{ id: "hot", title: "热门总榜" }]
};
async function search(key, page) {
  return [{ id: "https://example.com/book/1", title: "斗破苍穹", author: "天蚕土豆", latest: "第3000章" }];
}
async function explore(categoryId, filters, page) {
  return [{ id: "https://example.com/book/1", title: "斗破苍穹", author: "天蚕土豆" }];
}
async function getDetail(item) { return { ...item, intro: "简介内容，少年逆袭。" }; }
async function getChapters(item) {
  var out = [];
  for (var i = 1; i <= 3000; i++) {
    out.push({ id: "https://example.com/ch/" + i, title: "第" + i + "章" });
  }
  return out;
}
async function getContent(chapter, item) { return "正文内容。"; }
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
      home: RepaintBoundary(key: const ValueKey('shot'), child: child),
    ),
  );

  testWidgets('详情统一骨架+圆形书架切换+多功能+3000章虚拟化+首页搜索右上+多选入口常驻+欢迎页截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    const item = ExtensionItem(
      id: 'https://example.com/book/1',
      title: '斗破苍穹',
      author: '天蚕土豆',
      latest: '第3000章',
    );

    // 扩展页：扩展工具右上常驻（batch134）。
    await tester.pumpWidget(wrap(const ExtensionDiscoverPage()));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('extension-tools')), findsOneWidget);
    expect(find.byKey(const ValueKey('extension-multi-select')), findsNothing);

    // 扩展首页：搜索右上圆钮；发现搜索输入框扩展声明才有
    // （batch183），本演示扩展未声明 discoverSearch 故不显示。
    await tester.pumpWidget(wrap(ExtensionHomePage(extension: ext)));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('extension-home-search')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extension-discover-search-input')),
      findsNothing,
    );
    await _shoot(tester, 'batch5-extension-home.png');

    // 详情页：目录底栏 + 圆形书架键 + 多功能键；3000 章只构建可见行。
    await tester.pumpWidget(
      wrap(ExtensionDetailPage(extension: ext, item: item)),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2500)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('extension-detail-toc')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extension-detail-add-shelf')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('extension-detail-more')), findsOneWidget);
    expect(find.text('第3000章'), findsNothing);
    await _shoot(tester, 'batch5-detail.png');

    // 圆形键加入书架，再点移除。
    await tester.tap(find.byKey(const ValueKey('extension-detail-add-shelf')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2500)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    var onShelf = false;
    await tester.runAsync(() async {
      onShelf = await store.isOnShelf(ext.config.id, item.id);
    });
    expect(onShelf, isTrue);
    // 等「已加入书架」提示条消失再点圆钮，避免被提示条挡住。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(seconds: 2)),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    final ink = tester.widget<InkWell>(
      find.byKey(const ValueKey('extension-detail-add-shelf')),
    );
    ink.onTap?.call();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('移除书架？'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('extension-detail-remove-confirm')),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() async {
      onShelf = await store.isOnShelf(ext.config.id, item.id);
    });
    expect(onShelf, isFalse);

    // 多功能抽屉。
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('extension-detail-more')));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('刷新详情与目录'), findsOneWidget);
    expect(find.text('复制链接'), findsOneWidget);
    await _shoot(tester, 'batch5-detail-more.png');
    await tester.tapAt(const Offset(200, 100));
    await tester.pump(const Duration(milliseconds: 400));

    // 欢迎页新文案。
    await tester.pumpWidget(wrap(WelcomeFlow(onAgree: () async {})));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('茉莉助手'), findsWidgets);
    expect(find.text('视听'), findsNothing);
    expect(find.text('漫画'), findsNothing);
    await _shoot(tester, 'batch5-welcome.png');

    // 统计页：页签恢复页内形态（非底部悬浮固定条）。
    await tester.pumpWidget(wrap(StatsScreen(repository: repo)));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await _shoot(tester, 'batch5-stats.png');

    // 设置首页内置浏览器入口。
    await tester.pumpWidget(wrap(SettingsScreen(repository: repo)));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('内置浏览器'), findsOneWidget);
    await _shoot(tester, 'batch5-settings-browser.png');
  });
}
