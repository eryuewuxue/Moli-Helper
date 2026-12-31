// batch136/137/139：自建分组长按多选删除（可全选）、固定
// 分类不可选；多选态每行只留名字和右侧选择框。我的分组与
// 扩展分组同口径：删组只移出成员（书/
// 扩展不删），选中组被删时选择回落到第一个可见项，删掉
// 最后一个可见项时剩下的第一项重新显示，分组行不消失。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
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
    final dir = await Directory.systemTemp.createTemp('moli_batch136');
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

  testWidgets('我的分组：长按多选全选删除，固定不可选，删组不删书', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'n1',
            title: '玄幻小说',
            author: const Value('作者'),
            format: 'txt',
            fileName: 'n1.txt',
            addedAt: 1000,
          ),
        );
    await controller.reload();
    final favorite = controller.createGroup('最爱')!;
    final later = controller.createGroup('稍后看')!;
    final keep = controller.createGroup('保留组')!;
    controller.moveBooksToGroup(['n1'], favorite.id);
    controller.setSelectedGroupKey('custom:${favorite.id}');

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) => RepaintBoundary(
            key: const ValueKey('shot136a'),
            child: navigator,
          ),
          home: ShelfGroupsPage(controller: controller),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    // 没有每行删除钮；长按自建组进多选并勾选它。
    expect(find.byTooltip('删除分组'), findsNothing);
    await tester.longPress(
      find.byKey(ValueKey('shelf-group-row-custom:${favorite.id}')),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('已选 1 / 3 个自建分组'), findsOneWidget);
    // 多选态只留名字+右侧选择框：无图标、无计数、无开关/拖柄。
    expect(find.byType(Switch), findsNothing);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
    expect(find.text('1'), findsNothing);
    expect(find.text('0'), findsNothing);
    // 固定分类点按不入选。
    await tester.tap(find.byKey(const ValueKey('shelf-group-row-fixed:all')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已选 1 / 3 个自建分组'), findsOneWidget);
    // 全选三个自建组，截图；再取消勾选保留组，只删两个。
    await tester.tap(
      find.byKey(const ValueKey('shelf-group-delete-select-all')),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('已选 3 / 3 个自建分组'), findsOneWidget);
    expect(find.text('取消全选'), findsOneWidget);
    await shot(tester, 'shot136a', 'batch139-my-groups-multiselect-simple.png');
    await tester.tap(find.byKey(ValueKey('shelf-group-row-custom:${keep.id}')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已选 2 / 3 个自建分组'), findsOneWidget);
    expect(later.name, '稍后看');

    await tester.tap(find.byKey(const ValueKey('shelf-group-delete-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('删除所选 2 个分组'), findsOneWidget);
    expect(find.textContaining('不会删除，只会移出分组'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump(const Duration(milliseconds: 500));

    expect(controller.groups.map((e) => e.name), ['保留组']);
    expect(find.text('已选 2 / 3 个自建分组'), findsNothing);
    expect(controller.groupForBook('n1'), isNull);
    expect(controller.allItems.map((e) => e.book.id), ['n1']);
    expect(controller.groupRowKeys, isNot(contains('custom:${favorite.id}')));
    // 删的是当前选中组：选择回落第一个可见项，书照常显示。
    expect(controller.selectedGroupKey, 'fixed:all');
    expect(controller.visibleItems, hasLength(1));
    expect(find.text('最爱'), findsNothing);
    expect(find.text('稍后看'), findsNothing);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(await repo.getSetting('treasure_groups_v1'), isNot(contains('最爱')));
    expect(
      await repo.getSetting('treasure_group_row_v1'),
      isNot(contains(favorite.id)),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('扩展分组：长按多选全选删除，固定不可选，删组不删扩展', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    late ExtensionGroup favorite;
    late ExtensionGroup later;
    await tester.runAsync(() async {
      await store.importScript(_script('d.book', '小说扩展', 'book'));
      await store.importScript(_script('d.video', '视频扩展', 'video'));
      favorite = (await store.createGroup('最爱'))!;
      later = (await store.createGroup('稍后看'))!;
      await store.moveExtensionsToGroup(['d.book'], favorite.id);
    });
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot136b'), child: navigator),
        home: ExtensionGroupsPage(
          store: store,
          selectedGroupKey: 'custom:${favorite.id}',
          onSelect: (key) => selected = key,
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('最爱').evaluate().isNotEmpty) break;
    }
    expect(find.text('最爱'), findsOneWidget);
    expect(find.byTooltip('删除分组'), findsNothing);
    // 长按自建组进多选，固定分类点按不入选，再全选。
    await tester.longPress(
      find.byKey(ValueKey('extension-group-row-custom:${favorite.id}')),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('已选 1 / 2 个自建分组'), findsOneWidget);
    // 多选态只留名字+右侧选择框：无图标、无计数、无开关/拖柄。
    expect(find.byType(Switch), findsNothing);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
    expect(find.text('1'), findsNothing);
    expect(find.text('0'), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('extension-group-row-fixed:all')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('已选 1 / 2 个自建分组'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('extension-group-delete-select-all')),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('已选 2 / 2 个自建分组'), findsOneWidget);
    expect(later.name, '稍后看');
    await shot(
      tester,
      'shot136b',
      'batch139-extension-groups-multiselect-simple.png',
    );

    await tester.tap(
      find.byKey(const ValueKey('extension-group-delete-confirm')),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('删除所选 2 个分组'), findsOneWidget);
    expect(find.textContaining('不会删除，只会移出分组'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('最爱').evaluate().isEmpty) break;
    }
    expect(find.text('最爱'), findsNothing);
    expect(find.text('稍后看'), findsNothing);
    expect((await store.groups()).map((e) => e.name), <String>[]);
    expect(await store.extensionGroupIds(), isNot(contains('d.book')));
    expect((await store.list()).length, 2);
    final row = await store.groupRow();
    expect(row.$1, isNot(contains('custom:${favorite.id}')));
    expect(row.$2, isNot(contains('custom:${favorite.id}')));
    // 删的是当前选中组：选择回落第一个可见项。
    expect(selected, 'fixed:all');
    expect(tester.takeException(), isNull);
  });

  test('固定分类删不掉；删最后一个可见自建组时行不消失', () async {
    await controller.reload();
    final favorite = controller.createGroup('最爱')!;
    expect(controller.deleteGroup('fixed:all'), isFalse);
    expect(controller.deleteGroup('不存在'), isFalse);
    // 只剩最爱可见并选中它，删掉后第一项重新显示并被选中。
    for (final key in controller.groupRowKeys) {
      if (key != 'custom:${favorite.id}') {
        controller.setGroupRowVisible(key, false);
      }
    }
    controller.setSelectedGroupKey('custom:${favorite.id}');
    expect(controller.visibleGroupRowKeys, ['custom:${favorite.id}']);
    expect(controller.deleteGroup(favorite.id), isTrue);
    expect(controller.visibleGroupRowKeys, ['fixed:all']);
    expect(controller.selectedGroupKey, 'fixed:all');

    expect(await store.deleteGroup('fixed:all'), isFalse);
    final extFavorite = (await store.createGroup('最爱'))!;
    for (final key in ExtensionStore.fixedGroupKeys) {
      await store.setGroupRowVisible(key, false);
    }
    var row = await store.groupRow();
    expect(row.$1.where((k) => !row.$2.contains(k)), [
      'custom:${extFavorite.id}',
    ]);
    expect(await store.deleteGroup(extFavorite.id), isTrue);
    row = await store.groupRow();
    expect(row.$1.where((k) => !row.$2.contains(k)), ['fixed:all']);
  });
}
