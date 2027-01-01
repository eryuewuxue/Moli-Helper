// 点分类直接开分类+筛选同面板（无单独筛选按钮，登录保留）；
// 面板字段没写 row/weight 默认两个一行等宽、落单占满一行，
// 写了 row+weight 按声明；无筛选声明时分类照常切换。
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
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _script = r'''
var config = {
  id: "com.demo.catfilter", name: "分类筛选书城", version: "1.0.0",
  type: "book",
  categories: [
    { id: "hot", title: "热门", filters: [
      { id: "kind", title: "类型", type: "dropdown", default: "all",
        options: [{ id: "all", title: "全部" }, { id: "serial", title: "连载" }] },
      { id: "sort", title: "排序", type: "dropdown", default: "new",
        options: [{ id: "new", title: "最新" }, { id: "score", title: "评分" }] },
      { id: "onlyFree", title: "只看免费", type: "button" },
      { id: "wide", title: "宽按钮", type: "button", row: "act", weight: 2 },
      { id: "narrow", title: "窄按钮", type: "button", row: "act", weight: 1 }
    ] },
    { id: "rank", title: "榜单", filters: [
      { id: "period", title: "周期", type: "select", options: [
        { id: "day", title: "日榜" }, { id: "week", title: "周榜" },
        { id: "month", title: "月榜" } ] }
    ] }
  ],
  login: { title: "账号登录", fields: [
    { id: "username", label: "用户名", type: "text" },
    { id: "password", label: "密码", type: "password" }
  ] }
};
async function search(key, page) { return [{ id: "1", title: "示例书" }]; }
async function explore(categoryId, filters, page) {
  return [{ id: "1", title: "分类:" + categoryId + " " + JSON.stringify(filters) }];
}
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

const _plainScript = r'''
var config = {
  id: "com.demo.plaincat", name: "无筛选书城", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门" }, { id: "rank", title: "榜单" }]
};
async function search(key, page) { return [{ id: "1", title: "示例书" }]; }
async function explore(categoryId, filters, page) {
  return [{ id: "1", title: "分类:" + categoryId }];
}
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

String _miniScript(String id, String name, String version) =>
    '''
var config = { id: "$id", name: "$name", version: "$version", type: "book",
  categories: [{ id: "hot", title: "热门" }] };
async function search(key, page) { return []; }
async function explore(categoryId, filters, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

/// 多链接导入测试替身：bad 链接失败，其余按链接尾名生成扩展。
class _FakeImportStore extends ExtensionStore {
  _FakeImportStore(super.repository);
  @override
  Future<
    List<
      ({
        String url,
        InstalledExtension? extension,
        List<InstalledExtension> extensions,
        Object? error,
      })
    >
  >
  importFromUrls(
    List<String> urls, {
    Future<List<InstalledExtension>> Function(String url)? importer,
    void Function(
      int index,
      ({
        String url,
        InstalledExtension? extension,
        List<InstalledExtension> extensions,
        Object? error,
      })
      result,
    )?
    onResult,
  }) => super.importFromUrls(
    urls,
    onResult: onResult,
    importer:
        importer ??
        (url) async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (url.contains('bad')) {
            throw const FormatException('下载扩展失败：HTTP 404');
          }
          final name = url.split('/').last.replaceAll('.js', '');
          return [
            await importScript(_miniScript('com.demo.$name', name, '1.0.0')),
          ];
        },
  );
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
      ChangeNotifierProvider<LibraryController>.value(value: controller),
      Provider<ExtensionStore>.value(value: store),
    ],
    child: RepaintBoundary(
      key: const ValueKey('shot'),
      child: MaterialApp(theme: MoliTheme.light(), home: child),
    ),
  );

  Future<void> waitKey(WidgetTester tester, String key) async {
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byKey(ValueKey(key)).evaluate().isNotEmpty) return;
    }
    fail('未等到 key $key');
  }

  Future<void> waitText(WidgetTester tester, String text) async {
    for (var i = 0; i < 40; i++) {
      // batch116: JS 在后台 isolate，步进须给真实时间投递消息。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining(text).evaluate().isNotEmpty) return;
    }
    fail('未等到文本 $text');
  }

  test('rows: 默认两个一行、落单占满、声明 row+weight 按声明', () {
    final fields = ExtensionPanelField.parseList([
      {'id': 'a', 'type': 'button'},
      {'id': 'b', 'type': 'button'},
      {'id': 'c', 'type': 'button'},
      {'id': 'd', 'type': 'button', 'row': 'r', 'weight': 2},
      {'id': 'e', 'type': 'button', 'row': 'r', 'weight': 1},
      {'id': 'f', 'type': 'button', 'weight': 3},
      {'id': 'g', 'type': 'button'},
      {'id': 'h', 'type': 'button'},
      {'id': 'i', 'type': 'button'},
    ]);
    final rows = ExtensionPanelField.rows(fields);
    expect(rows.map((r) => r.map((f) => f.id).toList()).toList(), [
      ['a', 'b'],
      ['c'],
      ['d', 'e'],
      ['f'],
      ['g', 'h'],
      ['i'],
    ]);
    expect(rows[2].map((f) => f.weight), [2, 1]);
  });

  testWidgets('点分类开分类+筛选同面板，无筛选按钮，登录保留', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late InstalledExtension ext;
    await tester.runAsync(() async => ext = await store.importScript(_script));
    await tester.pumpWidget(wrap(ExtensionHomePage(extension: ext)));
    await waitText(tester, '分类:hot');

    // 分类胶囊显已选路径一行（batch213：分类+筛选已选标签，
    // 不显分级标题、全部不拼），右边只有登录，无单独筛选按钮。
    expect(find.text('热门·最新'), findsOneWidget);
    expect(find.textContaining('切换分类'), findsNothing);
    expect(find.textContaining('切换发现'), findsNothing);
    expect(find.byKey(const ValueKey('extension-home-filter')), findsNothing);
    expect(find.byKey(const ValueKey('extension-home-login')), findsOneWidget);
    await _shot(tester, 'batch44-extension-home-category-login.png');

    await tester.tap(find.byKey(const ValueKey('extension-home-category')));
    await waitKey(tester, 'extension-filter-category-hot');
    // 同面板：分类选择 + 筛选字段。
    expect(
      find.byKey(const ValueKey('extension-filter-category-hot')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-filter-category-rank')),
      findsOneWidget,
    );
    final kindW = tester
        .getSize(find.byKey(const ValueKey('extension-filter-dropdown-kind')))
        .width;
    final sortW = tester
        .getSize(find.byKey(const ValueKey('extension-filter-dropdown-sort')))
        .width;
    // 没写 row/weight：两个一行等宽。
    expect(kindW, closeTo(sortW, 1));
    expect(
      tester
          .getCenter(
            find.byKey(const ValueKey('extension-filter-dropdown-kind')),
          )
          .dy,
      closeTo(
        tester
            .getCenter(
              find.byKey(const ValueKey('extension-filter-dropdown-sort')),
            )
            .dy,
        1,
      ),
    );
    // 落单占满一行。
    final freeW = tester
        .getSize(find.byKey(const ValueKey('extension-filter-button-onlyFree')))
        .width;
    expect(freeW, greaterThan(kindW * 1.8));
    // 写了 row+weight：按 2:1 分宽。
    final wideW = tester
        .getSize(find.byKey(const ValueKey('extension-filter-button-wide')))
        .width;
    final narrowW = tester
        .getSize(find.byKey(const ValueKey('extension-filter-button-narrow')))
        .width;
    expect(wideW / narrowW, closeTo(2, 0.1));
    await _shot(tester, 'batch44-category-filter-panel.png');

    // 面板内换分类：字段换成榜单周期（选项默认两个一行、落单占满）。
    await tester.tap(
      find.byKey(const ValueKey('extension-filter-category-rank')),
    );
    await waitKey(tester, 'extension-filter-period-day');
    expect(
      find.byKey(const ValueKey('extension-filter-period-day')),
      findsOneWidget,
    );
    final dayW = tester
        .getSize(find.byKey(const ValueKey('extension-filter-period-day')))
        .width;
    final weekW = tester
        .getSize(find.byKey(const ValueKey('extension-filter-period-week')))
        .width;
    final monthW = tester
        .getSize(find.byKey(const ValueKey('extension-filter-period-month')))
        .width;
    expect(dayW, closeTo(weekW, 1));
    expect(monthW, greaterThan(dayW * 1.8));
    await _shot(tester, 'batch44-category-filter-panel-rank.png');

    await tester.tap(find.byKey(const ValueKey('extension-filter-apply')));
    await waitText(tester, '分类:rank');
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('榜单·日榜'), findsOneWidget);
  });

  test('同 id 覆盖更新保持原位置与启停状态', () async {
    await store.importScript(_miniScript('com.demo.a', '甲', '1.0.0'));
    final b = await store.importScript(_miniScript('com.demo.b', '乙', '1.0.0'));
    await store.importScript(_miniScript('com.demo.c', '丙', '1.0.0'));
    await store.reorder(['com.demo.c', 'com.demo.a', 'com.demo.b']);
    await store.setEnabled('com.demo.a', false);
    final updated = await store.importScript(
      _miniScript('com.demo.a', '甲新版', '2.0.0'),
    );
    final items = await store.list();
    expect(items.map((e) => e.config.id), [
      'com.demo.c',
      'com.demo.a',
      'com.demo.b',
    ]);
    expect(updated.config.name, '甲新版');
    expect(updated.config.version, '2.0.0');
    expect(updated.enabled, false);
    expect(items[1].enabled, false);
    expect(items[2].installedAt, b.installedAt);
  });

  test('多链接依次导入逐个报告，失败不阻断，同 id 覆盖保位', () async {
    await store.importScript(_miniScript('com.demo.x', '旧X', '1.0.0'));
    await store.importScript(_miniScript('com.demo.y', 'Y', '1.0.0'));
    await store.setEnabled('com.demo.x', false);
    final results = await store.importFromUrls(
      ['https://a/x.js', 'https://a/bad.js', 'https://a/z.js'],
      importer: (url) async {
        if (url.contains('bad')) {
          throw const FormatException('下载扩展失败：HTTP 404');
        }
        final name = url.split('/').last.replaceAll('.js', '');
        return [
          await store.importScript(
            _miniScript('com.demo.$name', name.toUpperCase(), '2.0.0'),
          ),
        ];
      },
    );
    expect(results.map((r) => r.extension?.config.id), [
      'com.demo.x',
      null,
      'com.demo.z',
    ]);
    expect(results[1].error, isNotNull);
    final items = await store.list();
    // 新导入排最前（batch151），覆盖保位：z 新导入居首，x/y 原位。
    expect(items.map((e) => e.config.id), [
      'com.demo.z',
      'com.demo.y',
      'com.demo.x',
    ]);
    final x = items.firstWhere((e) => e.config.id == 'com.demo.x');
    expect(x.enabled, false);
    expect(x.config.version, '2.0.0');
    // 链接拆分/粘贴识别。
    expect(
      ExtensionStore.parseImportLinks(' https://a/1.js \n\nhttps://a/2.js '),
      ['https://a/1.js', 'https://a/2.js'],
    );
    expect(ExtensionStore.isLinkList('https://a/1.js\nhttps://a/2.js'), true);
    expect(ExtensionStore.isLinkList('var config = {};'), false);
  });

  testWidgets('多行链接导入原位逐条进度与成功失败，自己返回', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fakeStore = _FakeImportStore(repo);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: fakeStore),
        ],
        child: RepaintBoundary(
          key: const ValueKey('shot'),
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () => Navigator.of(ctx).push(
                      MaterialPageRoute<bool>(
                        builder: (_) => const ExtensionImportPage(),
                      ),
                    ),
                    child: const Text('打开导入'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导入'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('extension-import-link')),
      'https://example.com/alpha.js\nhttps://example.com/bad.js\nhttps://example.com/beta.js',
    );
    await tester.tap(
      find.byKey(const ValueKey('extension-import-confirm-link')),
    );
    await tester.pump(const Duration(milliseconds: 150));
    // 按钮显进度不灰（onPressed 非空），逐条 pending 原位显示。
    expect(find.text('导入中 0/3'), findsWidgets);
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('extension-import-confirm-link')),
    );
    expect(button.onPressed, isNotNull);
    await _shot(tester, 'batch44-import-multi-progress.png');
    // 等逐个完成（光圈动画在，步进 pump 不用 pumpAndSettle）。
    for (var i = 0; i < 60; i++) {
      // batch116: JS 在后台 isolate，步进须给真实时间投递消息。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 200));
      if (find.text('导入完成：成功 2 / 3').evaluate().isNotEmpty) break;
    }
    expect(find.text('导入完成：成功 2 / 3'), findsOneWidget);
    expect(find.textContaining('导入成功「alpha」'), findsOneWidget);
    expect(find.textContaining('导入失败：'), findsOneWidget);
    expect(find.textContaining('导入成功「beta」'), findsOneWidget);
    // 成功不自动返回，仍在导入页。
    expect(find.text('导入 JS 扩展'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    await _shot(tester, 'batch44-import-multi-report.png');
    // 用户自己返回。
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('打开导入'), findsOneWidget);
    final items = await fakeStore.list();
    expect(items.map((e) => e.config.id), ['com.demo.beta', 'com.demo.alpha']);

    // 粘贴代码单导入：原位成功，不自动返回。
    await tester.tap(find.text('打开导入'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('extension-import-paste')),
      _miniScript('com.demo.pasted', '粘贴扩展', '1.0.0'),
    );
    tester.view.physicalSize = const Size(412, 2400);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(
      find.byKey(const ValueKey('extension-import-confirm-paste')),
    );
    for (var i = 0; i < 60; i++) {
      // batch116: JS 在后台 isolate，步进须给真实时间投递消息。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 200));
      if (find.textContaining('导入成功「粘贴扩展」').evaluate().isNotEmpty) {
        break;
      }
    }
    expect(find.textContaining('导入成功「粘贴扩展」'), findsOneWidget);
    expect(find.text('导入 JS 扩展'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('打开导入'), findsOneWidget);
  });

  testWidgets('无筛选声明时分类照常切换', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late InstalledExtension ext;
    await tester.runAsync(
      () async => ext = await store.importScript(_plainScript),
    );
    await tester.pumpWidget(wrap(ExtensionHomePage(extension: ext)));
    await waitText(tester, '分类:hot');
    await tester.tap(find.byKey(const ValueKey('extension-home-category')));
    await waitKey(tester, 'extension-category-rank');
    expect(find.text('分类'), findsOneWidget);
    expect(find.textContaining('切换分类'), findsNothing);
    await _shot(tester, 'batch44-category-only-sheet.png');
    await tester.tap(find.text('榜单'));
    await waitText(tester, '分类:rank');
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('榜单'), findsOneWidget);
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
