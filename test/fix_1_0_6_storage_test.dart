import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/chapter_codec.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/data/storage_migration.dart';
import 'package:moli_reader/import/epub_source_channel.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';

import 'fake_fd.dart';

/// Fake SAF access backed by real temp files: uri -> file on disk.
/// Deleting the file (or flipping [readable]) simulates the user
/// moving/deleting the document or revoking the grant.
class FakeSourceAccess extends EpubSourceAccess {
  final files = <String, File>{};
  final released = <String>[];
  var readable = true;
  var seekable = true;

  void register(String uri, File file) => files[uri] = file;

  @override
  Future<ExternalSourceCheck> check(String uri) async {
    final file = files[uri];
    if (file == null || !await file.exists() || !readable) {
      return const ExternalSourceCheck.missing();
    }
    return ExternalSourceCheck(
      exists: true,
      readable: true,
      size: await file.length(),
      hasPersistablePermission: true,
    );
  }

  @override
  Future<String?> sha256(String uri) async {
    final file = files[uri];
    if (file == null || !await file.exists() || !readable) return null;
    return (await sha256Digest(file)).toString();
  }

  Future<crypto.Digest> sha256Digest(File file) =>
      crypto.sha256.bind(file.openRead()).first;

  @override
  Future<ExternalSourceFd?> openFd(String uri) async {
    final file = files[uri];
    if (file == null || !await file.exists() || !readable) return null;
    return ExternalSourceFd(
      fd: openRealFd(file),
      seekable: seekable,
      size: await file.length(),
    );
  }

  @override
  Future<void> closeFd(int fd) async => closeRealFd(fd);

  @override
  Future<void> releasePersistable(String uri) async {
    released.add(uri);
  }

  @override
  Future<String?> copyToTemp(String uri, String displayName) async {
    final file = files[uri];
    if (file == null || !await file.exists()) return null;
    final temp = File('${file.parent.path}/temp-$displayName');
    await file.copy(temp.path);
    return temp.path;
  }
}

Uint8List _epubBytes({int paddingBytes = 0}) {
  final archive = Archive();
  void addText(String name, String text) {
    archive.add(ArchiveFile.bytes(name, utf8.encode(text)));
  }

  addText('mimetype', 'application/epub+zip');
  addText(
    'META-INF/container.xml',
    '<?xml version="1.0"?>'
        '<container version="1.0" '
        'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles><rootfile full-path="OEBPS/content.opf" '
        'media-type="application/oebps-package+xml"/></rootfiles></container>',
  );
  addText(
    'OEBPS/content.opf',
    '<?xml version="1.0"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:title>引用之书</dc:title><dc:creator>测试作者</dc:creator>'
        '</metadata>'
        '<manifest><item id="c1" href="c1.xhtml" '
        'media-type="application/xhtml+xml"/>'
        '<item id="c2" href="c2.xhtml" '
        'media-type="application/xhtml+xml"/></manifest>'
        '<spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>',
  );
  addText(
    'OEBPS/c1.xhtml',
    '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>第一章</title>'
        '</head><body><h1>第一章</h1><p>引用正文一。</p></body></html>',
  );
  addText(
    'OEBPS/c2.xhtml',
    '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>第二章</title>'
        '</head><body><h1>第二章</h1><p>引用正文二。</p></body></html>',
  );
  if (paddingBytes > 0) {
    final padding = Uint8List(paddingBytes);
    for (var i = 0; i < padding.length; i++) {
      padding[i] = i & 0xFF;
    }
    archive.add(
      ArchiveFile.noCompress('OEBPS/padding.bin', padding.length, padding),
    );
  }
  return ZipEncoder().encodeBytes(archive);
}

String _txtBook(int chapters, {int linesPerChapter = 30}) {
  final buffer = StringBuffer('书名：存储之书\n作者：测试\n');
  for (var c = 1; c <= chapters; c++) {
    buffer.writeln('第$c章 标题$c');
    for (var i = 0; i < linesPerChapter; i++) {
      buffer.writeln(
        '他推开门，看见窗外的风很轻，桌上放着一封没有署名的信，'
        '心里想着远方的人和事，慢慢地走了出去，街上的人来来往往。',
      );
    }
  }
  return buffer.toString();
}

void main() {
  late Directory tempDir;
  late AppDatabase db;
  late FakeSourceAccess access;
  late LibraryRepository repo;
  late ImportService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('moli106storage');
    db = AppDatabase(NativeDatabase.memory());
    access = FakeSourceAccess();
    repo = LibraryRepository(db, sourceAccess: access);
    service = ImportService(repo, sourceAccess: access);
  });

  tearDown(() async {
    // The long-lived lazy EPUB worker keeps the archive (and its fd) open.
    // Stop it before deleting the temp dir, or Windows reports the file in use.
    await shutdownLazyEpubWorker();
    clearLazyEpubCache();
    await db.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('chapter compression', () {
    test('codec round-trips and only shrinks', () {
      final blocks = [
        for (var i = 0; i < 40; i++)
          ContentBlock.paragraph('窗外的风很轻，他推开门走了出去。' * 4),
      ];
      final stored = encodeStoredChapterBlocks(blocks);
      expect(isCompressedStoredChapter(stored), isTrue);
      expect(stored.length, lessThan(encodeBlocks(blocks).length));
      expect(
        decodeStoredChapterBlocks(stored).map((b) => b.text),
        blocks.map((b) => b.text),
      );
      // Small chapters stay plain (legacy-identical).
      final small = encodeStoredChapterBlocks([
        const ContentBlock.paragraph('短。'),
      ]);
      expect(isCompressedStoredChapter(small), isFalse);
      expect(decodeStoredChapterBlocks(small).single.text, '短。');
      // Legacy plain JSON still decodes.
      final legacy = encodeBlocks(blocks);
      expect(decodeStoredChapterBlocks(legacy).length, blocks.length);
    });

    test('realistic Chinese chapter compresses in SQLite bytes', () {
      // Regression: the keep/discard comparison must be against the
      // JSON's UTF-8 byte length, not its character count — comparing
      // chars rejected nearly every Chinese chapter (stored form is
      // ASCII, plain JSON is ~3 bytes/char in SQLite).
      const sentences = [
        '他推开门，看见窗外的风很轻，桌上放着一封没有署名的信。',
        '春天来的时候，巷口的树开花了，他们又回到了那家小书店。',
        '她低声问道，你听说了吗，眼里闪着光，像是藏着什么秘密。',
        '夜色渐深，街上的人来来往往，远处传来火车的汽笛声。',
        '老人坐在门口晒太阳，手里捧着一杯茶，慢慢讲起当年的事。',
      ];
      final blocks = [
        for (var i = 0; i < 50; i++)
          ContentBlock.paragraph(
            '${sentences[i % sentences.length]}这是第$i段，'
            '故事还在继续，人们各自忙着自己的生活。',
          ),
      ];
      final stored = encodeStoredChapterBlocks(blocks);
      expect(isCompressedStoredChapter(stored), isTrue);
      expect(
        storedChapterBytes(stored),
        lessThan(utf8.encode(encodeBlocks(blocks)).length),
      );
    });

    test('TXT import stores compressed chapters, search still hits', () async {
      final text = _txtBook(60);
      final bytes = Uint8List.fromList(utf8.encode(text));
      final outcome = await service.importFileData(
        ImportFileData(name: '存储之书.txt', bytes: bytes),
      );
      expect(outcome.isSuccess, isTrue);
      final book = await repo.getBook(outcome.bookId!);
      expect(book, isNotNull);
      expect(book!.sourcePath, isNull); // no original retained
      final migration = StorageMigration(repo);
      final storedBytes = await migration.storedChapterBytesForBook(book.id);
      // ignore: avoid_print
      print(
        'TXT source=${bytes.length} storedChapterBytes=$storedBytes '
        'ratio=${(storedBytes / bytes.length).toStringAsFixed(3)}',
      );
      expect(storedBytes, lessThan(bytes.length));
      final chapter = await repo.getChapter(book.id, 5);
      expect(isCompressedStoredChapter(chapter!.blocksJson), isTrue);
      final loaded = await repo.loadChapterContent(book, chapter);
      expect(loaded.blocks.first.text, contains('窗外的风很轻'));
      final hits = await repo.searchInBook(book, '没有署名的信');
      expect(hits, isNotEmpty);
    });

    test('legacy plain rows compress in migration and stay readable', () async {
      // Simulate a pre-1.0.6 book: plain JSON chapter rows.
      final blocks = [
        for (var i = 0; i < 60; i++)
          ContentBlock.paragraph('旧书正文，他推开门看见窗外的风。' * 6),
      ];
      await repo.insertParsedBook(
        ParsedBook(
          id: 'legacy1',
          title: '旧书',
          author: '作者',
          format: 'txt',
          fileName: '旧书.txt',
          chapters: [
            for (var c = 0; c < 20; c++)
              ParsedChapter(title: '第$c章', blocks: blocks),
          ],
        ),
      );
      // insertParsedBook already compresses; rewrite rows to plain to
      // simulate the old format, then migrate.
      final plain = encodeBlocks(blocks);
      await db.customStatement(
        'UPDATE chapters SET blocks_json = ? WHERE book_id = ?',
        [plain, 'legacy1'],
      );
      final migration = StorageMigration(repo);
      final before = await migration.storedChapterBytesForBook('legacy1');
      final report = await migration.compressExistingChapters();
      final after = await migration.storedChapterBytesForBook('legacy1');
      // ignore: avoid_print
      print(
        'migration before=$before after=$after '
        'compressed=${report.chaptersCompressed}',
      );
      expect(report.chaptersCompressed, 20);
      expect(after, lessThan(before));
      expect(report.bytesSaved, before - after);
      final book = await repo.getBook('legacy1');
      final chapter = await repo.getChapter('legacy1', 3);
      final loaded = await repo.loadChapterContent(book!, chapter!);
      expect(loaded.blocks.first.text, contains('旧书正文'));
      // Re-running is a no-op.
      final again = await migration.compressExistingChapters();
      expect(again.chaptersCompressed, 0);
    });
  });

  group('referenced EPUB (no copy)', () {
    test('import references URI, reads chapters, duplicate detected', () async {
      final epubFile = File('${tempDir.path}/引用之书.epub');
      await epubFile.writeAsBytes(_epubBytes());
      const uri = 'content://com.android.externalstorage.documents/book1';
      access.register(uri, epubFile);
      final booksDir = Directory('${tempDir.path}/books');
      await booksDir.create();

      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '引用之书.epub',
      );
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, uri);
      expect(book.sourceBytes, await epubFile.length());
      // Nothing copied into app storage.
      expect(await booksDir.list().length, 0);
      final metas = await repo.getChapterMetas(book.id);
      expect(metas.length, 2);
      final chapter = await repo.getChapter(book.id, 1);
      final loaded = await repo.loadChapterContent(book, chapter!);
      expect(loaded.blocks.map((b) => b.text).join('\n'), contains('引用正文二'));
      // Search goes through the lazy chapter pipeline.
      final hits = await repo.searchInBook(book, '引用正文一');
      expect(hits, isNotEmpty);
      // Same file again: duplicate by digest.
      final dup = await service.importReferencedBook(
        uri: uri,
        displayName: '引用之书.epub',
      );
      expect(dup.status, ImportStatus.duplicate);
    });

    test('20MB EPUB reference adds only index rows to storage', () async {
      final epubFile = File('${tempDir.path}/大部头.epub');
      await epubFile.writeAsBytes(_epubBytes(paddingBytes: 20 * 1024 * 1024));
      const uri = 'content://docs/big';
      access.register(uri, epubFile);
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '大部头.epub',
      );
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      final migration = StorageMigration(repo);
      final stored = await migration.storedChapterBytesForBook(outcome.bookId!);
      // ignore: avoid_print
      print(
        'EPUB source=${await epubFile.length()} storedChapterBytes=$stored',
      );
      expect(stored, lessThan(1024));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('deleted file: broken, row kept, rebind heals with records', () async {
      final epubFile = File('${tempDir.path}/引用之书.epub');
      await epubFile.writeAsBytes(_epubBytes());
      const uri = 'content://docs/book1';
      access.register(uri, epubFile);
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '引用之书.epub',
      );
      final bookId = outcome.bookId!;
      await repo.saveProgress(
        bookId: bookId,
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 3,
        percent: 0.5,
        finished: false,
      );
      // User moves/deletes the file. Keep the exact bytes: ZIP
      // entry timestamps make a regenerated sample a different
      // file (different digest) once a 2s boundary passes.
      final originalBytes = await epubFile.readAsBytes();
      await epubFile.delete();
      var book = await repo.getBook(bookId);
      expect(await service.brokenReasonOf(book!), isNotNull);
      expect(await repo.isBookBroken(book), isTrue);
      // Startup reconcile keeps the row for re-selection.
      final report = await repo.reconcileBrokenBooks();
      expect(report.brokenReferencesKept, 1);
      expect(report.brokenBooksRemoved, 0);
      expect(await repo.getBook(bookId), isNotNull);
      // Re-select the same file at its new location.
      final moved = File('${tempDir.path}/moved.epub');
      await moved.writeAsBytes(originalBytes);
      const newUri = 'content://docs/moved';
      access.register(newUri, moved);
      final healed = await service.rebindBookSource(
        bookId: bookId,
        uri: newUri,
        displayName: 'moved.epub',
      );
      expect(healed.isSuccess, isTrue, reason: healed.message);
      book = await repo.getBook(bookId);
      expect(book!.sourcePath, newUri);
      expect(await service.brokenReasonOf(book), isNull);
      final progress = await repo.getProgress(bookId);
      expect(progress!.chapterIndex, 1);
      expect(progress.charOffset, 3);
      // Old grant released.
      expect(access.released, contains(uri));
    });

    test('rebind refuses a different file', () async {
      final epubFile = File('${tempDir.path}/a.epub');
      await epubFile.writeAsBytes(_epubBytes());
      const uri = 'content://docs/a';
      access.register(uri, epubFile);
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: 'a.epub',
      );
      final other = File('${tempDir.path}/b.epub');
      await other.writeAsBytes(_epubBytes(paddingBytes: 1024));
      const otherUri = 'content://docs/b';
      access.register(otherUri, other);
      final refused = await service.rebindBookSource(
        bookId: outcome.bookId!,
        uri: otherUri,
        displayName: 'b.epub',
      );
      expect(refused.status, ImportStatus.failed);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, uri);
    });

    test('deleting the shelf entry never deletes the user file', () async {
      final epubFile = File('${tempDir.path}/引用之书.epub');
      await epubFile.writeAsBytes(_epubBytes());
      const uri = 'content://docs/book1';
      access.register(uri, epubFile);
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '引用之书.epub',
      );
      await repo.deleteBook(outcome.bookId!);
      expect(await epubFile.exists(), isTrue);
      expect(access.released, contains(uri));
      expect(await repo.getBook(outcome.bookId!), isNull);
    });

    test('non-seekable provider is refused with a clear message', () async {
      final epubFile = File('${tempDir.path}/引用之书.epub');
      await epubFile.writeAsBytes(_epubBytes());
      const uri = 'content://cloud/book1';
      access.register(uri, epubFile);
      access.seekable = false;
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '引用之书.epub',
      );
      expect(outcome.status, ImportStatus.failed);
      expect(outcome.message, contains('保存到本地存储'));
    });
  });

  group('referenced TXT (saved file, no retained copy)', () {
    test('parses from the saved document, stores compressed text', () async {
      final txtFile = File('${tempDir.path}/存储之书.txt');
      await txtFile.writeAsString(_txtBook(40));
      const uri = 'content://docs/txt1';
      access.register(uri, txtFile);
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '存储之书.txt',
      );
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, isNull);
      // The user's saved file is untouched.
      expect(await txtFile.exists(), isTrue);
      final chapter = await repo.getChapter(book.id, 2);
      final loaded = await repo.loadChapterContent(book, chapter!);
      expect(loaded.blocks.first.text, contains('窗外的风很轻'));
    });
  });

  group('legacy copy cleanup', () {
    test(
      'orphan TXT/EPUB deleted, referenced EPUB copy kept+reported',
      () async {
        final booksDir = Directory('${tempDir.path}/books');
        await booksDir.create();
        final old = DateTime.now().subtract(const Duration(days: 2));
        Future<File> aged(String name, int bytes) async {
          final file = File('${booksDir.path}/$name');
          await file.writeAsBytes(Uint8List(bytes));
          await file.setLastModified(old);
          return file;
        }

        final orphanTxt = await aged('orphan.txt', 1000);
        final orphanEpub = await aged('orphan.epub', 2000);
        final freshTxt = File('${booksDir.path}/fresh.txt');
        await freshTxt.writeAsBytes(Uint8List(500));
        // A pre-1.0.6 lazy EPUB whose copy is still its only source.
        final keptCopy = await aged('deadbeef.epub', 3000);
        await db
            .into(db.books)
            .insert(
              BooksCompanion.insert(
                id: 'deadbeef',
                title: '旧懒书',
                format: 'epub',
                fileName: '旧懒书.epub',
                addedAt: 1,
                sourcePath: Value(keptCopy.path),
                sourceBytes: const Value(3000),
              ),
            );
        final report = await StorageMigration(repo)
            .cleanupLegacyCopies(booksDirectory: booksDir);
        expect(await orphanTxt.exists(), isFalse);
        expect(await orphanEpub.exists(), isFalse);
        expect(await freshTxt.exists(), isTrue); // grace period
        expect(await keptCopy.exists(), isTrue);
        expect(report.deletedFiles, 2);
        expect(report.bytesFreed, 3000);
        expect(report.keptEpubCopies.single.bookId, 'deadbeef');
        expect(report.keptEpubCopies.single.bytes, 3000);
      },
    );

    test('rebind to external file deletes the legacy internal copy', () async {
      final booksDir = Directory('${tempDir.path}/books');
      await booksDir.create();
      // Import via reference first to get a real digest/index, then
      // simulate the legacy state: sourcePath at an internal copy.
      final epubFile = File('${tempDir.path}/引用之书.epub');
      final bytes = _epubBytes();
      await epubFile.writeAsBytes(bytes);
      const uri = 'content://docs/book1';
      access.register(uri, epubFile);
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '引用之书.epub',
      );
      final bookId = outcome.bookId!;
      final internalCopy = File('${booksDir.path}/$bookId.epub');
      await internalCopy.writeAsBytes(bytes);
      await repo.updateBookSource(
        bookId,
        sourcePath: internalCopy.path,
        sourceBytes: bytes.length,
      );
      final healed = await service.rebindBookSource(
        bookId: bookId,
        uri: uri,
        displayName: '引用之书.epub',
      );
      expect(healed.isSuccess, isTrue, reason: healed.message);
      expect(await internalCopy.exists(), isFalse);
      final book = await repo.getBook(bookId);
      expect(book!.sourcePath, uri);
    });
  });

  group('database file growth evidence', () {
    test('20MB TXT import grows the DB by far less than the source', () async {
      final dbFile = File('${tempDir.path}/growth.db');
      final fileDb = AppDatabase(NativeDatabase(dbFile));
      final fileRepo = LibraryRepository(fileDb, sourceAccess: access);
      final fileService = ImportService(fileRepo, sourceAccess: access);
      try {
        // Warm the schema, then measure the increment.
        await fileRepo.listShelf();
        final before = await dbFile.length();
        final text = _txtBook(2600, linesPerChapter: 30);
        final bytes = Uint8List.fromList(utf8.encode(text));
        final watch = Stopwatch()..start();
        final outcome = await fileService.importFileData(
          ImportFileData(name: '大书.txt', bytes: bytes),
        );
        watch.stop();
        expect(outcome.isSuccess, isTrue, reason: outcome.message);
        final after = await dbFile.length();
        // ignore: avoid_print
        print(
          'DB growth: source=${bytes.length} dbBefore=$before '
          'dbAfter=$after increment=${after - before} '
          'ratio=${((after - before) / bytes.length).toStringAsFixed(3)} '
          'importMs=${watch.elapsedMilliseconds}',
        );
        expect(after - before, lessThan(bytes.length));
      } finally {
        await fileDb.close();
      }
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('real sample TXT: DB increment vs source size', () async {
      final samplePath =
          Platform.environment['MOLI_TXT_SAMPLE'] ??
          '../user/files/_________________1_tl94.txt';
      final sampleFile = File(samplePath);
      if (!sampleFile.existsSync()) {
        markTestSkipped('real sample not present at $samplePath');
        return;
      }
      final dbFile = File('${tempDir.path}/sample.db');
      final fileDb = AppDatabase(NativeDatabase(dbFile));
      final fileRepo = LibraryRepository(fileDb, sourceAccess: access);
      final fileService = ImportService(fileRepo, sourceAccess: access);
      try {
        await fileRepo.listShelf();
        final before = await dbFile.length();
        final bytes = await sampleFile.readAsBytes();
        final watch = Stopwatch()..start();
        final outcome = await fileService.importFileData(
          ImportFileData(name: '我真没想重生啊.txt', bytes: bytes),
        );
        watch.stop();
        expect(outcome.isSuccess, isTrue, reason: outcome.message);
        final after = await dbFile.length();
        final stored = await StorageMigration(fileRepo)
            .storedChapterBytesForBook(outcome.bookId!);
        // ignore: avoid_print
        print(
          'real sample: source=${bytes.length} dbIncrement=${after - before} '
          'ratio=${((after - before) / bytes.length).toStringAsFixed(3)} '
          'storedChapterBytes=$stored importMs=${watch.elapsedMilliseconds}',
        );
        expect(after - before, lessThan(bytes.length));
      } finally {
        await fileDb.close();
      }
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
