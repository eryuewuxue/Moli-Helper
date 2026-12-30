// 声明式面板：筛选 select/multi/switch/text + getFilters 动态联动，
// 登录动态验证码 + login.check/logout。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _script = r'''
var config = {
  id: "com.demo.panels", name: "面板书城", version: "1.0.0", type: "book",
  categories: [{ id: "all", title: "全部", filters: [
    { id: "genre", title: "题材", type: "select", options: [
      { id: "xuanhuan", title: "玄幻" }, { id: "dushi", title: "都市" } ] }
  ] }],
  login: { title: "账号登录", submitText: "登录", fields: [
    { id: "username", label: "用户名", type: "text", required: true },
    { id: "password", label: "密码", type: "password", required: true },
    { id: "captcha", label: "验证码", type: "captcha", required: true }
  ] }
};
async function getFilters(categoryId, filters) {
  var genre = (filters && filters.genre) || "xuanhuan";
  return [
    { id: "genre", title: "题材", type: "select", options: [
      { id: "xuanhuan", title: "玄幻", row: "g", weight: 2 },
      { id: "dushi", title: "都市", row: "g", weight: 1 } ] },
    { id: "sub", title: "子分类", type: "select", dependsOn: "genre",
      options: genre === "dushi"
        ? [{ id: "shangzhan", title: "商战" }]
        : [{ id: "dongfang", title: "东方玄幻" }] },
    { id: "tags", title: "标签", type: "multi", options: [
      { id: "hot", title: "热门" }, { id: "finish", title: "完本" } ] },
    { id: "freeOnly", title: "只看免费", type: "switch", default: false,
      row: "misc", weight: 1 },
    { id: "keyword", title: "关键词", type: "text",
      row: "misc", weight: 2 }
  ];
}
var captchaSeq = 0;
async function getCaptcha(fieldId, values) {
  captchaSeq++;
  localStorage.setItem("captcha", "code" + captchaSeq);
  var svg = "<svg xmlns='http://www.w3.org/2000/svg' width='120' height='52'>"
    + "<rect width='120' height='52' fill='#eef2ff'/>"
    + "<text x='60' y='36' font-size='24' text-anchor='middle'>"
    + captchaSeq + "</text></svg>";
  return "data:image/svg+xml;base64," + btoa(svg);
}
moli.event.on("login.submit", async function (ctx) {
  if (ctx.fields.captcha !== localStorage.getItem("captcha")) {
    return { success: false, message: "验证码错误" };
  }
  localStorage.setItem("user", ctx.fields.username);
  return { success: true, message: "欢迎 " + ctx.fields.username };
});
moli.event.on("login.check", async function () {
  var user = localStorage.getItem("user");
  return { loggedIn: !!user, username: user || undefined };
});
moli.event.on("login.logout", async function () {
  localStorage.removeItem("user");
  return { success: true, message: "已登出" };
});
async function search(key, page) { return [{ id: "1", title: "示例书" }]; }
async function explore(categoryId, filters, page) {
  return [{ id: "1", title: "筛选:" + JSON.stringify(filters) }];
}
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;
  late InstalledExtension ext;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
    ext = await store.importScript(_script);
  });
  tearDown(() => db.close());

  test('getFilters dynamic options + filter.change linkage', () async {
    final fields = await store.getFilters(ext, 'all', {'genre': 'xuanhuan'});
    expect(fields.map((f) => f.id), [
      'genre',
      'sub',
      'tags',
      'freeOnly',
      'keyword',
    ]);
    expect(fields[1].options.single.value, 'dongfang');
    final changed = await store.filterChanged(ext, 'all', 'genre', {
      'genre': 'dushi',
      'sub': 'dongfang',
      'tags': ['hot', 'gone'],
      'freeOnly': true,
    });
    // 联动：子分类选项随题材刷新，失效选择回默认值，合法多选保留。
    expect(changed.fields[1].options.single.value, 'shangzhan');
    expect(changed.values['sub'], 'shangzhan');
    expect(changed.values['tags'], ['hot']);
    expect(changed.values['freeOnly'], true);
    final items = await store.explore(ext, 'all', changed.values, 1);
    expect(items.single.title, contains('"genre":"dushi"'));
  });

  test('captcha bytes + login check/logout', () async {
    final field = {'id': 'captcha', 'type': 'captcha'};
    final bytes1 = await store.getCaptcha(ext, field, {});
    expect(bytes1.length, greaterThan(50));
    final bytes2 = await store.getCaptcha(ext, field, {});
    expect(bytes2, isNot(equals(bytes1))); // 刷新换图
    expect((await store.loginStatus(ext))?.loggedIn, false);
    final result = await store.runtimeFor(ext).emit('login.submit', {
      'fields': {'username': 'alice', 'password': 'x', 'captcha': 'code2'},
    });
    expect((result as Map)['success'], true);
    final status = await store.loginStatus(ext);
    expect(status?.loggedIn, true);
    expect(status?.username, 'alice');
    await store.logout(ext);
    expect((await store.loginStatus(ext))?.loggedIn, false);
  });

  testWidgets('home filter drawer + login captcha sheet', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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
    for (var i = 0; i < 20; i++) {
      // batch116: JS 在后台 isolate，步进须给真实时间投递消息。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining('筛选:').evaluate().isNotEmpty) {
        break;
      }
    }
    // 无单独筛选按钮：点分类胶囊开分类+筛选同面板，登录保留。
    expect(find.byKey(const ValueKey('extension-home-filter')), findsNothing);
    expect(find.byKey(const ValueKey('extension-home-login')), findsOneWidget);
    expect(find.textContaining('切换分类'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('extension-home-category')));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('extension-filter-genre-dushi'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    // 单分类无可切换对象，分类行不占位（定版）。
    expect(
      find.byKey(const ValueKey('extension-filter-category-all')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('extension-filter-genre-dushi')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-filter-sub-dongfang')),
      findsOneWidget,
    );
    // 行权重：题材选项玄幻:都市 = 2:1 同行分宽。
    final xuanhuanW = tester
        .getSize(find.byKey(const ValueKey('extension-filter-genre-xuanhuan')))
        .width;
    final dushiW = tester
        .getSize(find.byKey(const ValueKey('extension-filter-genre-dushi')))
        .width;
    expect(xuanhuanW / dushiW, closeTo(2, 0.15));
    // 一行多字段：只看免费与关键词同行（纵坐标接近）。
    final freeY = tester
        .getCenter(
          find.byKey(const ValueKey('extension-filter-field-freeOnly')),
        )
        .dy;
    final keywordY = tester
        .getCenter(find.byKey(const ValueKey('extension-filter-field-keyword')))
        .dy;
    expect((freeY - keywordY).abs(), lessThan(40));
    await tester.tap(
      find.byKey(const ValueKey('extension-filter-genre-dushi')),
    );
    for (var i = 0; i < 20; i++) {
      // batch116: JS 在后台 isolate，步进须给真实时间投递消息。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('extension-filter-sub-shangzhan'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    // 联动：选都市后子分类变商战。
    expect(
      find.byKey(const ValueKey('extension-filter-sub-shangzhan')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('extension-filter-tags-hot')));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      final apply = tester.widget<FilledButton>(
        find.byKey(const ValueKey('extension-filter-apply')),
      );
      if (apply.onPressed != null) break;
    }
    await _shot(tester, 'batch13-extension-filter.png');
    await tester.tap(find.byKey(const ValueKey('extension-filter-apply')));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining('"genre":"dushi"').evaluate().isNotEmpty) {
        break;
      }
    }
    // ignore: avoid_print
    print(
      'TEXTS=' +
          find
              .byType(Text)
              .evaluate()
              .map((e) => (e.widget as Text).data ?? '')
              .join('|'),
    );
    expect(find.textContaining('"genre":"dushi"'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('extension-home-login')));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('账号登录').evaluate().isNotEmpty) break;
    }
    expect(find.text('账号登录'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extension-login-captcha-captcha')),
      findsOneWidget,
    );
    for (var i = 0; i < 20; i++) {
      // batch116: JS 在后台 isolate，步进须给真实时间投递消息。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byType(SvgPicture).evaluate().isNotEmpty) break;
    }
    expect(find.byType(SvgPicture), findsOneWidget);
    // 验证码行权重：输入框:图片 = 2:1。
    final inputW = tester
        .getSize(find.byKey(const ValueKey('extension-login-field-captcha')))
        .width;
    final imageW = tester
        .getSize(find.byKey(const ValueKey('extension-login-captcha-captcha')))
        .width;
    expect(inputW / imageW, closeTo(2, 0.2));
    await _shot(tester, 'batch13-extension-login-captcha.png');
    // 点图刷新换码（序号递增，图字节变化由 store 测试覆盖）。
    await tester.tap(
      find.byKey(const ValueKey('extension-login-captcha-captcha')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(SvgPicture), findsOneWidget);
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
