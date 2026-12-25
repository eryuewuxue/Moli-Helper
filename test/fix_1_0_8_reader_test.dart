import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

/// 1.0.8 reader suite:
/// A. rapid-tap queue expiry — backlog void once the finger stops;
/// B. slide flicker audit — per-frame sampling of in-chapter
///    slide, forward/backward chapter crossing (including the
///    backward-into-a-longer-chapter clamp frame) and boundary
///    drag commit: no blank frame, no overlap/gap between the
///    two pages' chrome, no wrong-page footer/marker strip;
/// C. slide is the only page-turn style (settings/panel cases in
///    fix_1_0_6_reader_test).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });
  tearDown(() async => db.close());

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

  Future<void> openReader(
    WidgetTester tester,
    String id,
    List<ParsedChapter> chapters, {
    int? initialChapter,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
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
    final book = await repo.getBook(id);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          key: UniqueKey(),
          book: book!,
          repository: repo,
          initialChapter: initialChapter,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  // 1.0.10 footer template default left is {页码}/{总页数} ("1/21"
  // per page). The old '^第 x/y 页' pattern only matched the menu
  // capsule's single label, so the per-frame audit saw one footer
  // and could no longer prove both pages are painted mid-slide.
  final footerRe = RegExp(r'^(\d+)/(\d+)$');
  List<({int page, int count, double left})> footers(WidgetTester tester) {
    final result = <({int page, int count, double left})>[];
    for (final element in find.byType(Text).evaluate()) {
      final text = (element.widget as Text).data ?? '';
      final match = footerRe.firstMatch(text);
      if (match == null) continue;
      final box = element.renderObject! as RenderBox;
      final left = box.localToGlobal(Offset.zero).dx;
      // Only pages intersecting the 390dp viewport: PageView's
      // cache extent prebuilds one more page whose footer sits a
      // full width beyond the incoming page.
      if (left <= -400 || left >= 400) continue;
      result.add((
        page: int.parse(match.group(1)!),
        count: int.parse(match.group(2)!),
        left: left,
      ));
    }
    return result;
  }

  (int, int) settledFooter(WidgetTester tester) {
    final all = footers(tester);
    expect(all, isNotEmpty, reason: 'a footer must be painted');
    // The settled page's footer sits at the left margin.
    all.sort((a, b) => a.left.abs().compareTo(b.left.abs()));
    return (all.first.page, all.first.count);
  }

  Future<void> settle(WidgetTester tester, [int ms = 600]) async {
    var remaining = ms;
    while (remaining > 0) {
      final step = remaining > 50 ? 50 : remaining;
      await tester.pump(Duration(milliseconds: step));
      remaining -= step;
    }
    await tester.pump(const Duration(milliseconds: 60));
  }

  Future<void> tapNext(WidgetTester tester) =>
      tester.tapAt(const Offset(360, 420));
  Future<void> tapPrev(WidgetTester tester) =>
      tester.tapAt(const Offset(30, 420));

  group('A. rapid-tap burst (1.0.19: fast, none dropped)', () {
    testWidgets('burst of 8 taps: all eight turn, then stops', (tester) async {
      await openReader(tester, 'burst', [chapter(1, '第一章 甲', 120)]);
      expect(settledFooter(tester).$1, 1);
      for (var i = 0; i < 8; i++) {
        await tapNext(tester);
        await tester.pump(const Duration(milliseconds: 30));
      }
      await settle(tester, 1600);
      final landed = settledFooter(tester).$1;
      expect(landed, 9, reason: 'every burst tap turns, landed $landed');
      await settle(tester, 1200);
      expect(
        settledFooter(tester).$1,
        landed,
        reason: 'no page may turn after the finger stopped',
      );
    });

    testWidgets('sustained tapping keeps turning; stopping stops', (
      tester,
    ) async {
      await openReader(tester, 'sustained', [chapter(1, '第一章 甲', 160)]);
      // Tap every 150ms: the finger stays in the sequence, so
      // pages keep turning at animation pace.
      for (var i = 0; i < 8; i++) {
        await tapNext(tester);
        await tester.pump(const Duration(milliseconds: 150));
      }
      await settle(tester, 1600);
      final landed = settledFooter(tester).$1;
      expect(
        landed,
        greaterThanOrEqualTo(5),
        reason: 'sustained tapping must keep turning, landed $landed',
      );
      await settle(tester, 1200);
      expect(settledFooter(tester).$1, landed, reason: 'then it stops');
    });

    testWidgets('backward burst turns every tap too', (tester) async {
      await openReader(tester, 'burst-back', [chapter(1, '第一章 甲', 160)]);
      for (var i = 0; i < 6; i++) {
        await tapNext(tester);
        await settle(tester, 420);
      }
      final start = settledFooter(tester).$1;
      expect(start, greaterThanOrEqualTo(6));
      for (var i = 0; i < 8; i++) {
        await tapPrev(tester);
        await tester.pump(const Duration(milliseconds: 30));
      }
      await settle(tester, 1600);
      final landed = settledFooter(tester).$1;
      expect(
        start - landed,
        greaterThanOrEqualTo(6),
        reason: 'backward burst turns ($start -> $landed)',
      );
      await settle(tester, 1000);
      expect(settledFooter(tester).$1, landed);
    });
  });

  group('B. slide per-frame flicker audit', () {
    testWidgets('in-chapter slide: no blank frame, whole-page '
        'chrome travels, footers monotonic', (tester) async {
      await openReader(tester, 'slide-frame', [chapter(1, '第一章 甲', 90)]);
      final count = settledFooter(tester).$2;
      await tapNext(tester);
      var sawBoth = false;
      var maxPage = 1;
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final frame = footers(tester);
        expect(frame, isNotEmpty, reason: 'frame $i blank (no footer)');
        for (final f in frame) {
          expect(f.count, count, reason: 'frame $i footer count');
          expect(
            f.page,
            inInclusiveRange(1, 2),
            reason: 'frame $i footer page ${f.page}',
          );
          if (f.page > maxPage) maxPage = f.page;
        }
        // Whole-page slide (1.0.22): each page carries its own
        // footer; mid-slide both are visible one page-width
        // apart and travel together, never a fixed overlay.
        expect(
          frame.length,
          inInclusiveRange(1, 2),
          reason: 'frame $i footer count',
        );
        if (frame.length == 2) {
          sawBoth = true;
          final sorted = [...frame]..sort((a, b) => a.left.compareTo(b.left));
          expect(sorted.map((f) => f.page), [
            1,
            2,
          ], reason: 'frame $i pages in order');
          expect(
            sorted[1].left - sorted[0].left,
            closeTo(390, 1),
            reason: 'frame $i footers one page apart',
          );
        }
        // Body markers of the two pages only.
        expect(find.textContaining('标记1-'), findsWidgets);
      }
      expect(sawBoth, isTrue, reason: 'both page footers travel together');
      expect(maxPage, 2);
      await settle(tester, 600);
      expect(settledFooter(tester), (2, count));
    });

    testWidgets('backward crossing into a much longer chapter: '
        'no clamped wrong-page frame', (tester) async {
      // Chapter 2 is a single page; chapter 1 has many. The
      // pre-reveal jump to chapter 1's last page is clamped by
      // chapter 2's extent — the revealed strip must never paint
      // chapter 1's first (or any non-last) page.
      await openReader(tester, 'clamp', [
        chapter(1, '第一章 甲', 120),
        chapter(2, '第二章 乙', 3),
      ], initialChapter: 1);
      await settle(tester, 500);
      expect(settledFooter(tester), (1, 1));
      await tapPrev(tester);
      int? count1;
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final frame = footers(tester);
        expect(frame, isNotEmpty, reason: 'frame $i blank');
        for (final f in frame) {
          if (f.count != 1) {
            count1 = f.count;
            expect(
              f.page,
              f.count,
              reason: 'frame $i incoming footer $f is not the last page',
            );
          }
        }
        expect(
          find.textContaining('标记1-0。'),
          findsNothing,
          reason: 'frame $i painted chapter 1 first page (clamp strip)',
        );
        expect(
          find.textContaining('标记1-1。'),
          findsNothing,
          reason: 'frame $i painted a non-last chapter 1 page',
        );
      }
      expect(count1, isNotNull);
      expect(count1!, greaterThan(4));
      await settle(tester, 600);
      expect(settledFooter(tester), (count1, count1));
    });

    testWidgets('forward crossing: incoming footer always page 1, '
        'no blank frame', (tester) async {
      await openReader(tester, 'fwd-frame', [
        chapter(1, '第一章 甲', 12),
        chapter(2, '第二章 乙', 90),
      ]);
      var guard = 0;
      while (settledFooter(tester).$1 < settledFooter(tester).$2 &&
          guard++ < 14) {
        await tapNext(tester);
        await settle(tester, 500);
      }
      final count1 = settledFooter(tester).$2;
      await tapNext(tester);
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final frame = footers(tester);
        expect(frame, isNotEmpty, reason: 'frame $i blank');
        for (final f in frame) {
          if (f.count != count1) {
            expect(
              f.page,
              1,
              reason: 'frame $i incoming footer $f is not page 1',
            );
          }
        }
        expect(
          find.textContaining('标记2-'),
          findsWidgets,
          reason: 'frame $i incoming body missing',
        );
      }
      await settle(tester, 600);
      expect(settledFooter(tester).$1, 1);
      expect(settledFooter(tester).$2, isNot(count1));
    });

    testWidgets('boundary drag commit: neighbour strip is the '
        'landing page every frame, no blank', (tester) async {
      await openReader(tester, 'boundary-frame', [
        chapter(1, '第一章 甲', 12),
        chapter(2, '第二章 乙', 90),
      ]);
      var guard = 0;
      while (settledFooter(tester).$1 < settledFooter(tester).$2 &&
          guard++ < 14) {
        await tapNext(tester);
        await settle(tester, 500);
      }
      final count1 = settledFooter(tester).$2;
      final gesture = await tester.startGesture(const Offset(330, 420));
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(-28, 0));
        await tester.pump(const Duration(milliseconds: 16));
        final frame = footers(tester);
        expect(frame, isNotEmpty, reason: 'drag frame $i blank');
        for (final f in frame) {
          if (f.count != count1) {
            expect(f.page, 1, reason: 'drag frame $i neighbour footer $f');
          }
        }
      }
      await gesture.up();
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final frame = footers(tester);
        expect(frame, isNotEmpty, reason: 'commit frame $i blank');
        for (final f in frame) {
          if (f.count != count1) {
            expect(f.page, 1, reason: 'commit frame $i incoming footer $f');
          }
        }
        expect(find.textContaining('标记2-0。'), findsWidgets);
      }
      await settle(tester, 700);
      expect(settledFooter(tester).$1, 1);
      expect(settledFooter(tester).$2, isNot(count1));
    });
  });
}
