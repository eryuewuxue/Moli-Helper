import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/image_format_support.dart';

Uint8List _box(String type, List<int> payload) {
  final bytes = Uint8List(8 + payload.length);
  final data = ByteData.sublistView(bytes);
  data.setUint32(0, bytes.length);
  bytes.setRange(4, 8, ascii.encode(type));
  bytes.setRange(8, bytes.length, payload);
  return bytes;
}

Uint8List _ftyp(String major, {List<String> compatible = const []}) {
  final payload = BytesBuilder(copy: false)
    ..add(ascii.encode(major))
    ..add(const [0, 0, 0, 0]);
  for (final brand in compatible) {
    payload.add(ascii.encode(brand));
  }
  return _box('ftyp', payload.takeBytes());
}

void main() {
  test('recognizes AVIF major brand and shared-compatible-brand layout', () {
    final tiny = _ftyp('avif', compatible: ['avif', 'mif1', 'miaf', 'MA1B']);
    expect(sniffModernImageFormat(tiny), ModernImageFormat.avif);
    expect(sniffModernImageMimeType(tiny), 'image/avif');
    expect(ModernImageFormat.avif.extension, 'avif');
  });

  test('AVIF compatible brand wins over the shared mif1 HEIF brand', () {
    final bytes = _ftyp('mif1', compatible: ['mif1', 'avif']);
    expect(sniffModernImageFormat(bytes), ModernImageFormat.avif);
  });

  test('recognizes HEIC from a major heic brand or mif1 + heic brands', () {
    expect(
      sniffModernImageFormat(_ftyp('heic', compatible: ['mif1', 'heic'])),
      ModernImageFormat.heic,
    );
    // libheif's example.heic starts with major brand mif1. Its compatible
    // brands include both heic and hevc, so the concrete codec brand wins.
    expect(
      sniffModernImageFormat(
        _ftyp('mif1', compatible: ['mif1', 'heic', 'hevc']),
      ),
      ModernImageFormat.heic,
    );
    expect(sniffModernImageFormat(_ftyp('heix')), ModernImageFormat.heic);
  });

  test('generic HEIF is recognized but remains a separate, weaker signal', () {
    expect(
      sniffModernImageFormat(_ftyp('mif1', compatible: ['mif1', 'miaf'])),
      ModernImageFormat.heif,
    );
    expect(sniffModernImageMimeType(_ftyp('msf1')), 'image/heif');
    expect(ModernImageFormat.heif.extension, 'heif');
  });

  test(
    'sequence brands remain in the AVIF/HEIC family for first-frame display',
    () {
      expect(
        sniffModernImageFormat(_ftyp('avis', compatible: ['avis', 'msf1'])),
        ModernImageFormat.avif,
      );
      expect(sniffModernImageFormat(_ftyp('hevc')), ModernImageFormat.heic);
      expect(sniffModernImageFormat(_ftyp('hevx')), ModernImageFormat.heic);
    },
  );

  test('does not classify unrelated MP4 or ordinary raster bytes', () {
    expect(
      sniffModernImageFormat(_ftyp('isom', compatible: ['isom', 'mp42'])),
      isNull,
    );
    expect(sniffModernImageFormat(_ftyp('qt  ')), isNull);
    final png = Uint8List.fromList([
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
    ]);
    expect(sniffModernImageFormat(png), isNull);
    expect(sniffModernImageFormat(Uint8List(0)), isNull);
  });

  test('malformed or truncated ftyp data is rejected without throwing', () {
    final full = _ftyp('avif', compatible: ['avif']);
    expect(
      sniffModernImageFormat(Uint8List.sublistView(full, 0, full.length - 1)),
      isNull,
    );
    final damaged = Uint8List.fromList(full)
      ..setRange(0, 4, [0x7F, 0xFF, 0xFF, 0xFF]);
    expect(sniffModernImageFormat(damaged), isNull);
    final short = Uint8List.fromList(full.sublist(12));
    expect(sniffModernImageFormat(short), isNull);
  });

  test('finds ftyp after a leading top-level box and honors a non-zero view offset', () {
    final free = _box('free', const [0, 0, 0, 0]);
    final ftyp = _ftyp('avif', compatible: ['avif', 'mif1']);
    final joined = Uint8List.fromList([...free, ...ftyp]);
    expect(sniffModernImageFormat(joined), ModernImageFormat.avif);
    final padded = Uint8List.fromList([9, 8, 7, ...ftyp]);
    final view = Uint8List.sublistView(padded, 3);
    expect(sniffModernImageFormat(view), ModernImageFormat.avif);
  });

  test(
    'normalizes declared MIME aliases and ignores non-modern MIME types',
    () {
      expect(
        modernImageFormatFromMimeType(' IMAGE/AVIF; codecs="av1" '),
        ModernImageFormat.avif,
      );
      expect(
        modernImageFormatFromMimeType('image/heic'),
        ModernImageFormat.heic,
      );
      expect(
        modernImageFormatFromMimeType('image/heic-sequence'),
        ModernImageFormat.heic,
      );
      expect(
        modernImageFormatFromMimeType('image/heif'),
        ModernImageFormat.heif,
      );
      expect(
        modernImageFormatFromMimeType('image/x-heic'),
        ModernImageFormat.heic,
      );
      expect(modernImageFormatFromMimeType('image/jpeg'), isNull);
      expect(modernImageFormatFromMimeType(null), isNull);
      expect(isModernImageMimeType('image/avif'), isTrue);
      expect(isModernImageMimeType('image/png'), isFalse);
    },
  );

  test(
    'infers modern formats from file names for badly tagged EPUB entries',
    () {
      expect(
        modernImageFormatFromName('OEBPS/images/Page.HEIC'),
        ModernImageFormat.heic,
      );
      expect(
        modernImageFormatFromName(r'C:\Books\Cover.AVIF'),
        ModernImageFormat.avif,
      );
      expect(
        modernImageFormatFromName('/x/photo.heif'),
        ModernImageFormat.heif,
      );
      expect(modernImageFormatFromName('x.avifs'), ModernImageFormat.avif);
      expect(modernImageFormatFromName('x.hif'), ModernImageFormat.heif);
      expect(modernImageFormatFromName('x.png'), isNull);
      expect(modernImageFormatFromName('avif'), isNull);
      expect(modernImageFormatFromName(null), isNull);
    },
  );
}
