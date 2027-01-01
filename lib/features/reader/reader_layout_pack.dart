import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../../core/reader_settings.dart';
import 'custom_background.dart';
import 'custom_font_import.dart';

/// 阅读器排版+背景导出包 (batch203): one ZIP carrying the whole
/// interface-panel taste — typography （字体/字号/字距/行距/段距/
/// 缩进/简繁）, page & background （背景选择、背景图片文件、透明度、
/// 文字颜色）, margins （正文/页眉/页脚边距）, header/footer info
/// （显示开关、分隔线、左右中模板、字号、颜色） and title — so a
/// layout can be shared or moved to another phone. 亮度、翻页
/// （翻页动画/自动翻页） and the other reader-session fields
/// （常亮/音量键/睡眠定时/目录顺序） deliberately stay out: they
/// belong to the device/session, not the layout. The palette
/// selection travels; the pack contains no night items at all —
/// the custom image paints in 白天 only and 黑夜 always uses the
/// fixed night ground (ReaderBackgroundLayer).
///
/// ZIP layout:
///   manifest.json   {format, version, name, exportedAt}
///   settings.json   {name, settings: {...interface fields...}}
///   `backgrounds/<fileName>`   imported background images
///   `fonts/<fileName>`         imported font files
///
/// Import validates the whole package (structure, caps, image/font
/// magic, record↔file matching) before writing any file or touching
/// settings, so a bad package never damages the current layout.
class ReaderLayoutPackException implements Exception {
  const ReaderLayoutPackException(this.message);
  final String message;
  @override
  String toString() => message;
}

const readerLayoutPackFormat = 'moli-reader-layout';
const readerLayoutPackVersion = 1;

/// Caps: a layout pack is settings + a few images/fonts, never a
/// book library. Enforced on both the compressed and the declared
/// uncompressed sizes before any entry is materialised.
const maxReaderLayoutPackBytes = 96 * 1024 * 1024;
const maxReaderLayoutPackEntries = 64;
const maxReaderLayoutPackUncompressed = 128 * 1024 * 1024;

/// Settings keys carried by the pack: every [ReaderSettings.toJson]
/// field except the session/device ones listed in the file doc.
const _sessionKeys = {
  '_v',
  'brightnessMode',
  'brightnessValue',
  'keepScreenOn',
  'volumeKeyTurn',
  'autoTurnSeconds',
  'sleepTimerMinutes',
  'tocDescending',
  'pageTurnMode',
};

/// Display name the pack is named after: the active custom
/// background's name, or the built-in palette name （素白/月灰/宣纸）.
String readerLayoutPackName(ReaderSettings settings) {
  final background = settings.customBackground;
  final raw = background?.name.trim().isNotEmpty == true
      ? background!.name.trim()
      : settings.palette.name;
  final cleaned = raw.replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f]'), '-').trim();
  final capped = cleaned.length > 40 ? cleaned.substring(0, 40) : cleaned;
  return capped.isEmpty ? settings.palette.name : capped;
}

/// Export file name: 茉莉-<背景的名字>.zip
String readerLayoutPackFileName(ReaderSettings settings) =>
    '茉莉-${readerLayoutPackName(settings)}.zip';

class ReaderLayoutPackFile {
  const ReaderLayoutPackFile({
    required this.fileName,
    required this.name,
    required this.bytes,
  });
  final String fileName;
  final String name;
  final Uint8List bytes;
}

/// Builds the export ZIP for [settings]. Background/font records
/// whose files are missing are dropped, except the *active*
/// background / selected custom font: exporting a layout that
/// cannot restore itself would be a silent lie, so those throw a
/// user-facing [ReaderLayoutPackException] instead.
Future<ReaderLayoutPackFile> buildReaderLayoutPack(
  ReaderSettings settings, {
  Directory? backgroundsDirectory,
  Directory? fontsDirectory,
}) async {
  final bgDir = backgroundsDirectory ?? await customBackgroundsDirectory();
  final fontDir = fontsDirectory ?? await customFontsDirectory();

  final archive = Archive();
  final keptBackgrounds = <CustomReaderBackground>[];
  for (final background in settings.customBackgrounds) {
    final file = File('${bgDir.path}/${background.fileName}');
    if (!await file.exists()) {
      if (settings.customBackgroundId == background.id) {
        throw const ReaderLayoutPackException('当前背景图片文件缺失，无法导出，请重新导入这张背景后再试。');
      }
      continue;
    }
    final bytes = await file.readAsBytes();
    archive.addFile(
      ArchiveFile('backgrounds/${background.fileName}', bytes.length, bytes),
    );
    keptBackgrounds.add(background);
  }
  final keptFonts = <CustomReaderFont>[];
  for (final font in settings.customFonts) {
    final file = File('${fontDir.path}/${font.fileName}');
    if (!await file.exists()) {
      if (settings.fontId == font.fontId) {
        throw const ReaderLayoutPackException('当前字体文件缺失，无法导出，请重新导入这个字体后再试。');
      }
      continue;
    }
    final bytes = await file.readAsBytes();
    archive.addFile(ArchiveFile('fonts/${font.fileName}', bytes.length, bytes));
    keptFonts.add(font);
  }

  final name = readerLayoutPackName(settings);
  final exported = settings.copyWith(
    customBackgrounds: keptBackgrounds,
    customFonts: keptFonts,
  );
  final settingsJson = <String, dynamic>{
    for (final entry in exported.toJson().entries)
      if (!_sessionKeys.contains(entry.key)) entry.key: entry.value,
  };
  void addJson(String path, Object value) {
    final bytes = utf8.encode(jsonEncode(value));
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  addJson('manifest.json', {
    'format': readerLayoutPackFormat,
    'version': readerLayoutPackVersion,
    'name': name,
    'exportedAt': DateTime.now().toIso8601String(),
  });
  addJson('settings.json', {'name': name, 'settings': settingsJson});

  final bytes = ZipEncoder().encodeBytes(archive);
  return ReaderLayoutPackFile(
    fileName: readerLayoutPackFileName(settings),
    name: name,
    bytes: bytes,
  );
}

bool _isSafeEntryName(String name) {
  if (name.isEmpty || name.startsWith('/') || name.contains(r'\')) {
    return false;
  }
  final parts = name.split('/');
  if (parts.any((p) => p.isEmpty || p == '.' || p == '..')) return false;
  if (name == 'manifest.json' || name == 'settings.json') return true;
  if (parts.length == 2 && (parts[0] == 'backgrounds' || parts[0] == 'fonts')) {
    return RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(parts[1]);
  }
  return false;
}

Map<String, dynamic> _decodeJsonObject(Uint8List bytes, String what) {
  try {
    final raw = jsonDecode(utf8.decode(bytes));
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
  } catch (_) {
    // Fall through to the user-facing error below.
  }
  throw ReaderLayoutPackException('这个压缩包里的$what已损坏，无法导入。');
}

/// Validates [zipBytes] as a layout pack and, only when the whole
/// package checks out, writes its background/font files and returns
/// the settings to apply over [current] (session fields and
/// unrelated imported backgrounds/fonts on this device survive).
/// Any problem throws [ReaderLayoutPackException] with a clear
/// message and leaves settings and files untouched.
Future<ReaderSettings> importReaderLayoutPack(
  ReaderSettings current,
  Uint8List zipBytes, {
  Directory? backgroundsDirectory,
  Directory? fontsDirectory,
}) async {
  if (zipBytes.isEmpty) {
    throw const ReaderLayoutPackException('这个文件是空的，不是排版背景压缩包。');
  }
  if (zipBytes.length > maxReaderLayoutPackBytes) {
    throw const ReaderLayoutPackException('这个压缩包太大了，不是排版背景压缩包。');
  }
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(zipBytes, verify: true);
  } catch (_) {
    throw const ReaderLayoutPackException('这不是茉莉排版背景压缩包，无法导入。');
  }
  final files = archive.files.where((f) => f.isFile).toList();
  if (files.length > maxReaderLayoutPackEntries) {
    throw const ReaderLayoutPackException('这个压缩包内容太多，不是排版背景压缩包。');
  }
  final entryNames = files.map((f) => f.name).toSet();
  if (!entryNames.contains('manifest.json') ||
      !entryNames.contains('settings.json')) {
    throw const ReaderLayoutPackException('这不是茉莉排版背景压缩包，无法导入。');
  }
  var uncompressed = 0;
  final byName = <String, ArchiveFile>{};
  for (final file in files) {
    if (!_isSafeEntryName(file.name) || byName.containsKey(file.name)) {
      throw const ReaderLayoutPackException('这个压缩包结构不对，不是排版背景压缩包。');
    }
    uncompressed += file.size;
    if (uncompressed > maxReaderLayoutPackUncompressed) {
      throw const ReaderLayoutPackException('这个压缩包解压后太大了，无法导入。');
    }
    byName[file.name] = file;
  }
  final manifestEntry = byName['manifest.json'];
  final settingsEntry = byName['settings.json'];
  if (manifestEntry == null || settingsEntry == null) {
    throw const ReaderLayoutPackException('这不是茉莉排版背景压缩包，无法导入。');
  }
  final manifest = _decodeJsonObject(
    Uint8List.fromList(manifestEntry.content as List<int>),
    '清单',
  );
  if (manifest['format'] != readerLayoutPackFormat) {
    throw const ReaderLayoutPackException('这不是茉莉排版背景压缩包，无法导入。');
  }
  final version = manifest['version'];
  if (version is! num || version > readerLayoutPackVersion) {
    throw const ReaderLayoutPackException('这个排版背景包是更新版本导出的，请先更新茉莉再导入。');
  }
  final payload = _decodeJsonObject(
    Uint8List.fromList(settingsEntry.content as List<int>),
    '排版设置',
  );
  final rawSettings = payload['settings'];
  if (rawSettings is! Map) {
    throw const ReaderLayoutPackException('这个压缩包里的排版设置已损坏，无法导入。');
  }
  final packSettings = Map<String, dynamic>.from(rawSettings);

  // Records in the pack must each have their file in the pack, and
  // the active background / selected font must resolve — checked
  // before anything is written.
  final packBackgrounds = <CustomReaderBackground>[
    if (packSettings['customBackgrounds'] is List)
      for (final raw in packSettings['customBackgrounds'] as List)
        ?CustomReaderBackground.fromJson(raw),
  ];
  final packFonts = <CustomReaderFont>[
    if (packSettings['customFonts'] is List)
      for (final raw in packSettings['customFonts'] as List)
        ?CustomReaderFont.fromJson(raw),
  ];
  Uint8List entryBytes(String path, String what) {
    final entry = byName[path];
    if (entry == null) {
      throw ReaderLayoutPackException('这个压缩包缺少$what，无法导入。');
    }
    return Uint8List.fromList(entry.content as List<int>);
  }

  final backgroundBytes = <String, Uint8List>{};
  for (final background in packBackgrounds) {
    final bytes = entryBytes(
      'backgrounds/${background.fileName}',
      '背景图片「${background.name}」',
    );
    if (bytes.length > maxCustomBackgroundBytes) {
      throw ReaderLayoutPackException('背景图片「${background.name}」太大了，无法导入。');
    }
    try {
      inspectBackgroundImageBytes(bytes);
    } on CustomBackgroundImportException catch (e) {
      throw ReaderLayoutPackException('背景图片「${background.name}」${e.message}');
    }
    backgroundBytes[background.id] = bytes;
  }
  final fontBytes = <String, Uint8List>{};
  for (final font in packFonts) {
    final bytes = entryBytes('fonts/${font.fileName}', '字体「${font.name}」');
    if (bytes.length > maxCustomFontBytes) {
      throw ReaderLayoutPackException('字体「${font.name}」太大了，无法导入。');
    }
    try {
      inspectFontBytes(bytes);
    } on CustomFontImportException catch (e) {
      throw ReaderLayoutPackException('字体「${font.name}」${e.message}');
    }
    fontBytes[font.id] = bytes;
  }
  final activeId = packSettings['customBackgroundId'];
  if (activeId != null && !packBackgrounds.any((b) => b.id == activeId)) {
    throw const ReaderLayoutPackException('这个压缩包的背景选择对不上，无法导入。');
  }
  final packFontId = packSettings['fontId'];
  if (isCustomFontId(packFontId is String ? packFontId : null) &&
      !packFonts.any((f) => f.fontId == packFontId)) {
    throw const ReaderLayoutPackException('这个压缩包的字体选择对不上，无法导入。');
  }

  // Everything validated: now write files (content-derived ids, so
  // re-importing the same pack reuses records) and remap records.
  final bgDir = backgroundsDirectory ?? await customBackgroundsDirectory();
  final fontDir = fontsDirectory ?? await customFontsDirectory();
  final importedBackgrounds = <CustomReaderBackground>[];
  final backgroundIdRemap = <String, String>{};
  for (final background in packBackgrounds) {
    final saved = await saveCustomBackgroundBytes(
      dir: bgDir,
      sourceName: background.fileName,
      bytes: backgroundBytes[background.id]!,
      averageLuminance: background.averageLuminance,
    );
    backgroundIdRemap[background.id] = saved.id;
    importedBackgrounds.add(
      CustomReaderBackground(
        id: saved.id,
        name: background.name,
        fileName: saved.fileName,
        opacity: background.opacity,
        textColorArgb: background.textColorArgb,
        averageLuminance: background.averageLuminance,
      ),
    );
  }
  final importedFonts = <CustomReaderFont>[];
  final fontIdRemap = <String, String>{};
  for (final font in packFonts) {
    final saved = await saveCustomFontBytes(
      dir: fontDir,
      sourceName: font.fileName,
      bytes: fontBytes[font.id]!,
    );
    fontIdRemap[font.id] = saved.id;
    importedFonts.add(saved.copyWith(name: font.name));
  }

  // Merge over current: pack keys win, absent keys (older pack)
  // keep the current value, session fields always stay current.
  final mergedJson = current.toJson();
  for (final entry in packSettings.entries) {
    if (_sessionKeys.contains(entry.key)) continue;
    mergedJson[entry.key] = entry.value;
  }
  var next = ReaderSettings.fromJson(mergedJson);
  final mergedBackgrounds = [
    for (final existing in current.customBackgrounds)
      if (!importedBackgrounds.any((b) => b.id == existing.id)) existing,
    ...importedBackgrounds,
  ];
  final mergedFonts = [
    for (final existing in current.customFonts)
      if (!importedFonts.any((f) => f.id == existing.id)) existing,
    ...importedFonts,
  ];
  next = next.copyWith(
    customBackgrounds: mergedBackgrounds,
    customFonts: mergedFonts,
    customBackgroundId: activeId is String ? backgroundIdRemap[activeId] : null,
    clearCustomBackgroundId: activeId == null,
    fontId: isCustomFontId(packFontId is String ? packFontId : null)
        ? '$customFontIdPrefix${fontIdRemap[packFontId!.substring(customFontIdPrefix.length)]}'
        : null,
  );
  return next;
}
