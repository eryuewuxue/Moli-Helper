// 1.0.33 六件套（四份根因报告治本 + 目录/关闭按钮）：
// 1) 末行高低不一：无盒普通流文本 fragment 整行化 + 行盒归一
//    （EPUB <p> 仿标题 fontScale/lineHeight/span 不再绕过网格）。
// 2) 药丸仍大：absolute 显式 line-height 尊重 declared 不走
//    glyph 地板；boxGroupId 分盒 + 旧书标题 overlay 回退分盒；
//    百越两行是源设计保留；px 换算统一（/16 em）。
// 3) 「竖排」实为 6 列表格：声明列宽归一化保比例 + rowspan
//    感知列号、shrink 含 fontScale/最窄列（整表等比缩放可读
//    下限，本版不做全屏交互页）、切片对齐行高不裁字、rowspan
//    跨页重绘、padding/border-collapse 尊重源 CSS。
// 4) 边距独立：首次调正文左右冻结同侧跟随者；自动/跟随标识
//    + 单字段长按复位；边距恢复自动扩到本页 12 条。
// 5) 目录右上 ✕ 删除（同类抽屉/弹窗关闭按钮一并删，功能性
//    删除/清除保留）；目录正序/倒序切换持久化、倒序下当前章
//    定位/回到当前章正确。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/contents_sheet.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/import/epub_parser.dart';

const _chaCss = '''
* { margin: 0; padding: 0; }
body.world-view { line-height: 1.6; }
div.cha{ position: relative; margin: 0 auto; padding: 3%; border: 3px double #346C9C; border-radius: 15px; padding-top: 5%; }
#cha_name { position: absolute; left: 8%; top: -13px; background-color: #346C9C; border-radius: 8px; width: auto; text-align: center; font-family: z1; font-size: 0.8em; color: white; padding: 3px 6px; line-height: 100%; }
.cha_eng{ position: absolute; left: 60%; top: -11px; font-size: 0.4em; font-family: z4; background-color: #346C9C; color: white; text-align: center; padding-left: 2px; padding-right: 2px; padding-top: 1px; }
div.cha p{ font-family: z2; margin: 1em 0; font-size: 0.8em; text-indent: 0em; }
''';

const _tableCss = '''
table { margin: 0 auto; border-collapse: collapse; vertical-align: middle; text-align: center; }
td { padding: 10px; text-align: center; vertical-align: middle; font-size: 1.5em; }
th { width: 25%; text-align: center; background-color: #FFE0C9; color: #FF002D; font-family: ht; font-size: 2em; vertical-align: middle; padding: 5px; }
''';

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
        '<dc:identifier id="book-id">urn:uuid:fix-1033</dc:identifier>'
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
        '<body class="world-view">$body</body></html>',
  );
  final book = EpubParser.parse(
    bytes: ZipEncoder().encodeBytes(archive),
    fileName: 'fix1033.epub',
    fileHash: 'fix-1033-hash',
  );
  return book.chapters.expand((c) => c.blocks).toList();
}

String _cha(String name, String body, {String nameStyle = ''}) =>
    '<p><br/></p><div class="cha">'
    '<div id="cha_name"$nameStyle>$name</div>'
    '<div class="cha_eng">Wasteland Online</div>'
    '<p>$body</p><p>第二段正文，茉莉在窗边慢慢翻着旧书。</p></div>';

double _used(ReaderPage page) =>
    page.chapterTitleHeight +
    page.fragments.fold<double>(
      0,
      (s, f) => s + f.leadingGap + f.height + f.trailingGap,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const settings = ReaderSettings();
  final styles = ReaderStyles(
    settings: settings,
    palette: readingPalettes.first,
    fontFamilies: const {},
  );
  final lineUnit = styles.lineUnit;

  test('版本与缓存同步 1.0.33 / layout-v10', () {
    expect(File('pubspec.yaml').readAsStringSync(), contains('1.1.0+110'));
    expect(MoliAppInfo.versionLabel, '1.1.0');
    expect(File('README.md').readAsStringSync(), contains('当前版本：1.1.0'));
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src, contains("'layout-v12'"));
    expect(src, contains("'pagination_cache_v11'"));
    expect(src, isNot(contains("'layout-v9'")));
  });

  group('末行同底边：整行化 + 行盒归一 (1)', () {
    List<ContentBlock> probeBlocks() => [
      const ContentBlock.paragraph(
        '正文卷',
        fontScale: 1.2,
        align: ContentTextAlign.end,
        spans: [
          InlineSpanData(start: 0, end: 3, style: InlineStyle(bold: true)),
        ],
      ),
      const ContentBlock.paragraph('那一天太阳落下再也没有升起来。'),
      const ContentBlock.paragraph('***'),
      for (var i = 0; i < 40; i++)
        ContentBlock.paragraph(
          '正文段落$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
          '窗外的雨声一阵一阵，像谁在远处轻轻敲着门环。',
        ),
    ];

    test('截图同构序列：章首页与普通页满页同为整行底边', () {
      for (final s in [
        const ReaderSettings(fontSize: 19, lineHeight: 1.9),
        const ReaderSettings(fontSize: 18, lineHeight: 2.1),
      ]) {
        final st = ReaderStyles(
          settings: s,
          palette: readingPalettes.first,
          fontFamilies: const {},
        );
        final unit = st.lineUnit;
        final pages = paginateBlocks(
          blocks: probeBlocks(),
          styles: st,
          maxWidth: 340,
          maxHeight: unit * 17,
          chapterTitle: '第1章 永夜',
        );
        expect(pages.length, greaterThan(2));
        for (final page in pages.take(pages.length - 1)) {
          expect(
            _used(page),
            closeTo(unit * 17, 0.51),
            reason: '满页 used 必须是整行网格高（fs=${s.fontSize}）',
          );
        }
      }
    });

    test('行盒归一：fontScale/declared lineHeight 只放大字形', () {
      const scaled = ContentBlock.paragraph('正文卷', fontScale: 1.2);
      final style = styles.styleFor(scaled);
      expect(style.fontSize, closeTo(19 * 1.2, 0.01));
      expect(
        style.fontSize! * style.height!,
        closeTo(lineUnit, 0.01),
        reason: '1.2em 字形仍占一整行行盒',
      );
      const tight = ContentBlock.paragraph('紧行高段落', lineHeight: 1.2);
      final tightStyle = styles.styleFor(tight);
      expect(
        tightStyle.fontSize! * tightStyle.height!,
        closeTo(lineUnit, 0.01),
      );
      const small = ContentBlock.paragraph('小字注', fontScale: 0.7);
      final smallStyle = styles.styleFor(small);
      expect(
        smallStyle.fontSize! * smallStyle.height!,
        closeTo(lineUnit, 0.01),
      );
      // span 放大同理：span 行盒 = 整行。
      const spanBlock = ContentBlock.paragraph(
        '普通正文里有大字',
        spans: [
          InlineSpanData(
            start: 5,
            end: 7,
            style: InlineStyle(fontScale: 1.3, bold: true),
          ),
        ],
      );
      final built = styles.buildSpan(spanBlock, 0, spanBlock.text.length);
      final spanStyles = <TextStyle>[];
      built.span.visitChildren((span) {
        if (span is TextSpan && span.style != null) spanStyles.add(span.style!);
        return true;
      });
      final big = spanStyles.where((st) => (st.fontSize ?? 0) > 20);
      expect(big, isNotEmpty);
      for (final st in big) {
        expect(st.fontSize! * st.height!, closeTo(lineUnit, 0.01));
      }
    });

    test('长缩放段分片：每满页整行、末行同底边', () {
      final long = '茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气。' * 60;
      final pages = paginateBlocks(
        blocks: [
          ContentBlock.paragraph(long, fontScale: 1.25),
          for (var i = 0; i < 10; i++)
            ContentBlock.paragraph('后续正文$i。${'雨声敲窗，' * 12}'),
        ],
        styles: styles,
        maxWidth: 340,
        maxHeight: lineUnit * 17,
      );
      expect(pages.length, greaterThan(2));
      for (final page in pages.take(pages.length - 1)) {
        expect(_used(page), closeTo(lineUnit * 17, 0.51));
      }
      // fragment 高本身整行（无盒普通流）。
      for (final page in pages) {
        for (final f in page.fragments) {
          if (f.isOverlay) continue;
          final ratio = f.height / lineUnit;
          expect(ratio, closeTo(ratio.roundToDouble(), 0.02));
        }
      }
    });

    test('盒内文本豁免归一（原书排版优先）', () {
      const boxed = ContentBlock.paragraph(
        '盒内标题',
        backgroundArgb: 0xFF346C9C,
        colorArgb: 0xFFFFFFFF,
        lineHeight: 1.0,
        fontScale: 1.2,
      );
      expect(styles.isGridFlowText(boxed), isFalse);
      // 盒内走 glyph 地板：行盒不被强行拉到整行网格。
      final style = styles.styleFor(boxed);
      expect(style.height, greaterThanOrEqualTo(1.0));
      expect(style.fontSize! * style.height!, lessThan(lineUnit));
    });
  });

  group('药丸：declared 行高 + 分盒 (2)', () {
    test('三盒连排解析：boxGroupId 各自独立、px em 偏移、百越两行', () {
      final blocks = _parseBook(
        _chaCss,
        _cha('沙漠兵团', '沙漠兵团正文。') +
            _cha('农庄', '前身为温室农场。') +
            _cha(
              '百越海峡开发<br/>有限公司',
              '多个玩家机构共同持股。',
              nameStyle: ' style="top: -18px;"',
            ),
      );
      final pills = blocks
          .where(
            (b) =>
                b.positionMode == 'absolute' && b.text.contains('兵团') ||
                b.text.contains('农庄') && b.positionMode == 'absolute' ||
                b.text.contains('百越'),
          )
          .toList();
      expect(pills, hasLength(3));
      final groups = pills.map((b) => b.boxGroupId).toSet();
      expect(groups, hasLength(3), reason: '每个 div.cha 是自己的盒');
      expect(groups.contains(null), isFalse);
      // px 统一换算：-13px = -13/16 em，百越 -18px = -18/16 em。
      expect(pills[0].posTopEm, closeTo(-13 / 16, 0.001));
      expect(pills[2].posTopEm, closeTo(-18 / 16, 0.001));
      // 百越两行是源 <br/> 设计，保留。
      expect(pills[2].text, contains('\n'));
      // 药丸带 containing 盒 id，与盒内正文同组。
      final flow = blocks.where(
        (b) => b.positionMode == null && b.borderColorArgb != null,
      );
      expect(flow.map((b) => b.boxGroupId).toSet(), groups);
      // JSON 往返保真。
      final roundTrip = ContentBlock.fromJson(pills[2].toJson());
      expect(roundTrip.boxGroupId, pills[2].boxGroupId);
      expect(roundTrip.posTopEm, closeTo(-18 / 16, 0.001));
    });

    test('分页：每盒 boxTop/boxBottom 独立、药丸小且不压正文', () {
      final blocks = _parseBook(
        _chaCss,
        _cha('沙漠兵团', '沙漠兵团正文。') +
            _cha('农庄', '前身为温室农场。') +
            _cha(
              '百越海峡开发<br/>有限公司',
              '多个玩家机构共同持股。',
              nameStyle: ' style="top: -18px;"',
            ),
      );
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 340,
        maxHeight: 900,
      );
      final fragments = [for (final p in pages) ...p.fragments];
      final boxedFlow = fragments
          .where(
            (f) => !f.isOverlay && blocks[f.blockIndex].borderColorArgb != null,
          )
          .toList();
      // 三盒各两段：每盒首段 boxTop、末段 boxBottom。
      expect(boxedFlow.where((f) => f.boxTop), hasLength(3));
      expect(boxedFlow.where((f) => f.boxBottom), hasLength(3));
      final pillFrags = fragments
          .where((f) => f.isOverlay && blocks[f.blockIndex].lineHeight != null)
          .toList();
      expect(pillFrags, hasLength(3));
      // 单行药丸 = 15.2x1.0 + 7.1 ≈ 22.3dp；百越两行 ≈ 37.5dp。
      expect(pillFrags[0].visualHeight, closeTo(22.3, 1.5));
      expect(pillFrags[1].visualHeight, closeTo(22.3, 1.5));
      expect(pillFrags[2].visualHeight, closeTo(37.5, 2.0));
      // 锚点：药丸底边在首段文字顶（框顶+padding-top）之上。
      var y = 0.0;
      final fragY = <PageFragment, double>{};
      for (final f in fragments) {
        fragY[f] = y + f.leadingGap;
        y += f.leadingGap + f.height + f.trailingGap;
      }
      for (var i = 0; i < pillFrags.length; i++) {
        final pill = pillFrags[i];
        final firstFlow = boxedFlow[i * 2];
        final frameTop = fragY[firstFlow]!;
        final pillTop = frameTop + blocks[pill.blockIndex].posTopEm! * 19;
        final pillBottom = pillTop + pill.visualHeight;
        final textTop =
            frameTop + styles.boxPaddingTop(blocks[firstFlow.blockIndex]);
        expect(pillBottom, lessThan(textTop), reason: '药丸 $i 底边不压首段正文');
      }
    });

    test('旧书无 groupId：标题 overlay 回退分盒', () {
      ContentBlock pill(String name) => ContentBlock.paragraph(
        name,
        positionMode: 'absolute',
        posTop: -13 / 800,
        posLeft: 0.08,
        backgroundArgb: 0xFF346C9C,
        // 旧入库 stamped border。
        borderColorArgb: 0xFF346C9C,
        boxBorderWidthEm: 0.1875,
        borderStyle: 'double',
        boxPaddingTopEm: 3 / 16,
        boxPaddingBottomEm: 3 / 16,
        boxPaddingLeftEm: 6 / 16,
        boxPaddingRightEm: 6 / 16,
        fontScale: 0.8,
        lineHeight: 1.0,
      );
      ContentBlock flow(String text) => ContentBlock.paragraph(
        text,
        borderColorArgb: 0xFF346C9C,
        boxBorderWidthEm: 0.1875,
        borderStyle: 'double',
        boxPaddingTopEm: 1.25,
        boxPaddingBottomEm: 0.75,
      );
      final blocks = [
        pill('农庄'),
        flow('前身为温室农场。'),
        flow('农庄第二段。'),
        pill('81号钢铁厂'),
        flow('钢铁厂正文。'),
        flow('钢铁厂第二段。'),
      ];
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 340,
        maxHeight: 900,
      );
      final fragments = pages.first.fragments;
      final flowFrags = fragments.where((f) => !f.isOverlay).toList();
      expect(flowFrags[0].boxTop, isTrue);
      expect(flowFrags[1].boxBottom, isTrue, reason: '第一盒在标题 overlay 前闭合');
      expect(flowFrags[2].boxTop, isTrue, reason: '第二盒恢复顶边+padding');
      expect(flowFrags[3].boxBottom, isTrue);
      final overlays = fragments.where((f) => f.isOverlay).toList();
      for (final o in overlays) {
        expect(o.visualHeight, closeTo(22.3, 1.5));
      }
    });

    testWidgets('高 ascent 字体：declared 药丸不被 glyph 地板顶高', (tester) async {
      await tester.runAsync(() async {
        final loader = FontLoader('TallTestFace');
        loader.addFont(rootBundle.load('assets/fonts/NotoSerifSC-VF.ttf'));
        await loader.load();
      });
      final tallStyles = ReaderStyles(
        settings: settings,
        palette: readingPalettes.first,
        fontFamilies: const {'z1': 'TallTestFace'},
      );
      final natural = ReaderStyles.naturalLineHeightRatio(
        const TextStyle(fontFamily: 'TallTestFace', fontSize: 20),
      );
      // 模拟 z1 的宽松 hhea 度量（真机 1.775）；打包宋体同样 >1.2。
      expect(natural, greaterThan(1.2));
      const pill = ContentBlock.paragraph(
        '农庄',
        positionMode: 'absolute',
        posTop: -13 / 800,
        posTopEm: -13 / 16,
        posLeft: 0.08,
        backgroundArgb: 0xFF346C9C,
        colorArgb: 0xFFFFFFFF,
        boxPaddingTopEm: 3 / 16,
        boxPaddingBottomEm: 3 / 16,
        boxPaddingLeftEm: 6 / 16,
        boxPaddingRightEm: 6 / 16,
        fontScale: 0.8,
        fontFamily: 'z1',
        lineHeight: 1.0,
      );
      expect(tallStyles.styleFor(pill).height, 1.0, reason: 'declared 精确生效');
      final pages = paginateBlocks(
        blocks: const [pill],
        styles: tallStyles,
        maxWidth: 340,
        maxHeight: 700,
      );
      final overlay = pages.first.fragments.firstWhere((f) => f.isOverlay);
      expect(overlay.visualHeight, closeTo(22.3, 1.5));
      // flow 盒内标题仍走 glyph 地板（1.0.31 防裁切不回归）。
      const boxedTitle = ContentBlock.paragraph(
        '蓝标题',
        backgroundArgb: 0xFF346C9C,
        colorArgb: 0xFFFFFFFF,
        fontFamily: 'z1',
        lineHeight: 1.0,
      );
      expect(
        tallStyles.styleFor(boxedTitle).height,
        greaterThanOrEqualTo(natural - 0.01),
      );
    });
  });

  group('6 列表格：列宽/shrink/切片/rowspan (3)', () {
    String tableBody() {
      final long = '让巨石城尝到贸易顺差甜头，债务逐渐扩展到五点一亿筹码。';
      return '<table border="1" class="duokan-table-interactive">'
          '<tr><th colspan="6">巨石城经济战纲要</th></tr>'
          '<tr><td colspan="6">联盟跟巨石城借款2亿筹码，分80年期归还</td></tr>'
          '<tr><th colspan="6">第一年还息前</th></tr>'
          '<tr><td rowspan="3" width="30%">闭门会议，三张牌的部署与节奏安排说明文字</td>'
          '<td width="10%">第一张</td><td width="40%">2亿筹码贷款</td>'
          '<td width="40%">$long</td>'
          '<td colspan="2" rowspan="2">楚光开始预测后续的连锁反应与各方态度变化</td></tr>'
          '<tr><td>第二张</td><td>发行联合债券募集资金</td>'
          '<td>联盟债务逐渐扩展到五点一亿的过程中，各方都在观望。</td></tr>'
          '<tr><td>第三张</td><td>让巨石城的老爷们先尝到甜头</td>'
          '<td>老爷们迫不及待地想要扩大规模</td>'
          '<td colspan="2">这张牌本来就是为他们准备的。</td></tr>'
          '</table>';
    }

    test('解析：border-collapse/padding/fontScale/源色/字体/列宽声明', () {
      final blocks = _parseBook(_tableCss, tableBody());
      final table = blocks.firstWhere((b) => b.isTable);
      expect(table.tableBorderCollapse, isTrue);
      final th = table.tableRows[0].cells[0];
      expect(th.backgroundArgb, 0xFFFFE0C9);
      expect(th.colorArgb, 0xFFFF002D);
      expect(th.fontScale, closeTo(2.0, 0.01));
      expect(th.fontFamily, 'ht');
      expect(th.paddingHorizontalEm, closeTo(5 / 16, 0.001));
      expect(th.verticalAlign, 'middle');
      final td = table.tableRows[3].cells[3];
      expect(td.fontScale, closeTo(1.5, 0.01));
      expect(td.paddingHorizontalEm, closeTo(10 / 16, 0.001));
      expect(td.widthFraction, closeTo(0.4, 0.001));
      expect(td.align, ContentTextAlign.center);
      // rowspan 感知列号：行5 三格实际列 1/2/3。
      expect(tableCellColumns(table)[4], [1, 2, 3]);
      expect(tableCellColumns(table)[5], [1, 2, 3, 4]);
      // JSON 往返。
      final rt = ContentBlock.fromJson(table.toJson());
      expect(rt.tableBorderCollapse, isTrue);
      expect(rt.tableRows[0].cells[0].fontFamily, 'ht');
      expect(
        rt.tableRows[3].cells[3].paddingHorizontalEm,
        closeTo(10 / 16, 0.001),
      );
    });

    test('列宽归一化保比例 + 整表缩放可读下限，不再一字一行', () {
      final blocks = _parseBook(_tableCss, tableBody());
      final table = blocks.firstWhere((b) => b.isTable);
      final layout = styles.tableLayout(table, 325);
      expect(layout.columnWidths, hasLength(6));
      // 30:10:40:40 比例保留（120% 归一化，不整表丢弃）。
      expect(
        layout.columnWidths[0] / layout.columnWidths[2],
        closeTo(30 / 40, 0.02),
      );
      expect(
        layout.columnWidths[1] / layout.columnWidths[2],
        closeTo(10 / 40, 0.02),
      );
      expect(
        layout.columnWidths[3] / layout.columnWidths[2],
        closeTo(1.0, 0.02),
      );
      // shrink 含 td 1.5em：最窄 wrapping 列容 4 字形，有效字号 ~13dp（高于 9dp 可读下限）。
      final tdFont = 19 * 1.5 * layout.fontShrink;
      expect(tdFont, inInclusiveRange(11.5, 14.5));
      expect(layout.fontShrink, lessThan(0.5));
      // 行4 不再 1400dp / 整章 22 页量级。
      expect(layout.rowHeights[3], lessThan(260));
      expect(layout.totalHeight, lessThan(900));
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 325,
        maxHeight: 612,
      );
      expect(pages.length, lessThanOrEqualTo(3));
    });

    test('超高行切片对齐主导格行高，不裁字', () {
      final huge = '这是一个非常长的单元格内容，用来撑高整行。' * 80;
      final table = ContentBlock.table([
        TableRowData([
          TableCellData(
            text: huge,
            fontScale: 1.5,
            paddingHorizontalEm: 10 / 16,
            paddingVerticalEm: 10 / 16,
          ),
          const TableCellData(text: '短格', fontScale: 1.5),
        ]),
      ]);
      final layout = styles.tableLayout(table, 325);
      final unit = layout.rowSliceUnits[0];
      final pad = layout.rowSlicePads[0];
      expect(unit, greaterThan(0));
      final pages = paginateBlocks(
        blocks: [table],
        styles: styles,
        maxWidth: 325,
        maxHeight: 360,
      );
      final slices = [
        for (final p in pages)
          for (final f in p.fragments)
            if (f.tableRowEnd > f.tableRowStart) f,
      ];
      expect(slices.length, greaterThan(1));
      for (var i = 0; i < slices.length; i++) {
        final f = slices[i];
        if (f.sliceOffset > 0) {
          final k = (f.sliceOffset - pad) / unit;
          expect(k, closeTo(k.roundToDouble(), 0.02), reason: '切口在整行线上');
        }
        if (i < slices.length - 1) {
          final content = f.height; // topPad 0
          final lines = ((content - (f.sliceOffset == 0 ? pad : 0)) / unit);
          expect(lines, closeTo(lines.roundToDouble(), 0.02));
          expect(f.height, lessThanOrEqualTo(360.5));
        }
      }
    });

    test('rowspan 跨页：分页行区间连续 + 绘制重绘结构', () {
      final blocks = _parseBook(_tableCss, tableBody());
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 325,
        maxHeight: 300,
      );
      final ranges = [
        for (final p in pages)
          for (final f in p.fragments)
            if (f.tableRowEnd > f.tableRowStart)
              (f.tableRowStart, f.tableRowEnd),
      ];
      // 行区间无缺口地覆盖全表。
      var covered = 0;
      for (final (a, b) in ranges) {
        expect(a, covered);
        covered = b;
      }
      expect(covered, 6);
      final src = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(src, contains('Rowspan cells that started before this fragment'));
      expect(src, contains('tableBorderCollapse'));
      expect(src, contains('cellPaddingFor'));
    });
  });

  group('边距独立 (4)', () {
    test('首次调正文左冻结同侧跟随者，之后独立', () {
      const s = ReaderSettings();
      final next = s.adjustBodyMarginLeft(40, 390);
      expect(next.marginLeft, 40);
      expect(next.headerMarginLeft, 24, reason: '冻结为当前有效值');
      expect(next.footerMarginLeft, 24);
      expect(next.marginRight, isNull);
      expect(next.headerMarginRight, isNull);
      expect(next.marginTop, isNull);
      // 之后再调正文左，页眉/页脚不动。
      final again = next.adjustBodyMarginLeft(30, 390);
      expect(again.marginLeft, 30);
      expect(again.headerMarginLeft, 24);
      expect(again.footerMarginLeft, 24);
      // 已显式跟随者不被改写。
      const explicit = ReaderSettings(headerMarginLeft: 12);
      expect(explicit.adjustBodyMarginLeft(40, 390).headerMarginLeft, 12);
      // 右侧对称。
      final right = s.adjustBodyMarginRight(44, 390);
      expect(right.marginRight, 44);
      expect(right.headerMarginRight, 24);
      expect(right.footerMarginRight, 24);
      expect(right.headerMarginLeft, isNull);
      // 几何层：调正文左后页眉左位置不变。
      expect(next.effectiveHeaderMarginLeft(390), 24);
      // JSON 往返冻结值保真。
      final rt = ReaderSettings.decode(next.encode());
      expect(rt.headerMarginLeft, 24);
      expect(rt.marginLeft, 40);
    });

    test('单字段复位只清自己；恢复自动扩到 12 条', () {
      const s = ReaderSettings(
        marginTop: 20,
        marginBottom: 22,
        marginLeft: 30,
        marginRight: 32,
        headerMarginTop: 8,
        headerMarginBottom: 9,
        headerMarginLeft: 12,
        headerMarginRight: 13,
        footerMarginTop: 10,
        footerMarginBottom: 11,
        footerMarginLeft: 14,
        footerMarginRight: 15,
        titleMarginTop: 18,
      );
      final cleared = s.copyWith(clearHeaderMarginLeft: true);
      expect(cleared.headerMarginLeft, isNull);
      expect(cleared.marginLeft, 30);
      expect(cleared.footerMarginLeft, 14);
      final reset = s.resetMarginsToAuto();
      expect(reset.marginTop, isNull);
      expect(reset.marginBottom, isNull);
      expect(reset.marginLeft, isNull);
      expect(reset.marginRight, isNull);
      expect(reset.headerMarginTop, 0);
      expect(reset.headerMarginBottom, 6);
      expect(reset.headerMarginLeft, isNull);
      expect(reset.headerMarginRight, isNull);
      expect(reset.footerMarginTop, 6);
      expect(reset.footerMarginBottom, 0);
      expect(reset.footerMarginLeft, isNull);
      expect(reset.footerMarginRight, isNull);
      expect(reset.titleMarginTop, 18, reason: '标题边距在信息页，不动');
    });

    testWidgets('边距页：标识可见、调正文左不动跟随者、长按复位', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var current = const ReaderSettings();
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ReaderInterfacePanel(
                settings: current,
                onChanged: (next) => setState(() => current = next),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('更多排版'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('边距'));
      await tester.tap(find.text('边距'));
      await tester.pumpAndSettle();
      expect(find.text('跟随正文'), findsNWidgets(4));
      expect(find.text('自动'), findsNWidgets(4));
      // 正文左边距是第二个「左边距增大」（页眉/正文/页脚）。
      await tester.tap(find.byTooltip('左边距增大').at(1));
      await tester.pumpAndSettle();
      expect(current.marginLeft, 25);
      expect(current.headerMarginLeft, 24, reason: '冻结不动');
      expect(current.footerMarginLeft, 24);
      expect(find.text('跟随正文'), findsNWidgets(2));
      // 长按页眉左边距行复位为跟随。
      await tester.longPress(find.text('左边距').first);
      await tester.pumpAndSettle();
      expect(current.headerMarginLeft, isNull);
      expect(current.marginLeft, 25, reason: '单字段复位不牵连正文');
      expect(tester.takeException(), isNull);
    });
  });

  group('目录正倒序 + 关闭按钮 (5)', () {
    test('tocDescending 持久化往返', () {
      const s = ReaderSettings(tocDescending: true);
      expect(ReaderSettings.decode(s.encode()).tocDescending, isTrue);
      expect(
        ReaderSettings.decode(const ReaderSettings().encode()).tocDescending,
        isFalse,
      );
      expect(s.copyWith(tocDescending: false).tocDescending, isFalse);
    });

    testWidgets('倒序定位当前章、切换正序、选章回真实下标、无 ✕', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      final metas = [
        for (var i = 0; i < 60; i++)
          ChapterMeta(index: i, title: '第${i + 1}章', wordCount: 100),
      ];
      bool? orderChanged;
      int? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: ContentsSheet(
              metas: metas,
              currentIndex: 30,
              repository: repo,
              book: const Book(
                id: 'a',
                title: '测试书',
                author: '作者',
                format: 'txt',
                fileName: 'a.txt',
                totalWords: 1000,
                addedAt: 0,
                sourceBytes: 0,
              ),
              chapterTitleAt: (i) => metas[i].title,
              tocDescending: true,
              onTocOrderChanged: (v) => orderChanged = v,
              onSelectChapter: (i) => selected = i,
              onSelectBookmark: (_) {},
              onSelectHighlight: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('关闭'), findsNothing, reason: '目录 ✕ 已删');
      expect(find.text('倒序'), findsOneWidget);
      // 倒序下仍定位到当前章（第31章可见，上方是第32章）。
      expect(find.text('第31章'), findsOneWidget);
      final y31 = tester.getTopLeft(find.text('第31章')).dy;
      final y32 = tester.getTopLeft(find.text('第32章')).dy;
      expect(y32, lessThan(y31), reason: '倒序：新章在上');
      // 滚离后回到当前章（倒序下目标行正确）。
      await tester.drag(
        find.byKey(const ValueKey('toc-list')),
        const Offset(0, -2400),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('回到当前章'));
      await tester.pumpAndSettle();
      expect(find.text('第31章'), findsOneWidget);
      // 切正序：回调持久化 + 当前章仍可见 + 顺序翻转。
      await tester.tap(find.byKey(const ValueKey('toc-order-toggle')));
      await tester.pumpAndSettle();
      expect(orderChanged, isFalse);
      expect(find.text('正序'), findsOneWidget);
      expect(find.text('第31章'), findsOneWidget);
      final y31b = tester.getTopLeft(find.text('第31章')).dy;
      final y32b = tester.getTopLeft(find.text('第32章')).dy;
      expect(y31b, lessThan(y32b), reason: '正序：旧章在上');
      // 选章回真实下标。
      await tester.tap(find.text('第32章'));
      await tester.pumpAndSettle();
      expect(selected, 31);
      expect(tester.takeException(), isNull);
    });

    test('抽屉/弹窗关闭按钮删净，功能性删除/清除保留', () {
      final reader = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(reader, isNot(contains("tooltip: '关闭图片菜单'")));
      expect(reader, isNot(contains("tooltip: '关闭脚注'")));
      expect(reader, isNot(contains("child: const Text('完成')")));
      // 功能性保留：删除书签 / 取消选文。书签列表已迁入图书馆功能页。
      expect(
        File('lib/features/library/bookmarks_list.dart').readAsStringSync(),
        contains("tooltip: '删除书签："),
      );
      expect(reader, contains("tooltip: '取消选文'"));
      final contents = File('lib/features/reader/contents_sheet.dart')
          .readAsStringSync();
      expect(contents, isNot(contains('Icons.close_rounded')));
      final exportText = File('lib/widgets/export_text.dart')
          .readAsStringSync();
      expect(exportText, isNot(contains("tooltip: '关闭'")));
      // 搜索清除是功能性按钮，保留；书架搜索已迁到独立页面。
      expect(
        File('lib/features/library/shelf_search_screen.dart')
            .readAsStringSync(),
        contains("tooltip: '清除'"),
      );
      expect(
        File('lib/features/reader/book_search_screen.dart').readAsStringSync(),
        contains("tooltip: '清除搜索词'"),
      );
    });
  });
}
