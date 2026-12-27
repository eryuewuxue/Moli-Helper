import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/full_backup.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:path/path.dart' as p;

/// Regression tests for the backup freeze/crash: export/restore used
/// to hold every book file plus the finished ZIP in RAM and deflate/
/// inflate synchronously on the UI isolate. These tests pin the
/// streamed, background-isolate behaviour and the fail-clean guards.
void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late Directory docs;
  late FullBackupService backups;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    docs = await Directory.systemTemp.createTemp('moli_full_backup_stream_');
    backups = FullBackupService(repo, documentsDirectory: () async => docs);
  });

  tearDown(() async {
    await db.close();
    if (await docs.exists()) await docs.delete(recursive: true);
  });

  Future<String> hashOf(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  Future<String> importBookWithBigSource(int megabytes) async {
    final imported = await ImportService(repo).importFileData(
      ImportFileData(
        name: '大书.txt',
        bytes: Uint8List.fromList(utf8.encode('第一章 开始\n正文。')),
      ),
    );
    expect(imported.status, ImportStatus.imported, reason: imported.message);
    final bookId = imported.bookId!;
    final booksRoot = Directory(p.join(docs.path, 'moli_books'));
    await booksRoot.create(recursive: true);
    final big = File(p.join(booksRoot.path, 'big-book.bin'));
    // Deterministic, poorly compressible content written in chunks
    // so the fixture itself never sits in RAM whole either.
    final sink = big.openWrite();
    var state = 0x12345678;
    for (var chunk = 0; chunk < megabytes; chunk++) {
      final bytes = Uint8List(1024 * 1024);
      for (var i = 0; i < bytes.length; i++) {
        state = (state * 1103515245 + 12345) & 0x7fffffff;
        bytes[i] = (state >> 16) & 0xff;
      }
      sink.add(bytes);
    }
    await sink.flush();
    await sink.close();
    await db.customStatement(
      'UPDATE "books" SET "source_path" = ?, "source_bytes" = ? WHERE "id" = ?',
      [big.path, megabytes * 1024 * 1024, bookId],
    );
    return bookId;
  }

  test(
    'large backup streams to/from disk with progress and a live event loop',
    () async {
      final bookId = await importBookWithBigSource(40);
      final big = File(p.join(docs.path, 'moli_books', 'big-book.bin'));
      final bigHash = await hashOf(big);
      await repo.setSetting('theme_mode', 'dark');

      final destination = File(p.join(docs.path, 'out', 'backup.zip'));
      await destination.parent.create(recursive: true);
      final exportProgress = <FullBackupProgress>[];
      var exportTicks = 0;
      final exportTimer = Timer.periodic(
        const Duration(milliseconds: 5),
        (_) => exportTicks++,
      );
      final exported = await backups.exportZipToFile(
        destination: destination,
        onProgress: exportProgress.add,
      );
      exportTimer.cancel();
      expect(exported.path, destination.path);
      expect(await destination.length(), greaterThan(40 * 1024 * 1024));
      // Compression ran in a background isolate: the UI isolate's
      // event loop kept ticking instead of freezing for the deflate.
      expect(exportTicks, greaterThan(5));
      final compressing = exportProgress
          .where((e) => e.stage == '正在压缩备份')
          .toList();
      expect(compressing, isNotEmpty);
      expect(compressing.last.fraction, 1.0);
      for (var i = 1; i < compressing.length; i++) {
        expect(
          compressing[i].done,
          greaterThanOrEqualTo(compressing[i - 1].done),
        );
      }
      expect(exportProgress.last.stage, '备份完成');
      // No partial/work leftovers next to the destination or in docs.
      final leftovers = await docs
          .list(recursive: true)
          .where(
            (e) =>
                e.path.contains('.partial-') ||
                e.path.contains('.moli_export_'),
          )
          .toList();
      expect(leftovers, isEmpty);

      await big.delete();
      await repo.setSetting('theme_mode', 'light');
      final restoreProgress = <FullBackupProgress>[];
      var restoreTicks = 0;
      final restoreTimer = Timer.periodic(
        const Duration(milliseconds: 5),
        (_) => restoreTicks++,
      );
      final restored = await backups.restoreZipFile(
        destination,
        onProgress: restoreProgress.add,
      );
      restoreTimer.cancel();
      expect(restored.books, 1);
      expect(restored.bytes, await destination.length());
      expect(restoreTicks, greaterThan(5));
      expect(
        restoreProgress.map((e) => e.stage),
        containsAllInOrder(['正在读取备份', '正在解压备份文件', '正在写入书库', '恢复完成']),
      );
      expect(await big.length(), 40 * 1024 * 1024);
      expect(await hashOf(big), bigHash);
      expect(await repo.getSetting('theme_mode'), 'dark');
      expect((await repo.listShelf()).single.book.id, bookId);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'export failure leaves no partial file and throws a clean error',
    () async {
      final bookId = await importBookWithBigSource(1);
      await db.customStatement(
        'UPDATE "books" SET "source_path" = ? WHERE "id" = ?',
        [p.join(docs.path, 'moli_books', 'gone.bin'), bookId],
      );
      final destination = File(p.join(docs.path, 'backup.zip'));
      await expectLater(
        backups.exportZipToFile(destination: destination),
        throwsA(isA<FullBackupException>()),
      );
      expect(await destination.exists(), isFalse);
      final leftovers = await docs
          .list(recursive: true)
          .where(
            (e) =>
                e.path.contains('.partial-') ||
                e.path.contains('.moli_export_'),
          )
          .toList();
      expect(leftovers, isEmpty);
    },
  );

  test(
    'oversized backup is rejected from directory metadata, data intact',
    () async {
      await repo.setSetting('theme_mode', 'dark');
      final zip = await backups.exportZip();
      final zipFile = File(p.join(docs.path, 'backup.zip'));
      await zipFile.writeAsBytes(zip);
      await repo.setSetting('theme_mode', 'light');

      // A limit far below the real uncompressed size must trip before
      // decompression (the old code decompressed everything first).
      final limited = FullBackupService(
        repo,
        documentsDirectory: () async => docs,
        maxTotalUncompressedBytes: 128,
      );
      await expectLater(
        limited.restoreZipFile(zipFile),
        throwsA(isA<FullBackupException>()),
      );
      expect(await repo.getSetting('theme_mode'), 'light');

      final limitedData = FullBackupService(
        repo,
        documentsDirectory: () async => docs,
        maxDataBytes: 16,
      );
      await expectLater(
        limitedData.restoreZipFile(zipFile),
        throwsA(isA<FullBackupException>()),
      );
      expect(await repo.getSetting('theme_mode'), 'light');
    },
  );

  test('truncated backup file is rejected without touching data', () async {
    await importBookWithBigSource(2);
    await repo.setSetting('theme_mode', 'dark');
    final destination = File(p.join(docs.path, 'backup.zip'));
    await backups.exportZipToFile(destination: destination);
    final truncated = File(p.join(docs.path, 'truncated.zip'));
    final bytes = await destination.readAsBytes();
    await truncated.writeAsBytes(bytes.sublist(0, bytes.length ~/ 2));
    await repo.setSetting('theme_mode', 'light');

    await expectLater(
      backups.restoreZipFile(truncated),
      throwsA(isA<FullBackupException>()),
    );
    expect(await repo.getSetting('theme_mode'), 'light');
    final stagingLeftovers = await docs
        .list()
        .where((e) => p.basename(e.path).startsWith('.moli_restore_'))
        .toList();
    expect(stagingLeftovers, isEmpty);
  });
}
