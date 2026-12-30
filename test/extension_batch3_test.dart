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
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/search_history.dart';
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String name, {String marker = '一'}) =>
    '''
var config = {
  id: "$id", name: "$name", version: "1.0.0", type: "book",
  description: "演示扩展", icon: "📚",
  categories: [{ id: "hot", title: "热门总榜" }]
};
async function search(key, page) {
  return [{ id: "1", title: key + "之书$marker", author: "作者甲", latest: "第2章" }];
}
async function explore(categoryId, filters, page) {
  return [{ id: "1", title: "热门之书$marker", author: "作者甲" }];
}
async function getDetail(item) { return { ...item, intro: "这是一段简介。" }; }
async function getChapters(item) {
  return [{ id: "c1", title: "第一章" }, { id: "c2", title: "第二章" }];
}
async function getContent(chapter, item) { return "正文内容$marker，茉莉花开。"; }
''';

const _brokenScript = '''
var config = {
  id: "com.demo.broken", name: "坏扩展", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门" }]
};
async function search(key, page) { throw new Error("搜索接口 HTTP 403：被拦"); }
async function explore(categoryId, filters, page) {
  return [{ id: "9", title: "发现之书", author: "作者乙" }];
}
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "发现正文。"; }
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

  test('reorder 持久化顺序，未提及的跟在后面', () async {
    await store.importScript(_script('com.demo.a', '甲扩展'));
    await store.importScript(_script('com.demo.b', '乙扩展'));
    await store.importScript(_script('com.demo.c', '丙扩展'));
    await store.reorder(['com.demo.c', 'com.demo.a']);
    final ids = (await store.list()).map((e) => e.config.id).toList();
    expect(ids, ['com.demo.c', 'com.demo.a', 'com.demo.b']);
    // 新 store 实例读同一库，顺序仍在。
    final again = await ExtensionStore(repo).list();
    expect(again.map((e) => e.config.id), ids);
  });

  test('setEnabledMany / removeMany 批量生效', () async {
    await store.importScript(_script('com.demo.a', '甲扩展'));
    await store.importScript(_script('com.demo.b', '乙扩展'));
    await store.importScript(_script('com.demo.c', '丙扩展'));
    await store.setEnabledMany({'com.demo.a', 'com.demo.c'}, false);
    var list = await store.list();
    expect(list.map((e) => e.enabled), [false, true, false]);
    await store.setEnabledMany({'com.demo.a'}, true);
    list = await store.list();
    expect(list.map((e) => e.enabled), [true, true, false]);
    await store.removeMany({'com.demo.b', 'com.demo.c'});
    list = await store.list();
    expect(list.map((e) => e.config.id), ['com.demo.a']);
  });

  test('updateScript：校验通过保存生效，失败不落库，id 不许改', () async {
    final ext = await store.importScript(_script('com.demo.a', '甲扩展'));
    await store.setEnabled(ext.config.id, false);

    final updated = await store.updateScript(
      'com.demo.a',
      _script('com.demo.a', '甲扩展新版', marker: '二'),
    );
    expect(updated.config.name, '甲扩展新版');
    expect(updated.enabled, isFalse); // 启停保留
    final items = await store.search(updated, '我的', 1);
    expect(items.single.title, '我的之书二'); // 新脚本立即生效

    // 语法错误：抛错且原脚本保留。
    await expectLater(
      store.updateScript('com.demo.a', 'var config = {'),
      throwsA(isA<FormatException>()),
    );
    var list = await store.list();
    expect(list.single.config.name, '甲扩展新版');

    // 改 id：拒绝且不落库。
    await expectLater(
      store.updateScript('com.demo.a', _script('com.demo.other', '别人')),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('config.id 不能修改'),
        ),
      ),
    );
    list = await store.list();
    expect(list.single.config.id, 'com.demo.a');
  });

  test('debugExtension 全链通过并逐行报告', () async {
    final ext = await store.importScript(_script('com.demo.a', '甲扩展'));
    final lines = <String>[];
    final result = await store.debugExtension(ext, '我的', onLine: lines.add);
    expect(result.passed, 5);
    expect(result.total, 5);
    final text = lines.join('\n');
    expect(text, contains('开始调试《甲扩展》'));
    expect(text, contains('关键词「我的」'));
    expect(text, contains('✓ 搜索'));
    expect(text, contains('《我的之书一》'));
    expect(text, contains('✓ 发现'));
    expect(text, contains('✓ 详情'));
    expect(text, contains('✓ 目录'));
    expect(text, contains('返回 2 章'));
    expect(text, contains('✓ 正文'));
    expect(text, contains('正文内容一'));
    expect(text, contains('5/5 步通过'));
  });

  test('debugExtension 搜索失败不拖垮发现与后续链，错误原文透出', () async {
    final ext = await store.importScript(_brokenScript);
    final lines = <String>[];
    final result = await store.debugExtension(ext, '我的', onLine: lines.add);
    expect(result.passed, 4);
    expect(result.total, 5);
    final text = lines.join('\n');
    expect(text, contains('✗ 搜索'));
    expect(text, contains('失败'));
    expect(text, contains('搜索接口 HTTP 403：被拦'));
    expect(text, contains('✓ 发现'));
    expect(text, contains('✓ 正文'));
    expect(text, contains('4/5 步通过'));
  });

  test('aggregateSearch onlyExtensionIds 只搜勾选扩展', () async {
    await store.importScript(_script('com.demo.a', '甲扩展'));
    await store.importScript(_script('com.demo.b', '乙扩展', marker: '乙'));
    final entries = await store.aggregateSearch(
      '斗破',
      1,
      onlyExtensionIds: {'com.demo.b'},
    );
    expect(entries.length, 1);
    expect(entries.single.sources.single.extension.config.id, 'com.demo.b');
  });

  testWidgets('扩展页多选/拖动手柄/终端图标 + 终端调试页 + 范围多选截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late InstalledExtension extA;
    await tester.runAsync(() async {
      extA = await store.importScript(_script('com.demo.a', '示例书城'));
      await store.importScript(
        _script('com.demo.b', '这是一个名字特别特别长的演示书库扩展', marker: '乙'),
      );
      await store.importScript(_script('com.demo.c', '第三书站', marker: '丙'));
      await SearchHistoryStore.instance.load(repo);
      await SearchHistoryStore.instance.add('斗破苍穹');
    });

    Widget wrap(Widget child, String key) => MultiProvider(
      providers: [
        ChangeNotifierProvider<LibraryController>.value(value: controller),
        Provider<ExtensionStore>.value(value: store),
      ],
      child: MaterialApp(
        key: UniqueKey(),
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: ValueKey(key), child: navigator),
        home: child,
      ),
    );

    // 扩展页：卡片终端图标 + 拖动手柄 + 右上多选。
    await tester.pumpWidget(wrap(const ExtensionDiscoverPage(), 'disc'));
    await tester.pump(const Duration(milliseconds: 400));
    // 多选入口右上常驻可见（batch6 恢复），长按菜单也可进入。
    expect(
      find.byKey(const ValueKey('extension-multi-select')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-terminal-com.demo.a')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-drag-com.demo.a')),
      findsOneWidget,
    );
    // 名字只占一行：长名字横向滚动查看，不换行、不截断；
    // 列表不显示类型/版本/描述信息行。
    final nameScroll = find.byKey(
      const ValueKey('extension-name-scroll-com.demo.b'),
    );
    expect(nameScroll, findsOneWidget);
    expect(
      tester.widget<SingleChildScrollView>(nameScroll).scrollDirection,
      Axis.horizontal,
    );
    final nameText = tester.widget<Text>(
      find.descendant(of: nameScroll, matching: find.byType(Text)),
    );
    expect(nameText.maxLines, 1);
    expect(nameText.softWrap, isFalse);
    expect(nameText.overflow, isNot(TextOverflow.ellipsis));
    expect(find.textContaining('演示扩展'), findsNothing);
    expect(find.textContaining('v1.0.0'), findsNothing);
    await _shoot(tester, 'disc', 'batch3-extension-page.png');
    await _shoot(tester, 'disc', 'batch15-extension-list.png');

    // 拖动手柄换位置：把第一张拖到第二张下方，顺序持久化。
    final handle = find.byKey(const ValueKey('extension-drag-com.demo.a'));
    final cardB = find.byKey(const ValueKey('extension-card-com.demo.b'));
    final dy = tester.getCenter(cardB).dy - tester.getCenter(handle).dy + 40;
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 100));
    for (var i = 1; i <= 10; i++) {
      await gesture.moveBy(Offset(0, dy / 10));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    final order = await tester.runAsync(
      () async => (await store.list()).map((e) => e.config.id).toList(),
    );
    expect(order!.first, isNot('com.demo.a'));

    // 多选：长按卡片菜单进入，底部悬浮栏四动作 + 选择全部 + 返回退出。
    await tester.longPress(
      find.byKey(const ValueKey('extension-card-com.demo.a')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('extension-selection-bar')),
      findsOneWidget,
    );
    expect(find.text('选择全部'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(find.text('启用'), findsOneWidget);
    expect(find.text('停用'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('extension-card-com.demo.b')));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个'), findsOneWidget);
    await _shoot(tester, 'disc', 'batch3-extension-multi.png');
    await tester.tap(find.byKey(const ValueKey('extension-multi-select-all')));
    await tester.pumpAndSettle();
    expect(find.text('已选 3 个'), findsOneWidget);
    // 停用所选后退出多选；列表只显示图标与名字（无类型/版本/
    // 描述/已停用信息行），启停状态由开关呈现，三张卡开关全关。
    await tester.tap(find.byKey(const ValueKey('extension-multi-disable')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('extension-selection-bar')), findsNothing);
    expect(find.textContaining('已停用'), findsNothing);
    expect(find.textContaining('演示扩展'), findsNothing);
    expect(find.textContaining('v1.0.0'), findsNothing);
    final switches = tester.widgetList<Switch>(find.byType(Switch)).toList();
    expect(switches, hasLength(3));
    expect(switches.every((s) => !s.value), isTrue);
    // 重新多选 + 返回键退出多选（不退出页面）。
    await tester.longPress(
      find.byKey(const ValueKey('extension-card-com.demo.a')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('extension-selection-bar')),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('extension-selection-bar')), findsNothing);
    expect(find.text('我的扩展'), findsOneWidget);

    // 终端入口页：调试与编辑分开两个二级页。先进调试页跑全链。
    await tester.pumpWidget(
      wrap(ExtensionTerminalPage(extension: extA, store: store), 'term'),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('extension-terminal-open-debug')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-terminal-open-edit')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('extension-terminal-open-debug')),
    );
    await tester.pumpAndSettle();
    final keyword = tester.widget<TextField>(
      find.byKey(const ValueKey('extension-terminal-keyword')),
    );
    expect(keyword.controller!.text, '我的');
    await tester.tap(find.byKey(const ValueKey('extension-terminal-run')));
    for (var i = 0; i < 40; i++) {
      // batch116: JS 在后台 isolate，步进须给真实时间投递消息。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining('5/5 步通过').evaluate().isNotEmpty) break;
    }
    expect(find.textContaining('5/5 步通过'), findsOneWidget);
    expect(find.textContaining('✓ 搜索'), findsOneWidget);
    await _shoot(tester, 'term', 'batch3-terminal.png');
    // 返回入口页，进源码编辑页改源码保存生效；改坏保存报错不落库。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('extension-terminal-open-edit')),
    );
    await tester.pumpAndSettle();
    expect(find.text('编辑源码'), findsWidgets);
    final sourceField = find.byKey(const ValueKey('extension-terminal-source'));
    tester.widget<TextField>(sourceField).controller!.text = _script(
      'com.demo.a',
      '示例书城',
      marker: '改',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('extension-terminal-save')));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('源码已保存，立即生效').evaluate().isNotEmpty) break;
    }
    expect(find.text('源码已保存，立即生效'), findsOneWidget);
    tester.widget<TextField>(sourceField).controller!.text = 'var config = {';
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('extension-terminal-save')));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('extension-terminal-save-error'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    expect(
      find.byKey(const ValueKey('extension-terminal-save-error')),
      findsOneWidget,
    );
    final saved = await tester.runAsync(() => store.list());
    expect(
      saved!.firstWhere((e) => e.config.id == 'com.demo.a').script,
      contains('正文内容改'),
    );

    // 搜索范围多选抽屉截图（先重新启用扩展，书架+各扩展勾选态）。
    await tester.runAsync(
      () => store.setEnabledMany({
        'com.demo.a',
        'com.demo.b',
        'com.demo.c',
      }, true),
    );
    await tester.pumpWidget(wrap(const ShelfSearchScreen(), 'shelf'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope')));
    await tester.pumpAndSettle();
    expect(find.text('搜索范围'), findsOneWidget);
    expect(find.byType(Checkbox), findsWidgets);
    await _shoot(tester, 'shelf', 'batch3-search-scope.png');
  });
}
