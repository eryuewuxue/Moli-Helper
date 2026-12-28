// 海阔式声明式首页（按钮网格+下拉+分隔行）与登录面板按钮混排。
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
  id: "com.demo.home", name: "按钮网格书城", version: "1.0.0", type: "book",
  categories: [{ id: "all", title: "全部" }, { id: "rank", title: "榜单" }],
  home: [
    { id: "mine", title: "👤 我的视频", type: "button", row: "r1" },
    { id: "history", title: "📺 观看历史", type: "button", row: "r1" },
    { id: "feed", title: "🔥 推荐流", type: "button", categoryId: "all" },
    { id: "contentType", title: "内容类型", type: "dropdown",
      default: "manju", options: [
        { id: "manju", title: "🎞️ 漫剧" },
        { id: "movie", title: "🎬 电影" } ] },
    { id: "rankHead", title: "🔶·🔶· 🏆 榜单 ·🔶·🔶", type: "label" },
    { id: "rankHot", title: "推荐榜", type: "button",
      categoryId: "rank", row: "rk1" },
    { id: "rankAdapt", title: "改编榜", type: "button",
      categoryId: "rank", row: "rk1" },
    { id: "rankPlay", title: "热播榜", type: "button",
      categoryId: "rank", row: "rk2" },
    { id: "rankNew", title: "新剧榜", type: "button",
      categoryId: "rank", row: "rk2" },
    { id: "collect", title: "收藏榜", type: "button", categoryId: "rank" },
    { id: "catHead", title: "🔶·🔶· 📚 分类 ·🔶·🔶", type: "divider" },
    { id: "style", title: "【画风 · 4 个】", type: "button",
      categoryId: "all" }
  ],
  login: { title: "账号登录", fields: [
    { id: "line", title: "切换线路", type: "button" },
    { id: "srcSet", title: "书源设置", type: "button", row: "set" },
    { id: "segSet", title: "段评设置", type: "button", row: "set" },
    { id: "username", label: "邮箱", type: "email", required: true,
      labelColor: "red", default: "demo@example.com" },
    { id: "password", label: "密码", type: "password", required: true,
      labelColor: "red" },
    { id: "doLogin", title: "登录账号", type: "button", row: "act" },
    { id: "doRegister", title: "注册账号", type: "button", row: "act" },
    { id: "doLogout", title: "退出登录", type: "button", row: "act2" },
    { id: "backend", title: "用户后台", type: "button", row: "act2" }
  ] }
};
async function getHome(values) {
  // 动态表：内容类型决定画风按钮文案（联动刷新证据）。
  var t = (values && values.contentType) || "manju";
  var fields = JSON.parse(JSON.stringify(config.home));
  fields[fields.length - 1].title =
    t === "movie" ? "【电影 · 8 个】" : "【画风 · 4 个】";
  return fields;
}
moli.event.on("button.tap", async function (ctx) {
  localStorage.setItem("lastTap", JSON.stringify(ctx));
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
  return [{ id: "1",
    title: "分类:" + categoryId + " " + JSON.stringify(filters || {}) }];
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

  test('getHome dynamic fields + dropdown linkage values', () async {
    final ext = await store.importScript(_script);
    final home = await store.getHome(ext, const {});
    expect(home, isNotNull);
    expect(home!.fields.length, 12);
    expect(home.values['contentType'], 'manju');
    // 按钮/分隔行不进 values。
    expect(home.values.containsKey('mine'), isFalse);
    expect(home.values.containsKey('rankHead'), isFalse);
    final changed = await store.homeChanged(ext, 'contentType', {
      'contentType': 'movie',
    });
    expect(changed.fields.last.title, '【电影 · 8 个】');
    expect(changed.values['contentType'], 'movie');
  });

  testWidgets('home button grid + login button mix', (tester) async {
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
      if (find
          .byKey(const ValueKey('extension-home-panel-button-mine'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    // 按钮网格：一行两等宽；整行按钮；下拉行；分隔行。
    expect(
      find.byKey(const ValueKey('extension-home-panel-button-mine')),
      findsOneWidget,
    );
    final mineW = tester
        .getSize(find.byKey(const ValueKey('extension-home-panel-button-mine')))
        .width;
    final historyW = tester
        .getSize(
          find.byKey(const ValueKey('extension-home-panel-button-history')),
        )
        .width;
    expect(mineW, closeTo(historyW, 1));
    expect(find.text('内容类型'), findsOneWidget);
    expect(find.textContaining('漫剧'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extension-home-panel-label-rankHead')),
      findsOneWidget,
    );
    await _shot(tester, 'batch14-extension-home-grid.png');

    // 下拉变更联动：选电影后画风按钮文案刷新。
    await tester.tap(
      find.byKey(const ValueKey('extension-home-panel-dropdown-contentType')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('电影').last);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining('电影 · 8').evaluate().isNotEmpty) break;
    }
    expect(find.textContaining('电影 · 8'), findsOneWidget);

    // 点分类按钮进列表（带下拉值作 filters），可回首页。
    await tester.tap(
      find.byKey(const ValueKey('extension-home-panel-button-rankHot')),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining('分类:rank').evaluate().isNotEmpty) break;
    }
    expect(find.textContaining('"contentType":"movie"'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('extension-home-panel-back')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('extension-home-panel-button-mine')),
      findsOneWidget,
    );

    // 登录面板：按钮混排+红字标签，无底部提交钮。
    await tester.tap(find.byKey(const ValueKey('extension-home-login')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('extension-login-button-line')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-login-button-doRegister')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('extension-login-submit')), findsNothing);
    expect(find.text('邮箱'), findsOneWidget);
    expect(find.text('demo@example.com'), findsOneWidget);
    await _shot(tester, 'batch14-extension-login-buttons.png');
    // 按钮带当前字段值：填密码后点登录账号成功关抽屉。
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
    expect(
      find.byKey(const ValueKey('extension-login-button-line')),
      findsNothing,
    );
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
