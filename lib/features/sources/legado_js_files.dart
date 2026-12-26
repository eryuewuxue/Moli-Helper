import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:fast_gbk/fast_gbk.dart';

/// Isolated per-source file area behind the Legado file JS APIs
/// (`java.getFile` / `readTxtFile` / `downloadFile` / `unzipFile` /
/// `getZipStringContent` / `getTxtInFolder`, 批次6 P2).
///
/// Layout: `<appCacheDir>/js_files/<sha256(sourceKey)>/…`. Every
/// caller-supplied path is treated as relative to that directory:
/// absolute paths, drive prefixes and `..` escapes are rejected, and
/// the canonicalised target (symlinks resolved for the existing
/// prefix) must stay inside. Sizes are capped per file, per archive
/// and per source so a hostile source cannot fill the device.
class LegadoJsFileStore {
  LegadoJsFileStore({required this.sourceKey, this.rootProvider});

  final String sourceKey;

  /// App-private cache directory (same provider as `cache.putFile`);
  /// null until path_provider resolves — file APIs then throw a
  /// readable error into JS instead of touching a guessed path.
  final String? Function()? rootProvider;

  static const int maxFileBytes = 20 * 1024 * 1024;
  static const int maxTextBytes = 10 * 1024 * 1024;
  static const int maxArchiveEntries = 2000;
  static const int maxArchiveTotalBytes = 50 * 1024 * 1024;
  static const int maxSourceTotalBytes = 100 * 1024 * 1024;

  String get _sourceDirName =>
      crypto.sha256.convert(utf8.encode(sourceKey)).toString();

  /// The source's isolated directory, created on demand.
  Directory get directory {
    final root = rootProvider?.call()?.trim() ?? '';
    if (root.isEmpty) {
      throw const LegadoJsFileException('书源文件目录尚未就绪，请稍后重试');
    }
    final dir = Directory('$root/js_files/$_sourceDirName');
    dir.createSync(recursive: true);
    return dir;
  }

  /// Normalises a caller path to a safe relative path (`/`-joined),
  /// or throws [LegadoJsFileException] on traversal/absolute input.
  static String normalizeRelativePath(String raw) {
    var text = raw.trim().replaceAll('\\', '/');
    if (text.isEmpty) {
      throw const LegadoJsFileException('文件路径为空');
    }
    if (text.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(text) ||
        text.contains('\u0000')) {
      throw const LegadoJsFileException('书源文件只能使用相对路径');
    }
    // Some sources pass back a path this store returned earlier
    // (already relative) or a `file:` URI of it; accept the latter
    // only when it still resolves inside (checked by caller).
    if (text.toLowerCase().startsWith('file://')) {
      text = text.substring('file://'.length);
      if (text.startsWith('/')) {
        throw const LegadoJsFileException('书源文件只能使用相对路径');
      }
    }
    final segments = <String>[];
    for (final segment in text.split('/')) {
      final part = segment.trim();
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        throw const LegadoJsFileException('书源文件路径不能跳出隔离目录');
      }
      segments.add(part);
    }
    if (segments.isEmpty) {
      throw const LegadoJsFileException('文件路径为空');
    }
    return segments.join('/');
  }

  /// Resolves [raw] inside the source directory, verifying the
  /// canonical path (existing prefix, symlinks resolved) stays in.
  File resolveFile(String raw) {
    final relative = normalizeRelativePath(raw);
    final base = directory;
    final target = File('${base.path}/$relative');
    _assertInside(base, target.path);
    return target;
  }

  Directory resolveDirectory(String raw) {
    final relative = normalizeRelativePath(raw);
    final base = directory;
    final target = Directory('${base.path}/$relative');
    _assertInside(base, target.path);
    return target;
  }

  void _assertInside(Directory base, String targetPath) {
    final baseCanonical = base.resolveSymbolicLinksSync();
    // Resolve symlinks for the deepest existing ancestor, then
    // re-append the not-yet-existing tail lexically.
    var existing = targetPath;
    final tail = <String>[];
    while (!FileSystemEntity.isFileSync(existing) &&
        !FileSystemEntity.isDirectorySync(existing) &&
        !Link(existing).existsSync()) {
      final slash = existing.lastIndexOf('/');
      if (slash <= 0) break;
      tail.insert(0, existing.substring(slash + 1));
      existing = existing.substring(0, slash);
    }
    String canonical;
    try {
      canonical = File(existing).resolveSymbolicLinksSync();
    } catch (_) {
      canonical = existing;
    }
    if (tail.isNotEmpty) canonical = '$canonical/${tail.join('/')}';
    if (canonical != baseCanonical &&
        !canonical.startsWith('$baseCanonical/')) {
      throw const LegadoJsFileException('书源文件路径不能跳出隔离目录');
    }
  }

  String _relativeOf(String absolutePath) {
    final base = directory.path;
    if (absolutePath.startsWith('$base/')) {
      return absolutePath.substring(base.length + 1);
    }
    return absolutePath;
  }

  int _sourceTotalBytes() {
    var total = 0;
    try {
      for (final entity in directory.listSync(recursive: true)) {
        if (entity is File) {
          try {
            total += entity.lengthSync();
          } catch (_) {}
          if (total > maxSourceTotalBytes) break;
        }
      }
    } catch (_) {}
    return total;
  }

  void _checkWriteBudget(int incomingBytes, {int replacingBytes = 0}) {
    if (incomingBytes > maxFileBytes) {
      throw const LegadoJsFileException('书源文件过大（上限 20MB）');
    }
    if (_sourceTotalBytes() - replacingBytes + incomingBytes >
        maxSourceTotalBytes) {
      throw const LegadoJsFileException('书源文件总占用已达上限（100MB）');
    }
  }

  /// `java.getFile(path)`: the relative path inside the isolation
  /// area (Legado returns a File; sources pass it back into the
  /// other file APIs, which accept this relative form).
  String getFilePath(String raw) => _relativeOf(resolveFile(raw).path);

  bool exists(String raw) {
    final file = resolveFile(raw);
    return file.existsSync() || Directory(file.path).existsSync();
  }

  /// `java.readFile(path)`: raw bytes, or null when missing.
  Uint8List? readBytes(String raw) {
    final file = resolveFile(raw);
    if (!file.existsSync()) return null;
    final length = file.lengthSync();
    if (length > maxFileBytes) {
      throw const LegadoJsFileException('书源文件过大（上限 20MB）');
    }
    return file.readAsBytesSync();
  }

  /// `java.readTxtFile(path[, charset])`: text content; charset is
  /// honoured for UTF-8/GBK families, otherwise sniffed (BOM, then
  /// strict UTF-8, then GBK) like Legado's EncodingDetect.
  String readText(String raw, [String? charset]) {
    final file = resolveFile(raw);
    if (!file.existsSync()) return '';
    if (file.lengthSync() > maxTextBytes) {
      throw const LegadoJsFileException('书源文本文件过大（上限 10MB）');
    }
    return decodeTextBytes(file.readAsBytesSync(), charset);
  }

  static String decodeTextBytes(List<int> bytes, [String? charset]) {
    final name = (charset ?? '').trim().toLowerCase();
    if (name.contains('gbk') ||
        name.contains('gb2312') ||
        name.contains('gb18030')) {
      return gbk.decode(bytes);
    }
    if (name.contains('8859') || name == 'latin1' || name == 'ascii') {
      return latin1.decode(bytes);
    }
    var data = bytes;
    if (data.length >= 3 &&
        data[0] == 0xEF &&
        data[1] == 0xBB &&
        data[2] == 0xBF) {
      data = data.sublist(3);
    }
    try {
      return utf8.decode(data);
    } on FormatException {
      // Legacy Chinese text files are usually GBK.
      try {
        return gbk.decode(data);
      } catch (_) {
        return utf8.decode(data, allowMalformed: true);
      }
    }
  }

  /// Writes [bytes] at [raw] (downloadFile/writeFile landing zone),
  /// returning the relative path.
  String writeBytes(String raw, List<int> bytes) {
    final file = resolveFile(raw);
    final replacing = file.existsSync() ? file.lengthSync() : 0;
    _checkWriteBudget(bytes.length, replacingBytes: replacing);
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: true);
    return _relativeOf(file.path);
  }

  String writeText(String raw, String text) =>
      writeBytes(raw, utf8.encode(text));

  /// `java.deleteFile(path)`: deletes a file or a whole folder
  /// inside the isolation area. Missing paths are a no-op (false).
  bool delete(String raw) {
    final file = resolveFile(raw);
    if (file.existsSync()) {
      file.deleteSync();
      return true;
    }
    final dir = Directory(file.path);
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
      return true;
    }
    return false;
  }

  /// Deterministic landing name for `java.downloadFile(url)`:
  /// `<md5(url)>.<ext>` like Legado, extension kept only when it is
  /// a short alphanumeric suffix of the URL path.
  static String downloadFileName(String url) {
    final digest = crypto.md5.convert(utf8.encode(url)).toString();
    final path = Uri.tryParse(url)?.path ?? '';
    final dot = path.lastIndexOf('.');
    var ext = '';
    if (dot >= 0 && dot < path.length - 1) {
      final candidate = path.substring(dot + 1).toLowerCase();
      if (RegExp(r'^[a-z0-9]{1,8}$').hasMatch(candidate)) ext = candidate;
    }
    return ext.isEmpty ? digest : '$digest.$ext';
  }

  /// Decodes a ZIP held in memory (downloaded bytes or a hex
  /// string, both Legado forms) with entry/count/size guards.
  /// Returns entry name → bytes for regular files only.
  static Map<String, Uint8List> decodeZipEntries(List<int> bytes) {
    if (bytes.length > maxFileBytes) {
      throw const LegadoJsFileException('压缩包过大（上限 20MB）');
    }
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: false);
    } catch (_) {
      throw const LegadoJsFileException('压缩包无法解析（只支持 ZIP）');
    }
    if (archive.length > maxArchiveEntries) {
      throw const LegadoJsFileException('压缩包文件数过多');
    }
    final out = <String, Uint8List>{};
    var total = 0;
    for (final entry in archive) {
      if (!entry.isFile) continue;
      // Reject traversal entries outright instead of sanitising
      // them into a different name than the source asked for.
      final name = entry.name.replaceAll('\\', '/');
      if (name.startsWith('/') || name.split('/').contains('..')) {
        throw const LegadoJsFileException('压缩包包含越界路径');
      }
      final content = entry.content;
      total += content.length;
      if (total > maxArchiveTotalBytes) {
        throw const LegadoJsFileException('压缩包解压后过大（上限 50MB）');
      }
      out[name] = Uint8List.fromList(content);
    }
    return out;
  }

  /// `java.getZipStringContent(urlOrHex, path)`: one entry as text.
  /// [zipBytes] is already fetched/decoded by the caller.
  static String zipEntryText(List<int> zipBytes, String entryPath) {
    final entries = decodeZipEntries(zipBytes);
    final wanted = entryPath.trim().replaceAll('\\', '/');
    final bytes =
        entries[wanted] ??
        entries.entries
            .where((e) => e.key.endsWith('/$wanted') || wanted.endsWith(e.key))
            .map((e) => e.value)
            .firstOrNull;
    if (bytes == null) return '';
    if (bytes.length > maxTextBytes) {
      throw const LegadoJsFileException('压缩包内文本过大（上限 10MB）');
    }
    return decodeTextBytes(bytes);
  }

  /// `java.unzipFile(zipPath)`: extracts into a folder named by the
  /// archive stem inside the isolation area; returns its relative
  /// path. Entry traversal is rejected before anything is written.
  String unzip(String rawZipPath) {
    final zipFile = resolveFile(rawZipPath);
    if (!zipFile.existsSync()) {
      throw const LegadoJsFileException('压缩包不存在');
    }
    if (zipFile.lengthSync() > maxFileBytes) {
      throw const LegadoJsFileException('压缩包过大（上限 20MB）');
    }
    final entries = decodeZipEntries(zipFile.readAsBytesSync());
    final stem = _relativeOf(zipFile.path)
        .replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), '');
    final outDir = resolveDirectory('${stem}_unzipped');
    var total = 0;
    for (final entry in entries.entries) {
      total += entry.value.length;
      _checkWriteBudget(entry.value.length);
      final target = File('${outDir.path}/${entry.key}');
      _assertInside(directory, target.path);
      target.parent.createSync(recursive: true);
      target.writeAsBytesSync(entry.value, flush: true);
    }
    if (total > maxArchiveTotalBytes) {
      throw const LegadoJsFileException('压缩包解压后过大（上限 50MB）');
    }
    return _relativeOf(outDir.path);
  }

  /// `java.getTxtInFolder(path)`: concatenates every `.txt` in the
  /// folder (sorted by name) and deletes the folder, as Legado does.
  String txtInFolder(String raw) {
    final dir = resolveDirectory(raw);
    if (!dir.existsSync()) return '';
    final files =
        dir
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.toLowerCase().endsWith('.txt'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    final buffer = StringBuffer();
    var total = 0;
    for (final file in files) {
      total += file.lengthSync();
      if (total > maxTextBytes) {
        throw const LegadoJsFileException('文件夹文本过大（上限 10MB）');
      }
      if (buffer.isNotEmpty) buffer.write('\n');
      buffer.write(decodeTextBytes(file.readAsBytesSync()));
    }
    dir.deleteSync(recursive: true);
    return buffer.toString();
  }
}

class LegadoJsFileException implements Exception {
  const LegadoJsFileException(this.message);
  final String message;
  @override
  String toString() => message;
}
