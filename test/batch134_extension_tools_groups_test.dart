// batch134：扩展工具（batch135 起右上角，位置高度同我的工具）；
// 扩展管理新页面多选同旧多选（选择全部/删除/启用/停用）+
// 移动分组；扩展分组同我的分组（固定+自建同一行，拖动+开关）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/backup.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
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

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('扩展工具/扩展管理移动分组/扩展分组新建拖动筛选截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await store.importScript(_script('t.agg', '聚合扩展', 'aggregate'));
      await store.importScript(_script('t.book', '小说扩展', 'book'));
      await store.importScript(_script('t.comic', '漫画扩展', 'comic'));
      await store.importScript(_script('t.video', '视频扩展', 'video'));
      await store.importScript(_script('t.audio', '音频扩展', 'audio'));
    });
    expect(backupSettingsWhitelist, contains('extension_groups_v1'));
    expect(backupSettingsWhitelist, contains('extension_group_members_v1'));

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot134'), child: navigator),
          home: const ExtensionDiscoverPage(),
        ),
      ),
    );
    await waitText(tester, '聚合扩展');

    // 右上角扩展工具：图标同我的工具（widgets），在标题右侧、
    // 与标题同高；旧多选入口已移除。
    final tools = find.byKey(const ValueKey('extension-tools'));
    expect(tools, findsOneWidget);
    expect(find.byTooltip('扩展工具'), findsOneWidget);
    expect(
      find.descendant(of: tools, matching: find.byIcon(Icons.widgets_rounded)),
      findsOneWidget,
    );
    expect(
      tester.getCenter(tools).dx,
      greaterThan(tester.getCenter(find.text('我的扩展')).dx),
    );
    expect(
      (tester.getCenter(tools).dy - tester.getCenter(find.text('我的扩展')).dy)
          .abs(),
      lessThan(12),
    );
    expect(find.byKey(const ValueKey('extension-multi-select')), findsNothing);
    await _shot(tester, 'batch134-extension-tools.png');

    Future<void> openTools() async {
      await tester.tap(tools);
      await settle(tester);
      expect(find.text('扩展工具'), findsOneWidget);
      expect(find.text('扩展管理'), findsOneWidget);
      expect(find.text('扩展分组'), findsOneWidget);
    }

    // 扩展分组：固定六项带开关（batch141 补音频），新建两个排在后面、拖动排序、
    // 点按筛选回扩展页。
    await openTools();
    await tester.tap(find.text('扩展分组'));
    await settle(tester);
    expect(find.text('扩展分组'), findsOneWidget);
    expect(find.text('还没有分组'), findsNothing);
    expect(find.byType(Switch), findsNWidgets(6));
    expect(find.text('聚合'), findsOneWidget);
    expect(find.text('音频'), findsOneWidget);

    Future<void> createGroup(String name) async {
      await tester.tap(find.byTooltip('新建分组'));
      await settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('extension-group-name-input')),
        name,
      );
      await tester.tap(find.text('新建'));
      await settle(tester);
    }

    await createGroup('最爱');
    await createGroup('稍后看');
    var groups = await store.groups();
    expect(groups.map((e) => e.name), ['最爱', '稍后看']);
    expect(await store.createGroup('最爱'), isNull);

    final later = groups.last;
    final handle = find.byKey(ValueKey('extension-group-drag-${later.id}'));
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(0, -18));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await settle(tester);
    groups = await ExtensionStore(repo).groups();
    expect(groups.map((e) => e.name), ['稍后看', '最爱']);
    // 固定六项 + 自建两项（batch141 补音频后）。
    expect(find.byType(Switch), findsNWidgets(8));
    await _shot(tester, 'batch134-extension-groups.png');

    // 点「最爱」回扩展页并按该组筛选（暂无成员）。自建分组与
    // 固定分类同一行、排在视频后面，不另开一行。
    await tester.tap(find.text('最爱'));
    await settle(tester);
    expect(find.text('全部分组 5'), findsNothing);
    expect(find.text('全部 5'), findsOneWidget);
    expect(find.text('稍后看 0'), findsOneWidget);
    expect(find.text('最爱 0'), findsOneWidget);
    final videoPill = find.byKey(const ValueKey('extension-group-video'));
    final favoritePill = find.byKey(
      ValueKey('extension-custom-group-${groups.last.id}'),
    );
    expect(tester.getCenter(favoritePill).dy, tester.getCenter(videoPill).dy);
    expect(
      tester.getCenter(favoritePill).dx,
      greaterThan(tester.getCenter(videoPill).dx),
    );
    expect(find.text('最爱分组还没有扩展'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('extension-group-all')));
    await settle(tester);
    expect(find.text('小说扩展'), findsOneWidget);

    // 扩展管理：多选小说+漫画，移动到最爱。
    await openTools();
    await tester.tap(find.text('扩展管理'));
    await settle(tester);
    expect(find.text('扩展管理'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extension-selection-bar')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('extension-manage-t.book')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('extension-manage-t.comic')));
    await tester.pump();
    expect(find.text('已选 2 / 5 个'), findsOneWidget);
    await _shot(tester, 'batch134-extension-manage.png');
    await tester.tap(find.byKey(const ValueKey('extension-multi-move-group')));
    await settle(tester);
    expect(find.text('移动分组'), findsWidgets);
    await tester.tap(find.text('最爱'));
    await settle(tester);
    final favorite = groups.firstWhere((e) => e.name == '最爱');
    expect(await store.extensionGroupIds(), {
      't.book': favorite.id,
      't.comic': favorite.id,
    });
    expect(find.textContaining('最爱'), findsWidgets);

    // 选择全部 → 停用 → 选择全部 → 启用（同旧多选）。
    await tester.tap(find.byKey(const ValueKey('extension-multi-select-all')));
    await tester.pump();
    expect(find.text('已选 5 / 5 个'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const ValueKey('extension-multi-disable')),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('extension-multi-disable')));
    await settle(tester);
    expect((await store.list()).every((e) => !e.enabled), isTrue);
    await tester.ensureVisible(
      find.byKey(const ValueKey('extension-multi-select-all')),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('extension-multi-select-all')));
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('extension-multi-enable')),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('extension-multi-enable')));
    await settle(tester);
    expect((await store.list()).every((e) => e.enabled), isTrue);

    // 删除音频扩展（同旧多选删除确认）。
    await tester.tap(find.byKey(const ValueKey('extension-manage-t.audio')));
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('extension-multi-delete')),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('extension-multi-delete')));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('extension-multi-delete-confirm')),
    );
    await settle(tester);
    expect(
      (await store.list()).map((e) => e.config.id),
      isNot(contains('t.audio')),
    );

    // 回扩展页：同一行单选，自建组与固定分类互斥切换。
    await tester.tap(find.byTooltip('返回'));
    await settle(tester);
    await tester.ensureVisible(
      find.byKey(ValueKey('extension-custom-group-${favorite.id}')),
    );
    await settle(tester);
    await tester.tap(
      find.byKey(ValueKey('extension-custom-group-${favorite.id}')),
    );
    await settle(tester);
    expect(find.text('小说扩展'), findsOneWidget);
    expect(find.text('漫画扩展'), findsOneWidget);
    expect(find.text('聚合扩展'), findsNothing);
    expect(find.text('视频扩展'), findsNothing);
    await tester.ensureVisible(
      find.byKey(const ValueKey('extension-group-comic')),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('extension-group-comic')));
    await settle(tester);
    expect(find.text('漫画扩展'), findsOneWidget);
    expect(find.text('小说扩展'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot134')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}
