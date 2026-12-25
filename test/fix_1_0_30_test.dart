// 1.0.30 两份诊断治本：
// A 连翻：角抓认领指针（320-350ms 窗双翻）、跨章信用不相对化
//   （gate 基准 desiredTarget、drain 跨章只留最新、任意长度
//   >900ms TTL 且等待循环内 prune）、切换原子化（bump
//   navGeneration/离开滚动吸附整数页/post-frame 清 observed/
//   清 boundary/longPress/samples、drain 丢唤醒交接）、滚动
//   开菜单停 ballistic + 顶底带 IgnorePointer。
// B 边框：overlay 不切 run、absolute 实底标题降级流内、
//   position/float 不继承、solid 实线（原走 6/4 虚线）。
// C 插桩：moli.turn/moli.box developer.log + 环形缓冲可导出。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/page_turn_intent.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/diagnostic_log.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';

void main() {
  test('版本升至 1.1.0+110 且标签/README/缓存 v6 同步', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: 1.1.0+110'),
    );
    expect(MoliAppInfo.versionLabel, '1.1.0');
    expect(File('README.md').readAsStringSync(), contains('当前版本：1.1.0'));
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src, contains("'layout-v12'"));
    expect(src, contains("'pagination_cache_v11'"));
  });

  test('源码结构：认领指针/跨章只留最新/TTL/切换原子/实线/插桩', () {
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    // A1 corner claim checked by the raw-tap layer.
    expect(src, contains('_cornerClaimedPointerId = _activePointerId'));
    expect(src, contains('rawTapSuppressedCorner'));
    // A2 drain: cross-chapter drop + prune inside wait loop.
    expect(src, contains('queueCrossChapterDrop'));
    expect(src, contains('Prune INSIDE the wait'));
    // A3 atomic switch.
    expect(src, contains('_navGeneration++'));
    expect(src, contains('Leaving scroll mode'));
    expect(src, contains('_drainWakeRequested = true'));
    // A4 bands paint-only.
    expect(src, contains('IgnorePointer(\n                child: ColoredBox'));
    // B1 overlay never cuts a run. 1.0.33 supersede: the bare
    // continue grew a title-overlay tracker (crossedTitleOverlay)
    // so a new source box after a pill flushes its own frame;
    // overlay still skips without flushing the run.
    expect(src, contains('crossedTitleOverlay = true;'));
    expect(src, contains('!(fragment.boxTop && crossedTitleOverlay)'));
    // B4 solid is not dashed.
    expect(src, contains("style != 'dashed' && style != 'dotted'"));
    // C instrumentation.
    expect(src, contains("MoliDiagRing.log('moli.turn'"));
    expect(src, contains("MoliDiagRing.log('moli.box'"));
    final gate = File('lib/features/reader/page_turn_intent.dart')
        .readAsStringSync();
    expect(gate, contains('_desiredTarget ?? pendingTarget ?? settledPage'));
    final parser = File('lib/import/epub_parser.dart').readAsStringSync();
    expect(parser, contains('position/float are NOT inherited'));
  });

  group('gate 跨章信用基准 (A2)', () {
    test('等待期多次 submit 目标递增，不再同目标被相对化展开', () {
      final gate = PageTurnIntentGate();
      // Chapter fetch in flight: pending null, settled stays 5.
      final targets = [
        for (var i = 0; i < 3; i++)
          gate
              .submit(
                intentId: 100 + i,
                direction: 1,
                settledPage: 5,
                pendingTarget: null,
                totalPages: 6,
                hasBacklog: true,
              )
              .target,
      ];
      expect(targets, [6, 7, 8], reason: 'desiredTarget 为基准，目标递增');
      expect(gate.desiredTarget, 8);
      // Duplicate delivery still idempotent.
      final dup = gate.submit(
        intentId: 100,
        direction: 1,
        settledPage: 5,
        pendingTarget: null,
        totalPages: 6,
      );
      expect(dup.accepted, isFalse);
      // Credits dropped/expired: desired forgotten, next intent
      // bases on the settled (landing) page again.
      gate.clearDesiredTarget();
      final next = gate.submit(
        intentId: 200,
        direction: 1,
        settledPage: 0,
        pendingTarget: null,
        totalPages: 6,
      );
      expect(next.target, 1);
    });
  });

  group('边框分页 (B1/B2)', () {
    final styles = ReaderStyles(
      settings: const ReaderSettings(),
      palette: readingPalettes.first,
      fontFamilies: const {},
    );
    const border = 0xFF2E6DA4;
    ContentBlock boxed(String text) => ContentBlock.paragraph(
      text,
      borderColorArgb: border,
      boxBorderWidthEm: 0.08,
      marginHorizontalEm: 0.5,
    );

    test('overlay 夹在同盒段落间：分页判续接、run 不被切（结构）', () {
      const overlay = ContentBlock.paragraph(
        '装饰',
        borderColorArgb: border,
        boxBorderWidthEm: 0.08,
        marginHorizontalEm: 0.5,
        positionMode: 'absolute',
        posTop: 0.5,
        posLeft: 0.1,
      );
      final pages = paginateBlocks(
        blocks: [boxed('甲段文字。'), overlay, boxed('乙段文字。')],
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
        chapterTitle: '第一章',
      );
      final frags = pages.first.fragments;
      final a = frags.firstWhere((f) => f.blockIndex == 0);
      final o = frags.firstWhere((f) => f.blockIndex == 1);
      final b = frags.firstWhere((f) => f.blockIndex == 2);
      expect(o.isOverlay, isTrue);
      // Pagination judges one continuing box across the overlay;
      // the renderer must therefore not flush the run at it
      // (asserted structurally above + ring trace in widget test).
      expect(a.boxBottom, isFalse);
      expect(b.boxTop, isFalse);
    });

    test('absolute 蓝标题药丸保持 overlay（原书CSS，1.0.31）', () {
      const title = ContentBlock.paragraph(
        '蓝底标题',
        backgroundArgb: 0xFF2255AA,
        borderColorArgb: border,
        boxBorderWidthEm: 0.08,
        marginHorizontalEm: 0.5,
        positionMode: 'absolute',
        posTop: 0,
        posLeft: 0.08,
      );
      final pages = paginateBlocks(
        blocks: [boxed('甲段文字。'), title, boxed('乙段文字。')],
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
        chapterTitle: '第一章',
      );
      final t = pages.first.fragments.firstWhere((f) => f.blockIndex == 1);
      expect(t.isOverlay, isTrue, reason: '小药丸压顶边，非全宽蓝条');
      expect(t.visualWidthFraction, lessThan(0.62), reason: '宽度随字');
    });

    test('普通 absolute 注释仍是 overlay（不误伤）', () {
      const note = ContentBlock.paragraph(
        '批注',
        positionMode: 'absolute',
        posTop: 0,
        posLeft: 0.1,
      );
      final pages = paginateBlocks(
        blocks: [boxed('甲段文字。'), note, boxed('乙段文字。')],
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
        chapterTitle: '第一章',
      );
      final n = pages.first.fragments.firstWhere((f) => f.blockIndex == 1);
      expect(n.isOverlay, isTrue);
    });
  });

  group('解析 position/float 不继承 (B3)', () {
    List<ContentBlock> blocksOf(String body, {String css = ''}) {
      final archive = Archive();
      void add(String path, String content) {
        archive.add(
          ArchiveFile.bytes(path, Uint8List.fromList(utf8.encode(content))),
        );
      }

      add('mimetype', 'application/epub+zip');
      add(
        'META-INF/container.xml',
        '<?xml version="1.0"?><container version="1.0" '
            'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
            '<rootfiles><rootfile full-path="OEBPS/content.opf" '
            'media-type="application/oebps-package+xml"/></rootfiles></container>',
      );
      add('OEBPS/style.css', css);
      add(
        'OEBPS/content.opf',
        '<?xml version="1.0" encoding="UTF-8"?>'
            '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
            'unique-identifier="book-id">'
            '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
            '<dc:identifier id="book-id">urn:uuid:layout-1030</dc:identifier>'
            '<dc:title>测试书</dc:title><dc:creator>测试</dc:creator>'
            '<dc:language>zh-CN</dc:language></metadata>'
            '<manifest>'
            '<item id="css" href="style.css" media-type="text/css"/>'
            '<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>'
            '</manifest><spine><itemref idref="ch1"/></spine></package>',
      );
      add(
        'OEBPS/ch1.xhtml',
        '<?xml version="1.0" encoding="utf-8"?>'
            '<html xmlns="http://www.w3.org/1999/xhtml">'
            '<head><title>第一章</title></head>'
            '<body>$body</body></html>',
      );
      final book = EpubParser.parse(
        bytes: ZipEncoder().encodeBytes(archive),
        fileName: 'layout.epub',
        fileHash: 'layout-hash',
      );
      return book.chapters.expand((c) => c.blocks).toList();
    }

    test('absolute 不继承；float 仅由单内容块容器承接，多后代不逐个继承', () {
      final blocks = blocksOf(
        '<div class="abs"><p>甲</p><p>乙</p></div>'
        '<p class="abs">丙</p>'
        '<div class="fl"><p>丁</p></div>'
        '<div class="flmulti"><p>戊</p><p>己</p></div>',
        css:
            '.abs { position: absolute; top: 5%; }'
            '.fl { float: left; }'
            '.flmulti { float: right; }',
      );
      ContentBlock byText(String t) =>
          blocks.firstWhere((b) => b.text.contains(t));
      expect(byText('甲').positionMode, isNull);
      expect(byText('乙').positionMode, isNull);
      expect(byText('丙').positionMode, 'absolute');
      expect(byText('丙').posTop, closeTo(0.05, 1e-9));
      // float is still not inherited by descendants. A one-block container
      // is itself that block in our flattened model, so it adopts the float;
      // two blocks inside a floated wrapper are NOT turned into two floats.
      expect(byText('丁').floatSide, 'left');
      expect(byText('戊').floatSide, isNull);
      expect(byText('己').floatSide, isNull);
    });
  });

  test('诊断环形缓冲：上限/去重/可导出 (C)', () {
    MoliDiagRing.clearForTest();
    for (var i = 0; i < 250; i++) {
      MoliDiagRing.log('moli.turn', 'submitIntent', {'i': i});
    }
    expect(MoliDiagRing.length, MoliDiagRing.capacity);
    MoliDiagRing.log('moli.turn', 'submitIntent', {'i': 249});
    expect(MoliDiagRing.length, MoliDiagRing.capacity, reason: '连续重复丢弃');
    final dump = MoliDiagRing.export();
    expect(dump, contains('moli.turn submitIntent i=249'));
    expect(dump, isNot(contains('i=0 ')), reason: '最旧已淘汰');
    MoliDiagRing.clearForTest();
  });

  group('阅读器集成 (1.0.30)', () {
    late AppDatabase db;
    late LibraryRepository repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() async => db.close());

    Future<void> openReader(
      WidgetTester tester,
      String id, {
      PageTurnMode mode = PageTurnMode.simulation,
      List<ContentBlock>? blocks,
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
            format: 'epub',
            fileName: 'test.epub',
            chapters: [
              for (var c = 0; c < 2; c++)
                ParsedChapter(
                  title: '第${c + 1}章',
                  blocks:
                      blocks ??
                      [
                        for (var i = 0; i < paragraphs; i++)
                          ContentBlock.paragraph(
                            '标记$c-$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                            '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
                            '又忍不住再读一遍，心里想着明天要去的地方和要见的人。',
                          ),
                      ],
                ),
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

    testWidgets('角区按住 335ms 松手只走角拖一条路，不双翻 (A1)', (tester) async {
      await openReader(tester, 'corner-held-335');
      expect(page(tester), 0);
      // 320ms grab deadline < held 335ms < 350ms raw-tap limit:
      // the exact double-turn window. Corner release springs
      // back (progress ~0.02); the raw tap must be suppressed,
      // so the reader stays on page 0 instead of turning to 1.
      final gesture = await tester.startGesture(const Offset(370, 820));
      await tester.pump(const Duration(milliseconds: 335));
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(tester), 0, reason: '一次按压至多一页，此处回弹零页');
      await tester.pump(const Duration(seconds: 1));
      expect(page(tester), 0, reason: '无延迟兑现的第二页');
      expect(tester.takeException(), isNull);
    });

    testWidgets('overlay 夹段渲染 run 跨 overlay 一整框 (B1 插桩证据)', (tester) async {
      const border = 0xFF2E6DA4;
      ContentBlock boxed(String text) => ContentBlock.paragraph(
        text,
        borderColorArgb: border,
        boxBorderWidthEm: 0.08,
        marginHorizontalEm: 0.5,
        borderStyle: 'solid',
      );
      MoliDiagRing.clearForTest();
      await openReader(
        tester,
        'box-overlay-run',
        mode: PageTurnMode.slide,
        blocks: [
          boxed('甲段文字，杀神夺命。'),
          const ContentBlock.paragraph(
            '装饰',
            borderColorArgb: border,
            boxBorderWidthEm: 0.08,
            marginHorizontalEm: 0.5,
            positionMode: 'absolute',
            posTop: 0.5,
            posLeft: 0.1,
          ),
          boxed('乙段文字，以不怕死。'),
          for (var i = 0; i < 30; i++)
            ContentBlock.paragraph('后续段落$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气。'),
        ],
      );
      final dump = MoliDiagRing.export();
      // One run spanning fragments 0..2 (overlay at 1 skipped,
      // not flushed): start=0 last=2 with closed top/bottom.
      expect(
        dump,
        contains('moli.box run start=0 last=2'),
        reason: 'run 跨 overlay 不断框\n$dump',
      );
      expect(dump, contains('style=solid'));
      expect(tester.takeException(), isNull);
      MoliDiagRing.clearForTest();
    });

    testWidgets('滚动分数页切到滑动吸附整数页 (A3)', (tester) async {
      await openReader(
        tester,
        'scroll-fraction-switch',
        mode: PageTurnMode.vertical,
      );
      tester.view.physicalSize = const Size(390, 1600);
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      // Rest at a fractional offset (scroll design on device:
      // the spliced viewportFraction rests between pages; a
      // synthetic drag just snaps back under PageScrollPhysics,
      // so place the pixels directly).
      final controller = tester
          .widget<PageView>(find.byType(PageView))
          .controller!;
      final position = controller.position;
      // ignore: deprecated_member_use
      position.jumpToWithoutSettling(
        position.viewportDimension * controller.viewportFraction * 0.6,
      );
      await tester.pump(const Duration(milliseconds: 40));
      final fractional = page(tester);
      expect(
        (fractional - fractional.roundToDouble()).abs(),
        greaterThan(0.01),
        reason: '滚动静止在分数页（前置条件）page=$fractional',
      );
      // Open menu -> interface panel -> slide.
      await tester.tapAt(const Offset(195, 800));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      await tester.tap(find.text('界面'));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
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
      await tester.tap(find.text('滑动').last);
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      await tester.tapAt(const Offset(195, 60));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      final after = page(tester);
      expect(
        (after - after.roundToDouble()).abs(),
        lessThan(0.01),
        reason: '离开滚动吸附整数页，中心点击不再误翻 page=$after',
      );
      expect(tester.takeException(), isNull);
    });
  });
}
