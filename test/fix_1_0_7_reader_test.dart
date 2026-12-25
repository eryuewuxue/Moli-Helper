import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

/// 1.0.7 page-turn suite (slide only since 1.0.8; the fade/none/
/// scroll/curl cases were removed with those styles): framework
/// PageView physics + animateToPage, chapter-boundary
/// finger-follow drag （滑动跨章阻隔感）, and per-frame chapter
/// crossing.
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

  Future<void> open(
    WidgetTester tester,
    String id,
    List<ParsedChapter> chapters, {
    ReaderSettings settings = const ReaderSettings(),
    int? initialChapter,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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

  Future<void> settle(WidgetTester tester, [int ms = 500]) async {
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

  Future<void> walkToLastPage(WidgetTester tester) async {
    var guard = 0;
    while (settledFooter(tester).$1 < settledFooter(tester).$2 &&
        guard++ < 14) {
      await tapNext(tester);
      await settle(tester, 450);
    }
    // Let neighbour prewarm finish so the boundary page exists.
    await settle(tester, 600);
  }

  double markerX(WidgetTester tester, String marker) {
    final finder = find.textContaining(marker);
    expect(finder, findsWidgets, reason: 'marker $marker painted');
    return tester.getTopLeft(finder.first).dx;
  }

  group('chapter-boundary finger-follow drag （阻隔感）', () {
    for (final mode in [PageTurnMode.slide]) {
      testWidgets('${mode.label}: drag at chapter end peeks next chapter '
          '1:1, release commits, displacement monotonic, no stall frame', (
        tester,
      ) async {
        await open(tester, 'boundary-${mode.id}', [
          chapter(1, '第一章 甲', 12),
          chapter(2, '第二章 乙', 40),
        ], settings: ReaderSettings(pageTurnMode: mode));
        await walkToLastPage(tester);
        final count1 = settledFooter(tester).$2;
        expect(settledFooter(tester).$1, count1);

        final gesture = await tester.startGesture(const Offset(330, 420));
        final xs = <double>[];
        for (var i = 0; i < 8; i++) {
          await gesture.moveBy(const Offset(-30, 0));
          await tester.pump(const Duration(milliseconds: 16));
          // Neighbour chapter first page is already under the
          // finger before release (no dead 48dp, no blank strip).
          if (i >= 2) {
            expect(
              find.textContaining('标记2-0。'),
              findsWidgets,
              reason: '${mode.label} drag step $i must peek chapter 2',
            );
            xs.add(markerX(tester, '标记2-0。'));
          }
        }
        // Incoming page displacement follows the finger
        // monotonically (no stall/reversal frames).
        for (var i = 1; i < xs.length; i++) {
          expect(
            xs[i],
            lessThanOrEqualTo(xs[i - 1] + 0.5),
            reason: '${mode.label} incoming x sequence $xs',
          );
        }
        expect(xs.last, lessThan(xs.first - 60));
        await gesture.up();
        // Per-frame: incoming chapter footers only its first page.
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          for (final f in footers(tester)) {
            if (f.$2 != count1) {
              expect(f.$1, 1, reason: 'frame $i footer $f');
            }
          }
        }
        await settle(tester, 500);
        expect(settledFooter(tester).$1, 1);
        expect(settledFooter(tester).$2, isNot(count1));
        expect(find.textContaining('标记2-0。'), findsWidgets);
      });

      testWidgets('${mode.label}: short boundary drag springs back, '
          'backward boundary drag peeks previous chapter last page', (
        tester,
      ) async {
        await open(
          tester,
          'boundary-back-${mode.id}',
          [chapter(1, '第一章 甲', 40), chapter(2, '第二章 乙', 12)],
          settings: ReaderSettings(pageTurnMode: mode),
          initialChapter: 1,
        );
        await settle(tester, 700);
        expect(settledFooter(tester).$1, 1);
        final count2 = settledFooter(tester).$2;

        // Short drag: peek, then spring back to chapter 2 page 1.
        var gesture = await tester.startGesture(const Offset(60, 420));
        for (var i = 0; i < 3; i++) {
          await gesture.moveBy(const Offset(20, 0));
          await tester.pump(const Duration(milliseconds: 40));
        }
        await gesture.up();
        await settle(tester, 700);
        expect(settledFooter(tester), (
          1,
          count2,
        ), reason: '${mode.label} short drag reverts');

        // Long drag: previous chapter's LAST page peeks (never
        // its first page), release commits onto it.
        gesture = await tester.startGesture(const Offset(60, 420));
        for (var i = 0; i < 8; i++) {
          await gesture.moveBy(const Offset(30, 0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            find.textContaining('标记1-0。'),
            findsNothing,
            reason: '${mode.label} drag step $i revealed ch1 first page',
          );
        }
        await gesture.up();
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(find.textContaining('标记1-0。'), findsNothing);
        }
        await settle(tester, 500);
        final (landed, count1) = settledFooter(tester);
        expect(count1, greaterThan(count2));
        expect(
          landed,
          count1,
          reason: '${mode.label} lands on previous chapter last page',
        );
      });
    }

    testWidgets('slide: fast short boundary fling commits by velocity', (
      tester,
    ) async {
      await open(tester, 'boundary-fling', [
        chapter(1, '第一章 甲', 12),
        chapter(2, '第二章 乙', 40),
      ]);
      await walkToLastPage(tester);
      final count1 = settledFooter(tester).$2;
      final gesture = await tester.startGesture(const Offset(330, 420));
      await gesture.moveBy(
        const Offset(-30, 0),
        timeStamp: const Duration(milliseconds: 16),
      );
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(
        const Offset(-30, 0),
        timeStamp: const Duration(milliseconds: 32),
      );
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.up(timeStamp: const Duration(milliseconds: 48));
      await settle(tester, 900);
      expect(settledFooter(tester).$1, 1);
      expect(settledFooter(tester).$2, isNot(count1));
    });

    testWidgets('slide: menu open blocks boundary drag', (tester) async {
      await open(tester, 'boundary-menu', [
        chapter(1, '第一章 甲', 12),
        chapter(2, '第二章 乙', 40),
      ]);
      await walkToLastPage(tester);
      final last = settledFooter(tester);
      await tester.tapAt(const Offset(195, 420));
      await settle(tester, 450);
      await tester.dragFrom(const Offset(330, 420), const Offset(-240, 0));
      await settle(tester, 700);
      expect(settledFooter(tester), last);
    });
  });

  group('forward crossing per-frame', () {
    for (final mode in PageTurnMode.values) {
      testWidgets('${mode.label}: forward to next chapter first page, '
          'visible sequence monotonic', (tester) async {
        await open(tester, 'fwd-${mode.id}', [
          chapter(1, '第一章 甲', 12),
          chapter(2, '第二章 乙', 40),
        ], settings: ReaderSettings(pageTurnMode: mode));
        await walkToLastPage(tester);
        final count1 = settledFooter(tester).$2;
        await tapNext(tester);
        for (var i = 0; i < 60; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          for (final f in footers(tester)) {
            if (f.$2 != count1) {
              expect(
                f.$1,
                1,
                reason: '${mode.label} frame $i incoming footer $f',
              );
            }
          }
        }
        await settle(tester, 600);
        expect(settledFooter(tester).$1, 1);
        expect(settledFooter(tester).$2, isNot(count1));
        expect(find.textContaining('标记2-0。'), findsWidgets);
      });
    }
  });

  group('rapid taps regression', () {
    testWidgets('five-tap burst turns fast, none dropped (1.0.19)', (
      tester,
    ) async {
      await open(tester, 'rapid5', [
        chapter(1, '第一章 甲', 12),
        chapter(2, '第二章 乙', 40),
      ]);
      for (var i = 0; i < 5; i++) {
        await tapNext(tester);
        await tester.pump(const Duration(milliseconds: 30));
      }
      await settle(tester, 2200);
      // 1.0.19: burst turns at 90ms, every tap counts — five taps
      // cross into chapter 2 page 2.
      expect(settledFooter(tester), (2, 12));
    });
  });
}
