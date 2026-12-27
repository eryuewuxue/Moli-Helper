// 1.0.9 shelf group: book detail page, metadata/cover editing,
// generated dai-blue covers, continue card data, sort / pin /
// layout persistence, shelf search, delete-copy counts.
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/book_cover.dart';
import 'package:provider/provider.dart';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  Future<void> seedBook({
    required String id,
    required String title,
    String author = '佚名',
    int addedAt = 1000,
    int? lastOpenedAt,
    int totalWords = 123456,
    int chapters = 3,
    double? percent,
    int progressChapter = 1,
  }) async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: id,
            title: title,
            author: Value(author),
            format: 'txt',
            fileName: '$id.txt',
            totalWords: Value(totalWords),
            addedAt: addedAt,
            lastOpenedAt: Value(lastOpenedAt),
          ),
        );
    for (var i = 0; i < chapters; i++) {
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: id,
              idx: i,
              title: '第${i + 1}章',
              blocksJson: '[]',
              wordCount: const Value(100),
            ),
          );
    }
    if (percent != null) {
      await repo.saveProgress(
        bookId: id,
        chapterIndex: progressChapter,
        blockIndex: 0,
        charOffset: 0,
        percent: percent,
        finished: percent >= 1,
      );
    }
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

  group('repository metadata + stats', () {
    test('updateBookMetadata trims, defaults author, rejects empty', () async {
      await seedBook(id: 'a', title: '旧名', author: '旧作者');
      expect(
        await repo.updateBookMetadata('a', title: '  新名 ', author: ' '),
        isTrue,
      );
      final book = await repo.getBook('a');
      expect(book!.title, '新名');
      expect(book.author, '佚名');
      expect(
        () => repo.updateBookMetadata('a', title: '  ', author: 'x'),
        throwsArgumentError,
      );
      expect(
        await repo.updateBookMetadata('missing', title: 'x', author: 'y'),
        isFalse,
      );
    });

    test('setBookCover stores asset, clearBookCover unlinks', () async {
      await seedBook(id: 'a', title: '书');
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final coverId = await repo.setBookCover(
        'a',
        bytes: bytes,
        mimeType: 'image/png',
      );
      expect(coverId, isNotNull);
      expect((await repo.getBook('a'))!.coverAssetId, coverId);
      expect((await repo.getAssetBytesForIds([coverId!]))[coverId], bytes);

      // Replacing reclaims the previous cover-only asset.
      final coverId2 = await repo.setBookCover(
        'a',
        bytes: Uint8List.fromList([9, 9]),
        mimeType: 'image/jpeg',
      );
      expect((await repo.getBook('a'))!.coverAssetId, coverId2);
      expect(await repo.getAssetBytesForIds([coverId]), isEmpty);

      expect(await repo.clearBookCover('a'), isTrue);
      expect((await repo.getBook('a'))!.coverAssetId, isNull);
      expect(
        () => repo.setBookCover('a', bytes: Uint8List(0), mimeType: 'x'),
        throwsArgumentError,
      );
    });

    test(
      'bookDetailStats counts chapters/highlights/notes/bookmarks',
      () async {
        await seedBook(id: 'a', title: '书', chapters: 2, percent: 0.5);
        // A volume title page must not count as a chapter.
        await db
            .into(db.chapters)
            .insert(
              ChaptersCompanion.insert(
                bookId: 'a',
                idx: 9,
                title: '第一卷',
                blocksJson: '[]',
                kind: const Value('volume'),
              ),
            );
        await repo.addHighlight(
          bookId: 'a',
          chapterIndex: 0,
          blockIndex: 0,
          startOffset: 0,
          endOffset: 2,
          excerpt: '摘录一',
          colorArgb: 0xFF000000,
          note: '我的笔记',
        );
        await repo.addHighlight(
          bookId: 'a',
          chapterIndex: 0,
          blockIndex: 1,
          startOffset: 0,
          endOffset: 2,
          excerpt: '摘录二',
          colorArgb: 0xFF000000,
        );
        await repo.addBookmark(
          bookId: 'a',
          chapterIndex: 1,
          blockIndex: 0,
          charOffset: 0,
          chapterTitle: '第2章',
          excerpt: '书签处',
        );
        final stats = await repo.bookDetailStats('a');
        expect(stats.chapterCount, 2);
        expect(stats.highlightCount, 2);
        expect(stats.noteCount, 1);
        expect(stats.bookmarkCount, 1);
        expect(stats.currentChapterTitle, '第2章');
      },
    );
  });

  group('controller sort / pin / layout / search / continue', () {
    Future<void> seedShelf() async {
      await seedBook(
        id: 'b1',
        title: '乙书',
        author: '张三',
        addedAt: 100,
        lastOpenedAt: 500,
        percent: 0.2,
      );
      await seedBook(
        id: 'b2',
        title: '甲书',
        author: '李四',
        addedAt: 300,
        lastOpenedAt: 900,
        percent: 0.8,
      );
      await seedBook(id: 'b3', title: '丙书', author: '张三', addedAt: 200);
      await controller.reload();
    }

    List<String> visibleIds() =>
        controller.visibleItems.map((e) => e.book.id).toList();

    test('sort orders: recent / title / imported / progress', () async {
      await seedShelf();
      expect(visibleIds(), ['b2', 'b1', 'b3']); // recent default
      controller.setSort(ShelfSort.title);
      final titles = controller.visibleItems.map((e) => e.book.title).toList();
      final sorted = [...titles]..sort();
      expect(titles, sorted);
      controller.setSort(ShelfSort.imported);
      expect(visibleIds(), ['b2', 'b3', 'b1']);
      controller.setSort(ShelfSort.progress);
      expect(visibleIds(), ['b2', 'b1', 'b3']);
    });

    test('pin floats above sort and persists with sort/layout', () async {
      await seedShelf();
      controller.setSort(ShelfSort.imported);
      controller.setLayout(ShelfLayout.list);
      controller.togglePin('b1');
      expect(controller.isPinned('b1'), isTrue);
      expect(visibleIds().first, 'b1');
      // Let the fire-and-forget persistence land.
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final fresh = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      addTearDown(fresh.dispose);
      await fresh.reload();
      expect(fresh.sort, ShelfSort.imported);
      expect(fresh.layout, ShelfLayout.list);
      expect(fresh.isPinned('b1'), isTrue);
      expect(fresh.visibleItems.first.book.id, 'b1');

      controller.togglePin('b1');
      expect(controller.isPinned('b1'), isFalse);
    });

    test('search filters by title and author', () async {
      await seedShelf();
      controller.setQuery('张三');
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(visibleIds().toSet(), {'b1', 'b3'});
      controller.setQuery('甲');
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(visibleIds(), ['b2']);
      controller.setQuery('');
      expect(visibleIds(), hasLength(3));
    });

    test('continueItem is most recently opened unfinished + chapter', () async {
      await seedShelf();
      expect(controller.continueItem!.book.id, 'b2');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.continueChapterTitle, '第2章');
      // Pinning/sorting must not change the continue book.
      controller.togglePin('b1');
      controller.setSort(ShelfSort.title);
      expect(controller.continueItem!.book.id, 'b2');
    });

    test('deleteBook also drops the pin', () async {
      await seedShelf();
      controller.togglePin('b3');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await controller.deleteBook('b3');
      expect(controller.isPinned('b3'), isFalse);
      expect(visibleIds(), isNot(contains('b3')));
    });
  });

  group('generated cover', () {
    test('every palette is dai-blue family, never grey/white', () {
      for (var i = 0; i < 64; i++) {
        final palette = coverPaletteFor('seed-$i');
        for (final color in [palette.start, palette.end]) {
          // Dark (no white placeholder) and blue-dominant.
          expect(color.computeLuminance(), lessThan(0.12));
          expect(color.b, greaterThanOrEqualTo(color.r));
        }
        expect(palette.ink.computeLuminance(), greaterThan(0.7));
      }
    });

    test('initial skips punctuation and falls back to 书', () {
      expect(generatedCoverInitial('《茉莉》'), '茉');
      expect(generatedCoverInitial('  夜航'), '夜');
      expect(generatedCoverInitial(''), '书');
      expect(generatedCoverInitial('《》'), '书');
    });

    testWidgets('long title cover renders without overflow', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 96,
              height: 144,
              child: BookCover(
                title: '这是一个非常非常长的书名用来测试默认封面省略号处理是否正常工作不会溢出',
                author: '某位作者的名字也很长很长很长',
                seed: 'long',
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('detail page', () {
    Future<void> pumpDetail(
      WidgetTester tester, {
      Size size = const Size(390, 844),
      double textScale = 1,
      ValueChanged<BookShelfItem>? onRead,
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
            home: BookDetailScreen(bookId: 'a', onRead: onRead ?? (_) {}),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('shows metadata, stats and actions; edit saves', (
      tester,
    ) async {
      await seedBook(id: 'a', title: '茉莉与旧书页', author: '沈知白', percent: 0.42);
      await repo.addHighlight(
        bookId: 'a',
        chapterIndex: 0,
        blockIndex: 0,
        startOffset: 0,
        endOffset: 2,
        excerpt: '摘录',
        colorArgb: 0xFF000000,
        note: '笔记',
      );
      await controller.reload();
      await pumpDetail(tester);

      expect(find.text('茉莉与旧书页'), findsWidgets);
      expect(find.text('沈知白'), findsWidgets);
      expect(find.textContaining('约 12.3 万字'), findsOneWidget);
      expect(find.textContaining('3 章'), findsWidgets);
      expect(find.textContaining('42%'), findsWidgets);
      expect(find.textContaining('1 条'), findsWidgets); // 划线 + 笔记
      expect(find.textContaining('书签 0 个'), findsOneWidget);
      expect(find.text('继续阅读'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 1.0.10: actions live behind the top-right 功能收纳键
      // (tooltip 书籍功能); the page body has no edit/remove rows.
      expect(find.text('编辑信息'), findsNothing);
      expect(find.text('移除这本书'), findsNothing);
      await tester.tap(find.byTooltip('书籍功能'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑书名 / 作者 / 封面'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, '茉莉与旧书页'), '新书名');
      await tester.enterText(find.widgetWithText(TextField, '沈知白'), '新作者');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect((await repo.getBook('a'))!.title, '新书名');
      expect((await repo.getBook('a'))!.author, '新作者');
      expect(find.text('新书名'), findsWidgets);
      // Let the success toast's timer expire before teardown.
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('delete confirm names highlights/notes/bookmarks', (
      tester,
    ) async {
      await seedBook(id: 'a', title: '待删的书', percent: 0.1);
      await repo.addHighlight(
        bookId: 'a',
        chapterIndex: 0,
        blockIndex: 0,
        startOffset: 0,
        endOffset: 2,
        excerpt: '摘录',
        colorArgb: 0xFF000000,
        note: '笔记',
      );
      await repo.addBookmark(
        bookId: 'a',
        chapterIndex: 0,
        blockIndex: 0,
        charOffset: 0,
        chapterTitle: '第1章',
        excerpt: 'x',
      );
      await controller.reload();
      await pumpDetail(tester);
      // 1.0.10: remove is inside the 功能收纳键 sheet.
      await tester.tap(find.byTooltip('书籍功能'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移除这本书'));
      await tester.pumpAndSettle();
      expect(find.textContaining('划线与笔记'), findsOneWidget);
      expect(find.textContaining('1 条划线'), findsOneWidget);
      expect(find.textContaining('1 个书签'), findsOneWidget);
      // Cancel keeps the book.
      await tester.tap(find.text('先留着'));
      await tester.pumpAndSettle();
      expect(await repo.getBook('a'), isNotNull);
    });

    testWidgets('narrow screen + 2x font + long title: no overflow', (
      tester,
    ) async {
      await seedBook(
        id: 'a',
        title: '这是一个非常非常长的书名用来测试详情页在窄屏大字体下不会溢出也不会挤掉返回按钮',
        author: '作者名字也很长很长很长很长很长',
        percent: 0.5,
      );
      await controller.reload();
      await pumpDetail(tester, size: const Size(320, 640), textScale: 2);
      expect(find.byTooltip('返回'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('formatWordCount boundaries', () {
      expect(formatWordCount(0), '字数未知');
      expect(formatWordCount(9999), '9999 字');
      expect(formatWordCount(10000), '约 1 万字');
      expect(formatWordCount(123456), '约 12.3 万字');
      expect(formatWordCount(2000000), '约 200 万字');
    });
  });
}
