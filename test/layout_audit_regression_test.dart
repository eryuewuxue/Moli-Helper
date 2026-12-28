// Regression coverage for the 2026-12 typography audit of the reference
// wasteland EPUB: publisher borders/margins, shadows, inline figures, and
// floating dialogue boxes must survive the parser -> content model ->
// paginator path. TXT fixes are covered by txt_parser_layout_test.dart.
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';

import 'epub_layout_1021_test.dart' as base;

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

ReaderStyles _styles() => ReaderStyles(
  settings: const ReaderSettings(
    fontSize: 16,
    lineHeight: 1.5,
    firstLineIndent: 0,
  ),
  palette: readingPalettes.first,
);

void _visitTextSpans(InlineSpan span, void Function(TextSpan) visit) {
  if (span is! TextSpan) return;
  visit(span);
  for (final child in span.children ?? const <InlineSpan>[]) {
    _visitTextSpans(child, visit);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('single-sided borders stay single-sided and negative margins keep geometry', () {
    final block = base
        .blocksOf(
          '<p class="x">泡泡第一句。</p>',
          css:
              '.x {border-top:2px solid #ff0000;border-right:none;'
              'border-bottom:4px dotted #00ff00;border-left:3px solid #0000ff;'
              'margin:-2em 4px 1em -3px;padding:5px 8px;background:#ffeeee;border-radius:6px;}',
        )
        .single;
    final styles = _styles();
    final sides = block.borderSides!;
    expect(sides, hasLength(4));
    expect(sides[0]!.isVisible, isTrue);
    expect(sides[0]!.colorArgb, 0xFFFF0000);
    expect(sides[0]!.style, 'solid');
    expect(sides[1]!.isVisible, isFalse);
    expect(sides[2]!.style, 'dotted');
    expect(sides[3]!.colorArgb, 0xFF0000FF);
    expect(
      [for (var i = 0; i < 4; i++) styles.borderWidthForSide(block, i)],
      [2.0, 0.0, 4.0, 3.0],
    );
    expect(styles.hasVisibleBorder(block), isTrue);
    expect(styles.boxGeometry(block).borderWidths, [2.0, 0.0, 4.0, 3.0]);

    // Negative margins remain negative (not clamped to zero) and widen the
    // text column; the four sides contribute their own padding separately.
    expect(block.marginTopEm, -2.0);
    expect(block.marginRightEm, 0.25);
    expect(block.marginBottomEm, 1.0);
    expect(block.marginLeftEm, -0.1875);
    final geometry = styles.boxGeometry(block);
    expect(geometry.marginLeft, -3.0);
    expect(geometry.marginRight, 4.0);
    expect(styles.contentWidthFor(block, 320), closeTo(300.0, 0.001));

    final round = ContentBlock.fromJson(block.toJson());
    expect(
      round.borderSides!.map((s) => s?.toJson()).toList(),
      sides.map((s) => s?.toJson()).toList(),
    );
    expect(round.marginTopEm, block.marginTopEm);
    expect(round.marginLeftEm, block.marginLeftEm);
  });

  test(
    'negative adjacent vertical margin is not snapped back to a line grid',
    () {
      final blocks = base.blocksOf(
        '<p class="a">上文。</p><p class="b">压上来。</p>',
        css: '.a{margin-bottom:0em}.b{margin-top:-1em}',
      );
      expect(blocks, hasLength(2));
      final styles = _styles();
      expect(styles.gapBetween(blocks[0], blocks[1]), -16.0);
      expect(styles.leadingGapFor(blocks[1], previous: blocks[0]), -16.0);
    },
  );

  test('text-shadow and box-shadow reach the painted text and block model', () {
    final blocks = base.blocksOf(
      '<p class="halo">光晕文字</p><div class="zzw">有阴影的盒子。</div>',
      css:
          '.halo{text-shadow:0 1px 2px #112233;} '
          '.zzw{width:85%;padding:10px;background:#f1f0ed;box-shadow:0 0 3px #888;}',
    );
    final halo = blocks.first;
    expect(halo.spans.single.style.textShadows, [
      const CssShadow(
        dxEm: 0,
        dyEm: 0.0625,
        blurEm: 0.125,
        colorArgb: 0xFF112233,
      ),
    ]);
    final built = _styles().buildSpan(halo, 0, halo.text.length);
    var found = false;
    _visitTextSpans(built.span, (span) {
      if (span.text == '光晕文字') {
        found = true;
        final shadows = span.style?.shadows;
        expect(shadows, hasLength(1));
        expect(shadows!.single.offset, const Offset(0, 1));
        expect(shadows.single.blurRadius, 2.0);
        expect(shadows.single.color.toARGB32(), 0xFF112233);
      }
    });
    expect(found, isTrue);
    final box = blocks.last;
    expect(box.boxShadows, hasLength(1));
    expect(box.boxShadows!.single.dxEm, 0);
    expect(box.boxShadows!.single.dyEm, 0);
    expect(box.boxShadows!.single.blurEm, closeTo(3 / 16, 0.000001));
    expect(box.boxShadows!.single.colorArgb, 0xFF888888);
    final round = ContentBlock.fromJson(box.toJson());
    expect(round.boxShadows, box.boxShadows);
  });

  test('left/right floating dialogue bubbles let following text wrap around', () {
    final leftLong = '旁边正文继续排下去，看看怎样绕开气泡。' * 12;
    final rightLong = '右侧气泡也要有正文绕着它流动，然后再回到整行。' * 12;
    final blocks = base.blocksOf(
      '<p class="others">你好呀。</p><p>$leftLong</p>'
      '<p class="me">我说一句。</p><p>$rightLong</p>',
      css:
          '.others{float:left;width:55%;background:#eeeeee;padding:6px 10px;} '
          '.me{float:right;width:55%;background:#cce4ff;padding:6px 10px;}',
    );
    expect(blocks, hasLength(4));
    expect(blocks[0].floatSide, 'left');
    expect(blocks[2].floatSide, 'right');
    expect(blocks[0].widthFraction, 0.55);
    expect(blocks[2].backgroundArgb, 0xFFCCE4FF);
    final pages = paginateBlocks(
      blocks: blocks,
      styles: _styles(),
      maxWidth: 320,
      maxHeight: 600,
    );
    expect(pages, hasLength(3));
    expect(pages[0].fragments[0].layout, FragmentLayout.floatText);
    expect(pages[0].fragments[0].floatSide, 'left');
    expect(pages[0].fragments[0].visualWidthFraction, closeTo(0.55, 0.0001));
    expect(pages[0].fragments[1].layout, FragmentLayout.floatWrap);
    expect(pages[0].fragments[1].indentLeft, closeTo(188, 0.01));
    expect(pages[1].fragments[1].layout, FragmentLayout.floatText);
    expect(pages[1].fragments[1].floatSide, 'right');
    expect(pages[1].fragments[2].layout, FragmentLayout.floatWrap);
    expect(pages[1].fragments[2].indentRight, closeTo(188, 0.01));
    expect(pages[2].fragments.single.layout, FragmentLayout.normal);
  });

  test('float on a wrapper is adopted by its sole content block', () {
    // Reference chapter 1 DOM: .news/.mynews carry the float, while the
    // emitted paragraph comes from a nested <p>. The wrapper is not a
    // separate content block, so its single child block must carry the float.
    final blocks = base.blocksOf(
      '<div class="others"><p class="name">光</p>'
      '<div class="news"><p>就是字面意义上的真实。</p></div>'
      '<div class="clear"></div></div>'
      '<p>旁边正文。</p>'
      '<div class="me"><p class="myname">少女</p>'
      '<div class="mynews"><p>我说一句。</p></div>'
      '<div class="clear"></div></div>'
      '<p>右侧正文。</p>',
      css:
          '.others{margin:1em} '
          '.news{float:left;background:#f2f2f2;padding:.5em;margin-left:1em;'
          'border-radius:.5em} '
          '.me{margin:1em} '
          '.mynews{float:right;background:#0099ff;padding:.5em;'
          'margin-right:1.6em;border-radius:.5em}',
    );
    expect(blocks.map((b) => b.text.trim()).toList(), [
      '光',
      '就是字面意义上的真实。',
      '旁边正文。',
      '少女',
      '我说一句。',
      '右侧正文。',
    ]);
    expect(blocks[0].floatSide, isNull);
    expect(blocks[1].floatSide, 'left');
    expect(blocks[1].widthFraction, isNull);
    expect(blocks[1].backgroundArgb, 0xFFF2F2F2);
    expect(blocks[3].floatSide, isNull);
    expect(blocks[4].floatSide, 'right');
    expect(blocks[4].backgroundArgb, 0xFF0099FF);
    final pages = paginateBlocks(
      blocks: blocks,
      styles: _styles(),
      maxWidth: 320,
      maxHeight: 600,
    );
    // ignore: avoid_print
    final floated = pages
        .expand((p) => p.fragments)
        .where((f) => f.layout == FragmentLayout.floatText)
        .toList();
    expect(floated.map((f) => f.blockIndex), containsAll([1, 4]));
  });

  test('chat avatar stays inline, scaled at 12%, with hanging negative margin', () {
    final blocks = base.blocksOf(
      '<div class="others"><p class="name"><img class="photo" alt="meng" '
      'src="avatar.png"/>光</p><div class="news"><p>就是字面意义上的真实。</p></div></div>',
      css:
          // Generic p{margin:0} is the real book's rule: it must not
          // erase the .others container inset (horizontal margins
          // accumulate), or the avatar's -3em hang starts at the page
          // edge and its left half paints off-screen.
          'p{margin:0} div.others{margin:1em} '
          'p.name{font-size:.65em;text-shadow:0 2px 2px #fff} '
          '.news{background:#f2f2f2;padding:.5em;margin-left:1em;margin-top:-.1em;'
          'border-radius:.5em;float:left} '
          'img.photo{margin-right:.5em;margin-left:-3em;width:12%;vertical-align:middle;clear:both}',
      extraFiles: {'avatar.png': base64Decode(_png1x1)},
    );
    final name = blocks.firstWhere((b) => b.text.contains('\uFFFC'));
    expect(name.text, '\uFFFC光');
    expect(name.marginLeftEm, 1.0);
    final bubble = blocks.firstWhere((b) => b.text.contains('就是字面意义'));
    expect(bubble.marginLeftEm, 2.0);
    final span = name.spans.singleWhere((s) => s.style.inlineImage != null);
    expect(span.start, 0);
    expect(span.end, 1);
    expect(span.style.verticalAlign, 'middle');
    final image = span.style.inlineImage!;
    expect(image.assetId, isNotNull);
    expect(image.widthFraction, closeTo(0.12, 0.000001));
    expect(image.marginLeftEm, -3.0);
    expect(image.marginRightEm, 0.5);

    final round = ContentBlock.fromJson(name.toJson());
    final roundImage = round.spans
        .singleWhere((s) => s.style.inlineImage != null)
        .style
        .inlineImage!;
    expect(roundImage.marginLeftEm, -3.0);
    expect(roundImage.marginRightEm, 0.5);
    expect(roundImage.widthFraction, closeTo(0.12, 0.000001));

    Size? actual;
    final built = _styles().buildSpan(
      name,
      0,
      name.text.length,
      inlineImageBuilder: (data, style, size) {
        actual = size;
        return SizedBox(width: size.width, height: size.height);
      },
    );
    // p.name is .65em of the 16px reader em: 0.12 * 24em * 10.4 = 29.952.
    expect(actual!.width, closeTo(29.952, 0.001));
    expect(actual!.height, closeTo(29.952, 0.001));
    final placeholder = built.placeholderDimensions.single;
    expect(
      placeholder.size.width,
      closeTo(29.952 - 3 * 10.4 + 0.5 * 10.4, 0.001),
    );
    expect(placeholder.size.height, closeTo(29.952, 0.001));
    final widget = (built.span as TextSpan).children!
        .whereType<WidgetSpan>()
        .single;
    final slot = widget.child as SizedBox;
    expect(slot.width, closeTo(29.952 - 3 * 10.4 + 0.5 * 10.4, 0.001));
    expect(slot.height, closeTo(29.952, 0.001));
    final stack = slot.child! as Stack;
    expect(stack.clipBehavior, Clip.none);
    final position = stack.children.single as Positioned;
    expect(position.left, closeTo(-31.2, 0.001));
    expect(position.width, closeTo(29.952, 0.001));
    expect(position.height, closeTo(29.952, 0.001));
    final painted = position.child as SizedBox;
    expect(painted.width, closeTo(29.952, 0.001));
  });

  test(
    'stored book without container inset caps avatar hang at page margin',
    () {
      // Books imported before horizontal margins accumulated stored the
      // name block at marginLeftEm 0: the -3em avatar hang (-31.2dp at
      // this size) exceeded the ~20dp page margin and the left half of
      // the avatar painted off-screen. The hang is capped at the
      // available inset; the slot advance grows instead.
      final blocks = base.blocksOf(
        '<p class="name"><img class="photo" alt="meng" src="avatar.png"/>光</p>',
        css:
            'p{margin:0} p.name{font-size:.65em} '
            'img.photo{margin-right:.5em;margin-left:-3em;width:12%;'
            'vertical-align:middle}',
        extraFiles: {'avatar.png': base64Decode(_png1x1)},
      );
      final name = blocks.single;
      expect(name.marginLeftEm, 0.0);
      final built = _styles().buildSpan(name, 0, name.text.length);
      final widget = (built.span as TextSpan).children!
          .whereType<WidgetSpan>()
          .single;
      final slot = widget.child as SizedBox;
      final stack = slot.child! as Stack;
      final position = stack.children.single as Positioned;
      expect(position.left, closeTo(-20.0, 0.001));
      expect(slot.width, closeTo(29.952 - 20 + 5.2, 0.001));
    },
  );

  test(
    'opposite-side portrait keeps the original positive gap before its image',
    () {
      final blocks = base.blocksOf(
        '<p class="myname">我<img class="myphoto" src="avatar.png"/>的名字</p>',
        css:
            'p.myname{font-size:.65em} '
            'img.myphoto{margin-right:0em;margin-left:.5em;width:12%;vertical-align:middle}',
        extraFiles: {'avatar.png': base64Decode(_png1x1)},
      );
      final b = blocks.single;
      expect(b.text, '我\uFFFC的名字');
      final image = b.spans
          .singleWhere((s) => s.style.inlineImage != null)
          .style
          .inlineImage!;
      expect(image.marginLeftEm, 0.5);
      expect(image.marginRightEm, 0.0);
      final built = _styles().buildSpan(b, 0, b.text.length);
      final w = 0.12 * 24 * 10.4;
      expect(
        built.placeholderDimensions.single.size.width,
        closeTo(w + 5.2, 0.001),
      );
    },
  );
  test(
    'inline icon keeps only its own margins, not the container box inset',
    () {
      final blocks = base.blocksOf(
        '<div class="others"><div class="news"><p>他们说<a class="duokan-123"><img src="emoji.png" alt="expression"/></a>太真实了<img class="gap" src="emoji.png"/>。</p></div></div>',
        css:
            'div.others{margin:1em} .news{margin-left:1em;background:#f2f2f2;padding:.5em} '
            '.duokan-123 img{width:1.2em;vertical-align:middle} '
            '.gap{margin:0 .25em;width:1.2em;vertical-align:middle}',
        extraFiles: {'emoji.png': base64Decode(_png1x1)},
      );
      final b = blocks.single;
      expect(b.text, '他们说\uFFFC太真实了\uFFFC。');
      final images = b.spans
          .where((s) => s.style.inlineImage != null)
          .map((s) => s.style.inlineImage!)
          .toList();
      expect(images, hasLength(2));
      // The surrounding div/p context inherits a 1em inset for its text box;
      // CSS margin is not inherited, so the bare icon has no horizontal margin.
      expect(images[0].marginLeftEm, isNull);
      expect(images[0].marginRightEm, isNull);
      // Shorthand margin: 0 .25em is the image's own declaration and survives.
      expect(images[1].marginLeftEm, 0.25);
      expect(images[1].marginRightEm, 0.25);
      final built = _styles().buildSpan(b, 0, b.text.length);
      final widths = built.placeholderDimensions
          .map((p) => p.size.width)
          .toList();
      // widthFraction .05 = 1.2em; at 16px em that is 19.2px. The bare icon
      // must not grow by the ancestor's 16px side margins; .25em adds 4px.
      expect(widths[0], closeTo(19.2, 0.001));
      expect(widths[1], closeTo(19.2 + 4 + 4, 0.001));
    },
  );

  test('marginless inline emoji is pinned to its measured placeholder box', () {
    // Regression for the real chat EPUB: Image widgets resolved a 56px
    // source icon at intrinsic size instead of the 19.2px placeholder, so the
    // face spilled below a bubble and covered the next lines. A builder that
    // returns an oversized child must still be constrained by buildSpan.
    final blocks = base.blocksOf(
      '<div class="news"><p>他们说<img src="emoji.png" alt="expression"/>太真实了。</p></div>',
      css: '.news{padding:.5em} img{width:1.2em;vertical-align:middle}',
      extraFiles: {'emoji.png': base64Decode(_png1x1)},
    );
    final b = blocks.single;
    expect(b.text, '他们说\uFFFC太真实了。');
    final built = _styles().buildSpan(
      b,
      0,
      b.text.length,
      inlineImageBuilder: (data, style, size) =>
          const SizedBox(width: 200, height: 200),
    );
    final placeholder = built.placeholderDimensions.single;
    expect(placeholder.size.width, closeTo(19.2, 0.001));
    expect(placeholder.size.height, closeTo(19.2, 0.001));
    expect(placeholder.alignment, PlaceholderAlignment.middle);
    final widget = (built.span as TextSpan).children!
        .whereType<WidgetSpan>()
        .single;
    final pinned = widget.child as SizedBox;
    expect(pinned.width, closeTo(19.2, 0.001));
    expect(pinned.height, closeTo(19.2, 0.001));
    expect(pinned.child, isA<SizedBox>());
    expect((pinned.child! as SizedBox).width, 200);
  });

  test('repository asset remap rewrites inline image ids inside spans', () {
    final blocks = base.blocksOf(
      '<div class="others"><p class="name"><img class="photo" alt="meng" '
      'src="avatar.png"/>光</p></div>',
      css:
          'p.name{font-size:.65em} '
          'img.photo{margin-right:.5em;margin-left:-3em;width:12%;vertical-align:middle}',
      extraFiles: {'avatar.png': base64Decode(_png1x1)},
    );
    final block = blocks.single;
    final oldId = block.spans
        .singleWhere((s) => s.style.inlineImage != null)
        .style
        .inlineImage!
        .assetId!;
    // Simulate insertParsedBook assigning a fresh database row id.
    final newId = oldId + 1000;
    final remapped = block.remapAssetIds((id) => id == oldId ? newId : id);
    final image = remapped.spans
        .singleWhere((s) => s.style.inlineImage != null)
        .style
        .inlineImage!;
    expect(image.assetId, newId);
    expect(image.alt, 'meng');
    expect(image.widthFraction, closeTo(0.12, 0.000001));
    expect(image.marginLeftEm, -3.0);
    expect(image.marginRightEm, 0.5);
    expect(remapped.text, block.text);
    // The stored JSON and restored model keep the database id.
    final round = ContentBlock.fromJson(remapped.toJson());
    expect(
      round.spans
          .singleWhere((s) => s.style.inlineImage != null)
          .style
          .inlineImage!
          .assetId,
      newId,
    );
    // Remapping is a copy: the original parse-time block is untouched.
    expect(
      block.spans
          .singleWhere((s) => s.style.inlineImage != null)
          .style
          .inlineImage!
          .assetId,
      oldId,
    );
  });

  test('box identity keeps per-side edges apart but ignores style and vertical margins', () {
    const topSolid = ContentBlock.paragraph(
      '上单边',
      borderColorArgb: 0xFFFF0000,
      boxBorderWidthEm: 0.125,
      borderSides: [
        BlockBorderSide(colorArgb: 0xFFFF0000, widthEm: 0.125, style: 'solid'),
        null,
        null,
        null,
      ],
    );
    const topDotted = ContentBlock.paragraph(
      '上边点线',
      borderColorArgb: 0xFFFF0000,
      boxBorderWidthEm: 0.125,
      borderSides: [
        BlockBorderSide(colorArgb: 0xFFFF0000, widthEm: 0.125, style: 'dotted'),
        null,
        null,
        null,
      ],
    );
    const bottomSolid = ContentBlock.paragraph(
      '下单边',
      borderColorArgb: 0xFFFF0000,
      boxBorderWidthEm: 0.125,
      borderSides: [
        null,
        null,
        BlockBorderSide(colorArgb: 0xFFFF0000, widthEm: 0.125, style: 'solid'),
        null,
      ],
    );
    final styles = _styles();
    // Presence and colour/width of each physical edge are identity now:
    // a top-only frame must never absorb the neighbouring block's bottom edge.
    expect(
      styles.boxSignature(topSolid),
      isNot(styles.boxSignature(bottomSolid)),
    );
    // The historical rule still holds: style alone does not split a frame.
    expect(styles.boxSignature(topSolid), styles.boxSignature(topDotted));

    // Vertical margin is per-paragraph spacing. It must not break one
    // background/border frame into separate boxes (old merged-box contract).
    const first = ContentBlock.paragraph(
      '第一段',
      backgroundArgb: 0xFFF0F0F0,
      marginTopEm: 0.25,
      marginBottomEm: 0.5,
    );
    const second = ContentBlock.paragraph(
      '第二段',
      backgroundArgb: 0xFFF0F0F0,
      marginTopEm: 1.25,
      marginBottomEm: 2.0,
    );
    expect(styles.boxSignature(first), styles.boxSignature(second));
    expect(styles.sameBoxSignature(first, second), isTrue);
    expect(styles.gapBetween(first, second), closeTo(20.0, 0.001));
  });

  test('CSS clear after a chat float moves the next member below it', () {
    // Mirrors the reference book: every member ends with an empty
    // <div class="clear"></div>; the next member's name is an ordinary
    // paragraph and must not wrap beside the previous floating bubble.
    final blocks = base.blocksOf(
      '<div class="others"><p class="name">甲</p>'
      '<div class="news"><p>第一条左边气泡。</p></div>'
      '<div class="clear"></div></div>'
      '<div class="others"><p class="name">乙</p>'
      '<div class="news"><p>第二条左边气泡。</p></div>'
      '<div class="clear"></div></div>',
      css:
          '.others{margin:1em} .name{font-size:.65em;margin:0} '
          '.news{float:left;width:55%;background:#eee;padding:.5em;margin:.2em} '
          '.news p{margin:0;font-size:.8em} .clear{clear:both}',
    );
    expect(blocks, hasLength(4));
    expect(blocks.map((b) => b.text).toList(), [
      '甲',
      '第一条左边气泡。',
      '乙',
      '第二条左边气泡。',
    ]);
    expect(blocks[0].cssClear, isNull);
    expect(blocks[1].floatSide, 'left');
    expect(blocks[2].cssClear, 'both');
    expect(blocks[3].cssClear, isNull);
    expect(blocks[3].floatSide, 'left');
    // The empty marker was folded into the real block, never left as a
    // phantom paragraph or lost in persistence.
    expect(blocks.where((b) => b.text.isEmpty), isEmpty);
    final round = ContentBlock.fromJson(blocks[2].toJson());
    expect(round.cssClear, 'both');
    expect(blocks[2].copyWith(fontScale: 1.25).cssClear, 'both');
    expect(blocks[2].copyWith(cssClear: null).cssClear, isNull);

    final pages = paginateBlocks(
      blocks: blocks,
      styles: _styles(),
      maxWidth: 320,
      maxHeight: 600,
    );
    expect(pages, hasLength(1));
    final fragments = pages.single.fragments;
    final secondName = fragments.where((f) => f.blockIndex == 2);
    expect(secondName, isNotEmpty);
    // This is the fixing assertion: before cssClear the second name was
    // floatWrap with an indentLeft beside the first bubble.
    expect(secondName.every((f) => f.layout == FragmentLayout.normal), isTrue);
    expect(secondName.every((f) => f.indentLeft == 0), isTrue);
    // clearFloat restores the painted column below the float first.
    final spacer = fragments.indexWhere(
      (f) => f.layout == FragmentLayout.spacer,
    );
    final firstName = fragments.indexWhere((f) => f.blockIndex == 2);
    expect(spacer, greaterThanOrEqualTo(0));
    expect(spacer, lessThan(firstName));
    expect(fragments[spacer].height, greaterThan(0));
    final firstBubble = fragments.firstWhere(
      (f) => f.blockIndex == 1 && f.layout == FragmentLayout.floatText,
    );
    expect(firstBubble.visualHeight, greaterThan(0));
  });
}
