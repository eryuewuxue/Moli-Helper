import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/reader_settings.dart';
import '../../import/woff2_decoder.dart';

/// User-imported reading fonts (1.0.10): pick a ttf/otf from the
/// phone, copy it into the app documents directory
/// (`reader_fonts/`), register it with [FontLoader] under
/// [CustomReaderFont.familyName], and persist the record inside
/// [ReaderSettings.customFonts]. Pagination/painting then resolve
/// `fontId == 'custom:<id>'` through [readerFontById] with no
/// further wiring; the only integration duty is calling
/// [registerAllCustomFonts] once when the reader opens (and after a
/// backup restore) so files copied in a previous session register
/// again.
///
/// Failure contract: user-facing problems throw
/// [CustomFontImportException] with a Chinese message ready to show
/// in a toast; cancellation returns null.

class CustomFontImportException implements Exception {
  const CustomFontImportException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Largest imported font accepted. CJK faces run 10–25MB; beyond
/// this it is almost certainly not a font.
const maxCustomFontBytes = 32 * 1024 * 1024;

Future<Directory> customFontsDirectory() async {
  final documents = await getApplicationDocumentsDirectory();
  final dir = Directory('${documents.path}/reader_fonts');
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

/// Result of inspecting font bytes: the extension to store under
/// and whether the face is variable-weight.
typedef FontFileInfo = ({String extension, bool variableWeight});

/// Validates sfnt magic and detects a variable font (`fvar` table).
/// Throws [CustomFontImportException] for non-fonts. Raw WOFF/WOFF2 is
/// rejected here because FontLoader only accepts SFNT; the import path
/// decodes WOFF/WOFF2 to SFNT with `decodeWoffToSfnt` before inspection.
FontFileInfo inspectFontBytes(Uint8List bytes) {
  if (bytes.length < 12) {
    throw const CustomFontImportException('这个文件太小，不像字体文件。');
  }
  String tagAt(int offset) =>
      String.fromCharCodes(bytes.sublist(offset, offset + 4));
  final magic = tagAt(0);
  final isTtf =
      bytes[0] == 0x00 &&
      bytes[1] == 0x01 &&
      bytes[2] == 0x00 &&
      bytes[3] == 0x00;
  if (magic == 'wOFF' || magic == 'wOF2') {
    throw const CustomFontImportException(
      '暂不支持 woff/woff2 网页字体，请选择 ttf 或 otf 文件。',
    );
  }
  var fontOffset = 0;
  final String extension;
  if (isTtf || magic == 'true' || magic == 'typ1') {
    extension = 'ttf';
  } else if (magic == 'OTTO') {
    extension = 'otf';
  } else if (magic == 'ttcf') {
    // TrueType Collection: first font's offset table starts at the
    // uint32 after the header (tag + version + numFonts).
    if (bytes.length < 16) {
      throw const CustomFontImportException('这个字体集合文件已损坏。');
    }
    fontOffset = ByteData.sublistView(bytes).getUint32(12);
    extension = 'ttc';
  } else {
    throw const CustomFontImportException('无法识别这个文件，请选择 ttf 或 otf 字体文件。');
  }
  return (
    extension: extension,
    variableWeight: _hasFvarTable(bytes, fontOffset),
  );
}

bool _hasFvarTable(Uint8List bytes, int fontOffset) {
  if (fontOffset < 0 || fontOffset + 12 > bytes.length) return false;
  final data = ByteData.sublistView(bytes);
  final numTables = data.getUint16(fontOffset + 4);
  var record = fontOffset + 12;
  for (var i = 0; i < numTables; i++) {
    if (record + 16 > bytes.length) return false;
    final tag = String.fromCharCodes(bytes.sublist(record, record + 4));
    if (tag == 'fvar') return true;
    record += 16;
  }
  return false;
}

String _displayNameFor(String sourceName) {
  final base = sourceName.split(RegExp(r'[/\\]')).last;
  final dot = base.lastIndexOf('.');
  final name = (dot > 0 ? base.substring(0, dot) : base).trim();
  return name.isEmpty ? '自定义字体' : name;
}

/// Validates and stores font [bytes] under [dir], returning the
/// record to persist. The id is content-derived, so importing the
/// same file twice reuses one record/file instead of duplicating.
Future<CustomReaderFont> saveCustomFontBytes({
  required Directory dir,
  required String sourceName,
  required Uint8List bytes,
}) async {
  if (bytes.isEmpty) {
    throw const CustomFontImportException('这个字体文件是空的。');
  }
  if (bytes.length > maxCustomFontBytes) {
    throw const CustomFontImportException('字体文件太大了，请选择 32MB 以内的字体。');
  }
  // FontLoader 只认 SFNT 负载。WOFF/WOFF2 网页字体先解成普通 TTF/OTF，
  // 再照常校验、落盘并注册；解码失败必须明确告知，不能留下坏字体。
  final Uint8List sfnt;
  try {
    sfnt = decodeWoffToSfnt(bytes);
  } on WoffDecodeException catch (error) {
    throw CustomFontImportException('WOFF 字体解码失败：${error.message}');
  }
  if (sfnt.length > maxCustomFontBytes) {
    throw const CustomFontImportException('解码后的字体太大了，请选择 32MB 以内的字体。');
  }
  final info = inspectFontBytes(sfnt);
  final id = sha256.convert(sfnt).toString().substring(0, 16);
  final fileName = '$id.${info.extension}';
  if (!await dir.exists()) await dir.create(recursive: true);
  final file = File('${dir.path}/$fileName');
  if (!await file.exists() || await file.length() != sfnt.length) {
    await file.writeAsBytes(sfnt, flush: true);
  }
  return CustomReaderFont(
    id: id,
    name: _displayNameFor(sourceName),
    fileName: fileName,
    variableWeight: info.variableWeight,
  );
}

final Set<String> _registeredFontIds = {};

/// Registers one imported font with the engine. Returns false when
/// the file is missing (e.g. settings restored from a backup on a
/// new device) or the engine rejects it; text then falls back to
/// the serif stack via [readerFontById]'s fallback chain.
Future<bool> registerCustomFont(
  CustomReaderFont font, {
  Directory? directory,
  void Function(String id)? onRegistered,
}) async {
  if (_registeredFontIds.contains(font.id)) return true;
  try {
    final dir = directory ?? await customFontsDirectory();
    final file = File('${dir.path}/${font.fileName}');
    if (!await file.exists()) return false;
    var bytes = await file.readAsBytes();
    if (bytes.isEmpty) return false;
    // Forward-compat: old backups/manual copies may still point at .woff/.woff2.
    bytes = decodeWoffToSfnt(bytes);
    final loader = FontLoader(font.familyName)
      ..addFont(Future.value(ByteData.sublistView(bytes)));
    await loader.load();
    _registeredFontIds.add(font.id);
    onRegistered?.call(font.id);
    return true;
  } catch (_) {
    return false;
  }
}

/// Registers every imported font in [settings]; returns the ids
/// whose files are missing/unloadable so the panel can mark them.
Future<List<String>> registerAllCustomFonts(
  ReaderSettings settings, {
  Directory? directory,
  void Function(String id)? onRegistered,
}) async {
  final missing = <String>[];
  for (final font in settings.customFonts) {
    if (!await registerCustomFont(
      font,
      directory: directory,
      onRegistered: onRegistered,
    )) {
      missing.add(font.id);
    }
  }
  return missing;
}

/// Picks a font file from the phone, stores and registers it.
/// Null = user cancelled. Throws [CustomFontImportException] with
/// a user-facing message on any failure.
Future<CustomReaderFont?> pickAndImportCustomFont() async {
  final picked = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: '字体文件',
        extensions: ['ttf', 'otf', 'ttc', 'woff', 'woff2'],
        mimeTypes: [
          'font/ttf',
          'font/otf',
          'font/collection',
          'font/woff',
          'font/woff2',
        ],
      ),
    ],
  );
  if (picked == null) return null;
  final length = await picked.length();
  if (length > maxCustomFontBytes) {
    throw const CustomFontImportException('字体文件太大了，请选择 32MB 以内的字体。');
  }
  final bytes = await picked.readAsBytes();
  final dir = await customFontsDirectory();
  final font = await saveCustomFontBytes(
    dir: dir,
    sourceName: picked.name,
    bytes: bytes,
  );
  final registered = await registerCustomFont(font, directory: dir);
  if (!registered) {
    throw const CustomFontImportException('这个字体无法加载，可能已损坏或不受支持，换一个试试。');
  }
  return font;
}

/// Deletes the stored file for [font] (record removal is the
/// caller's settings update). Best-effort: a missing file is fine.
Future<void> deleteCustomFontFile(
  CustomReaderFont font, {
  Directory? directory,
}) async {
  _registeredFontIds.remove(font.id);
  try {
    final dir = directory ?? await customFontsDirectory();
    final file = File('${dir.path}/${font.fileName}');
    if (await file.exists()) await file.delete();
  } catch (_) {
    // Orphaned font files are harmless; never block the UI on them.
  }
}
