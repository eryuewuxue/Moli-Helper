// 1.1.0 collection pages (书签 / 划线 / 笔记) + Editorial book detail.
//
// Covers the collection interactions: 书签 has long-press multi-select
// with 全选 / 取消 / 删除; 划线与笔记 keep their legacy floating header;
// system back leaves multi-select first; and the detail page keeps its
// data semantics in the new editorial layout; bookmarks live in the
// TOC sheet tab and editing in the top-right more menu (no duplicate
// 查看书签 / 编辑书籍 rows in the detail body).
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/bookmarks_list.dart';
import 'package:moli_reader/features/library/highlights_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/contents_sheet.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_selection_bar.dart';
import 'package:provider/provider.dart';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> seedCollection() async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'b1',
            title: '茉莉与旧书页',
            author: const Value('沈知白'),
            format: 'txt',
            fileName: 'b1.txt',
            addedAt: 1000,
          ),
        );
    for (var i = 0; i < 3; i++) {
      await repo.addBookmark(
        bookId: 'b1',
        chapterIndex: 0,
        blockIndex: i,
        charOffset: 0,
        chapterTitle: '第一章',
        excerpt: '书签摘录$i',
      );
    }
    await repo.addHighlight(
      bookId: 'b1',
      chapterIndex: 0,
      blockIndex: 0,
      startOffset: 0,
      endOffset: 2,
      excerpt: '划线摘录0',
      colorArgb: 0xFFFFF59D,
    );
    await repo.addHighlight(
      bookId: 'b1',
      chapterIndex: 0,
      blockIndex: 1,
      startOffset: 0,
      endOffset: 2,
      excerpt: '划线摘录1',
      colorArgb: 0xFFFFF59D,
    );
    await repo.addHighlight(
      bookId: 'b1',
      chapterIndex: 0,
      blockIndex: 2,
      startOffset: 0,
      endOffset: 2,
      excerpt: '带笔记的',
      colorArgb: 0xFFFFF59D,
      note: '我的想法',
    );
  }

  Future<void> pumpBookmarks(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: BookmarksList(repository: repo, onTap: (_) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('书签多选 (1.1.0)', () {
    testWidgets('长按进入多选 → 全选 → 取消 → 删除所选', (tester) async {
      await seedCollection();
      await pumpBookmarks(tester);
      expect(find.text('3 枚书签'), findsOneWidget);
      expect(find.text('多选'), findsOneWidget);

      await tester.longPress(find.text('书签摘录0'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 枚'), findsOneWidget);
      expect(find.text('3 枚书签'), findsNothing);
      expect(find.byTooltip('删除所选'), findsOneWidget);
      expect(find.byTooltip('分享所选'), findsOneWidget);

      await tester.tap(find.text('全选'));
      await tester.pump();
      expect(find.text('已选 3 枚'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pump();
      expect(find.textContaining('已选'), findsNothing);
      expect(find.text('多选'), findsOneWidget);
      expect(find.text('3 枚书签'), findsOneWidget);

      await tester.longPress(find.text('书签摘录1'));
      await tester.pump();
      expect(find.text('已选 1 枚'), findsOneWidget);
      await tester.tap(find.byTooltip('删除所选'));
      await tester.pumpAndSettle();
      expect(find.text('删除书签'), findsOneWidget);
      expect(find.text('确定删除选中的 1 枚书签吗？'), findsOneWidget);
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.text('2 枚书签'), findsOneWidget);
      expect(find.text('书签摘录1'), findsNothing);
      expect(find.text('书签摘录0'), findsOneWidget);
      expect(find.text('书签摘录2'), findsOneWidget);
      expect(await repo.listBookmarks('b1'), hasLength(2));
      expect(find.text('已删除 1 枚书签'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('系统返回先退出多选，之后再返回才离开页面', (tester) async {
      await seedCollection();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => Scaffold(
                          body: BookmarksList(repository: repo, onTap: (_) {}),
                        ),
                      ),
                    );
                  },
                  child: const Text('打开书签'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开书签'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('书签摘录0'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 枚'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      // Still on the bookmark page, but selection is gone.
      expect(find.byType(BookmarksList), findsOneWidget);
      expect(find.textContaining('已选'), findsNothing);
      expect(find.text('多选'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(BookmarksList), findsNothing);
      expect(find.text('打开书签'), findsOneWidget);
    });
  });

  group('合集页保留旧版悬浮标题', () {
    testWidgets('划线 / 笔记使用浮动胶囊标题，页签与多选保留', (tester) async {
      await seedCollection();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: HighlightsScreen(repository: repo),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // 1.1.0's centred collection header was replaced by the floating
      // capsule layout at the user's request. Keep checking the tabs,
      // counts, and multi-select controls that still carry the features.
      expect(find.byKey(const ValueKey('collection-title')), findsNothing);
      expect(find.text('划线 · 2 条'), findsOneWidget);
      expect(find.text('划线'), findsWidgets);
      expect(find.widgetWithText(ChoiceChip, '划线'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '书签'), findsOneWidget);
      // Multi-select entry is the top-right icon button; the control
      // row only appears while selecting.
      expect(find.byTooltip('多选'), findsOneWidget);
      expect(find.byType(MoliSelectionControls), findsNothing);

      // 笔记: the capsule title changes and now reports one entry.
      await tester.tap(find.widgetWithText(ChoiceChip, '笔记'));
      await tester.pumpAndSettle();
      expect(find.text('笔记 · 1 条'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '笔记'), findsOneWidget);

      // 书签: its restored 1.1.0 page keeps the bookmark count and actions.
      await tester.tap(find.widgetWithText(ChoiceChip, '书签'));
      await tester.pumpAndSettle();
      expect(find.text('书签'), findsWidgets);
      expect(find.widgetWithText(ChoiceChip, '书签'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('划线多选：长按 → 全选 → 取消；系统返回先退出多选', (tester) async {
      await seedCollection();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => HighlightsScreen(repository: repo),
                      ),
                    );
                  },
                  child: const Text('打开合集'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开合集'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('划线摘录0'));
      await tester.pump();
      expect(find.text('已选 1 条'), findsOneWidget);
      // The legacy highlights header is a horizontal scroll view; on a
      // narrow phone the extra selection actions are off its right edge.
      await tester.ensureVisible(find.text('全选'));
      await tester.pump();
      await tester.tap(find.text('全选'));
      await tester.pump();
      expect(find.text('已选 2 条'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pump();
      expect(find.textContaining('已选'), findsNothing);
      expect(find.text('划线 · 2 条'), findsOneWidget);

      await tester.longPress(find.text('划线摘录0'));
      await tester.pump();
      expect(find.text('已选 1 条'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(HighlightsScreen), findsOneWidget);
      expect(find.textContaining('已选'), findsNothing);
      expect(find.byTooltip('多选'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(HighlightsScreen), findsNothing);
      expect(find.text('打开合集'), findsOneWidget);
    });
  });

  group('详情页 Editorial 重排 (1.1.0)', () {
    late LibraryController controller;

    setUp(() {
      controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
    });

    tearDown(() {
      controller.dispose();
    });

    Future<void> seedDetail() async {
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
      await repo.addBookmark(
        bookId: 'a',
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 0,
        chapterTitle: '第一章 初见',
        excerpt: '书签摘录',
      );
      await repo.saveProgress(
        bookId: 'a',
        chapterIndex: 2,
        blockIndex: 0,
        charOffset: 0,
        percent: 0.42,
        finished: false,
      );
      await controller.reload();
    }

    Future<void> pumpDetail(
      WidgetTester tester, {
      Size size = const Size(390, 844),
      double textScale = 1,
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
            home: BookDetailScreen(bookId: 'a', onRead: (_) {}),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('标题居中 + Hero / 进度 / 数据条 / 新入口 + 旧数据不变', (tester) async {
      await seedDetail();
      await pumpDetail(tester);
      await tester.pumpAndSettle();
      expect(find.text('详情'), findsOneWidget);
      expect(tester.getCenter(find.text('详情')).dx, closeTo(195, 0.6));
      expect(find.textContaining('本地藏书 · TXT'), findsOneWidget);
      expect(find.text('茉莉与旧书页'), findsWidgets);
      expect(find.text('沈知白'), findsWidgets);
      expect(find.text('阅读进度'), findsNothing);
      expect(find.textContaining('42%'), findsWidgets);
      expect(find.text('书籍档案'), findsNothing);
      expect(find.text('查看书签'), findsNothing);
      expect(find.text('编辑书籍'), findsNothing);
      expect(find.textContaining('约 12.3 万字'), findsOneWidget);
      expect(find.textContaining('2 章'), findsWidgets);
      expect(find.text('目录'), findsOneWidget);
      expect(find.text('继续阅读'), findsOneWidget);
      expect(find.byType(Card), findsNothing);
      expect(find.byTooltip('返回'), findsOneWidget);
      expect(find.byTooltip('书籍功能'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('目录抽屉书签页签打开 ContentsSheet 的书签页', (tester) async {
      await seedDetail();
      await pumpDetail(tester);
      final toc = find.byKey(const ValueKey('detail-toc-button'));
      await tester.ensureVisible(toc);
      await tester.pumpAndSettle();
      await tester.tap(toc);
      await tester.pumpAndSettle();
      expect(find.byType(ContentsSheet), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, '书签'));
      await tester.pumpAndSettle();
      final chip = tester.widget<ChoiceChip>(
        find.widgetWithText(ChoiceChip, '书签'),
      );
      expect(chip.selected, isTrue);
      expect(find.textContaining('书签摘录'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('右上多功能菜单「编辑书籍」打开既有编辑面板', (tester) async {
      await seedDetail();
      await pumpDetail(tester);
      await tester.tap(find.byKey(const ValueKey('detail-more-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('book-more-edit')));
      await tester.pumpAndSettle();
      expect(find.text('编辑书籍信息'), findsOneWidget);
      expect(find.byType(TextField), findsNWidgets(2));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('编辑书籍信息'), findsNothing);
      expect(find.byType(BookDetailScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('320x640 2x 字号：新排版不溢出，目录入口仍可打开', (tester) async {
      await seedDetail();
      await pumpDetail(tester, size: const Size(320, 640), textScale: 2);
      expect(tester.takeException(), isNull);
      expect(find.text('详情'), findsOneWidget);
      final link = find.byKey(const ValueKey('detail-toc-button'));
      // ensureVisible 默认把入口滚到视口顶端、悬浮标题之下；
      // 用 alignment 滚到中部再点（真实用户同样会多滚一点）。
      await Scrollable.ensureVisible(tester.element(link), alignment: 0.3);
      await tester.pumpAndSettle();
      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(find.byType(ContentsSheet), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
