import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

/// Builds a one-chapter EPUB in memory around [body] markup.
Uint8List buildEpub({
  required String body,
  String css = '',
  String headExtra = '',
  String? tocTitle,
  Map<String, Object> extraFiles = const {},
}) {
  final archive = Archive();
  void add(String path, Object content) {
    final bytes = content is String
        ? Uint8List.fromList(utf8.encode(content))
        : content as Uint8List;
    archive.add(ArchiveFile.bytes(path, bytes));
  }

  add('mimetype', 'application/epub+zip');
  add(
    'META-INF/container.xml',
    '<?xml version="1.0"?><container version="1.0" '
        'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles><rootfile full-path="OEBPS/content.opf" '
        'media-type="application/oebps-package+xml"/></rootfiles></container>',
  );
  final manifest = StringBuffer(
    '<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>',
  );
  if (css.isNotEmpty) {
    manifest.write('<item id="css" href="style.css" media-type="text/css"/>');
    add('OEBPS/style.css', css);
  }
  if (tocTitle != null) {
    manifest.write(
      '<item id="nav" href="nav.xhtml" '
      'media-type="application/xhtml+xml" properties="nav"/>',
    );
    add(
      'OEBPS/nav.xhtml',
      '<html xmlns="http://www.w3.org/1999/xhtml" '
          'xmlns:epub="http://www.idpf.org/2007/ops"><body>'
          '<nav epub:type="toc"><ol><li>'
          '<a href="ch1.xhtml">$tocTitle</a>'
          '</li></ol></nav></body></html>',
    );
  }
  var extraIndex = 0;
  for (final entry in extraFiles.entries) {
    final ext = entry.key.split('.').last.toLowerCase();
    final mime = switch (ext) {
      'svg' => 'image/svg+xml',
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'css' => 'text/css',
      _ => 'application/octet-stream',
    };
    manifest.write(
      '<item id="extra${extraIndex++}" href="${entry.key}" '
      'media-type="$mime"/>',
    );
    add('OEBPS/${entry.key}', entry.value);
  }
  add(
    'OEBPS/content.opf',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
        'unique-identifier="book-id">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:identifier id="book-id">urn:uuid:rich-test</dc:identifier>'
        '<dc:title>富文本测试书</dc:title><dc:creator>测试</dc:creator>'
        '<dc:language>zh-CN</dc:language></metadata>'
        '<manifest>$manifest</manifest>'
        '<spine><itemref idref="ch1"/></spine></package>',
  );
  add(
    'OEBPS/ch1.xhtml',
    '<?xml version="1.0" encoding="utf-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml" '
        'xmlns:xlink="http://www.w3.org/1999/xlink">'
        '<head><title>第一章</title>$headExtra</head>'
        '<body>$body</body></html>',
  );
  return ZipEncoder().encodeBytes(archive);
}

ParsedBook parseBody(
  String body, {
  String css = '',
  String headExtra = '',
  String? tocTitle,
  Map<String, Object> extraFiles = const {},
}) {
  return EpubParser.parse(
    bytes: buildEpub(
      body: body,
      css: css,
      headExtra: headExtra,
      tocTitle: tocTitle,
      extraFiles: extraFiles,
    ),
    fileName: 'rich.epub',
    fileHash: 'rich-hash',
  );
}

List<ContentBlock> blocksOf(
  String body, {
  String css = '',
  String headExtra = '',
  String? tocTitle,
  Map<String, Object> extraFiles = const {},
}) => parseBody(
  body,
  css: css,
  headExtra: headExtra,
  tocTitle: tocTitle,
  extraFiles: extraFiles,
).chapters.first.blocks;

ContentBlock blockWith(List<ContentBlock> blocks, String text) =>
    blocks.firstWhere((b) => b.text.contains(text));

InlineSpanData spanWith(ContentBlock block, String text) {
  return block.spans.firstWhere(
    (s) => block.text.substring(s.start, s.end).contains(text),
  );
}

void main() {
  group('content model JSON compatibility', () {
    test('old-format JSON decodes with rich defaults', () {
      final blocks = decodeBlocks(
        '[{"t":"paragraph","x":"旧段落"},'
        '{"t":"heading","x":"旧标题","l":1},'
        '{"t":"quote","x":"旧引用"},'
        '{"t":"divider"},'
        '{"t":"image","a":3,"x":"图","k":"background"}]',
      );
      expect(blocks, hasLength(5));
      expect(blocks[0].spans, isEmpty);
      expect(blocks[0].align, isNull);
      expect(blocks[0].colorArgb, isNull);
      expect(blocks[0].backgroundArgb, isNull);
      expect(blocks[0].fontScale, isNull);
      expect(blocks[0].firstLineIndentEm, isNull);
      expect(blocks[0].isListItem, isFalse);
      expect(blocks[0].isTable, isFalse);
      expect(blocks[0].isSvg, isFalse);
      expect(blocks[1].level, 1);
      expect(blocks[4].assetId, 3);
      expect(blocks[4].imageRole, 'background');
    });

    test('plain blocks serialise exactly like the old format', () {
      expect(const ContentBlock.paragraph('你好').toJson(), {
        't': 'paragraph',
        'x': '你好',
      });
      expect(const ContentBlock.heading('题', level: 2).toJson(), {
        't': 'heading',
        'x': '题',
        'l': 2,
      });
      expect(const ContentBlock.divider().toJson(), {'t': 'divider'});
    });

    test('rich block round-trips through JSON', () {
      final original = ContentBlock.listItem(
        '红字加粗',
        kind: ListKind.ordered,
        depth: 1,
        marker: '3.',
        index: 3,
        spans: const [
          InlineSpanData(
            start: 0,
            end: 2,
            style: InlineStyle(colorArgb: 0xFFCC0000, bold: true),
          ),
          InlineSpanData(
            start: 2,
            end: 4,
            style: InlineStyle(
              backgroundArgb: 0xFFFFFF00,
              baselineShift: 1,
              fontScale: 0.8,
              linkHref: 'ch2.xhtml#n1',
            ),
          ),
        ],
        align: ContentTextAlign.center,
        colorArgb: 0xFF333333,
        backgroundArgb: 0xFFEEEEFF,
        borderColorArgb: 0xFF9999CC,
        fontScale: 1.2,
        anchorId: 'item-3',
      );
      final decoded = decodeBlocks(encodeBlocks([original])).single;
      expect(decoded.text, '红字加粗');
      expect(decoded.isListItem, isTrue);
      expect(decoded.listKind, ListKind.ordered);
      expect(decoded.listDepth, 1);
      expect(decoded.listMarker, '3.');
      expect(decoded.listIndex, 3);
      expect(decoded.spans, original.spans);
      expect(decoded.align, ContentTextAlign.center);
      expect(decoded.colorArgb, 0xFF333333);
      expect(decoded.backgroundArgb, 0xFFEEEEFF);
      expect(decoded.borderColorArgb, 0xFF9999CC);
      expect(decoded.fontScale, 1.2);
      expect(decoded.anchorId, 'item-3');
      // remapAssetIds (repository remap) must not drop rich fields.
      final table = ContentBlock.table(const [
        TableRowData([
          TableCellData(text: '甲', header: true, colSpan: 2),
          TableCellData(text: '乙', backgroundArgb: 0xFFDDEEFF),
        ]),
      ], borderColorArgb: 0xFF999999);
      final decodedTable = decodeBlocks(encodeBlocks([table])).single;
      expect(decodedTable.isTable, isTrue);
      expect(decodedTable.text, '甲\t乙');
      expect(decodedTable.tableRows.single.cells.first.header, isTrue);
      expect(decodedTable.tableRows.single.cells.first.colSpan, 2);
      expect(
        decodedTable.tableRows.single.cells.last.backgroundArgb,
        0xFFDDEEFF,
      );
      final svg = ContentBlock.image(
        null,
        text: '示意图',
        imageMimeType: 'image/svg+xml',
        svgText: '<svg><circle r="1"/></svg>',
        aspectRatio: 2,
      );
      final decodedSvg = decodeBlocks(encodeBlocks([svg])).single;
      expect(decodedSvg.isSvg, isTrue);
      expect(decodedSvg.svgText, contains('<circle'));
      expect(decodedSvg.aspectRatio, 2);
    });

    test('unknown future block type degrades to paragraph', () {
      final blocks = decodeBlocks('[{"t":"video","x":"片段"}]');
      expect(blocks.single.type, BlockType.paragraph);
      expect(blocks.single.text, '片段');
    });

    test('spansInRange clips to a page fragment', () {
      const block = ContentBlock.paragraph(
        '0123456789',
        spans: [
          InlineSpanData(start: 2, end: 8, style: InlineStyle(bold: true)),
        ],
      );
      final clipped = block.spansInRange(5, 20).single;
      expect((clipped.start, clipped.end), (5, 8));
      expect(block.spansInRange(8, 10), isEmpty);
    });
  });

  group('font colour', () {
    test('inline style, CSS class and font color become spans', () {
      final blocks = blocksOf(
        '<p>普通<span style="color:#c00">红字</span>尾</p>'
        '<p><span class="blue">蓝字</span></p>'
        '<p><font color="green">绿字</font></p>',
        css: '.blue { color: rgb(0, 0, 255); }',
      );
      final red = spanWith(blocks[0], '红字');
      expect(blocks[0].text, '普通红字尾');
      expect((red.start, red.end), (2, 4));
      expect(red.style.colorArgb, 0xFFCC0000);
      expect(spanWith(blocks[1], '蓝字').style.colorArgb, 0xFF0000FF);
      expect(spanWith(blocks[2], '绿字').style.colorArgb, 0xFF008000);
    });

    test('block colour is carried once, not as a full span', () {
      final blocks = blocksOf(
        '<p style="color: rgb(0,128,255)">整段蓝</p>'
        '<div style="color:#800080"><p>继承紫</p></div>',
      );
      expect(blocks[0].colorArgb, 0xFF0080FF);
      expect(blocks[0].spans, isEmpty);
      expect(blocks[1].colorArgb, 0xFF800080);
      expect(blocks[1].spans, isEmpty);
    });

    test('rgba alpha, hsl and hex-with-alpha parse to ARGB', () {
      final blocks = blocksOf(
        '<p><span style="color: rgba(255,0,0,0.5)">半</span>'
        '<span style="color: hsl(120, 100%, 25%)">绿</span>'
        '<span style="color: #00ff0080">透</span></p>',
      );
      expect(spanWith(blocks[0], '半').style.colorArgb, 0x80FF0000);
      expect(spanWith(blocks[0], '绿').style.colorArgb, 0xFF008000);
      expect(spanWith(blocks[0], '透').style.colorArgb, 0x8000FF00);
    });

    test('cascade: specificity, inline style and !important', () {
      final blocks = blocksOf(
        '<p><span class="a" id="x">甲</span>'
        '<span class="a" style="color: green">乙</span>'
        '<span class="b" style="color: green">丙</span></p>',
        css:
            '.a { color: blue; } #x { color: red; } '
            '.b { color: purple !important; }',
      );
      expect(spanWith(blocks[0], '甲').style.colorArgb, 0xFFFF0000);
      expect(spanWith(blocks[0], '乙').style.colorArgb, 0xFF008000);
      expect(spanWith(blocks[0], '丙').style.colorArgb, 0xFF800080);
    });

    test('descendant selector and document <style> apply', () {
      final blocks = blocksOf(
        '<div class="note"><p><span>注</span></p></div><p><span>外</span></p>',
        headExtra: '<style>.note span { color: teal; }</style>',
      );
      expect(spanWith(blocks[0], '注').style.colorArgb, 0xFF008080);
      expect(blocks[1].spans, isEmpty);
    });
  });

  group('background colour boxes', () {
    test('div colour box propagates background and border to paragraphs', () {
      final blocks = blocksOf(
        '<div style="background-color:#eef; border:1px solid #99c">'
        '<p>框内一</p><p>框内二</p></div><p>框外</p>',
      );
      expect(blocks[0].backgroundArgb, 0xFFEEEEFF);
      expect(blocks[0].borderColorArgb, 0xFF9999CC);
      expect(blocks[1].backgroundArgb, 0xFFEEEEFF);
      expect(blocks[2].backgroundArgb, isNull);
    });

    test('span highlight, p background and blockquote box', () {
      final blocks = blocksOf(
        '<p>前<span style="background-color: yellow">高亮</span>后</p>'
        '<p style="background: #ffe4e1">整段底色</p>'
        '<blockquote style="background-color:#f5f5f5;'
        ' border-left: 3px solid #999"><p>引文</p></blockquote>',
      );
      expect(spanWith(blocks[0], '高亮').style.backgroundArgb, 0xFFFFFF00);
      expect(blocks[1].backgroundArgb, 0xFFFFE4E1);
      expect(blocks[2].type, BlockType.quote);
      expect(blocks[2].backgroundArgb, 0xFFF5F5F5);
      expect(blocks[2].borderColorArgb, 0xFF999999);
    });

    test('CSS class box from stylesheet', () {
      final blocks = blocksOf(
        '<div class="system"><p>【系统提示】</p></div>',
        css: '.system { background-color: #222; color: #eee; }',
      );
      expect(blocks.single.backgroundArgb, 0xFF222222);
      expect(blocks.single.colorArgb, 0xFFEEEEEE);
    });
  });

  group('inline semantics', () {
    test('bold italic underline strike sub sup small code mark link', () {
      final blocks = blocksOf(
        '<p><b>粗</b><i>斜</i><b><i>粗斜</i></b><u>下</u><s>删</s>'
        'H<sub>2</sub>O x<sup>2</sup><small>小</small><code>码</code>'
        '<mark>记</mark><a href="ch2.xhtml#n1">链</a></p>',
      );
      final block = blocks.single;
      expect(spanWith(block, '粗').style.bold, isTrue);
      expect(spanWith(block, '斜').style.italic, isTrue);
      final both = spanWith(block, '粗斜').style;
      expect(both.bold && both.italic, isTrue);
      expect(spanWith(block, '下').style.underline, isTrue);
      expect(spanWith(block, '删').style.strikethrough, isTrue);
      expect(spanWith(block, '2').style.baselineShift, -1);
      final sup = block.spans.lastWhere((s) => s.style.baselineShift == 1);
      expect(block.text.substring(sup.start, sup.end), '2');
      expect(spanWith(block, '小').style.fontScale, closeTo(0.85, 0.001));
      expect(spanWith(block, '码').style.monospace, isTrue);
      expect(spanWith(block, '记').style.backgroundArgb, isNotNull);
      final link = spanWith(block, '链').style;
      expect(link.linkHref, 'OEBPS/ch2.xhtml#n1');
      expect(link.linkKind, 'internal');
      expect(link.underline, isTrue);
    });

    test('CSS can cancel tag defaults; font size attr scales', () {
      final blocks = blocksOf(
        '<p><b class="plain">不粗</b>'
        '<a class="plain" href="#x">无下划线</a>'
        '<font size="+2">大字</font></p>',
        css: '.plain { font-weight: normal; text-decoration: none; }',
      );
      final block = blocks.single;
      expect(
        block.spans.where((s) => block.text.substring(s.start, s.end) == '不粗'),
        isEmpty,
      );
      final link = spanWith(block, '无下划线').style;
      expect(link.linkHref, '#x');
      expect(link.underline, isFalse);
      expect(spanWith(block, '大字').style.fontScale, closeTo(1.5, 0.001));
    });

    test('relative font-size in em and percent', () {
      final blocks = blocksOf(
        '<p style="font-size:1.25em">大段<span style="font-size:80%">小字</span></p>',
      );
      expect(blocks.single.fontScale, closeTo(1.25, 0.001));
      expect(
        spanWith(blocks.single, '小字').style.fontScale,
        closeTo(0.8, 0.001),
      );
    });
  });

  group('block layout', () {
    test('alignment, indent and heading levels', () {
      final blocks = blocksOf(
        '<h1>一级</h1><h3 style="text-align:center">三级居中</h3>'
        '<p align="right">右对齐</p>'
        '<p style="text-align:justify; text-indent:0">两端无缩进</p>'
        '<p style="text-indent:32px">缩进两字</p>'
        '<center><p>居中段</p></center>',
        tocTitle: '目录题',
      );
      expect(blocks[0].type, BlockType.heading);
      expect(blocks[0].level, 1);
      expect(blocks[1].level, 3);
      expect(blocks[1].align, ContentTextAlign.center);
      expect(blocks[2].align, ContentTextAlign.end);
      expect(blocks[2].firstLineIndentEm, 0);
      expect(blocks[3].align, ContentTextAlign.justify);
      expect(blocks[3].firstLineIndentEm, 0);
      expect(blocks[4].firstLineIndentEm, closeTo(2, 0.001));
      expect(blocks[5].align, ContentTextAlign.center);
    });

    test('hr colour, quote merging with span offsets, br and pre', () {
      final blocks = blocksOf(
        '<blockquote><p>第一行</p><p>第二<b>粗</b>行</p></blockquote>'
        '<hr style="border-color:#c00"/>'
        '<p>上句<br/>下句</p>'
        '<pre>  保留  空格\n第二行</pre>',
      );
      expect(blocks[0].type, BlockType.quote);
      expect(blocks[0].text, '第一行\n第二粗行');
      final bold = spanWith(blocks[0], '粗');
      expect((bold.start, bold.end), (6, 7));
      expect(blocks[1].type, BlockType.divider);
      expect(blocks[1].colorArgb, 0xFFCC0000);
      expect(blocks[2].text, '上句\n下句');
      expect(blocks[3].preformatted, isTrue);
      expect(blocks[3].text, '  保留  空格\n第二行');
    });

    test('figure caption is centred and smaller; dl terms', () {
      final blocks = blocksOf(
        '<figure><img src="pic.png" alt="图"/><figcaption>图注</figcaption></figure>'
        '<dl><dt>词条</dt><dd>解释</dd></dl>',
        extraFiles: {'pic.png': base64Decode(_png1x1)},
      );
      final image = blocks.firstWhere((b) => b.type == BlockType.image);
      expect(image.imageCaption, '图注');
      final dt = blockWith(blocks, '词条');
      expect(spanWith(dt, '词条').style.bold, isTrue);
      expect(blockWith(blocks, '解释').firstLineIndentEm, 2);
    });

    test('hidden content is skipped, aside/header kept', () {
      final blocks = blocksOf(
        '<p style="display:none">隐藏一</p>'
        '<p hidden>隐藏二</p>'
        '<p class="ghost">隐藏三</p>'
        '<aside><p>旁注保留</p></aside>'
        '<header><p>页眉保留</p></header>',
        css: '.ghost { visibility: hidden; }',
      );
      final all = blocks.map((b) => b.text).join();
      expect(all, isNot(contains('隐藏')));
      expect(all, contains('旁注保留'));
      expect(all, contains('页眉保留'));
    });
  });

  group('lists', () {
    test('unordered, nested and markerless items', () {
      final blocks = blocksOf(
        '<ul><li>甲</li><li>乙<ul><li>乙一</li><li>乙二</li></ul></li>'
        '<li>丙</li></ul>'
        '<ul style="list-style:none"><li>无标记</li></ul>',
      );
      final items = blocks.where((b) => b.isListItem).toList();
      expect(items.map((b) => b.text), ['甲', '乙', '乙一', '乙二', '丙', '无标记']);
      expect(items.map((b) => b.listMarker), ['•', '•', '•', '•', '•', '']);
      expect(items.map((b) => b.listDepth), [0, 0, 1, 1, 0, 0]);
      expect(items.every((b) => b.listKind == ListKind.unordered), isTrue);
    });

    test('ordered start, type, value and reversed', () {
      final blocks = blocksOf(
        '<ol start="3"><li>三</li><li value="7">七</li><li>八</li></ol>'
        '<ol type="a"><li>甲</li><li>乙</li></ol>'
        '<ol type="I" reversed><li>二</li><li>一</li></ol>',
      );
      final items = blocks.where((b) => b.isListItem).toList();
      expect(items.map((b) => b.listMarker), [
        '3.',
        '7.',
        '8.',
        'a.',
        'b.',
        'II.',
        'I.',
      ]);
      expect(items.map((b) => b.listIndex), [3, 7, 8, 1, 2, 2, 1]);
    });

    test('list item keeps colour box and inline styles', () {
      final blocks = blocksOf(
        '<ul><li style="background-color:#efe">项<b>粗</b></li></ul>',
      );
      final item = blocks.single;
      expect(item.isListItem, isTrue);
      expect(item.backgroundArgb, 0xFFEEFFEE);
      expect(spanWith(item, '粗').style.bold, isTrue);
      expect(item.firstLineIndentEm, isNull);
    });
  });

  group('tables', () {
    test('caption, header, spans, cell colour and text fallback', () {
      final blocks = blocksOf(
        '<table border="1"><caption>成绩表</caption>'
        '<tr><th colspan="2">姓名</th><th>分数</th></tr>'
        '<tr><td style="background-color:#ddeeff; text-align:right">'
        '<b>小明</b></td><td>男</td><td>98</td></tr></table>',
      );
      final caption = blockWith(blocks, '成绩表');
      expect(caption.align, ContentTextAlign.center);
      final table = blocks.firstWhere((b) => b.isTable);
      expect(table.text, '姓名\t分数\n小明\t男\t98');
      expect(table.borderColorArgb, isNotNull);
      expect(table.tableRows, hasLength(2));
      final header = table.tableRows[0].cells.first;
      expect(header.header, isTrue);
      expect(header.colSpan, 2);
      final cell = table.tableRows[1].cells.first;
      expect(cell.backgroundArgb, 0xFFDDEEFF);
      expect(cell.align, ContentTextAlign.end);
      expect(cell.spans.single.style.bold, isTrue);
      expect(
        cell.text.substring(cell.spans.single.start, cell.spans.single.end),
        '小明',
      );
    });
  });

  group('SVG and images', () {
    test('inline svg is sanitised and carries title/aspect', () {
      final blocks = blocksOf(
        '<p>前文</p>'
        '<svg viewBox="0 0 200 100" onload="alert(1)">'
        '<title>示意图</title><script>alert(2)</script>'
        '<circle cx="50" cy="50" r="40" fill="red"/>'
        '<image href="https://example.com/x.png"/>'
        '<a href="javascript:alert(3)"><rect width="10" height="10"/></a>'
        '</svg><p>后文</p>',
      );
      final svg = blocks.firstWhere((b) => b.isSvg);
      expect(svg.type, BlockType.image);
      expect(svg.assetId, isNull);
      expect(svg.text, '示意图');
      expect(svg.aspectRatio, closeTo(2, 0.001));
      expect(svg.svgText, contains('<circle'));
      expect(svg.svgText, isNot(contains('script')));
      expect(svg.svgText, isNot(contains('onload')));
      expect(svg.svgText, isNot(contains('example.com')));
      expect(svg.svgText, isNot(contains('javascript:')));
    });

    test('.svg file entry becomes an svg asset', () {
      const markup =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">'
          '<rect width="10" height="10" fill="blue"/></svg>';
      final parsed = parseBody(
        '<p><img src="art.svg" alt="矢量图"/></p>',
        extraFiles: {'art.svg': markup},
      );
      final block = parsed.chapters.first.blocks.firstWhere(
        (b) => b.type == BlockType.image,
      );
      expect(block.isSvg, isTrue);
      expect(block.imageMimeType, 'image/svg+xml');
      expect(block.text, '矢量图');
      final asset = parsed.assets[block.assetId!];
      expect(asset.mimeType, 'image/svg+xml');
      expect(utf8.decode(asset.bytes), contains('<rect'));
    });

    test('svg wrapping a raster image unwraps to that image', () {
      final parsed = parseBody(
        '<svg viewBox="0 0 100 100">'
        '<image xlink:href="pic.png" width="100" height="100"/></svg>',
        extraFiles: {'pic.png': base64Decode(_png1x1)},
      );
      final block = parsed.chapters.first.blocks.single;
      expect(block.type, BlockType.image);
      expect(block.isSvg, isFalse);
      expect(block.imageMimeType, 'image/png');
      expect(block.assetId, isNotNull);
    });

    test('data-uri svg and png images', () {
      final svgData = base64Encode(
        utf8.encode(
          '<svg viewBox="0 0 4 4"><rect width="4" height="4"/></svg>',
        ),
      );
      final parsed = parseBody(
        '<p><img src="data:image/svg+xml;base64,$svgData" alt="内嵌矢量"/></p>'
        '<p><img src="data:image/png;base64,$_png1x1" alt="内嵌位图"/></p>',
      );
      final blocks = parsed.chapters.first.blocks;
      final svg = blocks.firstWhere((b) => b.isSvg);
      expect(svg.svgText, contains('<rect'));
      expect(svg.text, '内嵌矢量');
      final png = blocks.firstWhere((b) => b.imageMimeType == 'image/png');
      expect(png.assetId, isNotNull);
      expect(parsed.assets[png.assetId!].mimeType, 'image/png');
    });

    test('image inside a paragraph keeps source order', () {
      final blocks = blocksOf(
        '<p>图前<img src="pic.png" alt="中图"/>图后</p>',
        extraFiles: {'pic.png': base64Decode(_png1x1)},
      );
      expect(blocks.map((b) => b.type), [
        BlockType.paragraph,
        BlockType.image,
        BlockType.paragraph,
      ]);
      expect(blocks[0].text, '图前');
      expect(blocks[2].text, '图后');
    });
  });

  group('lazy path', () {
    test('rich chapter and svg asset read lazily', () async {
      const markup =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">'
          '<rect width="10" height="10"/></svg>';
      final bytes = buildEpub(
        body:
            '<div style="background-color:#eef"><p>框内'
            '<span style="color:#c00">红</span></p></div>'
            '<p><img src="art.svg" alt="矢量"/></p>'
            '<ol start="2"><li>第二项</li></ol>',
        extraFiles: {'art.svg': markup},
      );
      final dir = await Directory.systemTemp.createTemp('moli-rich-');
      addTearDown(() async {
        // The lazy chapter cache lives in a long-lived worker isolate. Stop it
        // before removing the temp dir or Windows reports the file in use.
        await shutdownLazyEpubWorker();
        clearLazyEpubCache();
        await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/rich.epub');
      await file.writeAsBytes(bytes);
      final index = indexEpubFileLazily(file, fileName: 'rich.epub');
      final chapter = await readLazyEpubChapterCached(
        filePath: file.path,
        cacheKey: 'rich|${file.path}',
        locator: index.chapters.single.locator,
        chapterTitle: index.chapters.single.title,
      );
      final boxed = blockWith(chapter.blocks, '框内');
      expect(boxed.backgroundArgb, 0xFFEEEEFF);
      expect(spanWith(boxed, '红').style.colorArgb, 0xFFCC0000);
      final svg = chapter.blocks.firstWhere((b) => b.isSvg);
      expect(svg.imageMimeType, 'image/svg+xml');
      expect(utf8.decode(chapter.assets[svg.assetId!]!), contains('<rect'));
      final item = chapter.blocks.firstWhere((b) => b.isListItem);
      expect(item.listMarker, '2.');
    });
  });
  group('colour readability & box polish', () {
    test('adaptArgbForBackground fixes theme-conflicting colours only', () {
      const darkPage = 0xFF121212;
      const lightPage = 0xFFFFFFFF;
      // Publisher near-black body colour on a night page: lightened
      // until it is actually readable.
      final adapted = adaptArgbForBackground(0xFF222222, darkPage);
      expect(argbContrastRatio(adapted, darkPage), greaterThanOrEqualTo(4.5));
      expect(argbLuminance(adapted), greaterThan(argbLuminance(0xFF222222)));
      // White on a light page: darkened.
      final adaptedWhite = adaptArgbForBackground(0xFFFFFFFF, lightPage);
      expect(
        argbContrastRatio(adaptedWhite, lightPage),
        greaterThanOrEqualTo(4.5),
      );
      // Already-legible accent colours pass through untouched.
      expect(adaptArgbForBackground(0xFF0000FF, lightPage), 0xFF0000FF);
      expect(adaptArgbForBackground(0xFFFFD700, darkPage), 0xFFFFD700);
      // Hue is preserved while lightening a dark red for night mode.
      final red = adaptArgbForBackground(0xFF8B0000, darkPage);
      expect((red >> 16) & 0xFF, greaterThan((red >> 8) & 0xFF));
      expect(argbContrastRatio(red, darkPage), greaterThanOrEqualTo(4.5));
    });

    test('box padding and radius come from CSS', () {
      final blocks = blocksOf(
        '<div style="background-color:#eef; padding:0.8em 1em;'
        ' border-radius:12px"><p>圆角色框</p></div>',
      );
      expect(blocks.single.boxPaddingEm, closeTo(0.8, 0.001));
      expect(blocks.single.boxRadiusEm, closeTo(0.75, 0.001));
      final decoded = decodeBlocks(encodeBlocks(blocks)).single;
      expect(decoded.boxPaddingEm, closeTo(0.8, 0.001));
      expect(decoded.boxRadiusEm, closeTo(0.75, 0.001));
    });

    test('svg without title still gets a placeholder label', () {
      final blocks = blocksOf(
        '<svg viewBox="0 0 10 10"><rect width="10" height="10"/></svg>',
      );
      expect(blocks.single.isSvg, isTrue);
      expect(blocks.single.text, '插图');
    });
  });
  group('second tier (self-built engine data)', () {
    test('line-height, border width/style, letter-spacing, transform', () {
      final blocks = blocksOf(
        '<p style="line-height:1.9; border:2px dashed #999;'
        ' letter-spacing:0.1em; text-transform:uppercase">abc</p>',
      );
      final block = blocks.single;
      expect(block.text, 'ABC');
      expect(block.lineHeight, closeTo(1.9, 0.001));
      expect(block.boxBorderWidthEm, closeTo(0.125, 0.001));
      expect(block.borderStyle, 'dashed');
      expect(block.borderColorArgb, 0xFF999999);
      expect(block.spans.single.style.letterSpacingEm, closeTo(0.1, 0.001));
    });

    test('@font-face extracted and family carried on blocks/spans', () {
      final fontBytes = Uint8List.fromList([0, 1, 0, 0, 9, 9, 9]);
      final parsed = parseBody(
        '<p class="kai">楷体段<span class="song">宋体字</span></p>',
        css:
            "@font-face { font-family: 'MyKai';"
            " src: url(fonts/kai.ttf) format('truetype');"
            ' font-weight: bold; }'
            ".kai { font-family: 'MyKai', serif; }"
            ".song { font-family: 'MySong'; }",
        extraFiles: {'fonts/kai.ttf': fontBytes},
      );
      expect(parsed.fonts, hasLength(1));
      final font = parsed.fonts.single;
      expect(font.family, 'MyKai');
      expect(font.weight, 700);
      expect(font.format, 'truetype');
      expect(parsed.assets[font.assetIndex!].mimeType, 'font/ttf');
      expect(parsed.assets[font.assetIndex!].bytes, fontBytes);
      final block = parsed.chapters.first.blocks.single;
      expect(block.fontFamily, 'MyKai');
      expect(spanWith(block, '宋体字').style.fontFamily, 'MySong');
      expect(parsed.chapters.first.locator, 'OEBPS/ch1.xhtml');
      expect(parsed.fixedLayout, isFalse);
    });

    test('footnote noteref, footnote body and internal link data', () {
      final blocks = blocksOf(
        '<p>正文<a epub:type="noteref" href="#fn1">[1]</a>继续'
        '<a href="https://example.com">外链</a></p>'
        '<aside epub:type="footnote" id="fn1"><p>脚注内容'
        '<a href="#fn1">↩</a></p></aside>',
      );
      final body = blocks.first;
      final noteref = body.spans.firstWhere(
        (sp) => sp.style.linkKind == 'footnote',
      );
      expect(noteref.style.linkHref, '#fn1');
      final external = body.spans.firstWhere(
        (sp) => sp.style.linkKind == 'external',
      );
      expect(external.style.linkHref, 'https://example.com');
      final note = blockWith(blocks, '脚注内容');
      expect(note.isFootnote, isTrue);
      expect(note.anchorId, 'fn1');
    });

    test('ruby annotation, vertical/rtl flags, page break, pre language', () {
      final blocks = blocksOf(
        '<p>漢<ruby>字<rt>zi</rt></ruby>旁</p>'
        '<div style="writing-mode:vertical-rl"><p>竖排降级</p></div>'
        '<p dir="rtl">右到左</p>'
        '<p style="break-before:page">新页</p>'
        '<pre class="language-dart">void main() {}</pre>',
      );
      final ruby = spanWith(blocks[0], '字');
      expect(ruby.style.rubyText, 'zi');
      expect(blocks[0].text, '漢字旁');
      expect(blockWith(blocks, '竖排降级').verticalText, isTrue);
      expect(blockWith(blocks, '右到左').rtl, isTrue);
      expect(blockWith(blocks, '新页').pageBreakBefore, isTrue);
      final pre = blocks.last;
      expect(pre.preformatted, isTrue);
      expect(pre.codeLanguage, 'dart');
    });

    test('table thead header row flag', () {
      final blocks = blocksOf(
        '<table><thead><tr><th>头</th></tr></thead>'
        '<tbody><tr><td>身</td></tr></tbody></table>',
      );
      final table = blocks.single;
      expect(table.tableRows[0].header, isTrue);
      expect(table.tableRows[1].header, isFalse);
      final decoded = decodeBlocks(encodeBlocks(blocks)).single;
      expect(decoded.tableRows[0].header, isTrue);
    });

    test('block background image becomes an asset reference', () {
      final parsed = parseBody(
        '<div style="background-image:url(bg.png)"><p>底图框</p></div>',
        extraFiles: {'bg.png': base64Decode(_png1x1)},
      );
      final block = parsed.chapters.first.blocks.single;
      expect(block.backgroundAssetId, isNotNull);
      expect(parsed.assets[block.backgroundAssetId!].mimeType, 'image/png');
      // Repository remap covers both asset references.
      final remapped = block.remapAssetIds((id) => id + 100);
      expect(remapped.backgroundAssetId, block.backgroundAssetId! + 100);
    });

    test('fixed-layout book is flagged but still reflows', () {
      final archive = Archive();
      void add(String path, String content) => archive.add(
        ArchiveFile.bytes(path, Uint8List.fromList(utf8.encode(content))),
      );
      add('mimetype', 'application/epub+zip');
      add(
        'META-INF/container.xml',
        '<?xml version="1.0"?><container version="1.0" '
            'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
            '<rootfiles><rootfile full-path="OEBPS/content.opf" '
            'media-type="application/oebps-package+xml"/></rootfiles>'
            '</container>',
      );
      add(
        'OEBPS/content.opf',
        '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" '
            'version="3.0" unique-identifier="id"><metadata '
            'xmlns:dc="http://purl.org/dc/elements/1.1/">'
            '<dc:identifier id="id">x</dc:identifier><dc:title>画册</dc:title>'
            '<meta property="rendition:layout">pre-paginated</meta>'
            '</metadata><manifest>'
            '<item id="p1" href="p1.xhtml" '
            'media-type="application/xhtml+xml"/></manifest>'
            '<spine><itemref idref="p1"/></spine></package>',
      );
      add(
        'OEBPS/p1.xhtml',
        '<html xmlns="http://www.w3.org/1999/xhtml"><head>'
            '<meta name="viewport" content="width=800,height=1200"/>'
            '</head><body><p>固定版式文字仍可读</p></body></html>',
      );
      final parsed = EpubParser.parse(
        bytes: ZipEncoder().encodeBytes(archive),
        fileName: 'fixed.epub',
        fileHash: 'fixed',
      );
      expect(parsed.fixedLayout, isTrue);
      expect(parsed.chapters.first.blocks.single.text, contains('固定版式文字仍可读'));
    });

    test('lazy index/chapter carry fonts and fixed-layout flag', () async {
      final fontBytes = Uint8List.fromList([0, 1, 0, 0, 7, 7]);
      final bytes = buildEpub(
        body: '<p class="kai">懒加载楷体</p>',
        css:
            "@font-face { font-family: 'LazyKai';"
            ' src: url(kai.otf); } .kai { font-family: LazyKai; }',
        extraFiles: {'kai.otf': fontBytes},
      );
      final dir = await Directory.systemTemp.createTemp('moli-font-');
      addTearDown(() async {
        // The lazy chapter cache lives in a long-lived worker isolate. Stop it
        // before removing the temp dir or Windows reports the file in use.
        await shutdownLazyEpubWorker();
        clearLazyEpubCache();
        await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/font.epub');
      await file.writeAsBytes(bytes);
      final index = indexEpubFileLazily(file, fileName: 'font.epub');
      expect(index.fonts.single.family, 'LazyKai');
      expect(index.fonts.single.locator, 'OEBPS/kai.otf');
      final chapter = await readLazyEpubChapterCached(
        filePath: file.path,
        cacheKey: 'font|${file.path}',
        locator: index.chapters.single.locator,
        chapterTitle: '',
      );
      expect(chapter.fonts.single.family, 'LazyKai');
      expect(chapter.assets[chapter.fonts.single.assetIndex!], fontBytes);
      expect(chapter.blocks.single.fontFamily, 'LazyKai');
    });
  });

  group('fieldset/legend (1.0.17 device report)', () {
    test('legend does not inherit the fieldset border', () {
      final blocks = blocksOf(
        '<fieldset class="box"><legend class="cap">联盟</legend>'
        '<p>新联盟避难所</p><p>404号、20号</p></fieldset>',
        css:
            '.box { border: 2px solid #3366aa; border-radius: 0.5em; }'
            '.cap { color: #e65100; font-weight: bold; }',
      );
      final legend = blocks.firstWhere(
        (b) => b.text.contains('联盟') && !b.text.contains('避难所'),
      );
      // The legend is a title line, not an empty bordered box.
      expect(legend.borderColorArgb, isNull);
      final content = blocks.where(
        (b) => b.text.contains('避难所') || b.text.contains('404'),
      );
      expect(content, isNotEmpty);
      for (final block in content) {
        expect(block.borderColorArgb, isNotNull);
      }
    });
  });
}
