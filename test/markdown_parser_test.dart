import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/chapter_codec.dart';
import 'package:moli_reader/import/markdown_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';

ParsedBook parseMd(
  String source, {
  String fileName = 'note.md',
  String fileHash = 'markdown-test',
}) => MarkdownParser.parse(
  bytes: Uint8List.fromList(utf8.encode(source)),
  fileName: fileName,
  fileHash: fileHash,
);

List<ContentBlock> blocksOf(String source) =>
    parseMd(source).chapters.single.blocks;

ContentBlock singleBlock(String source) {
  final blocks = blocksOf(source);
  expect(blocks, hasLength(1));
  return blocks.single;
}

InlineStyle styleAt(String text, List<InlineSpanData> spans, String needle) {
  final offset = text.indexOf(needle);
  expect(offset, isNonNegative, reason: 'missing "$needle" in: $text');
  for (final span in spans) {
    if (span.start <= offset && offset < span.end) return span.style;
  }
  return const InlineStyle();
}

InlineStyle blockStyle(ContentBlock block, String needle) =>
    styleAt(block.text, block.spans, needle);

void main() {
  group('API, metadata and decoding', () {
    test('accepts .md, .markdown, .mdown and .mkd in any case', () {
      expect(
        MarkdownParser.supportedExtensions,
        containsAll(<String>['.md', '.markdown', '.mdown', '.mkd']),
      );
      for (final extension in <String>['.md', '.markdown', '.mdown', '.mkd']) {
        expect(MarkdownParser.isSupportedFileName('Book$extension'), isTrue);
        expect(
          MarkdownParser.isSupportedFileName('BOOK${extension.toUpperCase()}'),
          isTrue,
        );
      }
      expect(MarkdownParser.isSupportedFileName('book.mdx'), isFalse);
      expect(MarkdownParser.isSupportedFileName('book.txt'), isFalse);
      expect(MarkdownParser.isSupportedFileName('bookmarkdown'), isFalse);
    });

    test('front matter title/author win and book identity is preserved', () {
      final book = parseMd(
        '''---
title: "星 & 海: 纪"
author: 'Ada Lovelace'
tags: [ignored]
---

# 文档标题

正文。
''',
        fileName: 'library/fallback_file.md',
        fileHash: 'hash-42',
      );
      expect(book.id, 'hash-42');
      expect(book.format, 'markdown');
      expect(book.fileName, 'fallback_file.md');
      expect(book.title, '星 & 海: 纪');
      expect(book.author, 'Ada Lovelace');
      expect(book.chapters, hasLength(1));
      final chapter = book.chapters.single;
      expect(chapter.title, book.title);
      expect(chapter.blocks, hasLength(2));
      expect(chapter.blocks[0].type, BlockType.heading);
      expect(chapter.blocks[0].text, '文档标题');
      expect(chapter.blocks[1].text, '正文。');
      expect(book.totalWords, chapter.wordCount);
    });

    test('first H1 and filename metadata are the fallbacks', () {
      expect(parseMd('# 首个标题\n\n正文').title, '首个标题');
      final fromName = parseMd('只有正文', fileName: '星河_笔记.md');
      expect(fromName.title, '星河 笔记');
      expect(fromName.author, '佚名');
      final dashed = parseMd('正文', fileName: '星海 - 刘慈欣.md');
      expect(dashed.title, '星海');
      expect(dashed.author, '刘慈欣');
    });

    test('front matter accepts CRLF, closing dots, case and YAML quotes', () {
      final book = parseMd(
        '---\n'
        'TITLE:  "A \\"quoted\\" title"  # comment\n'
        'Author: \'O\'\'Brien\'\n'
        'ignored: value\n'
        '...\n'
        '\n'
        '# Heading\n',
      );
      expect(book.title, 'A "quoted" title');
      expect(book.author, "O'Brien");
      expect(book.chapters.single.blocks.single.text, 'Heading');
    });

    test('unterminated front matter is ordinary document content', () {
      final book = parseMd('---\ntitle: not metadata\n\n# Real title');
      expect(book.title, 'Real title');
      final blocks = book.chapters.single.blocks;
      expect(blocks.first.type, BlockType.divider);
      expect(blocks.any((b) => b.text == 'title: not metadata'), isTrue);
    });

    test('UTF-8 BOM and CRLF are normalized without losing text', () {
      final bytes = Uint8List.fromList(<int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode(
          '---\r\ntitle: CRLF BOM\r\n---\r\n\r\n# Heading\r\n\r\nline one\r\nline two',
        ),
      ]);
      final book = MarkdownParser.parse(
        bytes: bytes,
        fileName: 'bom.md',
        fileHash: 'bom',
      );
      expect(book.title, 'CRLF BOM');
      final blocks = book.chapters.single.blocks;
      expect(blocks.map((b) => b.text).toList(), <String>[
        'Heading',
        'line one line two',
      ]);
    });

    test('UTF-16LE BOM input uses the shared byte decoder', () {
      final source = '---\ntitle: 编码\nauthor: 作者\n---\n\n正文';
      final units = source.codeUnits;
      final bytes = Uint8List(2 + units.length * 2);
      bytes[0] = 0xFF;
      bytes[1] = 0xFE;
      for (var i = 0; i < units.length; i++) {
        bytes[2 + i * 2] = units[i] & 0xFF;
        bytes[2 + i * 2 + 1] = units[i] >> 8;
      }
      final book = MarkdownParser.parse(
        bytes: bytes,
        fileName: 'utf16.mkd',
        fileHash: 'utf16',
      );
      expect(book.title, '编码');
      expect(book.author, '作者');
      expect(book.chapters.single.blocks.single.text, '正文');
    });

    test('parseText trims a BOM and uses the supplied hash', () {
      final book = MarkdownParser.parseText(
        '\uFEFF# Title',
        fileName: 'note.md',
        fileHash: 'text-id',
      );
      expect(book.id, 'text-id');
      expect(book.title, 'Title');
    });

    test('empty bytes fail with the shared empty error kind', () {
      expect(
        () => MarkdownParser.parse(
          bytes: Uint8List(0),
          fileName: 'empty.md',
          fileHash: 'empty',
        ),
        throwsA(
          isA<BookImportException>().having(
            (e) => e.kind,
            'kind',
            BookImportFailureKind.empty,
          ),
        ),
      );
    });
  });

  group('block structure', () {
    test('ATX headings cover levels 1-6 and strip closing hashes', () {
      final blocks = blocksOf(
        '# One\n\n## Two ##\n\n### Three ###  \n\n'
        '#### Four\n\n##### Five\n\n###### Six\n',
      );
      expect(blocks.map((b) => b.type).toSet(), <BlockType>{BlockType.heading});
      expect(blocks.map((b) => b.level).toList(), <int>[1, 2, 3, 4, 5, 6]);
      expect(blocks.map((b) => b.text).toList(), <String>[
        'One',
        'Two',
        'Three',
        'Four',
        'Five',
        'Six',
      ]);
    });

    test('ATX needs a space after 1-6 hashes', () {
      final blocks = blocksOf('#NoSpace\n\n####### Seven\n\n#');
      expect(blocks.map((b) => b.type).toList(), <BlockType>[
        BlockType.paragraph,
        BlockType.paragraph,
        BlockType.heading,
      ]);
      expect(blocks[0].text, '#NoSpace');
      expect(blocks[1].text, '####### Seven');
      expect(blocks[2].level, 1);
      expect(blocks[2].text, isEmpty);
    });

    test('ATX heading text keeps inline formatting', () {
      final heading = singleBlock('## A **bold** heading');
      expect(heading.text, 'A bold heading');
      expect(blockStyle(heading, 'bold').bold, isTrue);
    });

    test('setext headings map = to 1 and - to 2, not dividers', () {
      final blocks = blocksOf('Title\n=====\n\nSubtitle\n--------\n');
      expect(blocks, hasLength(2));
      expect(blocks[0].type, BlockType.heading);
      expect(blocks[0].level, 1);
      expect(blocks[0].text, 'Title');
      expect(blocks[1].type, BlockType.heading);
      expect(blocks[1].level, 2);
      expect(blocks[1].text, 'Subtitle');
    });

    test('thematic breaks in all marker styles become dividers', () {
      final blocks = blocksOf('before\n\n---\n\n***\n\n_ _ _\n\nafter');
      expect(blocks.map((b) => b.type).toList(), <BlockType>[
        BlockType.paragraph,
        BlockType.divider,
        BlockType.divider,
        BlockType.divider,
        BlockType.paragraph,
      ]);
      expect(blocks.first.text, 'before');
      expect(blocks.last.text, 'after');
    });

    test('blank lines separate paragraphs and hard breaks survive', () {
      final blocks = blocksOf('one\n\ntwo  \nthree\\\nfour');
      expect(blocks.map((b) => b.text).toList(), <String>[
        'one',
        'two\nthree\nfour',
      ]);
    });

    test('ASCII soft breaks become one space without eating spaces', () {
      final block = singleBlock('Hello,\nworld.\nNext line.');
      expect(block.text, 'Hello, world. Next line.');
    });

    test('CJK soft breaks do not insert ASCII spaces', () {
      expect(singleBlock('你好\n世界').text, '你好世界');
      expect(singleBlock('你好\n，世界').text, '你好，世界');
      expect(singleBlock('English\n，中文').text, 'English，中文');
      expect(singleBlock('你好  \n世界').text, '你好\n世界');
      expect(singleBlock('你好\\\n世界').text, '你好\n世界');
    });

    test('blockquotes strip markers, keep inline styles and recurse', () {
      final blocks = blocksOf(
        '> quoted **bold**\n> second\n>\n> > inner\n\noutside',
      );
      expect(blocks.map((b) => b.type).toList(), <BlockType>[
        BlockType.quote,
        BlockType.quote,
        BlockType.paragraph,
      ]);
      expect(blocks[0].text, 'quoted bold second');
      expect(blockStyle(blocks[0], 'bold').bold, isTrue);
      expect(blocks[1].text, 'inner');
      expect(blocks[2].text, 'outside');
    });

    test('blockquotes support lazy continuation and list markers as text', () {
      final lazy = blocksOf('> first\nlazy line');
      expect(lazy.single.type, BlockType.quote);
      expect(lazy.single.text, 'first lazy line');

      final listQuote = blocksOf('> - one\n> - two');
      expect(listQuote, hasLength(2));
      expect(listQuote[0].type, BlockType.quote);
      expect(listQuote[0].text, '• one');
      expect(listQuote[0].text.contains('•'), isTrue);
      expect(listQuote[1].text, '• two');
    });

    test('an empty blockquote still produces one quote block', () {
      final blocks = blocksOf('>');
      expect(blocks.single.type, BlockType.quote);
      expect(blocks.single.text, isEmpty);
    });
  });

  group('fenced code blocks', () {
    test('backtick fences keep text, first info token and monospace spans', () {
      final block = singleBlock('''```dart info
final x = 1;
  return x;
```
''');
      expect(block.type, BlockType.paragraph);
      expect(block.preformatted, isTrue);
      expect(block.codeLanguage, 'dart');
      expect(block.text, 'final x = 1;\n  return x;');
      expect(block.spans, hasLength(1));
      expect(block.spans.single.start, 0);
      expect(block.spans.single.end, block.text.length);
      expect(block.spans.single.style.monospace, isTrue);
      expect(block.spans.single.style.bold, isFalse);
    });

    test('tilde fences work and preserve markup literally', () {
      final block = singleBlock('''~~~python
s = "**not bold** &amp; `code`"
~~~
''');
      expect(block.preformatted, isTrue);
      expect(block.codeLanguage, 'python');
      expect(block.text, 's = "**not bold** &amp; `code`"');
      expect(block.spans.single.style.monospace, isTrue);
    });

    test('closing fence must be the same character and at least as long', () {
      final block = singleBlock('''````markdown
```
inside
```
````
''');
      expect(block.preformatted, isTrue);
      expect(block.text, '```\ninside\n```');
    });

    test('an unclosed fence consumes the rest without dropping lines', () {
      final block = singleBlock('''~~~
alpha
beta
''');
      expect(block.preformatted, isTrue);
      expect(block.text, 'alpha\nbeta\n');
      expect(block.codeLanguage, isNull);
    });

    test('opening fence indentation is stripped from content', () {
      final block = singleBlock('''  ```
  alpha
    beta
  ```
''');
      expect(block.text, 'alpha\n  beta');
      expect(block.preformatted, isTrue);
    });

    test('empty fence, paragraph interruption, and different closing char', () {
      final empty = singleBlock('```\n```');
      expect(empty.preformatted, isTrue);
      expect(empty.text, isEmpty);
      expect(empty.spans, isEmpty);

      final split = blocksOf('before\n```\ncode\n```\nafter');
      expect(split.map((b) => b.text).toList(), <String>[
        'before',
        'code',
        'after',
      ]);
      expect(split[1].preformatted, isTrue);

      final mixed = singleBlock('''```
text
~~~
more
```
''');
      expect(mixed.text, 'text\n~~~\nmore');
    });
  });

  group('lists', () {
    test('unordered markers become list items without the marker in text', () {
      final blocks = blocksOf('- one\n* two\n+ three');
      expect(blocks.map((b) => b.text).toList(), <String>[
        'one',
        'two',
        'three',
      ]);
      for (final block in blocks) {
        expect(block.type, BlockType.paragraph);
        expect(block.listKind, ListKind.unordered);
        expect(block.listDepth, 0);
        expect(block.listMarker, '•');
        expect(block.listIndex, isNull);
      }
    });

    test('ordered lists keep start numbers, delimiters and increments', () {
      final blocks = blocksOf('3. three\n4. four\n\n1) one\n2) two');
      expect(blocks.map((b) => b.listKind).toSet(), <ListKind>{
        ListKind.ordered,
      });
      expect(blocks.map((b) => b.listIndex).toList(), <int>[3, 4, 1, 2]);
      expect(blocks.map((b) => b.listMarker).toList(), <String>[
        '3.',
        '4.',
        '1)',
        '2)',
      ]);
      expect(blocks.map((b) => b.text).toList(), <String>[
        'three',
        'four',
        'one',
        'two',
      ]);
    });

    test('ordered list ordinals follow sequence, not source numbers', () {
      final blocks = blocksOf('1. a\n1. b\n1. c');
      expect(blocks.map((b) => b.listIndex).toList(), <int>[1, 2, 3]);
      expect(blocks.map((b) => b.listMarker).toList(), <String>[
        '1.',
        '2.',
        '3.',
      ]);
    });

    test('nested unordered list depth is shifted under its parent', () {
      final blocks = blocksOf('''
- outer
  - inner
  - inner two
- outer two
''');
      expect(blocks.map((b) => b.text).toList(), <String>[
        'outer',
        'inner',
        'inner two',
        'outer two',
      ]);
      expect(blocks.map((b) => b.listDepth).toList(), <int>[0, 1, 1, 0]);
      expect(blocks.map((b) => b.listMarker).toList(), <String>[
        '•',
        '•',
        '•',
        '•',
      ]);
    });

    test('nested ordered list depth, markers, and indices are coherent', () {
      final blocks = blocksOf('''
1. outer
   1. inner
   2. inner two
2. outer two
''');
      expect(blocks.map((b) => b.listDepth).toList(), <int>[0, 1, 1, 0]);
      expect(blocks.map((b) => b.listIndex).toList(), <int>[1, 1, 2, 2]);
      expect(blocks.map((b) => b.listMarker).toList(), <String>[
        '1.',
        '1.',
        '2.',
        '2.',
      ]);
      expect(blocks.map((b) => b.text).toList(), <String>[
        'outer',
        'inner',
        'inner two',
        'outer two',
      ]);
    });

    test('list item inline styles, continuation, and empty items survive', () {
      final styled = singleBlock('- **bold** and *em*');
      expect(styled.listKind, ListKind.unordered);
      expect(styled.text, 'bold and em');
      expect(blockStyle(styled, 'bold').bold, isTrue);
      expect(blockStyle(styled, 'em').italic, isTrue);

      final continued = blocksOf('- first line\n  continuation\n- second');
      expect(continued.map((b) => b.text).toList(), <String>[
        'first line continuation',
        'second',
      ]);

      final empty = blocksOf('-\n- two');
      expect(empty, hasLength(2));
      expect(empty[0].text, isEmpty);
      expect(empty[0].listMarker, '•');
      expect(empty[1].text, 'two');
    });

    test('lists interrupt paragraphs; task checkbox text is not swallowed', () {
      final blocks = blocksOf('before\n- [ ] todo\n- done');
      expect(blocks, hasLength(3));
      expect(blocks[0].type, BlockType.paragraph);
      expect(blocks[0].listKind, isNull);
      expect(blocks[1].listKind, ListKind.unordered);
      expect(blocks[1].text, '[ ] todo');
      expect(blocks[2].text, 'done');
    });

    test('multiple paragraphs in a list item are not lost', () {
      final blocks = blocksOf('- first\n\n  second paragraph\n\n- next');
      expect(blocks.map((b) => b.text).toList(), <String>[
        'first',
        'second paragraph',
        'next',
      ]);
      expect(blocks[0].listKind, ListKind.unordered);
      expect(blocks[1].listKind, isNull);
      expect(blocks[2].listKind, ListKind.unordered);
    });
  });

  group('GFM pipe tables', () {
    test(
      'header, body, alignment, formatting and escaped pipes are mapped',
      () {
        final table = singleBlock('''
| 名称 | 数量 | 备注 |
| :--- | :---: | ---: |
| 苹果 | 2 | **新鲜** |
| A \\| B | 3 | ok |
''');
        expect(table.isTable, isTrue);
        expect(table.type, BlockType.paragraph);
        expect(table.tableRows, hasLength(3));
        expect(table.tableRows[0].header, isTrue);
        expect(table.tableRows[1].header, isFalse);
        expect(table.tableRows[0].cells.map((c) => c.text).toList(), <String>[
          '名称',
          '数量',
          '备注',
        ]);
        expect(table.tableRows[1].cells.map((c) => c.text).toList(), <String>[
          '苹果',
          '2',
          '新鲜',
        ]);
        expect(table.tableRows[2].cells[0].text, 'A | B');
        expect(table.tableRows[2].cells[1].text, '3');
        expect(table.tableRows[0].cells[0].align, ContentTextAlign.start);
        expect(table.tableRows[0].cells[1].align, ContentTextAlign.center);
        expect(table.tableRows[0].cells[2].align, ContentTextAlign.end);
        expect(table.tableRows[1].cells[2].align, ContentTextAlign.end);
        expect(table.tableRows[0].cells.every((c) => c.header), isTrue);
        expect(table.tableRows[1].cells.any((c) => c.header), isFalse);
        final strong = table.tableRows[1].cells[2];
        expect(styleAt(strong.text, strong.spans, '新鲜').bold, isTrue);
      },
    );

    test('tables without outer pipes map aligns including no alignment', () {
      final table = singleBlock('''
left | center | right | plain
:--- | :---: | ---: | ---
a | b | c | d
''');
      expect(table.isTable, isTrue);
      final body = table.tableRows[1];
      expect(body.cells.map((c) => c.text).toList(), <String>[
        'a',
        'b',
        'c',
        'd',
      ]);
      expect(body.cells.map((c) => c.align).toList(), <ContentTextAlign?>[
        ContentTextAlign.start,
        ContentTextAlign.center,
        ContentTextAlign.end,
        null,
      ]);
    });

    test('short rows are padded and extra cells are ignored per GFM', () {
      final table = singleBlock('''
| a | b |
| --- | --- |
| 1 |
| 2 | 3 | extra |
''');
      expect(table.tableRows, hasLength(3));
      expect(table.tableRows[1].cells, hasLength(2));
      expect(table.tableRows[1].cells[0].text, '1');
      expect(table.tableRows[1].cells[1].text, isEmpty);
      expect(table.tableRows[2].cells, hasLength(2));
      expect(table.tableRows[2].cells[1].text, '3');
    });

    test(
      'malformed tables are paragraphs; a pipe-less paragraph ends a table',
      () {
        final malformed = blocksOf('| a | b |\n| --- |\n| 1 | 2 |');
        expect(malformed.any((b) => b.isTable), isFalse);
        expect(malformed.map((b) => b.text).join(' ').contains('---'), isTrue);

        final ended = blocksOf(
          '| a | b |\n| --- | --- |\n| 1 | 2 |\nafter paragraph',
        );
        expect(ended, hasLength(2));
        expect(ended[0].isTable, isTrue);
        expect(ended[1].isTable, isFalse);
        expect(ended[1].text, 'after paragraph');
      },
    );

    test('a table inside a blockquote is preserved as a real table', () {
      final blocks = blocksOf('''
> | a | b |
> | --- | --- |
> | 1 | 2 |
''');
      expect(blocks, hasLength(1));
      // ContentBlock.table has no quote field, so table structure wins here.
      expect(blocks.single.type, BlockType.paragraph);
      expect(blocks.single.isTable, isTrue);
      expect(blocks.single.tableRows, hasLength(2));
      expect(blocks.single.tableRows[1].cells[1].text, '2');
    });
  });

  group('storage encoding', () {
    test('parseEncoded round-trips rich blocks through the shared codec', () {
      const source =
          '---\ntitle: 往返\n---\n\n# Head\n\n- **one**\n- two\n\n| a | b |\n| --- | --- |\n| 1 | 2 |';
      final bytes = Uint8List.fromList(utf8.encode(source));
      final encoded = MarkdownParser.parseEncoded(
        bytes: bytes,
        fileName: 'roundtrip.markdown',
        fileHash: 'roundtrip-id',
      );
      expect(encoded.id, 'roundtrip-id');
      expect(encoded.title, '往返');
      expect(encoded.format, 'markdown');
      expect(encoded.fileName, 'roundtrip.markdown');
      expect(encoded.chapters, hasLength(1));
      final stored = encoded.chapters.single;
      expect(stored.title, '往返');
      expect(stored.storedBlocks, isNotEmpty);
      final decoded = decodeStoredChapterBlocks(stored.storedBlocks);
      final direct = parseMd(
        source,
        fileName: 'roundtrip.markdown',
      ).chapters.single.blocks;
      expect(decoded.length, direct.length);
      expect(
        decoded.map((b) => b.text).toList(),
        direct.map((b) => b.text).toList(),
      );
      expect(decoded[1].listKind, ListKind.unordered);
      expect(decoded[1].text, 'one');
      expect(blockStyle(decoded[1], 'one').bold, isTrue);
      expect(decoded[2].text, 'two');
      expect(decoded[3].isTable, isTrue);
      expect(decoded[3].tableRows[1].cells[1].text, '2');
    });

    test('bytes over the 100 MB ceiling fail before decoding', () {
      final oversized = Uint8List(MarkdownParser.maxBytes + 1);
      expect(
        () => MarkdownParser.parse(
          bytes: oversized,
          fileName: 'huge.md',
          fileHash: 'huge',
        ),
        throwsA(
          isA<BookImportException>().having(
            (e) => e.kind,
            'kind',
            BookImportFailureKind.tooLarge,
          ),
        ),
      );
    });
  });
}
