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
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String name, {bool noisy = false}) =>
    '''
var config = {
  id: "$id", name: "$name", version: "1.0.0", type: "book",
  description: "演示扩展", icon: "📚",
  categories: [{ id: "hot", title: "热门总榜" }]
};
async function search(key, page) {
  ${noisy ? 'for (var i = 0; i < 80; i++) console.log("第" + i + "行日志，面板滚动测试填充");' : ''}
  return [{ id: "1", title: key + "之书", author: "作者甲", latest: "第2章" }];
}
async function explore(categoryId, filters, page) {
  return [{ id: "1", title: "热门之书", author: "作者甲" }];
}
async function getDetail(item) { return { ...item, intro: "简介。" }; }
async function getChapters(item) {
  return [{ id: "c1", title: "第一章" }, { id: "c2", title: "第二章" }];
}
async function getContent(chapter, item) { return "正文内容。"; }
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

  test('moveSelectedIds 整组移动保持相对顺序', () {
    // 连续整组上移/下移一格。
    expect(moveSelectedIds(['a', 'b', 'c', 'd'], {'b', 'c'}, -1), [
      'b',
      'c',
      'a',
      'd',
    ]);
    expect(moveSelectedIds(['a', 'b', 'c', 'd'], {'b', 'c'}, 1), [
      'a',
      'd',
      'b',
      'c',
    ]);
    // 非连续同步移动一格逐步聚拢。
    expect(moveSelectedIds(['a', 'b', 'c', 'd', 'e'], {'b', 'd'}, -1), [
      'b',
      'a',
      'd',
      'c',
      'e',
    ]);
    // 已到边缘不动。
    expect(moveSelectedIds(['a', 'b', 'c'], {'a', 'b'}, -1), ['a', 'b', 'c']);
    expect(moveSelectedIds(['a', 'b', 'c'], {'b', 'c'}, 1), ['a', 'b', 'c']);
    // 全选/空选不变。
    expect(moveSelectedIds(['a', 'b'], {'a', 'b'}, 1), ['a', 'b']);
    expect(moveSelectedIds(['a', 'b'], {}, 1), ['a', 'b']);
  });

  testWidgets('终端拆分两页 + 调试面板可滚动 + 多选整组移动 + 悬浮代表页截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late InstalledExtension extA;
    await tester.runAsync(() async {
      extA = await store.importScript(
        _script('com.demo.a', '示例书城', noisy: true),
      );
      await store.importScript(_script('com.demo.b', '演示书库'));
      await store.importScript(_script('com.demo.c', '第三书站'));
      await store.importScript(_script('com.demo.d', '第四书站'));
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

    // 终端入口页：调试/编辑两个入口。
    await tester.pumpWidget(
      wrap(ExtensionTerminalPage(extension: extA, store: store), 'term'),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('调试扩展'), findsOneWidget);
    expect(find.text('编辑源码'), findsOneWidget);
    await _shoot(tester, 'term', 'batch4-terminal-hub.png');

    // 调试页：长日志面板可上下滚动。
    await tester.tap(
      find.byKey(const ValueKey('extension-terminal-open-debug')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('extension-terminal-run')));
    for (var i = 0; i < 120; i++) {
      // batch116: JS 在后台 isolate，步进须给真实时间投递消息。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining('8/8 步通过').evaluate().isNotEmpty) break;
    }
    await tester.scrollUntilVisible(
      find.textContaining('8/8 步通过'),
      200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('extension-terminal-panel-text')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.textContaining('8/8 步通过'), findsOneWidget);
    final panelList = find.byKey(
      const ValueKey('extension-terminal-panel-text'),
    );
    expect(panelList, findsOneWidget);
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: panelList, matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(200));
    // 自动滚动默认开，跑完停在底部。
    expect(
      scrollable.position.pixels,
      closeTo(scrollable.position.maxScrollExtent, 2),
    );
    // 手动上滑：面板真的能滑，自动滚动随之关。
    await tester.drag(panelList, const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(
      scrollable.position.pixels,
      lessThan(scrollable.position.maxScrollExtent - 40),
    );
    final autoSwitch = tester.widget<Switch>(
      find.byKey(const ValueKey('extension-terminal-autoscroll')),
    );
    expect(autoSwitch.value, isFalse);
    await _shoot(tester, 'term', 'batch4-debug-scroll.png');

    // 返回入口，进编辑页截图。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('extension-terminal-open-edit')),
    );
    await tester.pumpAndSettle();
    // 编辑入口进源码编辑页
    expect(find.text('编辑源码'), findsWidgets);
    expect(
      find.byKey(const ValueKey('extension-terminal-source')),
      findsOneWidget,
    );
    await _shoot(tester, 'term', 'batch4-source-edit.png');

    // 扩展管理多选整组移动：选 b、c，长按拖动整组下移，顺序
    // 持久化；底栏不再有整组上移/下移按键。
    await tester.pumpWidget(wrap(const ExtensionDiscoverPage(), 'disc'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('extension-tools')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('扩展管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('extension-manage-com.demo.b')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('extension-manage-com.demo.c')));
    await tester.pumpAndSettle();
    expect(find.text('整组上移'), findsNothing);
    expect(find.text('整组下移'), findsNothing);
    await _shoot(tester, 'disc', 'batch4-multi-group-move.png');
    // 长按 b 起拖，整组（b、c）合并块跟随，拖到 d 下方松手。
    final start = tester.getCenter(
      find.byKey(const ValueKey('extension-manage-com.demo.b')),
    );
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 700));
    for (var i = 0; i < 16; i++) {
      await gesture.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 300));
    await gesture.up();
    await tester.pumpAndSettle();
    final order = await tester.runAsync(
      () async => (await store.list()).map((e) => e.config.id).toList(),
    );
    expect(order, ['com.demo.a', 'com.demo.d', 'com.demo.b', 'com.demo.c']);

    // 悬浮代表页：导入页 + 书架搜索页。
    await tester.pumpWidget(wrap(const ExtensionImportPage(), 'imp'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('导入 JS 扩展'), findsOneWidget);
    await _shoot(tester, 'imp', 'batch4-floating-import.png');

    await tester.pumpWidget(wrap(const ShelfSearchScreen(), 'shelf'));
    await tester.pump(const Duration(milliseconds: 400));
    await _shoot(tester, 'shelf', 'batch4-floating-search.png');
  });
}
