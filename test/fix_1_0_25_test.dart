// 1.0.25: 长按页角自由拖真机失效修复。1.0.24 的抓取不在手势
// 竞技场里（被动 Listener + 480ms Timer，移动 >18dp 解除、靠选文
// 长按 500ms 赢场挡 PageView），真机手指漂移/提前拖即被 PageView
// 横拖抢走；合成测试纹丝不动按满 600ms 测不出。本文件模拟真机
// 失效路径：按住期间漂移、320ms 后就拖、角区外选文竞争、角区
// 快速滑动仍走普通翻页、点按不回归。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/image_viewer.dart';
import 'package:moli_reader/features/reader/page_curl.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

void main() {
  test('版本升至 1.1.0+110 且标签/README 同步', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: 1.1.0+110'),
    );
    expect(MoliAppInfo.versionLabel, '1.1.0');
    expect(File('README.md').readAsStringSync(), contains('当前版本：1.1.0'));
  });

  group('阅读器集成：长按抓角竞技场 (1.0.25)', () {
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
      PageTurnMode mode = PageTurnMode.simulation,
      int paragraphs = 40,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await repo.setSetting(
          'reader_settings',
          ReaderSettings(pageTurnMode: mode).encode(),
        );
        await repo.insertParsedBook(
          ParsedBook(
            id: id,
            title: '茉莉测试书',
            author: '作者',
            format: 'txt',
            fileName: 'test.txt',
            chapters: [
              chapter(1, '第一章 甲', paragraphs),
              chapter(2, '第二章 乙', paragraphs),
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

    double page(WidgetTester tester) =>
        tester.widget<PageView>(find.byType(PageView)).controller!.page!;

    testWidgets('按住角区期间漂移 28dp 仍抓角跟手（真机失效路径）', (tester) async {
      await openReader(tester, 'corner-drift');
      expect(page(tester), 0);
      final gesture = await tester.startGesture(const Offset(370, 820));
      // Real finger settling at the edge: drifts 28dp vertically
      // while holding. 1.0.24 disarmed its timer at >18dp and the
      // selection long-press rejected at the same slop, so the
      // grab died before it started.
      await tester.pump(const Duration(milliseconds: 120));
      await gesture.moveBy(const Offset(-4, -28));
      await tester.pump(const Duration(milliseconds: 300));
      // Grab landed: corner lifts slightly before any drag.
      expect(page(tester), greaterThan(0));
      expect(page(tester), lessThan(0.1));
      expect(find.byType(CurlingPage), findsWidgets);
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(-20, -20));
        await tester.pump(const Duration(milliseconds: 16));
      }
      // Curl mapping (travel / 2*width), not PageView swipe travel.
      expect(page(tester), greaterThan(0.1));
      expect(page(tester), lessThan(0.35));
      expect(find.text('复制'), findsNothing, reason: '角区长按不选文');
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(-20, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(tester), 1, reason: 'progress past threshold completes');
      expect(tester.takeException(), isNull);
    });

    testWidgets('按住 340ms 就开始拖也跟手（不等 480/500ms）', (tester) async {
      await openReader(tester, 'corner-early-drag');
      final gesture = await tester.startGesture(const Offset(370, 30));
      await tester.pump(const Duration(milliseconds: 340));
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(-20, 15));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(page(tester), greaterThan(0.1));
      expect(page(tester), lessThan(0.35), reason: '卷页映射而非滑动位移');
      expect(find.byType(CurlingPage), findsWidgets);
      expect(find.text('复制'), findsNothing);
      // Slow release below threshold springs back.
      await tester.pump(const Duration(milliseconds: 300));
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(tester), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('左上往回：漂移后拖拽跟手松手完成', (tester) async {
      await openReader(tester, 'corner-back-drift');
      await tester.tapAt(const Offset(360, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(tester), 1);
      final gesture = await tester.startGesture(const Offset(20, 30));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.moveBy(const Offset(6, 26));
      await tester.pump(const Duration(milliseconds: 300));
      for (var i = 0; i < 14; i++) {
        await gesture.moveBy(const Offset(20, 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(page(tester), lessThan(0.75));
      expect(page(tester), greaterThan(0.4));
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(tester), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('角区外长按选文不变（识别器不参赛）', (tester) async {
      await openReader(tester, 'corner-selection');
      await tester.longPressAt(const Offset(150, 320));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('复制'), findsOneWidget);
      expect(page(tester), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('角区快速滑动仍是普通翻页（PageView 赢场）', (tester) async {
      await openReader(tester, 'corner-swipe');
      final gesture = await tester.startGesture(const Offset(370, 820));
      // Immediate swipe: horizontal travel crosses slop long
      // before the 320ms grab deadline, so the PageView drag
      // owns it and the page travels the full swipe distance.
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(-20, 0));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(page(tester), greaterThan(0.35), reason: '滑动位移而非卷页映射');
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(find.text('复制'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    for (final mode in [PageTurnMode.slide, PageTurnMode.cover]) {
      testWidgets('$mode 跨章拖动位移 1:1 跟手（无衰减）', (tester) async {
        await openReader(
          tester,
          'boundary-map-$mode',
          mode: mode,
          paragraphs: 6,
        );
        await tester.tapAt(const Offset(360, 420));
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        expect(find.text('2/2'), findsWidgets, reason: 'at chapter last page');
        double footerDx() => tester.getTopLeft(find.text('2/2').first).dx;
        final gesture = await tester.startGesture(const Offset(320, 420));
        double? at100;
        double? at200;
        for (var i = 1; i <= 10; i++) {
          await gesture.moveBy(const Offset(-20, 0));
          await tester.pump(const Duration(milliseconds: 16));
          if (i == 5) at100 = footerDx();
          if (i == 10) at200 = footerDx();
        }
        // Finger travelled another 100dp: the departing page
        // (footer rides it in slide and cover-forward) travelled
        // exactly 100dp — no overscroll attenuation.
        expect(at100! - at200!, closeTo(100, 1));
        await gesture.up();
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        expect(find.textContaining('标记2-0'), findsWidgets);
        expect(tester.takeException(), isNull);
      });

      testWidgets('$mode 自然滑动速度跨章不回弹', (tester) async {
        await openReader(
          tester,
          'boundary-swipe-$mode',
          mode: mode,
          paragraphs: 6,
        );
        await tester.tapAt(const Offset(360, 420));
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        expect(find.text('2/2'), findsWidgets);
        // ~400px/s swipe, ~50dp displacement: turns a page
        // in-chapter, must cross the chapter too (old code
        // demanded 650px/s and sprang back).
        // Explicit event timestamps: test pointers default to
        // zero, which would read as zero release velocity.
        final gesture = await tester.startGesture(const Offset(320, 420));
        for (var i = 1; i <= 7; i++) {
          await gesture.moveBy(
            const Offset(-10, 0),
            timeStamp: Duration(seconds: 10, milliseconds: i * 25),
          );
          await tester.pump(const Duration(milliseconds: 25));
        }
        await gesture.up(
          timeStamp: const Duration(seconds: 10, milliseconds: 200),
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        expect(find.textContaining('标记2-0'), findsWidgets);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('连击打断接续：新点击立即接续下一页不排队不丢页', (tester) async {
      await openReader(tester, 'rapid-interrupt', mode: PageTurnMode.slide);
      await tester.tapAt(const Offset(360, 420));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(page(tester), greaterThan(0));
      expect(page(tester), lessThan(1), reason: '单次动画进行中');
      await tester.tapAt(const Offset(360, 420));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(360, 420));
      // Interrupt continuation: settles on page 3 at the rapid
      // 90ms/page pace for the remaining distance (1.0.29
      // duration scales with distance), not after queueing
      // each animation serially.
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(page(tester), 3);
      expect(tester.takeException(), isNull);
    });

    testWidgets('连击反向打断：不丢页回上一页', (tester) async {
      await openReader(tester, 'rapid-reverse', mode: PageTurnMode.slide);
      await tester.tapAt(const Offset(360, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(tester), 1);
      await tester.tapAt(const Offset(360, 420));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(30, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(tester), 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('滚动模式点中间呼出/关闭菜单不回正不跳', (tester) async {
      await openReader(tester, 'scroll-menu', mode: PageTurnMode.vertical);
      double pixels() => tester
          .widget<PageView>(find.byType(PageView))
          .controller!
          .position
          .pixels;
      final gesture = await tester.startGesture(const Offset(195, 500));
      for (var i = 0; i < 5; i++) {
        await gesture.moveBy(const Offset(0, -30));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      final before = pixels();
      expect(before, greaterThan(50), reason: '已滚到分数位置');
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 300));
      expect(pixels(), closeTo(before, 1), reason: '呼出菜单不回正');
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 300));
      expect(pixels(), closeTo(before, 1), reason: '关闭菜单不跳');
      expect(tester.takeException(), isNull);
    });

    Future<void> openImageReader(
      WidgetTester tester,
      String id, {
      PageTurnMode mode = PageTurnMode.slide,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
      );
      await tester.runAsync(() async {
        await repo.setSetting(
          'reader_settings',
          ReaderSettings(pageTurnMode: mode).encode(),
        );
        await repo.insertParsedBook(
          ParsedBook(
            id: id,
            title: '茉莉测试书',
            author: '作者',
            format: 'epub',
            fileName: 'test.epub',
            chapters: [
              ParsedChapter(
                title: '插图章',
                blocks: [
                  const ContentBlock.image(
                    0,
                    aspectRatio: 1,
                    imageCaption: '茉莉插图',
                  ),
                  ...chapter(1, '第一章 甲', 40).blocks,
                ],
              ),
            ],
            assets: [ParsedAsset(bytes: png, mimeType: 'image/png')],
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

    testWidgets('单击图片走九宫格翻页，不打开查看器', (tester) async {
      await openImageReader(tester, 'image-tap-turn');
      final image = find.bySemanticsLabel('图片，长按查看大图或保存');
      expect(image, findsWidgets);
      final centre = tester.getCenter(image.first);
      // Right-zone single tap on the plate turns the page.
      await tester.tapAt(Offset(360, centre.dy));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(find.byType(ReaderImageViewer), findsNothing);
      expect(page(tester), 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('长按图片弹菜单，保存图片走存图通道', (tester) async {
      await openImageReader(tester, 'image-save');
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.moli.reader/share'),
        (call) async {
          calls.add(call);
          return 'saved';
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/share'),
          null,
        ),
      );
      final image = find.bySemanticsLabel('图片，长按查看大图或保存');
      final centre = tester.getCenter(image.first);
      await tester.longPressAt(Offset(195, centre.dy));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(find.text('查看大图'), findsOneWidget);
      expect(find.text('保存图片'), findsOneWidget);
      expect(find.text('复制'), findsNothing, reason: '图片长按不选文');
      await tester.tap(find.text('保存图片'));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(calls, hasLength(1));
      expect(calls.single.method, 'saveImageToGallery');
      final args = calls.single.arguments as Map;
      expect(args['mimeType'], 'image/png');
      expect(args['name'], endsWith('.png'));
      expect((args['bytes'] as List).length, greaterThan(0));
      expect(find.text('图片已保存到相册'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('仿真角区图片长按：抓角优先于图片菜单', (tester) async {
      await openImageReader(
        tester,
        'image-corner',
        mode: PageTurnMode.simulation,
      );
      // Hold the top-right corner (image plate spans the top):
      // corner grab (320ms) wins, image menu (400ms) never opens,
      // and dragging curls the page.
      final gesture = await tester.startGesture(const Offset(370, 120));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('查看大图'), findsNothing);
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(-20, 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(page(tester), greaterThan(0.05));
      expect(find.byType(CurlingPage), findsWidgets);
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(tester.takeException(), isNull);
    });

    testWidgets('切换翻页方式后单点只翻一页（各模式）', (tester) async {
      await openReader(tester, 'mode-switch', mode: PageTurnMode.slide);
      // Tall viewport so the whole interface panel (incl.
      // 翻页动画 chips) is built without scrolling the sheet.
      tester.view.physicalSize = const Size(390, 1600);
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      Future<void> switchMode(String label) async {
        await tester.tapAt(const Offset(195, 800));
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        await tester.tap(find.text('界面'));
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        // Jump every vertical scrollable that is not the reader
        // PageView to its end so the panel builds 翻页动画 chips.
        for (final element in find.byType(Scrollable).evaluate()) {
          final state = (element as StatefulElement).state as ScrollableState;
          final position = state.position;
          if (position.axis == Axis.vertical &&
              position.maxScrollExtent > 0 &&
              position.viewportDimension < 1000) {
            position.jumpTo(position.maxScrollExtent);
          }
        }
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        expect(find.text('翻页动画'), findsOneWidget);
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        // Close sheet + menu: tap top area outside sheet, then
        // centre to close chrome if still up.
        await tester.tapAt(const Offset(195, 60));
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
      }

      var expected = 0;
      for (final label in ['覆盖', '仿真', '滚动', '滑动', '无动画']) {
        await switchMode(label);
        // Dismiss chrome if the sheet close left it up.
        if (find.byTooltip('界面与排版').evaluate().isNotEmpty) {
          await tester.tapAt(const Offset(195, 800));
          await tester.pumpAndSettle(const Duration(milliseconds: 40));
        }
        await tester.tapAt(const Offset(360, 800));
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        expected++;
        final footers = tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data ?? '')
            .where((t) => RegExp(r'^\d+/\d+$').hasMatch(t))
            .toList();
        expect(
          footers.first,
          startsWith('${expected + 1}/'),
          reason: '切到$label后单点只翻一页',
        );
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('角区点按翻页不回归', (tester) async {
      await openReader(tester, 'corner-tap');
      await tester.tapAt(const Offset(370, 820));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(tester), 1);
      await tester.tapAt(const Offset(20, 30));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(tester), 0);
      expect(tester.takeException(), isNull);
    });
  });
  group('跨章边界拖拽无阻尼 (1.0.25)', () {
    test('松手判定与章内一致：自然滑动速度即跨章', () {
      // Natural swipe release ~400px/s from 50dp: in-chapter
      // PageScrollPhysics turns (velocity >> tolerance); the
      // old 650px/s boundary threshold sprang back.
      expect(
        boundaryDragCommits(disp: 50, width: 390, outwardSpeed: 400),
        isTrue,
      );
      // At rest: 18% commits, below springs back.
      expect(
        boundaryDragCommits(disp: 80, width: 390, outwardSpeed: 0),
        isTrue,
      );
      expect(
        boundaryDragCommits(disp: 50, width: 390, outwardSpeed: 0),
        isFalse,
      );
      // Clear inward velocity springs back like in-chapter.
      expect(
        boundaryDragCommits(disp: 80, width: 390, outwardSpeed: -200),
        isFalse,
      );
      // Tiny displacement never commits on velocity alone.
      expect(
        boundaryDragCommits(disp: 10, width: 390, outwardSpeed: 2000),
        isFalse,
      );
    });
  });
}
