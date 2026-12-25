// 1.1.0 reader defect regressions: first-line indent measurement and the
// inline-image (WidgetSpan) pagination crash that froze page turns.
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';

import 'epub_layout_1021_test.dart' as base;

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

ReaderStyles _styles({double fontSize = 20, int indent = 2}) => ReaderStyles(
  settings: ReaderSettings(fontSize: fontSize, firstLineIndent: indent),
  palette: readingPalettes.first,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('first-line indent', () {
    test('placeholder follows the block font scale, not the reader em', () {
      final normal = ContentBlock.paragraph('缩进正文', firstLineIndentEm: 2.0);
      final scaled = ContentBlock.paragraph(
        '缩进正文',
        firstLineIndentEm: 2.0,
        fontScale: 0.8,
      );
      final s = _styles();
      // 20px reader em, block scale .8 -> 16px glyphs, 2em indent = 32px.
      expect(s.styleFor(scaled).fontSize, closeTo(16, 0.001));
      expect(
        s
            .buildSpan(scaled, 0, scaled.text.length)
            .placeholderDimensions
            .first
            .size
            .width,
        closeTo(32, 0.001),
      );
      expect(
        s
            .buildSpan(normal, 0, normal.text.length)
            .placeholderDimensions
            .first
            .size
            .width,
        closeTo(40, 0.001),
      );
    });

    test('reader indent setting decides the width of source-indented runs', () {
      final block = ContentBlock.paragraph('缩进正文', firstLineIndentEm: 2.0);
      final wide = _styles(indent: 4).buildSpan(block, 0, block.text.length);
      expect(wide.placeholderDimensions.first.size.width, closeTo(80, 0.001));
      final off = _styles(indent: 0).buildSpan(block, 0, block.text.length);
      expect(off.plainText, '缩进正文');
      expect(off.placeholderDimensions, isEmpty);
    });

    test('quotes take the reader indent; continuations do not repeat it', () {
      const quote = ContentBlock.quote('引用一句话', firstLineIndentEm: 0);
      final styles = _styles();
      final first = styles.buildSpan(quote, 0, quote.text.length);
      expect(first.plainText.startsWith('\uFFFC'), isTrue);
      // Quote glyphs are slightly smaller than body text: indent follows
      // that block's own em instead of a fixed reader-em width.
      expect(
        first.placeholderDimensions.first.size.width,
        closeTo(2 * styles.styleFor(quote).fontSize!, 0.001),
      );
      final tail = _styles().buildSpan(quote, 2, quote.text.length);
      expect(tail.plainText.startsWith('\uFFFC'), isFalse);
      expect(tail.placeholderDimensions, isEmpty);
    });

    test(
      'every body paragraph uses the reader indent even when source says 0',
      () {
        final plain = ContentBlock.paragraph('书里没写缩进');
        final scaled = ContentBlock.paragraph('字号缩放段落', fontScale: 0.8);
        final explicitZero = const ContentBlock.paragraph(
          '显式零缩进段落',
          firstLineIndentEm: 0,
          align: ContentTextAlign.justify,
        );
        final styles = _styles(indent: 2);
        for (final (block, expectedWidth) in [
          (plain, 40.0),
          (scaled, 32.0),
          (explicitZero, 40.0),
        ]) {
          final built = styles.buildSpan(block, 0, block.text.length);
          expect(built.plainText, '\uFFFC${block.text}');
          expect(
            built.placeholderDimensions.single.size.width,
            closeTo(expectedWidth, 0.001),
          );
          expect(built.plainText.contains('\u3000'), isFalse);
        }
        final off = _styles(indent: 0).buildSpan(plain, 0, plain.text.length);
        expect(off.plainText, plain.text);
        expect(off.placeholderDimensions, isEmpty);
      },
    );

    test(
      'centred, right-aligned and non-body blocks keep their own layout',
      () {
        final styles = _styles(indent: 3);
        for (final block in [
          const ContentBlock.paragraph('居中题记', align: ContentTextAlign.center),
          const ContentBlock.paragraph('右对齐落款', align: ContentTextAlign.end),
          const ContentBlock.heading('章节标题', level: 1),
          const ContentBlock.listItem('列表项', kind: ListKind.unordered),
        ]) {
          final built = styles.buildSpan(block, 0, block.text.length);
          expect(
            built.plainText,
            block.text,
            reason: '${block.type} ${block.align}',
          );
          expect(built.placeholderDimensions, isEmpty);
        }
      },
    );
  });

  group('inline image baseline (page-turn freeze)', () {
    testWidgets(
      'a default vertical-align inline image builds a valid WidgetSpan',
      (tester) async {
        // Width <=45% is what makes an <img> a small inline run; with no
        // vertical-align declared the parser leaves it null (CSS default).
        final html = '<p>前面<img src="a.png" style="width:12%"/>后面，文字继续。</p>';
        final blocks = base.blocksOf(
          html,
          extraFiles: {'a.png': base64Decode(_png1x1)},
        );
        final block = blocks.firstWhere(
          (b) => b.spans.any((s) => s.style.inlineImage != null),
        );
        final image = block.spans.firstWhere(
          (s) => s.style.inlineImage != null,
        );
        // CSS default vertical-align -> PageFragment baseline alignment.
        expect(image.style.verticalAlign, isNull);

        BuiltSpan? built;
        expect(() {
          built = _styles().buildSpan(
            block,
            0,
            block.text.length,
            inlineImageBuilder: (data, style, size) =>
                SizedBox(width: size.width, height: size.height),
          );
        }, returnsNormally);
        final widgetSpan = (built!.span as TextSpan).children!
            .whereType<WidgetSpan>()
            .firstWhere((w) => w.alignment == PlaceholderAlignment.baseline);
        expect(widgetSpan.alignment, PlaceholderAlignment.baseline);
        expect(widgetSpan.baseline, TextBaseline.alphabetic);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Text.rich(built!.span),
          ),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a chapter with default-aligned inline images paginates without throwing',
      (tester) async {
        final blocks = base.blocksOf(
          '<p>第一段，有图<img src="a.png" style="width:12%"/>在中间。</p>'
          '<p>${'后面的正文继续排下去。' * 30}</p>',
          extraFiles: {'a.png': base64Decode(_png1x1)},
        );
        expect(
          blocks.any((b) => b.spans.any((s) => s.style.inlineImage != null)),
          isTrue,
        );
        final styles = _styles(fontSize: 16, indent: 0);
        List<ReaderPage>? pages;
        expect(() {
          pages = paginateBlocks(
            blocks: blocks,
            styles: styles,
            maxWidth: 300,
            maxHeight: 400,
          );
        }, returnsNormally);
        expect(pages, isNotNull);
        expect(pages!.isNotEmpty, isTrue);
        final allText = pages!
            .expand((p) => p.fragments)
            .where((f) => f.blockIndex == 0)
            .map((f) => blocks[0].text.substring(f.start, f.end))
            .join();
        expect(allText, blocks[0].text);
      },
    );
  });
}
