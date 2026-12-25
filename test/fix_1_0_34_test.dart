// 1.0.34 DS 两报告落地：
// 1) 末行基线网格：行高单一化（_base 高度=量化 lineUnit）、段距入
//    网格、原子块后相位垫、余数移出 dividerGap 进安全区 pad。
// 2) 边距 0 贴分割线无色块；边距耦合独立（行距/左右边距不泄漏）。
// 3) 药丸尊重源文件：absolute 首片（不 stranded 页底）、max-content
//    不换行、页首避让 protrusion。
// 4) 行距拖动条显示实际倍率。5) 巨石城 6 列归一+横滚优先+
//    rowspan 组不切。6) 手动翻页后点中间只呼菜单不翻页。
// 7) 第一章气泡不可拆（break-inside:avoid + 旧书形态启发式）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/import/epub_parser.dart';

List<ContentBlock> _parseBook(String css, String body) {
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
        '<dc:identifier id="book-id">urn:uuid:fix-1034</dc:identifier>'
        '<dc:title>测试书</dc:title><dc:creator>测试</dc:creator>'
        '<dc:language>zh-CN</dc:language></metadata>'
        '<manifest><item id="ch1" href="ch1.xhtml" '
        'media-type="application/xhtml+xml"/>'
        '<item id="css" href="s.css" media-type="text/css"/></manifest>'
        '<spine><itemref idref="ch1"/></spine></package>',
  );
  add('OEBPS/s.css', css);
  add(
    'OEBPS/ch1.xhtml',
    '<?xml version="1.0" encoding="utf-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml"><head>'
        '<title>章</title>'
        '<link href="s.css" type="text/css" rel="stylesheet"/></head>'
        '<body>$body</body></html>',
  );
  final book = EpubParser.parse(
    bytes: ZipEncoder().encodeBytes(archive),
    fileName: 'fix1034.epub',
    fileHash: 'fix-1034-hash',
  );
  return book.chapters.expand((c) => c.blocks).toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const settings = ReaderSettings();
  final styles = ReaderStyles(
    settings: settings,
    palette: readingPalettes.first,
  );

  test('版本与缓存同步 1.0.34 / layout-v12', () {
    expect(File('pubspec.yaml').readAsStringSync(), contains('1.1.0+110'));
    expect(MoliAppInfo.versionLabel, '1.1.0');
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src, contains("'layout-v12'"));
    expect(src, contains("'pagination_cache_v11'"));
  });

  group('几何：余数移出 + 边距0 + 耦合独立', () {
    test('dividerGap 等于声明值，余数只进 topPad/bottomPad', () {
      for (final lh in [1.4, 1.7, 1.9, 2.13, 2.4]) {
        final s = ReaderSettings(
          lineHeight: lh,
          headerMarginBottom: 0,
          footerMarginTop: 0,
          marginTop: 0,
          marginBottom: 0,
        );
        final g = ReaderChromeGeometry.compute(
          390,
          844,
          settings: s,
          topInset: 24,
          bottomInset: 16,
        );
        expect(g.headerDividerGap, 0, reason: 'lh=$lh 边距0贴分割线');
        expect(g.footerDividerGap, 0);
        expect(
          g.topPad +
              g.headerTotal +
              g.contentHeight +
              g.footerTotal +
              g.bottomPad,
          closeTo(844, 0.001),
        );
        expect(
          g.contentHeight % ReaderChromeGeometry.lineUnitFor(s),
          closeTo(0, 0.001),
        );
      }
    });

    test('调行距/字号不改声明边距；调左右边距不改上下 pad', () {
      const base = ReaderSettings(
        headerMarginBottom: 3,
        footerMarginTop: 4,
        marginTop: 5,
        marginBottom: 6,
      );
      final g1 = ReaderChromeGeometry.compute(390, 844, settings: base);
      final g2 = ReaderChromeGeometry.compute(
        390,
        844,
        settings: base.copyWith(lineHeight: 2.3, fontSize: 24),
      );
      expect(g2.headerDividerGap, g1.headerDividerGap);
      expect(g2.footerDividerGap, g1.footerDividerGap);
      expect(g2.headerTotal, g1.headerTotal);
      expect(g2.footerTotal, g1.footerTotal);
      final g3 = ReaderChromeGeometry.compute(
        390,
        844,
        settings: base.copyWith(marginLeft: 60, marginRight: 60),
      );
      expect(g3.topPad, g1.topPad);
      expect(g3.bottomPad, g1.bottomPad);
      expect(g3.left, 60);
      expect(g3.headerLeft, g3.left, reason: '页眉跟随缩放后正文边距');
    });

    test('隐藏页眉页脚时声明边距不被余数放大', () {
      const s = ReaderSettings(
        showHeader: false,
        showFooter: false,
        marginTop: 0,
        marginBottom: 0,
      );
      final g = ReaderChromeGeometry.compute(390, 843, settings: s);
      expect(g.headerTotal, 0);
      expect(g.footerTotal, 0);
    });

    test('gridHeightFor 小于一行也确定为一整行', () {
      expect(
        ReaderChromeGeometry.gridHeightFor(10, settings),
        ReaderChromeGeometry.lineUnitFor(settings),
      );
    });
  });

  group('基线网格：行高单一化 + 段距 + 相位垫', () {
    test('body 行盒 == lineUnit（非 fontSize*lineHeight 浮点）', () {
      const s = ReaderSettings(fontSize: 19, lineHeight: 1.93);
      final st = ReaderStyles(settings: s, palette: readingPalettes.first);
      expect(st.body.fontSize! * st.body.height!, closeTo(st.lineUnit, 0.001));
      expect(st.lineUnit, 37);
    });

    test('段距入网格：plain gap 为整行倍数', () {
      const s = ReaderSettings(paragraphSpacing: 0.7);
      final st = ReaderStyles(settings: s, palette: readingPalettes.first);
      const a = ContentBlock.paragraph('甲');
      const b = ContentBlock.paragraph('乙');
      final gap = st.gapBetween(a, b);
      expect(gap % st.lineUnit, closeTo(0, 0.001));
    });

    test('原子块后普通流相位垫回网格，满页末行同底边', () {
      final blocks = <ContentBlock>[
        const ContentBlock.paragraph(
          '盒内文字',
          backgroundArgb: 0xfff2f2f2,
          boxGroupId: 1,
        ),
        for (var i = 0; i < 60; i++)
          ContentBlock.paragraph(
            '正文段落$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
            '窗外的雨声一阵一阵，像谁在远处轻轻敲着门环。',
          ),
      ];
      final unit = styles.lineUnit;
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 340,
        maxHeight: unit * 17,
      );
      expect(pages.length, greaterThan(2));
      for (final page in pages.skip(1).take(pages.length - 2)) {
        final used = page.fragments.fold<double>(
          0,
          (sum, f) => sum + f.leadingGap + f.height + f.trailingGap,
        );
        expect(used, closeTo(unit * 17, 0.51), reason: '满页整行底边');
      }
    });
  });

  group('药丸：首片 + max-content', () {
    test('盒首片在下一页时药丸随行，不 stranded 页底', () {
      final blocks = <ContentBlock>[
        for (var i = 0; i < 16; i++)
          ContentBlock.paragraph('填充行$i。${'茉莉' * 8}'),
        const ContentBlock.paragraph(
          '楚光',
          positionMode: 'absolute',
          posTopEm: -0.8125,
          posLeft: 0.08,
          backgroundArgb: 0xff346c9c,
          fontScale: 0.8,
          lineHeight: 1.0,
          boxGroupId: 9,
        ),
        ContentBlock.paragraph(
          '职位：策划。${'正文' * 30}',
          borderColorArgb: 0xff346c9c,
          boxGroupId: 9,
          fontScale: 0.8,
          lineHeight: 1.35,
        ),
      ];
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 340,
        maxHeight: styles.lineUnit * 17,
      );
      for (final page in pages) {
        final flow = page.fragments.where((f) => !f.isOverlay).toList();
        final hasPill = page.fragments.any((f) => f.isOverlay);
        if (hasPill) {
          expect(
            flow.any((f) => f.blockIndex == 17),
            isTrue,
            reason: '药丸必须与盒首片同页',
          );
        }
      }
      expect(
        pages.expand((p) => p.fragments).where((f) => f.isOverlay).length,
        1,
      );
    });

    test('overlay 文本不换行（max-content）', () {
      final src = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(src, contains('softWrap: !ReaderStyles.isOverlayPositionBlock'));
    });
  });

  group('气泡不可拆', () {
    test('break-inside:avoid 解析为 keep 组且 JSON 往返', () {
      final blocks = _parseBook(
        'div.others{margin:1em;page-break-inside:avoid}'
            '.news{float:left;background:#f2f2f2;padding:.5em}'
            'p.name{font-size:.65em}',
        '<div class="others"><p class="name">光</p>'
            '<div class="news"><p>就是字面意义上的真实。</p></div></div>'
            '<p>普通正文。</p>',
      );
      final grouped = blocks.where((b) => b.keepTogetherGroupId != null);
      expect(grouped.length, greaterThanOrEqualTo(2));
      expect(grouped.map((b) => b.keepTogetherGroupId).toSet().length, 1);
      final round = ContentBlock.fromJson(grouped.first.toJson());
      expect(round.keepTogetherGroupId, grouped.first.keepTogetherGroupId);
    });

    test('旧书形态（头像+名字+气泡）整组不拆页', () {
      final blocks = <ContentBlock>[
        for (var i = 0; i < 15; i++)
          ContentBlock.paragraph('填充行$i。${'茉莉' * 8}'),
        const ContentBlock.image(1, widthFraction: 0.12),
        const ContentBlock.paragraph('光', fontScale: 0.65),
        const ContentBlock.paragraph(
          '就是字面意义上的真实，视觉听觉嗅觉触觉味觉全都和现实一样。',
          backgroundArgb: 0xfff2f2f2,
          fontScale: 0.8,
          lineHeight: 1.5,
          boxGroupId: 5,
        ),
        const ContentBlock.paragraph('后续正文。'),
      ];
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 340,
        maxHeight: styles.lineUnit * 17,
      );
      final groupPages = <int>{};
      for (var p = 0; p < pages.length; p++) {
        for (final f in pages[p].fragments) {
          if (f.blockIndex >= 15 && f.blockIndex <= 17) groupPages.add(p);
        }
      }
      expect(groupPages.length, 1, reason: '气泡组必须同页');
    });
  });

  group('表格：归一 + 横滚优先 + rowspan 组', () {
    ContentBlock giantTable() {
      TableCellData cell(
        String t, {
        int cs = 1,
        int rs = 1,
        double? w,
        bool header = false,
      }) => TableCellData(
        text: t,
        colSpan: cs,
        rowSpan: rs,
        widthFraction: w,
        fontScale: header ? 2.0 : 1.5,
        header: header,
        align: ContentTextAlign.center,
      );
      return ContentBlock.table([
        TableRowData([cell('巨石城经济战纲要', cs: 6, header: true)]),
        TableRowData([
          cell('闭门会议楚光预测巨石城会谈判', rs: 3, w: 0.3),
          cell('第一张牌打出', w: 0.1),
          cell('2亿筹码贷款分八十年归还利息', w: 0.4),
          cell('让巨石城尝到贸易顺差的甜头', w: 0.4),
          cell('楚光开始预测巨石城会在这件事上让步', cs: 2, rs: 2),
        ]),
        TableRowData([
          cell('第二张牌打出'),
          cell('发行联合债券五年内放开兑换'),
          cell('联盟债务逐渐扩展到五点一亿'),
        ]),
        TableRowData([
          cell('第三张牌打出'),
          cell('让巨石城的老爷把自己的产业'),
          cell('老爷们迫不及待地把自己的'),
          cell('这张牌本来也应该是楚光主导', cs: 2),
        ]),
      ]);
    }

    test('6 列归一、宽表横滚（layoutWidth>内容宽）、td 可读', () {
      final layout = styles.tableLayout(giantTable(), 320);
      expect(layout.columnWidths.length, 6);
      expect(layout.layoutWidth, greaterThan(320));
      final tdSize = 19 * 1.5 * layout.fontShrink;
      expect(tdSize, greaterThanOrEqualTo(11.5));
      // 声明比例保序：40% 列宽于 10% 列。
      expect(layout.columnWidths[2], greaterThan(layout.columnWidths[1] * 2));
    });

    test('长文单元格左对齐、表头居中', () {
      const long = TableCellData(
        text: '这是一个很长的单元格文本内容需要左对齐阅读才舒服一些啊',
        align: ContentTextAlign.center,
      );
      expect(styles.cellAlign(long).name, 'start');
    });

    test('绘制层横滚包裹', () {
      final src = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(src, contains('Axis.horizontal'));
      expect(src, contains('_scrollWrap'));
    });
  });

  group('滑杆与手势', () {
    test('行距显示实际倍率而非 v-1', () {
      final src = File('lib/features/reader/interface_panel.dart')
          .readAsStringSync();
      expect(src, isNot(contains('(v - 1).toStringAsFixed')));
      expect(src, contains('format: (v) => v.toStringAsFixed(1)'));
    });

    test('中间区只呼菜单：无 rapid 续翻分支', () {
      final src = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(src, isNot(contains('turn(_lastTurnDirection')));
      expect(src, contains('250-350ms click suppression'));
    });
  });
}
