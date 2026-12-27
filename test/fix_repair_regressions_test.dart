import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/full_backup.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });

  tearDown(() => db.close());

  Future<void> insertOnlineBook(String id) => db
      .into(db.books)
      .insert(
        BooksCompanion.insert(
          id: id,
          title: '在线书',
          format: 'online',
          fileName: '来源',
          addedAt: 1,
          sourcePath: const Value('https://read.example.com/book/1'),
          sourceBytes: const Value(0),
        ),
      );

  test(
    'legacy online books are broken and cleaned by reconciliation',
    () async {
      await insertOnlineBook('online-empty');
      final book = (await repo.getBook('online-empty'))!;

      expect(await repo.isBookBroken(book), isTrue);
      expect(await ImportService(repo).brokenReasonOf(book), isNotNull);

      await repo.reconcileBrokenBooks();
      expect(await repo.getBook('online-empty'), isNull);
      expect(await db.select(db.books).get(), isEmpty);
    },
  );

  test(
    'corrupt legacy overwrite rolls back; merge still skips the row',
    () async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'local-keep',
          title: '保留的书',
          author: '作者',
          format: 'txt',
          fileName: '保留.txt',
          chapters: [
            ParsedChapter(title: '第一章', blocks: [ContentBlock.paragraph('正文')]),
          ],
        ),
      );
      await repo.setSetting('theme_mode', 'dark');
      final exported = await repo.exportBackup();
      final backup = jsonDecode(exported) as Map<String, dynamic>;
      // Simulate a pre-checksum 1.1 backup carrying an unreadable row.
      backup.remove('checksum');
      (backup['books'] as List).add(<String, dynamic>{'id': 42});
      final damaged = jsonEncode(backup);

      await expectLater(
        repo.importBackup(damaged, mode: BackupImportMode.overwrite),
        throwsA(isA<FormatException>()),
      );
      expect(await repo.getBook('local-keep'), isNotNull);
      expect(await repo.getSetting('theme_mode'), 'dark');

      final merged = await repo.importBackup(
        damaged,
        mode: BackupImportMode.merge,
      );
      expect(merged.skippedRows, greaterThan(0));
      expect(await repo.getBook('local-keep'), isNotNull);
      expect(await repo.getSetting('theme_mode'), 'dark');
    },
  );

  group('full backup safety', () {
    late Directory docs;
    late FullBackupService backups;

    setUp(() async {
      docs = await Directory.systemTemp.createTemp('moli_repair_backup_');
      backups = FullBackupService(repo, documentsDirectory: () async => docs);
    });

    tearDown(() async {
      if (await docs.exists()) await docs.delete(recursive: true);
    });

    Archive rebuild(Archive source, {ArchiveFile? extra}) {
      final rebuilt = Archive();
      for (final file in source.files) {
        rebuilt.addFile(file);
      }
      if (extra != null) rebuilt.addFile(extra);
      return rebuilt;
    }

    test(
      'unknown payload directory is rejected before replacing data',
      () async {
        await repo.setSetting('theme_mode', 'dark');
        final zip = await backups.exportZip();
        final archive = ZipDecoder().decodeBytes(zip);
        final evil = rebuild(
          archive,
          extra: ArchiveFile.bytes('files/unknown/payload.bin', [1, 2, 3]),
        );
        await repo.setSetting('theme_mode', 'light');

        await expectLater(
          backups.restoreZip(Uint8List.fromList(ZipEncoder().encode(evil))),
          throwsA(isA<FullBackupException>()),
        );
        expect(await repo.getSetting('theme_mode'), 'light');
        expect(
          docs.listSync().map((e) => e.path.split(Platform.pathSeparator).last),
          isNot(contains(startsWith('.moli_restore_'))),
        );
      },
    );

    test(
      'path traversal entry is rejected without writing outside docs',
      () async {
        await repo.setSetting('theme_mode', 'dark');
        final zip = await backups.exportZip();
        final archive = ZipDecoder().decodeBytes(zip);
        final evil = rebuild(
          archive,
          extra: ArchiveFile.bytes('../moli_repair_escape.txt', [1, 2, 3]),
        );
        final escaped = File('${docs.parent.path}/moli_repair_escape.txt');
        if (await escaped.exists()) await escaped.delete();

        try {
          await expectLater(
            backups.restoreZip(Uint8List.fromList(ZipEncoder().encode(evil))),
            throwsA(isA<FullBackupException>()),
          );
          expect(await escaped.exists(), isFalse);
          expect(await repo.getSetting('theme_mode'), 'dark');
        } finally {
          if (await escaped.exists()) await escaped.delete();
        }
      },
    );

    test(
      'foreign-key failure in transaction restores files and rows',
      () async {
        await repo.setSetting('theme_mode', 'dark');
        final managed = Directory(
          '${docs.path}${Platform.pathSeparator}moli_books',
        );
        await managed.create(recursive: true);
        final sentinel = File(
          '${managed.path}${Platform.pathSeparator}before.txt',
        );
        await sentinel.writeAsString('existing-before');
        final zip = await backups.exportZip();
        final archive = ZipDecoder().decodeBytes(zip);
        final oldManifest = archive.files.firstWhere(
          (f) => f.name == 'manifest.json',
        );
        final oldData = archive.files.firstWhere((f) => f.name == 'data.json');
        final manifest = jsonDecode(
          utf8.decode(oldManifest.content),
        ) as Map<String, dynamic>;
        final data =
            jsonDecode(utf8.decode(oldData.content)) as Map<String, dynamic>;
        (data['tables']['bookmarks'] as List).add({
          'id': 999,
          'book_id': 'missing-book',
          'chapter_index': 0,
          'block_index': 0,
          'char_offset': 0,
          'chapter_title': 'x',
          'excerpt': 'x',
          'created_at': 1,
        });
        final newData = utf8.encode(jsonEncode(data));
        manifest['checksum'] = sha256.convert(newData).toString();
        final rebuilt = Archive();
        for (final f in archive.files) {
          if (f.name == 'manifest.json') {
            rebuilt.addFile(
              ArchiveFile.bytes(f.name, utf8.encode(jsonEncode(manifest))),
            );
          } else if (f.name == 'data.json') {
            rebuilt.addFile(ArchiveFile.bytes(f.name, newData));
          } else {
            rebuilt.addFile(f);
          }
        }
        // Corrupt state after the pre-check: an existing valid setting gets
        // swapped before SQLite rejects the bad bookmark and rolls back.
        await repo.setSetting('theme_mode', 'light');
        await sentinel.writeAsString('existing-after');

        await expectLater(
          backups.restoreZip(Uint8List.fromList(ZipEncoder().encode(rebuilt))),
          throwsA(isA<FullBackupException>()),
        );
        expect(await repo.getSetting('theme_mode'), 'light');
        expect(await sentinel.readAsString(), 'existing-after');
      },
    );
  });
}
