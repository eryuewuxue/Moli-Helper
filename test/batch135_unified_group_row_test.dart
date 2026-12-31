// batch135：我的宝藏与我的扩展分组完全一样——固定分类与自建
// 分组同一行横滑（自建排在后面不另开一行），整行可拖动换
// 位置、每项可开关显示；扩展工具移到右上角，位置高度与
// 我的工具一致。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/backup.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/shelf_tools.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String name, String type) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "$type" };
async function search(key, page) { return []; }
async function explore(categoryId, filters, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;
  late ExtensionStore store;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('moli_batch135');
    addTearDown(() => dir.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => dir.path,
        );
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    store = ExtensionStore(repo);
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Future<void> shot(WidgetTester tester, String key, String name) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(ValueKey(key)),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  testWidgets('宝藏分组同行：自建在固定后面，开关隐藏，拖动换位', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    for (final (id, title, format) in [
      ('n1', '玄幻小说', 'txt'),
      ('c1', '热血漫画', 'comic'),
      ('v1', '短剧视频', 'video'),
    ]) {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: id,
              title: title,
              author: const Value('作者'),
              format: format,
              fileName: '$id.$format',
              addedAt: 1000,
            ),
          );
    }
    await controller.reload();
    final favorite = controller.createGroup('最爱')!;
    controller.createGroup('稍后看');
    controller.moveBooksToGroup(['n1'], favorite.id);
    expect(backupSettingsWhitelist, contains('treasure_group_row_v1'));
    expect(controller.groupRowKeys, [
      'fixed:all',
      'fixed:book',
      'fixed:comic',
      'fixed:audio',
      'fixed:video',
      'custom:${favorite.id}',
      'custom:${controller.groups.last.id}',
    ]);

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: const RepaintBoundary(
          key: ValueKey('shot135a'),
          child: MoliApp(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();

    // 同一行：最爱与视频同高、在视频后面；没有第二行全部分组。
    expect(find.text('全部分组 3'), findsNothing);
    final videoPill = find.byKey(const ValueKey('shelf-content-video'));
    final favoritePill = find.byKey(ValueKey('shelf-group-${favorite.id}'));
    expect(favoritePill, findsOneWidget);
    expect(tester.getCenter(favoritePill).dy, tester.getCenter(videoPill).dy);
    expect(
      tester.getCenter(favoritePill).dx,
      greaterThan(tester.getCenter(videoPill).dx),
    );
    // 我的工具在右上角。
    expect(
      tester.getCenter(find.byTooltip('我的工具')).dx,
      greaterThan(tester.getCenter(find.text('我的宝藏')).dx),
    );
    await shot(tester, 'shot135a', 'batch135-treasure-group-row.png');

    // 点自建组只显组内；再点固定小说互斥切换（不交叉）。
    await tester.ensureVisible(favoritePill);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(favoritePill);
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.visibleItems.map((e) => e.book.id), ['n1']);
    await tester.ensureVisible(
      find.byKey(const ValueKey('shelf-content-comic')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('shelf-content-comic')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.visibleItems.map((e) => e.book.id), ['c1']);

    // 开关隐藏固定音频：行里不再出现；隐藏当前选中的漫画，
    // 选择自动落到第一个可见项。
    controller.setGroupRowVisible('fixed:audio', false);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('shelf-content-audio')), findsNothing);
    controller.setGroupRowVisible('fixed:comic', false);
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.selectedGroupKey, 'fixed:all');
    expect(controller.visibleItems, hasLength(3));

    // 拖动换位：把最爱拖到最前面，顺序持久化。
    final keys = controller.groupRowKeys;
    controller.reorderGroupRow(keys.indexOf('custom:${favorite.id}'), 0);
    expect(controller.groupRowKeys.first, 'custom:${favorite.id}');
    expect(
      await repo.getSetting('treasure_group_row_v1'),
      contains('custom:${favorite.id}'),
    );
    // 最后一个可见项不能关，行不会消失。
    for (final key in controller.visibleGroupRowKeys.skip(1).toList()) {
      controller.setGroupRowVisible(key, false);
    }
    expect(controller.visibleGroupRowKeys, hasLength(1));
    controller.setGroupRowVisible(controller.visibleGroupRowKeys.single, false);
    expect(controller.visibleGroupRowKeys, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('扩展分组同行：工具右上角同高，自建在固定后面，开关拖动', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await store.importScript(_script('u.book', '小说扩展', 'book'));
      await store.importScript(_script('u.comic', '漫画扩展', 'comic'));
      await store.importScript(_script('u.video', '视频扩展', 'video'));
      await store.createGroup('最爱');
      await store.createGroup('稍后看');
    });
    expect(backupSettingsWhitelist, contains('extension_group_row_v1'));
    final groups = await store.groups();
    final row = await store.groupRow();
    expect(row.$1, [
      'fixed:all',
      'fixed:book',
      'fixed:comic',
      'fixed:audio',
      'fixed:video',
      'fixed:aggregate',
      'custom:${groups[0].id}',
      'custom:${groups[1].id}',
    ]);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) => RepaintBoundary(
            key: const ValueKey('shot135b'),
            child: navigator,
          ),
          home: const ExtensionDiscoverPage(),
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('小说扩展').evaluate().isNotEmpty) break;
    }
    expect(find.text('小说扩展'), findsOneWidget);

    // 扩展工具右上角，与标题同高（同我的工具位置高度）。
    final tools = find.byKey(const ValueKey('extension-tools'));
    expect(tools, findsOneWidget);
    expect(
      tester.getCenter(tools).dx,
      greaterThan(tester.getCenter(find.text('我的扩展')).dx),
    );
    expect(
      (tester.getCenter(tools).dy - tester.getCenter(find.text('我的扩展')).dy)
          .abs(),
      lessThan(12),
    );
    // 自建组与固定分类同一行、排在视频后面。
    final videoPill = find.byKey(const ValueKey('extension-group-video'));
    final favoritePill = find.byKey(
      ValueKey('extension-custom-group-${groups[0].id}'),
    );
    expect(favoritePill, findsOneWidget);
    expect(tester.getCenter(favoritePill).dy, tester.getCenter(videoPill).dy);
    expect(
      tester.getCenter(favoritePill).dx,
      greaterThan(tester.getCenter(videoPill).dx),
    );
    await shot(tester, 'shot135b', 'batch135-extension-group-row.png');

    // 开关隐藏固定漫画，行里不再出现；拖动把最爱换到最前。
    await tester.runAsync(() => store.setGroupRowVisible('fixed:comic', false));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('extension-group-comic'))
          .evaluate()
          .isEmpty) {
        break;
      }
    }
    expect(find.byKey(const ValueKey('extension-group-comic')), findsNothing);
    // 六个固定分类（batch141 补音频）之后第一个自建组下标为 6。
    await tester.runAsync(() => store.reorderGroupRow(6, 0));
    final nextRow = await store.groupRow();
    expect(nextRow.$1.first, 'custom:${groups[0].id}');
    expect(nextRow.$2, contains('fixed:comic'));
    expect(
      await repo.getSetting('extension_group_row_v1'),
      contains('fixed:comic'),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('我的分组页：固定与自建同列开关拖动截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await controller.reload();
    controller.createGroup('最爱');
    controller.createGroup('稍后看');
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) => RepaintBoundary(
            key: const ValueKey('shot135c'),
            child: navigator,
          ),
          home: ShelfGroupsPage(controller: controller),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('我的分组'), findsOneWidget);
    expect(find.byType(Switch), findsNWidgets(7));
    // 关掉音频开关，宝藏行同步隐藏。
    await tester.tap(
      find.byKey(const ValueKey('shelf-group-switch-fixed:audio')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.isGroupRowVisible('fixed:audio'), isFalse);
    await tester.pump(const Duration(milliseconds: 700));
    await shot(tester, 'shot135c', 'batch135-my-groups-switches.png');
    expect(tester.takeException(), isNull);
  });
}
