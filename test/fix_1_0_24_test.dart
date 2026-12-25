// 1.0.24: 仿真翻页补齐 — 跨章卷页不降级滑动、右上/右中/右下
// 抓取三档折线（往回左上卷回）、长按页角自由拖动跟手。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/page_curl.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

void main() {
  const size = Size(400, 800);

  group('抓取点三档 slant (1.0.24)', () {
    test('右上/右中/右下离散三档，不是连续微差', () {
      expect(curlGrabZoneForY(0.05), CurlGrabZone.top);
      expect(curlGrabZoneForY(0.32), CurlGrabZone.top);
      expect(curlGrabZoneForY(0.5), CurlGrabZone.middle);
      expect(curlGrabZoneForY(0.68), CurlGrabZone.bottom);
      expect(curlGrabZoneForY(0.95), CurlGrabZone.bottom);
      // Same zone, different heights: identical slant.
      expect(curlSlantForGrabY(0.05), curlSlantForGrabY(0.30));
      expect(curlSlantForGrabY(0.40), curlSlantForGrabY(0.60));
      expect(curlSlantForGrabY(0.70), curlSlantForGrabY(0.95));
      expect(
        [
          curlSlantForGrabY(0.1),
          curlSlantForGrabY(0.5),
          curlSlantForGrabY(0.9),
        ],
        [-1.0, 0.0, 1.0],
      );
    });

    test('往回翻恒左上卷回，与抓取高度无关', () {
      for (final y in [0.05, 0.5, 0.95]) {
        expect(curlSlantForTurn(direction: -1, yFraction: y), -1.0);
      }
      expect(curlSlantForTurn(direction: 1, yFraction: 0.05), -1.0);
      expect(curlSlantForTurn(direction: 1, yFraction: 0.5), 0.0);
      expect(curlSlantForTurn(direction: 1, yFraction: 0.95), 1.0);
    });

    test('三档折线角度明显不同：上斜/近直/下斜', () {
      PageCurlGeometry g(double slant) =>
          PageCurlGeometry(size: size, progress: 0.3, slant: slant);
      final top = g(-1), mid = g(0), bottom = g(1);
      // Top grab: fold top leads (further left), bottom lags.
      expect(top.foldXAt(0), lessThan(top.foldXAt(1)));
      // Middle grab: straight vertical fold.
      expect(mid.foldXAt(0), mid.foldXAt(1));
      // Bottom grab: fold bottom leads.
      expect(bottom.foldXAt(1), lessThan(bottom.foldXAt(0)));
      // Adjacent zones differ by a clearly visible step at the
      // top edge (>= 10% of page width), not a micro-difference.
      expect(mid.foldXAt(0) - top.foldXAt(0), greaterThan(40));
      expect(bottom.foldXAt(0) - mid.foldXAt(0), greaterThan(40));
      expect(top.foldXAt(1) - mid.foldXAt(1), greaterThan(40));
      expect(mid.foldXAt(1) - bottom.foldXAt(1), greaterThan(40));
    });

    test('slant 只在整数落点附近可重瞄，动画中锁存不跳变', () {
      expect(curlSlantMayChange(3.0), isTrue);
      expect(curlSlantMayChange(3.01), isTrue);
      expect(curlSlantMayChange(2.99), isTrue);
      expect(curlSlantMayChange(3.3), isFalse);
      expect(curlSlantMayChange(3.5), isFalse);
      expect(curlSlantMayChange(3.7), isFalse);
    });

    test('极端 slant 下 front/flap/revealed 仍不重叠', () {
      for (final slant in [-1.0, 1.0]) {
        for (final q in [0.05, 0.3, 0.5, 0.7, 0.95]) {
          final g = PageCurlGeometry(size: size, progress: q, slant: slant);
          for (var x = 5.0; x < 400; x += 10) {
            for (final y in [40.0, 400.0, 760.0]) {
              final point = Offset(x, y);
              final inFront = g.frontPath.contains(point);
              final inFlap = g.flapPath.contains(point);
              final inRevealed = g.revealedPath.contains(point);
              final hits = [inFront, inFlap, inRevealed].where((h) => h).length;
              if (hits > 1) {
                // Only sanctioned overlap: the flap's convex
                // bulge paints over the flat front within a few
                // dp of the corner line (curved paper edge).
                // Revealed must never overlap either region.
                expect(
                  inFront && inFlap && !inRevealed,
                  isTrue,
                  reason: 's=$slant q=$q $point',
                );
                expect(
                  x,
                  greaterThan(g.cornerXAt(y / 800) - 8),
                  reason: 'bulge band s=$slant q=$q $point',
                );
              }
            }
          }
        }
      }
    });
  });

  group('跨章仿真渲染路径 (1.0.24)', () {
    test('向前：旧章末页卷走 q=t，curling=outgoing', () {
      for (final t in [0.0, 0.25, 0.5, 1.0]) {
        final plan = curlChapterPlan(direction: 1, transition: t);
        expect(plan.progress, t);
        expect(plan.curlingIsOutgoing, isTrue);
      }
    });

    test('向后：新章末页卷回 q=1-t，curling=incoming，方向相反', () {
      for (final t in [0.0, 0.25, 0.5, 1.0]) {
        final plan = curlChapterPlan(direction: -1, transition: t);
        expect(plan.progress, 1 - t);
        expect(plan.curlingIsOutgoing, isFalse);
      }
      // Fold travels left-to-right as the backward turn lands.
      double fold(double t) => PageCurlGeometry(
        size: size,
        progress: curlChapterPlan(direction: -1, transition: t).progress,
        slant: -1,
      ).foldXAt(0.5);
      expect(fold(0), 0);
      expect(fold(0.5), 200);
      expect(fold(1), 400);
    });

    test('边界跟手与 commit 转场同 plan，q 连续无跳', () {
      for (final dir in [1, -1]) {
        for (final f in [0.0, 0.18, 0.4, 0.95]) {
          final boundary = curlBoundaryPlan(direction: dir, dispFraction: f);
          final chapter = curlChapterPlan(direction: dir, transition: f);
          expect(boundary.progress, chapter.progress);
          expect(boundary.curlingIsOutgoing, chapter.curlingIsOutgoing);
        }
      }
    });

    testWidgets('向前跨章层组合：outgoing 双画卷曲，incoming 裁剪露出', (tester) async {
      final plan = curlChapterPlan(direction: 1, transition: 0.4);
      final geometry = PageCurlGeometry(
        size: size,
        progress: plan.progress,
        slant: 1,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 400,
            height: 800,
            child: Stack(
              fit: StackFit.expand,
              children: [
                CurlRevealedClip(
                  geometry: geometry,
                  child: const ColoredBox(
                    color: Colors.white,
                    child: Text('新章首页'),
                  ),
                ),
                CurlingPage(
                  page: const ColoredBox(
                    color: Colors.white,
                    child: Text('旧章末页'),
                  ),
                  geometry: geometry,
                  paperColor: Colors.white,
                ),
              ],
            ),
          ),
        ),
      );
      // Curling page drawn twice (front + mirrored back),
      // revealed page once.
      expect(find.text('旧章末页'), findsNWidgets(2));
      expect(find.text('新章首页'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('向后跨章层组合：incoming 双画卷回，outgoing 裁剪露出', (tester) async {
      final plan = curlChapterPlan(direction: -1, transition: 0.4);
      final geometry = PageCurlGeometry(
        size: size,
        progress: plan.progress,
        slant: -1,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 400,
            height: 800,
            child: Stack(
              fit: StackFit.expand,
              children: [
                CurlRevealedClip(
                  geometry: geometry,
                  child: const ColoredBox(
                    color: Colors.white,
                    child: Text('旧章首页'),
                  ),
                ),
                CurlingPage(
                  page: const ColoredBox(
                    color: Colors.white,
                    child: Text('新章末页'),
                  ),
                  geometry: geometry,
                  paperColor: Colors.white,
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.text('新章末页'), findsNWidgets(2));
      expect(find.text('旧章首页'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('reader 层栈走 curl plan，不再跨章降级滑动', () {
      final source = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(source, contains('curlChapterPlan('));
      expect(source, contains('curlBoundaryPlan('));
      expect(source, contains('CurlRevealedClip('));
      expect(source, isNot(contains('跨章降级滑动')));
      expect(
        source,
        isNot(contains('Cross-chapter turns\n          // keep the slide')),
      );
    });
  });

  group('长按页角自由拖 (1.0.24)', () {
    test('角区限定：右上/右下/左上，余处留给选文', () {
      expect(curlCornerAt(const Offset(380, 30), size), CurlCorner.topRight);
      expect(
        curlCornerAt(const Offset(380, 770), size),
        CurlCorner.bottomRight,
      );
      expect(curlCornerAt(const Offset(20, 30), size), CurlCorner.topLeft);
      // Left-bottom, right-middle, centre, left-middle: selection.
      expect(curlCornerAt(const Offset(20, 770), size), isNull);
      expect(curlCornerAt(const Offset(380, 400), size), isNull);
      expect(curlCornerAt(const Offset(200, 400), size), isNull);
      expect(curlCornerAt(const Offset(20, 400), size), isNull);
      expect(CurlCorner.topRight.direction, 1);
      expect(CurlCorner.bottomRight.direction, 1);
      expect(CurlCorner.topLeft.direction, -1);
    });

    test('progress/slant 由手指 x/y 驱动', () {
      final grab = const Offset(380, 770);
      final start = curlCornerDragMapping(
        corner: CurlCorner.bottomRight,
        grab: grab,
        finger: grab,
        size: size,
      );
      expect(start.progress, 0);
      expect(start.slant, 1);
      // Drag left 200dp and up to the middle: q=200/800, slant 0.
      final mid = curlCornerDragMapping(
        corner: CurlCorner.bottomRight,
        grab: grab,
        finger: const Offset(180, 400),
        size: size,
      );
      expect(mid.progress, closeTo(0.25, 1e-9));
      expect(mid.slant, closeTo(0, 1e-9));
      // Drag to the top: slant follows to the top extreme.
      final top = curlCornerDragMapping(
        corner: CurlCorner.bottomRight,
        grab: grab,
        finger: const Offset(180, 20),
        size: size,
      );
      expect(top.slant, -1);
      // Backward corner: drag right, slant starts top-left.
      final back = curlCornerDragMapping(
        corner: CurlCorner.topLeft,
        grab: const Offset(20, 30),
        finger: const Offset(220, 30),
        size: size,
      );
      expect(back.progress, closeTo(0.25, 1e-9));
      expect(back.slant, -1);
      // Pushing back past the grab point never goes negative;
      // overshoot past the far edge is capped.
      expect(
        curlCornerDragMapping(
          corner: CurlCorner.topRight,
          grab: const Offset(380, 30),
          finger: const Offset(400, 30),
          size: size,
        ).progress,
        0,
      );
      expect(
        curlCornerDragMapping(
          corner: CurlCorner.topRight,
          grab: const Offset(380, 30),
          finger: const Offset(-400, 30),
          size: size,
        ).progress,
        0.65,
      );
    });

    test('松手判定：进度/外甩完成，内甩/不足回弹', () {
      expect(curlReleaseCompletes(progress: 0.30, velocity: 0), isTrue);
      expect(curlReleaseCompletes(progress: 0.5, velocity: 0), isTrue);
      expect(curlReleaseCompletes(progress: 0.29, velocity: 0), isFalse);
      expect(curlReleaseCompletes(progress: 0.1, velocity: 1.2), isTrue);
      expect(curlReleaseCompletes(progress: 0.05, velocity: 2), isFalse);
      expect(curlReleaseCompletes(progress: 0.5, velocity: -2), isFalse);
      expect(curlReleaseCompletes(progress: 0.1, velocity: -1), isFalse);
    });
  });

  test('版本升至 1.1.0+110 且标签/README 同步', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: 1.1.0+110'),
    );
    expect(MoliAppInfo.versionLabel, '1.1.0');
    expect(File('README.md').readAsStringSync(), contains('当前版本：1.1.0'));
  });

  group('阅读器集成：仿真跨章与长按抓角', () {
    late AppDatabase db;
    late LibraryRepository repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() async => db.close());

    ParsedChapter chapter(int c, String title, int paragraphs) => ParsedChapter(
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

    Future<void> openReader(
      WidgetTester tester,
      String id, {
      required int paragraphsPerChapter,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await repo.setSetting(
          'reader_settings',
          const ReaderSettings(pageTurnMode: PageTurnMode.simulation).encode(),
        );
        await repo.insertParsedBook(
          ParsedBook(
            id: id,
            title: '茉莉测试书',
            author: '作者',
            format: 'txt',
            fileName: 'test.txt',
            chapters: [
              chapter(1, '第一章 甲', paragraphsPerChapter),
              chapter(2, '第二章 乙', paragraphsPerChapter),
            ],
          ),
        );
      });
      final book = await repo.getBook(id);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo),
        ),
      );
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(ReaderScreen), findsOneWidget);
    }

    Future<bool> sawCurling(WidgetTester tester) async {
      var saw = false;
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (find.byType(CurlingPage).evaluate().isNotEmpty) saw = true;
      }
      return saw;
    }

    testWidgets('点按跨章向前卷走、向后卷回（不降级滑动）', (tester) async {
      await openReader(tester, 'curl-cross', paragraphsPerChapter: 3);
      expect(find.textContaining('标记1-0'), findsWidgets);
      // Forward tap at the right-bottom zone crosses the chapter
      // (single-page chapters): a CurlingPage must paint during
      // the transition — the old slide stack never mounted one
      // outside the PageView item rendering.
      await tester.tapAt(const Offset(360, 700));
      expect(await sawCurling(tester), isTrue, reason: '向前跨章应卷页');
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(find.textContaining('标记2-0'), findsWidgets);
      expect(tester.takeException(), isNull);
      // Backward tap at the left side unrolls back.
      await tester.tapAt(const Offset(30, 700));
      expect(await sawCurling(tester), isTrue, reason: '向后跨章应卷回');
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(find.textContaining('标记1-0'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('长按右下页角自由拖跟手，松手完成翻页且不选文', (tester) async {
      await openReader(tester, 'curl-corner', paragraphsPerChapter: 40);
      double page() =>
          tester.widget<PageView>(find.byType(PageView)).controller!.page!;
      expect(page(), 0);
      final gesture = await tester.startGesture(const Offset(370, 820));
      // Hold past the long-press timeout: corner grab fires.
      await tester.pump(const Duration(milliseconds: 600));
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(-20, -30));
        await tester.pump(const Duration(milliseconds: 16));
      }
      // Finger travelled 160dp left: fractional page follows.
      expect(page(), greaterThan(0.1));
      expect(page(), lessThan(0.35));
      expect(find.byType(CurlingPage), findsWidgets);
      // No text selection was seeded by the corner long-press.
      expect(find.text('复制'), findsNothing);
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(-20, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(), 1, reason: 'progress past threshold completes');
      expect(tester.takeException(), isNull);
    });

    testWidgets('长按页角小拖慢放回弹，不翻页', (tester) async {
      await openReader(tester, 'curl-corner-revert', paragraphsPerChapter: 40);
      double page() =>
          tester.widget<PageView>(find.byType(PageView)).controller!.page!;
      final gesture = await tester.startGesture(const Offset(370, 30));
      await tester.pump(const Duration(milliseconds: 600));
      for (var i = 0; i < 3; i++) {
        await gesture.moveBy(const Offset(-20, 10));
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(page(), greaterThan(0));
      expect(page(), lessThan(0.15));
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(), 0, reason: 'small slow drag springs back');
      expect(tester.takeException(), isNull);
    });

    testWidgets('边界滑动跨章跟手卷页：向前卷走、向后卷回', (tester) async {
      // Two-page chapters: a single-page chapter has zero
      // scroll extent, so the framework Scrollable ignores
      // drags entirely (shouldAcceptUserOffset) in every mode
      // and no boundary drag can start — tap crossing covers
      // that case above.
      await openReader(tester, 'curl-boundary', paragraphsPerChapter: 6);
      await tester.tapAt(const Offset(360, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(find.text('2/2'), findsWidgets, reason: 'at chapter last page');
      // Forward boundary swipe at the chapter edge: the edge
      // page curls under the finger (snapshot layer) while the
      // invisible base keeps the overscroll drag alive.
      var gesture = await tester.startGesture(const Offset(320, 420));
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(const Offset(-24, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(CurlingPage), findsWidgets, reason: '向前边界跟手卷页');
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(find.textContaining('标记2-0'), findsWidgets);
      // Backward boundary swipe unrolls the previous chapter.
      gesture = await tester.startGesture(const Offset(70, 420));
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(const Offset(24, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(CurlingPage), findsWidgets, reason: '向后边界跟手卷回');
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      // Lands on the previous chapter's last page.
      expect(find.textContaining('标记1-'), findsWidgets);
      expect(find.textContaining('标记2-'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('长按左上页角自由拖往回翻', (tester) async {
      await openReader(tester, 'curl-corner-back', paragraphsPerChapter: 40);
      double page() =>
          tester.widget<PageView>(find.byType(PageView)).controller!.page!;
      await tester.tapAt(const Offset(360, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(), 1);
      final gesture = await tester.startGesture(const Offset(20, 30));
      await tester.pump(const Duration(milliseconds: 600));
      for (var i = 0; i < 14; i++) {
        await gesture.moveBy(const Offset(20, 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(page(), lessThan(0.75));
      expect(page(), greaterThan(0.4));
      expect(find.byType(CurlingPage), findsWidgets);
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('长按页角拖过章界跨章卷页', (tester) async {
      await openReader(tester, 'curl-corner-cross', paragraphsPerChapter: 3);
      expect(find.textContaining('标记1-0'), findsWidgets);
      final gesture = await tester.startGesture(const Offset(370, 820));
      await tester.pump(const Duration(milliseconds: 600));
      for (var i = 0; i < 13; i++) {
        await gesture.moveBy(const Offset(-20, -10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      // Boundary curl under the finger before release.
      expect(find.byType(CurlingPage), findsWidgets);
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(find.textContaining('标记2-0'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}
