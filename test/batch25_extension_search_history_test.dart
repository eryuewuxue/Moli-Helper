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
import 'package:moli_reader/features/library/search_history.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_floating_page.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _script = '''
var config = { id: "com.demo.batch25", name: "演示书城", version: "1.0.0",
  type: "book", icon: "📚",
  search: { placeholder: "搜书名", hotKeywords: ["斗破苍穹", "凡人修仙传"] },
  categories: [{ id: "hot", title: "热门" }] };
async function search(key, page) {
  return [{ id: "1", title: key + "·结果", author: "沈知白" }];
}
async function explore(c, f, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(chapter, item) { return "正文"; }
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

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;
  late LibraryController controller;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    await SearchHistoryStore.instance.load(repo);
    await SearchHistoryStore.instance.clear();
  });
  tearDown(() async {
    await SearchHistoryStore.instance.clear();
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
      builder: (context, navigator) =>
          RepaintBoundary(key: const ValueKey('shot'), child: navigator),
      home: child,
    ),
  );

  testWidgets('单扩展搜索：历史在悬浮头下方、长按多选删除同全部搜索', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await SearchHistoryStore.instance.add('活着');
    await SearchHistoryStore.instance.add('三体');
    await SearchHistoryStore.instance.add('旧书页');
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    await tester.pumpWidget(wrap(ExtensionSearchPage(extension: ext)));
    await tester.pump(const Duration(milliseconds: 400));

    // 历史标题在悬浮头下方，不飘进搜索框区域。
    final titleTop = tester.getTopLeft(find.text('历史搜索')).dy;
    final ctx = tester.element(find.text('历史搜索'));
    expect(
      titleTop,
      greaterThanOrEqualTo(MoliFloatingScaffold.topPadding(ctx) - 1),
    );
    expect(
      find.byKey(const ValueKey('extension-search-clear-all')),
      findsOneWidget,
    );
    await _shoot(tester, 'batch25-extension-search-history.png');

    // 长按进入多选（默认选中该条），点选第二条，删除所选。
    await tester.longPress(
      find.byKey(const ValueKey('extension-search-history-旧书页')),
    );
    await tester.pump();
    expect(find.text('删除所选(1)'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extension-search-history-check-旧书页')),
      findsOneWidget,
    );
    final deleteButton = tester.widget<FilledButton>(
      find.byKey(const ValueKey('extension-search-history-delete')),
    );
    expect(
      deleteButton.style!.backgroundColor!.resolve({}),
      MoliTheme.light().colorScheme.primary,
    );
    await tester.tap(find.byKey(const ValueKey('extension-search-history-活着')));
    await tester.pump();
    expect(find.text('删除所选(2)'), findsOneWidget);
    await _shoot(tester, 'batch25-extension-search-history-delete.png');

    // 取消不删。
    await tester.tap(
      find.byKey(const ValueKey('extension-search-history-cancel')),
    );
    await tester.pump();
    expect(SearchHistoryStore.instance.terms.length, 3);

    // 重新长按多选两条删除，剩一条 + 提示。
    await tester.longPress(
      find.byKey(const ValueKey('extension-search-history-旧书页')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('extension-search-history-活着')));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('extension-search-history-delete')),
    );
    await tester.pump();
    expect(SearchHistoryStore.instance.terms, ['三体']);
    expect(find.text('已删除 2 条历史'), findsOneWidget);

    // 普通点击历史直接在本扩展搜索，并把该词提前到历史首位。
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.byKey(const ValueKey('extension-search-history-三体')));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('三体·结果'), findsOneWidget);
    expect(SearchHistoryStore.instance.terms.first, '三体');
  });

  testWidgets('单扩展搜索：清空全部与新搜索入历史', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await SearchHistoryStore.instance.add('活着');
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    await tester.pumpWidget(wrap(ExtensionSearchPage(extension: ext)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('extension-search-clear-all')));
    await tester.pump();
    expect(SearchHistoryStore.instance.terms, isEmpty);
    expect(find.text('还没有搜索记录'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '诡秘之主');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('诡秘之主·结果'), findsOneWidget);
    expect(SearchHistoryStore.instance.terms, ['诡秘之主']);
  });
}
