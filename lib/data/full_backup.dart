import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'backup.dart' show isLegacySourceSettingKey;
import 'database.dart';
import 'library_repository.dart';

/// Portable, complete backup.  One ZIP contains every database row,
/// every user-managed file (books, fonts, backgrounds) and external
/// EPUBs that were referenced by a SAF grant on the old device.
///
/// Memory / threading model (backup freeze-and-crash fix):
/// the previous implementation loaded every managed file into a
/// `Map<String, Uint8List>`, built the whole `data.json` as one
/// in-memory string, held the finished ZIP as bytes, and ran
/// `ZipEncoder().encodeBytes` synchronously on the UI isolate;
/// restore symmetrically read the whole ZIP into RAM and
/// decompressed every entry into a map *before* the size limits
/// were checked. With a library of a few hundred MB that meant
/// peak memory of several times the library size plus a frozen UI
/// for the whole deflate/inflate — Android then killed the process
/// (OOM/ANR), which looked like "backup freezes then crashes".
///
/// Now: export collects only file paths/sizes, streams `data.json`
/// to a temp file row by row (chunked SHA-256), and compresses
/// file-to-file in a background isolate. Restore reads only the
/// ZIP central directory first, enforces entry/size limits before
/// any decompression, decodes `data.json` in a background isolate,
/// and extracts book files straight to the staging directory in a
/// background isolate. Peak memory no longer scales with the size
/// of the book files. The on-disk ZIP format is unchanged, so old
/// backups still restore and new backups restore on old builds.
const fullBackupFormat = 'moli-full-backup';
const fullBackupVersion = 1;
const fullBackupDataFormat = 'moli-full-backup-data';
const _manifestName = 'manifest.json';
const _dataName = 'data.json';
const _restoreJournalName = '.moli_restore_journal.json';
const _restoreMarkerKey = '__moli_restore_committed__';

/// Restore-side safety limits, checked from the ZIP central
/// directory before anything is decompressed. Exceeding one is a
/// clean, reported failure instead of an out-of-memory kill.
const fullBackupMaxEntries = 20000;
const fullBackupMaxTotalUncompressedBytes = 3 * 1024 * 1024 * 1024;
const fullBackupMaxDataBytes = 512 * 1024 * 1024;
const fullBackupMaxManifestBytes = 1024 * 1024;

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

/// Progress of a backup export/restore. [total] is 0 when the total
/// work is not known yet (indeterminate); otherwise [done]/[total]
/// are bytes or rows depending on [stage].
class FullBackupProgress {
  const FullBackupProgress(this.stage, this.done, this.total);

  final String stage;
  final int done;
  final int total;

  double? get fraction =>
      total <= 0 ? null : (done / total).clamp(0.0, 1.0).toDouble();
}

typedef FullBackupProgressCallback = void Function(FullBackupProgress);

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
      '$books 本书、$chapters 章、$bookmarks 个书签、$highlights 条划线（$notes 条笔记）、$settings 项设置，共 $files 个文件';
}

/// Builds and restores [fullBackupFormat]. [documentsDirectory] is
/// injectable so the round-trip can be tested without Android paths.
/// The limit overrides exist so tests can exercise the size guards
/// without creating multi-GB fixtures.
class FullBackupService {
  FullBackupService(
    this.repository, {
    Future<Directory> Function()? documentsDirectory,
    this.maxEntries = fullBackupMaxEntries,
    this.maxTotalUncompressedBytes = fullBackupMaxTotalUncompressedBytes,
    this.maxDataBytes = fullBackupMaxDataBytes,
  }) : _documentsDirectory =
           documentsDirectory ?? getApplicationDocumentsDirectory;

  final LibraryRepository repository;
  final Future<Directory> Function() _documentsDirectory;
  final int maxEntries;
  final int maxTotalUncompressedBytes;
  final int maxDataBytes;
  AppDatabase get _db => repository.db;

  void _report(
    FullBackupProgressCallback? onProgress,
    String stage,
    int done,
    int total,
  ) {
    if (onProgress == null) return;
    try {
      onProgress(FullBackupProgress(stage, done, total));
    } catch (_) {
      // A broken progress listener must never fail the backup.
    }
  }

  /// In-memory export kept for callers/tests that need bytes. The
  /// ZIP is still built file-to-file off the UI isolate; only the
  /// final read brings it into RAM, so prefer [exportZipToFile]
  /// for anything user-facing.
  Future<Uint8List> exportZip({FullBackupProgressCallback? onProgress}) async {
    final docs = await _documentsDirectory();
    final temp = File(
      p.join(
        docs.path,
        '.moli_export_bytes_${DateTime.now().microsecondsSinceEpoch}.zip',
      ),
    );
    try {
      await exportZipToFile(destination: temp, onProgress: onProgress);
      return await temp.readAsBytes();
    } finally {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {}
    }
  }

  /// Streams a complete backup to [destination] (or a fresh file
  /// under the documents directory) and returns it. The caller owns
  /// the returned file. On failure no partial file is left at the
  /// destination and a [FullBackupException] with a user-facing
  /// message is thrown — raw IO errors never escape.
  Future<File> exportZipToFile({
    File? destination,
    FullBackupProgressCallback? onProgress,
  }) async {
    // A killed restore must be settled before its database/files are read.
    await recoverInterruptedRestore();
    final docs = await _documentsDirectory();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final workDir = Directory(p.join(docs.path, '.moli_export_$stamp'));
    final dest =
        destination ?? File(p.join(docs.path, 'moli-full-backup-$stamp.zip'));
    final partial = File('${dest.path}.partial-$stamp');
    final tempFiles = <File>[];
    try {
      await workDir.create(recursive: true);
      _report(onProgress, '正在整理备份数据', 0, 0);

      // Books first: online (book-source) books are stripped, and
      // their ids decide which child rows may travel.
      final bookRows = <Map<String, Object?>>[
        for (final row in await _db.customSelect('SELECT * FROM "books"').get())
          _encodeRow(row.data),
      ];
      final onlineIds = <String>{
        for (final row in bookRows)
          if (row['format'] == 'online' && row['id'] is String)
            row['id'] as String,
      };
      bookRows.removeWhere((row) => onlineIds.contains(row['id']));

      // Collect file paths + sizes only; bytes are never read here.
      final files = <String, File>{};
      final sizes = <String, int>{};
      var listed = 0;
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
          final archivePath = 'files/$name/$relative';
          files[archivePath] = entity;
          sizes[archivePath] = await entity.length();
          if (++listed % 200 == 0) {
            await Future<void>.delayed(Duration.zero);
          }
        }
      }

      // A lazy EPUB may live in the user's Downloads folder and only be
      // reachable through its persistable content:// grant. Copy it to
      // a temp file so the archive is self-contained; the temp file
      // is zipped from disk and deleted afterwards.
      final booksDir = Directory(p.join(docs.path, 'moli_books'));
      final sources = <String, String>{};
      for (final row in bookRows) {
        // Row map keys come straight from SQLite; they are snake_case.
        final source = row['source_path'] as String?;
        if (source == null || source.isEmpty) continue;
        final id = row['id'] as String;
        final sourceName = _safeFileName(
          id,
          row['file_name'] as String? ?? 'book.epub',
        );
        String archivePath;
        if (repository.sourceAccess.isExternalReference(source)) {
          archivePath = 'files/$_externalDir/$sourceName';
          if (!files.containsKey(archivePath)) {
            final temp = await repository.sourceAccess.copyToTemp(
              source,
              'moli_backup_$sourceName',
            );
            if (temp == null) {
              throw FullBackupException(
                '无法读取《${row['title']}》的原文件，请检查文件授权后再导出。',
              );
            }
            final tempFile = File(temp);
            tempFiles.add(tempFile);
            files[archivePath] = tempFile;
            sizes[archivePath] = await tempFile.length();
          }
        } else {
          final original = File(source);
          if (!await original.exists()) {
            throw FullBackupException(
              '《${row['title']}》的原文件已不在设备上，请先找回文件后再导出。',
            );
          }
          final absolute = p.normalize(original.absolute.path);
          final booksRoot = p.normalize(booksDir.absolute.path);
          if (p.isWithin(booksRoot, absolute)) {
            archivePath =
                'files/moli_books/${p.relative(absolute, from: booksRoot).replaceAll('\\', '/')}';
          } else {
            archivePath = 'files/$_externalDir/$sourceName';
          }
          if (!files.containsKey(archivePath)) {
            files[archivePath] = original;
            sizes[archivePath] = await original.length();
          }
        }
        sources[id] = archivePath;
      }

      final now = DateTime.now().toUtc();
      final dataFile = File(p.join(workDir.path, _dataName));
      final checksum = await _writeDataJson(
        dataFile,
        bookRows: bookRows,
        onlineIds: onlineIds,
        sources: sources,
        createdAt: now,
        onProgress: onProgress,
      );
      final manifestFile = File(p.join(workDir.path, _manifestName));
      await manifestFile.writeAsString(
        jsonEncode(<String, Object?>{
          'format': fullBackupFormat,
          'version': fullBackupVersion,
          'createdAt': now.toIso8601String(),
          'schemaVersion': _db.schemaVersion,
          'checksum': checksum,
        }),
        flush: true,
      );

      final entries = <_ZipEntrySource>[
        _ZipEntrySource(
          _manifestName,
          manifestFile.path,
          await manifestFile.length(),
        ),
        _ZipEntrySource(_dataName, dataFile.path, await dataFile.length()),
        for (final name in files.keys.toList()..sort())
          _ZipEntrySource(name, files[name]!.path, sizes[name] ?? 0),
      ];
      final totalBytes = entries.fold<int>(0, (sum, e) => sum + e.size);
      _report(onProgress, '正在压缩备份', 0, totalBytes);
      await _zipEntries(
        entries,
        partial.path,
        onBytesDone: (done) => _report(onProgress, '正在压缩备份', done, totalBytes),
      );
      if (await dest.exists()) await dest.delete();
      await partial.rename(dest.path);
      _report(onProgress, '备份完成', totalBytes, totalBytes);
      return dest;
    } on FullBackupException {
      await _deleteQuietly(partial);
      rethrow;
    } catch (_) {
      await _deleteQuietly(partial);
      throw const FullBackupException('无法生成备份压缩包，请检查存储空间后重试。');
    } finally {
      for (final temp in tempFiles) {
        await _deleteQuietly(temp);
      }
      try {
        if (await workDir.exists()) await workDir.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// Streams `data.json` to [dataFile] one row at a time and
  /// returns its SHA-256. Only one table's rows are in memory at
  /// once, and the JSON text itself is never materialised whole.
  Future<String> _writeDataJson(
    File dataFile, {
    required List<Map<String, Object?>> bookRows,
    required Set<String> onlineIds,
    required Map<String, String> sources,
    required DateTime createdAt,
    FullBackupProgressCallback? onProgress,
  }) async {
    final sink = dataFile.openWrite();
    Digest? digest;
    final hashInput = sha256.startChunkedConversion(
      ChunkedConversionSink<Digest>.withCallback(
        (digests) => digest = digests.single,
      ),
    );
    void write(String chunk) {
      final bytes = utf8.encode(chunk);
      sink.add(bytes);
      hashInput.add(bytes);
    }

    var rowsWritten = 0;
    Future<void> writeRows(
      String table,
      Iterable<Map<String, Object?>> rows,
    ) async {
      write('${jsonEncode(table)}:[');
      var first = true;
      for (final row in rows) {
        if (!first) write(',');
        first = false;
        write(jsonEncode(row));
        if (++rowsWritten % 500 == 0) {
          _report(onProgress, '正在整理备份数据', rowsWritten, 0);
          await sink.flush();
          await Future<void>.delayed(Duration.zero);
        }
      }
      write(']');
    }

    try {
      write(
        '{"format":${jsonEncode(fullBackupDataFormat)},'
        '"version":$fullBackupVersion,'
        '"schemaVersion":${_db.schemaVersion},'
        '"createdAt":${jsonEncode(createdAt.toIso8601String())},'
        '"tables":{',
      );
      var firstTable = true;
      for (final table in _tables) {
        if (!firstTable) write(',');
        firstTable = false;
        if (table == 'books') {
          await writeRows(table, bookRows);
          continue;
        }
        final result = await _db.customSelect('SELECT * FROM "$table"').get();
        await writeRows(table, [
          for (final row in result)
            if (_keepExportRow(table, row.data, onlineIds))
              _encodeRow(row.data),
        ]);
      }
      write('},"sourceFiles":${jsonEncode(sources)}}');
      await sink.flush();
    } finally {
      await sink.close();
      hashInput.close();
    }
    return digest.toString();
  }

  bool _keepExportRow(
    String table,
    Map<String, Object?> row,
    Set<String> onlineIds,
  ) {
    if (table == 'app_settings') {
      final key = row['key'];
      if (key == _restoreMarkerKey) return false;
      if (key is String && isLegacySourceSettingKey(key)) return false;
      return true;
    }
    return !onlineIds.contains(row['book_id']);
  }

  /// In-memory restore kept for callers/tests that already hold the
  /// bytes. Prefer [restoreZipFile] for anything user-facing.
  Future<FullBackupSummary> restoreZip(
    Uint8List zipBytes, {
    FullBackupProgressCallback? onProgress,
  }) async {
    if (zipBytes.isEmpty) throw const FullBackupException('备份文件为空。');
    final docs = await _documentsDirectory();
    final temp = File(
      p.join(
        docs.path,
        '.moli_restore_bytes_${DateTime.now().microsecondsSinceEpoch}.zip',
      ),
    );
    try {
      await temp.writeAsBytes(zipBytes, flush: true);
      return await restoreZipFile(temp, onProgress: onProgress);
    } finally {
      await _deleteQuietly(temp);
    }
  }

  /// Restores a complete backup from [zipFile] without loading the
  /// archive or its book files into memory. Any failure before the
  /// commit point leaves existing data untouched and throws a
  /// [FullBackupException] with a user-facing message.
  Future<FullBackupSummary> restoreZipFile(
    File zipFile, {
    FullBackupProgressCallback? onProgress,
  }) async {
    final int zipBytes;
    try {
      zipBytes = await zipFile.length();
    } catch (_) {
      throw const FullBackupException('备份文件无法读取，未修改现有数据。');
    }
    if (zipBytes == 0) throw const FullBackupException('备份文件为空。');
    final docs = await _documentsDirectory();
    await _recoverJournal(docs);
    _report(onProgress, '正在读取备份', 0, 0);

    // Central directory + manifest/data decode run in a background
    // isolate; the size limits are enforced there from directory
    // metadata before manifest/data are decompressed, and re-checked
    // here before anything else happens.
    final inspected = await _inspectBackup(
      zipFile.path,
      schemaVersion: _db.schemaVersion,
      maxEntries: maxEntries,
      maxTotalUncompressedBytes: maxTotalUncompressedBytes,
      maxDataBytes: maxDataBytes,
    );
    final error = inspected['error'];
    if (error is String) throw FullBackupException(error);
    final entryNames = <String>{};
    var totalBytes = 0;
    final fileEntries = <_ZipEntrySource>[];
    for (final raw in (inspected['entries'] as List).cast<List<Object?>>()) {
      final name = raw[0] as String;
      final size = raw[1] as int;
      final isDirectory = raw[2] as bool;
      if (isDirectory) continue;
      if (name.isEmpty ||
          name.startsWith('/') ||
          name.contains('\u0000') ||
          name
              .split('/')
              .any((part) => part.isEmpty || part == '..' || part == '.')) {
        throw const FullBackupException('备份文件包含不安全的路径。');
      }
      if (!entryNames.add(name)) {
        throw const FullBackupException('备份文件包含重复条目。');
      }
      totalBytes += size;
      if (entryNames.length > maxEntries ||
          totalBytes > maxTotalUncompressedBytes) {
        throw const FullBackupException('备份文件过大或条目过多，已停止恢复。');
      }
      if (name.startsWith('files/')) {
        fileEntries.add(_ZipEntrySource(name, '', size));
      }
    }
    if (!entryNames.contains(_manifestName) ||
        !entryNames.contains(_dataName)) {
      throw const FullBackupException('这不是完整的茉莉备份。');
    }

    final tables = (inspected['tables'] as Map).map(
      (key, value) => MapEntry(
        key as String,
        (value as List)
            .map((row) => (row as Map).cast<String, dynamic>())
            .toList(),
      ),
    );
    // Old full backups may contain online (book-source) books and
    // source-only settings. Drop them silently before validation:
    // their source_path is a remote URL with no file in the archive,
    // and they must not be resurrected onto the shelf. Local books
    // restore exactly as before.
    _stripBookSourceRows(tables);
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
      var checked = 0;
      for (final row in tables[table]!) {
        if (row.length != expected.length ||
            !row.keys.toSet().containsAll(expected)) {
          throw const FullBackupException('备份的字段与当前版本不匹配，未修改现有数据。');
        }
        if (++checked % 5000 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }
    }

    final sources = (inspected['sources'] as Map).cast<String, String>();
    final bookIds = {for (final row in tables['books']!) row['id'] as String};
    // Entries for stripped online books are expected in old backups;
    // entries for books that were never listed still mean corruption.
    final rawBookIds = (inspected['rawBookIds'] as List).cast<String>().toSet();
    if (sources.keys.any((id) => !rawBookIds.contains(id))) {
      throw const FullBackupException('备份的原书清单与书籍不匹配。');
    }
    sources.removeWhere((id, _) => !bookIds.contains(id));
    for (final row in tables['books']!) {
      final id = row['id'] as String;
      final sourcePath = row['source_path'];
      final archivePath = sources[id];
      if (sourcePath is String && sourcePath.isNotEmpty) {
        if (archivePath == null ||
            !(archivePath.startsWith('files/moli_books/') ||
                archivePath.startsWith('files/$_externalDir/')) ||
            !entryNames.contains(archivePath)) {
          throw const FullBackupException('备份缺少书籍原文件，未修改现有数据。');
        }
      } else if (archivePath != null) {
        throw const FullBackupException('备份的原书清单与书籍不匹配。');
      }
    }
    // Validate every file entry's destination before extracting any.
    for (final entry in fileEntries) {
      final parts = entry.name.substring('files/'.length).split('/');
      if (parts.length < 2 ||
          !(_managedDirs.contains(parts.first) ||
              parts.first == _externalDir)) {
        throw const FullBackupException('备份包含未知文件，未修改现有数据。');
      }
    }

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final staging = Directory(p.join(docs.path, '.moli_restore_new_$stamp'));
    final oldRoot = Directory(p.join(docs.path, '.moli_restore_old_$stamp'));
    final journal = File(p.join(docs.path, _restoreJournalName));
    final token =
        stamp.toRadixString(16) +
        Random.secure().nextInt(0x7fffffff).toRadixString(16);
    var journalWritten = false;
    var committed = false;
    try {
      await staging.create(recursive: true);
      for (final dir in _managedDirs) {
        await Directory(p.join(staging.path, dir)).create(recursive: true);
      }
      final extractTotal = fileEntries.fold<int>(0, (s, e) => s + e.size);
      _report(onProgress, '正在解压备份文件', 0, extractTotal);
      await _extractEntries(
        zipFile.path,
        staging.path,
        fileEntries,
        onBytesDone: (done) =>
            _report(onProgress, '正在解压备份文件', done, extractTotal),
      );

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
            row['file_name'] as String? ?? 'book.epub',
          );
          final from = File(
            p.joinAll([staging.path, ...archivePath.split('/')]),
          );
          final to = File(p.join(staging.path, 'moli_books', relative));
          await to.parent.create(recursive: true);
          await from.rename(to.path);
        }
        row['source_path'] = p.joinAll([
          restoredDocs,
          'moli_books',
          ...relative.split('/'),
        ]);
      }

      await oldRoot.create(recursive: true);
      final backedUp = <String>[];
      for (final dir in _managedDirs) {
        if (await Directory(p.join(docs.path, dir)).exists()) {
          backedUp.add(dir);
        }
      }
      // Written before the first rename. If the process dies during the
      // swap, the next launch uses this journal to finish or undo it.
      await _writeRestoreJournal(
        docs,
        stamp: stamp,
        token: token,
        backedUp: backedUp,
      );
      journalWritten = true;
      for (final dir in _managedDirs) {
        final current = Directory(p.join(docs.path, dir));
        if (await current.exists()) {
          await current.rename(p.join(oldRoot.path, dir));
        }
      }
      for (final dir in _managedDirs) {
        final staged = Directory(p.join(staging.path, dir));
        await staged.rename(p.join(docs.path, dir));
      }

      final totalRows = tables.values.fold<int>(
        0,
        (s, rows) => s + rows.length,
      );
      var insertedRows = 0;
      _report(onProgress, '正在写入书库', 0, totalRows);
      await _db.transaction(() async {
        for (final table in _tables.reversed) {
          await _db.customStatement('DELETE FROM "$table"');
        }
        for (final table in _tables) {
          final columns = expectedColumns[table]!;
          final rows = tables[table]!;
          // Multi-row INSERTs: one awaited statement per row made a
          // large restore crawl (and look hung). 900 bound variables
          // per statement stays under SQLite's oldest limit (999).
          final rowsPerChunk = max(1, 900 ~/ columns.length);
          final placeholders =
              '(${List.filled(columns.length, '?').join(',')})';
          for (var start = 0; start < rows.length; start += rowsPerChunk) {
            final chunk = rows.sublist(
              start,
              min(start + rowsPerChunk, rows.length),
            );
            await _db.customStatement(
              'INSERT INTO "$table" (${columns.map((c) => '"$c"').join(',')}) '
              'VALUES ${List.filled(chunk.length, placeholders).join(',')}',
              [
                for (final row in chunk)
                  for (final col in columns) row[col],
              ],
            );
            insertedRows += chunk.length;
            _report(onProgress, '正在写入书库', insertedRows, totalRows);
            await Future<void>.delayed(Duration.zero);
          }
        }
        // This marker commits together with the restored rows. Recovery
        // uses it to distinguish a committed restore from a rolled-back one.
        await _db.customStatement(
          'INSERT OR REPLACE INTO app_settings ("key", "value") VALUES (?, ?)',
          [_restoreMarkerKey, token],
        );
        final violations = await _db
            .customSelect('PRAGMA foreign_key_check')
            .get();
        if (violations.isNotEmpty) {
          throw const FullBackupException('备份数据校验失败，现有数据未改变。');
        }
      });
      committed = true;
      try {
        await _finishCommittedRestore(docs, journal);
      } catch (_) {
        // The database and new files are both committed. Leave the journal
        // in place so the next launch can retry deleting the old snapshot.
      }
      _report(onProgress, '恢复完成', totalRows, totalRows);

      final summary = _summary(tables, sources.length);
      return FullBackupSummary(
        books: summary.books,
        chapters: summary.chapters,
        bookmarks: summary.bookmarks,
        highlights: summary.highlights,
        notes: summary.notes,
        settings: summary.settings,
        files: summary.files,
        bytes: zipBytes,
      );
    } catch (error) {
      if (committed) rethrow;
      if (journalWritten) {
        try {
          // The SQLite transaction rolled back, so absence of the commit
          // marker tells recovery to put every original directory back.
          await _recoverJournal(docs);
        } catch (_) {
          // Never delete oldRoot here: it is now the only copy of the
          // pre-restore library. Recovery will try again on next launch.
          throw FullBackupException(
            '恢复失败，且自动回滚未完成。原文件仍保存在 ${oldRoot.path}，'
            '恢复日志为 ${journal.path}；请勿清理应用数据，重新启动应用会再次尝试恢复。',
          );
        }
      } else {
        // No rename happened before the journal was durable.
        try {
          if (await staging.exists()) await staging.delete(recursive: true);
        } catch (_) {}
        try {
          if (await oldRoot.exists()) await oldRoot.delete(recursive: true);
        } catch (_) {}
      }
      if (error is FullBackupException) rethrow;
      throw const FullBackupException('恢复失败，现有数据未改变，请确认备份文件完整后重试。');
    }
  }

  /// Repairs an interrupted restore after process death. Safe to call on
  /// every launch and before any export/restore.
  Future<void> recoverInterruptedRestore() async {
    final docs = await _documentsDirectory();
    await _recoverJournal(docs);
  }

  Future<void> _writeRestoreJournal(
    Directory docs, {
    required int stamp,
    required String token,
    required List<String> backedUp,
  }) async {
    final journal = File(p.join(docs.path, _restoreJournalName));
    if (await journal.exists()) {
      throw const FullBackupException('检测到尚未完成的恢复操作，请重新启动应用后再试。');
    }
    final temporary = File('${journal.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'version': 1,
        'stamp': stamp,
        'token': token,
        'backedUp': backedUp,
      }),
      flush: true,
    );
    await temporary.rename(journal.path);
  }

  Future<bool> _restoreCommitMarkerExists(String token) async {
    if (!RegExp(r'^[0-9a-f]{1,32}$').hasMatch(token)) return false;
    final rows = await _db
        .customSelect(
          'SELECT "value" FROM app_settings WHERE "key" = \'$_restoreMarkerKey\' LIMIT 1',
        )
        .get();
    return rows.length == 1 &&
        rows.first.data['value'] is String &&
        rows.first.data['value'] == token;
  }

  Future<void> _clearRestoreCommitMarker() async {
    await _db.customStatement('DELETE FROM app_settings WHERE "key" = ?', [
      _restoreMarkerKey,
    ]);
  }

  Future<void> _recoverJournal(Directory docs) async {
    final journal = File(p.join(docs.path, _restoreJournalName));
    if (!await journal.exists()) {
      // A crash after journal deletion can leave only the internal marker.
      // It is never part of the user's settings.
      try {
        await _clearRestoreCommitMarker();
      } catch (_) {}
      return;
    }
    Map<String, dynamic> parsed;
    try {
      parsed = jsonDecode(await journal.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      throw const FullBackupException('恢复日志已损坏，无法确认现有文件是否完整；请勿清理应用数据。');
    }
    final stamp = parsed['stamp'];
    final token = parsed['token'];
    final rawBackedUp = parsed['backedUp'];
    if (parsed['version'] != 1 ||
        stamp is! int ||
        stamp < 0 ||
        token is! String ||
        rawBackedUp is! List ||
        rawBackedUp.any((v) => v is! String || !_managedDirs.contains(v))) {
      throw const FullBackupException('恢复日志格式不正确，无法安全恢复；请勿清理应用数据。');
    }
    final backedUp = rawBackedUp.cast<String>().toSet();
    final staging = Directory(p.join(docs.path, '.moli_restore_new_$stamp'));
    final oldRoot = Directory(p.join(docs.path, '.moli_restore_old_$stamp'));
    final didCommit = await _restoreCommitMarkerExists(token);
    if (didCommit) {
      // All directory renames happen before the database commit. Thus the
      // new directories are already live; discard only old/staging copies.
      try {
        if (await oldRoot.exists()) await oldRoot.delete(recursive: true);
        if (await staging.exists()) await staging.delete(recursive: true);
      } catch (_) {
        throw const FullBackupException('恢复已提交，但清理旧文件失败；下次启动将继续清理。');
      }
      // Delete the journal first. A leftover marker is harmless and is
      // cleared on the next launch; the reverse order could roll back a
      // committed restore after a crash between those two operations.
      await journal.delete();
      try {
        await _clearRestoreCommitMarker();
      } catch (_) {}
      return;
    }

    // Not committed: the transaction rolled back. Restore every original
    // directory. Any failure leaves the journal and oldRoot intact.
    for (final dir in _managedDirs.reversed) {
      final target = Directory(p.join(docs.path, dir));
      final old = Directory(p.join(oldRoot.path, dir));
      final hadOriginal = backedUp.contains(dir);
      if (hadOriginal && await old.exists()) {
        if (await target.exists()) await target.delete(recursive: true);
        await old.rename(target.path);
      } else if (!hadOriginal && await target.exists()) {
        // There was no original directory, so this can only be a new one.
        await target.delete(recursive: true);
      }
    }
    if (await staging.exists()) await staging.delete(recursive: true);
    if (await oldRoot.exists()) await oldRoot.delete(recursive: true);
    await journal.delete();
  }

  Future<void> _finishCommittedRestore(Directory docs, File journal) async {
    final raw =
        jsonDecode(await journal.readAsString()) as Map<String, dynamic>;
    final stamp = raw['stamp'] as int;
    final oldRoot = Directory(p.join(docs.path, '.moli_restore_old_$stamp'));
    final staging = Directory(p.join(docs.path, '.moli_restore_new_$stamp'));
    if (await oldRoot.exists()) await oldRoot.delete(recursive: true);
    if (await staging.exists()) await staging.delete(recursive: true);
    await journal.delete();
    try {
      await _clearRestoreCommitMarker();
    } catch (_) {}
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

/// Removes online (book-source) books, every row attached to them,
/// and source-only app_settings from a full-backup table snapshot.
/// Shared by export (never write them) and restore (ignore them in
/// old backups). Rows are plain maps keyed by snake_case column
/// names in both directions.
void _stripBookSourceRows(Map<String, List<dynamic>> rows) {
  final onlineIds = <String>{
    for (final row in rows['books'] ?? const [])
      if (row['format'] == 'online' && row['id'] is String) row['id'] as String,
  };
  if (onlineIds.isNotEmpty) {
    rows['books']!.removeWhere((row) => onlineIds.contains(row['id']));
    for (final table in const [
      'chapters',
      'book_assets',
      'reading_progress',
      'bookmarks',
      'highlights',
    ]) {
      final tableRows = rows[table];
      if (tableRows == null) continue;
      tableRows.removeWhere((row) => onlineIds.contains(row['book_id']));
    }
  }
  final settings = rows['app_settings'];
  if (settings != null) {
    settings.removeWhere(
      (row) =>
          row['key'] is String &&
          isLegacySourceSettingKey(row['key'] as String),
    );
  }
}

// ---------------------------------------------------------------------------
// Background-isolate ZIP work. Deflate/inflate of a whole library is
// exactly what used to freeze the UI isolate; these helpers keep it
// off the UI thread and stream file-to-file so memory stays bounded
// regardless of library size.
// ---------------------------------------------------------------------------

class _ZipEntrySource {
  const _ZipEntrySource(this.name, this.path, this.size);

  /// Archive entry name, e.g. `files/moli_books/book.epub`.
  final String name;

  /// Source path on disk for export; unused for restore entries.
  final String path;

  /// Uncompressed size in bytes (progress accounting).
  final int size;
}

Future<void> _deleteQuietly(File file) async {
  try {
    if (await file.exists()) await file.delete();
  } catch (_) {}
}

class _IsolateUnavailable implements Exception {
  const _IsolateUnavailable();
}

/// Runs [entry] in a background isolate. The entry receives
/// `[SendPort, ...args]` and reports `['progress', bytesDone]`,
/// then exactly one of `['done']` / `['error', message]`.
Future<void> _runBackupIsolate(
  void Function(List<Object?>) entry,
  List<Object?> args,
  void Function(int bytesDone) onBytesDone,
) async {
  final messages = ReceivePort();
  final errors = ReceivePort();
  final exits = ReceivePort();
  Isolate isolate;
  try {
    isolate = await Isolate.spawn(
      entry,
      <Object?>[messages.sendPort, ...args],
      onError: errors.sendPort,
      onExit: exits.sendPort,
      errorsAreFatal: true,
    );
  } catch (_) {
    messages.close();
    errors.close();
    exits.close();
    throw const _IsolateUnavailable();
  }
  final completer = Completer<void>();
  var settled = false;
  void settle(void Function() complete) {
    if (settled) return;
    settled = true;
    complete();
  }

  final subscriptions = <StreamSubscription<dynamic>>[
    messages.listen((message) {
      if (message is List && message.isNotEmpty) {
        if (message[0] == 'progress' && message.length > 1) {
          onBytesDone(message[1] as int);
        } else if (message[0] == 'done') {
          settle(completer.complete);
        } else if (message[0] == 'error') {
          settle(
            () => completer.completeError(
              StateError(
                message.length > 1 ? '${message[1]}' : 'backup failed',
              ),
            ),
          );
        }
      }
    }),
    errors.listen((message) {
      settle(
        () => completer.completeError(StateError('backup isolate: $message')),
      );
    }),
    exits.listen((_) {
      settle(
        () =>
            completer.completeError(StateError('backup isolate exited early')),
      );
    }),
  ];
  try {
    await completer.future;
  } finally {
    isolate.kill(priority: Isolate.immediate);
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
    messages.close();
    errors.close();
    exits.close();
  }
}

void _zipEntriesEntry(List<Object?> args) {
  final port = args[0] as SendPort;
  final destination = args[1] as String;
  final entries = (args[2] as List).cast<List<Object?>>();
  try {
    // Streamed encoder: entries are deflated file-to-file. Level 1
    // keeps a phone CPU from spending minutes on already-compressed
    // EPUBs; the size cost versus level 6 is small for book files.
    final encoder = ZipFileEncoder()..create(destination, level: 1);
    var done = 0;
    Object? failure;
    for (final entry in entries) {
      try {
        encoder.addFileSync(File(entry[1] as String), entry[0] as String, 1);
      } catch (error) {
        failure = error;
        break;
      }
      done += entry[2] as int;
      port.send(<Object?>['progress', done]);
    }
    try {
      encoder.closeSync();
    } catch (error) {
      failure ??= error;
    }
    if (failure != null) {
      port.send(<Object?>['error', '$failure']);
    } else {
      port.send(<Object?>['done']);
    }
  } catch (error) {
    port.send(<Object?>['error', '$error']);
  }
}

Future<void> _zipEntries(
  List<_ZipEntrySource> entries,
  String destination, {
  required void Function(int bytesDone) onBytesDone,
}) async {
  try {
    await _runBackupIsolate(_zipEntriesEntry, <Object?>[
      destination,
      [
        for (final entry in entries)
          <Object?>[entry.name, entry.path, entry.size],
      ],
    ], onBytesDone);
  } on _IsolateUnavailable {
    // No background isolate (exotic platform): still stream
    // file-to-file and yield between entries so the UI can paint.
    final encoder = ZipFileEncoder()..create(destination, level: 1);
    var done = 0;
    try {
      for (final entry in entries) {
        await encoder.addFile(File(entry.path), entry.name, 1);
        done += entry.size;
        onBytesDone(done);
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      await encoder.close();
    }
  }
}

void _extractEntriesEntry(List<Object?> args) {
  final port = args[0] as SendPort;
  final zipPath = args[1] as String;
  final stagingPath = args[2] as String;
  final entries = (args[3] as List).cast<List<Object?>>();
  InputFileStream? input;
  try {
    input = InputFileStream(zipPath);
    final archive = ZipDecoder().decodeStream(input, verify: true);
    final byName = <String, ArchiveFile>{
      for (final file in archive.files) file.name.replaceAll('\\', '/'): file,
    };
    var done = 0;
    for (final entry in entries) {
      final name = entry[0] as String;
      final size = entry[1] as int;
      final parts = name.substring('files/'.length).split('/');
      if (parts.any((part) => part.isEmpty || part == '..' || part == '.')) {
        throw StateError('unsafe backup path: $name');
      }
      final source = byName[name];
      if (source == null) throw StateError('missing backup entry: $name');
      final destination = File(p.joinAll([stagingPath, ...parts]));
      destination.parent.createSync(recursive: true);
      final output = OutputFileStream(destination.path);
      try {
        // Streamed inflate straight to disk (CRC-verified); the
        // entry bytes never materialise in memory.
        source.writeContent(output);
      } finally {
        output.closeSync();
      }
      done += size;
      port.send(<Object?>['progress', done]);
    }
    port.send(<Object?>['done']);
  } catch (error) {
    port.send(<Object?>['error', '$error']);
  } finally {
    try {
      input?.closeSync();
    } catch (_) {}
  }
}

Future<void> _extractEntries(
  String zipPath,
  String stagingPath,
  List<_ZipEntrySource> entries, {
  required void Function(int bytesDone) onBytesDone,
}) async {
  if (entries.isEmpty) return;
  try {
    await _runBackupIsolate(_extractEntriesEntry, <Object?>[
      zipPath,
      stagingPath,
      [
        for (final entry in entries) <Object?>[entry.name, entry.size],
      ],
    ], onBytesDone);
  } on _IsolateUnavailable {
    final input = InputFileStream(zipPath);
    try {
      final archive = ZipDecoder().decodeStream(input, verify: true);
      final byName = <String, ArchiveFile>{
        for (final file in archive.files) file.name.replaceAll('\\', '/'): file,
      };
      var done = 0;
      for (final entry in entries) {
        final parts = entry.name.substring('files/'.length).split('/');
        final destination = File(p.joinAll([stagingPath, ...parts]));
        await destination.parent.create(recursive: true);
        final output = OutputFileStream(destination.path);
        try {
          byName[entry.name]!.writeContent(output);
        } finally {
          await output.close();
        }
        done += entry.size;
        onBytesDone(done);
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      await input.close();
    }
  }
}

Future<Map<String, Object?>> _inspectBackup(
  String zipPath, {
  required int schemaVersion,
  required int maxEntries,
  required int maxTotalUncompressedBytes,
  required int maxDataBytes,
}) async {
  try {
    return await Isolate.run(
      () => _inspectBackupSync(
        zipPath,
        schemaVersion,
        maxEntries,
        maxTotalUncompressedBytes,
        maxDataBytes,
      ),
    );
  } catch (_) {
    // Isolate unavailable: same checks, just on this isolate.
    return _inspectBackupSync(
      zipPath,
      schemaVersion,
      maxEntries,
      maxTotalUncompressedBytes,
      maxDataBytes,
    );
  }
}

/// Reads the ZIP central directory, enforces the size limits from
/// directory metadata, then decompresses and validates only
/// `manifest.json` + `data.json`. Book files are not touched here.
/// Returns `{'error': message}` for every expected failure so no
/// exception type has to cross the isolate boundary.
Map<String, Object?> _inspectBackupSync(
  String zipPath,
  int schemaVersion,
  int maxEntries,
  int maxTotalUncompressedBytes,
  int maxDataBytes,
) {
  Map<String, Object?> fail(String message) => {'error': message};
  InputFileStream? input;
  try {
    input = InputFileStream(zipPath);
    final archive = ZipDecoder().decodeStream(input, verify: true);
    final entries = <List<Object?>>[];
    final byName = <String, ArchiveFile>{};
    var fileCount = 0;
    var totalBytes = 0;
    for (final file in archive.files) {
      final name = file.name.replaceAll('\\', '/');
      entries.add(<Object?>[name, file.size, file.isDirectory]);
      if (file.isDirectory) continue;
      fileCount++;
      totalBytes += file.size;
      byName.putIfAbsent(name, () => file);
    }
    // Limits bite before a single entry is decompressed: a hostile
    // or corrupt archive cannot expand into RAM first.
    if (fileCount > maxEntries || totalBytes > maxTotalUncompressedBytes) {
      return fail('备份文件过大或条目过多，已停止恢复。');
    }
    final manifestEntry = byName[_manifestName];
    final dataEntry = byName[_dataName];
    if (manifestEntry == null || dataEntry == null) {
      return fail('这不是完整的茉莉备份。');
    }
    if (manifestEntry.size > fullBackupMaxManifestBytes ||
        dataEntry.size > maxDataBytes) {
      return fail('备份数据过大，已停止恢复，未修改现有数据。');
    }
    final manifestBytes = manifestEntry.content;
    final dataBytes = dataEntry.content;
    Map<String, dynamic> manifest;
    Map<String, dynamic> data;
    try {
      manifest = jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>;
      data = jsonDecode(utf8.decode(dataBytes)) as Map<String, dynamic>;
    } catch (_) {
      return fail('备份内容无法读取，未修改现有数据。');
    }
    if (manifest['format'] != fullBackupFormat ||
        manifest['version'] != fullBackupVersion ||
        data['format'] != fullBackupDataFormat ||
        data['version'] != fullBackupVersion) {
      return fail('备份格式不受支持，请升级茉莉后再试。');
    }
    if (manifest['checksum'] != sha256.convert(dataBytes).toString()) {
      return fail('备份校验失败，文件可能已损坏，未修改现有数据。');
    }
    final schema = data['schemaVersion'];
    if (schema is! int || schema > schemaVersion) {
      return fail('备份来自更新版本的茉莉，请升级后再恢复。');
    }
    final rawTables = data['tables'];
    if (rawTables is! Map<String, dynamic>) {
      return fail('备份数据不完整。');
    }
    final tables = <String, List<Map<String, dynamic>>>{};
    for (final table in _tables) {
      final value = rawTables[table];
      if (value is! List) return fail('备份数据不完整。');
      final rows = <Map<String, dynamic>>[];
      for (final row in value) {
        if (row is! Map) return fail('备份数据格式错误。');
        rows.add(_decodeRow(Map<String, dynamic>.from(row)));
      }
      tables[table] = rows;
    }
    final rawSources = data['sourceFiles'];
    if (rawSources is! Map) return fail('备份的原书清单已损坏。');
    final sources = <String, String>{};
    for (final entry in rawSources.entries) {
      if (entry.key is! String || entry.value is! String) {
        return fail('备份的原书清单已损坏。');
      }
      sources[entry.key as String] = entry.value as String;
    }
    final rawBookIds = <String>[
      for (final row in (rawTables['books'] as List))
        if (row is Map && row['id'] is String) row['id'] as String,
    ];
    return <String, Object?>{
      'entries': entries,
      'tables': tables,
      'sources': sources,
      'rawBookIds': rawBookIds,
    };
  } catch (_) {
    return fail('备份压缩包已损坏，未修改现有数据。');
  } finally {
    try {
      input?.closeSync();
    } catch (_) {}
  }
}
