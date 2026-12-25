// Regression for the reader typography requirement: every normal body
// paragraph uses the reader's first-line indent, even when the EPUB says
// text-indent:0 or the TXT paragraph has no leading spaces. These tests use
// real Text.rich layout (not only the span tree) so the visible first glyph
// position is measured.
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';

import 'epub_layout_1021_test.dart' as base;

ReaderStyles _styles({int indent = 2}) => ReaderStyles(
  settings: ReaderSettings(fontSize: 20, firstLineIndent: indent),
  palette: readingPalettes.first,
);

Future<double> _firstGlyphLeft(
  WidgetTester tester,
  ReaderStyles styles,
  ContentBlock block,
) async {
  final built = styles.buildSpan(block, 0, block.text.length);
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 300,
          child: Text.rich(
            built.span,
            key: const ValueKey('indent-subject'),
            style: styles.styleFor(block),
            textAlign: styles.alignFor(block),
            textScaler: TextScaler.noScaling,
            softWrap: true,
          ),
        ),
      ),
    ),
  );
  final paragraph = tester.renderObject<RenderParagraph>(
    find.byKey(const ValueKey('indent-subject')),
  );
  final firstOriginalCharacter = built.plainText.startsWith('\uFFFC') ? 1 : 0;
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(
      baseOffset: firstOriginalCharacter,
      extentOffset: firstOriginalCharacter + 1,
    ),
  );
  expect(boxes, hasLength(1));
  return boxes.single.left - paragraph.localToGlobal(Offset.zero).dx;
}

void main() {
  testWidgets('EPUB mixed source indents render at one reader-set position', (
    tester,
  ) async {
    final parsed = base.blocksOf(
      '<h1>第一章</h1>'
      '<p>首段没有写缩进</p>'
      '<p style="text-align:justify; text-indent:0">书里显式写了零</p>'
      '<p style="text-indent:1em">书里只缩进一个字</p>'
      '<p style="text-indent:48px">书里缩进三个字</p>'
      '<blockquote><p>引用也跟正文缩进</p></blockquote>',
    );
    final paragraphs = parsed
        .where((b) => b.type == BlockType.paragraph)
        .toList();
    expect(paragraphs, hasLength(4));
    expect(paragraphs[1].firstLineIndentEm, 0);
    final styles = _styles(indent: 2);
    for (final block in paragraphs) {
      final built = styles.buildSpan(block, 0, block.text.length);
      expect(built.placeholderDimensions.single.size.width, closeTo(40, 0.001));
      final left = await _firstGlyphLeft(tester, styles, block);
      expect(left, closeTo(40, 1.0), reason: block.text);
    }

    // Same chapter without re-import: changing the reader setting moves all
    // four first lines together, including the source-unindented one.
    final wider = _styles(indent: 4);
    for (final block in paragraphs) {
      expect(
        await _firstGlyphLeft(tester, wider, block),
        closeTo(80, 1.0),
        reason: block.text,
      );
    }
    expect(
      await _firstGlyphLeft(tester, _styles(indent: 0), paragraphs.first),
      closeTo(0, 1.0),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('continuations, centred lines and headings never gain a prefix', (
    tester,
  ) async {
    const paragraph = ContentBlock.paragraph('第一段很长');
    final styles = _styles(indent: 2);
    final tail = styles.buildSpan(paragraph, 1, paragraph.text.length);
    expect(tail.plainText, paragraph.text.substring(1));
    expect(tail.placeholderDimensions, isEmpty);
    // Render the continuation on its own and confirm no width is reserved.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Text.rich(tail.span, key: const ValueKey('tail')),
      ),
    );
    final tailBoxes = tester
        .renderObject<RenderParagraph>(find.byKey(const ValueKey('tail')))
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 1),
        );
    expect(tailBoxes.single.left, lessThan(2));

    for (final block in [
      const ContentBlock.paragraph('居中', align: ContentTextAlign.center),
      const ContentBlock.paragraph('右对齐', align: ContentTextAlign.end),
      const ContentBlock.heading('标题', level: 2),
      const ContentBlock.listItem('列表', kind: ListKind.unordered),
      const ContentBlock.paragraph('代码', preformatted: true),
    ]) {
      final built = styles.buildSpan(block, 0, block.text.length);
      expect(built.plainText, block.text);
      expect(built.placeholderDimensions, isEmpty);
    }
    expect(tester.takeException(), isNull);
  });
}
