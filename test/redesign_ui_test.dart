import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/library/search_history.dart';
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/book_cover.dart';
import 'package:provider/provider.dart';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('moli_redesign_ui');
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
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 90));
    }
  }

  testWidgets('v2 独立搜索页、历史长按删除、多功能入口与新版阅读器菜单', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() => controller.importSample());
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: const MoliApp(),
      ),
    );
    await settle(tester);
    expect(find.byType(LibraryScreen), findsOneWidget);
    expect(find.text('我的书架'), findsOneWidget);
    expect(find.byTooltip('搜索'), findsOneWidget);
    expect(find.byTooltip('书架工具'), findsOneWidget);

    // The sort tag used to open a bare PopupMenu route that made the first
    // tap look like a grey screen. It now uses the app's own sheet route.
    await tester.tap(find.byKey(const ValueKey('shelf-sort-trigger')));
    await settle(tester);
    expect(find.text('排序方式'), findsOneWidget);
    expect(find.byKey(const ValueKey('shelf-sort-title')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('shelf-sort-title')));
    await settle(tester);
    expect(find.text('按书名'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shelf-sort-trigger')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('shelf-sort-recent')));
    await settle(tester);
    expect(find.text('最近阅读'), findsOneWidget);

    await tester.tap(find.byTooltip('搜索'));
    await settle(tester);
    expect(find.byType(ShelfSearchScreen), findsOneWidget);
    final field = find.byType(TextField);
    await tester.enterText(field, '旧书页');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.tap(find.byTooltip('清除'));
    await tester.pump();
    expect(SearchHistoryStore.instance.terms, contains('旧书页'));
    expect(find.text('历史搜索'), findsOneWidget);
    await SearchHistoryStore.instance.add('活着');
    await tester.pump();
    await tester.longPress(find.text('旧书页'));
    await tester.pump();
    // 长按进入多选删除：该条默认选中，此时尚未删除。
    expect(SearchHistoryStore.instance.terms, contains('旧书页'));
    expect(find.text('删除所选(1)'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('shelf-search-history-check-旧书页')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('shelf-search-history-delete')));
    await tester.pump();
    expect(SearchHistoryStore.instance.terms, isNot(contains('旧书页')));
    expect(SearchHistoryStore.instance.terms, contains('活着'));
    expect(find.text('活着'), findsOneWidget);
    expect(find.text('已删除「旧书页」'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('shelf-search-clear-all')),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('返回'));
    await settle(tester);
    expect(find.byType(ShelfSearchScreen), findsNothing);
    await tester.tap(find.byTooltip('书架工具'));
    await settle(tester);
    expect(find.text('书架管理'), findsOneWidget);
    expect(find.text('分组管理'), findsOneWidget);
    expect(find.text('书架布局'), findsOneWidget);
    final toolsTitle = find.text('书架工具').last;
    Navigator.of(tester.element(toolsTitle)).pop();
    await settle(tester);

    await tester.tap(find.byType(BookCover).first);
    await settle(tester);
    expect(find.byType(ReaderScreen), findsOneWidget);
    await tester.tapAt(const Offset(195, 420));
    await settle(tester);
    expect(find.byKey(const ValueKey('reader-more')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-refresh')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-tts')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-day-night')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-menu-progress')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('reader-progress-slider')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reader-brightness-slider')),
      findsOneWidget,
    );
    expect(find.byTooltip('书签'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('reader-more')));
    await settle(tester);
    expect(find.byKey(const ValueKey('reader-add-bookmark')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-edit-content')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-highlights')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('v2 窄屏 320dp 与 2 倍字体：书架和阅读器菜单不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.runAsync(() => controller.importSample());
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: const MoliApp(),
      ),
    );
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('我的书架'), findsOneWidget);
    expect(find.byTooltip('搜索'), findsOneWidget);
    expect(find.byTooltip('书架工具'), findsOneWidget);

    await tester.tap(find.byType(BookCover).first);
    await settle(tester);
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(160, 330));
    await settle(tester);
    expect(find.byKey(const ValueKey('reader-more')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-tts')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-menu-progress')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
