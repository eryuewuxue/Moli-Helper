import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';

Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

/// Minimal valid EPUB whose stored padding pushes it over the lazy
/// threshold, so imports keep the original file instead of parsing eagerly.
Uint8List _lazyEpubBytes() {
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
        '<dc:title>大部头</dc:title><dc:creator>测试作者</dc:creator>'
        '</metadata>'
        '<manifest><item id="c1" href="c1.xhtml" '
        'media-type="application/xhtml+xml"/></manifest>'
        '<spine><itemref idref="c1"/></spine></package>',
  );
  addText(
    'OEBPS/c1.xhtml',
    '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>第一章</title>'
        '</head><body><h1>第一章</h1><p>懒加载正文。</p></body></html>',
  );
  final padding = Uint8List(13 * 1024 * 1024);
  for (var i = 0; i < padding.length; i++) {
    padding[i] = i & 0xFF;
  }
  archive.add(
    ArchiveFile.noCompress('OEBPS/padding.bin', padding.length, padding),
  );
  return ZipEncoder().encodeBytes(archive);
}

String _largeTxt(String marker) {
  final buffer = StringBuffer();
  for (var chapter = 1; chapter <= 120; chapter++) {
    buffer.writeln('第$chapter章 $marker');
    for (var i = 0; i < 40; i++) {
      buffer.writeln('这是$marker的正文段落，窗外的雨下了一整夜，他推开门看见一封信。' * 4);
    }
  }
  return buffer.toString();
}

/// Simulates losing an insert race beyond the in-process lock: the shelf
/// check misses, the insert conflicts, and the winner's row is then visible.
class _RacingRepository extends LibraryRepository {
  _RacingRepository(super.db);

  int _getBookCalls = 0;

  @override
  Future<Book?> getBook(String id) {
    if (_getBookCalls++ == 0) return Future.value(null);
    return super.getBook(id);
  }

  @override
  Future<void> insertParsedBook(ParsedBook parsed) {
    throw StateError('UNIQUE constraint failed: books.id');
  }
}

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ImportService service;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    service = ImportService(repo);
  });

  tearDown(() async {
    await db.close();
  });

  test(
    'imports TXT into the shelf, deduplicates, progress and bookmarks',
    () async {
      final text = '第一章 初见\n窗外的雨下了一整夜。\n他推开门。\n第二章 再会\n春天来了。';
      final outcome = await service.importFileData(
        ImportFileData(name: '《雨季》.txt', bytes: _utf8(text)),
      );
      expect(outcome.status, ImportStatus.imported, reason: outcome.message);
      expect(outcome.title, '雨季');
      final duplicate = await service.importFileData(
        ImportFileData(name: '副本.txt', bytes: _utf8(text)),
      );
      expect(duplicate.status, ImportStatus.duplicate);
      expect(duplicate.title, '雨季');

      var shelf = await repo.listShelf();
      expect(shelf, hasLength(1));
      expect(shelf.single.book.format, 'txt');
      expect(shelf.single.isUnread, isTrue);
      expect(shelf.single.book.totalWords, greaterThan(10));

      final metas = await repo.getChapterMetas(outcome.bookId!);
      expect(metas, hasLength(2));
      expect(metas.first.title, '第一章 初见');
      final chapter = await repo.getChapter(outcome.bookId!, 0);
      expect(chapter, isNotNull);
      expect(chapter!.blocksJson, contains('窗外的雨下了一整夜'));

      await repo.touchBook(outcome.bookId!);
      await repo.saveProgress(
        bookId: outcome.bookId!,
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 0,
        percent: 0.66,
        finished: false,
      );
      shelf = await repo.listShelf();
      expect(shelf.single.isReading, isTrue);
      expect(shelf.single.fraction, closeTo(0.66, 0.001));
      final progress = await repo.getProgress(outcome.bookId!);
      expect(progress!.chapterIndex, 1);

      final bookmarkId = await repo.addBookmark(
        bookId: outcome.bookId!,
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 0,
        chapterTitle: '第二章 再会',
        excerpt: '春天来了。',
      );
      var bookmarks = await repo.listBookmarks(outcome.bookId!);
      expect(bookmarks.single.id, bookmarkId);
      expect(bookmarks.single.excerpt, '春天来了。');
      await repo.deleteBookmark(bookmarkId);
      bookmarks = await repo.listBookmarks(outcome.bookId!);
      expect(bookmarks, isEmpty);
    },
  );

  test('EPUB assets and cover are persisted then cascade-deleted', () async {
    final bytes = File('test/fixtures/sample_epub.epub').readAsBytesSync();
    final outcome = await service.importFileData(
      ImportFileData(name: '风中书简.epub', bytes: bytes),
    );
    expect(outcome.status, ImportStatus.imported, reason: outcome.message);
    final shelf = await repo.listShelf();
    final book = shelf.single.book;
    expect(book.title, '风中书简');
    expect(book.author, '林栖');
    expect(book.format, 'epub');
    expect(book.coverAssetId, isNotNull);
    expect(
      (await repo.getAssetBytesForIds([
        book.coverAssetId!,
      ]))[book.coverAssetId!],
      isNotNull,
    );
    final assets = await repo.getBookAssets(book.id);
    expect(assets, hasLength(2));

    final chapter = await repo.getChapter(book.id, 1);
    final blocks = chapter!.blocksJson;
    expect(blocks, contains('"t":"image"'));
    expect(blocks, contains('"t":"heading"'));

    await repo.saveProgress(
      bookId: book.id,
      chapterIndex: 0,
      blockIndex: 0,
      charOffset: 0,
      percent: 0.2,
      finished: false,
    );
    await repo.deleteBook(book.id);
    expect(await repo.listShelf(), isEmpty);
    expect(await db.select(db.books).get(), isEmpty);
    expect(await db.select(db.chapters).get(), isEmpty);
    expect(await db.select(db.bookAssets).get(), isEmpty);
    expect(await db.select(db.readingProgresses).get(), isEmpty);
    expect(await db.select(db.bookmarks).get(), isEmpty);
  });

  test('settings survive and invalid settings are ignored', () async {
    await repo.setSetting('reader_settings', '{"fontSize":22}');
    expect(await repo.getSetting('reader_settings'), '{"fontSize":22}');
    await repo.setSetting('reader_settings', '{"fontSize":24}');
    expect(await repo.getSetting('reader_settings'), '{"fontSize":24}');
    expect(await repo.getSetting('missing'), isNull);
  });

  test('unsupported and broken files return failed outcomes', () async {
    final pdf = await service.importFileData(
      ImportFileData(name: 'a.pdf', bytes: _utf8('pdf')),
    );
    expect(pdf.status, ImportStatus.failed);
    final epub = await service.importFileData(
      ImportFileData(name: 'broken.epub', bytes: _utf8('not a zip')),
    );
    expect(epub.status, ImportStatus.failed);
    expect(await repo.listShelf(), isEmpty);
  });

  test(
    'concurrent duplicate lazy EPUB imports keep the stored original',
    () async {
      final bytes = _lazyEpubBytes();
      expect(bytes.length, greaterThan(ImportService.lazyEpubThresholdBytes));
      final dir = await Directory.systemTemp.createTemp('moli_lazy_test');
      addTearDown(() => dir.delete(recursive: true));
      final booksDir = Directory('${dir.path}/books');
      final incoming1 = File('${dir.path}/incoming1.epub')
        ..writeAsBytesSync(bytes);
      final incoming2 = File('${dir.path}/incoming2.epub')
        ..writeAsBytesSync(bytes);

      // Two service instances: the digest lock is static, so they serialise.
      final outcomes = await Future.wait([
        service.importNativeFile(
          file: incoming1,
          displayName: '大部头.epub',
          booksDirectory: booksDir,
        ),
        ImportService(repo).importNativeFile(
          file: incoming2,
          displayName: '大部头.epub',
          booksDirectory: booksDir,
        ),
      ]);
      expect(outcomes.map((o) => o.status).toSet(), {
        ImportStatus.imported,
        ImportStatus.duplicate,
      }, reason: outcomes.map((o) => o.message).join(' / '));
      expect(await repo.listShelf(), hasLength(1));
      final imported = outcomes.firstWhere((o) => o.isSuccess);
      final book = await repo.getBook(imported.bookId!);
      expect(book, isNotNull);
      expect(book!.sourcePath, isNotNull);
      final stored = File(book.sourcePath!);
      expect(await stored.exists(), isTrue);
      expect(await stored.length(), bytes.length);
      expect(await stored.readAsBytes(), bytes);
      // Both incoming copies are consumed; no temp files are left behind.
      expect(await incoming1.exists(), isFalse);
      expect(await incoming2.exists(), isFalse);
      final leftovers = await booksDir.list().toList();
      expect(leftovers, hasLength(1));
      expect(leftovers.single.path, stored.path);
    },
  );

  test('concurrent duplicate TXT imports resolve to one book', () async {
    final bytes = _utf8('第一章 初见\n窗外的雨下了一整夜。\n第二章 再会\n春天来了。');
    final outcomes = await Future.wait([
      service.importFileData(ImportFileData(name: '《雨季》.txt', bytes: bytes)),
      ImportService(repo)
          .importFileData(ImportFileData(name: '副本.txt', bytes: bytes)),
    ]);
    expect(outcomes.map((o) => o.status).toSet(), {
      ImportStatus.imported,
      ImportStatus.duplicate,
    });
    expect(await repo.listShelf(), hasLength(1));
  });

  test(
    'an insert primary-key conflict maps to duplicate, not failure',
    () async {
      final bytes = _utf8('第一章 初见\n窗外的雨下了一整夜。');
      final first = await service.importFileData(
        ImportFileData(name: '《雨季》.txt', bytes: bytes),
      );
      expect(first.status, ImportStatus.imported, reason: first.message);
      final raced = await ImportService(_RacingRepository(db))
          .importFileData(ImportFileData(name: '副本.txt', bytes: bytes));
      expect(raced.status, ImportStatus.duplicate, reason: raced.message);
      expect(raced.title, '雨季');
      expect(await repo.listShelf(), hasLength(1));
    },
  );

  test(
    'large TXT imports via background isolate, bytes and native paths',
    () async {
      final text = _largeTxt('甲');
      final bytes = _utf8(text);
      expect(bytes.length, greaterThan(ImportService.txtIsolateThresholdBytes));
      final outcome = await service.importFileData(
        ImportFileData(name: '《大书甲》.txt', bytes: bytes),
      );
      expect(outcome.status, ImportStatus.imported, reason: outcome.message);
      expect(await repo.getChapterMetas(outcome.bookId!), hasLength(120));
      final duplicate = await service.importFileData(
        ImportFileData(name: '副本.txt', bytes: bytes),
      );
      expect(duplicate.status, ImportStatus.duplicate);

      final dir = await Directory.systemTemp.createTemp('moli_txt_test');
      addTearDown(() => dir.delete(recursive: true));
      final incoming = File('${dir.path}/incoming.txt')
        ..writeAsBytesSync(_utf8(_largeTxt('乙')));
      final native = await service.importNativeFile(
        file: incoming,
        displayName: '《大书乙》.txt',
        booksDirectory: Directory('${dir.path}/books'),
      );
      expect(native.status, ImportStatus.imported, reason: native.message);
      expect(await repo.getChapterMetas(native.bookId!), hasLength(120));
      expect(await incoming.exists(), isFalse);
      expect(await repo.listShelf(), hasLength(2));
    },
  );

  test('large whitespace-only TXT fails with a readable message', () async {
    final bytes = _utf8(' \n' * (600 * 1024));
    expect(bytes.length, greaterThan(ImportService.txtIsolateThresholdBytes));
    final outcome = await service.importFileData(
      ImportFileData(name: '空白.txt', bytes: bytes),
    );
    expect(outcome.status, ImportStatus.failed);
    expect(outcome.message, contains('没有在 TXT 里找到可阅读的文字'));
  });

  test(
    'lazy chapter reads reuse the cached archive until the book changes',
    () async {
      final dir = await Directory.systemTemp.createTemp('moli_cache_test');
      addTearDown(() async {
        await shutdownLazyEpubWorker();
        clearLazyEpubCache();
        await dir.delete(recursive: true);
      });
      final bytes = _lazyEpubBytes();
      final bookA = File('${dir.path}/a.epub')..writeAsBytesSync(bytes);
      final bookB = File('${dir.path}/b.epub')..writeAsBytesSync(bytes);
      clearLazyEpubCache();
      final opensBefore = lazyEpubArchiveOpenCount;

      Future<EpubLazyChapterContent> read(File file) =>
          readLazyEpubChapterCached(
            filePath: file.path,
            cacheKey: file.path,
            locator: 'OEBPS/c1.xhtml',
            chapterTitle: '第一章',
          );

      expect((await read(bookA)).blocks.single.text, contains('懒加载正文'));
      expect((await read(bookA)).blocks.single.text, contains('懒加载正文'));
      expect(lazyEpubArchiveOpenCount, opensBefore + 1);
      // Switching books evicts the single-slot cache and reopens.
      expect((await read(bookB)).blocks.single.text, contains('懒加载正文'));
      expect(lazyEpubArchiveOpenCount, opensBefore + 2);
      expect((await read(bookA)).blocks.single.text, contains('懒加载正文'));
      expect(lazyEpubArchiveOpenCount, opensBefore + 3);
      // A changed source invalidates the cached archive (mtime is the
      // portable change signal), so the next read reopens it.
      final modified = (await bookA.stat()).modified;
      await bookA.setLastModified(modified.add(const Duration(seconds: 2)));
      expect((await read(bookA)).blocks.single.text, contains('懒加载正文'));
      expect(lazyEpubArchiveOpenCount, opensBefore + 4);
      // A deleted source is never served from the cache. Windows cannot
      // unlink a file while the worker keeps its archive open, so release
      // the cache first there; on POSIX delete under the live cache also
      // proves the stat revalidation evicts it.
      if (Platform.isWindows) await clearLazyEpubWorkerCache();
      await bookA.delete();
      await expectLater(read(bookA), throwsA(isA<BookImportException>()));
    },
  );
}
