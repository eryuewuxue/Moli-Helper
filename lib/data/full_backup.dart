import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'database.dart';
import 'library_repository.dart';

/// Portable, complete backup.  One ZIP contains every database row,
/// every user-managed file (books, fonts, backgrounds) and external
/// EPUBs that were referenced by a SAF grant on the old device.
const fullBackupFormat = 'moli-full-backup';
const fullBackupVersion = 1;
const fullBackupDataFormat = 'moli-full-backup-data';
const _manifestName = 'manifest.json';
const _dataName = 'data.json';

/// Child-to-parent insert order. The same list reversed is the safe
/// delete order while foreign keys are enabled.
const _tables = <String>[
  'books',
  'chapters',
  'book_assets',
  'reading_progress',
  'bookmarks',
  'highlights',
  'app_settings',
];
const _managedDirs = <String>[
  'moli_books',
  'reader_backgrounds',
  'reader_fonts',
];
const _externalDir = 'external_books';

class FullBackupException implements Exception {
  const FullBackupException(this.message);
  final String message;

  @override
  String toString() => message;
}

class FullBackupSummary {
  const FullBackupSummary({
    required this.books,
    required this.chapters,
    required this.bookmarks,
    required this.highlights,
    required this.notes,
    required this.settings,
    required this.files,
    required this.bytes,
  });

  final int books;
  final int chapters;
  final int bookmarks;
  final int highlights;
  final int notes;
  final int settings;
  final int files;
  final int bytes;

  String get restoreSummary =>
      '$books 本书、$chapters 章、$bookmarks 个书签、${highlights} 条划线（$notes 条笔记）、$settings 项设置，共 $files 个文件';
}

/// Builds and restores [fullBackupFormat]. [documentsDirectory] is
/// injectable so the round-trip can be tested without Android paths.
class FullBackupService {
  FullBackupService(
    this.repository, {
    Future<Directory> Function()? documentsDirectory,
  }) : _documentsDirectory =
           documentsDirectory ?? getApplicationDocumentsDirectory;

  final LibraryRepository repository;
  final Future<Directory> Function() _documentsDirectory;
  AppDatabase get _db => repository.db;

  Future<Uint8List> exportZip() async {
    final snapshot = await _capture();
    try {
      return ZipEncoder().encodeBytes(snapshot);
    } catch (_) {
      throw const FullBackupException('无法生成备份压缩包，请检查存储空间后重试。');
    }
  }

  Future<Archive> _capture() async {
    final docs = await _documentsDirectory();
    final rows = <String, List<Map<String, Object?>>>{};
    for (final table in _tables) {
      final result = await _db.customSelect('SELECT * FROM "$table"').get();
      rows[table] = [for (final row in result) _encodeRow(row.data)];
    }

    final files = <String, Uint8List>{};
    for (final name in _managedDirs) {
      final dir = Directory(p.join(docs.path, name));
      if (!await dir.exists()) continue;
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final relative = p
            .relative(entity.path, from: dir.path)
            .replaceAll('\\', '/');
        if (relative.isEmpty ||
            relative.split('/').any((s) => s == '..' || s.isEmpty)) {
          continue;
        }
        files['files/$name/$relative'] = await entity.readAsBytes();
      }
    }

    // A lazy EPUB may live in the user's Downloads folder and only be
    // reachable through its persistable content:// grant. Copy its bytes
    // into the archive so a restore on another device is self-contained.
    final booksDir = Directory(p.join(docs.path, 'moli_books'));
    final sources = <String, String>{};
    final bookRows = rows['books']!;
    for (final row in bookRows) {
      final source = row['sourcePath'] as String?;
      if (source == null || source.isEmpty) continue;
      final id = row['id'] as String;
      final sourceName = _safeFileName(
        id,
        row['fileName'] as String? ?? 'book.epub',
      );
      String archivePath;
      if (repository.sourceAccess.isExternalReference(source)) {
        archivePath = 'files/$_externalDir/$sourceName';
        final temp = await repository.sourceAccess.copyToTemp(
          source,
          'moli_backup_$sourceName',
        );
        if (temp == null) {
          throw FullBackupException('无法读取《${row['title']}》的原文件，请检查文件授权后再导出。');
        }
        try {
          files[archivePath] = await File(temp).readAsBytes();
        } finally {
          try {
            await File(temp).delete();
          } catch (_) {}
        }
      } else {
        final original = File(source);
        if (!await original.exists()) {
          throw FullBackupException('《${row['title']}》的原文件已不在设备上，请先找回文件后再导出。');
        }
        final absolute = p.normalize(original.absolute.path);
        final booksRoot = p.normalize(booksDir.absolute.path);
        if (p.isWithin(booksRoot, absolute)) {
          archivePath =
              'files/moli_books/${p.relative(absolute, from: booksRoot).replaceAll('\\', '/')}';
        } else {
          archivePath = 'files/$_externalDir/$sourceName';
        }
        files.putIfAbsent(archivePath, () => original.readAsBytesSync());
      }
      sources[id] = archivePath;
    }

    final now = DateTime.now().toUtc();
    final data = <String, Object?>{
      'format': fullBackupDataFormat,
      'version': fullBackupVersion,
      'schemaVersion': _db.schemaVersion,
      'createdAt': now.toIso8601String(),
      'tables': rows,
      'sourceFiles': sources,
    };
    final dataBytes = Uint8List.fromList(utf8.encode(jsonEncode(data)));
    final manifest = <String, Object?>{
      'format': fullBackupFormat,
      'version': fullBackupVersion,
      'createdAt': now.toIso8601String(),
      'schemaVersion': _db.schemaVersion,
      'checksum': sha256.convert(dataBytes).toString(),
    };
    final archive = Archive();
    archive.addFile(
      ArchiveFile.bytes(_manifestName, utf8.encode(jsonEncode(manifest))),
    );
    archive.addFile(ArchiveFile.bytes(_dataName, dataBytes));
    final keys = files.keys.toList()..sort();
    for (final name in keys) {
      archive.addFile(ArchiveFile.bytes(name, files[name]!));
    }
    return archive;
  }

  Future<FullBackupSummary> restoreZip(Uint8List zipBytes) async {
    if (zipBytes.isEmpty) throw const FullBackupException('备份文件为空。');
    final entries = <String, Uint8List>{};
    try {
      final archive = ZipDecoder().decodeBytes(zipBytes, verify: true);
      var totalBytes = 0;
      for (final file in archive.files) {
        if (file.isDirectory) continue;
        final name = file.name.replaceAll('\\', '/');
        if (name.isEmpty ||
            name.startsWith('/') ||
            name.contains('\u0000') ||
            name
                .split('/')
                .any((part) => part.isEmpty || part == '..' || part == '.')) {
          throw const FullBackupException('备份文件包含不安全的路径。');
        }
        if (entries.containsKey(name)) {
          throw const FullBackupException('备份文件包含重复条目。');
        }
        totalBytes += file.size;
        if (archive.files.length > 20000 ||
            totalBytes > 3 * 1024 * 1024 * 1024) {
          throw const FullBackupException('备份文件过大或条目过多，已停止恢复。');
        }
        entries[name] = file.content;
      }
    } on FullBackupException {
      rethrow;
    } catch (_) {
      throw const FullBackupException('备份压缩包已损坏，未修改现有数据。');
    }

    final manifestBytes = entries[_manifestName];
    final dataBytes = entries[_dataName];
    if (manifestBytes == null || dataBytes == null) {
      throw const FullBackupException('这不是完整的茉莉备份。');
    }
    Map<String, dynamic> manifest;
    Map<String, dynamic> data;
    try {
      manifest = jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>;
      data = jsonDecode(utf8.decode(dataBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw const FullBackupException('备份内容无法读取，未修改现有数据。');
    }
    if (manifest['format'] != fullBackupFormat ||
        manifest['version'] != fullBackupVersion ||
        data['format'] != fullBackupDataFormat ||
        data['version'] != fullBackupVersion) {
      throw const FullBackupException('备份格式不受支持，请升级茉莉后再试。');
    }
    if (manifest['checksum'] != sha256.convert(dataBytes).toString()) {
      throw const FullBackupException('备份校验失败，文件可能已损坏，未修改现有数据。');
    }
    final schema = data['schemaVersion'];
    if (schema is! int || schema > _db.schemaVersion) {
      throw const FullBackupException('备份来自更新版本的茉莉，请升级后再恢复。');
    }

    final rawTables = data['tables'];
    if (rawTables is! Map<String, dynamic>) {
      throw const FullBackupException('备份数据不完整。');
    }
    final tables = <String, List<Map<String, dynamic>>>{};
    for (final table in _tables) {
      final value = rawTables[table];
      if (value is! List) throw const FullBackupException('备份数据不完整。');
      tables[table] = [
        for (final row in value)
          if (row is Map)
            _decodeRow(Map<String, dynamic>.from(row))
          else
            throw const FullBackupException('备份数据格式错误。'),
      ];
    }
    if (tables['books']!.length > 10000 ||
        tables['chapters']!.length > 200000) {
      throw const FullBackupException('备份中的书籍数量超出限制。');
    }

    final expectedColumns = <String, List<String>>{};
    for (final table in _tables) {
      final info = await _db.customSelect('PRAGMA table_info("$table")').get();
      final columns = [for (final row in info) row.data['name'] as String];
      expectedColumns[table] = columns;
      final expected = columns.toSet();
      for (final row in tables[table]!) {
        if (row.length != expected.length ||
            !row.keys.toSet().containsAll(expected)) {
          throw const FullBackupException('备份的字段与当前版本不匹配，未修改现有数据。');
        }
      }
    }

    final rawSources = data['sourceFiles'];
    if (rawSources is! Map) throw const FullBackupException('备份的原书清单已损坏。');
    final sources = <String, String>{};
    for (final entry in rawSources.entries) {
      if (entry.key is! String || entry.value is! String) {
        throw const FullBackupException('备份的原书清单已损坏。');
      }
      sources[entry.key as String] = entry.value as String;
    }
    final bookIds = {for (final row in tables['books']!) row['id'] as String};
    if (sources.keys.any((id) => !bookIds.contains(id))) {
      throw const FullBackupException('备份的原书清单与书籍不匹配。');
    }
    for (final row in tables['books']!) {
      final id = row['id'] as String;
      final sourcePath = row['sourcePath'];
      final archivePath = sources[id];
      if (sourcePath is String && sourcePath.isNotEmpty) {
        if (archivePath == null ||
            !(archivePath.startsWith('files/moli_books/') ||
                archivePath.startsWith('files/$_externalDir/')) ||
            entries[archivePath] == null) {
          throw const FullBackupException('备份缺少书籍原文件，未修改现有数据。');
        }
      } else if (archivePath != null) {
        throw const FullBackupException('备份的原书清单与书籍不匹配。');
      }
    }

    final docs = await _documentsDirectory();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final staging = Directory(p.join(docs.path, '.moli_restore_new_$stamp'));
    final oldRoot = Directory(p.join(docs.path, '.moli_restore_old_$stamp'));
    final movedOld = <String>[];
    final movedNew = <String>[];
    try {
      await staging.create(recursive: true);
      for (final dir in _managedDirs) {
        await Directory(p.join(staging.path, dir)).create(recursive: true);
      }
      for (final entry in entries.entries) {
        if (entry.key == _manifestName || entry.key == _dataName) continue;
        if (!entry.key.startsWith('files/')) continue;
        final parts = entry.key.substring('files/'.length).split('/');
        if (parts.length < 2 ||
            !(_managedDirs.contains(parts.first) ||
                parts.first == _externalDir)) {
          throw const FullBackupException('备份包含未知文件，未修改现有数据。');
        }
        final destination = File(p.joinAll([staging.path, ...parts]));
        await destination.parent.create(recursive: true);
        await destination.writeAsBytes(entry.value, flush: true);
      }

      final restoredDocs = p.normalize(docs.absolute.path);
      for (final row in tables['books']!) {
        final id = row['id'] as String;
        final archivePath = sources[id];
        if (archivePath == null) continue;
        String relative;
        if (archivePath.startsWith('files/moli_books/')) {
          relative = archivePath.substring('files/moli_books/'.length);
        } else {
          relative = _safeFileName(
            id,
            row['fileName'] as String? ?? 'book.epub',
          );
          final from = File(
            p.joinAll([staging.path, ...archivePath.split('/')]),
          );
          final to = File(p.join(staging.path, 'moli_books', relative));
          await to.parent.create(recursive: true);
          await from.rename(to.path);
        }
        row['sourcePath'] = p.joinAll([
          restoredDocs,
          'moli_books',
          ...relative.split('/'),
        ]);
      }

      await oldRoot.create(recursive: true);
      for (final dir in _managedDirs) {
        final current = Directory(p.join(docs.path, dir));
        if (await current.exists()) {
          await current.rename(p.join(oldRoot.path, dir));
          movedOld.add(dir);
        }
      }
      for (final dir in _managedDirs) {
        final staged = Directory(p.join(staging.path, dir));
        await staged.rename(p.join(docs.path, dir));
        movedNew.add(dir);
      }

      await _db.transaction(() async {
        for (final table in _tables.reversed) {
          await _db.customStatement('DELETE FROM "$table"');
        }
        for (final table in _tables) {
          final columns = expectedColumns[table]!;
          final sql =
              'INSERT INTO "$table" (${columns.map((c) => '"$c"').join(',')}) '
              'VALUES (${List.filled(columns.length, '?').join(',')})';
          for (final row in tables[table]!) {
            await _db.customStatement(sql, [
              for (final col in columns) row[col],
            ]);
          }
        }
        final violations = await _db
            .customSelect('PRAGMA foreign_key_check')
            .get();
        if (violations.isNotEmpty) {
          throw const FullBackupException('备份数据校验失败，现有数据未改变。');
        }
      });

      final summary = _summary(tables, sources.length);
      return FullBackupSummary(
        books: summary.books,
        chapters: summary.chapters,
        bookmarks: summary.bookmarks,
        highlights: summary.highlights,
        notes: summary.notes,
        settings: summary.settings,
        files: summary.files,
        bytes: zipBytes.length,
      );
    } catch (error) {
      // DB transaction rolled itself back. Put the old files back before
      // surfacing the error so a failed restore never leaves a half state.
      for (final dir in movedNew.reversed) {
        final current = Directory(p.join(docs.path, dir));
        if (await current.exists()) {
          try {
            await current.rename(p.join(staging.path, dir));
          } catch (_) {}
        }
      }
      for (final dir in movedOld.reversed) {
        final old = Directory(p.join(oldRoot.path, dir));
        if (await old.exists()) {
          try {
            await old.rename(p.join(docs.path, dir));
          } catch (_) {}
        }
      }
      if (error is FullBackupException) rethrow;
      throw const FullBackupException('恢复失败，现有数据未改变，请确认备份文件完整后重试。');
    } finally {
      try {
        if (await staging.exists()) await staging.delete(recursive: true);
      } catch (_) {}
      try {
        if (await oldRoot.exists()) await oldRoot.delete(recursive: true);
      } catch (_) {}
    }
  }

  FullBackupSummary _summary(
    Map<String, List<Map<String, dynamic>>> tables,
    int externalCount,
  ) {
    final highlights = tables['highlights']!;
    final notes = highlights.where((row) {
      final note = row['note'];
      return note is String && note.trim().isNotEmpty;
    }).length;
    return FullBackupSummary(
      books: tables['books']!.length,
      chapters: tables['chapters']!.length,
      bookmarks: tables['bookmarks']!.length,
      highlights: highlights.length,
      notes: notes,
      settings: tables['app_settings']!.length,
      files: externalCount,
      bytes: 0,
    );
  }
}

Map<String, Object?> _encodeRow(Map<String, Object?> data) => {
  for (final entry in data.entries)
    entry.key: entry.value is Uint8List
        ? {'__moli_bytes__': base64Encode(entry.value as Uint8List)}
        : entry.value,
};

Map<String, dynamic> _decodeRow(Map<String, dynamic> row) => {
  for (final entry in row.entries)
    entry.key:
        entry.value is Map && (entry.value as Map)['__moli_bytes__'] is String
        ? base64Decode((entry.value as Map)['__moli_bytes__'] as String)
        : entry.value,
};

String _safeFileName(String id, String originalName) {
  final safeId = id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  var extension = p.extension(originalName).toLowerCase();
  if (extension.isEmpty || extension.length > 12 || extension.contains('..')) {
    extension = '.epub';
  }
  return '$safeId$extension';
}
