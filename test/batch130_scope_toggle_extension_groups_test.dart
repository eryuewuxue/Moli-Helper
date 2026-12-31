// batch130：搜索范围「全部」可点取消（已全选点它全不选，再点全选）；
// 我的扩展分组行 全部/小说/漫画/音频/视频/聚合（batch141 起
// 默认顺序同我的宝藏），点分组只显该类，聚合不重复进小说组。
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
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String name, String type) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "$type"
  ${type == 'aggregate' ? ', sources: [{id:"s1",name:"子源一"},{id:"s2",name:"子源二"}]' : ''} };
async function search(key, page) { return []; }
async function explore(categoryId, filters, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

class _FakeStore extends ExtensionStore {
  _FakeStore(super.repository);

  @override
  Future<List<InstalledExtension>> list() async => [
    for (final (id, name) in [('a', '甲源'), ('b', '乙源')])
      InstalledExtension(
        config: ExtensionConfig(id: id, name: name, version: '1', type: 'book'),
        script: '',
        enabled: true,
      ),
  ];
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

  Widget wrap(Widget child, {ExtensionStore? withStore}) => MultiProvider(
    providers: [
      ChangeNotifierProvider<LibraryController>.value(value: controller),
      Provider<ExtensionStore>.value(value: withStore ?? store),
    ],
    child: RepaintBoundary(
      key: const ValueKey('shot'),
      child: MaterialApp(theme: MoliTheme.light(), home: child),
    ),
  );

  Future<void> waitText(WidgetTester tester, String text) async {
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining(text).evaluate().isNotEmpty) return;
    }
    fail('未等到文本 $text');
  }

  testWidgets('我的扩展分组：全部/小说/漫画/音频/视频/聚合过滤与计数', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await store.importScript(_script('g.agg', '聚合扩展', 'aggregate'));
      await store.importScript(_script('g.book1', '小说扩展甲', 'book'));
      await store.importScript(_script('g.book2', '小说扩展乙', 'book'));
      await store.importScript(_script('g.comic', '漫画扩展', 'comic'));
      await store.importScript(_script('g.video', '视频扩展', 'video'));
      await store.importScript(_script('g.audio', '音频扩展', 'audio'));
    });
    await tester.pumpWidget(wrap(const ExtensionDiscoverPage()));
    await waitText(tester, '聚合扩展');

    // 分组行六组带计数，全部默认显全部（含音频）。
    for (final label in ['全部 6', '小说 2', '漫画 1', '音频 1', '视频 1', '聚合 1']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('音频扩展'), findsOneWidget);
    await _shot(tester, 'batch130-extension-groups.png');

    Future<void> tapGroup(String group) async {
      await tester.ensureVisible(
        find.byKey(ValueKey('extension-group-$group')),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(ValueKey('extension-group-$group')));
      await tester.pump(const Duration(milliseconds: 100));
    }

    // 小说组：只显两本小说，聚合/漫画/视频/音频不显。
    await tapGroup('book');
    expect(find.text('小说扩展甲'), findsOneWidget);
    expect(find.text('小说扩展乙'), findsOneWidget);
    expect(find.text('聚合扩展'), findsNothing);
    expect(find.text('漫画扩展'), findsNothing);
    expect(find.text('视频扩展'), findsNothing);
    expect(find.text('音频扩展'), findsNothing);

    // 聚合/漫画/视频各只显自己。
    await tapGroup('aggregate');
    expect(find.text('聚合扩展'), findsOneWidget);
    expect(find.text('小说扩展甲'), findsNothing);
    await tapGroup('comic');
    expect(find.text('漫画扩展'), findsOneWidget);
    expect(find.text('聚合扩展'), findsNothing);
    await tapGroup('video');
    expect(find.text('视频扩展'), findsOneWidget);
    expect(find.text('漫画扩展'), findsNothing);
    await tapGroup('audio');
    expect(find.text('音频扩展'), findsOneWidget);
    expect(find.text('视频扩展'), findsNothing);

    // 回全部全回来。
    await tapGroup('all');
    expect(find.text('聚合扩展'), findsOneWidget);
    expect(find.text('音频扩展'), findsOneWidget);
  });

  testWidgets('搜索范围全部：已全选点它全不选，再点全选', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      wrap(const ShelfSearchScreen(), withStore: _FakeStore(repo)),
    );
    await tester.pump(const Duration(milliseconds: 200));

    await tester.tap(find.byKey(const ValueKey('shelf-search-scope')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('搜索范围'), findsOneWidget);

    bool checked(String key) => tester
        .widget<Checkbox>(
          find.descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byType(Checkbox),
          ),
        )
        .value!;
    bool confirmEnabled() =>
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('shelf-search-scope-confirm')),
            )
            .onPressed !=
        null;

    // 默认全部勾选。
    expect(checked('shelf-search-scope-all'), isTrue);
    expect(checked('shelf-search-scope-shelf'), isTrue);
    expect(checked('shelf-search-scope-ext-a'), isTrue);
    expect(checked('shelf-search-scope-ext-b'), isTrue);

    // 点「全部」全不选，确定禁用。
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-all')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(checked('shelf-search-scope-all'), isFalse);
    expect(checked('shelf-search-scope-shelf'), isFalse);
    expect(checked('shelf-search-scope-ext-a'), isFalse);
    expect(checked('shelf-search-scope-ext-b'), isFalse);
    expect(confirmEnabled(), isFalse);
    await tester.pump(const Duration(milliseconds: 400));
    await _shot(tester, 'batch130-scope-all-toggle.png');

    // 全不选后逐个勾：只勾书架可确定。
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-shelf')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(checked('shelf-search-scope-all'), isFalse);
    expect(confirmEnabled(), isTrue);

    // 未全选点「全部」全选。
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-all')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(checked('shelf-search-scope-all'), isTrue);
    expect(checked('shelf-search-scope-ext-a'), isTrue);
    expect(checked('shelf-search-scope-ext-b'), isTrue);
    expect(confirmEnabled(), isTrue);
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
