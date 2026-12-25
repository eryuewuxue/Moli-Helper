// 1.0.21 EPUB layout blocks, pagination + rendering layer:
// float wrap, fixed-page contain, vertical writing, position
// absolute/fixed/relative, multi-column. Sample-constructed blocks
// using the ContentBlock layout fields; every special layout must
// stay isolated from the ordinary body-text path.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final styles = ReaderStyles(
    settings: const ReaderSettings(
      fontSize: 16,
      lineHeight: 1.5,
      firstLineIndent: 0,
    ),
    palette: readingPalettes.first,
  );

  List<ReaderPage> paginate(
    List<ContentBlock> blocks, {
    double width = 360,
    double height = 600,
  }) => paginateBlocks(
    blocks: blocks,
    styles: styles,
    maxWidth: width,
    maxHeight: height,
  );

  List<PageFragment> fragmentsOf(List<ReaderPage> pages, int blockIndex) => [
    for (final page in pages)
      for (final f in page.fragments)
        if (f.blockIndex == blockIndex) f,
  ];

  void expectCoverage(List<ReaderPage> pages, int blockIndex, int length) {
    final fragments = fragmentsOf(
      pages,
      blockIndex,
    ).where((f) => f.layout != FragmentLayout.spacer).toList();
    expect(fragments, isNotEmpty, reason: 'block $blockIndex paginated');
    var cursor = 0;
    for (final f in fragments) {
      expect(f.start, cursor, reason: 'contiguous coverage');
      cursor = f.end;
    }
    expect(cursor, length, reason: 'every character placed exactly once');
  }

  final longText = '茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，窗外雨声一阵一阵。' * 30;

  group('float wrap', () {
    test('text wraps narrow beside the float, then resumes full width', () {
      final blocks = [
        const ContentBlock.image(
          1,
          floatSide: 'left',
          widthFraction: 0.4,
          aspectRatio: 1,
        ),
        ContentBlock.paragraph(longText),
      ];
      final pages = paginate(blocks);
      final image = fragmentsOf(pages, 0).single;
      expect(image.layout, FragmentLayout.floatImage);
      expect(image.height, 0, reason: 'float takes no flow height');
      expect(image.visualHeight, closeTo(144, 1));
      expect(image.visualWidthFraction, closeTo(0.4, 0.01));

      final text = fragmentsOf(pages, 1);
      final wrap = text.first;
      expect(wrap.layout, FragmentLayout.floatWrap);
      // Reserve = float width 144 + gutter 12.
      expect(wrap.indentLeft, closeTo(156, 1));
      expect(wrap.indentRight, 0);
      expect(
        wrap.height,
        lessThanOrEqualTo(image.visualHeight + 0.5),
        reason: 'wrap fragment ends at the float bottom',
      );
      expect(wrap.height, greaterThan(100), reason: 'several narrow lines');
      final resumed = text[1];
      expect(resumed.layout, FragmentLayout.normal);
      expect(resumed.indentLeft, 0);
      expect(resumed.start, wrap.end);
      expectCoverage(pages, 1, longText.length);
    });

    test('right float reserves the right side', () {
      final pages = paginate([
        const ContentBlock.image(
          1,
          floatSide: 'right',
          widthFraction: 0.35,
          aspectRatio: 1.2,
        ),
        ContentBlock.paragraph(longText),
      ]);
      final wrap = fragmentsOf(pages, 1).first;
      expect(wrap.layout, FragmentLayout.floatWrap);
      expect(wrap.indentRight, greaterThan(100));
      expect(wrap.indentLeft, 0);
    });

    test('too-wide float degrades to in-flow image', () {
      final pages = paginate([
        const ContentBlock.image(
          1,
          floatSide: 'left',
          widthFraction: 0.9,
          aspectRatio: 2,
        ),
        ContentBlock.paragraph(longText),
      ]);
      final image = fragmentsOf(pages, 0).single;
      expect(image.layout, FragmentLayout.normal);
      expect(image.height, greaterThan(0));
      expect(fragmentsOf(pages, 1).first.layout, FragmentLayout.normal);
    });

    test('heading clears the float with a spacer restoring column height', () {
      final pages = paginate([
        const ContentBlock.image(
          1,
          floatSide: 'left',
          widthFraction: 0.4,
          aspectRatio: 1,
        ),
        const ContentBlock.heading('下一节', level: 2),
        ContentBlock.paragraph(longText),
      ]);
      final page = pages.first;
      final spacer = page.fragments.where(
        (f) => f.layout == FragmentLayout.spacer,
      );
      expect(spacer, isNotEmpty);
      final headingIndex = page.fragments.indexWhere((f) => f.blockIndex == 1);
      final heightBeforeHeading = page.fragments
          .take(headingIndex)
          .fold<double>(0, (sum, f) => sum + f.leadingGap + f.height);
      expect(
        heightBeforeHeading,
        greaterThanOrEqualTo(143.5),
        reason: 'heading paints below the float, not over it',
      );
    });
  });

  group('fixed page', () {
    test('fixedPage image owns a whole page at full height', () {
      final pages = paginate([
        ContentBlock.paragraph('前文一小段。'),
        const ContentBlock.image(1, fixedPage: true, aspectRatio: 0.7),
        ContentBlock.paragraph('后文一小段。'),
      ]);
      expect(pages.length, 3);
      final fixed = pages[1].fragments.single;
      expect(fixed.layout, FragmentLayout.fixedPage);
      expect(fixed.height, 600);
      expect(fixed.visualWidthFraction, 1);
    });

    test('fixed-layout toast says whole-page scaling, not reflow', () {
      final source = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(source, contains('本书为固定版式，已按整页缩放适配阅读'));
      expect(source, isNot(contains('已按流式排版适配阅读')));
    });
  });

  group('vertical writing', () {
    test('vertical block is a balanced right-to-left segment', () {
      const text = '茉莉花开满园香\n愿君莫离长相守\n清风明月共此时';
      final blocks = [const ContentBlock.paragraph(text, verticalText: true)];
      final pages = paginate(blocks);
      final fragment = fragmentsOf(pages, 0).single;
      expect(fragment.layout, FragmentLayout.vertical);
      expect(fragment.columnCount, 3, reason: 'one column per line');
      expect(fragment.charsPerColumn, 7);
      // unit = 16 * 1.5 = 24; height = 7 glyphs.
      expect(fragment.height, closeTo(168, 1));
      expect(fragment.end, text.length);
      final ranges = styles.verticalColumnRanges(
        blocks[0],
        0,
        text.length,
        fragment.charsPerColumn,
      );
      expect(ranges.length, 3);
      expect(ranges.first.$1, 0, reason: 'first column is reading order');
    });

    test('long vertical text splits by columns across pages', () {
      final text = '茉' * 500;
      final pages = paginate([
        ContentBlock.paragraph(text, verticalText: true),
      ]);
      expect(pages.length, greaterThan(1));
      for (final page in pages) {
        final used = page.fragments.fold<double>(
          0,
          (sum, f) => sum + f.leadingGap + f.height + f.trailingGap,
        );
        expect(used, lessThanOrEqualTo(600.5));
      }
      expectCoverage(pages, 0, text.length);
    });
  });

  group('position', () {
    test('absolute block overlays the page with zero flow height', () {
      final withOverlay = paginate([
        ContentBlock.paragraph('正文第一段，内容不多。'),
        const ContentBlock.paragraph(
          '叠加批注',
          positionMode: 'absolute',
          posTop: 0.1,
          posLeft: 0.5,
          posRight: 0.1,
        ),
        ContentBlock.paragraph('正文第二段，内容也不多。'),
      ]);
      expect(withOverlay.length, 1);
      final overlay = fragmentsOf(withOverlay, 1).single;
      expect(overlay.layout, FragmentLayout.overlay);
      expect(overlay.height, 0);
      expect(overlay.posTop, 0.1);
      expect(overlay.posLeft, 0.5);
      expect(overlay.visualWidthFraction, closeTo(0.4, 0.01));
      expect(overlay.visualHeight, greaterThan(0));

      final without = paginate([
        ContentBlock.paragraph('正文第一段，内容不多。'),
        ContentBlock.paragraph('正文第二段，内容也不多。'),
      ]);
      double flowHeight(List<ReaderPage> pages) => pages.first.fragments
          .fold<double>(0, (sum, f) => sum + f.leadingGap + f.height);
      expect(
        flowHeight(withOverlay),
        closeTo(flowHeight(without), 0.5),
        reason: 'overlay does not push body text',
      );
    });

    test('fixed image overlays; left+right fractions size the box', () {
      final pages = paginate([
        ContentBlock.paragraph('正文。'),
        const ContentBlock.image(
          1,
          positionMode: 'fixed',
          posTop: 0.05,
          posLeft: 0.1,
          posRight: 0.3,
          aspectRatio: 1,
        ),
      ]);
      final overlay = fragmentsOf(pages, 1).single;
      expect(overlay.layout, FragmentLayout.overlay);
      expect(overlay.visualWidthFraction, closeTo(0.6, 0.01));
      expect(overlay.height, 0);
    });

    test('relative block stays in flow at natural height', () {
      final relative = paginate([
        const ContentBlock.paragraph(
          '相对偏移的一段文字。',
          positionMode: 'relative',
          posLeft: 0.2,
          posTop: 0.05,
        ),
      ]);
      final plain = paginate([ContentBlock.paragraph('相对偏移的一段文字。')]);
      final fragment = fragmentsOf(relative, 0).single;
      expect(fragment.layout, FragmentLayout.normal);
      expect(
        fragment.height,
        closeTo(fragmentsOf(plain, 0).single.height, 0.5),
      );
    });
  });

  group('multi-column', () {
    test('column text folds height and splits left column first', () {
      final blocks = [ContentBlock.paragraph(longText, columnCount: 2)];
      final pages = paginate(blocks, height: 2000);
      final fragment = fragmentsOf(pages, 0).single;
      expect(fragment.layout, FragmentLayout.columns);
      expect(fragment.columnCount, 2);

      // Height folds by the column count relative to laying the
      // same text in one column of column width (~170dp here).
      final singleColumn = paginate(
        [ContentBlock.paragraph(longText)],
        width: 170,
        height: 4000,
      );
      expect(
        fragment.height,
        lessThan(fragmentsOf(singleColumn, 0).single.height * 0.65),
        reason: 'two columns fold the height',
      );
      final ranges = styles.columnRanges(blocks[0], 0, longText.length, 360, 2);
      expect(ranges.length, 2);
      expect(ranges.first.$1, 0);
      expect(ranges.last.$2, longText.length);
      expect(ranges.last.$1, greaterThan(0));
    });

    test('long column block splits across pages with full coverage', () {
      final pages = paginate([
        ContentBlock.paragraph(longText * 3, columnCount: 2),
      ]);
      expect(pages.length, greaterThan(1));
      for (final page in pages) {
        final used = page.fragments.fold<double>(
          0,
          (sum, f) => sum + f.leadingGap + f.height + f.trailingGap,
        );
        expect(used, lessThanOrEqualTo(600.5));
      }
      expectCoverage(pages, 0, longText.length * 3);
    });

    test('narrow page degrades columns to single flow; count clamps', () {
      final narrow = paginate([
        ContentBlock.paragraph(longText, columnCount: 2),
      ], width: 150);
      expect(
        fragmentsOf(narrow, 0).first.layout,
        FragmentLayout.normal,
        reason: 'column would be under 6em wide',
      );
      expect(
        styles.effectiveColumnCount(
          ContentBlock.paragraph('x', columnCount: 9),
          800,
        ),
        4,
      );
    });
  });

  test('plain body text keeps the normal path untouched', () {
    final pages = paginate([
      const ContentBlock.heading('第一章', level: 2),
      ContentBlock.paragraph(longText),
      ContentBlock.paragraph(longText),
    ]);
    for (final page in pages) {
      for (final f in page.fragments) {
        expect(f.layout, FragmentLayout.normal);
        expect(f.indentLeft + f.indentRight, 0);
      }
    }
    expectCoverage(pages, 1, longText.length);
    expectCoverage(pages, 2, longText.length);
  });

  testWidgets('reader paints vertical, columns, overlay, relative, float', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await tester.runAsync(() async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'layout1021',
          title: '版式样本',
          author: '作者',
          format: 'epub',
          fileName: 'layout.epub',
          assets: [
            ParsedAsset(bytes: base64Decode(_png1x1), mimeType: 'image/png'),
          ],
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [
                const ContentBlock.paragraph(
                  '叠加批注',
                  positionMode: 'absolute',
                  posTop: 0.04,
                  posLeft: 0.55,
                  posRight: 0.05,
                ),
                const ContentBlock.paragraph('茉莉花开\n愿君莫离', verticalText: true),
                ContentBlock.paragraph(
                  '分栏文字在左栏先行，读完左栏再读右栏，栏间留有间隙。' * 3,
                  columnCount: 2,
                ),
                const ContentBlock.paragraph(
                  '相对偏移段落',
                  positionMode: 'relative',
                  posLeft: 0.25,
                ),
                const ContentBlock.image(
                  0,
                  floatSide: 'left',
                  widthFraction: 0.35,
                  aspectRatio: 1,
                ),
                ContentBlock.paragraph('环绕正文' * 20),
              ],
            ),
          ],
        ),
      );
    });
    final book = await tester.runAsync(() => repo.getBook('layout1021'));
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderScreen(book: book!, repository: repo),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // Vertical: glyphs stacked in a column widget.
    expect(find.textContaining('茉\n莉'), findsWidgets);
    // Overlay: positioned by its left fraction, right of centre.
    final overlay = find.textContaining('叠加批注');
    expect(overlay, findsWidgets);
    expect(tester.getTopLeft(overlay.first).dx, greaterThan(150));
    // Columns: text present (split across column widgets).
    expect(find.textContaining('分栏文字'), findsWidgets);
    // Relative: shifted right of the left margin.
    final relative = find.textContaining('相对偏移段落');
    expect(relative, findsWidgets);
    expect(tester.getTopLeft(relative.first).dx, greaterThan(60));
    // Float image painted beside the wrapping text.
    expect(find.byType(Image), findsWidgets);
    expect(find.textContaining('环绕正文'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('上下滚动长卷：页间段距拼接，连续滚进下/上一章', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    List<ContentBlock> chapterBlocks(String mark) => [
      for (var i = 0; i < 25; i++)
        ContentBlock.paragraph(
          '$mark段落$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
          '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
          '又忍不住再读一遍，心里想着明天要去的地方和要见的人。',
        ),
    ];
    await tester.runAsync(() async {
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(
          pageTurnMode: PageTurnMode.vertical,
          paragraphSpacing: 0.5,
        ).encode(),
      );
      await repo.insertParsedBook(
        ParsedBook(
          id: 'scroll1021',
          title: '长卷样本',
          author: '作者',
          format: 'txt',
          fileName: 'scroll.txt',
          chapters: [
            ParsedChapter(title: '第一章 甲', blocks: chapterBlocks('甲章')),
            ParsedChapter(title: '第二章 乙', blocks: chapterBlocks('乙章')),
            ParsedChapter(title: '第三章 丙', blocks: chapterBlocks('丙章')),
          ],
        ),
      );
    });
    final book = await tester.runAsync(() => repo.getBook('scroll1021'));
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderScreen(book: book!, repository: repo),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.textContaining('甲章段落0'), findsWidgets);

    final pageView = tester.widget<PageView>(
      find.byKey(const ValueKey('reader-pages')),
    );
    expect(pageView.scrollDirection, Axis.vertical);
    expect(pageView.pageSnapping, isFalse);
    // Neighbour chapters are spliced into the same long scroll:
    // far more items than one chapter's pages.
    expect(
      pageView.childrenDelegate.estimatedChildCount,
      greaterThan(10),
      reason: 'prev/current/next chapters spliced head-to-tail',
    );
    final position = tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('reader-pages')),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    // Item extent = content height + one paragraph gap
    // (19 * 0.5 = 9.5), no header/footer placeholder between pages.
    final controller = pageView.controller!;
    final extent = position.viewportDimension * controller.viewportFraction;
    expect(
      extent - position.viewportDimension,
      closeTo(9.5, 0.6),
      reason: 'pages join at paragraph gap',
    );

    // Continuous upward flings cross into the next chapter in the
    // same scroll — no boundary stop, no transition gate.
    for (var i = 0; i < 12; i++) {
      if (find.textContaining('乙章段落').evaluate().isNotEmpty &&
          find.textContaining('第二章 乙').evaluate().isNotEmpty) {
        break;
      }
      await tester.fling(
        find.byKey(const ValueKey('reader-pages')),
        const Offset(0, -500),
        3500,
      );
      for (var j = 0; j < 12; j++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    expect(find.textContaining('乙章段落'), findsWidgets);
    expect(
      find.textContaining('第二章 乙'),
      findsWidgets,
      reason: 'chrome adopted the next chapter while scrolling',
    );

    // And back down into the previous chapter the same way.
    for (var i = 0; i < 16; i++) {
      if (find.textContaining('甲章段落').evaluate().isNotEmpty &&
          find.textContaining('第一章 甲').evaluate().isNotEmpty) {
        break;
      }
      await tester.fling(
        find.byKey(const ValueKey('reader-pages')),
        const Offset(0, 500),
        3500,
      );
      for (var j = 0; j < 12; j++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    expect(find.textContaining('甲章段落'), findsWidgets);
    expect(find.textContaining('第一章 甲'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
