// Regression: 《这游戏也太真实了》 title page + chat nicknames.
// 1. The publisher logo declares `width:50%` and the chapter's only
//    other content is a short title/author line, so the single-image
//    heuristic stamped it fixedPage and the reader cover-cropped it
//    across the whole screen (giant blurred 点点文集 crop).
// 2. Chat nicknames carry `text-shadow: 0 2px 2px #fff`; on the night
//    palette the foreground recolours light but the white shadow
//    stayed, painting a ghost copy of every glyph.
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/epub_parser.dart';

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

Uint8List _epub(String body, String css) {
  final archive = Archive();
  void add(String path, Object content) {
    archive.add(
      ArchiveFile.bytes(
        path,
        content is String
            ? Uint8List.fromList(utf8.encode(content))
            : content as Uint8List,
      ),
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
  add('OEBPS/logo.png', base64Decode(_png1x1));
  add(
    'OEBPS/ch1.xhtml',
    '<html xmlns="http://www.w3.org/1999/xhtml"><head>'
        '<title>扉页</title><link href="style.css" rel="stylesheet"/>'
        '</head><body>$body</body></html>',
  );
  add(
    'OEBPS/content.opf',
    '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" '
        'version="2.0" unique-identifier="id"><metadata '
        'xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:title>样本</dc:title><dc:identifier id="id">x</dc:identifier>'
        '</metadata><manifest>'
        '<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>'
        '<item id="css" href="style.css" media-type="text/css"/>'
        '<item id="logo" href="logo.png" media-type="image/png"/>'
        '</manifest><spine><itemref idref="ch1"/></spine></package>',
  );
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('扉页 50% logo 不被判整页图', () {
    final book = EpubParser.parse(
      bytes: _epub(
        '<div class="cover-page"><h1>这游戏也太真实了</h1>'
            '<h2>晨星LL•著</h2>'
            '<div class="publisher-logo"><img src="logo.png" alt="出版社logo"/></div>'
            '</div>',
        '.publisher-logo img { width: 50%; height: auto; }',
      ),
      fileName: 'title.epub',
      fileHash: 'title-hash',
    );
    final image = book.chapters.first.blocks.singleWhere(
      (b) => b.type == BlockType.image,
    );
    expect(image.widthFraction, 0.5);
    expect(image.fixedPage, isFalse, reason: '声明 50% 宽的 logo 不是整页图');
  });

  test('已入库 fixedPage 小图分页不占整页', () {
    final styles = ReaderStyles(
      settings: const ReaderSettings(fontSize: 16, lineHeight: 1.5),
      palette: readingPalettes.first,
    );
    final pages = paginateBlocks(
      blocks: const [
        ContentBlock.heading('这游戏也太真实了', level: 1),
        ContentBlock.image(0, widthFraction: 0.5, fixedPage: true),
      ],
      styles: styles,
      maxWidth: 360,
      maxHeight: 600,
    );
    final fragment = pages
        .expand((p) => p.fragments)
        .singleWhere((f) => f.blockIndex == 1);
    expect(fragment.layout, isNot(FragmentLayout.fixedPage));
    expect(fragment.height, lessThan(300));
  });

  test('黑夜白字阴影适配到页底，不再重影', () {
    final night = readerPaletteFor(
      settings: const ReaderSettings(),
      brightness: Brightness.dark,
      semantic: MoliSemanticColors.dark,
    );
    final nightStyles = ReaderStyles(
      settings: const ReaderSettings(),
      palette: night,
    );
    final adapted = nightStyles.adaptedShadowArgb(0xFFFFFFFF);
    expect(argbLuminance(adapted), lessThan(0.1));
    final dayStyles = ReaderStyles(
      settings: const ReaderSettings(),
      palette: readingPalettes.first,
    );
    expect(dayStyles.adaptedShadowArgb(0xFFFFFFFF), 0xFFFFFFFF);
  });
}
