// batch109：筛选抽屉去掉冗余的单分类行。
// 番茄只有一个顶层「发现」分类，频道/分类已在筛选字段里，
// 抽屉再渲染一个不可切换的「发现」胶囊纯属重复占位。
// 修复：categories 只有一个时不渲染分类区、标题改「筛选」；
// 多个分类时仍保留面板内切换。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_panels.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

Future<({ExtensionStore store, InstalledExtension ext})> _setup(
  WidgetTester tester,
) async {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = ExtensionStore(LibraryRepository(db));
  // importScript 走 QuickJS worker isolate，须在 runAsync 真时钟区跑，
  // 否则假时钟区挂起超时（batch174 排查时修复测试写法）。
  late final InstalledExtension ext;
  await tester.runAsync(() async {
    ext = await store.importScript('''
var config = { id: "com.demo.fanqie109", name: "番茄小说", version: "1", type: "book",
  categories: [{ id: "discover", title: "发现" }] };
async function search(k, p) { return []; }
async function explore(c, f, p) { return []; }
async function getChapters(i) { return []; }
async function getContent(c, i) { return ""; }
''');
  });
  return (store: store, ext: ext);
}

List<ExtensionPanelField> _fanqieFields() => ExtensionPanelField.parseList([
  {
    'id': 'channel',
    'title': '频道',
    'type': 'select',
    'row': 'channel-field',
    'weight': 1,
    'default': 'male',
    'options': [
      {'id': 'male', 'title': '男频', 'row': 'channel', 'weight': 0.5},
      {'id': 'female', 'title': '女频', 'row': 'channel', 'weight': 0.5},
    ],
  },
  {
    'id': 'category',
    'title': '分类',
    'type': 'select',
    'row': 'category-field',
    'weight': 1,
    'dependsOn': 'channel',
    'default': '0',
    'options': [
      for (final (i, name) in const [
        '都市',
        '都市生活',
        '奇幻',
        '玄幻',
        '科幻末世',
        '仙侠',
        '悬疑',
        '乡村',
        '历史',
        '军事',
        '体育',
        '武侠',
      ].indexed)
        {'id': '$i', 'title': name, 'row': 'category', 'weight': 0.25},
    ],
  },
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('单分类：不显发现胶囊，标题筛选，频道分类字段保留', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final (:store, :ext) = await _setup(tester);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot109-filter'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ExtensionFilterSheet(
                store: store,
                extension: ext,
                categoryId: 'discover',
                fields: _fanqieFields(),
                values: const {'channel': 'male', 'category': '0'},
                categories: const [
                  (id: 'discover', label: '发现', weight: null, row: null),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // 冗余的顶层分类行整行去掉：无胶囊、无「发现」文字。
    expect(
      find.byKey(const ValueKey('extension-filter-category-discover')),
      findsNothing,
    );
    expect(find.text('发现'), findsNothing);
    // 标题改「筛选」；「分类」只剩筛选字段标题一处。
    expect(find.text('筛选'), findsOneWidget);
    expect(find.text('分类'), findsOneWidget);
    // 频道/分类筛选本身不受影响。
    expect(find.text('频道'), findsOneWidget);
    expect(find.text('男频'), findsOneWidget);
    expect(find.text('女频'), findsOneWidget);
    expect(find.text('都市'), findsOneWidget);
    expect(find.text('确定'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot109-filter')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch109-filter-no-discover-row.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });

  testWidgets('多分类：分类切换行保留', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final (:store, :ext) = await _setup(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ExtensionFilterSheet(
              store: store,
              extension: ext,
              categoryId: 'discover',
              fields: _fanqieFields(),
              values: const {'channel': 'male', 'category': '0'},
              categories: const [
                (id: 'discover', label: '发现', weight: 0.5, row: null),
                (id: 'ranking', label: '排行榜', weight: 0.5, row: null),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('extension-filter-category-discover')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-filter-category-ranking')),
      findsOneWidget,
    );
    expect(find.text('发现'), findsOneWidget);
    expect(find.text('排行榜'), findsOneWidget);
  });
}
