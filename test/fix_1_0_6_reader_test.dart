import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

/// 1.0.6 reader regression suite: selection flicker, TOC scrub,
/// atomic chapter crossing / landing rules, rapid-tap + swipe menu
/// behaviour, font degradation, back layering. (The six page-turn
/// modes were removed in 1.0.8 — slide only; see fix_1_0_8 tests.)
/// Cross-chapter tests sample EVERY frame and assert on the sampled
/// footers/markers — no settle-only assertions for the flash bugs.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });
  tearDown(() async => db.close());

  /// A chapter whose paragraphs carry unique markers （标记C-P) so a
  /// frame sample can tell exactly which chapter/page is painted.
  ParsedChapter chapter(int c, String title, int paragraphs) {
    return ParsedChapter(
      title: title,
      blocks: [
        for (var i = 0; i < paragraphs; i++)
          ContentBlock.paragraph(
            '标记$c-$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
            '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
            '又忍不住再读一遍，心里想着明天要去的地方和要见的人。',
          ),
      ],
    );
  }

  Future<void> insertBook(
    WidgetTester tester,
    String id,
    List<ParsedChapter> chapters, {
    ReaderSettings settings = const ReaderSettings(),
  }) async {
    // Drift batch insert of many chapters must leave the fake-async
    // zone or it never completes (1107-chapter TOC case).
    await tester.runAsync(() async {
      await repo.setSetting('reader_settings', settings.encode());
      await repo.insertParsedBook(
        ParsedBook(
          id: id,
          title: '茉莉测试书',
          author: '作者',
          format: 'txt',
          fileName: 'test.txt',
          chapters: chapters,
        ),
      );
    });
  }

  Future<void> openReader(
    WidgetTester tester,
    String id, {
    int? initialChapter,
    int? initialBlock,
    bool overHome = false,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final book = await repo.getBook(id);
    final reader = ReaderScreen(
      key: UniqueKey(),
      book: book!,
      repository: repo,
      initialChapter: initialChapter,
      initialBlock: initialBlock,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: overHome
            ? Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: FilledButton(
                      onPressed: () => Navigator.of(
                        context,
                      ).push(MaterialPageRoute<void>(builder: (_) => reader)),
                      child: const Text('打开书'),
                    ),
                  ),
                ),
              )
            : reader,
      ),
    );
    if (overHome) {
      await tester.tap(find.text('打开书'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  final footerRe = RegExp(r'^(\d+)/(\d+)$'); // footer {页码}/{总页数} (1.0.15)
  List<(int, int)> footers(WidgetTester tester) {
    final result = <(int, int)>[];
    for (final element in find.byType(Text).evaluate()) {
      final text = (element.widget as Text).data ?? '';
      final match = footerRe.firstMatch(text);
      if (match != null) {
        result.add((int.parse(match.group(1)!), int.parse(match.group(2)!)));
      }
    }
    return result;
  }

  (int, int) settledFooter(WidgetTester tester) {
    final all = footers(tester);
    expect(all, isNotEmpty, reason: 'a footer must be painted');
    return all.last;
  }

  bool menuOpen(WidgetTester tester) {
    for (final element in find.byType(AnimatedOpacity).evaluate()) {
      final widget = element.widget as AnimatedOpacity;
      if (widget.opacity > 0.9 &&
          find
              // 1.0.10: bottom-menu entry renamed 排版 -> 界面.
              .descendant(of: find.byWidget(widget), matching: find.text('界面'))
              .evaluate()
              .isNotEmpty) {
        return true;
      }
    }
    return false;
  }

  Future<void> tapNext(WidgetTester tester) =>
      tester.tapAt(const Offset(360, 420));
  Future<void> tapPrev(WidgetTester tester) =>
      tester.tapAt(const Offset(30, 420));
  Future<void> tapCentre(WidgetTester tester) =>
      tester.tapAt(const Offset(195, 420));

  /// Advances fake time frame by frame (50ms steps) so springs,
  /// tickers and post-frame loops progress as on a real device;
  /// a single huge pump leaves entrance animations mid-flight.
  Future<void> settle(WidgetTester tester, [int ms = 500]) async {
    var remaining = ms;
    while (remaining > 0) {
      final step = remaining > 50 ? 50 : remaining;
      await tester.pump(Duration(milliseconds: step));
      remaining -= step;
    }
    await tester.pump(const Duration(milliseconds: 60));
  }

  group('settings: page-turn mode + font degradation (⑧⑫)', () {
    test('mode defaults to slide, round-trips, old/unknown degrade', () {
      expect(const ReaderSettings().pageTurnMode, PageTurnMode.slide);
      for (final mode in PageTurnMode.values) {
        final encoded = ReaderSettings(pageTurnMode: mode).encode();
        expect(ReaderSettings.decode(encoded).pageTurnMode, mode);
      }
      // Old backup/settings JSON without the field.
      expect(
        ReaderSettings.decode('{"_v":2,"fontId":"serif"}').pageTurnMode,
        PageTurnMode.slide,
      );
      // Unknown id from a newer version.
      expect(
        ReaderSettings.decode('{"pageTurnMode":"hologram"}').pageTurnMode,
        PageTurnMode.slide,
      );
      // 1.0.17: four shipped styles; never-shipped ids degrade.
      expect(PageTurnMode.values.map((m) => m.label), [
        '滑动',
        '覆盖',
        '滚动',
        '无动画',
        '仿真',
      ]);
      for (final removed in ['fade', 'scroll', 'curl']) {
        expect(
          ReaderSettings.decode('{"pageTurnMode":"$removed"}').pageTurnMode,
          PageTurnMode.slide,
          reason: removed,
        );
      }
    });

    test('font options are 宋体+系统 only; legacy 黑体 degrades safely', () {
      expect(readerFontOptions.map((f) => f.name), ['宋体', '系统']);
      expect(readerFontOptions.first.fontFamily, 'Noto Serif SC');
      expect(readerFontOptions.last.fontFamily, isNull);
      expect(readerFontById('sans').id, 'system');
      expect(readerFontById('黑体').id, 'system');
      expect(readerFontById('whatever').id, 'serif');
      expect(ReaderSettings.decode('{"fontId":"sans"}').fontId, 'system');
      expect(
        const ReaderSettings(fontId: 'sans')
            .samePaginationLayoutAs(const ReaderSettings(fontId: 'system')),
        isTrue,
        reason: 'sans->system migration must not re-paginate',
      );
    });
  });

  group('selection colour block (①)', () {
    testWidgets('drag updates every frame: boxes non-empty, monotonic', (
      tester,
    ) async {
      await insertBook(tester, 'sel', [chapter(1, '第一章 甲', 60)]);
      await openReader(tester, 'sel');
      await tester.longPressAt(const Offset(150, 320));
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const ValueKey('selection-overlay')), findsOneWidget);

      List<Rect> boxes() {
        final paint = tester.widget<CustomPaint>(
          find.byKey(const ValueKey('selection-overlay')),
        );
        return (paint.painter as dynamic).boxes as List<Rect>;
      }

      final initial = boxes();
      expect(initial, isNotEmpty);
      var lastBottom = initial.map((b) => b.bottom).reduce(math.max);
      final handle = tester.getCenter(
        find.byKey(const ValueKey('selection-handle-end')),
      );
      final gesture = await tester.startGesture(handle);
      // Sample every frame while dragging down line by line: the
      // block must exist in every frame and only grow.
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(0, 22));
        await tester.pump(const Duration(milliseconds: 16));
        final frame = boxes();
        expect(frame, isNotEmpty, reason: 'frame $i boxes vanished');
        final bottom = frame.map((b) => b.bottom).reduce(math.max);
        expect(
          bottom,
          greaterThanOrEqualTo(lastBottom - 0.5),
          reason: 'frame $i selection shrank/jumped',
        );
        lastBottom = bottom;
      }
      expect(lastBottom, greaterThan(initial.first.bottom + 40));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.text('复制'), findsOneWidget);
    });
  });

  group('TOC scrub (②)', () {
    testWidgets('1107 chapters: capped smooth scrub, fixed heading, '
        'no horizontal sheet slide', (tester) async {
      await insertBook(tester, 'toc', [
        for (var i = 1; i <= 1107; i++)
          ParsedChapter(
            title: '第$i章 标题$i',
            blocks: [ContentBlock.paragraph('第$i章正文，茉莉读书。')],
          ),
      ]);
      await openReader(tester, 'toc');
      await tapCentre(tester);
      await settle(tester, 350);
      await tester.tap(find.text('目录').last);
      await settle(tester, 1100);
      expect(find.byKey(const ValueKey('toc-list')), findsOneWidget);

      final headingBefore = tester.getTopLeft(
        find.byKey(const ValueKey('toc-heading')),
      );
      final list = tester.widget<ListView>(
        find.byKey(const ValueKey('toc-list')),
      );
      final controller = list.controller!;
      final viewport = tester
          .getSize(find.byKey(const ValueKey('toc-list')))
          .height;
      final cap = math.max(420.0, viewport * 2.5);
      final sheetPage = tester
          .widget<PageView>(find.byType(PageView).last)
          .controller!
          .page;

      final bar = tester.getRect(find.byKey(const ValueKey('toc-dragbar')));
      final gesture = await tester.startGesture(
        Offset(bar.center.dx, bar.top + 30),
      );
      await gesture.moveTo(Offset(bar.center.dx, bar.bottom - 20));
      var last = controller.offset;
      var frames = 0;
      // Per-frame sampling: monotonic, capped, heading pinned.
      while (frames < 120) {
        await tester.pump(const Duration(milliseconds: 16));
        frames++;
        final offset = controller.offset;
        expect(
          offset,
          greaterThanOrEqualTo(last - 0.5),
          reason: 'frame $frames offset went backwards',
        );
        expect(
          offset - last,
          lessThanOrEqualTo(cap + 1),
          reason: 'frame $frames teleported ${offset - last}px',
        );
        expect(
          tester.getTopLeft(find.byKey(const ValueKey('toc-heading'))),
          headingBefore,
          reason: 'frame $frames heading moved',
        );
        last = offset;
        if (offset >= controller.position.maxScrollExtent - 1) break;
      }
      await gesture.up();
      await settle(tester, 600);
      expect(
        controller.offset,
        greaterThan(controller.position.maxScrollExtent * 0.9),
        reason: 'scrub must reach the end of 1107 chapters',
      );
      expect(
        tester.widget<PageView>(find.byType(PageView).last).controller!.page,
        sheetPage,
        reason: 'three-page sheet must not slide while scrubbing',
      );
      expect(find.textContaining('第1107章'), findsWidgets);
    });
  });

  group('atomic chapter crossing (④⑤⑨⑩⑪)', () {
    testWidgets('backward crossing per-frame: never shows previous '
        'chapter first page, lands on its last page', (tester) async {
      await insertBook(tester, 'back', [
        chapter(1, '第一章 甲', 90),
        chapter(2, '第二章 乙', 30),
      ]);
      await openReader(tester, 'back', initialChapter: 1);
      final (page, count2) = settledFooter(tester);
      expect(page, 1);
      await tapPrev(tester);
      final sampled = <List<(int, int)>>[];
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        sampled.add(footers(tester));
        // Chapter 1's first-page marker must never paint mid-crossing.
        expect(
          find.textContaining('标记1-0。'),
          findsNothing,
          reason: 'frame $i revealed chapter 1 first page',
        );
      }
      final (landed, count1) = settledFooter(tester);
      expect(count1, greaterThan(count2));
      expect(landed, count1, reason: 'backward crossing lands on last page');
      for (final frame in sampled) {
        for (final f in frame) {
          expect(
            f == (1, count1),
            isFalse,
            reason: 'frame footer $f is chapter 1 first page',
          );
        }
      }
    });

    testWidgets('forward crossing per-frame: lands on next chapter '
        'first page, page numbers continuous', (tester) async {
      await insertBook(tester, 'fwd', [
        chapter(1, '第一章 甲', 25),
        chapter(2, '第二章 乙', 90),
      ]);
      await openReader(tester, 'fwd');
      // Walk to chapter 1 last page.
      var guard = 0;
      while (settledFooter(tester).$1 < settledFooter(tester).$2 &&
          guard++ < 12) {
        await tapNext(tester);
        await settle(tester, 320);
      }
      final count1 = settledFooter(tester).$2;
      await tapNext(tester);
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        for (final f in footers(tester)) {
          // Incoming chapter footers may only be its first page.
          if (f.$2 != count1) {
            expect(f.$1, 1, reason: 'frame $i incoming footer $f');
          }
        }
      }
      final (landed, count2) = settledFooter(tester);
      expect(landed, 1);
      expect(count2, greaterThan(count1));
      expect(find.textContaining('标记2-0。'), findsWidgets);
    });

    testWidgets('directory lands on chapter first page: read, unread, '
        'and same chapter', (tester) async {
      await insertBook(tester, 'tocland', [
        chapter(1, '第一章 甲', 30),
        chapter(2, '第二章 乙', 90),
        chapter(3, '第三章 丙', 30),
      ]);
      await openReader(tester, 'tocland', initialChapter: 1);
      // Read deep into chapter 2.
      for (var i = 0; i < 3; i++) {
        await tapNext(tester);
        await settle(tester, 320);
      }
      expect(settledFooter(tester).$1, 4);

      Future<void> directoryTo(String title) async {
        await tapCentre(tester);
        await settle(tester, 350);
        expect(menuOpen(tester), isTrue);
        await tester.tap(find.text('目录').last);
        await settle(tester, 500);
        final item = find.descendant(
          of: find.byKey(const ValueKey('toc-list')),
          matching: find.text(title),
        );
        expect(item, findsOneWidget);
        await tester.tap(item);
        await settle(tester, 700);
      }

      // Same (already-read) chapter via directory -> first page.
      await directoryTo('第二章 乙');
      expect(settledFooter(tester).$1, 1, reason: 'same chapter directory');
      // Read deep again, leave, come back via directory -> first page.
      for (var i = 0; i < 2; i++) {
        await tapNext(tester);
        await settle(tester, 320);
      }
      await directoryTo('第一章 甲');
      expect(settledFooter(tester).$1, 1);
      await directoryTo('第二章 乙');
      expect(settledFooter(tester).$1, 1, reason: 'read chapter directory');
      // Unread chapter via directory -> first page.
      await directoryTo('第三章 丙');
      expect(settledFooter(tester).$1, 1, reason: 'unread chapter directory');
    });

    testWidgets('normal forward crossing ignores historical anchor', (
      tester,
    ) async {
      await insertBook(tester, 'hist', [
        chapter(1, '第一章 甲', 25),
        chapter(2, '第二章 乙', 90),
      ]);
      await openReader(tester, 'hist', initialChapter: 1);
      for (var i = 0; i < 3; i++) {
        await tapNext(tester);
        await settle(tester, 320);
      }
      expect(settledFooter(tester).$1, 4, reason: 'deep in chapter 2');
      // Back to chapter 1 first page via directory, walk to its end,
      // then turn forward across the boundary normally.
      await tapCentre(tester);
      await settle(tester, 350);
      await tester.tap(find.text('目录').last);
      await settle(tester, 500);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('toc-list')),
          matching: find.text('第一章 甲'),
        ),
      );
      await settle(tester, 700);
      var guard = 0;
      while (settledFooter(tester).$1 < settledFooter(tester).$2 &&
          guard++ < 12) {
        await tapNext(tester);
        await settle(tester, 320);
      }
      await tapNext(tester);
      await settle(tester, 700);
      expect(
        settledFooter(tester).$1,
        1,
        reason:
            'forward crossing must land chapter first page, '
            'not the historical page 4',
      );
    });

    testWidgets('five taps across chapter: one page at a time, '
        'settled page sequence continuous both ways', (tester) async {
      await insertBook(tester, 'rapid', [
        chapter(1, '第一章 甲', 12),
        chapter(2, '第二章 乙', 40),
      ]);
      await openReader(tester, 'rapid');
      final count1 = settledFooter(tester).$2;
      expect(count1, greaterThanOrEqualTo(3));

      final semantics = tester.ensureSemantics();
      (String, int, int) settledLabel() {
        final finder = find.bySemanticsLabel(RegExp(r'第 \d+/\d+ 页'));
        final label = tester.getSemantics(finder).label;
        final match = RegExp(r'^(.*)，第 (\d+)/(\d+) 页').firstMatch(label)!;
        return (
          match.group(1)!,
          int.parse(match.group(2)!),
          int.parse(match.group(3)!),
        );
      }

      Future<List<(String, int, int)>> rapidSample(bool forward) async {
        final sequence = <(String, int, int)>[settledLabel()];
        for (var i = 0; i < 5; i++) {
          if (forward) {
            await tapNext(tester);
          } else {
            await tapPrev(tester);
          }
          // Spaced past one turn animation: since 1.0.8 a burst of
          // queued taps expires instead of playing out (covered by
          // the 1.0.8 suite); this test pins the crossing sequence.
          for (var f = 0; f < 20; f++) {
            await tester.pump(const Duration(milliseconds: 16));
            final now = settledLabel();
            if (sequence.last != now) sequence.add(now);
          }
        }
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          final now = settledLabel();
          if (sequence.last != now) sequence.add(now);
        }
        return sequence;
      }

      final fwd = await rapidSample(true);
      // 5 turns from ch1 p1: p2, p3, ... crossing into ch2 in order.
      expect(
        settledFooter(tester).$2,
        isNot(count1),
        reason: 'five taps must cross into chapter 2',
      );
      for (var i = 1; i < fwd.length; i++) {
        final (title, p, c) = fwd[i];
        final (ptitle, pp, pc) = fwd[i - 1];
        if (title == ptitle) {
          expect(p - pp, 1, reason: 'forward sequence jumped $fwd');
          expect(c, pc);
        } else {
          expect(p, 1, reason: 'crossing must enter at page 1: $fwd');
          expect(
            pp,
            greaterThanOrEqualTo(pc - 1),
            reason: 'crossing leaves from last page: $fwd',
          );
        }
      }
      expect(
        fwd.length,
        inInclusiveRange(5, 6),
        reason: 'start + 5 settled turns: $fwd',
      );
      final back = await rapidSample(false);
      expect(settledFooter(tester), (
        1,
        count1,
      ), reason: 'five back-taps return to chapter 1 page 1');
      for (var i = 1; i < back.length; i++) {
        final (title, p, c) = back[i];
        final (ptitle, pp, pc) = back[i - 1];
        if (title == ptitle) {
          expect(pp - p, 1, reason: 'backward sequence jumped $back');
          expect(c, pc);
        } else {
          expect(
            pp,
            lessThanOrEqualTo(2),
            reason: 'crossing leaves from page 1: $back',
          );
          expect(p, c, reason: 'backward crossing enters at last page: $back');
        }
      }
      expect(
        back.length,
        inInclusiveRange(5, 6),
        reason: 'start + 5 settled turns: $back',
      );
      semantics.dispose();
    });
  });

  group('backward crossing per-frame (22:13 验收)', () {
    for (final mode in PageTurnMode.values) {
      testWidgets('${mode.label}: direct to previous chapter last page, '
          'no first-page frame, visible sequence monotonic', (tester) async {
        await insertBook(tester, 'back-${mode.id}', [
          chapter(1, '第一章 甲', 60),
          chapter(2, '第二章 乙', 25),
        ], settings: ReaderSettings(pageTurnMode: mode));
        await openReader(tester, 'back-${mode.id}', initialChapter: 1);
        await settle(tester, 500);
        expect(settledFooter(tester).$1, 1);
        final count2 = settledFooter(tester).$2;
        await tapPrev(tester);
        final sampled = <List<(int, int)>>[];
        for (var i = 0; i < 60; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          sampled.add(footers(tester));
          expect(
            find.textContaining('标记1-0。'),
            findsNothing,
            reason: '${mode.label} frame $i revealed chapter 1 first page',
          );
        }
        final (landed, count1) = settledFooter(tester);
        expect(count1, greaterThan(count2));
        expect(
          landed,
          count1,
          reason: '${mode.label} must land on previous chapter last page',
        );
        for (var i = 0; i < sampled.length; i++) {
          for (final f in sampled[i]) {
            expect(
              f == (1, count1),
              isFalse,
              reason:
                  '${mode.label} frame $i footer $f is chapter 1 '
                  'first page',
            );
            // Visible pages of chapter 1 may only be its last page
            // during the crossing (monotonic: 2/1 -> 1/last).
            if (f.$2 == count1) {
              expect(
                f.$1,
                count1,
                reason: '${mode.label} frame $i chapter1 footer $f',
              );
            }
          }
        }
        // One more back turn goes to the second-to-last page.
        await tapPrev(tester);
        await settle(tester, 800);
        expect(settledFooter(tester), (
          count1 - 1,
          count1,
        ), reason: '${mode.label} next back turn is second-to-last');
      });
    }
  });

  group('centre-tap menu: rapid window + swipe (追加项)', () {
    testWidgets('drift to centre mid-rapid-turn summons menu only (1.0.34); '
        'after settling centre tap summons immediately', (tester) async {
      await insertBook(tester, 'menu1', [chapter(1, '第一章 甲', 90)]);
      await openReader(tester, 'menu1');
      await tapNext(tester);
      await tester.pump(const Duration(milliseconds: 40));
      await tapNext(tester);
      await tester.pump(const Duration(milliseconds: 40));
      // Finger drifts into the centre while turns are running.
      await tapCentre(tester);
      await tester.pump(const Duration(milliseconds: 60));
      expect(menuOpen(tester), isTrue, reason: 'mid-rapid centre drift');
      await settle(tester, 900);
      // 1.0.34 supersede: centre adds no turn; prior two taps land.
      expect(settledFooter(tester).$1, 3, reason: 'prior taps land');
      expect(menuOpen(tester), isTrue);
      await tapCentre(tester);
      await settle(tester, 350);
      expect(menuOpen(tester), isFalse, reason: 'centre closes menu');
    });

    testWidgets('swipe turn settles, then centre tap summons menu '
        '(swipe opens no suppression window)', (tester) async {
      await insertBook(tester, 'menu2', [chapter(1, '第一章 甲', 90)]);
      await openReader(tester, 'menu2');
      await tester.dragFrom(const Offset(320, 420), const Offset(-240, 0));
      await settle(tester, 600);
      expect(settledFooter(tester).$1, 2, reason: 'swipe turned one page');
      await tapCentre(tester);
      await settle(tester, 350);
      expect(menuOpen(tester), isTrue, reason: 'centre tap after swipe');
      // Close and swipe back, centre again.
      await tapCentre(tester);
      await settle(tester, 350);
      expect(menuOpen(tester), isFalse);
      await tester.dragFrom(const Offset(70, 420), const Offset(240, 0));
      await settle(tester, 1400);
      expect(settledFooter(tester).$1, 1);
      await tapCentre(tester);
      await settle(tester, 350);
      expect(menuOpen(tester), isTrue);
    });
  });

  group('page-turn modes (four since 1.0.17)', () {
    for (final mode in PageTurnMode.values) {
      testWidgets('${mode.label}: tap next/prev + centre menu + '
          'cross-chapter landing', (tester) async {
        await insertBook(tester, 'mode-${mode.id}', [
          chapter(1, '第一章 甲', 25),
          chapter(2, '第二章 乙', 40),
        ], settings: ReaderSettings(pageTurnMode: mode));
        await openReader(tester, 'mode-${mode.id}');
        expect(settledFooter(tester).$1, 1);
        await tapNext(tester);
        await settle(tester, 700);
        expect(settledFooter(tester).$1, 2, reason: '${mode.label} tap next');
        await tapPrev(tester);
        await settle(tester, 700);
        expect(settledFooter(tester).$1, 1, reason: '${mode.label} tap prev');
        // Centre menu in every mode (after settling).
        await tapCentre(tester);
        await settle(tester, 400);
        expect(menuOpen(tester), isTrue, reason: '${mode.label} menu');
        await tapCentre(tester);
        await settle(tester, 400);
        expect(menuOpen(tester), isFalse);
        // Walk to chapter end and cross forward, then back.
        var guard = 0;
        while (settledFooter(tester).$1 < settledFooter(tester).$2 &&
            guard++ < 14) {
          await tapNext(tester);
          await settle(tester, 650);
        }
        final count1 = settledFooter(tester).$2;
        await tapNext(tester);
        await settle(tester, 900);
        expect(
          settledFooter(tester).$1,
          1,
          reason: '${mode.label} forward crossing first page',
        );
        expect(settledFooter(tester).$2, isNot(count1));
        await tapPrev(tester);
        await settle(tester, 900);
        expect(settledFooter(tester), (
          count1,
          count1,
        ), reason: '${mode.label} backward crossing last page');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('typography panel has page-turn selector; '
        'no 黑体 button', (tester) async {
      await insertBook(tester, 'panel', [chapter(1, '第一章 甲', 60)]);
      await openReader(tester, 'panel');
      await tapCentre(tester);
      await settle(tester, 400);
      // 1.0.10: 排版 renamed 界面; font choices live in its 字体
      // sub-drawer.
      await tester.tap(find.text('界面'));
      await settle(tester, 600);
      expect(find.text('黑体'), findsNothing);
      // 1.0.17: four real modes in 界面; no 仿真/淡入淡出.
      expect(find.text('翻页动画'), findsOneWidget);
      for (final label in ['滑动', '覆盖', '无动画', '滚动']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      for (final label in ['淡入淡出', '仿真卷页']) {
        expect(find.text(label), findsNothing, reason: label);
      }
      await tester.tap(find.text('字体'));
      await settle(tester, 600);
      expect(find.text('黑体'), findsNothing);
      expect(find.text('宋体'), findsWidgets);
      expect(find.text('系统'), findsWidgets);
      // Back out of the font drawer, then the interface drawer.
      await tester.binding.handlePopRoute();
      await settle(tester, 600);
      await tester.binding.handlePopRoute();
      await settle(tester, 600);
      await tapCentre(tester);
      await settle(tester, 400);
      final saved = ReaderSettings.decode(
        await repo.getSetting('reader_settings'),
      );
      expect(saved.pageTurnMode, PageTurnMode.slide);
      await tapNext(tester);
      await settle(tester, 700);
      expect(settledFooter(tester).$1, 2);
    });
  });

  group('back layering + toast (⑥③)', () {
    testWidgets('one back leaves directly with menu or selection open '
        '(1.0.11 iron rule, supersedes layer-closing back)', (tester) async {
      await insertBook(tester, 'back2', [chapter(1, '第一章 甲', 60)]);
      await openReader(tester, 'back2', overHome: true);
      await tapCentre(tester);
      await settle(tester, 400);
      expect(menuOpen(tester), isTrue);
      // Menu open: a single back leaves the book, not just the menu.
      await tester.binding.handlePopRoute();
      await settle(tester, 600);
      expect(find.byType(ReaderScreen), findsNothing);
      expect(find.text('打开书'), findsOneWidget);
      // Selection open: same, one back leaves directly.
      await openReader(tester, 'back2', overHome: true);
      await tester.longPressAt(const Offset(150, 320));
      await settle(tester, 300);
      expect(find.byKey(const ValueKey('selection-overlay')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester, 600);
      expect(find.byType(ReaderScreen), findsNothing);
      expect(find.text('打开书'), findsOneWidget);
    });

    testWidgets('top-bar back with menu open leaves directly', (tester) async {
      await insertBook(tester, 'back3', [chapter(1, '第一章 甲', 60)]);
      await openReader(tester, 'back3', overHome: true);
      await tapCentre(tester);
      await settle(tester, 400);
      await tester.tap(find.byTooltip('返回书架'));
      await settle(tester, 600);
      expect(find.byType(ReaderScreen), findsNothing);
    });

    testWidgets('toast does not block page turns', (tester) async {
      await insertBook(tester, 'toast', [chapter(1, '第一章 甲', 20)]);
      await openReader(tester, 'toast');
      var guard = 0;
      while (settledFooter(tester).$1 < settledFooter(tester).$2 &&
          guard++ < 10) {
        await tapNext(tester);
        await settle(tester, 320);
      }
      final last = settledFooter(tester).$1;
      await tapNext(tester);
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.textContaining(RegExp('最后一页|全书已读完')), findsWidgets);
      // Tap through the toast capsule area: prev zone still turns.
      await tester.tapAt(const Offset(30, 60));
      await settle(tester, 500);
      expect(settledFooter(tester).$1, last - 1);
      await settle(tester, 1500); // toast auto-dismiss timer
    });
  });
}
