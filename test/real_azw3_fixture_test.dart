import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/import/mobi_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';

Uint8List _fixture(String name) =>
    File('test/fixtures/real_azw3/$name').readAsBytesSync();

List<String> _texts(ParsedBook book) => book.chapters
    .expand((chapter) => chapter.blocks)
    .map((block) => block.text)
    .where((text) => text.trim().isNotEmpty)
    .toList(growable: false);

int _suspiciousCount(List<String> texts) => texts.where((text) {
  return text.contains('\uFFFD') ||
      text.contains('\u25A1') ||
      text.contains('锟斤拷') ||
      text.contains('Ã') ||
      text.contains('â€');
}).length;

void main() {
  test('real English MOBI6+KF8 hybrid reads the complete KF8 text', () {
    final book = MobiParser.parse(
      bytes: _fixture('hound_en.azw3'),
      fileName: 'hound_en.azw3',
      fileHash: 'public-cyoa-hound-en',
    );

    expect(book.format, 'mobi');
    expect(
      book.title,
      'The Hound of the Baskervilles: Multi-POV Interactive Edition',
    );
    expect(book.author, 'Sir Arthur Conan Doyle');
    expect(book.chapters, hasLength(77));
    expect(book.assets, isEmpty);

    final texts = _texts(book);
    final joined = texts.join(' ');
    expect(texts, hasLength(1436));
    expect(joined.length, 227205);
    expect(_suspiciousCount(texts), 0);
    expect(joined, contains('Sherlock Holmes'));
    expect(joined, contains('Baskerville'));
    expect(joined, contains('Watson'));
    expect(joined, contains('Chapter 1: Mr. Sherlock Holmes'));
    expect(joined, isNot(contains('<p>')));
    expect(joined, isNot(contains('&nbsp;')));
  });

  test(
    'real Chinese MOBI6+KF8 hybrid decodes its UTF-8 text without mojibake',
    () {
      final book = MobiParser.parse(
        bytes: _fixture('hound_cn.azw3'),
        fileName: 'hound_cn.azw3',
        fileHash: 'public-cyoa-hound-cn',
      );

      expect(book.format, 'mobi');
      expect(book.title, '巴斯克维尔的猎犬：多视角原著互动典藏版');
      expect(book.author, '阿瑟·柯南·道尔');
      expect(book.chapters, hasLength(77));
      expect(book.assets, isEmpty);

      final texts = _texts(book);
      final joined = texts.join(' ');
      expect(texts, hasLength(1340));
      // The Chinese edition is smaller than the English one; it must still be
      // the full multi-chapter body rather than an index or a placeholder.
      expect(joined.length, greaterThan(80000));
      expect(_suspiciousCount(texts), 0);
      expect(joined, contains('福尔摩斯'));
      expect(joined, contains('巴斯克维尔'));
      expect(joined, contains('华生'));
      expect(joined, contains('第一章 歇洛克·福尔摩斯先生'));
      expect(joined, isNot(contains('<p>')));
    },
  );
}
