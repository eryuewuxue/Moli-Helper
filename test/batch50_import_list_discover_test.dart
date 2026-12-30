// 导入扩展立即出现在扩展列表（不等返回/重启）：扩展页常驻底栏，
// 从「我的」页 + 或第三方打开导入时靠 store 列表广播刷新；
// 分类「发现」外层分组不拼进分类名，叶子声明保留。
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

String _script(String id, String name, String categories) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "book",
  categories: $categories };
async function search(key, page) { return []; }
async function explore(categoryId, filters, page) {
  return [{ id: "1", title: "分类:" + categoryId }];
}
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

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

  test('发现外层分组不拼路径，叶子发现保留', () {
    final wrapped = ExtensionCategory.fromJson({
      'id': 'discover',
      'title': '发现',
      'children': [
        {'id': 'hot', 'title': '热门'},
        {'id': 'rank', 'title': '榜单'},
      ],
    });
    expect(wrapped.leaves.map((l) => l.path), ['热门', '榜单']);
    final leaf = ExtensionCategory.fromJson({'id': 'd', 'title': '发现'});
    expect(leaf.leaves.single.path, '发现');
    final grouped = ExtensionCategory.fromJson({
      'id': 'male',
      'title': '男频',
      'children': [
        {'id': 'm1', 'title': '都市'},
      ],
    });
    expect(grouped.leaves.single.path, '男频 · 都市');
  });

  testWidgets('外部导入立即入列表，覆盖保位', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(
      () => store.importScript(
        _script('com.demo.first', '第一扩展', '[{id:"hot",title:"热门"}]'),
      ),
    );
    await tester.pumpWidget(wrap(const ExtensionDiscoverPage()));
    await waitText(tester, '第一扩展');

    // 模拟从「我的」页 + / 第三方打开导入：不经过本页任何返回。
    await tester.runAsync(
      () => store.importScript(
        _script(
          'com.demo.second',
          '第二扩展',
          '[{id:"discover",title:"发现",children:[{id:"hot",title:"热门"}]}]',
        ),
      ),
    );
    await waitText(tester, '第二扩展');
    await _shot(tester, 'batch50-import-list-immediate.png');

    // 覆盖更新第一扩展：位置不变（仍在第二扩展上方）。
    await tester.runAsync(
      () => store.importScript(
        _script('com.demo.first', '第一扩展新版', '[{id:"hot",title:"热门"}]'),
      ),
    );
    await waitText(tester, '第一扩展新版');
    expect(
      tester.getTopLeft(find.text('第一扩展新版')).dy,
      lessThan(tester.getTopLeft(find.text('第二扩展')).dy),
    );
  });

  testWidgets('扩展首页分类不显发现外层', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late InstalledExtension ext;
    await tester.runAsync(
      () async => ext = await store.importScript(
        _script(
          'com.demo.wrap',
          '分组书城',
          '[{id:"discover",title:"发现",children:'
              '[{id:"hot",title:"热门"},{id:"rank",title:"榜单"}]}]',
        ),
      ),
    );
    await tester.pumpWidget(wrap(ExtensionHomePage(extension: ext)));
    await waitText(tester, '分类:hot');
    expect(find.text('热门'), findsOneWidget);
    expect(find.textContaining('发现'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('extension-home-category')));
    await waitText(tester, '榜单');
    expect(find.text('热门'), findsWidgets);
    expect(find.text('榜单'), findsOneWidget);
    expect(find.textContaining('发现'), findsNothing);
    await _shot(tester, 'batch50-category-no-discover.png');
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
