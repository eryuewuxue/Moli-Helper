import 'dart:convert';
import 'dart:typed_data';

import '../core/content_block.dart';
import 'epub_parser.dart';
import 'parsed_book.dart';

/// Non-DRM MOBI / AZW3 importer (pure Dart, no native dependency).
///
/// Reads PalmDB sections, the PalmDOC/MOBI header, EXTH metadata, PalmDOC
/// (LZ77) or uncompressed text records, images referenced by recindex or
/// kindle:embed, and KF8 (AZW3) skeleton/fragment tables. HTML is converted to
/// ContentBlocks by the public HTML walker in epub_parser.dart; this file
/// owns only container parsing and coarse chapter splitting.
class MobiParser {
  MobiParser._();

  static bool isMobiFileName(String fileName) {
    final lower = fileName.toLowerCase();
    return lower.endsWith('.mobi') ||
        lower.endsWith('.azw3') ||
        lower.endsWith('.azw');
  }

  /// A cheap sniff used before committing to the parser. Checks the PalmDB
  /// BOOKMOBI creator/type and that record 0 starts with a MOBI header.
  static bool looksLikeMobi(Uint8List bytes) {
    if (bytes.length < 86) return false;
    if (String.fromCharCodes(bytes, 60, 68) != 'BOOKMOBI') return false;
    final count = (bytes[76] << 8) | bytes[77];
    if (count < 1) return false;
    final first =
        (bytes[78] << 24) | (bytes[79] << 16) | (bytes[80] << 8) | bytes[81];
    if (first < 86 || first + 20 > bytes.length) return false;
    return String.fromCharCodes(bytes, first + 16, first + 20) == 'MOBI';
  }

  /// Parses an unencrypted MOBI / AZW3 file.
  ///
  /// Throws [BookImportException] for encrypted files
  /// ([BookImportFailureKind.unsupported]) and malformed input
  /// ([BookImportFailureKind.parse]). Chapters use h1/h2 headings (or the
  /// MOBI6 filepos TOC when no h1/h2 exists); a book without a heading still
  /// yields one chapter.
  static ParsedBook parse({
    required Uint8List bytes,
    required String fileName,
    required String fileHash,
  }) {
    if (bytes.isEmpty) {
      throw BookImportException('MOBI 文件为空', kind: BookImportFailureKind.empty);
    }
    try {
      return _MobiBookReader(bytes, fileName, fileHash).read();
    } on BookImportException {
      rethrow;
    } on _MobiFormatException catch (error) {
      throw BookImportException('MOBI/AZW3 解析失败：${error.message}');
    } catch (_) {
      throw BookImportException('MOBI/AZW3 解析失败，文件可能已损坏');
    }
  }
}

class _MobiFormatException implements Exception {
  const _MobiFormatException(this.message);

  final String message;

  @override
  String toString() => message;
}

String _fourCc(Uint8List data, int offset) {
  if (offset < 0 || offset + 4 > data.length) return '';
  return String.fromCharCodes(data, offset, offset + 4);
}

int _u16(Uint8List data, int offset) {
  if (offset < 0 || offset + 2 > data.length) {
    throw const _MobiFormatException('文件结构不完整');
  }
  return (data[offset] << 8) | data[offset + 1];
}

int _u32(Uint8List data, int offset) {
  if (offset < 0 || offset + 4 > data.length) {
    throw const _MobiFormatException('文件结构不完整');
  }
  return (data[offset] << 24) |
      (data[offset + 1] << 16) |
      (data[offset + 2] << 8) |
      data[offset + 3];
}

// ---------------------------------------------------------------------------
// PalmDB container
// ---------------------------------------------------------------------------

class _PalmDatabase {
  _PalmDatabase(this.name, this.type, this.creator, this.records);

  final String name;
  final String type;
  final String creator;
  final List<Uint8List> records;

  static _PalmDatabase parse(Uint8List bytes) {
    if (bytes.length < 78) {
      throw const _MobiFormatException('文件太小，不是有效的 PalmDB');
    }
    final recordCount = _u16(bytes, 76);
    if (recordCount < 1) {
      throw const _MobiFormatException('PalmDB 没有记录');
    }
    final tableEnd = 78 + recordCount * 8;
    if (tableEnd > bytes.length) {
      throw const _MobiFormatException('PalmDB 记录表越界');
    }
    final offsets = <int>[];
    for (var i = 0; i < recordCount; i++) {
      final offset = _u32(bytes, 78 + i * 8);
      if (offset < tableEnd || offset > bytes.length) {
        throw const _MobiFormatException('PalmDB 记录偏移无效');
      }
      if (i > 0 && offset < offsets[i - 1]) {
        throw const _MobiFormatException('PalmDB 记录顺序无效');
      }
      offsets.add(offset);
    }
    final records = <Uint8List>[];
    for (var i = 0; i < recordCount; i++) {
      final end = i + 1 < recordCount ? offsets[i + 1] : bytes.length;
      records.add(Uint8List.sublistView(bytes, offsets[i], end));
    }
    var title = String.fromCharCodes(bytes, 0, 32);
    final nul = title.indexOf('\u0000');
    if (nul >= 0) title = title.substring(0, nul);
    return _PalmDatabase(
      title.trim(),
      _fourCc(bytes, 60),
      _fourCc(bytes, 64),
      records,
    );
  }
}

// ---------------------------------------------------------------------------
// MOBI header + EXTH
// ---------------------------------------------------------------------------

class _MobiHeader {
  _MobiHeader(this.record, this.start);

  final Uint8List record;
  final int start;

  late int compression;
  late int textLength;
  late int recordCount;
  late int recordSize;
  late int cryptoType;
  late int version;
  late int minVersion;
  late int codepage;
  late int mobiLength;
  late int firstResource;
  late bool hasTrailing;
  late int trailingFlags;
  late int? skelIdx;
  late int? fragIdx;
  late int? fdstIdx;
  late int fdstCount;
  late Map<int, List<Uint8List>> exth;
  late String fullName;

  bool get isKf8 => start != 0 || version == 8;

  bool _inHeader(int offset, int length) {
    return offset >= 0 &&
        offset + length <= 16 + mobiLength &&
        offset + length <= record.length;
  }

  static _MobiHeader parse(Uint8List record, int start) {
    if (record.length < 24) {
      throw const _MobiFormatException('MOBI 头不完整');
    }
    if (_fourCc(record, 16) != 'MOBI') {
      throw const _MobiFormatException('缺少 MOBI 文件头');
    }
    final h = _MobiHeader(record, start);
    h.compression = _u16(record, 0);
    h.textLength = _u32(record, 4);
    h.recordCount = _u16(record, 8);
    h.recordSize = _u16(record, 10);
    h.cryptoType = _u16(record, 12);
    h.mobiLength = _u32(record, 20);
    if (h.mobiLength < 24 || 16 + h.mobiLength > record.length) {
      throw const _MobiFormatException('MOBI 头长度无效');
    }
    h.version = _u32(record, 0x24);
    h.codepage = h._inHeader(0x1C, 4) ? _u32(record, 0x1C) : 65001;
    h.minVersion = h._inHeader(0x68, 4) ? _u32(record, 0x68) : h.version;

    h.firstResource = start + h.recordCount + 1;
    if (h._inHeader(0x6C, 4)) {
      final value = _u32(record, 0x6C);
      if (value != 0xFFFFFFFF) h.firstResource = value;
    }

    int? readIndexField(int offset) {
      if (!h._inHeader(offset, 4)) return null;
      final value = _u32(record, offset);
      if (value == 0xFFFFFFFF || value == 0) return null;
      return value;
    }

    h.skelIdx = null;
    h.fragIdx = null;
    h.fdstIdx = null;
    h.fdstCount = 0;
    if (h.isKf8) {
      // KF8 spec: 0xFC is the skeleton index and 0xF8 the fragment
      // index (the old code had these two fields swapped).  In a
      // MOBI6+KF8 joint file the KF8 header starts at record N and its
      // index fields are relative to N, just like the resource pointer.
      // Add that base or a "record 205" in a 194-based header would be
      // looked up at 205 instead of the real KF8 INDX at 194 + 205.
      int? absoluteIndex(int offset) {
        final relative = readIndexField(offset);
        return relative == null ? null : start + relative;
      }

      h.skelIdx = absoluteIndex(0xFC);
      h.fragIdx = absoluteIndex(0xF8);
      if (h._inHeader(0xC4, 4)) {
        h.fdstCount = _u32(record, 0xC4);
        if (h.fdstCount > 1) h.fdstIdx = absoluteIndex(0xC0);
      }
    }

    h.hasTrailing = h.mobiLength >= 0xE4 && h.minVersion >= 5;
    h.trailingFlags = h.hasTrailing ? _u16(record, 0xF2) : 0;

    final exthFlags = h._inHeader(0x80, 4) ? _u32(record, 0x80) : 0;
    h.exth = _parseExth(record, 16 + h.mobiLength, exthFlags);
    h.fullName = h._readFullName();
    return h;
  }

  String _readFullName() {
    if (!_inHeader(0x54, 4) || !_inHeader(0x58, 4)) return '';
    final offset = _u32(record, 0x54);
    final length = _u32(record, 0x58);
    if (length == 0 || offset < 0 || offset + length > record.length) {
      return '';
    }
    final raw = _trimNuls(
      Uint8List.sublistView(record, offset, offset + length),
    );
    if (raw.isEmpty) return '';
    return _decodeMetadataText(raw, codepage);
  }

  List<Uint8List> exthValues(int type) => exth[type] ?? const <Uint8List>[];

  int? exthUint32(int type) {
    final values = exth[type];
    if (values == null || values.isEmpty) return null;
    final data = values.first;
    if (data.isEmpty) return null;
    if (data.length >= 4) return _u32(data, 0);
    var value = 0;
    for (final b in data) {
      value = (value << 8) | b;
    }
    return value == 0xFFFFFFFF ? null : value;
  }
}

Map<int, List<Uint8List>> _parseExth(
  Uint8List record,
  int offset,
  int exthFlags,
) {
  final result = <int, List<Uint8List>>{};
  if ((exthFlags & 0x40) == 0) return result;
  if (offset + 12 > record.length || _fourCc(record, offset) != 'EXTH') {
    return result;
  }
  final totalLength = _u32(record, offset + 4);
  final itemCount = _u32(record, offset + 8);
  var end = offset + totalLength;
  if (end > record.length || end < offset + 12) end = record.length;
  var position = offset + 12;
  for (var i = 0; i < itemCount && position + 8 <= end; i++) {
    final type = _u32(record, position);
    final size = _u32(record, position + 4);
    if (size < 8 || position + size > end) break;
    final data = Uint8List.sublistView(record, position + 8, position + size);
    result.putIfAbsent(type, () => <Uint8List>[]).add(data);
    position += size;
  }
  return result;
}

Uint8List _trimNuls(Uint8List data) {
  var end = data.length;
  while (end > 0 && data[end - 1] == 0) {
    end--;
  }
  return end == data.length ? data : Uint8List.sublistView(data, 0, end);
}

String _decodeMetadataText(Uint8List data, int codepage) {
  if (data.isEmpty) return '';
  try {
    return utf8.decode(data);
  } on FormatException {
    try {
      return _decodeMobiText(data, codepage);
    } catch (_) {
      return latin1.decode(data, allowInvalid: true);
    }
  }
}

const _windows1252High = <int>[
  0x20AC,
  0x0081,
  0x201A,
  0x0192,
  0x201E,
  0x2026,
  0x2020,
  0x2021,
  0x02C6,
  0x2030,
  0x0160,
  0x2039,
  0x0152,
  0x008D,
  0x017D,
  0x008F,
  0x0090,
  0x2018,
  0x2019,
  0x201C,
  0x201D,
  0x2022,
  0x2013,
  0x2014,
  0x02DC,
  0x2122,
  0x0161,
  0x203A,
  0x0153,
  0x009D,
  0x017E,
  0x0178,
];

String _decodeWindows1252(Uint8List data) {
  final buffer = StringBuffer();
  for (final byte in data) {
    if (byte >= 0x80 && byte <= 0x9F) {
      buffer.writeCharCode(_windows1252High[byte - 0x80]);
    } else {
      buffer.writeCharCode(byte);
    }
  }
  return buffer.toString();
}

String _decodeMobiText(Uint8List data, int codepage) {
  if (data.isEmpty) return '';
  if (codepage == 1252) return _decodeWindows1252(data);
  if (codepage == 65001 || codepage == 0) {
    var offset = 0;
    if (data.length >= 3 &&
        data[0] == 0xEF &&
        data[1] == 0xBB &&
        data[2] == 0xBF) {
      offset = 3;
    }
    return utf8.decode(
      offset == 0 ? data : Uint8List.sublistView(data, offset),
      allowMalformed: true,
    );
  }
  if (codepage == 1250 || codepage == 1251) {
    final buffer = StringBuffer();
    for (final byte in data) {
      buffer.writeCharCode(byte);
    }
    return buffer.toString();
  }
  try {
    return utf8.decode(data, allowMalformed: false);
  } on FormatException {
    return _decodeWindows1252(data);
  }
}

/// Reads one backwards-encoded trailing-entry length from [record].
/// Bytes are consumed from the end; the byte with its high bit set is the
/// most-significant (terminating) byte. The value includes its own bytes.
int _backwardsTrailingLength(Uint8List record, int end) {
  var result = 0;
  var bitPosition = 0;
  var position = end;
  while (position > 0) {
    final value = record[position - 1];
    result |= (value & 0x7F) << bitPosition;
    bitPosition += 7;
    position--;
    if ((value & 0x80) != 0 || bitPosition >= 28) break;
  }
  return result;
}

/// Removes the per-record trailing entries / multibyte overlap announced by
/// the MOBI header at 0xF2.
///
/// The order matters: extra-data bits 1..15 are backwards-encoded lengths at
/// the record's tail and must be stripped first. Only then does bit 0 point
/// at the last remaining byte: its low two bits plus one give the multibyte
/// overlap byte count (including that indicator byte itself). Real KindleGen
/// MOBI6 files use flags 0x3; stripping in the opposite order leaves the
/// overlap byte at the end of the PalmDOC stream and makes the final 0x81
/// back-reference look truncated.
Uint8List _stripTrailingData(Uint8List record, int flags) {
  if (flags == 0) return record;
  var strip = 0;
  var remaining = flags >> 1;
  while (remaining != 0) {
    if ((remaining & 1) != 0) {
      final entryLength = _backwardsTrailingLength(
        record,
        record.length - strip,
      );
      if (entryLength <= 0 || strip + entryLength > record.length) {
        throw const _MobiFormatException('MOBI 尾部数据长度无效');
      }
      strip += entryLength;
    }
    remaining >>= 1;
  }
  if ((flags & 1) != 0) {
    final indicator = record.length - strip - 1;
    if (indicator < 0) {
      throw const _MobiFormatException('MOBI 多字节重叠标记越界');
    }
    strip += (record[indicator] & 0x03) + 1;
  }
  if (strip <= 0 || strip >= record.length) {
    throw const _MobiFormatException('MOBI 尾部数据长度无效');
  }
  return Uint8List.sublistView(record, 0, record.length - strip);
}

/// PalmDOC LZ77 decompression (compression tag 2). Compression 1 is plain
/// text and is handled by the caller; Huff/CDIC (0x4448) is not supported.
Uint8List _unpackPalmDoc(Uint8List input, {int? cap}) {
  final output = <int>[];
  var i = 0;
  while (i < input.length) {
    final byte = input[i++];
    if (byte == 0) {
      output.add(0);
    } else if (byte <= 8) {
      final count = byte;
      if (i + count > input.length) {
        throw const _MobiFormatException('PalmDOC 字面量越界');
      }
      for (var j = 0; j < count; j++) {
        output.add(input[i++]);
      }
    } else if (byte <= 0x7F) {
      output.add(byte);
    } else if (byte <= 0xBF) {
      if (i >= input.length) {
        throw const _MobiFormatException('PalmDOC 压缩对不完整');
      }
      final second = input[i++];
      final pair = (byte << 8) | second;
      final distance = (pair >> 3) & 0x07FF;
      final length = (pair & 0x07) + 3;
      if (distance == 0 || distance > output.length) {
        throw const _MobiFormatException('PalmDOC 回溯距离无效');
      }
      final start = output.length - distance;
      for (var j = 0; j < length; j++) {
        output.add(output[start + j]);
      }
    } else {
      output.add(0x20);
      output.add(byte ^ 0x80);
    }
    if (cap != null && output.length > cap) {
      throw const _MobiFormatException('PalmDOC 解压结果超出声明长度');
    }
  }
  return Uint8List.fromList(output);
}

int _fromBase32(String text) {
  var value = 0;
  for (final unit in text.codeUnits) {
    int digit;
    if (unit >= 48 && unit <= 57) {
      digit = unit - 48;
    } else if (unit >= 65 && unit <= 86) {
      digit = unit - 65 + 10;
    } else if (unit >= 97 && unit <= 118) {
      digit = unit - 97 + 10;
    } else {
      return -1;
    }
    if (digit >= 32) return -1;
    value = value * 32 + digit;
    if (value > 0x7FFFFFFF) return -1;
  }
  return value;
}

class _MobiResource {
  _MobiResource(this.number, this.bytes, this.mimeType, this.extension);

  /// One-based image/recindex number within this header's resource section.
  final int number;
  final Uint8List bytes;
  final String mimeType;
  final String extension;
}

String? _sniffImageMime(Uint8List data) {
  if (data.length >= 8 &&
      data[0] == 0x89 &&
      data[1] == 0x50 &&
      data[2] == 0x4E &&
      data[3] == 0x47) {
    return 'image/png';
  }
  if (data.length >= 3 && data[0] == 0xFF && data[1] == 0xD8) {
    return 'image/jpeg';
  }
  if (data.length >= 6 &&
      data[0] == 0x47 &&
      data[1] == 0x49 &&
      data[2] == 0x46) {
    return 'image/gif';
  }
  if (data.length >= 2 && data[0] == 0x42 && data[1] == 0x4D) {
    return 'image/bmp';
  }
  if (data.length >= 12 &&
      data[0] == 0x52 &&
      data[1] == 0x49 &&
      data[2] == 0x46 &&
      data[3] == 0x46 &&
      data[8] == 0x57 &&
      data[9] == 0x45 &&
      data[10] == 0x42 &&
      data[11] == 0x50) {
    return 'image/webp';
  }
  final head = data.length > 512 ? 512 : data.length;
  final prefix = String.fromCharCodes(data, 0, head).trimLeft().toLowerCase();
  if (prefix.startsWith('<svg') || prefix.startsWith('<?xml')) {
    final sample = String.fromCharCodes(
      data,
      0,
      data.length > 4096 ? 4096 : data.length,
    ).toLowerCase();
    if (sample.contains('<svg')) return 'image/svg+xml';
  }
  return null;
}

String _imageExtension(String mimeType) {
  switch (mimeType) {
    case 'image/png':
      return 'png';
    case 'image/jpeg':
      return 'jpg';
    case 'image/gif':
      return 'gif';
    case 'image/bmp':
      return 'bmp';
    case 'image/webp':
      return 'webp';
    case 'image/svg+xml':
      return 'svg';
  }
  return 'bin';
}

/// Owns the ParsedAsset list and stable synthetic relative names for images.
class _MobiAssets {
  final List<ParsedAsset> assets = <ParsedAsset>[];
  final Map<String, ({int id, String mimeType, double? aspectRatio})> _byName =
      <String, ({int id, String mimeType, double? aspectRatio})>{};
  final Map<int, int> _byResource = <int, int>{};
  final Map<int, String> _nameByResource = <int, String>{};

  int? addImage(_MobiResource resource) {
    final existing = _byResource[resource.number];
    if (existing != null) return existing;
    final id = assets.length;
    assets.add(ParsedAsset(bytes: resource.bytes, mimeType: resource.mimeType));
    _byResource[resource.number] = id;
    final name =
        'mobi-${resource.number.toString().padLeft(5, '0')}.${resource.extension}';
    _nameByResource[resource.number] = name;
    _byName[name] = (
      id: id,
      mimeType: resource.mimeType,
      aspectRatio: imageAspectRatioOf(resource.bytes),
    );
    return id;
  }

  int? assetForResource(int recIndex) => _byResource[recIndex];

  int? addBytes(Uint8List bytes, String mimeHint) {
    final mime = mimeHint.trim().toLowerCase();
    if (!mime.startsWith('image/')) return null;
    final extension = _imageExtension(mime);
    final name = 'mobi-inline-${assets.length}.$extension';
    final id = assets.length;
    assets.add(ParsedAsset(bytes: bytes, mimeType: mime));
    _byName[name] = (
      id: id,
      mimeType: mime,
      aspectRatio: imageAspectRatioOf(bytes),
    );
    return id;
  }

  ({int id, String mimeType, double? aspectRatio})? ensure(
    String url, {
    String? mimeHint,
  }) {
    if (url.contains(':')) return null;
    var key = url;
    final slash = key.lastIndexOf('/');
    if (slash >= 0) key = key.substring(slash + 1);
    final found = _byName[key];
    if (found != null) return found;
    return null;
  }
}

// ---------------------------------------------------------------------------
// KF8 INDX / TAGX / CNCX
// ---------------------------------------------------------------------------

class _IndxHeader {
  _IndxHeader({
    required this.idxtStart,
    required this.entryCount,
    required this.encoding,
    required this.totalEntries,
    required this.numCncx,
    required this.tagxOffset,
  });

  final int idxtStart;
  final int entryCount;
  final int encoding;
  final int totalEntries;
  final int numCncx;
  final int tagxOffset;

  static _IndxHeader parse(Uint8List data) {
    if (data.length < 192 || _fourCc(data, 0) != 'INDX') {
      throw const _MobiFormatException('INDX 头无效');
    }
    return _IndxHeader(
      idxtStart: _u32(data, 20),
      entryCount: _u32(data, 24),
      encoding: _u32(data, 28),
      totalEntries: _u32(data, 36),
      numCncx: _u32(data, 52),
      tagxOffset: _u32(data, 180),
    );
  }
}

class _TagxEntry {
  _TagxEntry(this.tag, this.numValues, this.bitmask, this.eof);

  final int tag;
  final int numValues;
  final int bitmask;
  final int eof;
}

class _IndxEntry {
  _IndxEntry(this.name, this.tags);

  final String name;
  final Map<int, List<int>> tags;

  int? first(int tag) {
    final values = tags[tag];
    if (values == null || values.isEmpty) return null;
    return values.first;
  }
}

class _IndxIndex {
  _IndxIndex(this.entries, this.cncx);

  final List<_IndxEntry> entries;
  final Map<int, String> cncx;

  String? cncxText(int? offset) => offset == null ? null : cncx[offset];
}

({int value, int consumed}) _decodeForwardVarint(Uint8List data, int start) {
  var value = 0;
  var position = start;
  var consumed = 0;
  while (position < data.length && consumed < 5) {
    final byte = data[position++];
    consumed++;
    value = (value << 7) | (byte & 0x7F);
    if ((byte & 0x80) != 0) break;
  }
  return (value: value, consumed: consumed);
}

List<_TagxEntry> _parseTagx(Uint8List data, int tagxStart) {
  if (tagxStart < 0 ||
      tagxStart + 12 > data.length ||
      _fourCc(data, tagxStart) != 'TAGX') {
    throw const _MobiFormatException('TAGX 表无效');
  }
  final end = _u32(data, tagxStart + 4);
  final list = <_TagxEntry>[];
  var position = tagxStart + 12;
  final limit = tagxStart + end;
  while (position + 4 <= limit && position + 4 <= data.length) {
    list.add(
      _TagxEntry(
        data[position],
        data[position + 1],
        data[position + 2],
        data[position + 3],
      ),
    );
    position += 4;
  }
  return list;
}

int _countBits(int value) {
  var count = 0;
  var v = value;
  while (v != 0) {
    count += v & 1;
    v >>= 1;
  }
  return count;
}

int _trailingZeroBits(int value) {
  var count = 0;
  while (count < 8 && (value & (1 << count)) == 0) {
    count++;
  }
  return count;
}

Map<int, List<int>> _readIndexTags(
  int controlCount,
  List<_TagxEntry> tagx,
  Uint8List data,
) {
  final result = <int, List<int>>{};
  if (data.length < controlCount) return result;
  var position = controlCount;
  var controlIndex = 0;
  final pending = <({int tag, int? count, int? bytes, int width})>[];
  for (final entry in tagx) {
    if (entry.eof == 1) {
      controlIndex++;
      continue;
    }
    if (controlIndex >= controlCount) break;
    final value = data[controlIndex] & entry.bitmask;
    if (value == 0) continue;
    int? count;
    int? bytes;
    if (value == entry.bitmask) {
      if (_countBits(entry.bitmask) > 1) {
        final decoded = _decodeForwardVarint(data, position);
        position += decoded.consumed;
        bytes = decoded.value;
      } else {
        count = 1;
      }
    } else {
      count = value >> _trailingZeroBits(entry.bitmask);
    }
    pending.add((
      tag: entry.tag,
      count: count,
      bytes: bytes,
      width: entry.numValues,
    ));
  }
  for (final item in pending) {
    final values = <int>[];
    if (item.count != null) {
      final wanted = item.count! * item.width;
      for (var i = 0; i < wanted && position < data.length; i++) {
        final decoded = _decodeForwardVarint(data, position);
        position += decoded.consumed;
        values.add(decoded.value);
      }
    } else if (item.bytes != null) {
      var consumed = 0;
      while (consumed < item.bytes! && position < data.length) {
        final decoded = _decodeForwardVarint(data, position);
        if (decoded.consumed == 0) break;
        position += decoded.consumed;
        consumed += decoded.consumed;
        values.add(decoded.value);
      }
    }
    result[item.tag] = values;
  }
  return result;
}

String _decodeUtf8Lenient(Uint8List bytes) =>
    utf8.decode(bytes, allowMalformed: true);

_IndxIndex _readIndxIndex(List<Uint8List> records, int index) {
  if (index < 0 || index >= records.length) {
    throw const _MobiFormatException('索引记录位置无效');
  }
  final headerRecord = records[index];
  final header = _IndxHeader.parse(headerRecord);
  var tagxStart = header.tagxOffset;
  if (tagxStart <= 0 ||
      tagxStart + 12 > headerRecord.length ||
      _fourCc(headerRecord, tagxStart) != 'TAGX') {
    tagxStart = -1;
    for (var i = 0; i + 4 <= headerRecord.length; i++) {
      if (_fourCc(headerRecord, i) == 'TAGX') {
        tagxStart = i;
        break;
      }
    }
  }
  if (tagxStart < 0) {
    throw const _MobiFormatException('找不到 TAGX 表');
  }
  final tagx = _parseTagx(headerRecord, tagxStart);
  final controlCount = _u32(headerRecord, tagxStart + 8);

  final cncx = <int, String>{};
  final cncxStart = index + 1 + header.entryCount;
  for (
    var i = 0;
    i < header.numCncx && cncxStart + i < records.length && i < 0x10000;
    i++
  ) {
    final raw = records[cncxStart + i];
    var position = 0;
    while (position < raw.length) {
      final length = _decodeForwardVarint(raw, position);
      if (length.consumed == 0 || length.value == 0) break;
      final start = position + length.consumed;
      final end = start + length.value;
      if (end > raw.length) break;
      cncx[position + i * 0x10000] = _decodeUtf8Lenient(
        Uint8List.sublistView(raw, start, end),
      );
      position = end;
    }
  }

  final entries = <_IndxEntry>[];
  for (var i = 0; i < header.entryCount; i++) {
    final recordIndex = index + 1 + i;
    if (recordIndex >= records.length) break;
    final data = records[recordIndex];
    final recHeader = _IndxHeader.parse(data);
    final idxt = recHeader.idxtStart;
    if (idxt < 0 || idxt + 4 > data.length || _fourCc(data, idxt) != 'IDXT') {
      continue;
    }
    final positions = <int>[];
    for (var j = 0; j < recHeader.entryCount; j++) {
      final offset = idxt + 4 + j * 2;
      if (offset + 2 > data.length) break;
      positions.add(_u16(data, offset));
    }
    positions.add(idxt);
    for (var j = 0; j + 1 < positions.length; j++) {
      final start = positions[j];
      final end = positions[j + 1];
      if (start < 0 || end > data.length || start >= end) continue;
      final nameLength = data[start];
      if (nameLength == 0 || start + 1 + nameLength > end) {
        entries.add(
          _IndxEntry(
            '',
            _readIndexTags(
              controlCount,
              tagx,
              Uint8List.sublistView(data, start + 1, end),
            ),
          ),
        );
        continue;
      }
      final name = _decodeUtf8Lenient(
        Uint8List.sublistView(data, start + 1, start + 1 + nameLength),
      );
      final tags = _readIndexTags(
        controlCount,
        tagx,
        Uint8List.sublistView(data, start + 1 + nameLength, end),
      );
      entries.add(_IndxEntry(name, tags));
    }
  }
  return _IndxIndex(entries, cncx);
}

class _SkeletonEntry {
  _SkeletonEntry({
    required this.startPos,
    required this.length,
    required this.chunkCount,
  });

  final int startPos;
  final int length;
  final int chunkCount;
}

class _FragmentEntry {
  _FragmentEntry({
    required this.insertPos,
    required this.fileNumber,
    required this.sequenceNumber,
    required this.startPos,
    required this.length,
  });

  final int insertPos;
  final int fileNumber;
  final int sequenceNumber;
  final int startPos;
  final int length;
}

List<_SkeletonEntry> _parseSkeletonIndex(_IndxIndex index) {
  final result = <_SkeletonEntry>[];
  for (final entry in index.entries) {
    final range = entry.tags[6];
    if (range == null || range.length < 2) continue;
    result.add(
      _SkeletonEntry(
        startPos: range[0],
        length: range[1],
        chunkCount: entry.first(1) ?? 0,
      ),
    );
  }
  return result;
}

List<_FragmentEntry> _parseFragmentIndex(_IndxIndex index) {
  final result = <_FragmentEntry>[];
  for (final entry in index.entries) {
    final insert = int.tryParse(entry.name);
    final range = entry.tags[6];
    if (insert == null || range == null || range.length < 2) continue;
    result.add(
      _FragmentEntry(
        insertPos: insert,
        fileNumber: entry.first(3) ?? 0,
        sequenceNumber: entry.first(4) ?? 0,
        startPos: range[0],
        length: range[1],
      ),
    );
  }
  return result;
}

extension _MobiAssetNames on _MobiAssets {
  String? resourceName(int recIndex) => _nameByResource[recIndex];
}

final RegExp _kindleEmbedPattern = RegExp(
  r'''kindle:embed:([0-9A-Va-v]+)(?:\?[^"'\s<>]*)?''',
);

/// Rewrites KF8 kindle:embed URLs (base-32, one-based image number)
/// to the synthetic relative file names registered by [_MobiAssets].
String _rewriteKindleEmbeds(String html, _MobiAssets assets) {
  return html.replaceAllMapped(_kindleEmbedPattern, (match) {
    final value = _fromBase32(match.group(1)!);
    if (value <= 0) return match.group(0)!;
    final name = assets.resourceName(value);
    if (name == null) return match.group(0)!;
    return name;
  });
}

final RegExp _imgTagPattern = RegExp(
  r'''<img\b[^>]*>''',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _recindexAttributePattern = RegExp(
  r'''\brecindex\s*=\s*(?:"([0-9]+)"|'([0-9]+)'|([0-9]+))''',
  caseSensitive: false,
);

/// Rewrites MOBI6 img recindex attributes. The attribute is replaced by a
/// normal src so the shared HTML walker resolves it through ensureAsset.
String _rewriteMobi6Images(String html, _MobiAssets assets) {
  return html.replaceAllMapped(_imgTagPattern, (tagMatch) {
    final tag = tagMatch.group(0)!;
    final attribute = _recindexAttributePattern.firstMatch(tag);
    if (attribute == null) return tag;
    final digits =
        attribute.group(1) ?? attribute.group(2) ?? attribute.group(3);
    final number = int.tryParse(digits ?? '');
    if (number == null || number <= 0) return tag;
    final name = assets.resourceName(number);
    if (name == null) return tag;
    return tag.replaceRange(attribute.start, attribute.end, 'src="$name"');
  });
}

String _escapeHtmlText(String text) => const HtmlEscape().convert(text);

String _plainTitleFromHtml(String html) {
  var text = html
      .replaceAll(
        RegExp(r'''<[^>]*>''', caseSensitive: false, dotAll: true),
        '',
      )
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&#160;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return text;
}

final RegExp _fileposLinkPattern = RegExp(
  r'''<a\b[^>]*\bfilepos\s*=\s*["']?(\d+)["']?[^>]*>(.*?)</a\s*>''',
  caseSensitive: false,
  dotAll: true,
);

/// Collects MOBI6 filepos anchors (link target byte offsets into the
/// decompressed text flow, not record-relative offsets).
List<({int position, String title})> _fileposTargets(String html) {
  final result = <({int position, String title})>[];
  for (final match in _fileposLinkPattern.allMatches(html)) {
    final position = int.tryParse(match.group(1)!);
    final title = _plainTitleFromHtml(match.group(2)!);
    if (position == null || position < 0 || title.isEmpty) continue;
    result.add((position: position, title: title));
  }
  result.sort((a, b) => a.position.compareTo(b.position));
  return result;
}

/// Inserts synthetic h2 anchors before parsing. Byte offsets address the
/// original decompressed flow, so decoded prefix lengths are used to find
/// the insertion point in the decoded string.
String _insertFileposHeadings(
  String decodedHtml,
  Uint8List flow,
  int codepage,
  List<({int position, String title})> targets,
) {
  var html = decodedHtml;
  var i = targets.length - 1;
  while (i >= 0) {
    final position = targets[i].position;
    if (position < 0 || position > flow.length) {
      i--;
      continue;
    }
    var j = i;
    final titles = <String>[];
    while (j >= 0 && targets[j].position == position) {
      if (!titles.contains(targets[j].title)) titles.add(targets[j].title);
      j--;
    }
    titles.sort();
    final prefixLength = _decodeMobiText(
      Uint8List.sublistView(flow, 0, position),
      codepage,
    ).length;
    if (prefixLength <= html.length) {
      final heading = titles
          .map((title) => '<h2>${_escapeHtmlText(title)}</h2>')
          .join();
      html =
          html.substring(0, prefixLength) +
          heading +
          html.substring(prefixLength);
    }
    i = j;
  }
  return html;
}

bool _hasTopHeading(List<ContentBlock> blocks) {
  for (final block in blocks) {
    if (block.type != BlockType.heading) continue;
    final level = block.level ?? 1;
    if (level <= 2) return true;
  }
  return false;
}

typedef _MobiChapter = ({String title, List<ContentBlock> blocks});

List<_MobiChapter> _splitByHeadings(
  List<ContentBlock> blocks,
  String fallbackTitle,
) {
  final chapters = <_MobiChapter>[];
  var title = fallbackTitle.trim().isEmpty ? '正文' : fallbackTitle.trim();
  var current = <ContentBlock>[];
  for (final block in blocks) {
    final heading = block.type == BlockType.heading && (block.level ?? 1) <= 2;
    if (heading) {
      if (current.isNotEmpty) {
        chapters.add((title: title, blocks: current));
      }
      current = <ContentBlock>[block];
      final headingTitle = block.text.trim();
      title = headingTitle.isEmpty
          ? '第 ${chapters.length + 1} 章'
          : headingTitle;
    } else {
      current.add(block);
    }
  }
  if (current.isNotEmpty || chapters.isEmpty) {
    chapters.add((title: title, blocks: current));
  }
  return chapters;
}

/// Reassembles the KF8 skeleton + fragment stream.
///
/// Skeleton entries give an absolute byte range in the decompressed text
/// flow. Fragment start_pos is relative to the end of their skeleton's
/// byte range, while the fragment entry's name is the absolute insert
/// position inside that skeleton. Fragments are sorted by insert position
/// and spliced back into the skeleton byte slices in one pass.
List<String> _rebuildKf8Documents({
  required List<Uint8List> records,
  required _MobiHeader header,
  required Uint8List flow,
}) {
  final skelIdx = header.skelIdx;
  final fragIdx = header.fragIdx;
  if (skelIdx == null || fragIdx == null) {
    final html = _decodeMobiText(flow, header.codepage);
    return html.trim().isEmpty ? <String>[] : <String>[html];
  }
  final skelIndex = _readIndxIndex(records, skelIdx);
  final fragIndex = _readIndxIndex(records, fragIdx);
  final skeletons = _parseSkeletonIndex(skelIndex);
  final fragments = _parseFragmentIndex(fragIndex);
  final documents = <String>[];

  for (var i = 0; i < skeletons.length; i++) {
    final skeleton = skeletons[i];
    final start = skeleton.startPos;
    final length = skeleton.length;
    if (start < 0 || length <= 0 || start + length > flow.length) continue;
    final skelBytes = Uint8List.sublistView(flow, start, start + length);
    final fragmentBase = start + length;
    final mine = <({int relativeInsert, _FragmentEntry entry})>[];
    for (final fragment in fragments) {
      if (fragment.fileNumber != i) continue;
      if (fragment.length < 0) continue;
      final fragmentStart = fragmentBase + fragment.startPos;
      if (fragmentStart < 0 || fragmentStart + fragment.length > flow.length) {
        continue;
      }
      var relative = fragment.insertPos - start;
      if (relative < 0 || relative > length) {
        if (fragment.insertPos >= 0 && fragment.insertPos <= length) {
          relative = fragment.insertPos;
        } else {
          continue;
        }
      }
      mine.add((relativeInsert: relative, entry: fragment));
    }
    mine.sort((a, b) {
      final byPosition = a.relativeInsert.compareTo(b.relativeInsert);
      if (byPosition != 0) return byPosition;
      return a.entry.sequenceNumber.compareTo(b.entry.sequenceNumber);
    });

    final output = <int>[];
    var cursor = 0;
    for (final item in mine) {
      final relative = item.relativeInsert;
      if (relative < cursor || relative > length) continue;
      if (relative > cursor) {
        output.addAll(Uint8List.sublistView(skelBytes, cursor, relative));
      }
      final fragmentStart = fragmentBase + item.entry.startPos;
      output.addAll(
        Uint8List.sublistView(
          flow,
          fragmentStart,
          fragmentStart + item.entry.length,
        ),
      );
      cursor = relative;
    }
    if (cursor < length) {
      output.addAll(Uint8List.sublistView(skelBytes, cursor, length));
    }
    final html = _decodeMobiText(Uint8List.fromList(output), header.codepage);
    if (html.trim().isNotEmpty) documents.add(html);
  }
  if (documents.isEmpty) {
    final html = _decodeMobiText(flow, header.codepage);
    if (html.trim().isNotEmpty) documents.add(html);
  }
  return documents;
}

class _MobiBookReader {
  _MobiBookReader(this.bytes, this.fileName, this.fileHash);

  final Uint8List bytes;
  final String fileName;
  final String fileHash;

  ParsedBook read() {
    final palm = _PalmDatabase.parse(bytes);
    if (palm.records.isEmpty) {
      throw const _MobiFormatException('没有 PalmDB 记录');
    }
    final primary = _MobiHeader.parse(palm.records[0], 0);

    var active = primary;
    var activeStart = 0;
    if (primary.version != 8) {
      for (var i = 1; i < palm.records.length; i++) {
        final record = palm.records[i];
        if (record.length < 0x28) continue;
        if (_fourCc(record, 16) != 'MOBI') continue;
        if (_u32(record, 0x24) != 8) continue;
        try {
          final candidate = _MobiHeader.parse(record, i);
          active = candidate;
          activeStart = i;
          break;
        } on _MobiFormatException {
          continue;
        }
      }
    }

    _validate(active);
    final assets = _MobiAssets();
    final firstResource = _firstResource(palm, active, activeStart);
    final recordToResource = _loadResources(palm, assets, firstResource);
    final flow = _readTextFlow(palm, active, activeStart);

    final title = _selectTitle(primary, active, palm.name);
    final author = _selectAuthor(primary, active);
    final cover = _selectCover(
      primary,
      active,
      assets,
      recordToResource,
      firstResource,
    );

    final documents = <String>[];
    if (active.isKf8) {
      documents.addAll(
        _rebuildKf8Documents(records: palm.records, header: active, flow: flow),
      );
      if (documents.isEmpty) {
        throw const _MobiFormatException('未找到可显示的正文');
      }
    } else {
      documents.add(_decodeMobiText(flow, active.codepage));
    }

    final blocks = <ContentBlock>[];
    for (final document in documents) {
      var parsed = _parseDocument(document, assets);
      if (!active.isKf8 && !_hasTopHeading(parsed)) {
        final targets = _fileposTargets(document);
        if (targets.isNotEmpty) {
          final withHeadings = _insertFileposHeadings(
            document,
            flow,
            active.codepage,
            targets,
          );
          parsed = _parseDocument(withHeadings, assets);
        }
      }
      blocks.addAll(parsed);
    }
    if (blocks.isEmpty) {
      throw const _MobiFormatException('未找到可显示的正文');
    }

    final split = _splitByHeadings(blocks, title);
    final chapters = <ParsedChapter>[];
    for (var i = 0; i < split.length; i++) {
      chapters.add(
        ParsedChapter(
          title: split[i].title,
          blocks: split[i].blocks,
          locator: 'mobi:chapter:$i',
        ),
      );
    }

    return ParsedBook(
      id: fileHash,
      title: title,
      author: author,
      format: 'mobi',
      fileName: fileName,
      chapters: chapters,
      assets: assets.assets,
      coverAssetIndex: cover,
    );
  }

  void _validate(_MobiHeader header) {
    if (header.cryptoType != 0) {
      throw BookImportException(
        '该电子书受 DRM 保护或已加密，暂不支持导入',
        kind: BookImportFailureKind.unsupported,
      );
    }
    if (header.compression == 0x4448) {
      throw BookImportException(
        'MOBI/AZW3 使用了暂不支持的 Huff/CDIC 压缩',
        kind: BookImportFailureKind.unsupported,
      );
    }
    if (header.compression != 1 && header.compression != 2) {
      throw BookImportException(
        'MOBI/AZW3 使用了暂不支持的压缩方式（${header.compression}）',
        kind: BookImportFailureKind.unsupported,
      );
    }
    if (header.recordCount <= 0) {
      throw const _MobiFormatException('正文记录数量无效');
    }
  }

  int _firstResource(_PalmDatabase palm, _MobiHeader header, int start) {
    final fallback = start + header.recordCount + 1;
    final value = header.firstResource;
    if (value >= fallback && value <= palm.records.length) return value;
    return fallback;
  }

  Uint8List _readTextFlow(_PalmDatabase palm, _MobiHeader header, int start) {
    final end = start + header.recordCount;
    if (end >= palm.records.length) {
      throw const _MobiFormatException('正文记录超出文件范围');
    }
    final builder = BytesBuilder(copy: false);
    final cap = header.textLength > 0 ? header.textLength : null;
    for (var i = 0; i < header.recordCount; i++) {
      var record = palm.records[start + 1 + i];
      if (header.hasTrailing) {
        record = _stripTrailingData(record, header.trailingFlags);
      }
      if (header.compression == 2) {
        builder.add(_unpackPalmDoc(record, cap: cap));
      } else {
        builder.add(record);
      }
    }
    var flow = builder.takeBytes();
    if (header.textLength > 0 && flow.length > header.textLength) {
      flow = Uint8List.sublistView(flow, 0, header.textLength);
    }
    if (flow.isEmpty) throw const _MobiFormatException('MOBI 正文为空');
    return flow;
  }

  Map<int, int> _loadResources(
    _PalmDatabase palm,
    _MobiAssets assets,
    int firstResource,
  ) {
    final byRecord = <int, int>{};
    var number = 0;
    for (var i = firstResource; i < palm.records.length; i++) {
      final record = palm.records[i];
      if (record.isEmpty) continue;
      final mime = _sniffImageMime(record);
      if (mime == null) continue;
      number++;
      assets.addImage(
        _MobiResource(number, record, mime, _imageExtension(mime)),
      );
      byRecord[i] = number;
    }
    return byRecord;
  }

  String _metadataText(_MobiHeader header, int type) {
    for (final value in header.exthValues(type)) {
      final text = _decodeMetadataText(
        _trimNuls(value),
        header.codepage,
      ).trim();
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  String _selectTitle(
    _MobiHeader primary,
    _MobiHeader active,
    String palmName,
  ) {
    for (final header in <_MobiHeader>[active, primary]) {
      final exth = _metadataText(header, 503);
      if (exth.isNotEmpty) return exth;
      final full = header.fullName.trim();
      if (full.isNotEmpty) return full;
    }
    if (palmName.trim().isNotEmpty) return palmName.trim();
    var name = fileName.replaceAll('\\', '/');
    final slash = name.lastIndexOf('/');
    if (slash >= 0) name = name.substring(slash + 1);
    final dot = name.lastIndexOf('.');
    if (dot > 0) name = name.substring(0, dot);
    name = name.trim();
    return name.isEmpty ? 'MOBI 电子书' : name;
  }

  String _selectAuthor(_MobiHeader primary, _MobiHeader active) {
    for (final header in <_MobiHeader>[active, primary]) {
      final authors = <String>[];
      for (final value in header.exthValues(100)) {
        final text = _decodeMetadataText(
          _trimNuls(value),
          header.codepage,
        ).trim();
        if (text.isNotEmpty && !authors.contains(text)) authors.add(text);
      }
      if (authors.isNotEmpty) return authors.join('、');
    }
    return '';
  }

  int? _selectCover(
    _MobiHeader primary,
    _MobiHeader active,
    _MobiAssets assets,
    Map<int, int> recordToResource,
    int firstResource,
  ) {
    var offset = active.exthUint32(201);
    offset ??= primary.exthUint32(201);
    if (offset == null || offset < 0) return null;
    final resourceNumber = recordToResource[firstResource + offset];
    if (resourceNumber == null) return null;
    return assets.assetForResource(resourceNumber);
  }

  List<ContentBlock> _parseDocument(String html, _MobiAssets assets) {
    final rewritten = _rewriteKindleEmbeds(
      _rewriteMobi6Images(html, assets),
      assets,
    );
    return htmlToContentBlocks(
      rewritten,
      ensureAsset: (String url, {String? mimeHint}) =>
          assets.ensure(url, mimeHint: mimeHint),
      ensureBytesAsset: (Uint8List data, String mimeHint) {
        final id = assets.addBytes(data, mimeHint);
        if (id == null) return null;
        return (
          id: id,
          mimeType: mimeHint.trim().toLowerCase(),
          aspectRatio: imageAspectRatioOf(data),
        );
      },
    );
  }
}
