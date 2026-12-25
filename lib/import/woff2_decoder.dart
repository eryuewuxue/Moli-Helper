/// Pure-Dart WOFF 1.0 and WOFF 2.0 to SFNT (TTF/OTF) decoder.
///
/// [decodeWoffToSfnt] is the convenience entry point: it decodes WOFF
/// containers and returns every other input untouched, so existing TTF/OTF/TTC
/// handling can call it unconditionally. WOFF failures throw
/// [WoffDecodeException] - no partially decoded font is ever returned.
///
/// WOFF2's glyf, loca and hmtx transformations are implemented. CFF outlines
/// and all other WOFF2 tables are copied unchanged after Brotli inflation.
/// OpenType collections (ttcf) are not supported and are rejected.
library;

import 'dart:typed_data';

import 'package:archive/archive.dart' show ZLibDecoder;
import 'package:brotli/brotli.dart';

/// Default upper bound for the decoded WOFF table data (64 MiB).
const int kMaxWoffDecodedBytes = 64 * 1024 * 1024;

const int _woff1Signature = 0x774F4646; // 'wOFF'
const int _woff2Signature = 0x774F4632; // 'wOF2'
const int _ttcfTag = 0x74746366; // 'ttcf'

const int _glyfTag = 0x676C7966;
const int _locaTag = 0x6C6F6361;
const int _hmtxTag = 0x686D7478;
const int _headTag = 0x68656164;
const int _maxpTag = 0x6D617870;
const int _hheaTag = 0x68686561;

/// Thrown when WOFF input is structurally invalid or uses an unsupported
/// feature. The decoder never returns a partially reconstructed font.
class WoffDecodeException implements Exception {
  WoffDecodeException(this.message);

  final String message;

  @override
  String toString() => 'WoffDecodeException: $message';
}

/// Whether [bytes] begins with the WOFF 1.0 or WOFF 2.0 signature.
bool isWoffFont(Uint8List bytes) {
  if (bytes.length < 4) return false;
  final signature = _u32(bytes, 0);
  return signature == _woff1Signature || signature == _woff2Signature;
}

/// Whether [bytes] begins with the WOFF 2.0 signature.
bool isWoff2Font(Uint8List bytes) =>
    bytes.length >= 4 && _u32(bytes, 0) == _woff2Signature;

/// Converts WOFF 1.0 or WOFF 2.0 [bytes] to standalone SFNT font bytes.
///
/// Inputs with any other signature (for example plain TTF/OTF/TTC) are
/// returned unchanged. Malformed WOFF input throws [WoffDecodeException].
///
/// [maxOutputBytes] limits the total decoded table size (and resulting SFNT
/// size) to guard against decompression bombs. The default is 64 MiB.
Uint8List decodeWoffToSfnt(
  Uint8List bytes, {
  int maxOutputBytes = kMaxWoffDecodedBytes,
}) {
  if (maxOutputBytes < 0) {
    throw ArgumentError.value(
      maxOutputBytes,
      'maxOutputBytes',
      'must not be negative',
    );
  }
  if (bytes.length < 4) return bytes;
  final signature = _u32(bytes, 0);
  if (signature == _woff2Signature) return _decodeWoff2(bytes, maxOutputBytes);
  if (signature == _woff1Signature) return _decodeWoff1(bytes, maxOutputBytes);
  return bytes;
}

/// Strictly decodes WOFF 1.0 or WOFF 2.0 [bytes]. Throws for non-WOFF input.
Uint8List decodeWoff(
  Uint8List bytes, {
  int maxOutputBytes = kMaxWoffDecodedBytes,
}) {
  if (maxOutputBytes < 0) {
    throw ArgumentError.value(
      maxOutputBytes,
      'maxOutputBytes',
      'must not be negative',
    );
  }
  if (bytes.length >= 4) {
    final signature = _u32(bytes, 0);
    if (signature == _woff2Signature) {
      return _decodeWoff2(bytes, maxOutputBytes);
    }
    if (signature == _woff1Signature) {
      return _decodeWoff1(bytes, maxOutputBytes);
    }
  }
  throw WoffDecodeException(
    'Not a WOFF 1.0 or WOFF 2.0 font (bad or missing signature).',
  );
}

// ---------------------------------------------------------------------------
// WOFF 2.0
// ---------------------------------------------------------------------------

/// WOFF2 known table tags, indexed by the 6-bit tag index in the table
/// directory flags byte. Index 63 means an explicit 4-byte tag follows.
const List<int> _woff2KnownTags = [
  0x636D6170,
  0x68656164,
  0x68686561,
  0x686D7478,
  0x6D617870,
  0x6E616D65,
  0x4F532F32,
  0x706F7374,
  0x63767420,
  0x6670676D,
  0x676C7966,
  0x6C6F6361,
  0x70726570,
  0x43464620,
  0x564F5247,
  0x45424454,
  0x45424C43,
  0x67617370,
  0x68646D78,
  0x6B65726E,
  0x4C545348,
  0x50434C54,
  0x56444D58,
  0x76686561,
  0x766D7478,
  0x42415345,
  0x47444546,
  0x47504F53,
  0x47535542,
  0x45425343,
  0x4A535446,
  0x4D415448,
  0x43424454,
  0x43424C43,
  0x434F4C52,
  0x4350414C,
  0x53564720,
  0x73626978,
  0x61636E74,
  0x61766172,
  0x62646174,
  0x626C6F63,
  0x62736C6E,
  0x63766172,
  0x66647363,
  0x66656174,
  0x666D7478,
  0x66766172,
  0x67766172,
  0x68737479,
  0x6A757374,
  0x6C636172,
  0x6D6F7274,
  0x6D6F7278,
  0x6F706264,
  0x70726F70,
  0x7472616B,
  0x5A617066,
  0x53696C66,
  0x476C6174,
  0x476C6F63,
  0x46656174,
  0x53696C6C,
];

class _Woff2Table {
  _Woff2Table({
    required this.tag,
    required this.origLength,
    required this.transformLength,
    required this.version,
  });

  final int tag;
  final int origLength;
  final int? transformLength;
  final int version;
  late Uint8List data;

  bool get transformed => transformLength != null;
  int get storedLength => transformLength ?? origLength;
}

Uint8List _decodeWoff2(Uint8List data, int maxOutputBytes) {
  if (data.length < 48) {
    throw WoffDecodeException(
      'WOFF2: file is truncated (${data.length} bytes for a 48-byte header).',
    );
  }
  final bd = ByteData.sublistView(data);
  final flavor = bd.getUint32(4);
  final length = bd.getUint32(8);
  final numTables = bd.getUint16(12);
  final totalCompressedSize = bd.getUint32(20);

  if (length != data.length) {
    throw WoffDecodeException(
      'WOFF2: header length $length does not match actual size ${data.length}.',
    );
  }
  if (flavor == _ttcfTag) {
    throw WoffDecodeException(
      'WOFF2: OpenType font collections (ttcf) are not supported.',
    );
  }
  if (numTables == 0) throw WoffDecodeException('WOFF2: table count is zero.');
  if (numTables > 4095) {
    throw WoffDecodeException(
      'WOFF2: table count $numTables is not valid for an sfnt font.',
    );
  }

  final directory = _Cursor(data, 48, data.length, 'WOFF2 table directory');
  final entries = <_Woff2Table>[];
  final seenTags = <int>{};

  for (var i = 0; i < numTables; i++) {
    final flags = directory.u8();
    final tagIndex = flags & 0x3F;
    final tag = tagIndex == 63 ? directory.u32() : _woff2KnownTags[tagIndex];
    final version = flags >> 6;
    final origLength = directory.readUIntBase128();

    final bool transformed;
    if (tag == _glyfTag || tag == _locaTag) {
      if (version == 0) {
        transformed = true;
      } else if (version == 3) {
        transformed = false;
      } else {
        throw WoffDecodeException(
          'WOFF2: table ${_tagText(tag)} uses invalid transform version $version.',
        );
      }
    } else if (tag == _hmtxTag) {
      if (version == 1) {
        transformed = true;
      } else if (version == 0) {
        transformed = false;
      } else {
        throw WoffDecodeException(
          'WOFF2: hmtx table uses invalid transform version $version.',
        );
      }
    } else {
      if (version != 0) {
        throw WoffDecodeException(
          'WOFF2: table ${_tagText(tag)} uses unknown transform version $version.',
        );
      }
      transformed = false;
    }

    final int? transformLength = transformed
        ? directory.readUIntBase128()
        : null;
    if (!seenTags.add(tag)) {
      throw WoffDecodeException('WOFF2: duplicate table ${_tagText(tag)}.');
    }
    entries.add(
      _Woff2Table(
        tag: tag,
        origLength: origLength,
        transformLength: transformLength,
        version: version,
      ),
    );
  }

  final compressedStart = directory.pos;
  if (totalCompressedSize > data.length - compressedStart) {
    throw WoffDecodeException(
      'WOFF2: compressed data ($totalCompressedSize bytes) runs past end of file.',
    );
  }
  final compressed = Uint8List.sublistView(
    data,
    compressedStart,
    compressedStart + totalCompressedSize,
  );

  var expectedUncompressed = 0;
  for (final entry in entries) {
    final stored = entry.storedLength;
    if (stored > maxOutputBytes - expectedUncompressed) {
      throw WoffDecodeException(
        'WOFF2: decoded table data exceeds the $maxOutputBytes-byte limit.',
      );
    }
    expectedUncompressed += stored;
  }

  final Uint8List inflated;
  try {
    inflated = BrotliCodec(maxDecodedLength: expectedUncompressed)
        .decode(compressed);
  } catch (error) {
    throw WoffDecodeException('WOFF2: Brotli decompression failed: $error');
  }
  if (inflated.length != expectedUncompressed) {
    throw WoffDecodeException(
      'WOFF2: Brotli data expands to ${inflated.length} bytes, expected $expectedUncompressed.',
    );
  }

  var cursor = 0;
  for (final entry in entries) {
    final stored = entry.storedLength;
    entry.data = Uint8List.sublistView(inflated, cursor, cursor + stored);
    cursor += stored;
  }

  final byTag = <int, _Woff2Table>{
    for (final entry in entries) entry.tag: entry,
  };
  final tables = <int, Uint8List>{
    for (final entry in entries) entry.tag: entry.data,
  };

  final glyf = byTag[_glyfTag];
  final loca = byTag[_locaTag];
  final hmtx = byTag[_hmtxTag];
  final glyfTransformed = glyf?.transformed ?? false;
  final locaTransformed = loca?.transformed ?? false;
  if (glyfTransformed != locaTransformed) {
    throw WoffDecodeException(
      'WOFF2: glyf and loca must be transformed together or both untransformed.',
    );
  }
  if (locaTransformed) {
    final glyfIndex = entries.indexWhere((e) => e.tag == _glyfTag);
    final locaIndex = entries.indexWhere((e) => e.tag == _locaTag);
    if (locaIndex < glyfIndex) {
      throw WoffDecodeException(
        'WOFF2: loca must follow glyf in the table directory.',
      );
    }
    if (loca!.transformLength != 0) {
      throw WoffDecodeException(
        'WOFF2: transformed loca must have a zero transformLength.',
      );
    }
  }

  List<int>? xMins;
  if (glyfTransformed) {
    final maxpData = tables[_maxpTag];
    if (maxpData == null) {
      throw WoffDecodeException(
        'WOFF2: transformed glyf requires a maxp table.',
      );
    }
    if (maxpData.length < 6) {
      throw WoffDecodeException('WOFF2: maxp table is too short.');
    }
    final numGlyphs = _u16(maxpData, 4);
    final reconstruction = _reconstructGlyf(glyf!.data, loca!.origLength);

    if (reconstruction.numGlyphs != numGlyphs) {
      throw WoffDecodeException(
        'WOFF2: transformed glyf has ${reconstruction.numGlyphs} glyphs but maxp says $numGlyphs.',
      );
    }
    final headData = tables[_headTag];
    if (headData == null) {
      throw WoffDecodeException(
        'WOFF2: transformed glyf requires a head table.',
      );
    }
    if (headData.length < 54) {
      throw WoffDecodeException('WOFF2: head table is too short.');
    }
    final newHead = Uint8List.fromList(headData);
    ByteData.sublistView(newHead).setInt16(50, reconstruction.indexFormat);

    tables[_glyfTag] = reconstruction.glyf;
    tables[_locaTag] = reconstruction.loca;
    tables[_headTag] = newHead;
    xMins = reconstruction.xMins;
  }

  if (hmtx != null && hmtx.transformed) {
    final maxpData = tables[_maxpTag];
    final hheaData = tables[_hheaTag];
    if (maxpData == null || hheaData == null) {
      throw WoffDecodeException(
        'WOFF2: transformed hmtx requires maxp and hhea tables.',
      );
    }
    if (maxpData.length < 6) {
      throw WoffDecodeException('WOFF2: maxp table is too short.');
    }
    if (hheaData.length < 36) {
      throw WoffDecodeException('WOFF2: hhea table is too short.');
    }
    final numGlyphs = _u16(maxpData, 4);
    final numHMetrics = _u16(hheaData, 34);
    if (numGlyphs == 0) {
      throw WoffDecodeException('WOFF2: maxp.numGlyphs is zero.');
    }
    if (numHMetrics == 0 || numHMetrics > numGlyphs) {
      throw WoffDecodeException(
        'WOFF2: hhea.numberOfHMetrics is out of range.',
      );
    }
    final resolvedXMins = xMins ?? _xMinsFromRawGlyf(tables, numGlyphs);
    tables[_hmtxTag] = _reconstructHmtx(
      hmtx.data,
      hmtx.origLength,
      numGlyphs,
      numHMetrics,
      resolvedXMins,
    );
  }

  if (!tables.containsKey(_headTag)) {
    throw WoffDecodeException('WOFF2: required head table is missing.');
  }
  final sfnt = _assembleSfnt(flavor, tables);
  if (sfnt.length > maxOutputBytes) {
    throw WoffDecodeException(
      'WOFF2: decoded SFNT (${sfnt.length} bytes) exceeds the $maxOutputBytes-byte limit.',
    );
  }
  return sfnt;
}

// ---------------------------------------------------------------------------
// WOFF 1.0
// ---------------------------------------------------------------------------

Uint8List _decodeWoff1(Uint8List data, int maxOutputBytes) {
  if (data.length < 44) {
    throw WoffDecodeException(
      'WOFF: file is truncated (${data.length} bytes for a 44-byte header).',
    );
  }
  final bd = ByteData.sublistView(data);
  final flavor = bd.getUint32(4);
  final length = bd.getUint32(8);
  final numTables = bd.getUint16(12);
  final totalCompressed = data;

  if (length != totalCompressed.length) {
    throw WoffDecodeException(
      'WOFF: header length $length does not match actual size ${totalCompressed.length}.',
    );
  }
  if (flavor == _ttcfTag) {
    throw WoffDecodeException(
      'WOFF: OpenType font collections (ttcf) are not supported.',
    );
  }
  if (numTables == 0) throw WoffDecodeException('WOFF: table count is zero.');
  if (numTables > 4095) {
    throw WoffDecodeException(
      'WOFF: table count $numTables is not valid for an sfnt font.',
    );
  }
  final directoryEnd = 44 + numTables * 20;
  if (directoryEnd > data.length) {
    throw WoffDecodeException('WOFF: table directory is truncated.');
  }

  final tables = <int, Uint8List>{};
  var totalDecoded = 0;

  for (var i = 0; i < numTables; i++) {
    final base = 44 + i * 20;
    final tag = bd.getUint32(base);
    final offset = bd.getUint32(base + 4);
    final compLength = bd.getUint32(base + 8);
    final origLength = bd.getUint32(base + 12);

    if (tables.containsKey(tag)) {
      throw WoffDecodeException('WOFF: duplicate table ${_tagText(tag)}.');
    }
    if (offset > data.length || compLength > data.length - offset) {
      throw WoffDecodeException(
        'WOFF: table ${_tagText(tag)} data runs past end of file.',
      );
    }
    if (compLength > origLength) {
      throw WoffDecodeException(
        'WOFF: table ${_tagText(tag)} has compLength greater than origLength.',
      );
    }
    if (origLength > maxOutputBytes - totalDecoded) {
      throw WoffDecodeException(
        'WOFF: decoded table data exceeds the $maxOutputBytes-byte limit.',
      );
    }
    totalDecoded += origLength;

    final Uint8List tableBytes;
    if (compLength < origLength) {
      try {
        tableBytes = ZLibDecoder().decodeBytes(
          Uint8List.sublistView(data, offset, offset + compLength),
          verify: true,
          throwOnError: true,
          maxOutputSize: origLength,
        );
      } catch (error) {
        throw WoffDecodeException(
          'WOFF: zlib decompression failed for table ${_tagText(tag)}: $error',
        );
      }
      if (tableBytes.length != origLength) {
        throw WoffDecodeException(
          'WOFF: table ${_tagText(tag)} inflates to ${tableBytes.length} bytes, expected $origLength.',
        );
      }
    } else {
      tableBytes = Uint8List.fromList(
        Uint8List.sublistView(data, offset, offset + compLength),
      );
    }
    tables[tag] = tableBytes;
  }

  if (!tables.containsKey(_headTag)) {
    throw WoffDecodeException('WOFF: required head table is missing.');
  }
  final sfnt = _assembleSfnt(flavor, tables);
  if (sfnt.length > maxOutputBytes) {
    throw WoffDecodeException(
      'WOFF: decoded SFNT (${sfnt.length} bytes) exceeds the $maxOutputBytes-byte limit.',
    );
  }
  return sfnt;
}

// ---------------------------------------------------------------------------
// WOFF2 glyf/loca transform reconstruction
// ---------------------------------------------------------------------------

class _GlyfReconstruction {
  _GlyfReconstruction(
    this.glyf,
    this.loca,
    this.xMins,
    this.indexFormat,
    this.numGlyphs,
  );

  final Uint8List glyf;
  final Uint8List loca;
  final List<int> xMins;
  final int indexFormat;
  final int numGlyphs;
}

_GlyfReconstruction _reconstructGlyf(
  Uint8List transformed,
  int locaOrigLength,
) {
  if (transformed.length < 36) {
    throw WoffDecodeException('WOFF2 glyf: transformed table has no header.');
  }
  final header = ByteData.sublistView(transformed);
  final reserved = header.getUint16(0);
  final optionFlags = header.getUint16(2);
  final numGlyphs = header.getUint16(4);
  final indexFormat = header.getUint16(6);

  if (reserved != 0) {
    throw WoffDecodeException('WOFF2 glyf: reserved header field is not zero.');
  }
  if (numGlyphs == 0) {
    throw WoffDecodeException('WOFF2 glyf: numGlyphs is zero.');
  }
  if (indexFormat > 1) {
    throw WoffDecodeException(
      'WOFF2 glyf: indexFormat $indexFormat is invalid.',
    );
  }
  final expectedLocaLength = (numGlyphs + 1) * (indexFormat == 0 ? 2 : 4);
  if (locaOrigLength != expectedLocaLength) {
    throw WoffDecodeException(
      'WOFF2 glyf: loca origLength $locaOrigLength does not match $expectedLocaLength for $numGlyphs glyphs.',
    );
  }

  final sizes = [for (var i = 0; i < 7; i++) header.getUint32(8 + i * 4)];
  final offsets = <int>[];
  var pos = 36;
  for (final size in sizes) {
    if (size > transformed.length - pos) {
      throw WoffDecodeException(
        'WOFF2 glyf: one of the seven streams is truncated.',
      );
    }
    offsets.add(pos);
    pos += size;
  }

  final hasOverlapBitmap = (optionFlags & 0x1) != 0;
  final overlapLength = hasOverlapBitmap ? (numGlyphs + 7) >> 3 : 0;
  if (pos + overlapLength != transformed.length) {
    throw WoffDecodeException(
      'WOFF2 glyf: stream sizes do not account for the transformed table length.',
    );
  }
  final overlapBitmap = hasOverlapBitmap
      ? Uint8List.sublistView(transformed, pos, pos + overlapLength)
      : null;

  _Cursor stream(int i, String label) =>
      _Cursor(transformed, offsets[i], offsets[i] + sizes[i], label);

  final nContourStream = stream(0, 'WOFF2 nContour stream');
  final nPointsStream = stream(1, 'WOFF2 nPoints stream');
  final flagStream = stream(2, 'WOFF2 flag stream');
  final glyphStream = stream(3, 'WOFF2 glyph stream');
  final compositeStream = stream(4, 'WOFF2 composite stream');
  final bboxStream = stream(5, 'WOFF2 bbox stream');
  final instructionStream = stream(6, 'WOFF2 instruction stream');

  if (sizes[0] != numGlyphs * 2) {
    throw WoffDecodeException(
      'WOFF2 glyf: nContour stream size does not match numGlyphs.',
    );
  }
  final bboxBitmapLength = ((numGlyphs + 31) >> 5) << 2;
  if (sizes[5] < bboxBitmapLength) {
    throw WoffDecodeException(
      'WOFF2 glyf: bbox stream is shorter than its bitmap.',
    );
  }
  final bboxBitmap = bboxStream.readBytes(bboxBitmapLength);

  final glyfOut = BytesBuilder(copy: false);
  final locaOffsets = <int>[];
  final xMins = List<int>.filled(numGlyphs, 0);

  for (var glyphIndex = 0; glyphIndex < numGlyphs; glyphIndex++) {
    locaOffsets.add(glyfOut.length);
    final nContours = nContourStream.i16();
    final hasBBox =
        (bboxBitmap[glyphIndex >> 3] & (0x80 >> (glyphIndex & 7))) != 0;

    if (nContours == 0) {
      if (hasBBox) {
        throw WoffDecodeException(
          'WOFF2 glyf: empty glyph $glyphIndex has a bounding box.',
        );
      }
    } else if (nContours == -1) {
      if (!hasBBox) {
        throw WoffDecodeException(
          'WOFF2 glyf: composite glyph $glyphIndex has no explicit bounding box.',
        );
      }
      final xMin = bboxStream.i16();
      final yMin = bboxStream.i16();
      final xMax = bboxStream.i16();
      final yMax = bboxStream.i16();
      xMins[glyphIndex] = xMin;
      glyfOut.add(
        _readCompositeGlyph(
          compositeStream,
          glyphStream,
          instructionStream,
          xMin,
          yMin,
          xMax,
          yMax,
        ),
      );
    } else if (nContours > 0) {
      final endPts = <int>[];
      var totalPoints = 0;
      for (var contour = 0; contour < nContours; contour++) {
        final pointCount = nPointsStream.read255UShort();
        if (pointCount == 0) {
          throw WoffDecodeException(
            'WOFF2 glyf: glyph $glyphIndex contour $contour has zero points.',
          );
        }
        totalPoints += pointCount;
        if (totalPoints > 0xFFFF) {
          throw WoffDecodeException(
            'WOFF2 glyf: glyph $glyphIndex has too many points.',
          );
        }
        endPts.add(totalPoints - 1);
      }

      final pointFlags = List<int>.filled(totalPoints, 0);
      for (var p = 0; p < totalPoints; p++) {
        pointFlags[p] = flagStream.u8();
      }

      final xs = List<int>.filled(totalPoints, 0);
      final ys = List<int>.filled(totalPoints, 0);
      var cx = 0;
      var cy = 0;
      for (var p = 0; p < totalPoints; p++) {
        final delta = _decodeTriplet(pointFlags[p] & 0x7F, glyphStream);
        cx += delta.dx;
        cy += delta.dy;
        if (cx < -32768 || cx > 32767 || cy < -32768 || cy > 32767) {
          throw WoffDecodeException(
            'WOFF2 glyf: coordinate outside the signed 16-bit range in glyph $glyphIndex.',
          );
        }
        xs[p] = cx;
        ys[p] = cy;
      }

      final instructionLength = glyphStream.read255UShort();
      final instructionBytes = instructionStream.readBytes(instructionLength);

      final int xMin;
      final int yMin;
      final int xMax;
      final int yMax;
      if (hasBBox) {
        xMin = bboxStream.i16();
        yMin = bboxStream.i16();
        xMax = bboxStream.i16();
        yMax = bboxStream.i16();
      } else {
        var minX = xs[0];
        var maxX = xs[0];
        var minY = ys[0];
        var maxY = ys[0];
        for (var p = 1; p < totalPoints; p++) {
          if (xs[p] < minX) minX = xs[p];
          if (xs[p] > maxX) maxX = xs[p];
          if (ys[p] < minY) minY = ys[p];
          if (ys[p] > maxY) maxY = ys[p];
        }
        xMin = minX;
        yMin = minY;
        xMax = maxX;
        yMax = maxY;
      }
      xMins[glyphIndex] = xMin;

      final overlapForGlyph =
          overlapBitmap != null &&
          ((overlapBitmap[glyphIndex >> 3] & (0x80 >> (glyphIndex & 7))) != 0);

      final outFlags = <int>[];
      final xDeltas = BytesBuilder(copy: false);
      final yDeltas = BytesBuilder(copy: false);
      var lastFlag = -1;
      var repeatCount = 0;
      var prevX = 0;
      var prevY = 0;

      for (var p = 0; p < totalPoints; p++) {
        int outFlag = (pointFlags[p] & 0x80) == 0 ? 0x01 : 0x00;
        if (p == 0 && overlapForGlyph) outFlag |= 0x40;

        final dx = xs[p] - prevX;
        final dy = ys[p] - prevY;

        if (dx == 0) {
          outFlag |= 0x10;
        } else if (dx > -256 && dx < 256) {
          outFlag |= 0x02;
          if (dx > 0) outFlag |= 0x10;
          xDeltas.addByte(dx < 0 ? -dx : dx);
        } else {
          if (dx < -32768 || dx > 32767) {
            throw WoffDecodeException(
              'WOFF2 glyf: x delta does not fit the signed 16-bit range in glyph $glyphIndex.',
            );
          }
          final v = dx & 0xFFFF;
          xDeltas.addByte(v >> 8);
          xDeltas.addByte(v & 0xFF);
        }

        if (dy == 0) {
          outFlag |= 0x20;
        } else if (dy > -256 && dy < 256) {
          outFlag |= 0x04;
          if (dy > 0) outFlag |= 0x20;
          yDeltas.addByte(dy < 0 ? -dy : dy);
        } else {
          if (dy < -32768 || dy > 32767) {
            throw WoffDecodeException(
              'WOFF2 glyf: y delta does not fit the signed 16-bit range in glyph $glyphIndex.',
            );
          }
          final v = dy & 0xFFFF;
          yDeltas.addByte(v >> 8);
          yDeltas.addByte(v & 0xFF);
        }

        if (outFlag == lastFlag && repeatCount < 255) {
          repeatCount++;
          if (repeatCount == 1) {
            outFlags[outFlags.length - 1] |= 0x08;
            outFlags.add(1);
          } else {
            outFlags[outFlags.length - 1] = repeatCount;
          }
        } else {
          repeatCount = 0;
          outFlags.add(outFlag);
          lastFlag = outFlag;
        }
        prevX = xs[p];
        prevY = ys[p];
      }

      final glyphHeader = ByteData(10);
      glyphHeader.setInt16(0, nContours);
      glyphHeader.setInt16(2, xMin);
      glyphHeader.setInt16(4, yMin);
      glyphHeader.setInt16(6, xMax);
      glyphHeader.setInt16(8, yMax);

      final endPtsBytes = ByteData(endPts.length * 2);
      for (var j = 0; j < endPts.length; j++) {
        endPtsBytes.setUint16(j * 2, endPts[j]);
      }
      final instructionLengthBytes = ByteData(2)
        ..setUint16(0, instructionLength);

      glyfOut.add(glyphHeader.buffer.asUint8List());
      glyfOut.add(endPtsBytes.buffer.asUint8List());
      glyfOut.add(instructionLengthBytes.buffer.asUint8List());
      glyfOut.add(instructionBytes);
      glyfOut.add(outFlags);
      glyfOut.add(xDeltas.takeBytes());
      glyfOut.add(yDeltas.takeBytes());
    } else {
      throw WoffDecodeException(
        'WOFF2 glyf: glyph $glyphIndex has unsupported numberOfContours $nContours.',
      );
    }

    final padding = (4 - (glyfOut.length & 3)) & 3;
    if (padding != 0) glyfOut.add(Uint8List(padding));
  }

  if (nContourStream.pos != nContourStream.end) {
    throw WoffDecodeException(
      'WOFF2 glyf: nContour stream is not fully consumed.',
    );
  }
  final streams = <_Cursor>[
    nPointsStream,
    flagStream,
    glyphStream,
    compositeStream,
    bboxStream,
    instructionStream,
  ];
  for (final s in streams) {
    if (s.pos != s.end) {
      throw WoffDecodeException(
        '${s.label}: ${s.end - s.pos} unexpected trailing byte(s).',
      );
    }
  }

  locaOffsets.add(glyfOut.length);
  final locaOut = Uint8List(locaOffsets.length * (indexFormat == 0 ? 2 : 4));
  final locaBytes = ByteData.sublistView(locaOut);
  if (indexFormat == 0) {
    for (var i = 0; i < locaOffsets.length; i++) {
      final off = locaOffsets[i];
      if (off > 0x1FFFE) {
        throw WoffDecodeException(
          'WOFF2 glyf: short loca offset overflow (glyf table too large).',
        );
      }
      locaBytes.setUint16(i * 2, off >> 1);
    }
  } else {
    for (var i = 0; i < locaOffsets.length; i++) {
      locaBytes.setUint32(i * 4, locaOffsets[i]);
    }
  }

  return _GlyfReconstruction(
    glyfOut.takeBytes(),
    locaOut,
    xMins,
    indexFormat,
    numGlyphs,
  );
}

Uint8List _readCompositeGlyph(
  _Cursor compositeStream,
  _Cursor glyphStream,
  _Cursor instructionStream,
  int xMin,
  int yMin,
  int xMax,
  int yMax,
) {
  final componentStart = compositeStream.pos;
  var haveInstructions = false;
  var moreComponents = true;
  while (moreComponents) {
    final flags = compositeStream.u16();
    if ((flags & 0x0100) != 0) haveInstructions = true;
    compositeStream.skip(2); // component glyph index
    compositeStream.skip(
      (flags & 0x0001) != 0 ? 4 : 2,
    ); // ARG_1_AND_2_ARE_WORDS
    if ((flags & 0x0008) != 0) {
      compositeStream.skip(2); // WE_HAVE_A_SCALE
    } else if ((flags & 0x0040) != 0) {
      compositeStream.skip(4); // WE_HAVE_AN_X_AND_Y_SCALE
    } else if ((flags & 0x0080) != 0) {
      compositeStream.skip(8); // WE_HAVE_A_TWO_BY_TWO
    }
    moreComponents = (flags & 0x0020) != 0;
  }

  final componentBytes = Uint8List.sublistView(
    compositeStream.data,
    componentStart,
    compositeStream.pos,
  );
  final out = BytesBuilder(copy: false);
  final header = ByteData(10);
  header.setInt16(0, -1);
  header.setInt16(2, xMin);
  header.setInt16(4, yMin);
  header.setInt16(6, xMax);
  header.setInt16(8, yMax);
  out.add(header.buffer.asUint8List());
  out.add(componentBytes);

  if (haveInstructions) {
    final instructionLength = glyphStream.read255UShort();
    final instr = instructionStream.readBytes(instructionLength);
    final lengthBytes = ByteData(2)..setUint16(0, instructionLength);
    out.add(lengthBytes.buffer.asUint8List());
    out.add(instr);
  }
  return out.takeBytes();
}

({int dx, int dy}) _decodeTriplet(int flag, _Cursor glyphStream) {
  final n = flag < 84
      ? 1
      : flag < 120
      ? 2
      : flag < 124
      ? 3
      : 4;
  final b0 = glyphStream.u8();
  if (n == 1) {
    if (flag < 10) {
      return (dx: 0, dy: _withSign(flag, ((flag & 14) << 7) + b0));
    }
    if (flag < 20) {
      return (dx: _withSign(flag, (((flag - 10) & 14) << 7) + b0), dy: 0);
    }
    final f0 = flag - 20;
    return (
      dx: _withSign(flag, 1 + (f0 & 0x30) + (b0 >> 4)),
      dy: _withSign(flag >> 1, 1 + ((f0 & 0x0C) << 2) + (b0 & 0x0F)),
    );
  }
  final b1 = glyphStream.u8();
  if (n == 2) {
    final f0 = flag - 84;
    return (
      dx: _withSign(flag, 1 + ((f0 ~/ 12) << 8) + b0),
      dy: _withSign(flag >> 1, 1 + (((f0 % 12) >> 2) << 8) + b1),
    );
  }
  final b2 = glyphStream.u8();
  if (n == 3) {
    return (
      dx: _withSign(flag, (b0 << 4) + (b1 >> 4)),
      dy: _withSign(flag >> 1, ((b1 & 0x0F) << 8) + b2),
    );
  }
  final b3 = glyphStream.u8();
  return (
    dx: _withSign(flag, (b0 << 8) + b1),
    dy: _withSign(flag >> 1, (b2 << 8) + b3),
  );
}

int _withSign(int flag, int value) => (flag & 1) != 0 ? value : -value;

// ---------------------------------------------------------------------------
// WOFF2 hmtx transform reconstruction
// ---------------------------------------------------------------------------

Uint8List _reconstructHmtx(
  Uint8List transformed,
  int origLength,
  int numGlyphs,
  int numHMetrics,
  List<int> xMins,
) {
  final expectedLength = numGlyphs * 2 + numHMetrics * 2;
  if (origLength != expectedLength) {
    throw WoffDecodeException(
      'WOFF2 hmtx: origLength $origLength does not match $expectedLength.',
    );
  }
  if (transformed.isEmpty) {
    throw WoffDecodeException('WOFF2 hmtx: transformed table is empty.');
  }
  final flags = transformed[0];
  if (flags == 0 || (flags & 0xFC) != 0) {
    throw WoffDecodeException('WOFF2 hmtx: invalid transform flags $flags.');
  }
  final cursor = _Cursor(
    transformed,
    1,
    transformed.length,
    'WOFF2 hmtx transform',
  );

  final advances = List<int>.filled(numHMetrics, 0);
  for (var i = 0; i < numHMetrics; i++) {
    advances[i] = cursor.u16();
  }
  final lsbs = List<int>.filled(numGlyphs, 0);
  if ((flags & 0x1) == 0) {
    for (var i = 0; i < numHMetrics; i++) {
      lsbs[i] = cursor.i16();
    }
  } else {
    for (var i = 0; i < numHMetrics; i++) {
      lsbs[i] = xMins[i];
    }
  }
  if ((flags & 0x2) == 0) {
    for (var i = numHMetrics; i < numGlyphs; i++) {
      lsbs[i] = cursor.i16();
    }
  } else {
    for (var i = numHMetrics; i < numGlyphs; i++) {
      lsbs[i] = xMins[i];
    }
  }
  if (cursor.pos != cursor.end) {
    throw WoffDecodeException(
      'WOFF2 hmtx: transformed table has trailing bytes.',
    );
  }

  final out = ByteData(expectedLength);
  for (var i = 0; i < numHMetrics; i++) {
    out.setUint16(i * 4, advances[i]);
    out.setInt16(i * 4 + 2, lsbs[i]);
  }
  final tailStart = numHMetrics * 4;
  for (var i = numHMetrics; i < numGlyphs; i++) {
    out.setInt16(tailStart + (i - numHMetrics) * 2, lsbs[i]);
  }
  return out.buffer.asUint8List();
}

List<int> _xMinsFromRawGlyf(Map<int, Uint8List> tables, int numGlyphs) {
  final glyf = tables[_glyfTag];
  final loca = tables[_locaTag];
  final head = tables[_headTag];
  if (glyf == null || loca == null || head == null) {
    throw WoffDecodeException(
      'WOFF2 hmtx: xMin reconstruction requires glyf, loca and head.',
    );
  }
  if (head.length < 54) {
    throw WoffDecodeException('WOFF2 hmtx: head table is too short.');
  }
  final indexFormat = ByteData.sublistView(head).getInt16(50);
  if (indexFormat != 0 && indexFormat != 1) {
    throw WoffDecodeException(
      'WOFF2 hmtx: invalid head.indexToLocFormat $indexFormat.',
    );
  }
  final stride = indexFormat == 0 ? 2 : 4;
  if (loca.length < (numGlyphs + 1) * stride) {
    throw WoffDecodeException(
      'WOFF2 hmtx: loca table is too short for the glyph count.',
    );
  }
  final locaData = ByteData.sublistView(loca);
  final glyfData = ByteData.sublistView(glyf);

  int locaAt(int glyph) => indexFormat == 0
      ? locaData.getUint16(glyph * 2) * 2
      : locaData.getUint32(glyph * 4);

  final xMins = List<int>.filled(numGlyphs, 0);
  var previous = 0;
  for (var i = 0; i < numGlyphs; i++) {
    final start = locaAt(i);
    final end = locaAt(i + 1);
    if (start < previous || end < start || end > glyf.length) {
      throw WoffDecodeException('WOFF2 hmtx: invalid loca entry for glyph $i.');
    }
    if (end > start) {
      if (end - start < 10) {
        throw WoffDecodeException('WOFF2 hmtx: glyph $i record is too short.');
      }
      xMins[i] = glyfData.getInt16(start + 2);
    }
    previous = end;
  }
  return xMins;
}

// ---------------------------------------------------------------------------
// SFNT assembly
// ---------------------------------------------------------------------------

Uint8List _assembleSfnt(int flavor, Map<int, Uint8List> inputTables) {
  final tags = inputTables.keys.toList()..sort();
  final numTables = tags.length;
  final tableBytes = <int, Uint8List>{};

  for (final tag in tags) {
    var bytes = inputTables[tag]!;
    if (tag == _headTag) {
      if (bytes.length < 12) {
        throw WoffDecodeException('SFNT: head table is too short.');
      }
      final copy = Uint8List.fromList(bytes);
      for (var i = 8; i < 12; i++) {
        copy[i] = 0; // checkSumAdjustment is computed last
      }
      bytes = copy;
    }
    tableBytes[tag] = bytes;
  }

  final offsets = List<int>.filled(numTables, 0);
  final records = List<ByteData>.generate(numTables, (_) => ByteData(16));
  var offset = 12 + numTables * 16;
  for (var i = 0; i < numTables; i++) {
    offsets[i] = offset;
    final bytes = tableBytes[tags[i]]!;
    offset += (bytes.length + 3) & 0xFFFFFFFC;
  }
  final out = Uint8List(offset);
  final bd = ByteData.sublistView(out);

  bd.setUint32(0, flavor);
  bd.setUint16(4, numTables);
  final entrySelector = numTables.bitLength - 1;
  final searchRange = (1 << entrySelector) * 16;
  bd.setUint16(6, searchRange);
  bd.setUint16(8, entrySelector);
  bd.setUint16(10, numTables * 16 - searchRange);

  for (var i = 0; i < numTables; i++) {
    final tag = tags[i];
    final bytes = tableBytes[tag]!;
    final record = records[i];
    record.setUint32(0, tag);
    record.setUint32(4, _sfntChecksum(bytes));
    record.setUint32(8, offsets[i]);
    record.setUint32(12, bytes.length);
    out.setRange(12 + i * 16, 12 + i * 16 + 16, record.buffer.asUint8List());
    out.setRange(offsets[i], offsets[i] + bytes.length, bytes);
  }

  final headIndex = tags.indexOf(_headTag);
  if (headIndex < 0) {
    throw WoffDecodeException('SFNT: required head table is missing.');
  }
  final sum = _sfntChecksum(out);
  final adjustment = (0xB1B0AFBA - sum) & 0xFFFFFFFF;
  ByteData.sublistView(out).setUint32(offsets[headIndex] + 8, adjustment);
  if (_sfntChecksum(out) != 0xB1B0AFBA) {
    throw WoffDecodeException(
      'SFNT: checksum adjustment could not be verified.',
    );
  }
  return out;
}

int _sfntChecksum(Uint8List data) {
  var sum = 0;
  final full = data.length >> 2;
  for (var i = 0; i < full; i++) {
    sum = (sum + _u32(data, i * 4)) & 0xFFFFFFFF;
  }
  final remainder = data.length & 3;
  if (remainder != 0) {
    var last = 0;
    for (var j = 0; j < remainder; j++) {
      last |= data[full * 4 + j] << ((3 - j) * 8);
    }
    sum = (sum + last) & 0xFFFFFFFF;
  }
  return sum;
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

int _u16(Uint8List bytes, int offset) =>
    (bytes[offset] << 8) | bytes[offset + 1];

int _u32(Uint8List bytes, int offset) =>
    (bytes[offset] << 24) |
    (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) |
    bytes[offset + 3];

String _tagText(int tag) {
  final chars = String.fromCharCodes(
    <int>[
      (tag >> 24) & 0xFF,
      (tag >> 16) & 0xFF,
      (tag >> 8) & 0xFF,
      tag & 0xFF,
    ].map((b) => b >= 0x20 && b < 0x7F ? b : 0x2E),
  );
  return "'$chars'";
}

class _Cursor {
  _Cursor(this.data, this.start, this.end, this.label) : pos = start {
    if (start < 0 || end < start || end > data.length) {
      throw WoffDecodeException('$label: invalid cursor bounds.');
    }
  }

  final Uint8List data;
  final int start;
  final int end;
  final String label;
  int pos;

  int get remaining => end - pos;

  Never _fail(String message) => throw WoffDecodeException('$label: $message');

  int u8() {
    if (pos >= end) _fail('unexpected end of data.');
    return data[pos++];
  }

  int u16() {
    if (pos + 2 > end) _fail('unexpected end of data.');
    final value = (data[pos] << 8) | data[pos + 1];
    pos += 2;
    return value;
  }

  int i16() {
    final value = u16();
    return (value & 0x8000) != 0 ? value - 0x10000 : value;
  }

  int u32() {
    if (pos + 4 > end) _fail('unexpected end of data.');
    final value =
        (data[pos] << 24) |
        (data[pos + 1] << 16) |
        (data[pos + 2] << 8) |
        data[pos + 3];
    pos += 4;
    return value;
  }

  void skip(int count) {
    if (count < 0 || count > end - pos) _fail('unexpected end of data.');
    pos += count;
  }

  Uint8List readBytes(int count) {
    if (count < 0 || count > end - pos) {
      _fail('need $count bytes but only $remaining remain.');
    }
    final result = Uint8List.sublistView(data, pos, pos + count);
    pos += count;
    return result;
  }

  int read255UShort() {
    final code = u8();
    if (code < 253) return code;
    if (code == 253) return u16();
    final next = u8();
    return code == 255 ? next + 253 : next + 506;
  }

  int readUIntBase128() {
    var result = 0;
    for (var i = 0; i < 5; i++) {
      final byte = u8();
      if (i == 0 && byte == 0x80) {
        _fail('invalid UIntBase128 with leading zero byte.');
      }
      if ((result & 0xFE000000) != 0) _fail('UIntBase128 overflow.');
      result = (result << 7) | (byte & 0x7F);
      if ((byte & 0x80) == 0) return result;
    }
    _fail('UIntBase128 is longer than five bytes.');
  }
}
