// 按钮网格首页已下线：config.home/getHome 声明忽略不报错，扩展首页
// 恒为分类行+列表；筛选/登录面板内 button/dropdown 混排保留。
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
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _script = r'''
var config = {
  id: "com.demo.panel", name: "面板书城", version: "1.0.0", type: "book",
  categories: [{ id: "all", title: "全部", filters: [
    { id: "kind", title: "类型", type: "dropdown", default: "manju",
      options: [ { id: "manju", title: "漫剧" },
                 { id: "movie", title: "电影" } ] },
    { id: "goRank", title: "去榜单", type: "button", row: "r1" },
    { id: "goNew", title: "最新", type: "button", row: "r1" }
  ] }, { id: "rank", title: "榜单" }],
  // 旧按钮网格首页声明：应被忽略，不渲染、不报错。
  home: [
    { id: "mine", title: "我的视频", type: "button", row: "r1" },
    { id: "feed", title: "推荐流", type: "button", categoryId: "all" }
  ],
  login: { title: "账号登录", fields: [
    { id: "line", title: "切换线路", type: "button" },
    { id: "username", label: "邮箱", type: "email", required: true,
      labelColor: "red", default: "demo@example.com" },
    { id: "password", label: "密码", type: "password", required: true,
      labelColor: "red" },
    { id: "doLogin", title: "登录账号", type: "button", row: "act" },
    { id: "doRegister", title: "注册账号", type: "button", row: "act" }
  ] }
};
async function getHome(values) { return config.home; }
moli.event.on("button.tap", async function (ctx) {
  if (ctx.place === "login" && ctx.buttonId === "doLogin") {
    if (!ctx.fields.password) return { message: "请填写密码" };
    localStorage.setItem("user", ctx.fields.username);
    return { success: true, message: "欢迎 " + ctx.fields.username };
  }
  return { message: "点了 " + ctx.buttonId };
});
moli.event.on("login.check", async function () {
  var u = localStorage.getItem("user");
  return { loggedIn: !!u, username: u || undefined };
});
async function search(key, page) { return [{ id: "1", title: "示例书" }]; }
async function explore(categoryId, filters, page) {
  return [{ id: "1", title: "分类:" + categoryId }];
}
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
  });
  tearDown(() => db.close());

  testWidgets('home 声明忽略走分类列表，筛选/登录 button+dropdown 保留', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ext = await store.importScript(_script);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: RepaintBoundary(
          key: const ValueKey('shot'),
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: ExtensionHomePage(extension: ext),
          ),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining('分类:all').evaluate().isNotEmpty) break;
    }
    // 分类行+列表，无按钮网格首页元素。
    expect(find.textContaining('分类:all'), findsOneWidget);
    expect(find.text('我的视频'), findsNothing);
    expect(find.text('推荐流'), findsNothing);
    await _shot(tester, 'batch17-extension-home-list.png');

    // 点分类开分类+筛选同面板（无单独筛选按钮）：
    // dropdown + button 混排保留，面板内可换分类。
    expect(find.byKey(const ValueKey('extension-home-filter')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('extension-home-category')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('extension-filter-category-all')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-filter-category-rank')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-filter-dropdown-kind')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-filter-button-goRank')),
      findsOneWidget,
    );
    await _shot(tester, 'batch17-extension-filter-panel.png');
    // 面板内换到无筛选分类：字段区提示未声明，换回字段恢复。
    await tester.tap(
      find.byKey(const ValueKey('extension-filter-category-rank')),
    );
    await tester.pumpAndSettle();
    expect(find.text('该分类未声明筛选'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('extension-filter-category-all')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('extension-filter-dropdown-kind')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('extension-filter-apply')));
    await tester.pumpAndSettle();

    // 登录抽屉：button 混排保留，无底部提交钮。
    await tester.tap(find.byKey(const ValueKey('extension-home-login')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('extension-login-button-line')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('extension-login-submit')), findsNothing);
    await tester.enterText(
      find.byKey(const ValueKey('extension-login-field-password')),
      'secret',
    );
    await tester.tap(
      find.byKey(const ValueKey('extension-login-button-doLogin')),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('extension-login-button-line'))
          .evaluate()
          .isEmpty) {
        break;
      }
    }
    expect((await store.loginStatus(ext))?.username, 'demo@example.com');
  });
}

Future<void> _shot(WidgetTester tester, String name) async {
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
