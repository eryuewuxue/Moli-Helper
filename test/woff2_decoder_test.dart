import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/import/woff2_decoder.dart';

const String _fixtureDir = 'test/fixtures';
const List<String> _expectedTags = [
  'GDEF',
  'GPOS',
  'GSUB',
  'OS/2',
  'STAT',
  'cmap',
  'gasp',
  'glyf',
  'head',
  'hhea',
  'hmtx',
  'loca',
  'maxp',
  'name',
  'post',
  'prep',
];

Uint8List _fixture(String name) => File('$_fixtureDir/$name').readAsBytesSync();

Uint8List _copy(Uint8List bytes) => Uint8List.fromList(bytes);

int _u16(Uint8List bytes, int offset) =>
    (bytes[offset] << 8) | bytes[offset + 1];

int _u32(Uint8List bytes, int offset) =>
    (bytes[offset] << 24) |
    (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) |
    bytes[offset + 3];

int _sfntChecksum(Uint8List data) {
  var sum = 0;
  for (var i = 0; i < data.length; i += 4) {
    var word = 0;
    for (var j = 0; j < 4; j++) {
      word = (word << 8) | (i + j < data.length ? data[i + j] : 0);
    }
    sum = (sum + word) & 0xFFFFFFFF;
  }
  return sum;
}

final class _SfntTable {
  _SfntTable({
    required this.tag,
    required this.checksum,
    required this.offset,
    required this.length,
  });

  final String tag;
  final int checksum;
  final int offset;
  final int length;
}

final class _SfntFont {
  _SfntFont._(this.bytes, this.data, this.tables);

  factory _SfntFont.parse(Uint8List bytes) {
    if (bytes.length < 12) {
      throw StateError('SFNT is shorter than its header');
    }
    final data = ByteData.sublistView(bytes);
    final count = data.getUint16(4);
    final tables = <_SfntTable>[];
    for (var i = 0; i < count; i++) {
      final record = 12 + i * 16;
      if (record + 16 > bytes.length) {
        throw StateError('SFNT table directory is truncated');
      }
      tables.add(
        _SfntTable(
          tag: String.fromCharCodes(bytes, record, record + 4),
          checksum: data.getUint32(record + 4),
          offset: data.getUint32(record + 8),
          length: data.getUint32(record + 12),
        ),
      );
    }
    return _SfntFont._(bytes, data, tables);
  }

  final Uint8List bytes;
  final ByteData data;
  final List<_SfntTable> tables;

  List<String> get tags => tables.map((table) => table.tag).toList();

  _SfntTable table(String tag) =>
      tables.singleWhere((table) => table.tag == tag);

  Uint8List tableBytes(String tag) {
    final table = this.table(tag);
    return Uint8List.sublistView(
      bytes,
      table.offset,
      table.offset + table.length,
    );
  }

  String digest() => sha256.convert(bytes).toString();
}

void _expectValidSfnt(String label, _SfntFont font) {
  final data = font.data;
  final count = font.tables.length;
  expect(data.getUint32(0), 0x00010000, reason: '$label: sfnt version');
  expect(data.getUint16(4), count, reason: '$label: numTables');

  var entrySelector = 0;
  while ((1 << (entrySelector + 1)) <= count) {
    entrySelector++;
  }
  final searchRange = (1 << entrySelector) * 16;
  expect(data.getUint16(6), searchRange, reason: '$label: searchRange');
  expect(data.getUint16(8), entrySelector, reason: '$label: entrySelector');
  expect(
    data.getUint16(10),
    count * 16 - searchRange,
    reason: '$label: rangeShift',
  );

  final sortedTags = List<String>.of(font.tags)..sort();
  expect(font.tags, sortedTags, reason: '$label: table directory order');
  expect(font.tables.map((table) => table.tag).toSet().length, count);

  final directoryEnd = 12 + count * 16;
  for (final table in font.tables) {
    final reason = '$label: table ${table.tag}';
    expect(table.offset % 4, 0, reason: '$reason is not 4-byte aligned');
    expect(table.offset, greaterThanOrEqualTo(directoryEnd), reason: reason);
    expect(
      table.offset + table.length,
      lessThanOrEqualTo(font.bytes.length),
      reason: '$reason extends past the file',
    );

    var bytes = font.tableBytes(table.tag);
    if (table.tag == 'head') {
      bytes = _copy(bytes);
      for (var i = 8; i < 12; i++) {
        bytes[i] = 0;
      }
    }
    expect(_sfntChecksum(bytes), table.checksum, reason: '$reason checksum');
  }

  expect(
    _sfntChecksum(font.bytes),
    0xB1B0AFBA,
    reason: '$label: adjusted whole-font checksum',
  );
}

List<int> _locaOffsets(_SfntFont font) {
  final glyphCount = font.data.getUint16(font.table('maxp').offset + 4);
  final indexFormat = font.data.getInt16(font.table('head').offset + 50);
  final loca = font.table('loca');
  final offsets = <int>[];
  if (indexFormat == 0) {
    expect(loca.length, (glyphCount + 1) * 2);
    for (var i = 0; i <= glyphCount; i++) {
      offsets.add(font.data.getUint16(loca.offset + i * 2) * 2);
    }
  } else {
    expect(indexFormat, 1);
    expect(loca.length, (glyphCount + 1) * 4);
    for (var i = 0; i <= glyphCount; i++) {
      offsets.add(font.data.getUint32(loca.offset + i * 4));
    }
  }
  return offsets;
}

({int empty, int simple, int composite}) _glyphClassCounts(_SfntFont font) {
  final offsets = _locaOffsets(font);
  final glyf = font.table('glyf');
  var empty = 0;
  var simple = 0;
  var composite = 0;
  for (var i = 0; i + 1 < offsets.length; i++) {
    final start = offsets[i];
    final end = offsets[i + 1];
    if (start == end) {
      empty++;
      continue;
    }
    final contours = font.data.getInt16(glyf.offset + start);
    if (contours > 0) {
      simple++;
    } else if (contours == -1) {
      composite++;
    } else {
      throw StateError('unexpected numberOfContours $contours at glyph $i');
    }
  }
  return (empty: empty, simple: simple, composite: composite);
}

void _expectFixtureGlyphShape(_SfntFont font) {
  expect(font.data.getUint16(font.table('maxp').offset + 4), 92);
  expect(font.data.getUint16(font.table('hhea').offset + 34), 89);
  expect(font.data.getInt16(font.table('head').offset + 50), 0);
  final offsets = _locaOffsets(font);
  expect(offsets, hasLength(93));
  expect(offsets.first, 0);
  expect(offsets.last, font.table('glyf').length);
  for (var i = 0; i < offsets.length; i++) {
    expect(offsets[i].isEven, isTrue, reason: 'loca[$i] is odd');
    expect(offsets[i], lessThanOrEqualTo(font.table('glyf').length));
    if (i > 0) {
      expect(offsets[i], greaterThanOrEqualTo(offsets[i - 1]));
    }
  }
  expect(_glyphClassCounts(font), (empty: 1, simple: 56, composite: 35));
}

final class _Woff2DirectoryEntry {
  _Woff2DirectoryEntry({
    required this.tagIndex,
    required this.version,
    required this.flagsOffset,
    required this.origLength,
    required this.storedLength,
  });

  final int tagIndex;
  final int version;
  final int flagsOffset;
  final int origLength;
  final int storedLength;
}

final class _Woff2Layout {
  _Woff2Layout(this.entries, this.compressedOffset, this.totalCompressedSize);

  final List<_Woff2DirectoryEntry> entries;
  final int compressedOffset;
  final int totalCompressedSize;

  _Woff2DirectoryEntry entry(int tagIndex) =>
      entries.singleWhere((entry) => entry.tagIndex == tagIndex);
}

bool _woff2IsTransformed(int tagIndex, int version) {
  if (tagIndex == 10 || tagIndex == 11) return version == 0; // glyf, loca
  if (tagIndex == 3) return version == 1; // hmtx
  return false;
}

_Woff2Layout _readWoff2Layout(Uint8List bytes) {
  var position = 48;
  final count = _u16(bytes, 12);
  final entries = <_Woff2DirectoryEntry>[];

  int readBase128() {
    var value = 0;
    for (var i = 0; i < 5; i++) {
      if (position >= bytes.length) throw StateError('truncated base128');
      final byte = bytes[position++];
      if (i == 0 && byte == 0x80) throw StateError('leading zero in base128');
      if ((value & 0xFE000000) != 0) throw StateError('base128 overflow');
      value = (value << 7) | (byte & 0x7F);
      if ((byte & 0x80) == 0) return value;
    }
    throw StateError('base128 value is too long');
  }

  for (var i = 0; i < count; i++) {
    final flagsOffset = position;
    final flags = bytes[position++];
    final index = flags & 0x3F;
    final version = flags >> 6;
    if (index == 63) position += 4;
    final origLength = readBase128();
    var storedLength = origLength;
    if (_woff2IsTransformed(index, version)) storedLength = readBase128();
    entries.add(
      _Woff2DirectoryEntry(
        tagIndex: index,
        version: version,
        flagsOffset: flagsOffset,
        origLength: origLength,
        storedLength: storedLength,
      ),
    );
  }
  return _Woff2Layout(entries, position, _u32(bytes, 20));
}

int _firstWoff1CompressedTable(Uint8List bytes) {
  final count = _u16(bytes, 12);
  for (var i = 0; i < count; i++) {
    final base = 44 + i * 20;
    final compLength = _u32(bytes, base + 8);
    final origLength = _u32(bytes, base + 12);
    if (compLength > 0 && compLength < origLength) {
      return _u32(bytes, base + 4);
    }
  }
  throw StateError('no compressed WOFF1 table found');
}

Matcher _woffError([String? messagePart]) {
  var matcher = isA<WoffDecodeException>();
  if (messagePart != null) {
    matcher = matcher.having(
      (error) => error.message,
      'message',
      contains(messagePart),
    );
  }
  return throwsA(matcher);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('real WOFF fixtures', () {
    test('decodes WOFF2 with transformed glyf and loca into usable SFNT', () {
      final woff2 = _fixture('woff2_fixture.woff2');
      expect(isWoffFont(woff2), isTrue);
      expect(isWoff2Font(woff2), isTrue);

      final sfnt = decodeWoffToSfnt(woff2);
      expect(sfnt.length, 10424);
      final font = _SfntFont.parse(sfnt);
      _expectValidSfnt('WOFF2', font);
      expect(font.tags, _expectedTags);
      _expectFixtureGlyphShape(font);
      expect(font.table('glyf').length, 6836);
      expect(font.table('loca').length, 186);
      expect(font.data.getUint32(font.table('head').offset + 8), isNot(0));
      expect(font.data.getUint16(font.table('head').offset + 18), 1000);
    });

    test('reconstructs transformed hmtx to the same bytes as raw hmtx', () {
      final plainBytes = _fixture('woff2_fixture.woff2');
      final transformedBytes = _fixture('woff2_hmtx_fixture.woff2');

      final plainLayout = _readWoff2Layout(plainBytes);
      final transformedLayout = _readWoff2Layout(transformedBytes);
      expect(plainLayout.entry(3).version, 0);
      expect(transformedLayout.entry(3).version, 1);
      expect(transformedLayout.entry(3).origLength, 362);
      expect(
        transformedLayout.entry(3).storedLength,
        lessThan(transformedLayout.entry(3).origLength),
      );
      expect(
        plainLayout.compressedOffset + plainLayout.totalCompressedSize,
        lessThanOrEqualTo(plainBytes.length),
      );
      expect(
        transformedLayout.compressedOffset,
        lessThan(transformedBytes.length),
      );

      final plain = _SfntFont.parse(decodeWoffToSfnt(plainBytes));
      final transformed = _SfntFont.parse(decodeWoffToSfnt(transformedBytes));
      _expectValidSfnt('WOFF2 hmtx', transformed);
      _expectFixtureGlyphShape(transformed);
      expect(
        transformed.tableBytes('hmtx'),
        orderedEquals(plain.tableBytes('hmtx')),
      );
      expect(
        sha256.convert(transformed.tableBytes('hmtx')).toString(),
        'a1094eda82496c1076710cbc39daf5cc86071f314977d373085943a6c36c07bb',
      );
      for (final tag in _expectedTags) {
        if (tag == 'head' || tag == 'hmtx' || tag == 'glyf' || tag == 'loca') {
          continue;
        }
        expect(
          transformed.tableBytes(tag),
          orderedEquals(plain.tableBytes(tag)),
          reason: '$tag changed across WOFF2 encodings',
        );
      }
    });

    test('decodes WOFF1 zlib container into usable SFNT', () {
      final woff = _fixture('woff1_fixture.woff');
      expect(isWoffFont(woff), isTrue);
      expect(isWoff2Font(woff), isFalse);

      final sfnt = decodeWoffToSfnt(woff);
      expect(sfnt.length, 10336);
      final font = _SfntFont.parse(sfnt);
      _expectValidSfnt('WOFF1', font);
      expect(font.tags, _expectedTags);
      _expectFixtureGlyphShape(font);
      expect(font.table('glyf').length, 6748);
      expect(font.table('loca').length, 186);

      final woff2Font = _SfntFont.parse(
        decodeWoffToSfnt(_fixture('woff2_fixture.woff2')),
      );
      for (final tag in _expectedTags) {
        if (tag == 'head' || tag == 'glyf' || tag == 'loca') continue;
        expect(
          font.tableBytes(tag),
          orderedEquals(woff2Font.tableBytes(tag)),
          reason: '$tag differs between the WOFF1 and WOFF2 encodings',
        );
      }
    });

    test('decodeWoff is strict and decodeWoffToSfnt passes SFNT through', () {
      final woff2 = _fixture('woff2_fixture.woff2');
      expect(decodeWoff(woff2), orderedEquals(decodeWoffToSfnt(woff2)));

      final sfnt = decodeWoffToSfnt(woff2);
      expect(identical(decodeWoffToSfnt(sfnt), sfnt), isTrue);
      expect(isWoffFont(sfnt), isFalse);
      expect(isWoff2Font(sfnt), isFalse);
      final tiny = Uint8List.fromList([1, 2, 3]);
      expect(identical(decodeWoffToSfnt(tiny), tiny), isTrue);
      expect(() => decodeWoff(sfnt), _woffError('signature'));
      expect(() => decodeWoff(Uint8List(0)), _woffError('signature'));
    });

    testWidgets('decoded WOFF1 and WOFF2 fonts load through FontLoader', (
      tester,
    ) async {
      final inputs = <(String, String)>[
        ('WoffDecoderFixtureW2', 'woff2_fixture.woff2'),
        ('WoffDecoderFixtureHmtx', 'woff2_hmtx_fixture.woff2'),
        ('WoffDecoderFixtureW1', 'woff1_fixture.woff'),
      ];
      for (final (family, file) in inputs) {
        final sfnt = decodeWoffToSfnt(_fixture(file));
        await tester.runAsync(() async {
          final loader = FontLoader(family)
            ..addFont(Future.value(ByteData.sublistView(sfnt)));
          await loader.load();
        });
        final painter = TextPainter(
          text: TextSpan(
            text: 'A',
            style: TextStyle(fontFamily: family, fontSize: 100),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        // ignore: avoid_print
        print('$family layout width=${painter.width} height=${painter.height}');
        expect(painter.width, closeTo(64.7, 0.2), reason: family);
        expect(painter.height, greaterThan(0), reason: family);
        painter.dispose();
      }
    });
  });

  group('malformed WOFF input', () {
    test('rejects truncated WOFF2 and mismatched header length', () {
      final woff2 = _fixture('woff2_fixture.woff2');
      expect(
        () => decodeWoffToSfnt(Uint8List.sublistView(woff2, 0, 47)),
        _woffError('truncated'),
      );
      expect(
        () =>
            decodeWoffToSfnt(Uint8List.sublistView(woff2, 0, woff2.length - 1)),
        _woffError('header length'),
      );
    });

    test('rejects WOFF2 collections and unknown transform versions', () {
      final woff2 = _fixture('woff2_fixture.woff2');
      final collection = _copy(woff2);
      ByteData.sublistView(collection).setUint32(4, 0x74746366); // ttcf
      expect(() => decodeWoffToSfnt(collection), _woffError('ttcf'));

      final layout = _readWoff2Layout(woff2);
      final cmap = layout.entry(0);
      expect(cmap.version, 0);
      final badVersion = _copy(woff2);
      badVersion[cmap.flagsOffset] =
          (badVersion[cmap.flagsOffset] & 0x3F) | 0xC0;
      expect(
        () => decodeWoffToSfnt(badVersion),
        _woffError('unknown transform version 3'),
      );
    });

    test('enforces the decoded output budget', () {
      final woff2 = _fixture('woff2_fixture.woff2');
      expect(
        () => decodeWoffToSfnt(woff2, maxOutputBytes: 1000),
        _woffError('1000-byte limit'),
      );
      expect(
        () => decodeWoffToSfnt(woff2, maxOutputBytes: -1),
        throwsArgumentError,
      );
    });

    test('reports corrupt Brotli in WOFF2 as WoffDecodeException', () {
      final woff2 = _fixture('woff2_fixture.woff2');
      final layout = _readWoff2Layout(woff2);
      expect(layout.totalCompressedSize, greaterThan(0));
      final corrupted = _copy(woff2);
      corrupted[layout.compressedOffset] ^= 0xFF;
      expect(() => decodeWoffToSfnt(corrupted), _woffError());
    });

    test('rejects bad WOFF1 header, zlib data and output budget', () {
      final woff = _fixture('woff1_fixture.woff');
      final badLength = _copy(woff);
      ByteData.sublistView(badLength).setUint32(8, woff.length - 1);
      expect(() => decodeWoffToSfnt(badLength), _woffError('header length'));
      expect(
        () => decodeWoffToSfnt(Uint8List.sublistView(woff, 0, 43)),
        _woffError('truncated'),
      );

      final corruptZlib = _copy(woff);
      corruptZlib[_firstWoff1CompressedTable(woff)] ^= 0xFF;
      expect(() => decodeWoffToSfnt(corruptZlib), _woffError('zlib'));
      expect(
        () => decodeWoffToSfnt(woff, maxOutputBytes: 1000),
        _woffError('1000-byte limit'),
      );
    });
  });
}
