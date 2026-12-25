import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

import 'epub_layout_1021_test.dart' as base;

import 'package:moli_reader/widgets/book_cover.dart';

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

ReaderStyles _styles({
  bool dark = false,
  Map<String, String?> fonts = const {},
  int firstLineIndent = 2,
}) {
  return ReaderStyles(
    settings: ReaderSettings(firstLineIndent: firstLineIndent),
    // 1.0.10: 墨夜 ('ink') palette deleted; night reading palette
    // comes from the semantic dark colours via readerPaletteFor.
    palette: dark
        ? readerPaletteFor(
            settings: const ReaderSettings(paletteId: 'paper'),
            brightness: Brightness.dark,
            semantic: MoliSemanticColors.dark,
          )
        : readingPalettes.first,
    fontFamilies: fonts,
  );
}

List<TextSpan> _textSpans(InlineSpan span) {
  final out = <TextSpan>[];
  void visit(InlineSpan s) {
    if (s is TextSpan) {
      if (s.text != null && s.text!.isNotEmpty) out.add(s);
      s.children?.forEach(visit);
    }
  }

  visit(span);
  return out;
}

List<WidgetSpan> _widgetSpans(InlineSpan span) {
  final out = <WidgetSpan>[];
  void visit(InlineSpan s) {
    if (s is WidgetSpan) out.add(s);
    if (s is TextSpan) s.children?.forEach(visit);
  }

  visit(span);
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('rich span tree', () {
    test('span overrides land on the painted TextSpan tree', () {
      const text = '普通粗体斜体下划删除等宽大字链接字体字距';
      final block = ContentBlock.paragraph(
        text,
        spans: const [
          InlineSpanData(start: 2, end: 4, style: InlineStyle(bold: true)),
          InlineSpanData(start: 4, end: 6, style: InlineStyle(italic: true)),
          InlineSpanData(start: 6, end: 8, style: InlineStyle(underline: true)),
          InlineSpanData(
            start: 8,
            end: 10,
            style: InlineStyle(strikethrough: true),
          ),
          InlineSpanData(
            start: 10,
            end: 12,
            style: InlineStyle(monospace: true),
          ),
          InlineSpanData(
            start: 12,
            end: 14,
            style: InlineStyle(fontScale: 1.5, colorArgb: 0xFFCC0000),
          ),
          InlineSpanData(
            start: 14,
            end: 16,
            style: InlineStyle(
              linkHref: 'https://example.com',
              linkKind: 'external',
            ),
          ),
          InlineSpanData(
            start: 16,
            end: 18,
            style: InlineStyle(fontFamily: 'MyFont', letterSpacingEm: 0.2),
          ),
        ],
      );
      final styles = _styles(fonts: {'MyFont': 'RegisteredMyFont'});
      var tapped = 0;
      final built = styles.buildSpan(
        block,
        0,
        text.length,
        onLinkTap: (style, start, end) => tapped++,
      );
      addTearDown(built.disposeRecognizers);
      final spans = {for (final s in _textSpans(built.span)) s.text: s};
      expect(spans['粗体']!.style!.fontWeight, FontWeight.w700);
      expect(spans['斜体']!.style!.fontStyle, FontStyle.italic);
      expect(spans['下划']!.style!.decoration, TextDecoration.underline);
      expect(spans['删除']!.style!.decoration, TextDecoration.lineThrough);
      expect(spans['等宽']!.style!.fontFamily, 'monospace');
      expect(spans['大字']!.style!.fontSize, greaterThan(19));
      expect(spans['链接']!.recognizer, isNotNull);
      expect(spans['链接']!.style!.decoration, TextDecoration.underline);
      expect(spans['字体']!.style!.fontFamily, 'RegisteredMyFont');
      expect(spans['字体']!.style!.letterSpacing, greaterThan(1));
      // Plain text is preserved verbatim (plus the indent prefix).
      expect(built.plainText.endsWith(text), isTrue);
      expect(tapped, 0);
    });

    test('failed embedded family degrades to the reader font', () {
      const block = ContentBlock.paragraph(
        '内嵌字体',
        fontFamily: 'BadFont',
        spans: [
          InlineSpanData(
            start: 0,
            end: 2,
            style: InlineStyle(fontFamily: 'BadFont'),
          ),
        ],
      );
      final styles = _styles(fonts: {'BadFont': null});
      expect(styles.styleFor(block).fontFamily, 'Noto Serif SC');
      final built = styles.buildSpan(block, 0, 4);
      expect(_textSpans(built.span).first.style!.fontFamily, 'Noto Serif SC');
    });

    test('sub/superscript and ruby become widget runs with offset mapping', () {
      const text = '水H2O与汉字注音';
      final block = ContentBlock.paragraph(
        text,
        firstLineIndentEm: 0,
        spans: const [
          InlineSpanData(
            start: 2,
            end: 3,
            style: InlineStyle(baselineShift: -1),
          ),
          InlineSpanData(
            start: 5,
            end: 7,
            style: InlineStyle(rubyText: 'hàn zì'),
          ),
        ],
      );
      final built = _styles(firstLineIndent: 0)
          .buildSpan(block, 0, text.length);
      expect(_widgetSpans(built.span), hasLength(2));
      // Display collapses each widget run to one placeholder; mapping
      // returns block offsets so pagination anchors stay exact.
      expect(built.plainLength, text.length - 1);
      expect(built.textOffsetForDisplay(built.plainLength), text.length);
      expect(built.textOffsetForDisplay(0), 0);
    });

    test('fragment span clipping keeps only the page range styles', () {
      final text = '甲' * 30;
      final block = ContentBlock.paragraph(
        text,
        firstLineIndentEm: 0,
        spans: const [
          InlineSpanData(
            start: 5,
            end: 25,
            style: InlineStyle(bold: true, colorArgb: 0xFF006600),
          ),
        ],
      );
      final built = _styles().buildSpan(block, 10, 20);
      expect(built.plainText, '甲' * 10);
      final spans = _textSpans(built.span);
      expect(spans.single.style!.fontWeight, FontWeight.w700);
    });

    test('dark palette adapts foreground, box pair and highlight', () {
      final dark = _styles(dark: true);
      const blackOnDark = ContentBlock.paragraph('黑字', colorArgb: 0xFF000000);
      expect(
        argbContrastRatio(
          argbOfColor(dark.styleFor(blackOnDark).color!),
          dark.pageBackgroundArgb,
        ),
        greaterThanOrEqualTo(4.4),
      );
      const whiteBox = ContentBlock.paragraph(
        '白框',
        backgroundArgb: 0xFFFFFFFF,
        colorArgb: 0xFF111111,
      );
      final boxBg = dark.adaptedBoxBackgroundArgb(whiteBox)!;
      expect(argbLuminance(boxBg), lessThan(0.25));
      expect(
        argbContrastRatio(argbOfColor(dark.styleFor(whiteBox).color!), boxBg),
        greaterThanOrEqualTo(4.4),
      );
      const highlighted = ContentBlock.paragraph(
        '高亮文字',
        firstLineIndentEm: 0,
        spans: [
          InlineSpanData(
            start: 0,
            end: 2,
            style: InlineStyle(backgroundArgb: 0xFFFFFF00),
          ),
        ],
      );
      final span = _textSpans(dark.buildSpan(highlighted, 0, 4).span).first;
      expect(
        argbContrastRatio(
          argbOfColor(span.style!.color!),
          argbOfColor(span.style!.backgroundColor!),
        ),
        greaterThanOrEqualTo(4.4),
      );
      // Light palette keeps an intentional accent colour verbatim.
      const accent = ContentBlock.paragraph('红字', colorArgb: 0xFFCC0000);
      expect(argbOfColor(_styles().styleFor(accent).color!), 0xFFCC0000);
    });

    test('align, indent and line-height hints are resolved and clamped', () {
      final styles = _styles();
      const centered = ContentBlock.paragraph(
        '居中',
        align: ContentTextAlign.center,
        firstLineIndentEm: 2,
        lineHeight: 9,
      );
      expect(styles.alignFor(centered), TextAlign.center);
      // 1.0.33 supersede: plain-flow line box is normalised to
      // whole grid lines — declared line-height no longer sets
      // the box (末行同底边定版), so height x fontSize is exactly
      // one grid line (36dp at 19x1.9), not the clamped 2.5.
      // Boxed interiors keep book geometry: declared 9 still
      // clamps to 2.5 there.
      expect(
        styles.styleFor(centered).height! * styles.styleFor(centered).fontSize!,
        closeTo(styles.lineUnit, 0.01),
      );
      const boxed = ContentBlock.paragraph(
        '盒内',
        lineHeight: 9,
        backgroundArgb: 0xFFEEEEEE,
      );
      expect(styles.styleFor(boxed).height, 2.5);
      // Centred lines get no first-line indent.
      expect(styles.buildSpan(centered, 0, 2).plainText, '居中');
      const indented = ContentBlock.paragraph('缩进', firstLineIndentEm: 1.5);
      expect(styles.buildSpan(indented, 0, 2).plainText, '\uFFFC缩进');
      // A book's explicit text-indent:0 no longer removes the reader's
      // body-paragraph indent: the first line always gets one measured gap.
      const sourceZero = ContentBlock.paragraph(
        '显式零',
        firstLineIndentEm: 0,
        align: ContentTextAlign.justify,
      );
      expect(styles.buildSpan(sourceZero, 0, 3).plainText, '\uFFFC显式零');
      const rtl = ContentBlock.paragraph(
        'مرحبا',
        rtl: true,
        verticalText: true,
      );
      expect(styles.directionFor(rtl), TextDirection.rtl);
    });
  });

  group('rich pagination', () {
    test('long rich paragraph loses no characters and anchors round-trip', () {
      final text = '春日读书，字句在纸页上安静地铺开。' * 120;
      final block = ContentBlock.paragraph(
        text,
        backgroundArgb: 0xFFF3E8C8,
        spans: [
          for (var i = 0; i < text.length; i += 50)
            InlineSpanData(
              start: i,
              end: i + 10,
              style: const InlineStyle(bold: true, colorArgb: 0xFF8A3324),
            ),
        ],
      );
      final pages = paginateBlocks(
        blocks: [block],
        styles: _styles(),
        maxWidth: 320,
        maxHeight: 430,
      );
      expect(pages.length, greaterThan(2));
      final joined = pages
          .expand((p) => p.fragments)
          .map((f) => text.substring(f.start, f.end))
          .join();
      expect(joined, text);
      for (final page in pages) {
        final used = page.fragments.fold<double>(
          0,
          (sum, f) => sum + f.leadingGap + f.height + f.trailingGap,
        );
        expect(used, lessThanOrEqualTo(430.6));
      }
      for (var i = 0; i < pages.length; i++) {
        final first = pages[i].fragments.first;
        expect(findPageForAnchor(pages, 0, first.start), i);
      }
    });

    test('consecutive same-background blocks merge outer box edges', () {
      final blocks = [
        const ContentBlock.paragraph('色框一', backgroundArgb: 0xFFE8F0E4),
        const ContentBlock.paragraph('色框二', backgroundArgb: 0xFFE8F0E4),
        const ContentBlock.paragraph('色框三', backgroundArgb: 0xFFF0E4E4),
      ];
      final pages = paginateBlocks(
        blocks: blocks,
        styles: _styles(),
        maxWidth: 340,
        maxHeight: 600,
      );
      final fragments = pages.single.fragments;
      expect(fragments.map((f) => f.boxTop), [true, false, true]);
      expect(fragments.map((f) => f.boxBottom), [false, true, true]);
    });

    test('page break, divider, list, pre, svg and caption paginate', () {
      final blocks = <ContentBlock>[
        const ContentBlock.paragraph('第一页正文。'),
        const ContentBlock.paragraph('第二页正文。', pageBreakBefore: true),
        const ContentBlock.divider(colorArgb: 0xFFCC0000),
        const ContentBlock.listItem(
          '列表项目文字比较长，需要换行对齐到正文而不是标记下面。',
          kind: ListKind.ordered,
          depth: 1,
          marker: '3.',
          index: 3,
        ),
        const ContentBlock.paragraph(
          'def f(x):\n    return x + 1',
          preformatted: true,
          codeLanguage: 'python',
        ),
        const ContentBlock.image(
          null,
          text: '示意图',
          imageMimeType: 'image/svg+xml',
          svgText:
              '<svg xmlns="http://www.w3.org/2000/svg" '
              'viewBox="0 0 200 100"><rect width="200" height="100"/></svg>',
          aspectRatio: 2,
          imageCaption: '图 1 示意图注',
        ),
      ];
      final styles = _styles();
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 320,
        maxHeight: 700,
      );
      expect(pages.length, greaterThanOrEqualTo(2));
      expect(pages[1].fragments.first.blockIndex, 1);
      final all = pages.expand((p) => p.fragments).toList();
      // Divider and inline SVG (no asset id) are present.
      expect(all.where((f) => f.blockIndex == 2), hasLength(1));
      final svg = all.singleWhere((f) => f.blockIndex == 5);
      // Aspect height 320/2=160 plus caption height.
      expect(svg.height, greaterThan(160));
      expect(styles.imageHeightFor(blocks[5], 320, 700), 160);
      expect(styles.captionHeightFor(blocks[5], 320), greaterThan(0));
      // Pre keeps its whitespace and monospace style.
      expect(styles.styleFor(blocks[4]).fontFamily, 'monospace');
      expect(blocks[4].text, contains('\n    return'));
      // List hanging indent reserves marker + depth width.
      final metrics = styles.listMetrics(blocks[3]);
      expect(metrics.indent, greaterThan(0));
      expect(metrics.marker, greaterThan(0));
      expect(
        styles.contentWidthFor(blocks[3], 320),
        lessThan(320 - metrics.marker),
      );
    });

    test('table grid, spans, shrink and page split with header repeat', () {
      final table = ContentBlock.table([
        const TableRowData([
          TableCellData(text: '名称', header: true),
          TableCellData(text: '说明', header: true, colSpan: 2),
        ], header: true),
        for (var i = 0; i < 14; i++)
          TableRowData([
            TableCellData(text: '行$i', rowSpan: i == 0 ? 2 : 1),
            TableCellData(text: '内容内容内容$i'),
            TableCellData(text: '$i'),
          ]),
      ]);
      final styles = _styles();
      final layout = styles.tableLayout(table, 320);
      // 1.0.33 supersede: rowspan-aware column assignment — row 2's
      // three cells shift right past the rowspan cell, so the grid
      // is 4 columns wide (HTML semantics), not the old max-cells
      // 3 that overlapped the spanned cell.
      expect(layout.columnWidths, hasLength(4));
      expect(layout.columnWidths.fold(0.0, (a, b) => a + b), closeTo(320, 0.5));
      expect(layout.headerRowCount, 1);
      expect(tableCellColumns(table)[2].first, 1); // row-span occupancy
      // 1.0.35 supersede: a table that can fit one page (small
      // type allowed to ~6dp) is one atomic whole-table page now,
      // not a row split. 用户确认整表一页优先，字小由长按放大补偿。
      // Split + header repeat is verified below on a table too
      // tall even compressed.
      final wholePages = paginateBlocks(
        blocks: [table],
        styles: styles,
        maxWidth: 320,
        maxHeight: 300,
      );
      expect(wholePages.length, 1);
      expect(wholePages.single.fragments.single.entireTable, isTrue);
      final tall = ContentBlock.table([
        const TableRowData([
          TableCellData(text: '名称', header: true),
          TableCellData(text: '说明', header: true, colSpan: 2),
        ], header: true),
        for (var i = 0; i < 80; i++)
          TableRowData([
            TableCellData(text: '行$i'),
            TableCellData(text: '内容内容内容$i'),
            TableCellData(text: '$i'),
          ]),
      ]);
      final pages = paginateBlocks(
        blocks: [tall],
        styles: styles,
        maxWidth: 320,
        maxHeight: 300,
      );
      expect(pages.length, greaterThan(1));
      final fragments = pages.expand((p) => p.fragments).toList();
      expect(fragments.first.tableRowStart, 0);
      expect(fragments.last.tableRowEnd, tall.tableRows.length);
      for (var i = 1; i < fragments.length; i++) {
        expect(fragments[i].tableRowStart, fragments[i - 1].tableRowEnd);
        // Continuation fragments reserve the repeated header height.
        final rowsHeight = layout.rowsHeight(
          fragments[i].tableRowStart,
          fragments[i].tableRowEnd - fragments[i].tableRowStart,
        );
        expect(fragments[i].height, greaterThan(rowsHeight));
      }
      // Very wide tables shrink type instead of overflowing.
      // 1.0.33 supersede: short label cells (<=4 glyphs) no longer
      // drive the shrink, so the fixture cells must genuinely wrap.
      final wide = ContentBlock.table([
        TableRowData([
          for (var i = 0; i < 8; i++) TableCellData(text: '列标题内容$i'),
        ]),
      ]);
      expect(styles.tableLayout(wide, 320).fontShrink, lessThan(1));
    });

    test('vertical and rtl blocks degrade without losing text', () {
      const block = ContentBlock.paragraph(
        '竖排降级为横排，文字不丢失。',
        verticalText: true,
        rtl: true,
      );
      final pages = paginateBlocks(
        blocks: [block],
        styles: _styles(),
        maxWidth: 320,
        maxHeight: 430,
      );
      final joined = pages
          .expand((p) => p.fragments)
          .map((f) => block.text.substring(f.start, f.end))
          .join();
      expect(joined, block.text);
    });
  });

  group('repository rich persistence', () {
    late AppDatabase db;
    late LibraryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() => db.close());

    test(
      'locator, background remap, font mapping and fixed layout persist',
      () async {
        final parsed = ParsedBook(
          id: 'rich-book',
          title: '富文本书',
          author: '作者',
          format: 'epub',
          fileName: 'rich.epub',
          fixedLayout: true,
          assets: [
            ParsedAsset(
              bytes: Uint8List.fromList([1, 2, 3]),
              mimeType: 'image/png',
            ),
            ParsedAsset(
              bytes: Uint8List.fromList([4, 5, 6, 7]),
              mimeType: 'font/ttf',
            ),
          ],
          fonts: const [
            ParsedFont(family: 'MyFont', assetIndex: 1, weight: 700),
          ],
          chapters: [
            ParsedChapter(
              title: '第一章',
              locator: 'OEBPS/ch1.xhtml',
              blocks: const [
                ContentBlock.paragraph(
                  '带背景图的色框',
                  backgroundArgb: 0xFFE8F0E4,
                  backgroundAssetId: 0,
                  fontFamily: 'MyFont',
                ),
              ],
            ),
          ],
        );
        await repo.insertParsedBook(parsed);
        final metas = await repo.getChapterMetas('rich-book');
        expect(metas.single.locator, 'OEBPS/ch1.xhtml');
        final book = await repo.getBook('rich-book');
        final row = await repo.getChapter('rich-book', 0);
        final loaded = await repo.loadChapterContent(book!, row!);
        expect(loaded.fixedLayout, isTrue);
        expect(loaded.fonts.single.family, 'MyFont');
        expect(loaded.fonts.single.weight, 700);
        final fontAssetId = loaded.fonts.single.assetIndex!;
        expect(loaded.assets[fontAssetId], [4, 5, 6, 7]);
        final backgroundId = loaded.blocks.single.backgroundAssetId!;
        expect(backgroundId, isNot(0));
        expect(loaded.assets[backgroundId], [1, 2, 3]);
        await repo.deleteBook('rich-book');
        expect(await repo.getSetting(bookFontsSettingKey('rich-book')), isNull);
        expect(
          await repo.getSetting(bookFixedLayoutSettingKey('rich-book')),
          isNull,
        );
      },
    );

    test('inline image asset survives insert and eager chapter load', () async {
      // A chat avatar is an inline image inside a text span. Its parse-time
      // asset index must follow the same DB remap as block images, and the
      // eager load must hydrate its bytes; otherwise the reader falls back to
      // the alt text (e.g. `meng`) on every page after reopening the book.
      final png = base64Decode(_png1x1);
      final parsedBlocks = base.blocksOf(
        '<p class="name">管理员<img class="photo" alt="meng" '
        'src="avatar.png"/>少女</p>',
        css: 'img.photo{width:12%;vertical-align:middle;margin-left:-3em;margin-right:.5em}',
        extraFiles: {'avatar.png': png},
      );
      final oldId = parsedBlocks.single.spans
          .singleWhere((s) => s.style.inlineImage != null)
          .style
          .inlineImage!
          .assetId!;
      final parsed = ParsedBook(
        id: 'inline-avatar-book',
        title: '头像书',
        author: '作者',
        format: 'epub',
        fileName: 'avatar.epub',
        assets: [ParsedAsset(bytes: png, mimeType: 'image/png')],
        chapters: [ParsedChapter(title: '第一章', blocks: parsedBlocks)],
      );
      await repo.insertParsedBook(parsed);
      final book = await repo.getBook('inline-avatar-book');
      final chapter = await repo.getChapter('inline-avatar-book', 0);
      final loaded = await repo.loadChapterContent(book!, chapter!);
      final stored = loaded.blocks.single.spans
          .singleWhere((s) => s.style.inlineImage != null)
          .style
          .inlineImage!;
      expect(stored.assetId, isNot(oldId));
      expect(loaded.blocks.single.assetId, isNull);
      expect(loaded.blocks.single.referencedAssetIds, contains(stored.assetId));
      expect(loaded.assets[stored.assetId], png);
    });
  });

  group('reader rich rendering', () {
    late AppDatabase db;
    late LibraryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() => db.close());

    Future<void> tapSpanText(WidgetTester tester, String substring) async {
      final finder = find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText().contains(substring),
      );
      expect(finder, findsWidgets);
      final element = tester.element(finder.first);
      final render = element.renderObject! as RenderParagraph;
      final plain = render.text.toPlainText();
      final start = plain.indexOf(substring);
      final boxes = render.getBoxesForSelection(
        TextSelection(
          baseOffset: start,
          extentOffset: start + substring.length,
        ),
      );
      expect(boxes, isNotEmpty);
      final center = boxes.first.toRect().center;
      await tester.tapAt(render.localToGlobal(center));
    }

    testWidgets('rich page renders and footnote/internal/external links work', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final svgBytes = Uint8List.fromList(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 150">'
          '<rect width="100" height="150" fill="#336699"/></svg>',
        ),
      );
      await repo.insertParsedBook(
        ParsedBook(
          id: 'reader-rich',
          title: '富文本阅读',
          author: '作者',
          format: 'epub',
          fileName: 'rich.epub',
          fixedLayout: true,
          coverAssetIndex: 0,
          assets: [
            ParsedAsset(bytes: svgBytes, mimeType: 'image/svg+xml'),
            ParsedAsset(
              bytes: Uint8List.fromList([0, 1, 2, 3]),
              mimeType: 'font/ttf',
            ),
          ],
          fonts: const [ParsedFont(family: 'BrokenFont', assetIndex: 1)],
          chapters: [
            ParsedChapter(
              title: '第一章',
              locator: 'OEBPS/ch1.xhtml',
              blocks: const [
                ContentBlock.heading('第一章 富文本', level: 1),
                ContentBlock.paragraph(
                  '正文脚注链接在此，内部链接去第二章，外部链接看官网。',
                  fontFamily: 'BrokenFont',
                  spans: [
                    InlineSpanData(
                      start: 2,
                      end: 6,
                      style: InlineStyle(
                        linkHref: 'OEBPS/ch1.xhtml#note1',
                        linkKind: 'footnote',
                      ),
                    ),
                    InlineSpanData(
                      start: 9,
                      end: 13,
                      style: InlineStyle(
                        linkHref: 'OEBPS/ch2.xhtml#target',
                        linkKind: 'internal',
                      ),
                    ),
                    InlineSpanData(
                      start: 18,
                      end: 22,
                      style: InlineStyle(
                        linkHref: 'https://example.com/book',
                        linkKind: 'external',
                      ),
                    ),
                  ],
                ),
                ContentBlock.paragraph(
                  '这是色框里的文字。',
                  backgroundArgb: 0xFFE8F0E4,
                  borderColorArgb: 0xFF7A9A6E,
                ),
                ContentBlock.listItem(
                  '列表项目',
                  kind: ListKind.unordered,
                  marker: '•',
                ),
                ContentBlock.image(
                  null,
                  text: '示意图',
                  imageMimeType: 'image/svg+xml',
                  svgText:
                      '<svg xmlns="http://www.w3.org/2000/svg" '
                      'viewBox="0 0 300 100">'
                      '<rect width="300" height="100" fill="#99bb88"/></svg>',
                  aspectRatio: 3,
                  imageCaption: '图注文字',
                ),
                ContentBlock.paragraph(
                  '脚注正文内容，关闭后回到原处。',
                  isFootnote: true,
                  anchorId: 'note1',
                ),
              ],
            ),
            ParsedChapter(
              title: '第二章',
              locator: 'OEBPS/ch2.xhtml',
              blocks: const [
                ContentBlock.heading('第二章', level: 1),
                ContentBlock.paragraph('第二章目标段落。', anchorId: 'target'),
              ],
            ),
          ],
        ),
      );
      final book = await repo.getBook('reader-rich');
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(book: book!, repository: repo),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      // Embedded-font registration completes on the real platform channel;
      // let it land (and degrade) before interacting.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(tester.takeException(), isNull);
      expect(find.textContaining('固定版式'), findsOneWidget);
      // 1.0.16: reader SVGs paint from the pre-rasterized
      // cache, not SvgPicture.
      expect(find.byType(ReaderCachedSvgPicture), findsWidgets);
      expect(find.textContaining('色框里的文字'), findsOneWidget);
      expect(find.text('•'), findsOneWidget);
      expect(find.text('图注文字'), findsOneWidget);

      // External link: confirm dialog with copy degradation.
      await tapSpanText(tester, '外部链接');
      await tester.pumpAndSettle();
      expect(find.text('外部链接'), findsWidgets);
      expect(find.textContaining('example.com/book'), findsOneWidget);
      await tester.tap(find.text('复制链接'));
      await tester.pumpAndSettle();
      expect(find.textContaining('链接已复制'), findsOneWidget);

      // Footnote link: bottom sheet, close returns to the same page.
      await tapSpanText(tester, '脚注链接');
      await tester.pumpAndSettle();
      expect(find.text('脚注'), findsOneWidget);
      expect(find.textContaining('脚注正文内容'), findsWidgets);
      // 1.0.33 supersede: sheet close ✕ deleted (脚注 included);
      // back/scrim/handle are the close paths.
      expect(find.byTooltip('关闭脚注'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.textContaining('色框里的文字'), findsOneWidget);

      // Internal link: jumps chapter + anchor.
      await tapSpanText(tester, '内部链接');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpAndSettle();
      expect(find.textContaining('第二章目标段落'), findsOneWidget);
      expect(tester.takeException(), isNull);
      // Flush the system-fonts relayout frame from font registration.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    });

    testWidgets(
      'table, background-image box, dashed border, ruby and sup render',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await repo.insertParsedBook(
          ParsedBook(
            id: 'reader-rich-2',
            title: '表格书',
            author: '作者',
            format: 'epub',
            fileName: 'table.epub',
            assets: [
              ParsedAsset(
                bytes: Uint8List.fromList(
                  utf8.encode(
                    '<svg xmlns="http://www.w3.org/2000/svg" '
                    'viewBox="0 0 100 100">'
                    '<rect width="100" height="100" fill="#dde8dd"/></svg>',
                  ),
                ),
                mimeType: 'image/svg+xml',
              ),
            ],
            chapters: [
              ParsedChapter(
                title: '第一章',
                locator: 'OEBPS/ch1.xhtml',
                blocks: [
                  const ContentBlock.paragraph(
                    '水H2O与汉字',
                    spans: [
                      InlineSpanData(
                        start: 2,
                        end: 3,
                        style: InlineStyle(baselineShift: -1),
                      ),
                      InlineSpanData(
                        start: 5,
                        end: 7,
                        style: InlineStyle(rubyText: 'han zi'),
                      ),
                    ],
                  ),
                  const ContentBlock.paragraph(
                    '背景图色框文字',
                    backgroundArgb: 0xFFE8F0E4,
                    borderColorArgb: 0xFF7A9A6E,
                    borderStyle: 'dashed',
                    backgroundAssetId: 0,
                  ),
                  ContentBlock.table(const [
                    TableRowData([
                      TableCellData(text: '表头甲', header: true),
                      TableCellData(text: '表头乙', header: true),
                    ], header: true),
                    TableRowData([
                      TableCellData(text: '单元格一'),
                      TableCellData(text: '单元格二'),
                    ]),
                  ]),
                  const ContentBlock.divider(colorArgb: 0xFFCC0000),
                  const ContentBlock.paragraph(
                    'code  line\n    indented',
                    preformatted: true,
                  ),
                ],
              ),
            ],
          ),
        );
        final book = await repo.getBook('reader-rich-2');
        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(book: book!, repository: repo),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('背景图色框文字'), findsOneWidget);
        expect(find.text('表头甲'), findsOneWidget);
        expect(find.text('单元格二'), findsOneWidget);
        // 1.0.16: reader SVGs paint from the pre-rasterized
        // cache, not SvgPicture.
        expect(find.byType(ReaderCachedSvgPicture), findsWidgets);
        expect(find.textContaining('indented'), findsOneWidget);
      },
    );

    testWidgets('svg cover renders and broken svg falls back', (tester) async {
      final svgBytes = Uint8List.fromList(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 150">'
          '<rect width="100" height="150" fill="#336699"/></svg>',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 120,
              height: 180,
              child: BookCover(
                title: 'SVG 封面书',
                author: '作者',
                seed: 'svg',
                imageBytes: svgBytes,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // 1.0.16: SVG covers render from the pre-rasterized cache
      // (RawImage), not SvgPicture; wait for the async raster.
      for (
        var i = 0;
        i < 100 && find.byType(RawImage).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      expect(find.byType(RawImage), findsOneWidget);
      expect(looksLikeSvgBytes(svgBytes), isTrue);
      expect(
        looksLikeSvgBytes(Uint8List.fromList([0xFF, 0xD8, 0xFF])),
        isFalse,
      );
    });
  });
}
