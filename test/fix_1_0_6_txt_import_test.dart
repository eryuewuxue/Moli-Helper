import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/chapter_codec.dart';
import 'package:moli_reader/import/txt_parser.dart';

Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

String _body(int seed, [int lines = 6]) => [
  for (var i = 0; i < lines; i++)
    '第$seed段第$i行，他推开门，看见窗外的风很轻，桌上放着一封信，'
        '心里想着远方的人和事，慢慢地走了出去。',
].join('\n');

void main() {
  group('1.0.6 TXT import speed: recognition unchanged', () {
    test('decorative affixes: prefix, suffix and safe-line fast path', () {
      // Lines exercising every branch of the pre-screened affix
      // stripper: emoji prefix, symbol suffix, both, neither, opening
      // quote, dialogue, and a prose line ending in an ornament.
      final text = [
        '🍋 1、开始',
        _body(1),
        '★第二章 晴天 ★',
        _body(2),
        '《第三章》不是标题只是书名',
        _body(3),
        '“第四章你看了吗？”她问道。',
        _body(4),
        '◆后记◆',
        _body(5),
        '他笑了笑，心里开出一朵花❀',
        _body(6),
      ].join('\n');
      final parsed = TxtParser.parse(
        bytes: _utf8(text),
        fileName: '装饰.txt',
        fileHash: 'h',
      );
      expect(parsed.chapters.map((c) => c.title), ['1、开始', '第二章 晴天', '后记']);
      final allText = parsed.chapters
          .expand((c) => c.blocks)
          .map((b) => b.text)
          .join('\n');
      expect(allText, contains('《第三章》不是标题只是书名'));
      expect(allText, contains('“第四章你看了吗？”她问道。'));
      expect(allText, contains('他笑了笑，心里开出一朵花❀'));
    });

    test('番外 restart, volume page and in-book list stay correct', () {
      final text = [
        '第一卷 风起',
        '1、甲',
        _body(1),
        '感谢名单如下：',
        '1、第一位书友',
        '2、第二位书友',
        '3、第三位书友',
        '2、乙',
        _body(2),
        '第二卷 云涌',
        '3、丙',
        _body(3),
        '🔑 完本感言：但愿人长久',
        _body(4),
        '番外',
        '🍋 1、婚礼',
        _body(5),
        '🍋 2、十年',
        _body(6),
      ].join('\n');
      final parsed = TxtParser.parse(
        bytes: _utf8(text),
        fileName: '卷章.txt',
        fileHash: 'h',
      );
      expect(parsed.chapters.map((c) => '${c.kind}:${c.title}'), [
        'volume:第一卷 风起',
        'chapter:1、甲',
        'chapter:2、乙',
        'volume:第二卷 云涌',
        'chapter:3、丙',
        'chapter:完本感言：但愿人长久',
        'chapter:1、婚礼',
        'chapter:2、十年',
      ]);
      // The thank-you list stayed inside chapter 1 as prose.
      expect(
        parsed.chapters[1].blocks.map((b) => b.text).join('\n'),
        contains('2、第二位书友'),
      );
    });

    test('CRLF and lone-CR books parse identically to LF', () {
      final lf = '第一章 甲\n${_body(1)}\n第二章 乙\n${_body(2)}';
      final expected = TxtParser.parse(
        bytes: _utf8(lf),
        fileName: 'a.txt',
        fileHash: 'h',
      );
      for (final variant in [
        lf.replaceAll('\n', '\r\n'),
        lf.replaceAll('\n', '\r'),
      ]) {
        final parsed = TxtParser.parse(
          bytes: _utf8(variant),
          fileName: 'a.txt',
          fileHash: 'h',
        );
        expect(
          parsed.chapters.map((c) => c.title),
          expected.chapters.map((c) => c.title),
        );
        expect(
          parsed.chapters.expand((c) => c.blocks).map((b) => b.text).join('|'),
          expected.chapters
              .expand((c) => c.blocks)
              .map((b) => b.text)
              .join('|'),
        );
        expect(parsed.totalWords, expected.totalWords);
      }
    });

    test('word counts match countReadableCharacters exactly', () {
      final longParagraph = '风吹过原野带来麦田的气息。' * 80;
      final text = [
        '第一章 甲',
        '有 空格 和　全角空格 的一行。',
        '不换行空格\u00A0在这里。',
        '***',
        longParagraph,
        '第二章 乙',
        _body(2),
      ].join('\n');
      final parsed = TxtParser.parse(
        bytes: _utf8(text),
        fileName: '字数.txt',
        fileHash: 'h',
      );
      for (final chapter in parsed.chapters) {
        expect(
          chapter.wordCount,
          countReadableCharacters(chapter.blocks),
          reason: chapter.title,
        );
      }
    });

    test('parseEncoded round-trips titles, kinds, counts and blocks', () {
      final text = [
        '第一卷 风起',
        for (var c = 1; c <= 30; c++) ...[
          '第$c章 标题$c',
          _body(c, 12),
          '***',
          _body(c + 100, 4),
        ],
      ].join('\n');
      final bytes = _utf8(text);
      final plain = TxtParser.parse(
        bytes: bytes,
        fileName: '编码.txt',
        fileHash: 'h',
      );
      final encoded = TxtParser.parseEncoded(
        bytes: bytes,
        fileName: '编码.txt',
        fileHash: 'h',
      );
      expect(encoded.chapters.length, plain.chapters.length);
      expect(encoded.totalWords, plain.totalWords);
      var compressed = 0;
      for (var i = 0; i < plain.chapters.length; i++) {
        final a = plain.chapters[i];
        final b = encoded.chapters[i];
        expect(b.title, a.title);
        expect(b.kind, a.kind);
        expect(b.wordCount, a.wordCount);
        if (isCompressedStoredChapter(b.storedBlocks)) compressed++;
        final decoded = decodeStoredChapterBlocks(b.storedBlocks);
        expect(
          decoded.map((x) => '${x.type.name}:${x.text}'),
          a.blocks.map((x) => '${x.type.name}:${x.text}'),
        );
      }
      // Body chapters are large enough to take the compressed form.
      expect(compressed, greaterThan(20));
    });
  });

  group('1.0.6 encoding sniff + chunked GBK', () {
    test('large clean GBK decodes byte-exact through the chunk path', () {
      final chapter = '第一章 晴天\n${_body(1, 40)}\n';
      final text = chapter * 400; // > 512 KB in GBK bytes
      final bytes = Uint8List.fromList(gbk.encode(text));
      expect(bytes.length, greaterThan(512 * 1024));
      expect(TxtParser.decodeText(bytes), text);
    });

    test('GB18030 four-byte and 0x80 euro survive chunked decode', () {
      final chapter = '第一章 晴天\n${_body(1, 40)}\n';
      final text = chapter * 400;
      final bytes = BytesBuilder()
        ..add(gbk.encode(text))
        // U+20000 in GB18030 four-byte form, then 0x80 = €, then text.
        ..add(const [149, 50, 130, 54, 0x80])
        ..add(gbk.encode('尾声。\n'));
      final decoded = TxtParser.decodeText(bytes.takeBytes());
      expect(decoded, contains('\u{20000}'));
      expect(decoded, contains('€'));
      expect(decoded, contains('尾声。'));
    });

    test('GBK body behind a long ASCII preamble is not read as UTF-8', () {
      final preamble = 'Chapter list and notes in plain ASCII.\n' * 4000;
      final body = '第一章 晴天\n${_body(1, 40)}\n' * 200;
      final bytes = BytesBuilder()
        ..add(ascii.encode(preamble))
        ..add(gbk.encode(body));
      final decoded = TxtParser.decodeText(bytes.takeBytes());
      expect(decoded, contains('第一章 晴天'));
      expect(decoded, contains('窗外的风很轻'));
    });

    test('large UTF-8 book still decodes as UTF-8', () {
      final text = '第一章 晴天\n${_body(1, 40)}\n' * 400;
      expect(TxtParser.decodeText(_utf8(text)), text);
    });
  });

  group('1.0.6 synthetic large book', () {
    test('4000 chapters parse with correct numbering', () {
      final buffer = StringBuffer('书名：合成大书\n作者：基准\n');
      for (var c = 1; c <= 4000; c++) {
        if (c % 2 == 0) {
          buffer.writeln('🍋 $c、风起之时');
        } else {
          buffer.writeln('第$c章 山外有山');
        }
        buffer.writeln(_body(c, 20));
      }
      buffer.writeln('番外');
      buffer.writeln('🍋 1、番外一');
      buffer.writeln(_body(1, 10));
      final bytes = _utf8(buffer.toString());
      final watch = Stopwatch()..start();
      final encoded = TxtParser.parseEncoded(
        bytes: bytes,
        fileName: '合成大书.txt',
        fileHash: 'h',
      );
      watch.stop();
      // Timing is evidence, not an assertion (host load varies); the
      // before/after numbers live in NOTES.md.
      // ignore: avoid_print
      print(
        'synthetic ${bytes.length} bytes parseEncoded '
        '${watch.elapsedMilliseconds}ms chapters=${encoded.chapters.length}',
      );
      expect(encoded.chapters.length, 4002); // preamble + 4000 + 番外1
      expect(encoded.chapters[1].title, '第1章 山外有山');
      expect(encoded.chapters[4000].title, '4000、风起之时');
      expect(encoded.chapters.last.title, '1、番外一');
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('real sample still yields 1107 chapters', () {
      final samplePath =
          Platform.environment['MOLI_TXT_SAMPLE'] ??
          '../user/files/_________________1_tl94.txt';
      final sampleFile = File(samplePath);
      if (!sampleFile.existsSync()) {
        markTestSkipped('real sample not present at $samplePath');
        return;
      }
      final watch = Stopwatch()..start();
      final encoded = TxtParser.parseEncoded(
        bytes: sampleFile.readAsBytesSync(),
        fileName: '我真没想重生啊.txt',
        fileHash: 'sample',
      );
      watch.stop();
      // ignore: avoid_print
      print(
        'real sample parseEncoded ${watch.elapsedMilliseconds}ms '
        'chapters=${encoded.chapters.length}',
      );
      expect(encoded.chapters, hasLength(1107));
      expect(encoded.chapters.last.title, '《重生2》短剧上线了！');
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
