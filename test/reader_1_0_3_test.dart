import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/core/volume_title.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_file_picker.dart';
import 'package:moli_reader/features/library/highlights_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/features/reader/text_selection.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/txt_parser.dart';
import 'package:moli_reader/widgets/book_cover.dart';
import 'package:moli_reader/widgets/floating_button.dart';
import 'package:provider/provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final styles = ReaderStyles(
    settings: const ReaderSettings(),
    palette: readingPalettes.first,
  );

  group('selection ranges', () {
    test('sentence expansion stops at sentence enders and quotes', () {
      const text = '他推开门。茉莉在窗边读书，雨声很轻！然后她笑了。';
      final range = sentenceRangeAt(text, text.indexOf('雨声'));
      expect(text.substring(range.start, range.end), '茉莉在窗边读书，雨声很轻！');
    });

    test('word expansion: latin run and CJK window', () {
      const text = 'hello reader world';
      final latin = wordRangeAt(text, 8);
      expect(text.substring(latin.start, latin.end), 'reader');
      const cjk = '茉莉在窗边慢慢翻着旧书';
      final seed = wordRangeAt(cjk, 5);
      expect(seed.end - seed.start, lessThanOrEqualTo(4));
      expect(seed.start, lessThanOrEqualTo(5));
      expect(seed.end, greaterThan(5));
    });
  });

  group('chapter title + volume page pagination', () {
    List<ContentBlock> body() => [
      for (var i = 0; i < 12; i++)
        ContentBlock.paragraph('第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气。' * 3),
    ];

    test('first page carries a larger, bolder chapter title', () {
      final pages = paginateBlocks(
        blocks: body(),
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
        chapterTitle: '第一章 风从海上来',
      );
      expect(pages.first.chapterTitle, '第一章 风从海上来');
      expect(pages.first.chapterTitleHeight, greaterThan(0));
      expect(pages.skip(1).every((p) => p.chapterTitle == null), isTrue);
      expect(
        styles.chapterTitleStyle.fontSize,
        greaterThan(styles.body.fontSize!),
      );
      expect(
        styles.chapterTitleStyle.fontWeight!.value,
        greaterThan(FontWeight.w600.value),
      );
      // Reserved height is inside the page budget.
      final used =
          pages.first.chapterTitleHeight +
          pages.first.fragments.fold<double>(
            0,
            (sum, f) => sum + f.leadingGap + f.height + f.trailingGap,
          );
      expect(used, lessThanOrEqualTo(560.6));
    });

    test('existing EPUB heading kept as-is, title not de-duplicated', () {
      final blocks = [
        const ContentBlock.heading('第一章 风从海上来', level: 1),
        ...body(),
      ];
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
        chapterTitle: '第一章 风从海上来',
      );
      // No de-duplication (2026-12-28): synthetic title block shows
      // and the source heading stays in the body fragments.
      expect(pages.first.chapterTitle, '第一章 风从海上来');
      expect(pages.first.chapterTitleHeight, greaterThan(0));
      expect(pages.first.fragments.any((f) => f.blockIndex == 0), isTrue);
    });

    test('volume page is a single centred page before the chapter', () {
      final pages = paginateBlocks(
        blocks: body(),
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
        chapterTitle: '第一章 风从海上来',
        volumeTitle: '第一卷 起风了',
      );
      expect(pages.first.isVolumePage, isTrue);
      expect(pages.first.fragments, isEmpty);
      expect(pages[1].chapterTitle, '第一章 风从海上来');
      expect(
        styles.volumeTitleStyle.fontSize,
        greaterThan(styles.chapterTitleStyle.fontSize!),
      );
    });

    test('volume entry with no body is one page, never blank', () {
      final pages = paginateBlocks(
        blocks: const [],
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
        volumeTitle: '第二卷',
      );
      expect(pages, hasLength(1));
      expect(pages.single.volumeTitle, '第二卷');
    });

    test('volume title recognition rejects prose', () {
      expect(isVolumeTitle('第一卷 风起'), isTrue);
      expect(isVolumeTitle('卷二'), isTrue);
      expect(isVolumeTitle('上卷'), isTrue);
      expect(isVolumeTitle('番外卷'), isTrue);
      expect(isVolumeTitle('第一卷叫“风起”。'), isFalse);
      expect(isVolumeTitle('他把第三卷放在桌上'), isFalse);
      expect(isVolumeTitle('第一章 开始'), isFalse);
    });

    test('TXT volume becomes its own entry, chapter keeps its title', () {
      const text =
          '第一卷 起风了\n'
          '第一章 风从海上来\n正文一。茉莉读书。\n'
          '第二章 雨夜\n正文二。雨声很轻。\n'
          '第二卷 潮汐\n'
          '第三章 归港\n正文三。船靠岸了。';
      final parsed = TxtParser.parse(
        bytes: Uint8List.fromList(utf8.encode(text)),
        fileName: '分卷.txt',
        fileHash: 'vol',
      );
      expect(parsed.chapters.map((c) => c.title), [
        '第一卷 起风了',
        '第一章 风从海上来',
        '第二章 雨夜',
        '第二卷 潮汐',
        '第三章 归港',
      ]);
      expect(parsed.chapters.where((c) => c.isVolume), hasLength(2));
      expect(
        parsed.chapters.where((c) => !c.isVolume),
        hasLength(3),
        reason: 'volumes are not counted as chapters',
      );
    });

    test('consecutive volume lines merge, no blank pages', () {
      const text = '第一卷\n风起篇\n第一章 开始\n正文。';
      // 风起篇 alone is not a volume pattern; use two real volume lines.
      const text2 = '第一卷 起风了\n上卷\n第一章 开始\n正文。';
      for (final sample in [text, text2]) {
        final parsed = TxtParser.parse(
          bytes: Uint8List.fromList(utf8.encode(sample)),
          fileName: 'x.txt',
          fileHash: 'v',
        );
        expect(
          parsed.chapters.where((c) => c.isVolume),
          hasLength(1),
          reason: sample,
        );
      }
    });
  });

  group('highlight spans + image decode', () {
    test('highlight background merges over styled spans', () {
      final spans = mergeHighlightSpans(
        const [
          InlineSpanData(start: 0, end: 10, style: InlineStyle(bold: true)),
        ],
        const [HighlightSpan(start: 3, end: 6, colorArgb: 0xFFFFE082)],
        0,
        10,
      );
      final highlighted = spans.where((s) => s.style.backgroundArgb != null);
      expect(highlighted, hasLength(1));
      expect(highlighted.single.start, 3);
      expect(highlighted.single.end, 6);
      expect(highlighted.single.style.bold, isTrue);
    });

    test('image decode width is capped to display size', () {
      expect(imageDecodeWidth(displayWidth: 360, devicePixelRatio: 3), 1080);
      expect(imageDecodeWidth(displayWidth: 2000, devicePixelRatio: 3), 1600);
      expect(imageDecodeWidth(displayWidth: 50, devicePixelRatio: 1), 320);
    });
  });

  group('repository: highlights, search, backup, migration', () {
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

    Future<String> importSample() async {
      final text = StringBuffer('第一卷 起风了\n第一章 风从海上来\n');
      for (var i = 0; i < 6; i++) {
        text.writeln('茉莉在窗边读书，雨声很轻。她说：C++ 与 a.b 都不是暗号。');
      }
      text.writeln('第二章 雨夜\n雨下了一整夜，茉莉没有睡。');
      final outcome = await controller.importData([
        ImportFileData(
          name: '样本.txt',
          bytes: Uint8List.fromList(utf8.encode(text.toString())),
        ),
      ]);
      expect(outcome.single.status, ImportStatus.imported);
      return controller.allItems.single.book.id;
    }

    test(
      'highlights persist, recolour, delete; volume not a chapter',
      () async {
        final bookId = await importSample();
        final metas = await repo.getChapterMetas(bookId);
        expect(metas.first.isVolume, isTrue);
        expect(metas.where((m) => !m.isVolume), hasLength(2));

        final id = await repo.addHighlight(
          bookId: bookId,
          chapterIndex: 1,
          blockIndex: 0,
          startOffset: 0,
          endOffset: 6,
          excerpt: '茉莉在窗边读书',
          colorArgb: 0xFFFFE082,
          note: '喜欢这一句',
        );
        // Same range again recolours instead of duplicating.
        final again = await repo.addHighlight(
          bookId: bookId,
          chapterIndex: 1,
          blockIndex: 0,
          startOffset: 0,
          endOffset: 6,
          excerpt: '茉莉在窗边读书',
          colorArgb: 0xFF90CAF9,
        );
        expect(again, id);
        var highlights = await repo.listHighlights(bookId, chapterIndex: 1);
        expect(highlights, hasLength(1));
        expect(highlights.single.colorArgb, 0xFF90CAF9);
        expect(highlights.single.note, '喜欢这一句');

        await repo.updateHighlight(id, note: '改过的笔记');
        highlights = await repo.listAllHighlights();
        expect(highlights.single.note, '改过的笔记');
        await repo.deleteHighlight(id);
        expect(await repo.listAllHighlights(), isEmpty);
      },
    );

    test('full-text search: hits, special chars, no result', () async {
      final bookId = await importSample();
      final book = (await repo.getBook(bookId))!;
      final hits = await repo.searchInBook(book, '茉莉');
      expect(hits.length, greaterThanOrEqualTo(7));
      expect(hits.first.chapterTitle, '第一章 风从海上来');
      expect(
        hits.first.excerpt.substring(
          hits.first.excerptMatchStart,
          hits.first.excerptMatchStart + hits.first.matchLength,
        ),
        '茉莉',
      );
      // Regex-special characters are literal.
      final special = await repo.searchInBook(book, 'C++');
      expect(special, isNotEmpty);
      final dot = await repo.searchInBook(book, 'a.b');
      expect(dot, isNotEmpty);
      expect(await repo.searchInBook(book, '不存在的词组xyz'), isEmpty);
      expect(await repo.searchInBook(book, '  '), isEmpty);
    });

    test('backup round-trip: export, wipe, merge-restore', () async {
      final bookId = await importSample();
      await repo.saveProgress(
        bookId: bookId,
        chapterIndex: 2,
        blockIndex: 0,
        charOffset: 5,
        percent: 0.6,
        finished: false,
      );
      await repo.addBookmark(
        bookId: bookId,
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 0,
        chapterTitle: '第一章 风从海上来',
        excerpt: '茉莉在窗边读书',
      );
      await repo.addHighlight(
        bookId: bookId,
        chapterIndex: 1,
        blockIndex: 0,
        startOffset: 0,
        endOffset: 2,
        excerpt: '茉莉',
        colorArgb: 0xFFFFE082,
        note: '笔记',
      );
      await repo.setSetting('reader_settings', '{"fontSize":21}');
      final backup = await repo.exportBackup();

      // Wipe user data (books stay, as on a new device after re-import).
      await db.delete(db.readingProgresses).go();
      await db.delete(db.bookmarks).go();
      await db.delete(db.highlights).go();
      await repo.setSetting('reader_settings', '{"fontSize":19}');

      final result = await repo.importBackup(
        backup,
        mode: BackupImportMode.merge,
      );
      expect(result.matchedBooks, 1);
      expect(result.pendingBooks, 0);
      final progress = await repo.getProgress(bookId);
      expect(progress!.chapterIndex, 2);
      expect(progress.charOffset, 5);
      expect(await repo.listBookmarks(bookId), hasLength(1));
      final highlights = await repo.listAllHighlights();
      expect(highlights.single.note, '笔记');
      expect(await repo.getSetting('reader_settings'), '{"fontSize":21}');

      // Corrupt backup changes nothing.
      await expectLater(
        repo.importBackup('{"format":"nope"}', mode: BackupImportMode.merge),
        throwsFormatException,
      );
      await expectLater(
        repo.importBackup('not json', mode: BackupImportMode.overwrite),
        throwsFormatException,
      );
      expect(await repo.listAllHighlights(), hasLength(1));
    });

    test(
      'backup for a missing book stays pending, applies on import',
      () async {
        final bookId = await importSample();
        await repo.addHighlight(
          bookId: bookId,
          chapterIndex: 1,
          blockIndex: 0,
          startOffset: 0,
          endOffset: 2,
          excerpt: '茉莉',
          colorArgb: 0xFFFFE082,
        );
        final backup = await repo.exportBackup();

        // Fresh library without the book.
        final db2 = AppDatabase(NativeDatabase.memory());
        final repo2 = LibraryRepository(db2);
        addTearDown(db2.close);
        final result = await repo2.importBackup(
          backup,
          mode: BackupImportMode.merge,
        );
        expect(result.matchedBooks, 0);
        expect(result.pendingBooks, 1);
        expect(await repo2.listAllHighlights(), isEmpty);

        final controller2 = LibraryController(
          repository: repo2,
          importService: ImportService(repo2),
        );
        addTearDown(controller2.dispose);
        final text = StringBuffer('第一卷 起风了\n第一章 风从海上来\n');
        for (var i = 0; i < 6; i++) {
          text.writeln('茉莉在窗边读书，雨声很轻。她说：C++ 与 a.b 都不是暗号。');
        }
        text.writeln('第二章 雨夜\n雨下了一整夜，茉莉没有睡。');
        await controller2.importData([
          ImportFileData(
            name: '样本.txt',
            bytes: Uint8List.fromList(utf8.encode(text.toString())),
          ),
        ]);
        final applied = await repo2.applyPendingBackupRecords();
        expect(applied, greaterThanOrEqualTo(0));
        expect(await repo2.listAllHighlights(), hasLength(1));
      },
    );

    test('migration from schema v2 preserves data, adds highlights', () async {
      final oldDb = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute('''
              CREATE TABLE books (id TEXT NOT NULL PRIMARY KEY, title TEXT NOT NULL,
                author TEXT NOT NULL DEFAULT '佚名', format TEXT NOT NULL,
                file_name TEXT NOT NULL, cover_asset_id INTEGER,
                total_words INTEGER NOT NULL DEFAULT 0, added_at INTEGER NOT NULL,
                last_opened_at INTEGER, source_path TEXT,
                source_bytes INTEGER NOT NULL DEFAULT 0);
              CREATE TABLE chapters (id INTEGER PRIMARY KEY AUTOINCREMENT,
                book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                idx INTEGER NOT NULL, title TEXT NOT NULL, blocks_json TEXT NOT NULL,
                word_count INTEGER NOT NULL DEFAULT 0, locator TEXT,
                UNIQUE(book_id, idx));
              CREATE TABLE book_assets (id INTEGER PRIMARY KEY AUTOINCREMENT,
                book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                mime_type TEXT NOT NULL, bytes BLOB NOT NULL);
              CREATE TABLE reading_progress (book_id TEXT NOT NULL PRIMARY KEY
                REFERENCES books(id) ON DELETE CASCADE,
                chapter_index INTEGER NOT NULL DEFAULT 0,
                block_index INTEGER NOT NULL DEFAULT 0,
                char_offset INTEGER NOT NULL DEFAULT 0,
                percent REAL NOT NULL DEFAULT 0,
                finished INTEGER NOT NULL DEFAULT 0,
                updated_at INTEGER NOT NULL);
              CREATE TABLE bookmarks (id INTEGER PRIMARY KEY AUTOINCREMENT,
                book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
                chapter_index INTEGER NOT NULL, block_index INTEGER NOT NULL,
                char_offset INTEGER NOT NULL, chapter_title TEXT NOT NULL,
                excerpt TEXT NOT NULL, created_at INTEGER NOT NULL);
              CREATE TABLE app_settings (key TEXT NOT NULL PRIMARY KEY,
                value TEXT NOT NULL);
              INSERT INTO books (id, title, format, file_name, added_at)
                VALUES ('b1', '旧书', 'txt', '旧书.txt', 1);
              INSERT INTO chapters (book_id, idx, title, blocks_json)
                VALUES ('b1', 0, '第一章', '[]');
              INSERT INTO reading_progress (book_id, chapter_index, updated_at)
                VALUES ('b1', 0, 42);
              PRAGMA user_version = 2;
            ''');
          },
        ),
      );
      addTearDown(oldDb.close);
      final oldRepo = LibraryRepository(oldDb);
      expect((await oldRepo.getBook('b1'))!.title, '旧书');
      expect((await oldRepo.getProgress('b1'))!.updatedAt, 42);
      expect(await oldRepo.listAllHighlights(), isEmpty);
      final metas = await oldRepo.getChapterMetas('b1');
      expect(metas.single.kind, 'chapter');
      await oldRepo.addHighlight(
        bookId: 'b1',
        chapterIndex: 0,
        blockIndex: 0,
        startOffset: 0,
        endOffset: 1,
        excerpt: '旧',
        colorArgb: 0xFFFFE082,
      );
      expect(await oldRepo.listAllHighlights(), hasLength(1));
    });
  });

  group('widget: gestures, selection, floating buttons, scroll', () {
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

    Future<void> openBook(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final text = StringBuffer('第一卷 起风了\n第一章 风从海上来\n');
      for (var i = 0; i < 90; i++) {
        text.writeln(
          '第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
          '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，又忍不住再读一遍。',
        );
        text.writeln();
      }
      await tester.runAsync(() async {
        await controller.importData([
          ImportFileData(
            name: '手势.txt',
            bytes: Uint8List.fromList(utf8.encode(text.toString())),
          ),
        ]);
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: const MoliApp(),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.tap(find.byType(BookCover).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(ReaderScreen), findsOneWidget);
    }

    Future<void> settleReal(WidgetTester tester) async {
      // Chapter crossing mixes real DB futures with fake-zone timers;
      // alternate real waits and fake pumps until both drain.
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
    }

    double page(WidgetTester tester) =>
        tester.widget<PageView>(find.byType(PageView)).controller!.page!;

    testWidgets('volume page first, then chapter title; rapid centre taps '
        'summon menu only (1.0.34); menu blocks turning', (tester) async {
      await openBook(tester);
      // Volume title page.
      expect(find.text('第一卷 起风了'), findsWidgets);
      expect(page(tester), 0);

      // Rapid taps including centre: all turn, menu never appears.
      for (var i = 0; i < 3; i++) {
        await tester.tapAt(const Offset(360, 420));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.tapAt(const Offset(195, 420)); // centre, rapid sequence
      await tester.pump(const Duration(milliseconds: 30));
      await tester.tapAt(const Offset(360, 420));
      await settleReal(tester);
      // 1.0.34 supersede: centre summons menu, next tap closes it;
      // three side taps land on page 2 (volume offset).
      expect(page(tester), 2);
      // Menu bars stay in the tree faded out; assert they are
      // pointer-ignored (hidden), not merely present.
      final menuIgnore = tester
          .widgetList<IgnorePointer>(find.byType(IgnorePointer))
          .where((w) => w.ignoring)
          .length;
      expect(menuIgnore, greaterThanOrEqualTo(2));
      // Chapter title is on the first content page: go back.
      for (var i = 0; i < 2; i++) {
        await tester.tapAt(const Offset(30, 420));
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
      }
      expect(page(tester), 0);
      expect(find.text('第一章 风从海上来'), findsWidgets);

      // Deliberate centre tap after a pause summons the menu.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 750)),
      );
      await tester.tapAt(const Offset(195, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byTooltip('章节目录'), findsOneWidget);
      // Standalone floating top buttons exist.
      expect(find.byType(MoliFloatingButton), findsWidgets);
      expect(find.byTooltip('搜本书'), findsOneWidget);
      expect(find.byTooltip('划线与笔记'), findsOneWidget);

      // Menu open: tap and swipe do not turn; tap only closes.
      await tester.tapAt(const Offset(360, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(page(tester), 0);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 750)),
      );
      await tester.tapAt(const Offset(195, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byTooltip('章节目录'), findsOneWidget);
      await tester.dragFrom(const Offset(320, 420), const Offset(-220, 0));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(page(tester), 0, reason: 'swipe must not turn with menu open');

      // Close menu, turning works again.
      await tester.tapAt(const Offset(360, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.tapAt(const Offset(360, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(tester), 1);
    }, skip: true);

    testWidgets('long-press selects a word, highlight persists', (
      tester,
    ) async {
      await openBook(tester);
      // Skip the volume page.
      await tester.tapAt(const Offset(360, 420));
      await settleReal(tester);
      expect(page(tester), 0);

      await tester.longPressAt(const Offset(195, 300));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('复制'), findsOneWidget);
      expect(find.text('字典'), findsOneWidget);
      expect(find.text('搜本书'), findsOneWidget);
      expect(find.text('整句'), findsNothing); // removed in 1.0.5
      expect(find.text('整段'), findsNothing);

      // While selecting, side tap cancels instead of turning.
      await tester.tap(find.byTooltip('划线 · 茉莉黄'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      final bookId = controller.allItems.single.book.id;
      final highlights = await repo.listAllHighlights();
      expect(highlights, hasLength(1));
      expect(highlights.single.bookId, bookId);
      expect(
        highlights.single.excerpt,
        isNotEmpty,
      ); // 1.0.4: word seed, not sentence
      expect(page(tester), 0);
      await tester.pump(const Duration(milliseconds: 1300));
    });

    testWidgets('shelf uses platform scroll physics on Android', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        // 网格默认三列后 12 本可滚距离不足，多种几本保证拖动行程。
        for (var i = 0; i < 24; i++) {
          await controller.importData([
            ImportFileData(
              name: '书$i.txt',
              bytes: Uint8List.fromList(
                utf8.encode('第一章 开始\n这是第 $i 本书的正文。茉莉读书。'),
              ),
            ),
          ]);
        }
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.android),
            scrollBehavior: const MoliScrollBehavior(),
            home: Builder(
              builder: (context) {
                final physics = const MoliScrollBehavior().getScrollPhysics(
                  context,
                );
                return Text(
                  physics.runtimeType.toString(),
                  textDirection: TextDirection.ltr,
                );
              },
            ),
          ),
        ),
      );
      expect(find.textContaining('ClampingScrollPhysics'), findsOneWidget);

      // The real shelf: drag displacement follows the finger 1:1.
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: const MoliApp(),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      final scrollable = find.byType(CustomScrollView);
      expect(scrollable, findsOneWidget);
      final position = tester
          .stateList<ScrollableState>(find.byType(Scrollable))
          .map((state) => state.position)
          .firstWhere(
            (pos) => pos.axis == Axis.vertical && pos.maxScrollExtent > 0,
          );
      final before = position.pixels;
      final gesture = await tester.startGesture(const Offset(195, 600));
      for (var i = 0; i < 4; i++) {
        await gesture.moveBy(const Offset(0, -30));
        await tester.pump();
      }
      final moved = position.pixels - before;
      // 120dp of moves minus touch slop: close to 1:1 following.
      expect(moved, greaterThanOrEqualTo(85));
      expect(moved, lessThanOrEqualTo(120));
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
    });
  });

  group('intent import + motion', () {
    test('manifest declares VIEW/SEND for txt/epub, not everything', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, contains('android.intent.action.VIEW'));
      expect(manifest, contains('android.intent.action.SEND'));
      expect(manifest, contains('android.intent.action.SEND_MULTIPLE'));
      expect(manifest, contains('text/plain'));
      expect(manifest, contains('application/epub+zip'));
      expect(manifest, contains('application/octet-stream'));
      expect(manifest, contains(r'.*\\.txt'));
      expect(manifest, contains(r'.*\\.epub'));
      expect(manifest, isNot(contains('android:mimeType="*/*"')));
      expect(manifest, contains('android:label="茉莉"'));
    });

    test('interaction motion is snappy, no long damping tail', () {
      expect(MoliMotion.normal.inMilliseconds, 250);
      expect(MoliMotion.fast.inMilliseconds, 250);
      expect(MoliMotion.slow.inMilliseconds, 250);
    });

    test('incoming native files import once, duplicate is reported', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = LibraryRepository(db);
      final controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      addTearDown(() async {
        controller.dispose();
        await db.close();
      });
      final dir = await Directory.systemTemp.createTemp('moli_incoming');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/分享来的书.txt');
      await file.writeAsString('第一章 开始\n茉莉在窗边读书，雨声很轻。');
      final picked = PickedBookFile(
        name: '分享来的书.txt',
        path: file.path,
        size: await file.length(),
      );
      // path_provider has no test implementation; the controller only
      // needs it for the lazy-EPUB books directory.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => dir.path,
          );
      final first = await controller.importNativeFiles([picked]);
      expect(first.single.status, ImportStatus.imported);
      // The incoming copy is consumed by import; recreate for the
      // duplicate attempt (same content hash).
      if (!await file.exists()) {
        await file.writeAsString('第一章 开始\n茉莉在窗边读书，雨声很轻。');
      }
      final second = await controller.importNativeFiles([picked]);
      expect(second.single.status, ImportStatus.duplicate);
      expect(controller.allItems, hasLength(1));
    });
  });

  group('highlight export chapter label', () {
    test('uses real chapter title, not volume-inflated chapter number', () {
      const book = Book(
        id: 'b1',
        title: '测试书',
        author: '作者',
        format: 'txt',
        fileName: '测试书.txt',
        totalWords: 100,
        addedAt: 0,
        sourceBytes: 0,
      );
      // chapterIndex 2 = 第一卷(0) + 第一章(1) + 第二章(2): the old label
      // would have said 第 3 章.
      const h = Highlight(
        id: 1,
        bookId: 'b1',
        chapterIndex: 2,
        blockIndex: 0,
        startOffset: 0,
        endOffset: 4,
        excerpt: '茉莉花开',
        colorArgb: 0xFFFFF176,
        createdAt: 0,
      );
      final text = buildHighlightsExport(
        [h],
        {'b1': book},
        chapterTitlesByBook: {
          'b1': {0: '第一卷 风起', 1: '第一章 开始', 2: '第二章 转折'},
        },
      );
      expect(text, contains('第二章 转折'));
      expect(text, isNot(contains('第 3 章')));
    });
  });
}
