import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/source_service.dart';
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
    'bookSourceName': '测试书源',
    'bookSourceUrl': 'https://source.example.test',
    'bookSourceType': 0,
    'enabled': true,
  });

  const seed = SourceBookItem(
    sourceUrl: 'https://source.example.test',
    title: '搜索结果里的书名',
    author: '快照作者',
    intro: '快照简介已经可以阅读。',
    kind: '玄幻',
    lastChapter: '旧章节',
    wordCount: '12万字',
    bookUrl: '/book/1',
  );

  Widget host(Widget home) => ChangeNotifierProvider<LibraryController>.value(
    value: controller,
    child: MaterialApp(theme: MoliTheme.light(), home: home),
  );

  Future<void> pumpOnline(
    WidgetTester tester, {
    required OnlineBookInfoLoader loadInfo,
    Size size = const Size(390, 844),
    double textScale = 1,
    Future<String> Function(BookSource, SourceBookItem)? onAddToShelf,
    OnlineTocLoader? tocLoader,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: host(
            BookDetailScreen.online(
              source: source(),
              item: seed,
              onlineInfoLoader: loadInfo,
              onlineCoverLoader: (_, _) async => null,
              onlineAddToShelfLoader: onAddToShelf,
              onlineTocLoader: tocLoader,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('online preview uses unified page and upgrades snapshot', (
    tester,
  ) async {
    final pending = Completer<SourceBookInfo>();
    BookSource? requestedSource;
    String? requestedUrl;
    await pumpOnline(
      tester,
      loadInfo: (s, url) {
        requestedSource = s;
        requestedUrl = url;
        return pending.future;
      },
    );

    expect(find.byType(BookDetailScreen), findsOneWidget);
    expect(find.text('搜索结果里的书名'), findsWidgets);
    expect(find.text('快照作者'), findsWidgets);
    expect(find.text('快照简介已经可以阅读。'), findsOneWidget);
    expect(find.text('在线预览'), findsOneWidget);
    expect(find.text('未加入'), findsOneWidget);
    expect(find.text('正在从书源获取完整详情…'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-toc-button')), findsOneWidget);
    expect(find.text('目录'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-read-button')), findsOneWidget);
    expect(find.text('开始阅读'), findsOneWidget);
    expect(find.text('加入书架'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-shelf-button')), findsOneWidget);
    expect(requestedSource?.bookSourceName, '测试书源');
    expect(requestedUrl, '/book/1');

    pending.complete(
      const SourceBookInfo(
        bookUrl: '/book/1',
        tocUrl: '/toc/1',
        name: '完整详情里的书名',
        author: '完整作者',
        intro: '这是从书源取回的完整简介。',
        kind: '都市',
        lastChapter: '终章 归来',
        wordCount: '35万',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('完整详情里的书名'), findsWidgets);
    expect(find.text('完整作者'), findsWidgets);
    expect(find.text('这是从书源取回的完整简介。'), findsOneWidget);
    expect(find.text('终章 归来'), findsOneWidget);
    expect(find.text('都市'), findsOneWidget);
    expect(find.text('正在从书源获取完整详情…'), findsNothing);
    expect(find.byKey(const ValueKey('detail-online-error')), findsNothing);
    expect(find.text('开始阅读'), findsOneWidget);
    expect(find.text('加入书架'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed detail fetch keeps snapshot and retry recovers', (
    tester,
  ) async {
    var calls = 0;
    await pumpOnline(
      tester,
      loadInfo: (s, url) async {
        calls++;
        if (calls == 1) throw Exception('private transport detail');
        return const SourceBookInfo(
          bookUrl: '/book/1',
          tocUrl: '/toc/1',
          name: '重试后的书名',
          author: '重试后的作者',
          intro: '重试后取回的内容简介。',
          lastChapter: '新的最新章节',
        );
      },
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const ValueKey('detail-online-error')), findsOneWidget);
    expect(find.text('加载失败，请稍后重试'), findsOneWidget);
    expect(find.textContaining('private transport detail'), findsNothing);
    expect(find.text('搜索结果里的书名'), findsWidgets);
    expect(find.text('快照简介已经可以阅读。'), findsOneWidget);
    expect(find.text('开始阅读'), findsOneWidget);
    expect(find.text('加入书架'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('detail-online-retry')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(calls, 2);
    expect(find.byKey(const ValueKey('detail-online-error')), findsNothing);
    expect(find.text('重试后的书名'), findsWidgets);
    expect(find.text('重试后取回的内容简介。'), findsOneWidget);
    expect(find.text('新的最新章节'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shelf online book keeps cached overview and offline actions', (
    tester,
  ) async {
    const sourceUrl = 'https://source.example.test';
    const bookUrl = '/book/1';
    final id = onlineBookId(sourceUrl, bookUrl);
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: id,
            title: '已入架的在线书',
            author: const Value('本书作者'),
            format: 'online',
            fileName: '测试书源',
            totalWords: const Value(120000),
            addedAt: 1000,
            sourcePath: const Value(bookUrl),
            sourceBytes: const Value(0),
          ),
        );
    await repo.setSetting(
      OnlineBookMeta.settingKey(id),
      '{"sourceUrl":"$sourceUrl","bookUrl":"$bookUrl","tocUrl":"/toc/1",'
      '"sourceName":"测试书源","kind":"悬疑","lastChapter":"第 88 章",'
      '"intro":"断网时也应显示缓存简介。","wordCountText":"12万字"}',
    );
    await repo.saveProgress(
      bookId: id,
      chapterIndex: 0,
      blockIndex: 0,
      charOffset: 0,
      percent: 0.25,
      finished: false,
    );
    await controller.reload();

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      host(
        BookDetailScreen(
          bookId: id,
          onRead: (_) {},
          onReadChapter: (_, _, {block, offset}) {},
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('已入架的在线书'), findsWidgets);
    expect(find.text('在线书源 · 测试书源'), findsOneWidget);
    expect(find.text('内容简介'), findsOneWidget);
    expect(find.text('断网时也应显示缓存简介。'), findsOneWidget);
    expect(find.text('第 88 章'), findsOneWidget);
    expect(find.text('悬疑'), findsOneWidget);
    expect(find.text('继续阅读'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-shelf-button')), findsOneWidget);
    expect(find.text('移除书架'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-toc-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-toc-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-bookmarks-link')), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-edit-link')), findsOneWidget);
    expect(find.text('在线预览'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('online preview stays usable on narrow large-text layout', (
    tester,
  ) async {
    await pumpOnline(
      tester,
      size: const Size(320, 640),
      textScale: 2,
      loadInfo: (s, url) async => throw Exception('offline'),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('内容简介'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-online-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-read-button')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'online read opens preview reader without joining shelf; shelf sits above read',
    (tester) async {
      var addCalls = 0;
      await pumpOnline(
        tester,
        loadInfo: (s, url) async => const SourceBookInfo(
          bookUrl: '/book/1',
          tocUrl: '/toc/1',
          name: '在线预览书',
          author: '预览作者',
        ),
        onAddToShelf: (s, item) async {
          addCalls++;
          return 'unexpected';
        },
      );
      await tester.pump(const Duration(milliseconds: 50));

      final tocRect = tester.getRect(
        find.byKey(const ValueKey('detail-toc-button')),
      );
      final shelfRect = tester.getRect(
        find.byKey(const ValueKey('detail-shelf-button')),
      );
      final readRect = tester.getRect(
        find.byKey(const ValueKey('detail-read-button')),
      );
      // The shelf toggle is stacked directly above the read capsule, both in
      // the right column next to the same 目录 capsule local books use.
      expect(shelfRect.bottom, lessThan(readRect.top));
      expect(shelfRect.left, moreOrLessEquals(readRect.left, epsilon: 0.5));
      expect(shelfRect.width, moreOrLessEquals(readRect.width, epsilon: 0.5));
      expect(shelfRect.left, greaterThan(tocRect.right));
      expect(readRect.left, greaterThan(tocRect.right));
      expect(tocRect.bottom, moreOrLessEquals(readRect.bottom, epsilon: 0.5));

      await tester.tap(find.byKey(const ValueKey('detail-read-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(addCalls, 0);
      expect(controller.allItems, isEmpty);
      expect(tester.takeException(), isNull);

      // Flush the preview reader's bootstrap timers/network failure.
      await tester.pump(const Duration(milliseconds: 900));
    },
  );

  testWidgets(
    'online shelf capsule adds without opening and removes in place',
    (tester) async {
      var addCalls = 0;
      await pumpOnline(
        tester,
        loadInfo: (_, _) async => throw Exception('offline'),
        onAddToShelf: (bookSource, item) async {
          addCalls++;
          final id = onlineBookId(bookSource.bookSourceUrl, item.bookUrl);
          await db
              .into(db.books)
              .insert(
                BooksCompanion.insert(
                  id: id,
                  title: item.title,
                  author: Value(item.author),
                  format: 'online',
                  fileName: bookSource.bookSourceName,
                  totalWords: Value(parseChineseCount(item.wordCount)),
                  addedAt: 1000,
                  sourcePath: Value(item.bookUrl),
                  sourceBytes: const Value(0),
                ),
              );
          return id;
        },
      );
      await tester.pump(const Duration(milliseconds: 50));
      final shelf = find.byKey(const ValueKey('detail-shelf-button'));
      expect(find.text('开始阅读'), findsOneWidget);
      expect(find.text('加入书架'), findsOneWidget);

      // Joining the shelf is independent: it must not navigate to the reader.
      await tester.tap(shelf);
      await tester.pumpAndSettle();
      expect(addCalls, 1);
      expect(find.byType(ReaderScreen), findsNothing);
      expect(find.byType(BookDetailScreen), findsOneWidget);
      expect(find.text('移除书架'), findsOneWidget);
      expect(controller.allItems, hasLength(1));

      // Removing keeps the same online preview open and restores the add
      // action, rather than discarding the source snapshot and popping.
      await tester.pump(const Duration(milliseconds: 1300));
      await tester.pumpAndSettle();
      await tester.tap(shelf);
      await tester.pumpAndSettle();
      expect(find.text('移除'), findsOneWidget);
      await tester.tap(find.text('移除'));
      await tester.pumpAndSettle();
      // The database delete and the controller's follow-up shelf reload are
      // asynchronous; give both time to finish before checking the page.
      await tester.runAsync(() async {
        for (var i = 0; i < 40 && controller.allItems.isNotEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      });
      await tester.pumpAndSettle();
      expect(controller.allItems, isEmpty);
      expect(find.byType(BookDetailScreen), findsOneWidget);
      expect(find.text('开始阅读'), findsOneWidget);
      expect(find.text('加入书架'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // The retained preview can be added back without leaving the page.
      await tester.pump(const Duration(milliseconds: 1300));
      await tester.pumpAndSettle();
      await tester.tap(shelf);
      await tester.pumpAndSettle();
      expect(addCalls, 2);
      expect(controller.allItems, hasLength(1));
      expect(find.text('移除书架'), findsOneWidget);
      expect(find.byType(ReaderScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('online detail loading spinner repaints in its own layer', (
    tester,
  ) async {
    final pending = Completer<SourceBookInfo>();
    await pumpOnline(tester, loadInfo: (_, _) => pending.future);

    final spinner = find.byType(MoliSpinner);
    expect(spinner, findsOneWidget);
    // The ticking spinner must be isolated in a tiny RepaintBoundary; sharing
    // the scrollable body's layer re-recorded the whole detail page every
    // frame while the source details loaded (scroll stutter).
    final nearestBoundary = find
        .ancestor(of: spinner, matching: find.byType(RepaintBoundary))
        .first;
    final size = tester.getSize(nearestBoundary);
    expect(size.width, lessThanOrEqualTo(48));
    expect(size.height, lessThanOrEqualTo(48));

    pending.complete(
      const SourceBookInfo(
        bookUrl: '/book/1',
        tocUrl: '/toc/1',
        name: '完整详情里的书名',
        author: '完整作者',
        intro: '这是从书源取回的完整简介。',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(MoliSpinner), findsNothing);
    expect(find.text('这是从书源取回的完整简介。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('online toc drawer opens at once and shows reader loading dot', (
    tester,
  ) async {
    final toc = Completer<List<SourceChapterItem>>();
    await pumpOnline(
      tester,
      loadInfo: (_, _) async => const SourceBookInfo(
        bookUrl: '/book/1',
        tocUrl: '/toc/1',
        name: '搜索结果里的书名',
        author: '快照作者',
        intro: '快照简介已经可以阅读。',
      ),
      tocLoader: (_, _) => toc.future,
    );

    await tester.tap(find.byKey(const ValueKey('detail-toc-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // The drawer is on screen before the source TOC has arrived and shows
    // the same rotating reader refresh indicator as a slow 正文 load.
    expect(find.byKey(const ValueKey('online-toc-sheet')), findsOneWidget);
    expect(find.byKey(const ValueKey('online-toc-loading')), findsOneWidget);
    final loading = find.descendant(
      of: find.byKey(const ValueKey('online-toc-loading')),
      matching: find.byKey(const ValueKey('reader-refresh-spinner')),
    );
    expect(loading, findsOneWidget);
    expect(find.text('共 2 章'), findsNothing);

    toc.complete(const [
      SourceChapterItem(title: '第一章 开始', locator: '/read/1'),
      SourceChapterItem(title: '第二章 继续', locator: '/read/2'),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('online-toc-loading')), findsNothing);
    expect(find.text('共 2 章'), findsOneWidget);
    expect(find.text('第一章 开始'), findsOneWidget);
    expect(find.text('第二章 继续'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
