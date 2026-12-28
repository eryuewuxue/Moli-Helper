import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/import/epub_parser.dart';

Uint8List _png(int w, int h) {
  final b = BytesBuilder()
    ..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add([0, 0, 0, 13])
    ..add('IHDR'.codeUnits)
    ..add([
      (w >> 24) & 255,
      (w >> 16) & 255,
      (w >> 8) & 255,
      w & 255,
      (h >> 24) & 255,
      (h >> 16) & 255,
      (h >> 8) & 255,
      h & 255,
      8,
      2,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
    ]);
  return b.toBytes();
}

Uint8List _epub(String css, String body) {
  final archive = Archive()
    ..addFile(ArchiveFile.bytes('mimetype', 'application/epub+zip'.codeUnits))
    ..addFile(
      ArchiveFile.bytes(
        'META-INF/container.xml',
        utf8.encode(
          '<?xml version="1.0"?><container version="1.0" '
          'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
          '<rootfiles><rootfile full-path="OEBPS/content.opf" '
          'media-type="application/oebps-package+xml"/></rootfiles>'
          '</container>',
        ),
      ),
    )
    ..addFile(ArchiveFile.bytes('OEBPS/style.css', utf8.encode(css)))
    ..addFile(ArchiveFile.bytes('OEBPS/logo.png', _png(616, 188)))
    ..addFile(
      ArchiveFile.bytes(
        'OEBPS/ch1.xhtml',
        utf8.encode(
          '<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml">'
          '<head><link rel="stylesheet" href="style.css"/></head>'
          '<body>$body</body></html>',
        ),
      ),
    )
    ..addFile(
      ArchiveFile.bytes(
        'OEBPS/content.opf',
        utf8.encode(
          '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" '
          'unique-identifier="id" version="3.0">'
          '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
          '<dc:identifier id="id">x</dc:identifier><dc:title>t</dc:title>'
          '<dc:language>zh</dc:language></metadata>'
          '<manifest>'
          '<item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>'
          '<item id="css" href="style.css" media-type="text/css"/>'
          '<item id="logo" href="logo.png" media-type="image/png"/>'
          '</manifest><spine><itemref idref="c1"/></spine></package>',
        ),
      ),
    );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

ReaderStyles _styles({bool dark = false}) => ReaderStyles(
  settings: const ReaderSettings(fontSize: 16, lineHeight: 1.5),
  palette: dark
      ? const ReadingPalette(
          id: 'ink',
          name: '墨夜',
          description: '',
          background: Color(0xFF121212),
          surface: Color(0xFF1E1E1E),
          text: Color(0xFFF0F0F0),
          secondary: Color(0xFFAAAAAA),
          divider: Color(0xFF333333),
          brightness: Brightness.dark,
        )
      : readingPalettes.first,
);

void main() {
  test('flex column space-between title page stamps and distributes', () {
    final book2 = EpubParser.parse(
      bytes: _epub(
        '.cover-page{display:flex;flex-direction:column;'
            'justify-content:space-between;align-items:center;height:100%;}'
            '.publisher-logo img{width:50%;}',
        '<div class="cover-page"><div class="title-author">'
            '<h1>书名</h1><h2>作者著</h2></div>'
            '<div class="publisher-logo"><img src="logo.png" alt="logo"/></div>'
            '</div>',
      ),
      fileName: 't.epub',
      fileHash: 'h',
    );
    final blocks = book2.chapters.first.blocks;
    final flexed = blocks.where((b) => b.flex != null).toList();
    expect(flexed.length, 2, reason: blocks.map((b) => b.text).join('|'));
    expect(flexed.first.flex!.direction, 'column');
    expect(flexed.first.flex!.justify, 'space-between');
    expect(flexed.first.flex!.heightFraction, 1.0);
    expect(flexed.last.flex!.itemIndex, 1);
    // Image aspect ratio from PNG header (616x188).
    final image = blocks.firstWhere((b) => b.type == BlockType.image);
    expect(image.aspectRatio, closeTo(616 / 188, 0.01));

    final pages = paginateBlocks(
      blocks: blocks,
      styles: _styles(),
      maxWidth: 360,
      maxHeight: 600,
    );
    final fragments = pages.first.fragments;
    final spacers = fragments
        .where((f) => f.layout == FragmentLayout.spacer)
        .toList();
    expect(spacers, isNotEmpty);
    expect(spacers.first.height, greaterThan(200));
    // Logo fragment sits near the page bottom.
    final logoIndex = blocks.indexOf(image);
    final logo = fragments.firstWhere((f) => f.blockIndex == logoIndex);
    var y = 0.0;
    for (final f in fragments) {
      if (identical(f, logo)) break;
      y += f.leadingGap + f.height + f.trailingGap;
    }
    expect(y + logo.height, greaterThan(540));
  });

  test('flex row gap/grow/align lays items side by side', () {
    final book = EpubParser.parse(
      bytes: _epub(
        '.row{display:flex;gap:1em;align-items:center;}'
            '.a{flex:1;} .b{flex:2;}',
        '<div class="row"><div class="a"><p>左</p></div>'
            '<div class="b"><p>右右右右右右右右右右右右右右右右</p></div></div>',
      ),
      fileName: 't.epub',
      fileHash: 'h',
    );
    final blocks = book.chapters.first.blocks;
    expect(blocks.where((b) => b.flex != null).length, 2);
    final pages = paginateBlocks(
      blocks: blocks,
      styles: _styles(),
      maxWidth: 360,
      maxHeight: 600,
    );
    final row = pages.first.fragments.where((f) => f.flexWidth > 0).toList();
    expect(row.length, 2);
    expect(row[1].flexWidth, greaterThan(row[0].flexWidth * 1.8));
    expect(row[1].flexLeft, greaterThan(row[0].flexLeft + row[0].flexWidth));
  });

  test('duokan indent fallback and bleed margins', () {
    final book = EpubParser.parse(
      bytes: _epub(
        '.a{duokan-text-indent:0em;}'
            '.b{text-indent:2em;duokan-text-indent:0em;}'
            '.logo{duokan-bleed:lefttopright;}'
            '.lr{duokan-bleed:leftright;}',
        '<p class="a">甲</p><p class="b">乙</p>'
            '<div class="logo"><img src="logo.png"/></div>'
            '<p class="lr">丙</p>',
      ),
      fileName: 't.epub',
      fileHash: 'h',
    );
    final blocks = book.chapters.first.blocks;
    final a = blocks.firstWhere((b) => b.text.contains('甲'));
    final b = blocks.firstWhere((b) => b.text.contains('乙'));
    expect(a.firstLineIndentEm, 0);
    expect(b.firstLineIndentEm, 2);
    final image = blocks.firstWhere((x) => x.type == BlockType.image);
    expect(image.marginLeftEm, -1.0);
    expect(image.marginRightEm, -1.0);
    expect(image.marginTopEm, -1.0);
    final lr = blocks.firstWhere((x) => x.text.contains('丙'));
    expect(lr.marginLeftEm, -1.0);
    expect(lr.marginRightEm, -1.0);
  });

  test('@media dark override, width gate, print excluded', () {
    final book = EpubParser.parse(
      bytes: _epub(
        '.a{color:#111111;background-color:#eeeeee;}'
            '@media (prefers-color-scheme: dark){'
            '.a{color:#f5f5f5;background-color:#222222;}}'
            '@media (max-width: 500px){.b{color:#ff0000;}}'
            '@media (min-width: 900px){.b{color:#00ff00;}}'
            '@media print{.b{color:#0000ff;}}',
        '<p class="a">甲</p><p class="b">乙</p>',
      ),
      fileName: 't.epub',
      fileHash: 'h',
    );
    final blocks = book.chapters.first.blocks;
    final a = blocks.firstWhere((b) => b.text.contains('甲'));
    expect(a.colorArgb, 0xFF111111);
    expect(a.darkColorArgb, 0xFFF5F5F5);
    expect(a.darkBackgroundArgb, 0xFF222222);
    final b = blocks.firstWhere((x) => x.text.contains('乙'));
    expect(b.colorArgb, 0xFFFF0000);
    // Dark palette paints the dark variant.
    final dark = _styles(dark: true);
    expect(dark.boxBackgroundColor(a), const Color(0xFF222222));
  });

  test('transform rotate/translate stored, scale folded', () {
    final book = EpubParser.parse(
      bytes: _epub(
        '.r{transform:rotate(15deg) translate(1em, 0.5em);}'
            '.s{transform:scale(2);font-size:1em;}',
        '<p class="r">甲</p><p class="s">乙</p>',
      ),
      fileName: 't.epub',
      fileHash: 'h',
    );
    final blocks = book.chapters.first.blocks;
    final r = blocks.firstWhere((b) => b.text.contains('甲'));
    expect(r.transform!.rotateDeg, 15);
    expect(r.transform!.translateXEm, 1);
    expect(r.transform!.translateYEm, 0.5);
    final s = blocks.firstWhere((b) => b.text.contains('乙'));
    expect(s.fontScale, closeTo(2, 0.01));
    // JSON round-trip keeps flex/transform/dark.
    final restored = ContentBlock.fromJson(r.toJson());
    expect(restored.transform!.rotateDeg, 15);
  });

  test('sample epub title page flex + image aspects', () {
    final file = File(
      '${Platform.environment['HOME']}/workspace/user/files/'
      '________-_100__1_y589.epub',
    );
    if (!file.existsSync()) return;
    final book = EpubParser.parse(
      bytes: file.readAsBytesSync(),
      fileName: 's.epub',
      fileHash: 'h',
    );
    var flexBlocks = 0;
    var images = 0;
    var imagesWithAspect = 0;
    for (final chapter in book.chapters) {
      for (final block in chapter.blocks) {
        if (block.flex != null) flexBlocks++;
        if (block.type == BlockType.image && block.assetId != null) {
          images++;
          if (block.aspectRatio != null) imagesWithAspect++;
        }
      }
    }
    // ignore: avoid_print
    print('sample flex=$flexBlocks images=$images aspect=$imagesWithAspect');
    expect(flexBlocks, greaterThan(0));
    expect(imagesWithAspect, greaterThan(images * 0.9));
  });

  testWidgets('title page flex screenshot', (tester) async {
    tester.view.physicalSize = const Size(824, 1830);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final blocks = <ContentBlock>[
      const ContentBlock.heading(
        '这游戏也太真实了',
        level: 1,
        align: ContentTextAlign.center,
        flex: FlexData(
          groupId: 1,
          itemIndex: 0,
          direction: 'column',
          justify: 'space-between',
          align: 'center',
          heightFraction: 1,
        ),
      ),
      const ContentBlock.paragraph(
        '晨星LL•著',
        align: ContentTextAlign.center,
        flex: FlexData(
          groupId: 1,
          itemIndex: 0,
          direction: 'column',
          justify: 'space-between',
          align: 'center',
          heightFraction: 1,
        ),
      ),
      const ContentBlock.image(
        0,
        text: '点点文集',
        widthFraction: 0.5,
        aspectRatio: 616 / 188,
        flex: FlexData(
          groupId: 1,
          itemIndex: 1,
          direction: 'column',
          justify: 'space-between',
          align: 'center',
          heightFraction: 1,
        ),
      ),
    ];
    final styles = _styles();
    final pages = paginateBlocks(
      blocks: blocks,
      styles: styles,
      maxWidth: 360,
      maxHeight: 800,
    );
    var y = 0.0;
    final children = <Widget>[];
    for (final f in pages.first.fragments) {
      y += f.leadingGap;
      final block = blocks[f.blockIndex];
      if (f.layout != FragmentLayout.spacer) {
        children.add(
          Positioned(
            left: 26,
            top: y,
            width: 360,
            height: f.height,
            child: block.type == BlockType.image
                ? Center(
                    child: Container(
                      width: 180,
                      height: f.height,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.blueGrey),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text('点点文集 logo 50%'),
                    ),
                  )
                : Text(
                    block.text,
                    textAlign: TextAlign.center,
                    style: styles.styleFor(block),
                  ),
          ),
        );
      }
      y += f.height + f.trailingGap;
    }
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: Scaffold(
            backgroundColor: Colors.white,
            body: Stack(children: children),
          ),
        ),
      ),
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const dir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(dir).create(recursive: true);
      await File('$dir/epub-flex-titlepage.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
