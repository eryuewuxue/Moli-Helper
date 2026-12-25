import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/data/storage_migration.dart';
import 'package:moli_reader/features/library/book_file_picker.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/epub_source_channel.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';

import 'fake_fd.dart';

/// 1.0.8 storage suite (D): referenced EPUBs are read from the
/// descriptor in place (pread, never reopened by path), so no
/// app-storage copy is made; the last-resort copy fallback says
/// so with its size and the release path; re-importing the
/// original of a copy-backed book migrates it to a reference
/// and deletes the copy, freeing its bytes, records intact.
class FakeSourceAccess extends EpubSourceAccess {
  final files = <String, File>{};
  final released = <String>[];
  var seekable = true;

  void register(String uri, File file) => files[uri] = file;

  @override
  Future<ExternalSourceCheck> check(String uri) async {
    final file = files[uri];
    if (file == null || !await file.exists()) {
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
  Future<String?> sha256(String uri) async =>
      (await sha256WithSize(uri)).digest;

  @override
  Future<ExternalSourceDigest> sha256WithSize(String uri) async {
    final file = files[uri];
    if (file == null || !await file.exists()) {
      return const ExternalSourceDigest.failure(ExternalDigestError.unreadable);
    }
    final digest = (await crypto.sha256.bind(file.openRead()).first).toString();
    return ExternalSourceDigest(digest: digest, size: await file.length());
  }

  @override
  Future<ExternalSourceFd?> openFd(String uri) async {
    final file = files[uri];
    if (file == null || !await file.exists()) return null;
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
    final temp = File(
      '${file.parent.path}/incoming-'
      '${DateTime.now().microsecondsSinceEpoch}-$displayName',
    );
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory booksDir;
  late AppDatabase db;
  late FakeSourceAccess access;
  late LibraryRepository repo;
  late ImportService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('moli108storage');
    booksDir = Directory('${tempDir.path}/books');
    await booksDir.create();
    db = AppDatabase(NativeDatabase.memory());
    access = FakeSourceAccess();
    repo = LibraryRepository(db, sourceAccess: access);
    service = ImportService(repo, sourceAccess: access);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => tempDir.path,
        );
  });

  tearDown(() async {
    await shutdownLazyEpubWorker();
    clearLazyEpubCache();
    await db.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  /// ~5 MB EPUB: past the 4 MB lazy threshold, so a copy-backed
  /// import keeps the whole file in the books directory.
  Future<File> writeBigEpub(String name) async {
    final file = File('${tempDir.path}/$name');
    await file.writeAsBytes(_epubBytes(paddingBytes: 5 * 1024 * 1024));
    return file;
  }

  Future<int> booksDirBytes() async {
    var total = 0;
    await for (final entity in booksDir.list(recursive: true)) {
      if (entity is File) total += await entity.length();
    }
    return total;
  }

  test('referenced EPUB imports with zero copied bytes', () async {
    final original = await writeBigEpub('原文件.epub');
    const uri = 'content://docs/big';
    access.register(uri, original);
    final outcome = await service.importReferencedBook(
      uri: uri,
      displayName: '原文件.epub',
      booksDirectory: booksDir,
    );
    expect(outcome.isSuccess, isTrue, reason: outcome.message);
    expect(outcome.message, isNull);
    final book = await repo.getBook(outcome.bookId!);
    expect(book!.sourcePath, uri);
    expect(await booksDirBytes(), 0, reason: 'no app-storage copy');
    final chapter = await repo.getChapter(book.id, 0);
    final loaded = await repo.loadChapterContent(book, chapter!);
    expect(loaded.blocks.map((b) => b.text).join(), contains('引用正文一'));
  });

  test('copy-backed book: re-importing original migrates to '
      'reference and releases the copy', () async {
    final original = await writeBigEpub('原文件.epub');
    final originalBytes = await original.length();
    // Simulate the 1.0.7 fallback copy: import from a private copy.
    final incoming = await original.copy('${tempDir.path}/incoming.epub');
    final first = await service.importNativeFile(
      file: incoming,
      displayName: '原文件.epub',
      booksDirectory: booksDir,
    );
    expect(first.isSuccess, isTrue, reason: first.message);
    final bookId = first.bookId!;
    var book = await repo.getBook(bookId);
    final copyPath = book!.sourcePath!;
    expect(copyPath, isNot(startsWith('content://')));
    expect(await File(copyPath).length(), originalBytes);
    expect(
      (await StorageMigration(repo).keptEpubCopies()).single.bytes,
      originalBytes,
    );
    // Records that must survive the migration.
    await repo.saveProgress(
      bookId: bookId,
      chapterIndex: 1,
      blockIndex: 0,
      charOffset: 3,
      percent: 0.5,
      finished: false,
    );
    await repo.addHighlight(
      bookId: bookId,
      chapterIndex: 0,
      blockIndex: 0,
      startOffset: 0,
      endOffset: 2,
      excerpt: '引用',
      colorArgb: 0xFFFFEB3B,
    );

    const uri = 'content://docs/original';
    access.register(uri, original);
    final migrated = await service.importReferencedBook(
      uri: uri,
      displayName: '原文件.epub',
      booksDirectory: booksDir,
    );
    expect(migrated.isSuccess, isTrue, reason: migrated.message);
    expect(migrated.message, contains('已改为直接引用手机里的原文件'));
    expect(migrated.message, contains('应用内副本已删除'));
    expect(
      migrated.message,
      contains('释放约 ${(originalBytes / 1048576).toStringAsFixed(1)} MB'),
    );
    book = await repo.getBook(bookId);
    expect(book!.sourcePath, uri);
    expect(await File(copyPath).exists(), isFalse, reason: 'copy deleted');
    expect(await booksDirBytes(), 0);
    expect(await StorageMigration(repo).keptEpubCopies(), isEmpty);
    expect(await original.exists(), isTrue, reason: 'user file untouched');
    final progress = await repo.getProgress(bookId);
    expect(progress!.chapterIndex, 1);
    expect(progress.charOffset, 3);
    expect(await repo.listHighlights(bookId), hasLength(1));
    // Still readable, now from the descriptor.
    final chapter = await repo.getChapter(bookId, 1);
    final loaded = await repo.loadChapterContent(book, chapter!);
    expect(loaded.blocks.map((b) => b.text).join(), contains('引用正文二'));

    // Re-importing the same document is a plain duplicate and
    // must not release the grant the shelf relies on; importing
    // the same content via a different document releases that
    // document's grant instead of leaking the slot.
    final duplicate = await service.importReferencedBook(
      uri: uri,
      displayName: '原文件.epub',
      booksDirectory: booksDir,
    );
    expect(duplicate.status, ImportStatus.duplicate);
    expect(access.released, isNot(contains(uri)));
    const otherUri = 'content://docs/original-copy';
    access.register(otherUri, original);
    final duplicateOther = await service.importReferencedBook(
      uri: otherUri,
      displayName: '原文件.epub',
      booksDirectory: booksDir,
    );
    expect(duplicateOther.status, ImportStatus.duplicate);
    expect(access.released, contains(otherUri));
  });

  test('non-seekable provider is refused without a retained copy', () async {
    final original = await writeBigEpub('云盘之书.epub');
    const uri = 'content://cloud/book';
    access.register(uri, original);
    access.seekable = false;
    final outcome = await service.importReferencedBook(
      uri: uri,
      displayName: '云盘之书.epub',
      booksDirectory: booksDir,
    );
    expect(outcome.isSuccess, isFalse);
    expect(outcome.failureKind, BookImportFailureKind.unreadable);
    expect(outcome.message, contains('保存到本地存储'));
    expect(await booksDir.list().length, 0);
    expect(await repo.listShelf(), isEmpty);
    expect(await StorageMigration(repo).keptEpubCopies(), isEmpty);
  });

  test(
    'controller: pending EPUB without persistent grant is refused',
    () async {
      final controller = LibraryController(
        repository: repo,
        importService: service,
      );
      addTearDown(controller.dispose);
      final original = await writeBigEpub('授权之书.epub');
      const uri = 'content://cloud/no-persistable-grant';
      access.register(uri, original);
      final outcomes = await controller.importNativeFiles([
        const PickedBookFile(
          name: '授权之书.epub',
          path: '',
          size: 1,
          uri: uri,
          pending: true,
          referenceable: true,
        ),
      ]);
      final outcome = outcomes.single;
      expect(outcome.isSuccess, isFalse);
      expect(outcome.failureKind, BookImportFailureKind.unreadable);
      expect(outcome.message, contains('无法长期授权'));
      expect(outcome.message, contains('保存到手机本地存储'));
      expect(await booksDir.list().length, 0);
      expect(await repo.listShelf(), isEmpty);
    },
  );
}
