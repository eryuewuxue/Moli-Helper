// 1.0.16 detail-page 目录: two independent floating capsules
// （目录 left of a shortened 开始/继续阅读）, the contents sheet
// over the same chapter metas the reader reads, and chapter
// picks opening the reader positioned at that chapter.
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/contents_sheet.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  Future<void> seedBook({double? percent, int progressChapter = 2}) async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'a',
            title: '茉莉与旧书页',
            author: const Value('沈知白'),
            format: 'txt',
            fileName: 'a.txt',
            totalWords: const Value(123456),
            addedAt: 1000,
          ),
        );
    const chapters = <(String, String)>[
      ('第一卷 风起', 'volume'),
      ('第一章 初见', 'chapter'),
      ('第二章 夜话', 'chapter'),
      ('第三章 远行', 'chapter'),
    ];
    for (var i = 0; i < chapters.length; i++) {
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: 'a',
              idx: i,
              title: chapters[i].$1,
              blocksJson: '[]',
              wordCount: const Value(100),
              kind: Value(chapters[i].$2),
            ),
          );
    }
    if (percent != null) {
      await repo.saveProgress(
        bookId: 'a',
        chapterIndex: progressChapter,
        blockIndex: 0,
        charOffset: 0,
        percent: percent,
        finished: percent >= 1,
      );
    }
    await controller.reload();
  }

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

  Future<void> pumpDetail(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double textScale = 1,
    void Function(BookShelfItem, int, {int? block, int? offset})? onReadChapter,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: BookDetailScreen(
            bookId: 'a',
            onRead: (_) {},
            onReadChapter: onReadChapter,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('目录 and 阅读 are separate capsules on one row', (tester) async {
    await seedBook(percent: 0.42);
    await pumpDetail(tester);

    final toc = find.byKey(const ValueKey('detail-toc-button'));
    final read = find.byKey(const ValueKey('detail-read-button'));
    expect(toc, findsOneWidget);
    expect(read, findsOneWidget);
    expect(find.text('目录'), findsOneWidget);
    expect(find.text('继续阅读'), findsOneWidget);

    final tocRect = tester.getRect(toc);
    final readRect = tester.getRect(read);
    // Same row, 目录 on the left, a real gap between the two
    // capsules (not one joined bar), both >= 48dp tall.
    expect(tocRect.center.dy, closeTo(readRect.center.dy, 1));
    expect(tocRect.right, lessThan(readRect.left));
    expect(readRect.left - tocRect.right, greaterThanOrEqualTo(8));
    expect(tocRect.height, greaterThanOrEqualTo(48));
    expect(readRect.height, greaterThanOrEqualTo(48));
    // 阅读 is shortened: it no longer spans the full content
    // width (390 - 16*2 margins) the old button occupied.
    expect(readRect.width, lessThan(390 - 32));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping 目录 opens contents; picking a chapter jumps', (
    tester,
  ) async {
    await seedBook(percent: 0.42, progressChapter: 2);
    BookShelfItem? pickedItem;
    int? pickedChapter;
    await pumpDetail(
      tester,
      onReadChapter: (item, chapter, {block, offset}) {
        pickedItem = item;
        pickedChapter = chapter;
      },
    );

    await tester.tap(find.byKey(const ValueKey('detail-toc-button')));
    await tester.pumpAndSettle();

    // 卷/章 layering from the same metas the reader reads, with
    // the progress chapter （第二章， index 2) highlighted.
    expect(find.byType(ContentsSheet), findsOneWidget);
    expect(find.text('第一卷 风起'), findsOneWidget);
    expect(find.text('卷'), findsOneWidget);
    expect(find.text('第一章 初见'), findsOneWidget);
    expect(find.text('第二章 夜话'), findsOneWidget);
    expect(find.byIcon(Icons.menu_book_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('第三章 远行'));
    await tester.pumpAndSettle();
    expect(pickedItem?.book.id, 'a');
    expect(pickedChapter, 3);
  });

  testWidgets('without a wired callback the chapter opens the reader', (
    tester,
  ) async {
    await seedBook();
    await pumpDetail(tester);
    expect(find.text('开始阅读'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('detail-toc-button')));
    await tester.pumpAndSettle();
    // Unread: no chapter is highlighted as current.
    expect(find.byIcon(Icons.menu_book_rounded), findsNothing);

    await tester.tap(find.text('第二章 夜话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    final reader = tester.widget<ReaderScreen>(find.byType(ReaderScreen));
    expect(reader.book.id, 'a');
    expect(reader.initialChapter, 2);
    // 1.0.17: detail page stays under the reader; back returns
    // to it instead of landing on the shelf.
    expect(find.byType(BookDetailScreen, skipOffstage: false), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(ReaderScreen), findsNothing);
    expect(find.byType(BookDetailScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-toc-button')), findsOneWidget);
  });

  testWidgets('320dp at large font scale does not overflow', (tester) async {
    await seedBook(percent: 0.42);
    await pumpDetail(tester, size: const Size(320, 640), textScale: 2);

    final tocRect = tester.getRect(
      find.byKey(const ValueKey('detail-toc-button')),
    );
    final readRect = tester.getRect(
      find.byKey(const ValueKey('detail-read-button')),
    );
    expect(tocRect.right, lessThanOrEqualTo(readRect.left));
    expect(readRect.right, lessThanOrEqualTo(320 - 16));
    expect(tocRect.height, greaterThanOrEqualTo(48));
    expect(readRect.height, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);

    // The contents sheet also survives the large font scale.
    await tester.tap(find.byKey(const ValueKey('detail-toc-button')));
    await tester.pumpAndSettle();
    expect(find.byType(ContentsSheet), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
