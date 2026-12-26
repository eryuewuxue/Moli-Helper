import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/image_format_support.dart';
import '../../core/reader_settings.dart';

/// User-imported reading backgrounds (1.0.10, long-press 自定义）:
/// pick an image from the phone, copy it into the app documents
/// directory (`reader_backgrounds/`), sample its average luminance
/// for contrast protection, and persist the record inside
/// [ReaderSettings.customBackgrounds]. The reader paints
/// [ReaderBackgroundLayer] as its bottom layer; pagination is
/// unaffected (paint only).
///
/// Boundaries: 20MB import cap, display decode capped at 1600px
/// wide, image always cover-cropped to the page (no tiling), and
/// opacity blends the image toward the palette background so text
/// contrast can always be recovered by lowering opacity.

class CustomBackgroundImportException implements Exception {
  const CustomBackgroundImportException(this.message);
  final String message;
  @override
  String toString() => message;
}

const maxCustomBackgroundBytes = 20 * 1024 * 1024;

/// Display decode cap: a page background never needs more.
const customBackgroundDecodeWidth = 1600;

Future<Directory> customBackgroundsDirectory() async {
  final documents = await getApplicationDocumentsDirectory();
  final dir = Directory('${documents.path}/reader_backgrounds');
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

/// Extension for recognised image magic, or throws with a
/// user-facing message.
String inspectBackgroundImageBytes(Uint8List bytes) {
  if (bytes.length < 12) {
    throw const CustomBackgroundImportException('这个文件太小，不像图片。');
  }
  if (bytes[0] == 0xFF && bytes[1] == 0xD8) return 'jpg';
  if (bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return 'png';
  }
  final head = String.fromCharCodes(bytes.sublist(0, 12));
  if (head.startsWith('RIFF') && head.substring(8) == 'WEBP') return 'webp';
  if (head.startsWith('GIF8')) return 'gif';
  if (head.startsWith('BM')) return 'bmp';
  final modern = sniffModernImageFormat(bytes);
  if (modern != null) return modern.extension;
  throw const CustomBackgroundImportException(
    '无法识别这张图片，请选择 jpg、png、webp、avif 或 heic 图片。',
  );
}

/// Mean relative luminance (0..1) of RGBA8888 pixels. Pure, so the
/// contrast rule is unit-testable without decoding an image.
double averageLuminanceFromRgba(Uint8List rgba) {
  if (rgba.length < 4) return 1;
  var sum = 0.0;
  var count = 0;
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    final a = rgba[i + 3] / 255.0;
    // Composite over white: a transparent pixel shows the palette.
    final r = (rgba[i] / 255.0) * a + (1 - a);
    final g = (rgba[i + 1] / 255.0) * a + (1 - a);
    final b = (rgba[i + 2] / 255.0) * a + (1 - a);
    sum += 0.2126 * r + 0.7152 * g + 0.0722 * b;
    count++;
  }
  return count == 0 ? 1 : (sum / count).clamp(0.0, 1.0);
}

/// Decodes [bytes] at thumbnail size and samples mean luminance.
/// Null when the image cannot be decoded (the record then simply
/// has no contrast hint).
Future<double?> sampleImageLuminance(Uint8List bytes) async {
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: 32,
      targetHeight: 32,
    );
    final frame = await codec.getNextFrame();
    image = frame.image;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    return averageLuminanceFromRgba(data.buffer.asUint8List());
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}

String _displayNameFor(String sourceName) {
  final base = sourceName.split(RegExp(r'[/\\]')).last;
  final dot = base.lastIndexOf('.');
  final name = (dot > 0 ? base.substring(0, dot) : base).trim();
  return name.isEmpty ? '自定义背景' : name;
}

/// Validates and stores image [bytes] under [dir]. The id is
/// content-derived, so importing the same image twice reuses one
/// record/file.
Future<CustomReaderBackground> saveCustomBackgroundBytes({
  required Directory dir,
  required String sourceName,
  required Uint8List bytes,
  double? averageLuminance,
}) async {
  if (bytes.isEmpty) {
    throw const CustomBackgroundImportException('这张图片是空的。');
  }
  if (bytes.length > maxCustomBackgroundBytes) {
    throw const CustomBackgroundImportException('图片太大了，请选择 20MB 以内的图片。');
  }
  final extension = inspectBackgroundImageBytes(bytes);
  final id = sha256.convert(bytes).toString().substring(0, 16);
  final fileName = '$id.$extension';
  if (!await dir.exists()) await dir.create(recursive: true);
  final file = File('${dir.path}/$fileName');
  if (!await file.exists() || await file.length() != bytes.length) {
    await file.writeAsBytes(bytes, flush: true);
  }
  return CustomReaderBackground(
    id: id,
    name: _displayNameFor(sourceName),
    fileName: fileName,
    averageLuminance: averageLuminance,
  );
}

/// Picks an image from the phone, stores it and samples luminance.
/// Null = user cancelled.
Future<CustomReaderBackground?> pickAndImportCustomBackground() async {
  final picked = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: '背景图片',
        extensions: [
          'jpg',
          'jpeg',
          'png',
          'webp',
          'gif',
          'bmp',
          'avif',
          'heic',
          'heif',
        ],
        mimeTypes: [
          'image/jpeg',
          'image/png',
          'image/webp',
          'image/gif',
          'image/bmp',
          'image/avif',
          'image/heic',
          'image/heif',
        ],
      ),
    ],
  );
  if (picked == null) return null;
  final length = await picked.length();
  if (length > maxCustomBackgroundBytes) {
    throw const CustomBackgroundImportException('图片太大了，请选择 20MB 以内的图片。');
  }
  final bytes = await picked.readAsBytes();
  final luminance = await sampleImageLuminance(bytes);
  if (luminance == null) {
    throw const CustomBackgroundImportException('这张图片无法读取，可能已损坏，换一张试试。');
  }
  return saveCustomBackgroundBytes(
    dir: await customBackgroundsDirectory(),
    sourceName: picked.name,
    bytes: bytes,
    averageLuminance: luminance,
  );
}

/// Resolves the stored file for [background], or null when it is
/// missing (backup restored without the image file).
Future<File?> resolveCustomBackgroundFile(
  CustomReaderBackground background, {
  Directory? directory,
}) async {
  try {
    final dir = directory ?? await customBackgroundsDirectory();
    final file = File('${dir.path}/${background.fileName}');
    return await file.exists() ? file : null;
  } catch (_) {
    return null;
  }
}

/// Deletes the stored file for [background]. Best-effort.
Future<void> deleteCustomBackgroundFile(
  CustomReaderBackground background, {
  Directory? directory,
}) async {
  try {
    final dir = directory ?? await customBackgroundsDirectory();
    final file = File('${dir.path}/${background.fileName}');
    if (await file.exists()) await file.delete();
  } catch (_) {
    // Orphaned background files are harmless.
  }
}

/// The page background layer: palette colour, with the active
/// custom image cover-cropped over it at its opacity, plus a
/// contrast scrim for mid-tone images. Paint-only; place as the
/// bottom layer of the reader page stack (integration wiring).
class ReaderBackgroundLayer extends StatefulWidget {
  const ReaderBackgroundLayer({
    super.key,
    required this.settings,
    required this.palette,
  });

  final ReaderSettings settings;

  /// Effective reading palette (endpoint colours; switching is instant). 黑夜 paints
  /// only this dedicated night background — the imported custom
  /// image is not painted at all at night (1.0.13), so the
  /// day/night toggle always visibly works and night text always
  /// sits on the one night ground. The selection is preserved and
  /// the image returns in 白天.
  final ReadingPalette palette;

  @override
  State<ReaderBackgroundLayer> createState() => _ReaderBackgroundLayerState();
}

class _ReaderBackgroundLayerState extends State<ReaderBackgroundLayer> {
  Future<File?>? _fileFuture;
  String? _fileKey;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final decodeWidth = math.min(
      customBackgroundDecodeWidth,
      (media.size.width * media.devicePixelRatio).round(),
    );
    final decodeHeight = (media.size.height * media.devicePixelRatio).round();
    final settings = widget.settings;
    final palette = widget.palette;
    final background = palette.isDark ? null : settings.customBackground;
    final base = ColoredBox(color: palette.background);
    if (background == null) return base;
    final key = '${background.id}/${background.fileName}';
    if (_fileKey != key) {
      _fileKey = key;
      _fileFuture = resolveCustomBackgroundFile(background);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        base,
        FutureBuilder<File?>(
          future: _fileFuture,
          builder: (context, snapshot) {
            final file = snapshot.data;
            if (file == null) return const SizedBox.shrink();
            return Opacity(
              opacity: background.opacity,
              child: Image.file(
                file,
                fit: BoxFit.cover,
                // Double-bounded decode (1.0.11): width-only capping
                // let a tall background plate decode far taller than
                // the screen and re-rasterise at that size under
                // every page slide — the same hitch 1.0.9 fixed for
                // chapter background artwork.
                cacheWidth: decodeWidth,
                cacheHeight: decodeHeight,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            );
          },
        ),
        // Contrast protection: a mid-tone image (neither clearly
        // light nor dark) gets a palette scrim so body text keeps
        // a readable ground even at full image opacity. Dark
        // images instead flip the text colour (see
        // ReaderSettings.effectiveTextColor); light images need
        // nothing.
        if (background.textColorArgb == null &&
            background.averageLuminance != null &&
            background.averageLuminance! >= 0.35 &&
            background.averageLuminance! < 0.65)
          ColoredBox(color: palette.background.withValues(alpha: 0.35)),
      ],
    );
  }
}
