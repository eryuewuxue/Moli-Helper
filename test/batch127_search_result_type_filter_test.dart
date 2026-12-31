// batch127：全部搜索出结果时加分类行 全部/小说/漫画/音频/视频。
// 只过滤已出结果不重搜；同名同作者不同类型合并条目任一来源
// 属于该分类即出现；聚合未定型条目只在「全部」。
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
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/search_history.dart';
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

InstalledExtension _ext(String id, String name, String type) =>
    InstalledExtension(
      config: ExtensionConfig(id: id, name: name, version: '1', type: type),
      script: '',
      enabled: true,
    );

class _FakeStore extends ExtensionStore {
  _FakeStore(super.repository);

  final List<String> calls = [];

  @override
  Future<List<InstalledExtension>> list() async => [
    _ext('novel', '小说源', 'book'),
    _ext('comic', '漫画源', 'comic'),
    _ext('audio', '听书源', 'audio'),
    _ext('video', '视频源', 'video'),
    _ext('agg', '聚合源', 'aggregate'),
  ];

  @override
  Future<List<ExtensionItem>> search(
    InstalledExtension ext,
    String key,
    int page, {
    String? sourceId,
  }) async {
    calls.add('${ext.config.id}:$key:$page');
    return switch (ext.config.id) {
      // 小说与漫画同名同作者：合并成一条，两个分类下都应出现。
      'novel' => [
        const ExtensionItem(id: 'n1', title: '斗破苍穹', author: '天蚕土豆'),
        const ExtensionItem(id: 'n2', title: '斗破外传', author: '甲'),
      ],
      'comic' => [const ExtensionItem(id: 'c1', title: '斗破苍穹', author: '天蚕土豆')],
      'audio' => [const ExtensionItem(id: 'a1', title: '斗破有声', author: '乙')],
      'video' => [const ExtensionItem(id: 'v1', title: '斗破动漫', author: '丙')],
      // 聚合条目逐条声明类型归视频；未声明的未定型只在全部。
      _ => [
        const ExtensionItem(
          id: 'g1',
          title: '斗破短剧',
          author: '丁',
          type: 'video',
        ),
        const ExtensionItem(id: 'g2', title: '斗破未知', author: '戊'),
      ],
    };
  }
}

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;
  late _FakeStore store;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    store = _FakeStore(repo);
    await SearchHistoryStore.instance.clear();
  });

  tearDown(() async {
    await SearchHistoryStore.instance.clear();
    controller.dispose();
    await db.close();
  });

  Future<void> pumpSearch(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: const RepaintBoundary(
            key: ValueKey('shot127-search-types'),
            child: ShelfSearchScreen(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> search(WidgetTester tester, String term) async {
    await tester.enterText(find.byType(TextField), term);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
  }

  testWidgets('出结果显示分类行与计数，点分类只过滤不重搜', (tester) async {
    await pumpSearch(tester);
    // 没出结果前不显示分类行。
    expect(find.byKey(const ValueKey('shelf-search-type-all')), findsNothing);

    await search(tester, '斗破');
    // 全部 6 条（小说2+漫画合并1+音频1+视频1+聚合2，合并后共 6）；
    // 小说 2（合并条+外传）、漫画 1（合并条）、音频 1、视频 2（动漫+短剧）。
    expect(find.text('全部 6'), findsOneWidget);
    expect(find.text('小说 2'), findsOneWidget);
    expect(find.text('漫画 1'), findsOneWidget);
    expect(find.text('音频 1'), findsOneWidget);
    expect(find.text('视频 2'), findsOneWidget);
    expect(find.text('斗破未知'), findsOneWidget);

    // batch158 撤销横滑滑动条：分类行恢复固定五等分一排全显，
    // 无横滑容器、无滑动条，五项等宽且都在屏内。
    expect(
      find.byKey(const ValueKey('shelf-search-type-scroll')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('shelf-search-type-scrollbar')),
      findsNothing,
    );
    final rects = [
      for (final type in ['all', 'book', 'comic', 'audio', 'video'])
        tester.getRect(find.byKey(ValueKey('shelf-search-type-$type'))),
    ];
    for (final rect in rects) {
      expect(rect.width, closeTo(rects.first.width, 0.5));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(412));
      expect(rect.top, closeTo(rects.first.top, 0.5));
    }

    final callsBefore = store.calls.length;
    await tester.tap(find.byKey(const ValueKey('shelf-search-type-comic')));
    await settle(tester);
    expect(store.calls.length, callsBefore); // 过滤不重新搜索
    expect(find.text('斗破苍穹'), findsOneWidget);
    expect(find.text('斗破外传'), findsNothing);
    expect(find.text('斗破有声'), findsNothing);
    expect(find.text('斗破动漫'), findsNothing);
    expect(find.text('斗破未知'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('shelf-search-type-video')));
    await settle(tester);
    expect(find.text('斗破动漫'), findsOneWidget);
    expect(find.text('斗破短剧'), findsOneWidget);
    expect(find.text('斗破苍穹'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('shelf-search-type-audio')));
    await settle(tester);
    expect(find.text('斗破有声'), findsOneWidget);
    expect(find.text('斗破动漫'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('shelf-search-type-all')));
    await settle(tester);
    expect(find.text('斗破未知'), findsOneWidget);
    expect(find.text('斗破外传'), findsOneWidget);

    // 新搜索重置回全部。
    await tester.tap(find.byKey(const ValueKey('shelf-search-type-comic')));
    await settle(tester);
    await search(tester, '斗破');
    expect(find.text('斗破外传'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot127-search-types')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch127-search-result-types.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
      File('$outDir/batch158-search-type-fixed.png')
          .writeAsBytesSync(bytes.buffer.asUint8List());
    });
  });
}
