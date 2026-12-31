// batch153：分组拖动与扩展页拖动完全一样——此前分组页
// ReorderableListView 没给 proxyDecorator，框架代理是裸子级，
// 拖起的行平贴无阴影；扩展页是 elevation 6 透明 Material
// 浮起。手柄热区也不同（分组 8×8、扩展页 6×10）。现两分组
// 页共用 moliGroupDragProxy（与扩展页同参数），手柄热区改
// 6×10；本测试逐项对比扩展页并真拖动换位。
import 'dart:io';
import 'dart:ui' as ui;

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

String _script(String id, String name) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "book" };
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
    final dir = await Directory.systemTemp.createTemp('moli_batch153');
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

  /// Invoke a reorder proxy decorator and return its Material.
  Material proxyMaterial(ReorderItemProxyDecorator? decorator) {
    expect(decorator, isNotNull, reason: '拖起代理不能缺（缺了行平贴无阴影）');
    final proxy = decorator!(
      const SizedBox(width: 10, height: 10),
      0,
      const AlwaysStoppedAnimation(1),
    );
    expect(proxy, isA<Material>());
    return proxy as Material;
  }

  void expectSameProxy(Material a, Material b) {
    expect(a.elevation, b.elevation);
    expect(a.color, b.color);
    expect(a.shadowColor, b.shadowColor);
  }

  /// Drag [handle] down past one row and release; returns after
  /// the drop settles. [midDrag] runs while the row is lifted.
  Future<void> dragDownOneRow(
    WidgetTester tester,
    Finder handle, {
    Future<void> Function()? midDrag,
  }) async {
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 50));
    for (var i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(0, 14));
      await tester.pump(const Duration(milliseconds: 40));
    }
    if (midDrag != null) await midDrag();
    for (var i = 0; i < 3; i++) {
      await gesture.moveBy(const Offset(0, 14));
      await tester.pump(const Duration(milliseconds: 40));
    }
    await gesture.up();
    // Drop animation needs several frames before onReorderItem
    // fires; a single long pump does not settle it.
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('我的分组：代理与手柄同扩展页口径，真拖动换位', (tester) async {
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
            key: const ValueKey('shot153a'),
            child: navigator,
          ),
          home: ShelfGroupsPage(controller: controller),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('我的分组'), findsOneWidget);

    final list = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    final proxy = proxyMaterial(list.proxyDecorator);
    expect(proxy.elevation, 6);
    expect(proxy.color, Colors.transparent);
    expect(proxy.shadowColor!.a, closeTo(0.25, 0.01));

    // 手柄热区与扩展页一致：图标 22 + 横 6×2 / 纵 10×2。
    final handle = find.byKey(const ValueKey('shelf-group-drag-fixed:all'));
    expect(handle, findsOneWidget);
    expect(tester.getSize(handle), const Size(34, 42));

    // 真拖动：把「全部」拖下去一行，顺序换位并持久化。
    // 先等建组异步落盘的通知落稳，避免拖动中途整表重建。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.groupRowKeys.first, 'fixed:all');
    await dragDownOneRow(
      tester,
      handle,
      midDrag: () => shot(tester, 'shot153a', 'batch153-my-groups-drag.png'),
    );
    expect(controller.groupRowKeys.first, isNot('fixed:all'));
    expect(controller.groupRowKeys[1], 'fixed:all');
    expect(tester.takeException(), isNull);
  });

  testWidgets('扩展分组与扩展页：代理参数、手柄尺寸逐项相等，真拖动换位', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await store.importScript(_script('u.one', '扩展甲'));
      await store.importScript(_script('u.two', '扩展乙'));
      await store.createGroup('最爱');
    });

    // 先量扩展页本体：代理 Material 参数 + 手柄尺寸。
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: const ExtensionDiscoverPage(),
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('扩展甲').evaluate().isNotEmpty) break;
    }
    expect(find.text('扩展甲'), findsOneWidget);
    final sliver = tester.widget<SliverReorderableList>(
      find.byType(SliverReorderableList),
    );
    final extensionProxy = proxyMaterial(sliver.proxyDecorator);
    final extensionHandleSize = tester.getSize(
      find.byKey(const ValueKey('extension-drag-u.one')),
    );

    // 扩展分组页：同参数、同手柄。
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot153b'), child: navigator),
        home: ExtensionGroupsPage(
          store: store,
          selectedGroupKey: 'fixed:all',
          onSelect: (_) {},
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('扩展分组').evaluate().isNotEmpty &&
          find
              .byKey(const ValueKey('extension-group-drag-fixed:all'))
              .evaluate()
              .isNotEmpty) {
        break;
      }
    }
    final handle = find.byKey(const ValueKey('extension-group-drag-fixed:all'));
    expect(handle, findsOneWidget);
    final list = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    expectSameProxy(proxyMaterial(list.proxyDecorator), extensionProxy);
    expect(tester.getSize(handle), extensionHandleSize);

    // 真拖动：把「全部」拖下去一行，顺序换位。
    final before = (await tester.runAsync(() => store.groupRow()))!.$1;
    expect(before.first, 'fixed:all');
    await dragDownOneRow(
      tester,
      handle,
      midDrag: () =>
          shot(tester, 'shot153b', 'batch153-extension-groups-drag.png'),
    );
    // onReorderItem 异步落盘，等它写完再断言。
    List<String>? after;
    for (var i = 0; i < 40; i++) {
      after = (await tester.runAsync(() => store.groupRow()))!.$1;
      if (after.first != 'fixed:all') break;
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(after!.first, isNot('fixed:all'));
    expect(after[1], 'fixed:all');
    expect(tester.takeException(), isNull);
  });
}
