// 1.0.31 截图三问题治本：
// 1) 蓝标题块白字上半被裁：行盒按字形全高（face 自然
//    ascent+descent）下限 + 色带变化时标题条自带上下 padding。
// 2) 边框底部没闭合：跨页盒在页尾/页首闭合（方角），滚动
//    拼接不闭合。
// 3) 段距过大：相邻 margin 折叠取 max、CSS 已声明时阅读器
//    不再叠加自有间距、容器 vertical margin 不被后代继承。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/core/app_theme.dart';

void main() {
  final styles = ReaderStyles(
    settings: const ReaderSettings(),
    palette: readingPalettes.first,
    fontFamilies: const {},
  );
  final em = styles.settings.fontSize;
  const border = 0xFF2E6DA4;

  test('缓存 v6 + 滚动拼接不闭合结构', () {
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src, contains("'layout-v15-exact-gap'"));
    expect(src, contains("'pagination_cache_v11'"));
    expect(src, contains('closeBoxAtPageEdges: !splice'));
  });

  group('蓝标题字形全高 + 色带 padding (1)', () {
    test('行高下限 = 字形全高，紧 CSS line-height 不裁字', () {
      final natural = ReaderStyles.naturalLineHeightRatio(
        const TextStyle(fontSize: 20),
      );
      expect(natural, greaterThanOrEqualTo(1.0));
      expect(
        ReaderStyles.glyphSafeLineHeight(const TextStyle(fontSize: 20), 0.8),
        greaterThanOrEqualTo(natural),
      );
      const tight = ContentBlock.paragraph('代表团', lineHeight: 0.8);
      expect(
        styles.styleFor(tight).height,
        greaterThanOrEqualTo(natural),
        reason: 'CSS 0.8 行高被字形全高下限抬起',
      );
      final pages = paginateBlocks(
        blocks: const [tight],
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
      );
      expect(
        pages.first.fragments.first.height,
        greaterThanOrEqualTo(em * natural - 0.6),
        reason: '标题块高度按字形全高算',
      );
    });

    test('色带变化：蓝标题条自带上下 padding，不贴边', () {
      ContentBlock white(String t) => ContentBlock.paragraph(
        t,
        backgroundArgb: 0xFFFFFFFF,
        borderColorArgb: border,
        boxBorderWidthEm: 0.08,
        marginHorizontalEm: 0.5,
      );
      const title = ContentBlock.paragraph(
        '代表团',
        backgroundArgb: 0xFF2E6DA4,
        colorArgb: 0xFFFFFFFF,
        borderColorArgb: border,
        boxBorderWidthEm: 0.08,
        marginHorizontalEm: 0.5,
        lineHeight: 0.8,
        fontScale: 1.4,
      );
      final pages = paginateBlocks(
        blocks: [white('探索小队。'), title, white('经营劳务中介公司')],
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
        chapterTitle: '第一章',
      );
      final frags = pages.first.fragments;
      final t = frags.firstWhere((f) => f.blockIndex == 1);
      final after = frags.firstWhere((f) => f.blockIndex == 2);
      expect(t.boxTop, isTrue, reason: '蓝带起点带上 padding');
      expect(t.boxBottom, isTrue, reason: '蓝带终点带下 padding');
      expect(after.boxTop, isTrue, reason: '蓝带后正文带自有上 padding');
      final padTop = styles.boxPaddingTop(title);
      final padBottom = styles.boxPaddingBottom(title);
      expect(padTop, greaterThanOrEqualTo(em * 0.8));
      expect(
        t.height,
        greaterThanOrEqualTo(padTop + padBottom + em * 1.4 - 0.6),
        reason: '标题条高度 = 上下 padding + 字形全高行',
      );
    });
  });

  group('段距折叠 (3)', () {
    test('CSS margin 相邻折叠取 max，阅读器不叠加', () {
      const a = ContentBlock.heading(
        '领头',
        borderColorArgb: border,
        spaceAfterEm: 0.5,
      );
      const b = ContentBlock.heading(
        '成员',
        borderColorArgb: border,
        spaceBeforeEm: 0.5,
      );
      // Old: 0.5+0.72 + 0.5+0.95 = 2.67em. CSS: max = 0.5em.
      expect(styles.gapBetween(a, b), closeTo(em * 0.5, 0.01));
      final pages = paginateBlocks(
        blocks: const [a, b],
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
      );
      final frags = pages.first.fragments;
      expect(frags[0].trailingGap, 0, reason: '段距只由后段 leading 携带');
      expect(frags[1].leadingGap, closeTo(em * 0.5, 0.01));
    });

    test('无 CSS 时同盒标题间距收至 0.45em，盒外取 max 不求和', () {
      const a = ContentBlock.heading('领头', borderColorArgb: border);
      const b = ContentBlock.heading('成员', borderColorArgb: border);
      expect(styles.gapBetween(a, b), closeTo(em * 0.45, 0.01));
      const para = ContentBlock.paragraph('正文段落。');
      const head = ContentBlock.heading('标题');
      // Baseline grid (1.0.32): plain-flow gaps snap to whole
      // lines (0.95em=18.05 -> one 36dp line; 0.72em=13.68 ->
      // 0, heading fragment grid slack carries the separation).
      // Same-box gap above stays the book's 0.45em (exempt).
      expect(styles.gapBetween(para, head), closeTo(36, 0.01));
      expect(styles.gapBetween(head, para), closeTo(0, 0.01));
    });

    test('容器 vertical margin 不被后代继承，自身/直属保留', () {
      final blocks = _blocksOf(
        '<div style="margin:2em 0"><p>甲</p><p>乙</p></div>'
        '<p style="margin:1em 0">丙</p>'
        '<div style="margin:1.5em 0">直属</div>',
      );
      ContentBlock byText(String t) =>
          blocks.firstWhere((b) => b.text.contains(t));
      expect(byText('甲').spaceBeforeEm, isNull);
      expect(byText('甲').spaceAfterEm, isNull);
      expect(byText('乙').spaceBeforeEm, isNull);
      expect(byText('丙').spaceBeforeEm, closeTo(1, 0.001));
      expect(byText('直属').spaceBeforeEm, closeTo(1.5, 0.001));
    });
  });

  group('边框页尾闭合 (2)', () {
    late AppDatabase db;
    late LibraryRepository repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() async => db.close());

    testWidgets('跨页盒第一页底边闭合（方角），不敞口', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      ContentBlock boxed(String t) => ContentBlock.paragraph(
        t,
        borderColorArgb: border,
        boxBorderWidthEm: 0.08,
        marginHorizontalEm: 0.5,
        borderStyle: 'solid',
      );
      await tester.runAsync(() async {
        await repo.setSetting(
          'reader_settings',
          const ReaderSettings(pageTurnMode: PageTurnMode.slide).encode(),
        );
        await repo.insertParsedBook(
          ParsedBook(
            id: 'box-close-1031',
            title: '边框闭合书',
            author: '作者',
            format: 'epub',
            fileName: 'test.epub',
            chapters: [
              ParsedChapter(
                title: '第一章',
                blocks: [
                  for (var i = 0; i < 60; i++)
                    boxed(
                      '盒内段落$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                      '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。',
                    ),
                ],
              ),
            ],
          ),
        );
      });
      final book = await repo.getBook('box-close-1031');
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      var closed = 0;
      for (final element in find.byType(CustomPaint).evaluate()) {
        final widget = element.widget as CustomPaint;
        final painter = widget.foregroundPainter;
        if (painter == null) continue;
        final dynamic d = painter;
        try {
          if (d.visualBottom == true && d.roundBottom == false) closed++;
        } catch (_) {
          // Not a box border painter.
        }
      }
      expect(
        closed,
        greaterThanOrEqualTo(1),
        reason: '页尾闭合底边存在（visualBottom 且方角）',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('跨页盒页尾闭合是真实像素，不仅存在 painter', (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final key = GlobalKey();
      await tester.runAsync(() async {
        await repo.setSetting(
          'reader_settings',
          const ReaderSettings(pageTurnMode: PageTurnMode.slide).encode(),
        );
        await repo.insertParsedBook(
          ParsedBook(
            id: 'box-close-pixel-1031',
            title: '边框闭合像素书',
            author: '作者',
            format: 'epub',
            fileName: 'test.epub',
            chapters: [
              ParsedChapter(
                title: '第一章',
                blocks: [for (var i = 0; i < 120; i++) _clippedBox(i)],
              ),
            ],
          ),
        );
      });
      final book = await repo.getBook('box-close-pixel-1031');
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: RepaintBoundary(
            key: key,
            child: ReaderScreen(book: book!, repository: repo),
          ),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final closedFinder = find.byWidgetPredicate((widget) {
        if (widget is! CustomPaint) return false;
        final dynamic painter = widget.foregroundPainter;
        if (painter == null) return false;
        try {
          return painter.visualBottom == true && painter.roundBottom == false;
        } catch (_) {
          return false;
        }
      });
      final pageView = tester.widget<PageView>(find.byType(PageView).first);
      final total = pageView.childrenDelegate.estimatedChildCount ?? 0;
      var visible = 0;
      var closedPages = 0;
      var visibleClosedPages = 0;
      for (var p = 0; p < total; p++) {
        pageView.controller!.jumpToPage(p);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final closed = closedFinder.evaluate().toList();
        final sample = await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          return (image, data!);
        });
        final image = sample!.$1;
        final data = sample.$2;
        int pixel(int x, int y) {
          final i = (y * image.width + x) * 4;
          return (data.getUint8(i) << 16) |
              (data.getUint8(i + 1) << 8) |
              data.getUint8(i + 2);
        }

        if (closed.isNotEmpty) closedPages++;
        var pageVisible = 0;
        for (final element in closed) {
          // Regression guard for the real failing pages: the local flow
          // Stack is only as tall as the used text, while a page-edge
          // closing stroke may extend into the remaining white space.
          // Reverting to the default Clip.hardEdge clips that stroke. The
          // synthetic layout below fills pages almost exactly, so the pixel
          // presence alone cannot see the bug; assert the clip explicitly.
          final flowStack = element.findAncestorWidgetOfExactType<Stack>();
          expect(
            flowStack?.clipBehavior,
            Clip.none,
            reason: '跨页盒的页尾闭合线必须能画到 flow 高度之外',
          );
          final box = element.renderObject! as RenderBox;
          final rect = box.localToGlobal(Offset.zero) & box.size;
          final x = rect.center.dx.round().clamp(0, image.width - 1);
          for (var dy = 1; dy <= 3; dy++) {
            final y = rect.bottom.round() - dy;
            if (y <= 0 || y >= image.height) continue;
            final c = pixel(x, y);
            // border is 0xFF2E6DA4; allow antialias / palette adaptation.
            final r = (c >> 16) & 0xff, g = (c >> 8) & 0xff, b = c & 0xff;
            if (b > r + 20 && b > g + 10) pageVisible++;
          }
        }
        visible += pageVisible;
        if (closed.isNotEmpty && pageVisible > 0) visibleClosedPages++;
      }
      expect(closedPages, greaterThan(1));
      expect(
        visible,
        greaterThan(0),
        reason: '页尾闭合的蓝线必须落在 RepaintBoundary 的最终像素里',
      );
      expect(
        visibleClosedPages,
        closedPages,
        reason: '每个跨页彩框的页尾闭合边都必须真实可见，不能只存在 painter 对象',
      );
    });
  });
}

/// 模拟《废土OL》的角色彩框：相同组号的相邻段落共用一个圆角双线框；
/// 段落长度不一，让某些页在框中途断开。此合成布局的页尾很接近
/// flow 高度，像素带本身也能在旧裁剪下出现；旧裁剪会吞掉真实书较
/// 多留白页的底边，因此该测试同时检查底层 Stack 的 clipBehavior。
ContentBlock _clippedBox(int i) {
  final n = [36, 54, 70, 105, 42, 60, 82, 48, 93, 30][(i + 3) % 10];
  var txt = '盒内段落$i。';
  while (txt.length < n) {
    txt += '茉莉在窗边慢慢翻着旧书纸页间有淡淡的香气窗外的雨声一阵一阵像谁在远处轻轻敲着门。';
  }
  return ContentBlock.paragraph(
    txt,
    borderColorArgb: 0xFF346C9C,
    borderStyle: 'double',
    boxBorderWidthEm: 0.1875,
    boxRadiusEm: 0.9375,
    marginTopEm: 1,
    marginBottomEm: 1,
    boxGroupId: i ~/ 4,
  );
}

List<ContentBlock> _blocksOf(String body) {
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
  add(
    'OEBPS/content.opf',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
        'unique-identifier="book-id">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:identifier id="book-id">urn:uuid:fix-1031</dc:identifier>'
        '<dc:title>测试书</dc:title><dc:creator>测试</dc:creator>'
        '<dc:language>zh-CN</dc:language></metadata>'
        '<manifest>'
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
    fileName: 'fix1031.epub',
    fileHash: 'fix1031-hash',
  );
  return book.chapters.expand((c) => c.blocks).toList();
}
