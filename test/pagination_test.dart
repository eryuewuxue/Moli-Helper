import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final styles = ReaderStyles(
    settings: const ReaderSettings(),
    palette: readingPalettes.first,
  );

  List<ContentBlock> sampleBlocks() => [
    const ContentBlock.heading('第一章 风从海上来', level: 2),
    for (var i = 0; i < 9; i++)
      ContentBlock.paragraph(
        '第${i + 1}段。清晨的风从窗缝里进来，带着一点海盐的味道。'
                '她把桌上的信纸压好，听见远处的钟敲了七下。'
                '院子里桂花还没有开，叶子却已经绿得很深了。' *
            2,
      ),
    ContentBlock.quote('有些路，要一个人慢慢走。\n有些话，要等很多年才说得出口。'),
    const ContentBlock.divider(),
    ContentBlock.paragraph('最后一段。' * 260),
    const ContentBlock.image(7, text: '插图'),
    ContentBlock.paragraph('尾声：潮水退去以后，沙滩上留下细细的纹路。'),
  ];

  test('every character is placed exactly once across pages', () {
    final blocks = sampleBlocks();
    final pages = paginateBlocks(
      blocks: blocks,
      styles: styles,
      maxWidth: 320,
      maxHeight: 430,
    );
    expect(pages.length, greaterThan(3));
    for (var blockIndex = 0; blockIndex < blocks.length; blockIndex++) {
      final block = blocks[blockIndex];
      if (!block.isText || block.type == BlockType.divider) continue;
      final fragments = [
        for (final page in pages)
          for (final f in page.fragments)
            if (f.blockIndex == blockIndex) f,
      ];
      expect(
        fragments,
        isNotEmpty,
        reason: 'block $blockIndex should be paginated',
      );
      expect(fragments.first.start, 0);
      expect(fragments.last.end, block.text.length);
      var cursor = 0;
      for (final f in fragments) {
        expect(
          f.start,
          cursor,
          reason: 'no gaps or overlap at block $blockIndex',
        );
        expect(f.end, greaterThan(f.start));
        cursor = f.end;
      }
    }
  });

  test('image block appears once with its page bounded by maxHeight', () {
    final pages = paginateBlocks(
      blocks: sampleBlocks(),
      styles: styles,
      maxWidth: 320,
      maxHeight: 430,
    );
    final imageFragments = [
      for (final page in pages)
        for (final f in page.fragments)
          if (f.isImage) f,
    ];
    expect(imageFragments, hasLength(1));
    expect(imageFragments.single.blockIndex, 13);
    for (final page in pages) {
      final used = page.fragments.fold<double>(
        0,
        (sum, f) => sum + f.leadingGap + f.height + f.trailingGap,
      );
      expect(used, lessThanOrEqualTo(430 + 0.6));
    }
  });

  test('page-start anchors round-trip for responsive widths', () {
    final blocks = sampleBlocks();
    for (final size in [
      (300.0, 380.0),
      (342.0, 560.0),
      (620.0, 500.0),
      (720.0, 780.0),
    ]) {
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: size.$1,
        maxHeight: size.$2,
      );
      for (var i = 0; i < pages.length; i++) {
        final page = pages[i];
        if (page.fragments.isEmpty) continue;
        final first = page.fragments.first;
        expect(
          findPageForAnchor(pages, first.blockIndex, first.start),
          i,
          reason: 'width=${size.$1} height=${size.$2} page=$i',
        );
      }
    }
  });

  test('larger type produces more pages for the same viewport', () {
    final blocks = sampleBlocks();
    final regular = paginateBlocks(
      blocks: blocks,
      styles: styles,
      maxWidth: 330,
      maxHeight: 500,
    );
    final large = paginateBlocks(
      blocks: blocks,
      styles: ReaderStyles(
        settings: const ReaderSettings(fontSize: 28, lineHeight: 2.1),
        palette: readingPalettes.first,
      ),
      maxWidth: 330,
      maxHeight: 500,
    );
    expect(large.length, greaterThan(regular.length));
  });

  test('extreme tiny viewport still terminates and loses no text', () {
    final blocks = [ContentBlock.paragraph('长段落测试。' * 80)];
    final pages = paginateBlocks(
      blocks: blocks,
      styles: styles,
      maxWidth: 100,
      maxHeight: 100,
    );
    const original = '长段落测试。';
    final fullText = original * 80;
    final joined = pages
        .expand((p) => p.fragments)
        .map((f) => fullText.substring(f.start, f.end))
        .join();
    expect(joined, fullText);
    expect(pages.every((p) => p.fragments.isNotEmpty), isTrue);
    var total = 0;
    for (final page in pages) {
      for (final f in page.fragments) {
        expect(f.end, greaterThan(f.start));
        total += f.end - f.start;
      }
    }
    expect(total, original.length * 80);
  });

  test('span text reserves the measured paragraph indent only on the first fragment', () {
    const p = ContentBlock.paragraph('第一段');
    // A measured placeholder keeps the gap independent of glyph/font quirks.
    expect(styles.buildSpan(p, 0, 3).plainText, '\uFFFC第一段');
    expect(
      styles.buildSpan(p, 0, 3).placeholderDimensions.single.size.width,
      greaterThan(0),
    );
    expect(styles.buildSpan(p, 1, 3).plainText, '一段');
    expect(
      styles.buildSpan(const ContentBlock.heading('标题'), 0, 2).plainText,
      '标题',
    );
  });

  test('background-role image is lifted out of flow while inline images stay bounded', () {
    final styles = ReaderStyles(
      settings: const ReaderSettings(),
      palette: readingPalettes.first,
    );
    final blocks = [
      const ContentBlock.image(1, imageRole: 'background'),
      const ContentBlock.heading('标题', level: 1),
      const ContentBlock.paragraph('正文内容。'),
      const ContentBlock.image(2),
    ];
    // ContentBlock.image is const only for simple values; rebuild with const.
    final pages = paginateBlocks(
      blocks: blocks,
      styles: styles,
      maxWidth: 360,
      maxHeight: 600,
    );
    expect(pages.length, greaterThanOrEqualTo(1));
    expect(
      pages.expand((p) => p.fragments).where((f) => f.blockIndex == 0),
      isEmpty,
    );
    expect(pages.any((p) => p.fragments.any((f) => f.blockIndex == 1)), isTrue);
    expect(
      pages.any(
        (p) => p.fragments.any(
          (f) =>
              f.blockIndex == 3 && f.height == math.min(360 * 0.86, 600 * 0.56),
        ),
      ),
      isTrue,
    );
    final decoded = ContentBlock.fromJson(blocks.first.toJson());
    expect(decoded.imageRole, 'background');
    expect(decoded.assetId, 1);
  });

  test('full text pages share the same bottom baseline', () {
    const settings = ReaderSettings();
    expect(settings.paragraphSpacing, 0.0);
    final styles = ReaderStyles(
      settings: settings,
      palette: readingPalettes.first,
    );
    final blocks = List.generate(
      40,
      (i) =>
          ContentBlock.paragraph('这是第$i段。${'春日读书，字句在纸页上安静地铺开。' * (3 + i % 5)}'),
    );
    const maxHeight = 520.0;
    final pages = paginateBlocks(
      blocks: blocks,
      styles: styles,
      maxWidth: 340,
      maxHeight: maxHeight,
    );
    expect(pages.length, greaterThan(3));
    for (final page in pages.take(pages.length - 1)) {
      if (page.fragments.any((f) => f.isImage)) continue;
      final used = page.fragments.fold<double>(
        0,
        (sum, f) => sum + f.leadingGap + f.height + f.trailingGap,
      );
      // Baseline grid (1.0.32): used = grid height (504=14x36),
      // remainder absorbed by chrome divider gaps in geometry.
      expect(used, closeTo(504, 0.01));
    }
  });
  test('very long single paragraph paginates completely and quickly', () {
    // A TXT chapter can be one paragraph of tens of thousands of characters;
    // pagination must stay linear instead of re-laying out the remainder
    // for every probe.
    final text = '春日读书，字句在纸页上安静地铺开，清晨的风从窗缝里进来，带着一点海盐的味道。' * 2000;
    expect(text.length, greaterThanOrEqualTo(60000));
    final stopwatch = Stopwatch()..start();
    final pages = paginateBlocks(
      blocks: [ContentBlock.paragraph(text)],
      styles: styles,
      maxWidth: 342,
      maxHeight: 520,
    );
    stopwatch.stop();
    // Generous bound: this runs in well under a second, but CI machines vary.
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
    expect(pages.length, inInclusiveRange(100, 600));
    final joined = pages
        .expand((p) => p.fragments)
        .map((f) => text.substring(f.start, f.end))
        .join();
    expect(joined, text);
    for (final page in pages) {
      final used = page.fragments.fold<double>(
        0,
        (sum, f) => sum + f.leadingGap + f.height + f.trailingGap,
      );
      expect(used, lessThanOrEqualTo(520 + 0.6));
    }
    for (var i = 0; i < pages.length; i += 37) {
      final first = pages[i].fragments.first;
      expect(findPageForAnchor(pages, first.blockIndex, first.start), i);
    }
  });

  test(
    'long paragraph with newlines, spaces and emoji loses no characters',
    () {
      final text = '第一行文字，hello world 😀😀。\n第二行  有空格\t和标点、、\n\n' * 800;
      final pages = paginateBlocks(
        blocks: [ContentBlock.paragraph(text)],
        styles: styles,
        maxWidth: 320,
        maxHeight: 430,
      );
      var cursor = 0;
      for (final fragment in pages.expand((p) => p.fragments)) {
        expect(fragment.start, cursor);
        expect(fragment.end, greaterThan(fragment.start));
        cursor = fragment.end;
      }
      expect(cursor, text.length);
      final joined = pages
          .expand((p) => p.fragments)
          .map((f) => text.substring(f.start, f.end))
          .join();
      expect(joined, text);
    },
  );
}
