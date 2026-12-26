import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  setUp(() {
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

  BookSource source() => BookSource({
    'bookSourceName': '分页测试源',
    'bookSourceUrl': 'https://page.example.test',
    'bookSourceType': 0,
    'enabled': true,
    'searchUrl': 'https://page.example.test/search?q={{key}}&page={{page}}',
  });

  List<SourceBookItem> pageItems(Iterable<int> numbers) => [
    for (final n in numbers)
      SourceBookItem(
        sourceUrl: 'https://page.example.test',
        bookUrl: 'https://page.example.test/book/$n',
        title: '分页书 $n',
        author: '作者 $n',
      ),
  ];

  testWidgets('online search results load the next page at the bottom', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final calls = <int>[];
    final src = source();
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: ShelfSearchScreen(
            onlySource: src,
            searchLoader: (source, keyword, page) async {
              calls.add(page);
              if (page == 1)
                return pageItems([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
              // Page 2 repeats the tail of page 1; dedupe keeps only new rows.
              if (page == 2)
                return pageItems([
                  10,
                  11,
                  12,
                  13,
                  14,
                  15,
                  16,
                  17,
                  18,
                  19,
                  20,
                  21,
                ]);
              // No new rows left: paging stops.
              return pageItems([20, 21]);
            },
          ),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), '分页');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(calls, [1]);
    expect(find.text('分页书 1'), findsOneWidget);
    expect(find.text('分页书 13'), findsNothing);

    final results = find.byKey(const ValueKey('shelf-search-results'));
    expect(results, findsOneWidget);
    ScrollableState scrollable() => tester.state<ScrollableState>(
      find.descendant(of: results, matching: find.byType(Scrollable)),
    );

    // Scrolling to the bottom requests the next page.
    scrollable().position.jumpTo(scrollable().position.maxScrollExtent);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(calls, [1, 2]);

    // The next page's fresh items are appended and reachable by scrolling;
    // a further bottom scroll requests page 3, whose rows are all repeats.
    scrollable().position.jumpTo(scrollable().position.maxScrollExtent);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(calls, [1, 2, 3]);
    expect(find.text('分页书 21'), findsOneWidget);

    // Nothing new on page 3 ends paging: no further requests and no footer.
    scrollable().position.jumpTo(scrollable().position.maxScrollExtent);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(calls, [1, 2, 3]);
    expect(
      find.byKey(const ValueKey('shelf-search-more-https://page.example.test')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });
}
