import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/import/mobi_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';

typedef _ExthItem = ({int type, List<int> data});

void _u16(Uint8List out, int offset, int value) {
  final data = ByteData.sublistView(out);
  data.setUint16(offset, value, Endian.big);
}

void _u32(Uint8List out, int offset, int value) {
  final data = ByteData.sublistView(out);
  data.setUint32(offset, value, Endian.big);
}

Uint8List _ascii(String text) => Uint8List.fromList(text.codeUnits);
Uint8List _utf8(String text) => Uint8List.fromList(utf8.encode(text));

void _putAscii(Uint8List out, int offset, String text) {
  for (var i = 0; i < text.length; i++) {
    out[offset + i] = text.codeUnitAt(i);
  }
}

Uint8List _exthBytes(List<_ExthItem> items) {
  var size = 12;
  for (final item in items) {
    size += 8 + item.data.length;
  }
  final out = Uint8List(size);
  _putAscii(out, 0, 'EXTH');
  _u32(out, 4, size);
  _u32(out, 8, items.length);
  var position = 12;
  for (final item in items) {
    _u32(out, position, item.type);
    _u32(out, position + 4, 8 + item.data.length);
    out.setRange(position + 8, position + 8 + item.data.length, item.data);
    position += 8 + item.data.length;
  }
  return out;
}

/// Builds a minimal record 0 with a 0x100-byte MOBI header and optional EXTH.
Uint8List _makeRecord0({
  required int compression,
  required int textLength,
  required int recordCount,
  int version = 6,
  int cryptoType = 0,
  int codepage = 65001,
  int minVersion = 6,
  List<_ExthItem> exthItems = const <_ExthItem>[],
  String fullName = '',
  int? firstResource,
  int? skelIdx,
  int? fragIdx,
  int extraDataFlags = 0,
}) {
  const mobiLength = 0x100;
  const base = 16 + mobiLength;
  final exth = exthItems.isEmpty ? Uint8List(0) : _exthBytes(exthItems);
  final name = _utf8(fullName);
  final out = Uint8List(base + exth.length + name.length);

  _u16(out, 0, compression);
  _u32(out, 4, textLength);
  _u16(out, 8, recordCount);
  _u16(out, 10, 4096);
  _u16(out, 12, cryptoType);
  out.setRange(16, 20, _ascii('MOBI'));
  _u32(out, 20, mobiLength);
  _u32(out, 0x1C, codepage);
  _u32(out, 0x24, version);
  _u32(out, 0x54, base + exth.length);
  _u32(out, 0x58, name.length);
  _u32(out, 0x68, minVersion);
  if (firstResource != null) _u32(out, 0x6C, firstResource);
  _u32(out, 0x80, exth.isEmpty ? 0 : 0x40);
  _u16(out, 0xF2, extraDataFlags);
  if (skelIdx != null) _u32(out, 0xF8, skelIdx);
  if (fragIdx != null) _u32(out, 0xFC, fragIdx);
  if (exth.isNotEmpty) out.setRange(base, base + exth.length, exth);
  out.setRange(base + exth.length, base + exth.length + name.length, name);
  return out;
}

Uint8List _palmDb(
  List<Uint8List> records, {
  String name = 'TestBook',
  String type = 'BOOK',
  String creator = 'MOBI',
}) {
  final tableEnd = 78 + records.length * 8;
  var total = tableEnd;
  for (final record in records) {
    total += record.length;
  }
  final out = Uint8List(total);
  for (var i = 0; i < name.length && i < 32; i++) {
    out[i] = name.codeUnitAt(i);
  }
  _putAscii(out, 60, type);
  _putAscii(out, 64, creator);
  _u16(out, 76, records.length);
  var position = tableEnd;
  for (var i = 0; i < records.length; i++) {
    _u32(out, 78 + i * 8, position);
    out.setRange(position, position + records[i].length, records[i]);
    position += records[i].length;
  }
  return out;
}

Uint8List _palmDocEncode(Uint8List input) {
  final out = <int>[];
  var i = 0;
  while (i < input.length) {
    var bestLen = 0;
    var bestDistance = 0;
    final minStart = i - 2047 < 0 ? 0 : i - 2047;
    for (var j = i - 1; j >= minStart; j--) {
      var len = 0;
      while (len < 10 &&
          i + len < input.length &&
          input[j + len] == input[i + len]) {
        len++;
      }
      if (len > bestLen) {
        bestLen = len;
        bestDistance = i - j;
      }
    }
    if (bestLen >= 3) {
      final pair = (bestDistance << 3) | (bestLen - 3);
      out.add(0x80 | ((pair >> 8) & 0x3F));
      out.add(pair & 0xFF);
      i += bestLen;
    } else {
      out.add(1);
      out.add(input[i]);
      i++;
    }
  }
  return Uint8List.fromList(out);
}

int _byteIndexOf(Uint8List haystack, Uint8List needle) {
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    var same = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        same = false;
        break;
      }
    }
    if (same) return i;
  }
  return -1;
}

ParsedBook _parse(Uint8List bytes, {String fileName = 'book.mobi'}) {
  return MobiParser.parse(bytes: bytes, fileName: fileName, fileHash: 'hash-1');
}

List<String> _chapterText(ParsedBook book) => book.chapters
    .expand((chapter) => chapter.blocks)
    .map((block) => block.text)
    .where((text) => text.isNotEmpty)
    .toList();

final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l9sAAAAASUVORK5CYII=',
);

/// Small unencrypted MOBI6 used by the ImportService integration regression.
Uint8List buildMobiSmokeForImport({
  String title = '导入测试之书',
  String author = '测试作者',
}) {
  const htmlText =
      '<html><body><h1>导入第一章</h1><p>MOBI 导入正文。</p>'
      '<h2>导入第二章</h2><p>第二章正文。</p></body></html>';
  final html = _utf8(htmlText);
  final record0 = _makeRecord0(
    compression: 1,
    textLength: html.length,
    recordCount: 1,
    exthItems: <_ExthItem>[
      (type: 503, data: utf8.encode(title)),
      (type: 100, data: utf8.encode(author)),
    ],
  );
  return _palmDb(<Uint8List>[record0, html]);
}

void main() {
  test('file name and BOOKMOBI sniff recognize supported extensions', () {
    expect(MobiParser.isMobiFileName('book.mobi'), isTrue);
    expect(MobiParser.isMobiFileName('Book.AZW3'), isTrue);
    expect(MobiParser.isMobiFileName('book.azw'), isTrue);
    expect(MobiParser.isMobiFileName('book.epub'), isFalse);
    expect(MobiParser.isMobiFileName('book.mobi.txt'), isFalse);

    final html = _utf8('<html><body><h1>第一章</h1><p>正文。</p></body></html>');
    final header = _makeRecord0(
      compression: 1,
      textLength: html.length,
      recordCount: 1,
    );
    final bytes = _palmDb([header, html]);
    expect(MobiParser.looksLikeMobi(bytes), isTrue);
    expect(MobiParser.looksLikeMobi(_utf8('not a book')), isFalse);
  });

  test('uncompressed multi-record MOBI6: EXTH, chapters, recindex image and cover', () {
    const htmlText =
        '<html><body><h1>第一章</h1><p>开始阅读。</p><img recindex="00001" alt="插图"><h2>第二章</h2><p>结束。</p></body></html>';
    final html = _utf8(htmlText);
    final cut = html.length ~/ 2;
    final record0 = _makeRecord0(
      compression: 1,
      textLength: html.length,
      recordCount: 2,
      exthItems: <_ExthItem>[
        (type: 503, data: utf8.encode('测试之书')),
        (type: 100, data: utf8.encode('作者甲')),
        (type: 201, data: <int>[0, 0, 0, 0]),
      ],
    );
    final bytes = _palmDb(<Uint8List>[
      record0,
      Uint8List.sublistView(html, 0, cut),
      Uint8List.sublistView(html, cut),
      _tinyPng,
    ]);
    expect(MobiParser.looksLikeMobi(bytes), isTrue);

    final book = _parse(bytes, fileName: '测试书.mobi');
    expect(book.id, 'hash-1');
    expect(book.format, 'mobi');
    expect(book.fileName, '测试书.mobi');
    expect(book.title, '测试之书');
    expect(book.author, '作者甲');
    expect(book.coverAssetIndex, 0);
    expect(book.assets, hasLength(1));
    expect(book.assets.single.mimeType, 'image/png');
    expect(book.assets.single.bytes, _tinyPng);

    expect(book.chapters, hasLength(2));
    expect(book.chapters[0].title, '第一章');
    expect(book.chapters[1].title, '第二章');
    final blocks = book.chapters.expand((chapter) => chapter.blocks).toList();
    expect(
      blocks.where((block) => block.type == BlockType.heading),
      isNotEmpty,
    );
    expect(
      blocks.where((block) => block.type == BlockType.heading).first.level,
      1,
    );
    final images = blocks
        .where((block) => block.type == BlockType.image)
        .toList();
    expect(images, hasLength(1));
    expect(images.first.assetId, 0);
    expect(images.first.imageMimeType, 'image/png');
    final text = _chapterText(book).join(' ');
    expect(text, contains('开始阅读。'));
    expect(text, contains('结束。'));
  });

  test('PalmDOC back-reference compressed text decodes', () {
    final repeated = List<String>.filled(16, 'alpha beta ').join();
    final htmlText = '<html><body><h1>压缩正文</h1><p>$repeated</p></body></html>';
    final html = _utf8(htmlText);
    final compressed = _palmDocEncode(html);
    expect(compressed.length, lessThan(html.length));
    final header = _makeRecord0(
      compression: 2,
      textLength: html.length,
      recordCount: 1,
      exthItems: <_ExthItem>[(type: 503, data: utf8.encode('压缩之书'))],
    );
    final book = _parse(_palmDb(<Uint8List>[header, compressed]));
    expect(book.title, '压缩之书');
    expect(book.chapters.single.title, '压缩正文');
    final text = _chapterText(book).join(' ');
    expect(text, contains('alpha beta alpha beta alpha beta alpha beta'));
    expect(text, contains(repeated.trim()));
  });

  test('full name is used when EXTH title is absent', () {
    final html = _utf8('<html><body><p>无章节正文。</p></body></html>');
    final header = _makeRecord0(
      compression: 1,
      textLength: html.length,
      recordCount: 1,
      fullName: 'Full Name Title',
    );
    final book = _parse(_palmDb(<Uint8List>[header, html]));
    expect(book.title, 'Full Name Title');
    expect(book.author, isEmpty);
    expect(book.chapters, hasLength(1));
    expect(book.chapters.single.title, 'Full Name Title');
    expect(_chapterText(book).join(' '), contains('无章节正文。'));
  });

  test('MOBI6 filepos targets become coarse h2 chapters', () {
    const template =
        '<html><body><p>目录：<a filepos="000000">第一章</a>、<a filepos="000000">第二章</a></p><p>第一章正文</p><p>第二章正文</p></body></html>';
    final placeholder = _utf8(template);
    final p1 = _byteIndexOf(placeholder, _utf8('<p>第一章正文</p>'));
    final p2 = _byteIndexOf(placeholder, _utf8('<p>第二章正文</p>'));
    expect(p1, greaterThan(0));
    expect(p2, greaterThan(p1));
    var filled = template.replaceFirst('000000', p1.toString().padLeft(6, '0'));
    filled = filled.replaceFirst('000000', p2.toString().padLeft(6, '0'));
    final html = _utf8(filled);
    expect(html.length, placeholder.length);

    final header = _makeRecord0(
      compression: 1,
      textLength: html.length,
      recordCount: 1,
      exthItems: <_ExthItem>[(type: 503, data: utf8.encode('链接目录书'))],
    );
    final book = _parse(_palmDb(<Uint8List>[header, html]));
    expect(book.chapters.any((chapter) => chapter.title == '第一章'), isTrue);
    expect(book.chapters.any((chapter) => chapter.title == '第二章'), isTrue);
    final headings = book.chapters
        .expand((chapter) => chapter.blocks)
        .where((block) => block.type == BlockType.heading)
        .toList();
    expect(
      headings.map((block) => block.text),
      containsAll(<String>['第一章', '第二章']),
    );
    expect(headings.every((block) => block.level == 2), isTrue);
    expect(_chapterText(book).join(' '), contains('第一章正文'));
    expect(_chapterText(book).join(' '), contains('第二章正文'));
  });

  test(
    'AZW3/KF8 reads its own header and text, never the MOBI6 placeholder',
    () {
      final oldHtml = _utf8(
        '<html><body><h1>旧格式占位</h1><p>不得读取</p></body></html>',
      );
      final newHtml = _utf8(
        '<html><body><h1>KF8 第一章</h1><p>来自 KF8 自己的正文。</p></body></html>',
      );
      final oldHeader = _makeRecord0(
        compression: 1,
        textLength: oldHtml.length,
        recordCount: 1,
        version: 6,
        exthItems: <_ExthItem>[(type: 503, data: utf8.encode('旧占位标题'))],
      );
      final kf8Header = _makeRecord0(
        compression: 1,
        textLength: newHtml.length,
        recordCount: 1,
        version: 8,
        exthItems: <_ExthItem>[
          (type: 503, data: utf8.encode('KF8 标题')),
          (type: 100, data: utf8.encode('KF8 作者')),
        ],
      );
      final bytes = _palmDb(<Uint8List>[
        oldHeader,
        oldHtml,
        kf8Header,
        newHtml,
      ]);
      final book = _parse(bytes, fileName: '重点.azw3');
      expect(book.title, 'KF8 标题');
      expect(book.author, 'KF8 作者');
      expect(book.chapters.first.title, 'KF8 第一章');
      final text = _chapterText(book).join(' ');
      expect(text, contains('来自 KF8 自己的正文。'));
      expect(text, isNot(contains('不得读取')));
      expect(text, isNot(contains('旧格式占位')));
    },
  );

  test('DRM/encrypted files are refused with a clear unsupported error', () {
    final html = _utf8('<html><body><p>加密正文</p></body></html>');
    final header = _makeRecord0(
      compression: 1,
      textLength: html.length,
      recordCount: 1,
      cryptoType: 1,
    );
    final bytes = _palmDb(<Uint8List>[header, html]);
    try {
      _parse(bytes);
      fail('encrypted MOBI should be rejected');
    } on BookImportException catch (error) {
      expect(error.kind, BookImportFailureKind.unsupported);
      expect(error.message, contains('DRM'));
    }
  });

  test('Huff/CDIC compression is refused rather than mis-parsed', () {
    final html = _utf8('<html><body><p>Huff 正文</p></body></html>');
    final header = _makeRecord0(
      compression: 0x4448,
      textLength: html.length,
      recordCount: 1,
    );
    final bytes = _palmDb(<Uint8List>[header, html]);
    try {
      _parse(bytes);
      fail('Huff/CDIC should be rejected');
    } on BookImportException catch (error) {
      expect(error.kind, BookImportFailureKind.unsupported);
      expect(error.message, contains('Huff/CDIC'));
    }
  });

  test('MOBI6 flags 0x3 strips trailing entries before multibyte overlap', () {
    // Real KindleGen/PalmDOC files put the byte-overlap indicator before a
    // backwards-length trailing entry. With flags 0x3 both must be removed:
    // first the 4-byte trailing entry (last byte 0x84 has the stop bit),
    // then the 3-byte overlap (indicator 0x86 low bits 2, plus itself).
    // Reading overlap first leaves 0x86 in the compressed stream and makes
    // the next 0x80..0xBF opcode appear truncated.
    final html = _utf8(
      '<html><body><h1>尾部记录</h1>'
      '<p>真正的 PalmDOC 正文不应被 trailing 数据破坏，'
      '这里故意重复几个字用于制造压缩回溯：回溯回溯回溯回溯。</p>'
      '</body></html>',
    );
    final compressed = _palmDocEncode(html);
    final withTrailers = <int>[
      ...compressed,
      0xAA,
      0xBB,
      0x86,
      0x00,
      0x00,
      0x00,
      0x84,
    ];
    final header = _makeRecord0(
      compression: 2,
      textLength: html.length,
      recordCount: 1,
      extraDataFlags: 0x3,
      exthItems: <_ExthItem>[(type: 503, data: utf8.encode('尾部数据回归'))],
    );
    final book = _parse(
      _palmDb(<Uint8List>[header, Uint8List.fromList(withTrailers)]),
    );
    expect(book.title, '尾部数据回归');
    expect(
      _chapterText(book).join(' '),
      contains('真正的 PalmDOC 正文不应被 trailing 数据破坏'),
    );
  });

  test('empty and malformed input fail with BookImportException', () {
    try {
      _parse(Uint8List(0));
      fail('empty MOBI should be rejected');
    } on BookImportException catch (error) {
      expect(error.kind, BookImportFailureKind.empty);
    }
    expect(
      () => _parse(_utf8('not a PalmDB file')),
      throwsA(isA<BookImportException>()),
    );
  });
}
