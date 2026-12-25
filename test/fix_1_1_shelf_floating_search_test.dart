// 1.1.0 书架 task-3：上滑后 + 上方出现浮动搜索按钮；+ 改为先出
// 『导入文件 / 导入书源』两项菜单。与顶部原有的 搜索 / 书架工具 并存。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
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
import 'package:moli_reader/features/sources/source_entry.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

class _RouteSpy extends NavigatorObserver {
  final List<Route<dynamic>> pushed = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed.add(route);
  }
}

/// 记录是否调用了本地文件选择；导入文件菜单项必须落到 pickAndImport。
class _SpyController extends LibraryController {
  _SpyController({required super.repository, required super.importService});

  int localPickCalls = 0;

  @override
  Future<List<ImportOutcome>> pickAndImport() async {
    localPickCalls++;
    return const [];
  }
}

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late _SpyController controller;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('moli_11_shelf');
    addTearDown(() => dir.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => dir.path,
        );
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = _SpyController(
      repository: repo,
      importService: ImportService(repo),
    );
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Future<void> seedBooks(int count) async {
    for (var i = 0; i < count; i++) {
      final id = 'shelf$i';
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: id,
              title: '浮动搜索测试书 $i',
              author: const Value('沈知白'),
              format: 'txt',
              fileName: '$id.txt',
              totalWords: const Value(123456),
              addedAt: 1000,
            ),
          );
      for (var c = 0; c < 3; c++) {
        await db
            .into(db.chapters)
            .insert(
              ChaptersCompanion.insert(
                bookId: id,
                idx: c,
                title: '第${c + 1}章',
                blocksJson: '[]',
                wordCount: const Value(100),
              ),
            );
      }
    }
  }

  Future<void> pumpShelf(
    WidgetTester tester, {
    NavigatorObserver? observer,
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: theme ?? MoliTheme.light(),
          navigatorObservers: [?observer],
          home: const LibraryScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
  }

  Finder shelfScrollable() => find
      .descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      )
      .first;

  ScrollPosition shelfPosition(WidgetTester tester) =>
      tester.state<ScrollableState>(shelfScrollable()).position;

  const floatingKey = ValueKey('shelf-floating-search');
  const fabKey = ValueKey('shelf-import-button');

  testWidgets('上滑后浮动搜索出现在 + 上方，点击进入搜索，回顶收起', (tester) async {
    await seedBooks(12);
    await pumpShelf(tester);

    final floating = find.byKey(floatingKey);
    expect(floating, findsNothing, reason: '未滚动时不应常显浮动搜索');
    expect(find.byTooltip('搜索'), findsOneWidget, reason: '顶部原有搜索按钮保留');
    expect(find.byTooltip('搜索（浮动）'), findsNothing);

    final position = shelfPosition(tester);
    expect(position.maxScrollExtent, greaterThan(400));

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(120));
    expect(floating, findsOneWidget);
    expect(find.byTooltip('搜索（浮动）'), findsOneWidget);

    final floatingRect = tester.getRect(floating);
    final fabRect = tester.getRect(find.byKey(fabKey));
    expect(floatingRect.width, 48);
    expect(floatingRect.height, 48);
    expect(floatingRect.center.dx, closeTo(fabRect.center.dx, 0.5));
    expect(fabRect.top - floatingRect.bottom, inInclusiveRange(12, 16));
    expect(floatingRect.bottom, lessThan(844 - 90));

    await tester.tap(floating);
    await tester.pumpAndSettle();
    expect(find.byType(ShelfSearchScreen), findsOneWidget);

    Navigator.of(tester.element(find.byType(ShelfSearchScreen))).pop();
    await tester.pumpAndSettle();
    expect(floating, findsOneWidget, reason: '返回书架仍停在中段滚动位，浮动搜索仍在');

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 1200));
    await tester.pumpAndSettle();
    expect(position.pixels, 0);
    expect(floating, findsNothing, reason: '回到顶部后浮动搜索收起');
    expect(find.byTooltip('搜索'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('浮动搜索有迟滞：越过显示阈值才出现，回到顶部附近才收起', (tester) async {
    await seedBooks(12);
    await pumpShelf(tester);
    final floating = find.byKey(floatingKey);
    final position = shelfPosition(tester);

    position.jumpTo(110);
    await tester.pumpAndSettle();
    expect(floating, findsNothing);

    position.jumpTo(130);
    await tester.pumpAndSettle();
    expect(floating, findsOneWidget);

    position.jumpTo(100);
    await tester.pumpAndSettle();
    expect(floating, findsOneWidget, reason: '130 出现后，100 仍在收起阈值之上，不闪烁');

    position.jumpTo(80);
    await tester.pumpAndSettle();
    expect(floating, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点 + 先弹出导入文件 / 导入书源 两项；导入文件走本地选择', (tester) async {
    await seedBooks(2);
    await pumpShelf(tester);

    expect(find.byKey(fabKey), findsOneWidget);
    await tester.tap(find.byKey(fabKey));
    await tester.pumpAndSettle();

    expect(find.text('导入文件'), findsOneWidget);
    expect(find.text('导入书源'), findsOneWidget);
    expect(find.byKey(const ValueKey('shelf-import-file')), findsOneWidget);
    expect(find.byKey(const ValueKey('shelf-import-source')), findsOneWidget);
    expect(controller.localPickCalls, 0, reason: '点 + 不应直接拉起本地文件选择');

    await tester.tap(find.byKey(const ValueKey('shelf-import-file')));
    await tester.pumpAndSettle();
    expect(controller.localPickCalls, 1);
    expect(find.text('导入文件'), findsNothing, reason: '选完菜单收起');
    expect(find.byKey(const ValueKey('shelf-import-file')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点 + 后选 导入书源：菜单收起并进入书源入口的新界面', (tester) async {
    await seedBooks(2);
    final spy = _RouteSpy();
    await pumpShelf(tester, observer: spy);
    final before = spy.pushed.length;

    await tester.tap(find.byKey(fabKey));
    await tester.pumpAndSettle();
    expect(spy.pushed.length, before + 1, reason: '此前只应多出 + 菜单自己的 sheet 路由');

    await tester.tap(find.byKey(const ValueKey('shelf-import-source')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('导入文件'), findsNothing, reason: '+ 菜单已收起');
    expect(
      spy.pushed.length,
      greaterThan(before + 1),
      reason: 'openBookSourceImport 应推出书源入口界面',
    );
    expect(find.byType(BookSourceImportScreen), findsOneWidget);
    expect(find.text('从网络导入'), findsOneWidget);
    expect(find.text('从本地文件导入'), findsOneWidget);
    expect(controller.localPickCalls, 0, reason: '导入书源不走本地文件选择');
    expect(tester.takeException(), isNull);
  });

  testWidgets('黑夜主题：上滑浮动搜索与 + 菜单同样正常', (tester) async {
    await seedBooks(12);
    await pumpShelf(tester, theme: MoliTheme.dark());

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.byKey(floatingKey), findsOneWidget);

    await tester.tap(find.byKey(fabKey));
    await tester.pumpAndSettle();
    expect(find.text('导入文件'), findsOneWidget);
    expect(find.text('导入书源'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test(
    '书架源码：FAB 走 _openImportMenu，导入书源直接 await openBookSourceImport(context)',
    () {
      final source = File('lib/features/library/library_screen.dart')
          .readAsStringSync();
      expect(source, contains("import '../sources/source_entry.dart';"));
      expect(source, contains('_openImportMenu'));
      expect(source, contains('openBookSourceImport(context)'));
      expect(source, contains("ValueKey('shelf-floating-search')"));
      expect(source, contains('onTap: _openImportMenu'));
    },
  );
}
