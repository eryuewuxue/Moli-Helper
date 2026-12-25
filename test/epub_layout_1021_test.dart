// 1.0.21 EPUB layout data layer (parser side only):
// multi-column, CSS position offsets, fixed-layout page marking,
// plus float/vertical fields that already existed, and JSON round-trip
// of the new ContentBlock fields (cc/pm/pt/pl/pr/pb/fx).
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

ParsedBook parseBody(
  String body, {
  String css = '',
  String head = '',
  Map<String, Object> extraFiles = const {},
  String opfExtra = '',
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
  var i = 0;
  for (final entry in extraFiles.entries) {
    manifest.write(
      '<item id="extra${i++}" href="${entry.key}" media-type="image/png"/>',
    );
    add('OEBPS/${entry.key}', entry.value);
  }
  add(
    'OEBPS/content.opf',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
        'unique-identifier="book-id">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:identifier id="book-id">urn:uuid:layout-1021</dc:identifier>'
        '<dc:title>测试书</dc:title><dc:creator>测试</dc:creator>'
        '<dc:language>zh-CN</dc:language>$opfExtra</metadata>'
        '<manifest>$manifest</manifest>'
        '<spine><itemref idref="ch1"/></spine></package>',
  );
  add(
    'OEBPS/ch1.xhtml',
    '<?xml version="1.0" encoding="utf-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml">'
        '<head><title>第一章</title>$head</head>'
        '<body>$body</body></html>',
  );
  return EpubParser.parse(
    bytes: ZipEncoder().encodeBytes(archive),
    fileName: 'layout.epub',
    fileHash: 'layout-hash',
  );
}

List<ContentBlock> blocksOf(
  String body, {
  String css = '',
  String head = '',
  Map<String, Object> extraFiles = const {},
  String opfExtra = '',
}) => parseBody(
  body,
  css: css,
  head: head,
  extraFiles: extraFiles,
  opfExtra: opfExtra,
).chapters.first.blocks;

ContentBlock blockWith(List<ContentBlock> blocks, String text) =>
    blocks.firstWhere((b) => b.text.contains(text));

void main() {
  group('multi-column', () {
    test('column-count on container stamps child paragraphs', () {
      final blocks = blocksOf(
        '<div class="cols"><p>甲段文字。</p><p>乙段文字。</p></div><p>丙段。</p>',
        css: '.cols { column-count: 3; }',
      );
      expect(blockWith(blocks, '甲').columnCount, 3);
      expect(blockWith(blocks, '乙').columnCount, 3);
      expect(blockWith(blocks, '丙').columnCount, isNull);
    });

    test('columns shorthand: count, width-derived, longhand wins, auto', () {
      final blocks = blocksOf(
        '<p class="a">甲</p><p class="b">乙</p><p class="c">丙</p>'
        '<div class="d"><p>丁</p></div>',
        css:
            '.a { columns: 2; }'
            '.b { columns: 130px; }'
            '.c { columns: 4; column-count: 2; }'
            '.d { column-count: auto; }',
      );
      expect(blockWith(blocks, '甲').columnCount, 2);
      // 400 / 130 = 3 whole columns.
      expect(blockWith(blocks, '乙').columnCount, 3);
      expect(blockWith(blocks, '丙').columnCount, 2);
      expect(blockWith(blocks, '丁').columnCount, isNull);
    });

    test('column-count 1 and huge counts normalise', () {
      final blocks = blocksOf(
        '<p class="a">甲</p><p class="b">乙</p>',
        css: '.a { column-count: 1; } .b { column-count: 99; }',
      );
      expect(blockWith(blocks, '甲').columnCount, isNull);
      expect(blockWith(blocks, '乙').columnCount, 6);
    });
  });

  group('position', () {
    test('absolute with % offsets on paragraph', () {
      final blocks = blocksOf(
        '<p class="abs">定位段。</p><p>普通段。</p>',
        css: '.abs { position: absolute; top: 10%; left: 25%; }',
      );
      final abs = blockWith(blocks, '定位');
      expect(abs.positionMode, 'absolute');
      expect(abs.posTop, closeTo(0.10, 1e-9));
      expect(abs.posLeft, closeTo(0.25, 1e-9));
      expect(abs.posRight, isNull);
      expect(abs.posBottom, isNull);
      final plain = blockWith(blocks, '普通');
      expect(plain.positionMode, isNull);
      expect(plain.posTop, isNull);
    });

    test('px/em offsets convert against nominal 800x400 and clamp', () {
      // Offsets on the declaring element itself (1.0.30:
      // position no longer inherits to descendants).
      final blocks = blocksOf(
        '<p class="box">盒内段。</p>',
        css:
            '.box { position: relative; top: 80px; left: 2em; '
            'right: -400px; bottom: 200%; }',
      );
      final block = blockWith(blocks, '盒内');
      expect(block.positionMode, 'relative');
      expect(block.posTop, closeTo(80 / 800, 1e-9));
      expect(block.posLeft, closeTo(32 / 400, 1e-9));
      // -400px / 400 = -1, clamped to -0.2.
      expect(block.posRight, closeTo(-0.2, 1e-9));
      // 200% = 2, clamped to 1.
      expect(block.posBottom, closeTo(1.0, 1e-9));
    });

    test('fixed mode, position does not inherit (1.0.30)', () {
      final blocks = blocksOf(
        '<div class="abs"><p class="still">甲</p>'
        '<p class="flow">乙</p></div><p class="pin">丙</p>',
        css:
            '.abs { position: absolute; top: 5%; }'
            '.flow { position: static; }'
            '.pin { position: fixed; bottom: 0; right: 10px; }',
      );
      // 1.0.30: position applies to the declaring element
      // alone; descendants start static/in-flow.
      expect(blockWith(blocks, '甲').positionMode, isNull);
      expect(blockWith(blocks, '甲').posTop, isNull);
      expect(blockWith(blocks, '乙').positionMode, isNull);
      expect(blockWith(blocks, '乙').posTop, isNull);
      final pin = blockWith(blocks, '丙');
      expect(pin.positionMode, 'fixed');
      expect(pin.posBottom, closeTo(0, 1e-9));
      expect(pin.posRight, closeTo(10 / 400, 1e-9));
    });

    test('heading/list/table/image carry layout fields', () {
      final blocks = blocksOf(
        '<h2>章题</h2><h3 class="abs">节题</h3>'
        '<ul class="cols"><li>条目一</li></ul>'
        '<table class="abs"><tr><td>格</td></tr></table>'
        '<img class="abs" src="a.png" alt="图"/>',
        css:
            '.abs { position: absolute; top: 20%; left: 10%; }'
            '.cols { column-count: 2; }',
        extraFiles: {'a.png': base64Decode(_png1x1)},
      );
      final heading = blocks.firstWhere((b) => b.type == BlockType.heading);
      expect(heading.positionMode, 'absolute');
      expect(heading.posTop, closeTo(0.2, 1e-9));
      final item = blocks.firstWhere((b) => b.isListItem);
      expect(item.columnCount, 2);
      final table = blocks.firstWhere((b) => b.isTable);
      expect(table.positionMode, 'absolute');
      expect(table.posLeft, closeTo(0.1, 1e-9));
      final image = blocks.firstWhere((b) => b.type == BlockType.image);
      expect(image.positionMode, 'absolute');
      expect(image.posTop, closeTo(0.2, 1e-9));
    });
  });

  group('fixed page', () {
    test('viewport meta with numeric size marks every block', () {
      final blocks = blocksOf(
        '<p>固定页文字。</p><img src="a.png" alt="图"/>',
        head: '<meta name="viewport" content="width=600, height=800"/>',
        extraFiles: {'a.png': base64Decode(_png1x1)},
      );
      expect(blocks, isNotEmpty);
      expect(blocks.every((b) => b.fixedPage), isTrue);
    });

    test('device-width viewport is reflowable, not fixed', () {
      final blocks = blocksOf(
        '<p>流式文字段落，内容足够长，不会被当成单图整页处理掉。</p><p>第二段。</p>',
        head:
            '<meta name="viewport" content="width=device-width, '
            'initial-scale=1"/>',
      );
      expect(blocks.every((b) => !b.fixedPage), isTrue);
    });

    test('body fixed width+height marks chapter fixed', () {
      final blocks = blocksOf(
        '<p>定版文字。</p><p>第二段定版文字。</p>',
        css: 'body { width: 600px; height: 800px; }',
      );
      expect(blocks.every((b) => b.fixedPage), isTrue);
    });

    test('single-image chapter marks the image fixedPage', () {
      final blocks = blocksOf(
        '<img src="a.png" alt="整页图"/>',
        extraFiles: {'a.png': base64Decode(_png1x1)},
      );
      final image = blocks.firstWhere((b) => b.type == BlockType.image);
      expect(image.fixedPage, isTrue);
    });

    test('fixed-layout book marks blocks fixedPage', () {
      final book = parseBody(
        '<p>预分页文字。</p><p>第二段。</p>',
        opfExtra: '<meta property="rendition:layout">pre-paginated</meta>',
      );
      expect(book.fixedLayout, isTrue);
      expect(book.chapters.first.blocks.every((b) => b.fixedPage), isTrue);
    });
  });

  group('existing layout fields still parse (float / vertical)', () {
    test('float image and vertical text', () {
      final blocks = blocksOf(
        '<img class="fl" src="a.png" alt="图"/><p class="vt">竖排段。</p>',
        css:
            '.fl { float: right; width: 40%; }'
            '.vt { writing-mode: vertical-rl; }',
        extraFiles: {'a.png': base64Decode(_png1x1)},
      );
      final image = blocks.firstWhere((b) => b.type == BlockType.image);
      expect(image.floatSide, 'right');
      expect(image.widthFraction, closeTo(0.4, 1e-9));
      expect(blockWith(blocks, '竖排').verticalText, isTrue);
    });
  });

  group('JSON', () {
    test('new fields round-trip with cc/pm/pt/pl/pr/pb/fx keys', () {
      const block = ContentBlock.paragraph(
        '往返',
        columnCount: 3,
        positionMode: 'absolute',
        posTop: 0.1,
        posLeft: 0.25,
        posRight: 0.05,
        posBottom: 0.2,
        fixedPage: true,
      );
      final json = block.toJson();
      expect(json['cc'], 3);
      expect(json['pm'], 'absolute');
      expect(json['pt'], 0.1);
      expect(json['pl'], 0.25);
      expect(json['pr'], 0.05);
      expect(json['pb'], 0.2);
      expect(json['fx'], true);
      final back = ContentBlock.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
      );
      expect(back.columnCount, 3);
      expect(back.positionMode, 'absolute');
      expect(back.posTop, 0.1);
      expect(back.posLeft, 0.25);
      expect(back.posRight, 0.05);
      expect(back.posBottom, 0.2);
      expect(back.fixedPage, isTrue);
      expect(back.pageBreakBefore, isFalse);
    });

    test('pageBreakBefore and posBottom coexist (pb collision)', () {
      const block = ContentBlock.paragraph(
        '双写',
        pageBreakBefore: true,
        positionMode: 'fixed',
        posBottom: 0.3,
      );
      final back = ContentBlock.fromJson(
        jsonDecode(jsonEncode(block.toJson())) as Map<String, dynamic>,
      );
      expect(back.pageBreakBefore, isTrue);
      expect(back.posBottom, 0.3);
    });

    test('legacy JSON decodes with defaults; plain block unchanged', () {
      final legacy = ContentBlock.fromJson(
        jsonDecode('{"t":"paragraph","x":"旧书","pb":true}')
            as Map<String, dynamic>,
      );
      expect(legacy.pageBreakBefore, isTrue);
      expect(legacy.columnCount, isNull);
      expect(legacy.positionMode, isNull);
      expect(legacy.posBottom, isNull);
      expect(legacy.fixedPage, isFalse);
      expect(const ContentBlock.paragraph('纯').toJson(), {
        't': 'paragraph',
        'x': '纯',
      });
    });

    test('all constructors carry the fields through copy paths', () {
      final image = const ContentBlock.image(
        7,
        columnCount: 2,
        positionMode: 'relative',
        posTop: 0.5,
        fixedPage: true,
      ).withImageRole('background').remapAssetIds((id) => id + 1);
      expect(image.assetId, 8);
      expect(image.columnCount, 2);
      expect(image.positionMode, 'relative');
      expect(image.posTop, 0.5);
      expect(image.fixedPage, isTrue);
      expect(image.withFixedPage(false).fixedPage, isFalse);
      expect(image.withCaption('注').fixedPage, isTrue);

      const blocks = <ContentBlock>[
        ContentBlock.quote('引', columnCount: 2, fixedPage: true),
        ContentBlock.heading('题', posLeft: 0.1),
        ContentBlock.divider(posTop: 0.2, fixedPage: true),
        ContentBlock.listItem(
          '项',
          kind: ListKind.unordered,
          positionMode: 'fixed',
          posBottom: 0.4,
        ),
      ];
      final table = ContentBlock.table(
        const [
          TableRowData([TableCellData(text: '格')]),
        ],
        columnCount: 4,
        fixedPage: true,
      );
      for (final block in [...blocks, table]) {
        final back = ContentBlock.fromJson(
          jsonDecode(jsonEncode(block.toJson())) as Map<String, dynamic>,
        );
        expect(back.columnCount, block.columnCount, reason: '$block');
        expect(back.positionMode, block.positionMode, reason: '$block');
        expect(back.posTop, block.posTop, reason: '$block');
        expect(back.posLeft, block.posLeft, reason: '$block');
        expect(back.posBottom, block.posBottom, reason: '$block');
        expect(back.fixedPage, block.fixedPage, reason: '$block');
      }
    });
  });
}
