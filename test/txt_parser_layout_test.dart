import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/import/txt_parser.dart';

Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

ParsedBook _parse(String text) => TxtParser.parse(
  bytes: _utf8(text),
  fileName: 'TXT排版回归.txt',
  fileHash: 'txt-layout-test',
);

List<ContentBlock> _paragraphs(ParsedBook book) => book.chapters
    .expand((chapter) => chapter.blocks)
    .where((block) => block.type == BlockType.paragraph)
    .toList();

void main() {
  group('TXT reflow and layout', () {
    test('joins hard-wrapped prose and keeps the first-line indent', () {
      const text =
          '第一章 雨夜\n'
          '　　雨下得很大，他\n'
          '推开门，看见桌上放着一封\n'
          '没有署名的信。\n'
          '他读完信，抬起头。';
      final chapter = _parse(text).chapters.single;

      expect(chapter.title, '第一章 雨夜');
      expect(chapter.blocks, hasLength(2));
      expect(chapter.blocks[0].type, BlockType.paragraph);
      expect(chapter.blocks[0].text, '雨下得很大，他推开门，看见桌上放着一封没有署名的信。');
      expect(chapter.blocks[0].firstLineIndentEm, 2.0);
      expect(chapter.blocks[1].text, '他读完信，抬起头。');
      expect(chapter.blocks[1].firstLineIndentEm, isNull);
      expect(chapter.wordCount, countReadableCharacters(chapter.blocks));
    });

    test(
      'uses blank lines, source indentation and stranded quotes as boundaries',
      () {
        const text =
            '第一行没有标点\n'
            '\n'
            '第二行也没有标点\n'
            '　　第三行有缩进。\n'
            '\n'
            '　　“别怕。\n'
            '”\n'
            '　　他走了。';
        final parsed = _parse(text);
        final blocks = _paragraphs(parsed);

        expect(blocks.map((block) => block.text).toList(), [
          '第一行没有标点',
          '第二行也没有标点',
          '第三行有缩进。',
          '“别怕。”',
          '他走了。',
        ]);
        expect(blocks[0].firstLineIndentEm, isNull);
        expect(blocks[2].firstLineIndentEm, 2.0);
        expect(blocks[3].firstLineIndentEm, 2.0);
        expect(blocks[4].firstLineIndentEm, 2.0);
        expect(
          parsed.chapters.single.wordCount,
          countReadableCharacters(parsed.chapters.single.blocks),
        );
      },
    );

    test(
      'maps leading whitespace to a capped indent and keeps inner whitespace',
      () {
        final lines = <String>[
          '　　普通缩进一。',
          '  两个半角缩进。',
          '${List.filled(14, ' ').join()}十四个空格缩进。',
          '\t制表符缩进。',
          '没有缩进的行。',
          '内部  两个空格  和　全角　空格，以及\t制表符。',
        ];
        final blocks = _paragraphs(_parse(lines.join('\n')));

        expect(blocks, hasLength(lines.length));
        expect(blocks.map((block) => block.firstLineIndentEm).toList(), [
          2.0,
          1.0,
          4.0,
          2.0,
          null,
          null,
        ]);
        expect(blocks[0].text, '普通缩进一。');
        expect(blocks[1].text, '两个半角缩进。');
        expect(blocks[2].text, '十四个空格缩进。');
        expect(blocks[3].text, '制表符缩进。');
        expect(blocks[4].text, '没有缩进的行。');
        expect(blocks[5].text, lines.last);
        expect(blocks[5].text, contains('内部  两个空格  和　全角　空格，以及\t制表符。'));
      },
    );

    test(
      'keeps repeated whitespace when two physical lines reflow into one',
      () {
        const text =
            '第一章 空格\n'
            '他停了一下，  然后说：\n'
            '“记住　这件事。”';
        final blocks = _paragraphs(_parse(text));

        expect(blocks, hasLength(1));
        expect(blocks.single.text, '他停了一下，  然后说：“记住　这件事。”');
      },
    );

    test(
      'keeps a long paragraph whole instead of cutting at a 320-unit window',
      () {
        final sentence = '他低声说：“这一段必须完整……不能因为行很长就另起一段——哪怕还有引号。”';
        final longParagraph = '“${sentence * 20}”';

        expect(longParagraph.length, greaterThan(600));
        final parsed = _parse('第一章 长夜\n$longParagraph');
        final blocks = _paragraphs(parsed);

        expect(blocks, hasLength(1));
        expect(blocks.single.text, longParagraph);
        expect(blocks.single.firstLineIndentEm, isNull);
        expect(
          parsed.chapters.single.wordCount,
          countReadableCharacters(blocks),
        );
        expect(blocks.single.text, endsWith('。””'));
      },
    );

    test(
      'recognizes mixed decorative dividers but not plain ellipsis dots',
      () {
        const text =
            '第一章 分隔\n'
            '前文一。\n'
            '*  *  *\n'
            '—·—✦—·—\n'
            '＊～＊～＊\n'
            '---\n'
            '后文一。\n'
            '\n'
            '...\n'
            '后文二。';
        final allBlocks = _parse(text).chapters.single.blocks;
        final dividers = allBlocks
            .where((block) => block.type == BlockType.divider)
            .toList();
        final paragraphs = _paragraphs(_parse(text));

        expect(dividers, hasLength(4));
        expect(paragraphs.map((block) => block.text).toList(), [
          '前文一。',
          '后文一。',
          '...',
          '后文二。',
        ]);
        expect(
          allBlocks.where((block) => block.type == BlockType.paragraph),
          hasLength(4),
        );
      },
    );

    test(
      'joins ASCII wrapped words with one space but never inserts a CJK space',
      () {
        const text =
            '第二章 英文\n'
            'It was a long\n'
            'winter night, and the\n'
            'house was cold.\n'
            'Hello, world.';
        final blocks = _paragraphs(_parse(text));

        expect(blocks.map((block) => block.text).toList(), [
          'It was a long winter night, and the house was cold.',
          'Hello, world.',
        ]);
      },
    );

    test('keeps terminal-punctuated lines as separate paragraphs', () {
      const text =
          '第一章 一段一段\n'
          '　　第一句写完了。\n'
          '第二句也写完了。';
      final blocks = _paragraphs(_parse(text));

      expect(blocks.map((block) => block.text).toList(), [
        '第一句写完了。',
        '第二句也写完了。',
      ]);
    });

    test('resets pending prose at headings, volumes and dividers', () {
      const text =
          '第一章 起\n'
          '开头写了一半\n'
          '** ** **\n'
          '分割之后的正文。\n'
          '第二章 承\n'
          '第二章的第一句。\n'
          '第一卷 归途\n'
          '尾声落下。\n'
          '第三章 转\n'
          '最后一章。';
      final parsed = _parse(text);

      expect(parsed.chapters.map((chapter) => chapter.title), [
        '第一章 起',
        '第二章 承',
        '第一卷 归途',
        // Existing contract: unnamed prose after a volume page gets no title.
        '',
        '第三章 转',
      ]);
      expect(_paragraphs(parsed).map((block) => block.text).toList(), [
        '开头写了一半',
        '分割之后的正文。',
        '第二章的第一句。',
        '尾声落下。',
        '最后一章。',
      ]);
      expect(parsed.chapters.first.blocks.map((block) => block.type).toList(), [
        BlockType.paragraph,
        BlockType.divider,
        BlockType.paragraph,
      ]);
    });
  });
}
