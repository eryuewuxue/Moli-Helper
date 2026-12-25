/// Dependency-free identification helpers for AVIF, HEIC and HEIF images.
///
/// Flutter's Skia codecs do not decode these ISOBMFF containers: on Android
/// the engine hands them to the platform [ImageDecoder] (API 28+), while on
/// Windows/macOS it may fall back to the OS codec. Correct MIME types and file
/// extensions still matter before decoding (EPUB asset selection and the
/// gallery save path), and none of that needs an image plugin.
///
/// This file is deliberately pure Dart so it can be used by the import layer,
/// the reader and unit tests alike.
library;

import 'dart:typed_data';

/// The ISOBMFF image formats this app recognizes beyond Flutter's built-in codecs.
///
/// [heic] is HEVC-coded HEIF (the common `.heic` camera photo); [heif] is used
/// for the generic ISO/IEC 23008-12 container brands (`mif1`/`msf1`) when no
/// concrete codec brand is present. Generic HEIF may still need a codec that
/// the current device does not have, so callers must not treat recognition as
/// proof that a bitmap can be decoded on every Android API level.
enum ModernImageFormat {
  avif('image/avif', 'avif'),
  heic('image/heic', 'heic'),
  heif('image/heif', 'heif');

  const ModernImageFormat(this.mimeType, this.extension);

  /// Canonical MIME type, also accepted by Android's MediaStore.
  final String mimeType;

  /// Preferred extension for gallery export (no leading dot).
  final String extension;
}

const Set<String> _avifBrands = {'avif', 'avis'};
const Set<String> _heicBrands = {'heic', 'heix', 'hevc', 'hevx'};
const Set<String> _heifBrands = {'mif1', 'msf1'};

/// Classifies an AVIF/HEIC/HEIF image from the leading ISO BMFF `ftyp` box.
///
/// Only the container brand is inspected; bytes are never decoded here.
/// AVIF brands win over the shared `mif1` HEIF brand because AVIF files carry
/// both. Sequence brands (`avis`, `hevc`, `hevx`, `msf1`) are recognized as
/// their family, but the current reader only promises still-image display.
/// Returns null for unrelated MP4/QuickTime files and for malformed/truncated
/// headers. [bytes] may be a view into a larger buffer.
ModernImageFormat? sniffModernImageFormat(Uint8List bytes) {
  final brands = _ftypBrands(bytes);
  if (brands == null) return null;
  if (brands.any(_avifBrands.contains)) return ModernImageFormat.avif;
  if (brands.any(_heicBrands.contains)) return ModernImageFormat.heic;
  if (brands.any(_heifBrands.contains)) return ModernImageFormat.heif;
  return null;
}

/// Convenience wrapper around [sniffModernImageFormat] for MIME-only callers.
String? sniffModernImageMimeType(Uint8List bytes) =>
    sniffModernImageFormat(bytes)?.mimeType;

/// Maps a declared MIME type (case-insensitive; parameters ignored) to a
/// supported modern format. Sequence aliases normalize to their still-image
/// family. Returns null for every other MIME type.
ModernImageFormat? modernImageFormatFromMimeType(String? mimeType) {
  if (mimeType == null) return null;
  final normalized = mimeType.split(';').first.trim().toLowerCase();
  switch (normalized) {
    case 'image/avif':
    case 'image/avif-sequence':
      return ModernImageFormat.avif;
    case 'image/heic':
    case 'image/heic-sequence':
    case 'image/x-heic':
      return ModernImageFormat.heic;
    case 'image/heif':
    case 'image/heif-sequence':
    case 'image/x-heif':
      return ModernImageFormat.heif;
    default:
      return null;
  }
}

/// Infers a modern format from a file name/path's extension. This is only a
/// hint for badly tagged EPUB entries; callers that have the bytes should let
/// [sniffModernImageFormat] win when the two disagree.
ModernImageFormat? modernImageFormatFromName(String? pathOrName) {
  if (pathOrName == null) return null;
  final lower = pathOrName.trim().toLowerCase();
  final separator = lower.lastIndexOf('/');
  final backslash = lower.lastIndexOf('\\');
  final dot = lower.lastIndexOf('.');
  if (dot <= separator || dot <= backslash) return null;
  switch (lower.substring(dot + 1)) {
    case 'avif':
    case 'avifs':
      return ModernImageFormat.avif;
    case 'heic':
      return ModernImageFormat.heic;
    case 'heif':
    case 'hif':
      return ModernImageFormat.heif;
    default:
      return null;
  }
}

/// Walks leading top-level ISO BMFF boxes (bounded) and returns the major
/// brand followed by compatible brands of the first `ftyp` box.
List<String>? _ftypBrands(Uint8List bytes) {
  if (bytes.length < 16) return null;
  final data = ByteData.sublistView(bytes);
  var offset = 0;
  for (var box = 0; box < 16; box++) {
    if (offset + 8 > bytes.length) return null;
    var size = data.getUint32(offset);
    final type = String.fromCharCodes(bytes, offset + 4, offset + 8);
    var headerSize = 8;
    if (size == 1) {
      if (offset + 16 > bytes.length) return null;
      final high = data.getUint32(offset + 8);
      final low = data.getUint32(offset + 12);
      if (high != 0) return null;
      size = low;
      headerSize = 16;
    } else if (size == 0) {
      size = bytes.length - offset;
    }
    if (size < headerSize || offset + size > bytes.length) return null;
    if (type == 'ftyp') {
      // major_brand (4) + minor_version (4) must be present.
      final payloadStart = offset + headerSize;
      if (size < headerSize + 8) return null;
      final brands = <String>[
        String.fromCharCodes(bytes, payloadStart, payloadStart + 4),
      ];
      // compatible_brands start after the 4-byte minor_version.
      for (var p = payloadStart + 8; p + 4 <= offset + size; p += 4) {
        brands.add(String.fromCharCodes(bytes, p, p + 4));
      }
      return brands;
    }
    offset += size;
  }
  return null;
}

/// True when [mimeType] names an AVIF/HEIC/HEIF image (with optional MIME
/// parameters). Useful for keeping these formats out of generic transcode or
/// validation paths that only accept PNG/JPEG/WebP.
bool isModernImageMimeType(String? mimeType) =>
    modernImageFormatFromMimeType(mimeType) != null;
