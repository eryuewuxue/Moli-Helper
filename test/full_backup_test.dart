import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/full_backup.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:path/path.dart' as p;

Uint8List _bytes(String value) => Uint8List.fromList(utf8.encode(value));

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late Directory docs;
  late FullBackupService backups;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    docs = await Directory.systemTemp.createTemp('moli_full_backup_test_');
    backups = FullBackupService(repo, documentsDirectory: () async => docs);
  });

  tearDown(() async {
    await db.close();
    if (await docs.exists()) await docs.delete(recursive: true);
  });

  test('ZIP round trip restores books, marks, settings, bytes and files', () async {
    final imported = await ImportService(repo).importFileData(
      ImportFileData(
        name: '备份测试.txt',
        bytes: _bytes('第一章 开始\n第一段文字。\n第二章 继续\n第二段文字。'),
      ),
    );
    expect(imported.status, ImportStatus.imported, reason: imported.message);
    final bookId = imported.bookId!;

    final booksRoot = Directory(p.join(docs.path, 'moli_books'));
    await booksRoot.create(recursive: true);
    final original = File(p.join(booksRoot.path, 'original.txt'));
    await original.writeAsString('原书文件');
    await db.customStatement(
      'UPDATE "books" SET "source_path" = ?, "source_bytes" = ? WHERE "id" = ?',
      [original.path, 4, bookId],
    );
    await repo.saveProgress(
      bookId: bookId,
      chapterIndex: 1,
      blockIndex: 0,
      charOffset: 0,
      percent: 0.62,
      finished: false,
    );
    await repo.addBookmark(
      bookId: bookId,
      chapterIndex: 1,
      blockIndex: 0,
      charOffset: 0,
      chapterTitle: '第二章 继续',
      excerpt: '第二段文字。',
    );
    await repo.addHighlight(
      bookId: bookId,
      chapterIndex: 0,
      blockIndex: 0,
      startOffset: 0,
      endOffset: 2,
      excerpt: '第一',
      colorArgb: 0xFFFFD54F,
      note: '批注',
    );
    await db.customStatement(
      'INSERT INTO "book_assets" ("book_id", "mime_type", "bytes") VALUES (?, ?, ?)',
      [
        bookId,
        'image/png',
        Uint8List.fromList([137, 80, 78, 71, 1, 2, 3]),
      ],
    );
    await repo.setSetting('theme_mode', 'dark');
    final background = File(
      p.join(docs.path, 'reader_backgrounds', 'paper.bin'),
    );
    await background.parent.create(recursive: true);
    await background.writeAsBytes([9, 8, 7, 6]);

    final zip = await backups.exportZip();
    final archive = ZipDecoder().decodeBytes(zip);
    final names = archive.files
        .where((f) => f.isFile)
        .map((f) => f.name)
        .toSet();
    expect(names, contains('manifest.json'));
    expect(names, contains('data.json'));
    expect(names, contains('files/moli_books/original.txt'));
    expect(names, contains('files/reader_backgrounds/paper.bin'));

    // Change every kind of state after the backup. Restore must roll all of
    // it back, including binary rows and files under application documents.
    await repo.deleteBook(bookId);
    await repo.setSetting('theme_mode', 'light');
    await background.delete();
    final extra = File(p.join(docs.path, 'moli_books', 'extra.bin'));
    await extra.writeAsBytes([1, 2, 3, 4, 5]);

    final restored = await backups.restoreZip(zip);
    expect(restored.books, 1);
    expect(restored.chapters, (await repo.getChapterMetas(bookId)).length);
    expect(restored.bookmarks, 1);
    expect(restored.highlights, 1);
    expect(restored.notes, 1);
    expect(await extra.exists(), isFalse);
    expect(await background.readAsBytes(), [9, 8, 7, 6]);
    final shelf = await repo.listShelf();
    expect(shelf.single.book.id, bookId);
    expect(await repo.getSetting('theme_mode'), 'dark');
    final progress = await repo.getProgress(bookId);
    expect(progress!.percent, closeTo(0.62, 0.0001));
    expect(progress.chapterIndex, 1);
    expect((await repo.listBookmarks(bookId)).single.excerpt, '第二段文字。');
    final marks = await repo.listHighlights(bookId);
    expect(marks.single.note, '批注');
    expect(marks.single.colorArgb, 0xFFFFD54F);

    final sourceRows = await db
        .customSelect(
          'SELECT "source_path" FROM "books" WHERE "id" = ?',
          variables: [Variable.withString(bookId)],
        )
        .get();
    expect(sourceRows.single.read<String>('source_path'), original.path);
    expect(await File(original.path).readAsString(), '原书文件');
    final asset = await db
        .customSelect('SELECT "bytes" FROM "book_assets"')
        .get();
    expect(asset.single.read<Uint8List>('bytes'), [137, 80, 78, 71, 1, 2, 3]);
    final chapter = await repo.getChapter(bookId, 0);
    expect(chapter!.blocksJson, contains('第一段文字'));
  });

  test(
    'a corrupted backup is rejected without changing current data',
    () async {
      await repo.setSetting('theme_mode', 'dark');
      final zip = await backups.exportZip();
      final archive = ZipDecoder().decodeBytes(zip);
      final data = archive.files.firstWhere((f) => f.name == 'data.json');
      final changed = <String, dynamic>{
        ...jsonDecode(utf8.decode(data.content)) as Map<String, dynamic>,
      };
      changed['tables'] = <String, dynamic>{};
      final rebuilt = Archive();
      for (final file in archive.files) {
        if (file.name == 'data.json') continue;
        rebuilt.addFile(file);
      }
      rebuilt.addFile(
        ArchiveFile.bytes('data.json', utf8.encode(jsonEncode(changed))),
      );
      final broken = Uint8List.fromList(ZipEncoder().encode(rebuilt));
      await repo.setSetting('theme_mode', 'light');

      await expectLater(
        backups.restoreZip(broken),
        throwsA(isA<FullBackupException>()),
      );
      expect(await repo.getSetting('theme_mode'), 'light');
    },
  );

  test('non-ZIP input is rejected without changing current data', () async {
    await repo.setSetting('theme_mode', 'dark');
    await expectLater(
      backups.restoreZip(_bytes('not a zip')),
      throwsA(isA<FullBackupException>()),
    );
    expect(await repo.getSetting('theme_mode'), 'dark');
  });
}
