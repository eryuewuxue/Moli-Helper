import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/features/reader/text_selection.dart';
import 'package:moli_reader/import/parsed_book.dart';

ReaderStyles stylesFor(ReaderSettings settings) =>
    ReaderStyles(settings: settings, palette: settings.palette);

class _FlakyProgressRepo extends LibraryRepository {
  _FlakyProgressRepo(super.db);
  int saveAttempts = 0;

  @override
  Future<void> saveProgress({
    required String bookId,
    required int chapterIndex,
    required int blockIndex,
    required int charOffset,
    required double percent,
    required bool finished,
  }) async {
    saveAttempts++;
    if (saveAttempts == 1) throw StateError('disk busy');
    return super.saveProgress(
      bookId: bookId,
      chapterIndex: chapterIndex,
      blockIndex: blockIndex,
      charOffset: charOffset,
      percent: percent,
      finished: finished,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pagination signature inputs (#5, #15)', () {
    test('palette/title-align are paint-only; title size is layout', () {
      const base = ReaderSettings();
      expect(
        base.samePaginationLayoutAs(base.copyWith(paletteId: 'ink')),
        isTrue,
      );
      expect(
        base.samePaginationLayoutAs(base.copyWith(titleAlign: 'center')),
        isTrue,
      );
      expect(
        base.samePaginationLayoutAs(base.copyWith(titleFontSize: 40)),
        isFalse,
      );
      expect(base.copyWith(titleFontSize: 40).effectiveTitleFontSize, 40);
    });

    test('larger title size reserves a taller title block', () {
      final blocks = [const ContentBlock.paragraph('正文开始，茉莉读书。')];
      double titleHeight(double size) => paginateBlocks(
        blocks: blocks,
        styles: stylesFor(ReaderSettings(titleFontSize: size)),
        maxWidth: 320,
        maxHeight: 600,
        chapterTitle: '第一章 风从海上来',
      ).first.chapterTitleHeight;
      expect(titleHeight(44), greaterThan(titleHeight(20)));
    });
  });

  group('over-tall content stays reachable (#6)', () {
    test('single table row taller than page is sliced across pages', () {
      final block = ContentBlock.table([
        TableRowData([
          TableCellData(text: '茉莉在窗边读书，雨声很轻，纸页有香气。' * 600),
        ]), // 1.0.35 整表压缩至约6dp，须超页才降级切片
      ]);
      final pages = paginateBlocks(
        blocks: [block],
        styles: stylesFor(const ReaderSettings()),
        maxWidth: 300,
        maxHeight: 300,
      );
      final slices = [
        for (final page in pages)
          for (final f in page.fragments)
            if (f.blockIndex == 0) f,
      ];
      expect(slices.length, greaterThan(1));
      var covered = 0.0;
      for (final f in slices) {
        expect(f.height, lessThanOrEqualTo(300.5));
        expect(f.sliceOffset, closeTo(covered, 0.6));
        covered += f.height;
      }
      expect(covered, closeTo(slices.first.sliceContentHeight, 0.6));
    });

    test('very long caption is sliced, not clipped', () {
      final block = ContentBlock.image(
        1,
        text: '插图',
        aspectRatio: 1.5,
        imageCaption: '这是一段很长的图注，讲述茉莉与旧书的故事。' * 80,
      );
      final pages = paginateBlocks(
        blocks: [block],
        styles: stylesFor(const ReaderSettings()),
        maxWidth: 300,
        maxHeight: 300,
      );
      final slices = [for (final p in pages) ...p.fragments];
      expect(slices.length, greaterThan(1));
      expect(slices.every((f) => f.height <= 300.5), isTrue);
      final covered = slices.fold<double>(0, (a, f) => a + f.height);
      expect(covered, closeTo(slices.first.sliceContentHeight, 0.6));
    });

    test('huge chapter title reserve clamps to one page', () {
      final pages = paginateBlocks(
        blocks: [ContentBlock.paragraph('正文。' * 30)],
        styles: stylesFor(const ReaderSettings(titleFontSize: 48)),
        maxWidth: 280,
        maxHeight: 240,
        chapterTitle: '这是一个非常非常长的章节标题' * 12,
      );
      expect(pages.first.chapterTitleHeight, lessThanOrEqualTo(240));
      expect(pages.expand((p) => p.fragments), isNotEmpty);
    });
  });

  group('table layout cache + cross-table highlight (#14, #20)', () {
    final block = ContentBlock.table([
      const TableRowData([
        TableCellData(text: '甲乙', header: true),
        TableCellData(text: '丙丁', header: true),
      ], header: true),
      const TableRowData([
        TableCellData(text: '戊己'),
        TableCellData(text: '庚辛'),
      ]),
    ]);

    test('tableLayout is cached across ReaderStyles instances', () {
      final a = stylesFor(const ReaderSettings()).tableLayout(block, 300);
      final b = stylesFor(const ReaderSettings()).tableLayout(block, 300);
      expect(identical(a, b), isTrue);
      final c = stylesFor(const ReaderSettings()).tableLayout(block, 200);
      expect(identical(a, c), isFalse);
    });

    test('cell text offsets map block offsets into cells', () {
      expect(tableCellTextOffsets(block), [
        [0, 3],
        [6, 9],
      ]);
      expect(block.text, '甲乙\t丙丁\n戊己\t庚辛');
    });

    test('highlight inside a cell paints as underline span', () {
      final built = stylesFor(const ReaderSettings()).buildCellSpan(
        block,
        block.tableRows[1].cells[0],
        1,
        highlights: const [
          HighlightSpan(
            start: 0,
            end: 2,
            colorArgb: 0xFFE0A800,
            kind: HighlightKind.underline,
          ),
        ],
      );
      final span = built.span as TextSpan;
      final decorated = (span.children ?? const []).whereType<TextSpan>().where(
        (s) => s.style?.decoration == TextDecoration.underline,
      );
      expect(decorated, isNotEmpty);
    });
  });

  group('grapheme snapping (#21)', () {
    test('surrogate pair, combining, ZWJ, flag, skin tone, keycap, CRLF', () {
      const family = 'a👨‍👩‍👧b';
      expect(snapToGraphemeBoundary(family, 3, forward: false), 1);
      expect(
        snapToGraphemeBoundary(family, 3, forward: true),
        family.length - 1,
      );
      const flag = 'x🇨🇳y';
      expect(isGraphemeBoundary(flag, 3), isFalse);
      expect(snapToGraphemeBoundary(flag, 3, forward: true), 5);
      const combining = 'é!';
      expect(snapToGraphemeBoundary(combining, 1, forward: true), 2);
      const tone = '👍🏽.';
      expect(snapToGraphemeBoundary(tone, 2, forward: true), 4);
      const keycap = '1️⃣2';
      expect(snapToGraphemeBoundary(keycap, 1, forward: true), 3);
      const crlf = 'a\r\nb';
      expect(isGraphemeBoundary(crlf, 2), isFalse);
      expect(nextGraphemeOffset(crlf, 1), 3);
      expect(previousGraphemeOffset(crlf, 3), 1);
    });
  });

  group('highlight anchor validation (#20)', () {
    final texts = ['茉莉在窗边读书。', '雨声很轻，纸页有香气。', '她合上书。'];

    test('exact anchor stays valid', () {
      final a = validateHighlightAnchor(
        blockTexts: texts,
        startBlock: 1,
        startOffset: 0,
        endBlock: 1,
        endOffset: 4,
        excerpt: '雨声很轻',
      );
      expect(a.valid, isTrue);
      expect(a.relocated, isFalse);
    });

    test('stale anchor relocates to the excerpt', () {
      final a = validateHighlightAnchor(
        blockTexts: texts,
        startBlock: 0,
        startOffset: 0,
        endBlock: 0,
        endOffset: 4,
        excerpt: '纸页有香气',
      );
      expect(a.valid, isTrue);
      expect(a.relocated, isTrue);
      expect(a.startBlock, 1);
      expect(
        texts[a.startBlock].substring(a.startOffset, a.endOffset),
        '纸页有香气',
      );
    });

    test('missing excerpt marks invalid instead of painting stale', () {
      final a = validateHighlightAnchor(
        blockTexts: texts,
        startBlock: 0,
        startOffset: 0,
        endBlock: 0,
        endOffset: 2,
        excerpt: '不存在的文字',
      );
      expect(a.valid, isFalse);
    });
  });

  group('chapter cache byte budget (memory, #17)', () {
    test('three 20MiB chapters evict to budget, current kept', () {
      const mib = 1024 * 1024;
      final cache = <int, int>{0: 20 * mib, 1: 20 * mib, 2: 20 * mib};
      final before = cache.values.fold<int>(0, (a, b) => a + b);
      final evicted = evictToByteBudget<int>(
        cache,
        keepKey: 1,
        bytesOf: (bytes) => bytes,
        budgetBytes: 32 * mib,
      );
      final after = cache.values.fold<int>(0, (a, b) => a + b);
      // ignore: avoid_print
      print(
        'chapter cache retained bytes: before=$before after=$after '
        'evicted=$evicted',
      );
      expect(before, 60 * mib);
      expect(after, lessThanOrEqualTo(32 * mib));
      expect(cache.containsKey(1), isTrue);
    });

    test('estimate counts asset bytes plus text', () {
      final bytes = estimateChapterBytes(
        [const ContentBlock.paragraph('茉莉读书')],
        {1: Uint8List(1000)},
      );
      expect(bytes, greaterThan(1000));
      expect(bytes, lessThan(2000));
    });
  });

  group('hot-path timing instrumentation (120Hz audit)', () {
    // NOTE: host/test timings, not device fps. They bound the
    // synchronous Dart work on hot paths against the 8.3ms frame
    // budget; build/raster on a 120Hz phone remains to be verified
    // on device (profile mode) and is not claimed here.
    test('paginate / table cache / grapheme timings', () {
      final blocks = [
        for (var i = 0; i < 90; i++)
          ContentBlock.paragraph(
            '第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
            '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完。',
          ),
      ];
      final sw = Stopwatch()..start();
      final pages = paginateBlocks(
        blocks: blocks,
        styles: stylesFor(const ReaderSettings()),
        maxWidth: 342,
        maxHeight: 700,
        chapterTitle: '第一章',
      );
      sw.stop();
      // ignore: avoid_print
      print(
        'paginate 90-para chapter: ${sw.elapsedMicroseconds / 1000}ms, '
        '${pages.length} pages (one-off, cached afterwards)',
      );

      final table = ContentBlock.table([
        for (var r = 0; r < 30; r++)
          TableRowData([
            for (var c = 0; c < 4; c++) TableCellData(text: '单元格$r-$c 茉莉读书雨声'),
          ]),
      ]);
      final styles = stylesFor(const ReaderSettings());
      sw
        ..reset()
        ..start();
      styles.tableLayout(table, 342);
      sw.stop();
      final firstMs = sw.elapsedMicroseconds / 1000;
      sw
        ..reset()
        ..start();
      for (var i = 0; i < 100; i++) {
        styles.tableLayout(table, 342);
      }
      sw.stop();
      // ignore: avoid_print
      print(
        'tableLayout 30x4 first=${firstMs}ms '
        'cached avg=${sw.elapsedMicroseconds / 100 / 1000}ms',
      );
      // Relative bound: absolute host timings flake under parallel
      // test load; cache must be at least 10x faster than first.
      expect(sw.elapsedMicroseconds / 100, lessThan(firstMs * 100));
    });
  });

  group('reader widget (#13, #19, #22, #23, #24)', () {
    late AppDatabase db;
    late _FlakyProgressRepo repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = _FlakyProgressRepo(db);
    });
    tearDown(() async => db.close());

    Future<void> openReader(
      WidgetTester tester, {
      Size size = const Size(390, 844),
      double textScale = 1.0,
    }) async {
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(
        () => tester.platformDispatcher.clearTextScaleFactorTestValue(),
      );
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(
        () => repo.insertParsedBook(
          ParsedBook(
            id: 'fix-1-0-5',
            title: '茉莉测试书',
            author: '作者',
            format: 'txt',
            fileName: 'test.txt',
            chapters: [
              ParsedChapter(
                title: '第一章 风从海上来',
                blocks: [
                  for (var i = 0; i < 90; i++)
                    ContentBlock.paragraph(
                      '第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                      '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。',
                    ),
                ],
              ),
            ],
          ),
        ),
      );
      final book = await tester.runAsync(() => repo.getBook('fix-1-0-5'));
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(book: book!, repository: repo),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ReaderScreen), findsOneWidget);
    }

    testWidgets('footer >=10px opaque; TalkBack label + actions; '
        'progress save retries after failure', (tester) async {
      final semantics = tester.ensureSemantics();
      await openReader(tester);
      // 1.0.10 footer template default: left {页码}/{总页数},
      // center {书名}, right {阅读进度} (was fixed 'MOLI READER').
      // Adjacent pages are prebuilt, so the footer book title
      // appears once per cached page; any copy proves the style.
      final footer = tester.widget<Text>(find.text('茉莉测试书').first);
      expect(footer.style!.fontSize, greaterThanOrEqualTo(10));
      expect(footer.style!.color!.a, 1.0);
      expect(find.bySemanticsLabel(RegExp(r'第 1/\d+ 页')), findsOneWidget);
      final node = tester.getSemantics(
        find.bySemanticsLabel(RegExp(r'第 1/\d+ 页')),
      );
      expect(node.getSemanticsData().customSemanticsActionIds, hasLength(3));
      // First progress save throws; retry must land it.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();
      expect(repo.saveAttempts, greaterThanOrEqualTo(2));
      final progress = await tester.runAsync(
        () => repo.getProgress('fix-1-0-5'),
      );
      expect(progress, isNotNull);
      semantics.dispose();
    });

    testWidgets('contents sheet tabs + close fit 360dp at large font scale', (
      tester,
    ) async {
      await openReader(tester, size: const Size(360, 740), textScale: 2.0);
      // Summon menu, open contents sheet.
      await tester.tapAt(const Offset(180, 370));
      // Menu slide-in (taller bottom column since the quick
      // actions plate moved above it, 1.0.15): let it settle so
      // 目录 is on screen before tapping.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('目录').last);
      // Sheet entrance is the framework 250ms animation; a single
      // pump(500ms) can land before the route's first frame, leaving
      // the card still translated below the screen. Pump in steps
      // until it settles on screen.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('划线'), findsOneWidget);
      expect(find.text('笔记'), findsOneWidget);
      expect(tester.takeException(), isNull);
      // 1.0.33 supersede: 目录右上 ✕ 已删；正序/倒序切换按钮
      // 在窄屏大字下不溢出、触摸目标 ≥48dp，返回关闭。
      expect(find.byTooltip('关闭'), findsNothing);
      final toggleRect = tester.getRect(
        find.byKey(const ValueKey('toc-order-toggle')),
      );
      expect(toggleRect.left, greaterThanOrEqualTo(0));
      expect(toggleRect.right, lessThanOrEqualTo(360));
      expect(toggleRect.top, greaterThanOrEqualTo(0));
      expect(toggleRect.bottom, lessThanOrEqualTo(740));
      expect(toggleRect.height, greaterThanOrEqualTo(48));
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      // Let the flaky-repo progress-save retry timer (1.2s) fire so
      // no timer is left pending at teardown.
      await tester.pump(const Duration(milliseconds: 1300));
      await tester.pump();
    });

    testWidgets('frame timing instrumentation during taps/drag (host only)', (
      tester,
    ) async {
      await openReader(tester);
      final timings = <ui.FrameTiming>[];
      void collect(List<ui.FrameTiming> t) => timings.addAll(t);
      tester.binding.addTimingsCallback(collect);
      addTearDown(() => tester.binding.removeTimingsCallback(collect));
      for (var i = 0; i < 3; i++) {
        await tester.tapAt(const Offset(360, 420));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.dragFrom(const Offset(320, 420), const Offset(-220, 0));
      await tester.pump(const Duration(milliseconds: 300));
      if (timings.isEmpty) {
        // ignore: avoid_print
        print('frame timings: none delivered in test binding (host)');
      } else {
        double avg(Duration Function(ui.FrameTiming) f) =>
            timings.fold<int>(0, (a, t) => a + f(t).inMicroseconds) /
            timings.length /
            1000;
        // ignore: avoid_print
        print(
          'frame timings host: n=${timings.length} '
          'build avg=${avg((t) => t.buildDuration)}ms '
          'raster avg=${avg((t) => t.rasterDuration)}ms '
          '(not device fps)',
        );
      }
      expect(find.byType(ReaderScreen), findsOneWidget);
    });

    testWidgets('long-press selection + handle drag from edge still works', (
      tester,
    ) async {
      await openReader(tester);
      await tester.longPressAt(const Offset(150, 320));
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const ValueKey('selection-overlay')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('selection-handle-end')),
        findsOneWidget,
      );
      expect(find.text('复制'), findsOneWidget);
      expect(find.text('整句'), findsNothing);
      expect(find.text('整段'), findsNothing);
      // Grab near the edge of the 48dp handle: endpoint must not jump.
      final endCentre = tester.getCenter(
        find.byKey(const ValueKey('selection-handle-end')),
      );
      final gesture = await tester.startGesture(
        endCentre + const Offset(20, 18),
      );
      await gesture.moveBy(const Offset(30, 70));
      await tester.pump();
      expect(find.text('复制'), findsNothing);
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.text('复制'), findsOneWidget);
      expect(find.byKey(const ValueKey('selection-overlay')), findsOneWidget);
    });

    testWidgets('one back leaves the book even with menu open '
        '(1.0.11 iron rule, supersedes layer-closing back)', (tester) async {
      await openReader(tester);
      // Open the menu with a deliberate centre tap.
      await tester.tapAt(const Offset(195, 420));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('目录'), findsWidgets);
      // The reader is the root route in this harness, so assert the
      // mechanism: no PopScope interception exists at all (deleted
      // 1.0.14), even with the menu open — one framework back
      // leaves the book directly instead of just closing the menu
      // layer first (full route-level coverage in
      // fix_1_0_11_reader_perf_test).
      expect(find.byWidgetPredicate((w) => w is PopScope), findsNothing);
    });
  });
}
