// 1.0.32 定版三件套：
// 1) EPUB 边框标题药丸恢复原书小药丸（原书 div.cha/#cha_name/
//    .cha_eng 真实 CSS 复现）：absolute 子元素不继承容器盒装饰、
//    overlay 精确 padding、shrink-to-fit 宽度、锚定边框顶边。
// 2) 主流基线网格：固定行高、满页末行同底边，拉伸凑底边逻辑
//    删净；四边距逐页对齐（正文两端对齐、网格余量进页眉页脚
//    分割线间隙）。
// 3) 边距 0 档：上下 0 正文紧挨分割线不重叠、无色块遮挡；
//    左右 0 贴屏边不裁字。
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
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';

// 原书（________-_100__1_jltl.epub）真实 CSS 节选，2026-12-24
// 解包实查：div.cha 相对定位边框盒，#cha_name 与 .cha_eng 是两个
// 独立 absolute 元素（不是药丸含子元素）。
const _bookCss = '''
* { margin: 0; padding: 0; }
html,body { height: 100%; }
body.world-view { line-height: 1.6; }
body.world-view p { font-family: z2; font-size: 0.8em; margin: 10px 0; color: #666; }
div.cha{ position: relative; margin: 0 auto; padding: 3%; border: 3px double #346C9C; border-radius: 15px; padding-top: 5%; }
#cha_name { position: absolute; left: 8%; top: -13px; background-color: #346C9C; border-radius: 8px; width: auto; text-align: center; font-family: z1; font-size: 0.8em; color: white; padding: 3px 6px; line-height: 100%; }
.cha_eng{ position: absolute; left: 60%; top: -11px; font-size: 0.4em; font-family: z4; border-radius: 4px 3px 0 0; background-color: #346C9C; color: white; text-align: center; padding-left: 2px; padding-right: 2px; padding-top: 1px; }
div.cha strong{ font-family: z3; font-weight: normal; font-size: 1.2em; color: #de400f; }
div.cha p{ font-family: z2; margin: 1em 0; font-size: 0.8em; text-indent: 0em; }
p { text-align: justify; margin: 1em 0 0 0; line-height: 1.35em; text-indent: 2em; }
''';

List<ContentBlock> _chaBlocks() {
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
        'unique-identifier="book-id"><metadata '
        'xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:identifier id="book-id">urn:uuid:fix-1032</dc:identifier>'
        '<dc:title>测试书</dc:title><dc:creator>测试</dc:creator>'
        '<dc:language>zh-CN</dc:language></metadata>'
        '<manifest><item id="ch1" href="ch1.xhtml" '
        'media-type="application/xhtml+xml"/>'
        '<item id="css" href="s.css" media-type="text/css"/></manifest>'
        '<spine><itemref idref="ch1"/></spine></package>',
  );
  add('OEBPS/s.css', _bookCss);
  add(
    'OEBPS/ch1.xhtml',
    '<?xml version="1.0" encoding="utf-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml"><head>'
        '<title>世界背景</title>'
        '<link href="s.css" type="text/css" rel="stylesheet"/></head>'
        '<body class="world-view"><p>世界背景总述</p>'
        '<div class="cha"><div id="cha_name">玩家势力</div>'
        '<div class="cha_eng clear_indent">Wasteland Online</div>'
        '<p><strong>玩家等级分为以下几个层次：</strong><br/>'
        '见习骑士、高等公民、中等公民、公民、居民。</p>'
        '<p>玩家主要分为战斗系玩家和生活系玩家两大类。</p></div>'
        '</body></html>',
  );
  final book = EpubParser.parse(
    bytes: ZipEncoder().encodeBytes(archive),
    fileName: 'fix1032.epub',
    fileHash: 'fix-1032-hash',
  );
  return book.chapters.expand((c) => c.blocks).toList();
}

double _used(ReaderPage page) =>
    page.chapterTitleHeight +
    page.fragments.fold<double>(
      0,
      (s, f) => s + f.leadingGap + f.height + f.trailingGap,
    );

void main() {
  const settings = ReaderSettings();
  final styles = ReaderStyles(
    settings: settings,
    palette: readingPalettes.first,
    fontFamilies: const {},
  );

  test('缓存版本同步 layout-v15', () {
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src, contains("'layout-v15-exact-gap'"));
    expect(src, contains("'pagination_cache_v11'"));
  });

  group('药丸恢复原书小药丸 (1)', () {
    test('原书片段解析：absolute 不继承容器 border/padding', () {
      final blocks = _chaBlocks();
      final pill = blocks.firstWhere((b) => b.text == '玩家势力');
      expect(pill.positionMode, 'absolute');
      expect(pill.posLeft, closeTo(0.08, 0.001));
      expect(pill.posTop, closeTo(-13 / 800, 0.0001));
      expect(pill.backgroundArgb, 0xFF346C9C);
      expect(pill.fontScale, closeTo(0.8, 0.001));
      // CSS border/padding 不是继承属性：容器 double 边框不得
      // stamped 到药丸上（巨大药丸根因之一）。
      expect(pill.borderColorArgb, isNull);
      expect(pill.boxBorderWidthEm, isNull);
      expect(pill.borderStyle, isNull);
      // 自身 padding 3px 6px（16px em 基准）。
      expect(pill.boxPaddingTopEm, closeTo(3 / 16, 0.001));
      expect(pill.boxPaddingLeftEm, closeTo(6 / 16, 0.001));

      final eng = blocks.firstWhere((b) => b.text == 'Wasteland Online');
      expect(eng.positionMode, 'absolute');
      expect(eng.posLeft, closeTo(0.6, 0.001));
      expect(eng.posTop, closeTo(-11 / 800, 0.0001));
      expect(eng.fontScale, closeTo(0.4, 0.001));
      expect(eng.borderColorArgb, isNull);
    });

    test('分页尺寸：小药丸一行、不溢右缘、不推正文', () {
      final blocks = _chaBlocks();
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 340,
        maxHeight: 700,
        chapterTitle: '世界背景',
      );
      final overlays = [
        for (final page in pages)
          for (final f in page.fragments)
            if (f.isOverlay) f,
      ];
      expect(overlays, hasLength(2));
      final pill = overlays.firstWhere(
        (f) => blocks[f.blockIndex].text == '玩家势力',
      );
      final eng = overlays.firstWhere(
        (f) => blocks[f.blockIndex].text == 'Wasteland Online',
      );
      // 修复前真机量级 73.5dp / 79.5dp 高；原书约一行字+6px。
      expect(pill.visualHeight, lessThan(30));
      expect(pill.visualHeight, greaterThan(15));
      expect(eng.visualHeight, lessThan(16));
      expect(pill.height, 0, reason: 'overlay 零流高不推正文');
      expect(eng.height, 0);
      // 宽度随字且不溢出右缘（left 60% 锚点）。
      expect(340 * pill.visualWidthFraction, lessThan(110));
      expect(0.6 * 340 + 340 * eng.visualWidthFraction, lessThanOrEqualTo(340));
      // 边框盒整框：盒内段落 boxTop/boxBottom 闭合。
      final boxed = [
        for (final page in pages)
          for (final f in page.fragments)
            if (!f.isOverlay && blocks[f.blockIndex].borderColorArgb != null) f,
      ];
      expect(boxed.first.boxTop, isTrue);
      expect(boxed.last.boxBottom, isTrue);
    });

    test('已入库旧书字段（带继承 border）不重导入也变小', () {
      // 1.0.31 入库的 block：药丸错误带容器 double border。
      const legacyPill = ContentBlock.paragraph(
        '玩家势力',
        positionMode: 'absolute',
        posTop: -13 / 800,
        posLeft: 0.08,
        backgroundArgb: 0xFF346C9C,
        borderColorArgb: 0xFF346C9C,
        boxBorderWidthEm: 0.1875,
        borderStyle: 'double',
        boxRadiusEm: 0.5,
        boxPaddingTopEm: 3 / 16,
        boxPaddingBottomEm: 3 / 16,
        boxPaddingLeftEm: 6 / 16,
        boxPaddingRightEm: 6 / 16,
        fontScale: 0.8,
        lineHeight: 1.0,
      );
      const boxed = ContentBlock.paragraph(
        '盒内正文。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气。',
        borderColorArgb: 0xFF346C9C,
        boxBorderWidthEm: 0.1875,
        borderStyle: 'double',
      );
      final pages = paginateBlocks(
        blocks: const [legacyPill, boxed],
        styles: styles,
        maxWidth: 340,
        maxHeight: 700,
      );
      final overlay = pages.first.fragments.firstWhere((f) => f.isOverlay);
      expect(overlay.visualHeight, lessThan(30));
      expect(340 * overlay.visualWidthFraction, lessThan(110));
    });
  });

  group('基线网格 (2)', () {
    test('lineUnit = 量化行高（19x1.9=36 不是 36.1）', () {
      expect(ReaderChromeGeometry.lineUnitFor(settings), 36);
      expect(styles.lineUnit, 36);
      expect(
        ReaderChromeGeometry.gridHeightFor(714, settings),
        684,
        reason: '19 行',
      );
    });

    test('几何：内容高整行、余量进安全区 pad（1.0.34 supersede）、四边距固定', () {
      final g = ReaderChromeGeometry.compute(
        390,
        844,
        settings: settings,
        topInset: 24,
        bottomInset: 16,
      );
      expect(g.left, 24);
      expect(g.right, 24);
      expect(g.contentWidth, 342);
      expect(g.contentHeight, 684);
      expect(g.contentHeight % 36, 0);
      // 1.0.34: headerTotal/footerTotal 为声明值 35，余量 30
      // 上下均分进安全区 pad，dividerGap 等于声明边距。
      expect(g.headerTotal, 35);
      expect(g.footerTotal, 35);
      expect(g.headerDividerGap, settings.headerMarginBottom);
      expect(g.footerDividerGap, settings.footerMarginTop);
      expect(g.topPad, 49);
      expect(g.bottomPad, 41);
      expect(
        g.topPad +
            g.headerTotal +
            g.contentHeight +
            g.footerTotal +
            g.bottomPad,
        844,
      );
    });

    test('满页末行同底边：多字号/行高/段距组合', () {
      const para =
          '茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，窗外的雨声一阵一阵，'
          '像谁在远处轻轻敲着门，她抬起头看了看天色，又低下头继续读下去。';
      for (final (fs, lh, ps) in [
        (19.0, 1.9, 0.0),
        (19.0, 1.9, 0.5),
        (19.0, 1.9, 1.0),
        (20.0, 1.5, 0.0),
        (14.0, 1.4, 0.3),
        (32.0, 2.4, 0.0),
        (18.0, 1.7, 0.8),
      ]) {
        final s = ReaderStyles(
          settings: ReaderSettings(
            fontSize: fs,
            lineHeight: lh,
            paragraphSpacing: ps,
            letterSpacing: 0,
          ),
          palette: readingPalettes.first,
        );
        final pages = paginateBlocks(
          blocks: [
            for (var i = 0; i < 40; i++) ContentBlock.paragraph(para * 3),
          ],
          styles: s,
          maxWidth: 340,
          maxHeight: 700,
          chapterTitle: '第一章',
        );
        final grid = ReaderChromeGeometry.gridHeightFor(700, s.settings);
        expect(pages.length, greaterThan(3));
        for (var i = 0; i < pages.length - 1; i++) {
          if (ps == 0) {
            expect(
              _used(pages[i]),
              closeTo(grid, 0.01),
              reason: 'fs=$fs lh=$lh ps=$ps 第$i页末行底边同网格底',
            );
          } else {
            // batch284：段距精确后满页底边随落点，只保证不溢出。
            expect(
              _used(pages[i]),
              lessThanOrEqualTo(grid + 0.01),
              reason: 'fs=$fs lh=$lh ps=$ps 第$i页不溢出',
            );
            expect(
              _used(pages[i]),
              greaterThan(grid - s.lineUnit * 2 - fs * ps),
              reason: 'fs=$fs lh=$lh ps=$ps 第$i页满页',
            );
          }
        }
      }
    });

    test('标题/引用/分隔线占整行，章首与后续页同底边', () {
      final pages = paginateBlocks(
        blocks: [
          const ContentBlock.heading('小节标题', level: 2),
          for (var i = 0; i < 20; i++)
            ContentBlock.paragraph('正文段落$i。' + '茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气。' * 6),
          const ContentBlock.quote('引用一句话，茉莉在窗边。'),
          const ContentBlock.divider(),
          for (var i = 0; i < 20; i++)
            ContentBlock.paragraph('后续段落$i。' + '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。' * 6),
        ],
        styles: styles,
        maxWidth: 340,
        maxHeight: 700,
        chapterTitle: '第一章',
      );
      final grid = ReaderChromeGeometry.gridHeightFor(700, settings);
      for (var i = 0; i < pages.length - 1; i++) {
        expect(_used(pages[i]), closeTo(grid, 0.01), reason: '第$i页');
      }
    });

    test('正文默认两端对齐（右边距逐行对齐），显式对齐不覆盖', () {
      expect(
        styles.alignFor(const ContentBlock.paragraph('正文')),
        TextAlign.justify,
      );
      expect(
        styles.alignFor(const ContentBlock.quote('引用')),
        TextAlign.justify,
      );
      expect(
        styles.alignFor(
          const ContentBlock.paragraph('居中', align: ContentTextAlign.center),
        ),
        TextAlign.center,
      );
      expect(
        styles.alignFor(
          const ContentBlock.paragraph('左齐', align: ContentTextAlign.start),
        ),
        TextAlign.start,
      );
    });

    test('拉伸逻辑删净（源码负向断言防回潮）', () {
      final pagination = File('lib/features/reader/pagination.dart')
          .readAsStringSync();
      final reader = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      for (final token in [
        'lineStretch',
        'maxLineStretch',
        'maxGapShare',
        'justificationInfo',
      ]) {
        expect(pagination, isNot(contains(token)), reason: token);
        expect(reader, isNot(contains(token)), reason: token);
      }
      expect(reader, isNot(contains('contentHeight - 1')));
    });

    test('widow 不再缩短满页：满页填满网格行数', () {
      // 单段长文跨多页：每满页恰 19 行（684/36），不因孤行少一行。
      final pages = paginateBlocks(
        blocks: [ContentBlock.paragraph('茉莉在窗边慢慢翻着旧书，纸页间有香气。' * 400)],
        styles: styles,
        maxWidth: 340,
        maxHeight: 700,
      );
      for (var i = 0; i < pages.length - 1; i++) {
        expect(_used(pages[i]), closeTo(684, 0.01), reason: '第$i页');
      }
    });
  });

  group('边距 0 档 (3)', () {
    const zero = ReaderSettings(
      marginTop: 0,
      marginBottom: 0,
      marginLeft: 0,
      marginRight: 0,
    );

    test('几何：左右贴屏、内容宽=屏宽、上下边距保持 0', () {
      final g = ReaderChromeGeometry.compute(
        390,
        844,
        settings: zero,
        topInset: 24,
        bottomInset: 16,
      );
      expect(g.left, 0);
      expect(g.right, 0);
      expect(g.contentWidth, 390);
      expect(g.contentHeight % 36, 0);
      // 正文顶 = 分割线底（marginTop 0），网格余量只进间隙。
      final dividerBottom =
          g.topPad +
          zero.headerMarginTop +
          g.headerHeight +
          g.headerDividerGap +
          1;
      expect(g.topPad + g.headerTotal, closeTo(dividerBottom, 0.001));
      final bodyBottom = g.topPad + g.headerTotal + g.contentHeight;
      final footerDividerTop = 844 - g.bottomPad - g.footerTotal;
      expect(bodyBottom, closeTo(footerDividerTop, 0.001));
    });

    testWidgets('真机面：正文紧挨分割线、无色块遮挡、左右贴边不裁字', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      await tester.runAsync(() async {
        await repo.setSetting(
          'reader_settings',
          zero
              .copyWith(pageTurnMode: PageTurnMode.slide, titleAlign: 'hidden')
              .encode(),
        );
        await repo.insertParsedBook(
          ParsedBook(
            id: 'margin-zero-1032',
            title: '边距零书',
            author: '作者',
            format: 'txt',
            fileName: 'test.txt',
            chapters: [
              ParsedChapter(
                title: '第一章',
                blocks: [
                  for (var i = 0; i < 30; i++)
                    ContentBlock.paragraph(
                      '第$i段茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                      '窗外的雨声一阵一阵，像谁在远处轻轻敲着门，她抬起头'
                      '看了看天色，又低下头继续读下去，雨声渐渐小了。',
                    ),
                ],
              ),
            ],
          ),
        );
      });
      final book = await repo.getBook('margin-zero-1032');
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull);

      // 分割线：高 1、宽满屏的 DecoratedBox。
      final rules = <Rect>[];
      for (final e in find.byType(DecoratedBox).evaluate()) {
        final rect = tester.getRect(find.byWidget(e.widget));
        if (rect.height == 1 && rect.width == 390) rules.add(rect);
      }
      expect(rules.length, greaterThanOrEqualTo(2));
      rules.sort((a, b) => a.top.compareTo(b.top));
      final headerRule = rules.first;
      final footerRule = rules.last;

      // 正文首段：贴左屏边、右缘到屏边（两端对齐不裁字）、
      // 顶紧挨页眉分割线底（不重叠、无间隙）。
      final bodyFinder = find.textContaining('第0段');
      expect(bodyFinder, findsWidgets);
      final bodyRect = tester.getRect(bodyFinder.first);
      expect(bodyRect.left, closeTo(0, 0.5));
      expect(bodyRect.right, closeTo(390, 0.5));
      expect(bodyRect.top - headerRule.bottom, inInclusiveRange(-0.5, 1.5));

      // 边缘模糊带止于分割线，不压正文（无色块遮挡）。
      final bands = [
        for (final e in find.byType(EdgeBlurBand).evaluate())
          tester.getRect(find.byWidget(e.widget)),
      ];
      expect(bands, hasLength(2));
      final topBand = bands.reduce((a, b) => a.top < b.top ? a : b);
      final bottomBand = bands.reduce((a, b) => a.top > b.top ? a : b);
      expect(topBand.bottom, lessThanOrEqualTo(headerRule.bottom + 0.5));
      expect(bottomBand.top, greaterThanOrEqualTo(footerRule.top - 0.5));
    });

    testWidgets('药丸压顶边不压正文（widget 面）', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      await tester.runAsync(() async {
        await repo.setSetting(
          'reader_settings',
          settings.copyWith(pageTurnMode: PageTurnMode.slide).encode(),
        );
        await repo.insertParsedBook(
          ParsedBook(
            id: 'pill-1032',
            title: '药丸书',
            author: '作者',
            format: 'epub',
            fileName: 'test.epub',
            chapters: [ParsedChapter(title: '世界背景', blocks: _chaBlocks())],
          ),
        );
      });
      final book = await repo.getBook('pill-1032');
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull);

      // 边框 frame rect（visualTop 的 CustomPaint）。
      Rect? frame;
      for (final e in find.byType(CustomPaint).evaluate()) {
        final painter = (e.widget as CustomPaint).foregroundPainter;
        if (painter == null) continue;
        final dynamic d = painter;
        try {
          if (d.visualTop == true && d.visualBottom == true) {
            frame = tester.getRect(find.byWidget(e.widget));
          }
        } catch (_) {}
      }
      expect(frame, isNotNull);
      final pillRect = tester.getRect(find.text('玩家势力').first);
      // 小药丸：文字高约一行 0.8em，宽随字。
      expect(pillRect.height, lessThan(22));
      expect(pillRect.width, lessThan(90));
      // 压顶边：药丸文字跨在 frame 顶边上下（top:-13px），
      // 不深入正文区。
      expect(pillRect.top, lessThan(frame!.top + 2));
      expect(pillRect.bottom, lessThan(frame.top + 16));
      expect(pillRect.left, greaterThan(frame.left));
      // 英文小标签同理小且不溢右缘。
      final engRect = tester.getRect(find.text('Wasteland Online').first);
      expect(engRect.height, lessThan(16));
      expect(engRect.right, lessThanOrEqualTo(390));
    });
  });
}
