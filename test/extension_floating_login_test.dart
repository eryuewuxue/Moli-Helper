import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';

const _loginScript = '''
var config = {
  id: "com.demo.login", name: "登录书城", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门" }],
  search: { placeholder: "搜书名" },
  login: { title: "账号登录", fields: [
    { id: "username", label: "用户名", type: "text" },
    { id: "password", label: "密码", type: "password" }
  ] }
};
moli.event.on("login.submit", async function (ctx) {
  return { success: true, message: "欢迎 " + ctx.fields.username };
});
async function search(key, page) { return [{ id: "1", title: "斗破苍穹" }]; }
async function explore(categoryId, filters, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

const _plainScript = '''
var config = {
  id: "com.demo.plain", name: "无登录书城", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门" }]
};
async function search(key, page) { return [{ id: "1", title: "斗破苍穹" }]; }
async function explore(categoryId, filters, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

void main() {
  testWidgets('discover floating buttons + drawer without subtitles', (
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
    late InstalledExtension loginExt;
    late InstalledExtension plainExt;
    await tester.runAsync(() async {
      loginExt = await store.importScript(_loginScript);
      plainExt = await store.importScript(_plainScript);
    });

    Widget wrap(Widget child) => MultiProvider(
      providers: [
        ChangeNotifierProvider<LibraryController>.value(value: controller),
        Provider<ExtensionStore>.value(value: store),
      ],
      child: MaterialApp(theme: MoliTheme.light(), home: child),
    );

    // 扩展页：搜索/+ 右下悬浮，位置与「我的」页一致（insets 为 0）。
    await tester.pumpWidget(wrap(const ExtensionDiscoverPage()));
    await tester.pump(const Duration(milliseconds: 300));
    final plus = find.byKey(const ValueKey('extension-plus'));
    final search = find.byKey(const ValueKey('extension-search'));
    expect(plus, findsOneWidget);
    expect(search, findsOneWidget);
    expect(tester.getBottomRight(plus), const Offset(412 - 18, 915 - 112));
    expect(tester.getSize(plus), const Size(56, 56));
    expect(tester.getCenter(search).dx, tester.getCenter(plus).dx);
    expect(tester.getBottomRight(search).dy, 915 - 180);

    // + 抽屉与「我的」页同一个导入抽屉，无管理/布局/分类、无小字。
    await tester.tap(plus);
    await tester.pumpAndSettle();
    expect(find.text('导入本地文件'), findsOneWidget);
    expect(find.text('导入 JS 扩展'), findsOneWidget);
    expect(find.text('扩展管理'), findsNothing);
    expect(find.text('扩展布局'), findsNothing);
    expect(find.text('扩展分类'), findsNothing);
    expect(find.textContaining('当前：'), findsNothing);
    await tester.tapAt(const Offset(206, 120));
    await tester.pumpAndSettle();

    // 扩展首页（有登录）：悬浮层 + 蓝色登录块，抽屉提交 emit login.submit。
    await tester.pumpWidget(wrap(ExtensionHomePage(extension: loginExt)));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('登录书城'), findsOneWidget);
    expect(find.byKey(const ValueKey('extension-home-back')), findsOneWidget);
    expect(find.byKey(const ValueKey('extension-home-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('extension-home-login')), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
    expect(find.textContaining('切换分类'), findsNothing);
    expect(find.text('热门'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('extension-home-login')));
    await tester.pumpAndSettle();
    expect(find.text('账号登录'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('extension-login-field-username')),
      'alice',
    );
    await tester.enterText(
      find.byKey(const ValueKey('extension-login-field-password')),
      'secret',
    );
    await tester.tap(find.byKey(const ValueKey('extension-login-submit')));
    // 步进 pump：emit 完成 + 抽屉关闭动画；不用 pumpAndSettle，
    // 它会把 toast 的显示时长一并耗完。
    for (var i = 0; i < 20; i++) {
      // batch116: JS 在后台 isolate，步进须给真实时间投递消息。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('欢迎 alice').evaluate().isNotEmpty) break;
    }
    expect(find.text('欢迎 alice'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('账号登录'), findsNothing);

    // 无登录扩展：不显示登录块。
    await tester.pumpWidget(wrap(ExtensionHomePage(extension: plainExt)));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('extension-home-login')), findsNothing);
    expect(find.text('登录'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
