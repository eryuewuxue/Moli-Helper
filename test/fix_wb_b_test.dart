// B group fixes from the WorkBuddy full-source audit: 反选 becoming
// 全选 (cascade clear-before-difference), in-book search spinner
// sticking on failure / debounce discarding a submitted search,
// 阅读统计 stale when switching to its root page (1.0.16: the
// stats root, formerly the settings card), raw
// exception text reaching the UI, dispose/mounted guards, and
// dialog/sheet controller dispose timing (exit animation).
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/bookmarks_list.dart';
import 'package:moli_reader/features/library/highlights_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/stats_screen.dart';
import 'package:moli_reader/features/reader/book_search_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_selection_bar.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

Future<void> _seedBook(AppDatabase db) => db
    .into(db.books)
    .insert(
      BooksCompanion.insert(
        id: 'b1',
        title: '茉莉与旧书页',
        author: const Value('某作者'),
        format: 'txt',
        fileName: 'b1.txt',
        totalWords: const Value(1000),
        addedAt: 1000,
      ),
    );

class _ThrowingSearchRepo extends LibraryRepository {
  _ThrowingSearchRepo(super.db);

  @override
  Future<List<BookSearchHit>> searchInBook(
    Book book,
    String query, {
    int limit = 200,
    bool Function()? shouldCancel,
  }) async {
    throw StateError('SqliteException: /data/user/0/com.moli/secret.db');
  }
}

class _CountingSearchRepo extends LibraryRepository {
  _CountingSearchRepo(super.db);

  int calls = 0;

  @override
  Future<List<BookSearchHit>> searchInBook(
    Book book,
    String query, {
    int limit = 200,
    bool Function()? shouldCancel,
  }) async {
    calls++;
    return const [];
  }
}

const _book = Book(
  id: 'b1',
  title: '茉莉与旧书页',
  author: '某作者',
  format: 'txt',
  fileName: 'b1.txt',
  totalWords: 1000,
  addedAt: 1000,
  sourceBytes: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('invertSelectionIds 真反选', () {
    expect(invertSelectionIds({1, 2, 3}, {1}), {2, 3});
    expect(invertSelectionIds({1, 2, 3}, {1, 2, 3}), isEmpty);
    expect(invertSelectionIds({1, 2, 3}, {}), {1, 2, 3});
  });

  testWidgets('书签反选不变成全选', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await _seedBook(db);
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
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: BookmarksList(repository: repo, onTap: (_) {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('书签摘录0'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 枚'), findsOneWidget);
    await tester.tap(find.text('反选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 枚'), findsOneWidget);
    await tester.tap(find.text('反选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 枚'), findsOneWidget);
  });

  testWidgets('划线反选不变成全选，退出页面不泄漏 PageController', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await _seedBook(db);
    for (var i = 0; i < 3; i++) {
      await repo.addHighlight(
        bookId: 'b1',
        chapterIndex: 0,
        blockIndex: i,
        startOffset: 0,
        endOffset: 4,
        excerpt: '划线摘录$i',
        colorArgb: 0xFFFFE082,
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: HighlightsScreen(repository: repo),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('划线摘录0'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 条'), findsOneWidget);
    await tester.tap(find.text('反选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 条'), findsOneWidget);
    // Unmount: PageController must be disposed with the State.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('书内搜索失败复位 spinner 且不露原始异常', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: BookSearchScreen(
          book: _book,
          repository: _ThrowingSearchRepo(db),
          initialQuery: '茉莉',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MoliSpinner), findsNothing);
    expect(find.text('搜索失败，请重试。'), findsOneWidget);
    expect(find.textContaining('Sqlite'), findsNothing);
    expect(find.textContaining('/data/user/'), findsNothing);
  });

  testWidgets('书内搜索提交取消防抖，不重复扫描', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = _CountingSearchRepo(db);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: BookSearchScreen(book: _book, repository: repo),
      ),
    );
    await tester.enterText(find.byType(TextField), '茉莉');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    // Well past the 280ms debounce: the pending tick must not
    // re-run (and discard) the submitted search.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(repo.calls, 1);
    expect(find.text('没有找到「茉莉」'), findsOneWidget);
  });

  testWidgets('切到统计根页刷新阅读统计', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await repo.setSetting('stats_total_seconds', '3600');
    Widget page(bool active) => MaterialApp(
      theme: MoliTheme.light(),
      home: StatsScreen(repository: repo, active: active),
    );
    await tester.pumpWidget(page(false));
    // batch215: inactive 延迟 700ms 预载（避开书架首帧），
    // pumpAndSettle 不推进 Timer，须先 pump 过预载延迟。
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    expect(find.text('累计浏览 1小时'), findsOneWidget);
    // A reading session happens while the stats page stays mounted.
    await repo.setSetting('stats_total_seconds', '7200');
    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    expect(find.text('累计浏览 2小时'), findsOneWidget);
  });

  testWidgets('ControllerOwner 在抽屉退出动画结束后才 dispose', (tester) async {
    final controller = TextEditingController(text: '笔记');
    late BuildContext hostContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (context) {
            hostContext = context;
            return const Scaffold(body: SizedBox());
          },
        ),
      ),
    );
    final closed = showMoliSheet<void>(
      context: hostContext,
      builder: (_) => ControllerOwner(
        controllers: [controller],
        child: TextField(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    Navigator.of(hostContext).pop();
    // Route future completes at pop, but the exit animation is
    // still running: the controller must still be usable.
    await closed;
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.text, '笔记');
    await tester.pumpAndSettle();
    expect(() => controller.addListener(() {}), throwsFlutterError);
  });

  test('LibraryController dispose 后 notify 不抛，rebind picker 异常走用户文案', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    // No native picker handler in tests: MissingPluginException
    // must collapse to user-facing wording, not bubble raw.
    final message = await controller.rebindBookSource('b1');
    expect(message, '无法打开文件选择器，请重试。');
    controller.dispose();
    // Async completions landing after dispose funnel through the
    // guarded notifyListeners instead of throwing.
    expect(() => controller.setFilter(ShelfFilter.unfinished), returnsNormally);
  });
}
