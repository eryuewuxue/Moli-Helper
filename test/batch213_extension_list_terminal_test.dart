// batch213：
// 1 扩展发现列表上拉加载只显底部页脚圈（顶部悬浮圈不叠加）；
// 4 config.version 非必填（缺省/空白/数字放行，显示兜底）；
// 5 终端编辑名称和注释写回源码并持久化（扩展/扩展+同页）；
// 6 发现页顶部名字长名左右滑动；
// 7 分类已选路径一行「短剧·最新·男频·重生」不显分级标题、可横滑。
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
import 'package:moli_reader/features/extensions/extension_config_patch.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

// 无 version、长名字、嵌套分类 + 分级筛选的演示扩展。
const _homeScript = r'''
var config = {
  id: "com.demo.batch213", name: "这是一个名字特别特别长的演示扩展书城聚合版",
  type: "book", icon: "📚", note: "旧注释一行",
  categories: [
    { id: "drama", title: "短剧", children: [
      { id: "latest", title: "最新", filters: [
        { id: "channel", title: "频道", type: "select", default: "male",
          options: [{ id: "male", title: "男频" }, { id: "female", title: "女频" }] },
        { id: "genre", title: "题材", type: "select", default: "rebirth",
          options: [{ id: "rebirth", title: "重生" }, { id: "travel", title: "穿越" }] }
      ] }
    ] }
  ]
};
async function search(key, page) { return []; }
async function explore(categoryId, filters, page) {
  if (page >= 2) {
    await new Promise(function (r) { setTimeout(r, 2500); });
    return [{ id: "p2", title: "第二页示例剧集", author: "作者乙" }];
  }
  return Array.from({ length: 24 }, function (_, i) {
    return { id: "e" + i, title: "示例剧集" + (i + 1), author: "作者甲", kind: "短剧" };
  });
}
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一集" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

const _plusScript = r'''
var config = {
  id: "com.demo.batch213plus", name: "演示扩展加", type: "aggregate",
  plus: true, note: "扩展加旧注释"
};
async function search(key, page) { return []; }
async function explore(c, f, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

Future<void> _shoot(WidgetTester tester, String name) async {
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

/// 等真实异步（JS isolate）结果落到界面：交替 pump 与真延时。
Future<void> _waitFor(
  WidgetTester tester,
  bool Function() condition, {
  String reason = '',
}) async {
  for (var i = 0; i < 120; i++) {
    if (condition()) return;
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  }
  fail('等待超时：$reason');
}

void main() {
  test('4 版本号非必填：缺省/空白/数字放行，显示兜底', () {
    Map<String, dynamic> base([Object? version, bool omit = false]) => {
      'id': 'com.demo.v',
      'name': '演示',
      'type': 'book',
      if (!omit) 'version': version,
    };
    expect(ExtensionConfig.fromJson(base(null, true)).version, '');
    expect(ExtensionConfig.fromJson(base(null, true)).versionDisplay, '未标版本');
    expect(ExtensionConfig.fromJson(base('  ')).version, '');
    expect(ExtensionConfig.fromJson(base(2)).version, '2');
    expect(ExtensionConfig.fromJson(base(1.5)).version, '1.5');
    expect(ExtensionConfig.fromJson(base(' 1.2.0 ')).version, '1.2.0');
    expect(ExtensionConfig.fromJson(base('1.2.0')).versionDisplay, '1.2.0');
  });

  test('5 源码改写：替换/插入/别名/赋值覆盖/嵌套不误伤', () {
    const script = r'''
var config = {
  id: "com.demo.x", name: '旧名', version: "1", type: "book",
  note: "旧注释，含}花括号与,逗号",
  categories: [{ id: "hot", name: "分类里的名字", title: "热门" }],
  pattern: /a{1,3},b/
};
async function search(k, p) { return []; }
''';
    final patched = patchExtensionConfigSource(
      script,
      name: '新"名字"',
      note: '第一行\n第二行',
    );
    expect(patched, contains(r'name: "新\"名字\""'));
    expect(patched, contains(r'note: "第一行\n第二行"'));
    expect(patched, contains('name: "分类里的名字"')); // 嵌套不误伤
    expect(patched, contains(r'pattern: /a{1,3},b/'));
    expect(patched, isNot(contains('旧名')));

    // 缺 note 时插入；清空注释置空串。
    const noNote =
        'var config = { id: "a", name: "甲", type: "book" };\n'
        'async function search(k, p) { return []; }';
    expect(
      patchExtensionConfigSource(noNote, name: '乙', note: '新注释'),
      contains('note: "新注释"'),
    );
    expect(
      patchExtensionConfigSource(script, name: '甲', note: '  '),
      contains('note: ""'),
    );

    // comment 别名与 config.name 赋值覆盖一并改写。
    const alias =
        'const config = { id: "a", name: "甲", type: "book", '
        'comment: "别名注释" };\nconfig.name = "覆盖名";\n'
        "config['note'] = '覆盖注释';";
    final aliasPatched = patchExtensionConfigSource(
      alias,
      name: '丙',
      note: '丁',
    );
    expect(aliasPatched, contains('comment: "丁"'));
    expect(aliasPatched, contains('config.name = "丙";'));
    expect(aliasPatched, contains("""config['note'] = "丁";"""));
    expect(aliasPatched, isNot(contains('覆盖名')));

    expect(
      () => patchExtensionConfigSource('var x = {};', name: '甲', note: ''),
      throwsFormatException,
    );
    expect(
      () => patchExtensionConfigSource(noNote, name: ' ', note: ''),
      throwsFormatException,
    );
  });

  test('7 已选路径一行：只显所选标签，不显分级标题/发现', () {
    final fields = ExtensionPanelField.parseList([
      {
        'id': 'channel',
        'title': '频道',
        'type': 'select',
        'options': [
          {'id': 'male', 'title': '男频'},
          {'id': 'female', 'title': '女频'},
        ],
      },
      {
        'id': 'genre',
        'title': '题材',
        'type': 'dropdown',
        'options': [
          {'id': 'rebirth', 'title': '重生'},
        ],
      },
      {
        'id': 'tags',
        'title': '标签',
        'type': 'multi',
        'options': [
          {'id': 'hot', 'title': '热门'},
        ],
      },
    ]);
    expect(
      extensionCategoryPathLabel(
        path: '短剧 · 最新',
        fields: fields,
        values: {'channel': 'male', 'genre': 'rebirth'},
      ),
      '短剧·最新·男频·重生',
    );
    expect(
      extensionCategoryPathLabel(
        path: '发现',
        fields: fields,
        values: {
          'channel': 'female',
          'tags': ['hot'],
        },
      ),
      '女频·重生·热门', // batch217 全级齐：题材无值显默认重生
    );
    // 与路径段重复的已选标签不重复拼。
    expect(
      extensionCategoryPathLabel(
        path: '男频 · 都市',
        fields: fields,
        values: {'channel': 'male'},
      ),
      '男频·都市·重生', // batch217 全级齐
    );
  });

  testWidgets('1/4/6/7 发现页：无版本导入、长名横滑、分类一行、上拉单圈', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late InstalledExtension ext;
    await tester.runAsync(() async {
      // 无 version 也能导入（此前校验拦截）。
      ext = await store.importScript(_homeScript);
    });
    expect(ext.config.version, '');

    await tester.pumpWidget(
      MultiProvider(
        providers: [Provider<ExtensionStore>.value(value: store)],
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot'), child: navigator),
          home: ExtensionHomePage(extension: ext),
        ),
      ),
    );
    await _waitFor(
      tester,
      () => find.text('示例剧集1').evaluate().isNotEmpty,
      reason: '发现列表首屏',
    );
    await tester.pump(const Duration(milliseconds: 300));

    // 7 分类胶囊已选路径一行，不显频道/题材等分级标题。
    expect(
      find.byKey(const ValueKey('extension-home-category-label')),
      findsOneWidget,
    );
    expect(find.text('短剧·最新·男频·重生'), findsOneWidget);
    expect(find.textContaining('频道'), findsNothing);
    expect(find.textContaining('题材'), findsNothing);

    // 6 顶部长名可左右滑动（拖动后滚动偏移变化）。
    final titleScroll = find.byKey(
      const ValueKey('extension-home-title-scroll'),
    );
    expect(titleScroll, findsOneWidget);
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: titleScroll, matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    await tester.drag(titleScroll, const Offset(-120, 0));
    await tester.pump(const Duration(milliseconds: 300));
    expect(scrollable.position.pixels, greaterThan(0));
    await _shoot(tester, 'batch213-home-title-category.png');

    // 1 往下滑动加载下一页：只有底部页脚一个圈，顶部无圈。
    for (var i = 0; i < 6; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -700));
      await tester.pump(const Duration(milliseconds: 250));
      if (find.byType(MoliSpinner).evaluate().isNotEmpty) break;
    }
    await _waitFor(
      tester,
      () => find.byType(MoliSpinner).evaluate().isNotEmpty,
      reason: '上拉加载页脚圈',
    );
    expect(
      find.byKey(const ValueKey('extension-home-loading')),
      findsNothing,
      reason: '上拉加载时顶部不叠加悬浮圈',
    );
    expect(find.byType(MoliSpinner), findsOneWidget, reason: '只留底部一处圈');
    await _shoot(tester, 'batch213-loadmore-single-spinner.png');

    await _waitFor(
      tester,
      () => find.text('第二页示例剧集').evaluate().isNotEmpty,
      reason: '第二页加载完成',
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(MoliSpinner), findsNothing);
  });

  testWidgets('5 终端编辑名称和注释：源码同步、持久化、扩展+同理', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late InstalledExtension ext;
    late InstalledExtension plusExt;
    await tester.runAsync(() async {
      ext = await store.importScript(_homeScript);
      plusExt = await store.importScript(_plusScript);
    });

    Widget wrap(InstalledExtension e) => MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, navigator) =>
          RepaintBoundary(key: const ValueKey('shot'), child: navigator),
      home: ExtensionTerminalPage(extension: e, store: store),
    );

    await tester.pumpWidget(wrap(ext));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('extension-terminal-open-name-note')),
      findsOneWidget,
    );
    expect(find.text('编辑名称和注释'), findsOneWidget);
    await _shoot(tester, 'batch213-terminal.png');

    await tester.tap(
      find.byKey(const ValueKey('extension-terminal-open-name-note')),
    );
    await tester.pumpAndSettle();
    expect(find.text('编辑名称和注释'), findsWidgets);
    await tester.enterText(
      find.byKey(const ValueKey('extension-name-note-name')),
      '改名后的演示扩展',
    );
    await tester.enterText(
      find.byKey(const ValueKey('extension-name-note-note')),
      '新注释第一行\n新注释第二行',
    );
    await _shoot(tester, 'batch213-terminal-edit.png');
    await tester.tap(find.byKey(const ValueKey('extension-name-note-save')));
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey('extension-name-note-save'))
          .evaluate()
          .isEmpty,
      reason: '保存后返回终端页',
    );
    await tester.pump(const Duration(milliseconds: 300));
    // 终端页同步新名与新注释。
    expect(find.textContaining('改名后的演示扩展'), findsWidgets);
    expect(find.textContaining('新注释第二行'), findsOneWidget);
    // 源码随之改变并持久化（store 重读）。
    late List<InstalledExtension> items;
    await tester.runAsync(() async => items = await store.list());
    final saved = items.firstWhere((e) => e.config.id == ext.config.id);
    expect(saved.config.name, '改名后的演示扩展');
    expect(saved.config.note, '新注释第一行\n新注释第二行');
    expect(saved.script, contains('name: "改名后的演示扩展"'));
    expect(saved.script, contains(r'note: "新注释第一行\n新注释第二行"'));
    expect(saved.script, isNot(contains('旧注释一行')));

    // 扩展+同一终端页同样可编辑。
    await tester.pumpWidget(wrap(plusExt));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(
      find.byKey(const ValueKey('extension-terminal-open-name-note')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('extension-name-note-name')),
      '扩展加新名字',
    );
    await tester.enterText(
      find.byKey(const ValueKey('extension-name-note-note')),
      '扩展加新注释',
    );
    await tester.tap(find.byKey(const ValueKey('extension-name-note-save')));
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey('extension-name-note-save'))
          .evaluate()
          .isEmpty,
      reason: '扩展+保存后返回终端页',
    );
    await tester.runAsync(() async => items = await store.list());
    final savedPlus = items.firstWhere((e) => e.config.id == plusExt.config.id);
    expect(savedPlus.config.name, '扩展加新名字');
    expect(savedPlus.config.note, '扩展加新注释');
    expect(savedPlus.script, contains('name: "扩展加新名字"'));
    // 清掉 snackbar 定时器，避免 teardown 悬挂。
    await tester.pump(const Duration(seconds: 5));
  });
}
