import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/source_explore_screen.dart';
import 'package:moli_reader/features/sources/source_manage_screen.dart';
import 'package:moli_reader/features/sources/source_store.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

Map<String, dynamic> _source(
  String name,
  String host, {
  bool explore = true,
  bool login = false,
}) => {
  'bookSourceName': name,
  'bookSourceUrl': 'https://$host.example/source',
  'bookSourceType': 0,
  'enabled': true,
  'enabledExplore': explore,
  'exploreUrl': explore ? '@js:[]' : '',
  'searchUrl': '/search?q={{key}}&page={{page}}',
  'ruleSearch': {'bookList': r'$.list', 'name': r'$.name'},
  'ruleExplore': {'bookList': r'$.list', 'name': r'$.name'},
  'ruleBookInfo': {'name': r'$.name'},
  'ruleToc': {'chapterList': r'$.list'},
  'ruleContent': {'content': r'$.content'},
  if (login) ...{
    'loginUrl': 'https://$host.example/login',
    'loginUiConfig': jsonEncode({
      'fields': [
        {'type': 'text', 'name': 'account', 'label': '账号'},
        {'type': 'password', 'name': 'password', 'label': '密码'},
      ],
    }),
  },
};

class _NoopExploreSource implements SourceExploreDataSource {
  @override
  Future<List<SourceCategory>> loadCategories() async => const [];

  @override
  Future<List<SourceBookItem>> loadBooks(
    SourceCategory category,
    int page, {
    String key = '',
  }) async => const [];

  @override
  Future<List<SourceCategory>> selectChannel(
    SourceCategory channel,
    String value, {
    Map<String, String> selectedValues = const <String, String>{},
  }) async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('moli_ui_rework_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => tempDir.path,
        );
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    await BookSourceStore.instance.bind(repo);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    controller.dispose();
    await db.close();
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  Widget app(Widget home, {void Function()? observerUnused}) =>
      MaterialApp(theme: MoliTheme.light(), home: home);

  testWidgets(
    'root bottom bar has four destinations and switching source drawer swaps discover content',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await BookSourceStore.instance.importText(
        jsonEncode([_source('甲源', 'a'), _source('乙源', 'b')]),
      );

      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: app(const LibraryScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('我的'), findsOneWidget);
      expect(find.text('发现'), findsOneWidget);
      expect(find.text('统计'), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('shelf-floating-search')),
        findsOneWidget,
      );

      await tester.tap(find.text('发现'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.byKey(const ValueKey('source-explore-switcher')),
        findsOneWidget,
      );
      expect(find.textContaining('个分类'), findsNothing);
      expect(
        tester
            .widget<SourceExploreScreen>(find.byType(SourceExploreScreen))
            .source
            .bookSourceName,
        '甲源',
      );

      await tester.tap(find.byKey(const ValueKey('source-explore-switcher')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          const ValueKey('source-explore-source-https://b.example/source'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        tester
            .widget<SourceExploreScreen>(find.byType(SourceExploreScreen))
            .source
            .bookSourceName,
        '乙源',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'discover drawer callback and single-source search entry work from the header',
    (tester) async {
      final first = BookSource({
        ..._source('甲源', 'a'),
        'loginUrl': 'https://a.example/login',
        'loginUi': '[{"type":"text","name":"account","label":"账号"}]',
      });
      final second = BookSource(_source('乙源', 'b'));
      String? selected;
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: app(
            SourceExploreScreen(
              source: first,
              dataSource: _NoopExploreSource(),
              switcherSources: [first, second],
              onSourceSelected: (source) => selected = source.bookSourceName,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('source-explore-login')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('source-explore-search')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('source-explore-switcher')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          const ValueKey('source-explore-source-https://b.example/source'),
        ),
      );
      await tester.pumpAndSettle();
      expect(selected, '乙源');

      await tester.tap(find.byKey(const ValueKey('source-explore-login')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('source-login-sheet')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('source-login-field-account')),
        findsOneWidget,
      );
      Navigator.of(
        tester.element(find.byKey(const ValueKey('source-login-sheet'))),
      ).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('source-explore-search')));
      await tester.pumpAndSettle();
      final search = tester.widget<ShelfSearchScreen>(
        find.byType(ShelfSearchScreen),
      );
      expect(search.onlySource?.key, first.key);
      expect(
        find.byKey(const ValueKey('shelf-search-scope-button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('shelf-search-scope-all')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shelf search scope lives in a drawer button to the right of a shortened field',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await BookSourceStore.instance.importText(
        jsonEncode([_source('甲源', 'a'), _source('乙源', 'b')]),
      );
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: app(const ShelfSearchScreen()),
        ),
      );
      await tester.pump();

      final scope = find.byKey(const ValueKey('shelf-search-scope-button'));
      expect(scope, findsOneWidget);
      expect(find.text('全部范围'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('shelf-search-scope-all')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('shelf-search-scope-shelf')),
        findsNothing,
      );

      final fieldRect = tester.getRect(find.byType(TextField));
      final scopeRect = tester.getRect(scope);
      expect(scopeRect.left, greaterThanOrEqualTo(fieldRect.right));
      expect(scopeRect.width, lessThanOrEqualTo(116));
      expect(scopeRect.right, lessThanOrEqualTo(390 - 18));

      await tester.tap(scope);
      await tester.pumpAndSettle();
      expect(find.text('搜索范围'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('shelf-search-scope-all')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('shelf-search-scope-shelf')),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey('shelf-search-scope-source-https://b.example/source'),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(
          const ValueKey('shelf-search-scope-source-https://b.example/source'),
        ),
      );
      await tester.pump();
      Navigator.of(tester.element(find.text('搜索范围'))).pop();
      await tester.pumpAndSettle();
      expect(find.text('2 个范围'), findsOneWidget, reason: '书架 + 甲源');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'management overflow handles ordering, explore toggle, export and login',
    (tester) async {
      tester.view.physicalSize = const Size(430, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await BookSourceStore.instance.importText(
        jsonEncode([
          _source('甲源', 'a', login: true),
          _source('乙源', 'b'),
          _source('丙源', 'c'),
        ]),
      );
      String? copied;
      BookSource? localSource;
      String? savedJson;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: app(
            BookSourceManageScreen(
              localExport: (source, json) async {
                localSource = source;
                savedJson = json;
                return true;
              },
            ),
          ),
        ),
      );
      await tester.pump();

      const a = 'https://a.example/source';
      const b = 'https://b.example/source';
      expect(find.byKey(const ValueKey('source-manage-export')), findsNothing);
      expect(find.byKey(const ValueKey('source-delete-$a')), findsNothing);
      expect(find.byKey(const ValueKey('source-manage-network')), findsNothing);
      expect(find.byKey(const ValueKey('source-manage-local')), findsNothing);

      Future<void> openMenu(String key) async {
        await tester.tap(find.byKey(ValueKey('source-more-$key')));
        await tester.pumpAndSettle();
      }

      await openMenu(a);
      expect(find.text('置顶'), findsOneWidget);
      expect(find.text('置底'), findsOneWidget);
      expect(find.text('单源搜索'), findsOneWidget);
      expect(find.text('登录'), findsOneWidget);
      expect(find.text('导出'), findsOneWidget);
      expect(find.text('禁用发现'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('source-action-bottom-$a')));
      await tester.pumpAndSettle();
      expect(BookSourceStore.instance.all.map((s) => s.bookSourceName), [
        '乙源',
        '丙源',
        '甲源',
      ]);

      await openMenu(a);
      await tester.tap(find.byKey(const ValueKey('source-action-top-$a')));
      await tester.pumpAndSettle();
      expect(BookSourceStore.instance.all.map((s) => s.bookSourceName), [
        '甲源',
        '乙源',
        '丙源',
      ]);

      await openMenu(b);
      await tester.tap(find.byKey(const ValueKey('source-action-explore-$b')));
      await tester.pumpAndSettle();
      expect(BookSourceStore.instance.all[1].enabledExplore, isFalse);
      expect(
        BookSourceStore.instance.exploreSources.map((s) => s.bookSourceName),
        ['甲源', '丙源'],
      );

      await openMenu(a);
      await tester.tap(find.byKey(const ValueKey('source-action-export-$a')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-export-network')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('source-export-local')), findsOneWidget);
      expect(find.text('网络导出'), findsOneWidget);
      expect(find.text('本地导出'), findsOneWidget);
      expect(copied, isNull, reason: '选导出方式前不应把书源放到剪贴板');
      await tester.tap(find.byKey(const ValueKey('source-export-network')));
      await tester.pumpAndSettle();
      final exported = jsonDecode(copied!) as List;
      expect(exported, hasLength(1));
      expect(exported.single['bookSourceName'], '甲源');
      expect(find.textContaining('已复制书源「甲源」'), findsOneWidget);

      copied = null;
      await openMenu(a);
      await tester.tap(find.byKey(const ValueKey('source-action-export-$a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('source-export-local')));
      await tester.pumpAndSettle();
      expect(copied, isNull, reason: '本地导出不应改写剪贴板');
      expect(localSource?.bookSourceName, '甲源');
      final savedSources = jsonDecode(savedJson!) as List;
      expect(savedSources, hasLength(1));
      expect(savedSources.single['bookSourceName'], '甲源');
      expect(find.textContaining('已导出书源「甲源」'), findsOneWidget);

      await openMenu(a);
      await tester.tap(find.byKey(const ValueKey('source-action-login-$a')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('source-login-sheet')), findsOneWidget);
      expect(find.text('甲源 · 登录'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('source-login-field-account')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('source-login-field-password')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'single-source search opens fixed to that source even when it is disabled',
    (tester) async {
      tester.view.physicalSize = const Size(430, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await BookSourceStore.instance.importText(
        jsonEncode([_source('甲源', 'a')]),
      );
      final source = BookSourceStore.instance.all.single;
      await BookSourceStore.instance.setEnabled(source, false);
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: app(const BookSourceManageScreen()),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(ValueKey('source-more-${source.key}')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('source-action-search-${source.key}')),
      );
      await tester.pumpAndSettle();
      final search = tester.widget<ShelfSearchScreen>(
        find.byType(ShelfSearchScreen),
      );
      expect(search.onlySource?.key, source.key);
      expect(find.text('甲源'), findsOneWidget);
      expect(find.text('全选'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
