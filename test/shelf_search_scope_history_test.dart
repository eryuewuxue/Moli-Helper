import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/search_history.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

InstalledExtension _ext(String id, String name, {bool enabled = true}) =>
    InstalledExtension(
      config: ExtensionConfig(id: id, name: name, version: '1', type: 'book'),
      script: '',
      enabled: enabled,
    );

/// 假扩展店：list/search 可控，聚合走真实 aggregateSearch
/// （内部调 list+search），借此验证全部/单源两条路径。
class _FakeStore extends ExtensionStore {
  _FakeStore(super.repository);

  final List<String> calls = [];

  @override
  Future<List<InstalledExtension>> list() async => [
    _ext('a', '甲源'),
    _ext('b', '乙源'),
    _ext('c', '丙源', enabled: false),
  ];

  @override
  Future<List<ExtensionItem>> search(
    InstalledExtension ext,
    String key,
    int page, {
    String? sourceId,
  }) async {
    calls.add('${ext.config.id}:$key:$page');
    return [
      ExtensionItem(
        id: '${ext.config.id}-1',
        title: '$key·${ext.config.name}版',
        author: '作者',
      ),
    ];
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
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: const ShelfSearchScreen(),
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

  test('removeMany 批量删除并忽略不存在的词', () async {
    final history = SearchHistoryStore.instance;
    await history.add('一');
    await history.add('二');
    await history.add('三');
    await history.removeMany(['一', '三', '不存在']);
    expect(history.terms, ['二']);
    await history.removeMany(const []);
    expect(history.terms, ['二']);
  });

  testWidgets('历史长按进入多选：点选切换、取消不删、删除所选批量删', (tester) async {
    await SearchHistoryStore.instance.add('活着');
    await SearchHistoryStore.instance.add('三体');
    await SearchHistoryStore.instance.add('旧书页');
    await pumpSearch(tester);

    // 长按进入选择态，该条默认选中，尚未删除。
    await tester.longPress(
      find.byKey(const ValueKey('shelf-search-history-旧书页')),
    );
    await tester.pump();
    expect(find.text('删除所选(1)'), findsOneWidget);
    // 删除所选按钮为软件主蓝色（非黑色/红色）。
    final deleteButton = tester.widget<FilledButton>(
      find.byKey(const ValueKey('shelf-search-history-delete')),
    );
    expect(
      deleteButton.style!.backgroundColor!.resolve({}),
      MoliTheme.light().colorScheme.primary,
    );
    expect(
      find.byKey(const ValueKey('shelf-search-history-check-旧书页')),
      findsOneWidget,
    );
    expect(SearchHistoryStore.instance.terms, contains('旧书页'));

    // 点选另一条加入，再点取消选中。
    await tester.tap(find.byKey(const ValueKey('shelf-search-history-三体')));
    await tester.pump();
    expect(find.text('删除所选(2)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shelf-search-history-三体')));
    await tester.pump();
    expect(find.text('删除所选(1)'), findsOneWidget);

    // 取消退出选择态，一条不删。
    await tester.tap(find.byKey(const ValueKey('shelf-search-history-cancel')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('shelf-search-history-delete')),
      findsNothing,
    );
    expect(SearchHistoryStore.instance.terms.length, 3);

    // 重新长按 + 多选两条一起删，剩一条。
    await tester.longPress(
      find.byKey(const ValueKey('shelf-search-history-旧书页')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('shelf-search-history-活着')));
    await tester.pump();
    expect(find.text('删除所选(2)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shelf-search-history-delete')));
    await tester.pump();
    expect(SearchHistoryStore.instance.terms, ['三体']);
    expect(find.text('已删除 2 条历史'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('shelf-search-history-delete')),
      findsNothing,
    );
  });

  testWidgets('普通点击历史仍直接搜索（默认全部范围聚合）', (tester) async {
    await SearchHistoryStore.instance.add('活着');
    await pumpSearch(tester);
    expect(find.text('全部'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('shelf-search-history-活着')));
    await settle(tester);
    expect(store.calls, containsAll(['a:活着:1', 'b:活着:1']));
    expect(find.text('书架'), findsOneWidget);
    expect(find.text('扩展'), findsOneWidget);
    expect(find.text('活着·甲源版'), findsOneWidget);
    expect(find.text('活着·乙源版'), findsOneWidget);
  });

  testWidgets('搜索范围多选：单扩展/书架/组合/全部，胶囊命名随选择', (tester) async {
    await pumpSearch(tester);
    await tester.enterText(find.byType(TextField), '斗破');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
    expect(store.calls, containsAll(['a:斗破:1', 'b:斗破:1']));
    expect(find.text('斗破·甲源版'), findsOneWidget);
    expect(find.text('斗破·乙源版'), findsOneWidget);

    Future<void> openScope() async {
      await tester.tap(find.byKey(const ValueKey('shelf-search-scope')));
      await settle(tester);
      expect(find.text('搜索范围'), findsOneWidget);
    }

    Future<void> confirmScope() async {
      await tester.tap(
        find.byKey(const ValueKey('shelf-search-scope-confirm')),
      );
      await settle(tester);
    }

    // 抽屉：全部/书架/已启用扩展（丙源未启用不出现），默认全勾。
    await openScope();
    expect(
      find.byKey(const ValueKey('shelf-search-scope-all')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('shelf-search-scope-shelf')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('shelf-search-scope-ext-a')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('shelf-search-scope-ext-b')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('shelf-search-scope-ext-c')),
      findsNothing,
    );

    // 只留甲源：取消书架与乙源，确定后立即只按甲源重搜，胶囊显示扩展名。
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-shelf')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-ext-b')));
    await tester.pump();
    final callsBefore = store.calls.length;
    await confirmScope();
    expect(store.calls.sublist(callsBefore), ['a:斗破:1']);
    expect(find.text('书架'), findsNothing);
    expect(find.text('扩展'), findsNothing);
    expect(find.text('甲源'), findsWidgets); // 范围胶囊 + 段标题
    expect(find.text('斗破·甲源版'), findsOneWidget);
    expect(find.text('斗破·乙源版'), findsNothing);

    // 书架+甲源组合：胶囊显示「多个扩展」，两段同页，只搜甲源。
    await openScope();
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-shelf')));
    await tester.pump();
    final callsBefore2 = store.calls.length;
    await confirmScope();
    expect(store.calls.sublist(callsBefore2), ['a:斗破:1']);
    expect(find.text('多个扩展'), findsOneWidget);
    expect(find.text('书架'), findsOneWidget); // 段标题
    expect(find.text('扩展'), findsOneWidget);
    expect(find.text('斗破·乙源版'), findsNothing);

    // 只留书架：取消甲源，不再调扩展，胶囊显示「书架」。
    await openScope();
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-ext-a')));
    await tester.pump();
    final callsBefore3 = store.calls.length;
    await confirmScope();
    expect(store.calls.length, callsBefore3);
    expect(find.text('书架'), findsWidgets); // 胶囊 + 段标题
    expect(find.text('斗破·甲源版'), findsNothing);
    expect(find.text('书架里没有「斗破」'), findsOneWidget);

    // 全部：点全部勾选一切，聚合重搜，胶囊显示「全部」。
    await openScope();
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-all')));
    await tester.pump();
    await confirmScope();
    expect(
      store.calls.sublist(callsBefore3),
      containsAll(['a:斗破:1', 'b:斗破:1']),
    );
    expect(find.text('全部'), findsOneWidget);
    expect(find.text('扩展'), findsOneWidget);
    expect(find.text('斗破·乙源版'), findsOneWidget);

    // 全取消时确定按钮禁用，不能空选。
    await openScope();
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-shelf')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-ext-a')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-ext-b')));
    await tester.pump();
    final confirm = tester.widget<FilledButton>(
      find.byKey(const ValueKey('shelf-search-scope-confirm')),
    );
    expect(confirm.onPressed, isNull);
  });
}
