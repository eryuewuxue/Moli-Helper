import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_file_picker.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/user_error.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/epub_source_channel.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';

import 'fake_fd.dart';

/// Fake SAF access backed by real temp files and real OS
/// descriptors, with knobs for the device failure modes:
/// provider SIZE=0 and non-seekable provider. (The 1.0.7
/// /proc/self/fd reopen break is fixed in 1.0.8 by reading the
/// descriptor itself; see fix_1_0_8_storage_test.)
class FakeSourceAccess extends EpubSourceAccess {
  final files = <String, File>{};
  final released = <String>[];
  var readable = true;
  var seekable = true;

  /// Declared size reported by check(); null = real length.
  int? declaredSize;

  /// When set, the digest pass fails with this error.
  ExternalDigestError? digestError;

  /// Digest without a counted size (fallback implementation shape).
  var digestSizeUnknown = false;

  var copyFails = false;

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
      size: declaredSize ?? await file.length(),
      hasPersistablePermission: true,
    );
  }

  @override
  Future<String?> sha256(String uri) async {
    final result = await sha256WithSize(uri);
    return result.digest;
  }

  @override
  Future<ExternalSourceDigest> sha256WithSize(String uri) async {
    if (digestError != null) {
      return ExternalSourceDigest.failure(digestError!);
    }
    final file = files[uri];
    if (file == null || !await file.exists() || !readable) {
      return const ExternalSourceDigest.failure(ExternalDigestError.unreadable);
    }
    final length = await file.length();
    if (length == 0) {
      return const ExternalSourceDigest.failure(ExternalDigestError.empty);
    }
    final digest = (await crypto.sha256.bind(file.openRead()).first).toString();
    return ExternalSourceDigest(
      digest: digest,
      size: digestSizeUnknown ? null : length,
    );
  }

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
    if (copyFails) return null;
    final file = files[uri];
    if (file == null || !await file.exists()) return null;
    final temp = File(
      '${file.parent.path}/incoming-${DateTime.now().microsecondsSinceEpoch}-$displayName',
    );
    await file.copy(temp.path);
    return temp.path;
  }
}

Uint8List _epubBytes({String title = '引用之书', int paddingBytes = 0}) {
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
        '<dc:title>$title</dc:title><dc:creator>测试作者</dc:creator>'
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

String _txtBook() {
  final buffer = StringBuffer('书名：本地之书\n作者：测试\n');
  for (var c = 1; c <= 5; c++) {
    buffer.writeln('第$c章 标题$c');
    for (var i = 0; i < 20; i++) {
      buffer.writeln('他推开门，看见窗外的风很轻，桌上放着一封没有署名的信，慢慢地走了出去。');
    }
  }
  return buffer.toString();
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
    tempDir = await Directory.systemTemp.createTemp('moli107import');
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

  Future<File> writeEpub(
    String name, {
    String title = '引用之书',
    int paddingBytes = 0,
  }) async {
    final file = File('${tempDir.path}/$name');
    await file.writeAsBytes(
      _epubBytes(title: title, paddingBytes: paddingBytes),
    );
    return file;
  }

  group('全线断回归：picker 路由', () {
    test('isReferenced: local path always wins over uri+persistable', () {
      // The exact 1.0.6 TXT shape that broke every in-app import:
      // copied local path AND uri+persistable.
      const copiedTxt = PickedBookFile(
        name: 'a.txt',
        path: '/data/incoming/a.txt',
        size: 10,
        uri: 'content://docs/a',
        persistable: true,
      );
      expect(copiedTxt.isReferenced, isFalse);
      const copiedEpub = PickedBookFile(
        name: 'a.epub',
        path: '/data/incoming/a.epub',
        size: 10,
        uri: 'content://docs/a',
        persistable: true,
      );
      expect(copiedEpub.isReferenced, isFalse);
      const referenced = PickedBookFile(
        name: 'a.epub',
        path: '',
        size: 10,
        uri: 'content://docs/a',
        persistable: true,
      );
      expect(referenced.isReferenced, isTrue);
      const noGrant = PickedBookFile(
        name: 'a.epub',
        path: '',
        size: 10,
        uri: 'content://docs/a',
      );
      expect(noGrant.isReferenced, isFalse);
    });

    test('controller: TXT with path+uri+persistable imports locally', () async {
      // Referenced access is broken/unregistered on purpose: if the
      // controller routed this through the reference path (the 1.0.6
      // bug), the import would fail exactly like on device.
      final controller = LibraryController(
        repository: repo,
        importService: service,
      );
      addTearDown(controller.dispose);
      final file = File('${tempDir.path}/incoming-本地之书.txt');
      await file.writeAsString(_txtBook());
      final outcomes = await controller.importNativeFiles([
        PickedBookFile(
          name: '本地之书.txt',
          path: file.path,
          size: await file.length(),
          uri: 'content://docs/txt1',
          persistable: true,
        ),
      ]);
      expect(
        outcomes.single.isSuccess,
        isTrue,
        reason: outcomes.single.message,
      );
      expect(controller.allItems, hasLength(1));
      final book = await repo.getBook(outcomes.single.bookId!);
      final chapter = await repo.getChapter(book!.id, 1);
      final loaded = await repo.loadChapterContent(book, chapter!);
      expect(loaded.blocks.map((b) => b.text).join(), contains('窗外的风很轻'));
    });

    test(
      'controller: EPUB with local path imports locally (fixture)',
      () async {
        final controller = LibraryController(
          repository: repo,
          importService: service,
        );
        addTearDown(controller.dispose);
        final incoming = File('${tempDir.path}/incoming-sample.epub');
        await File('test/fixtures/sample_epub.epub').copy(incoming.path);
        final outcomes = await controller.importNativeFiles([
          PickedBookFile(
            name: 'sample_epub.epub',
            path: incoming.path,
            size: await incoming.length(),
            uri: 'content://docs/sample',
            persistable: true,
          ),
        ]);
        expect(
          outcomes.single.isSuccess,
          isTrue,
          reason: outcomes.single.message,
        );
        expect(controller.allItems, hasLength(1));
        expect(
          (await repo.getChapterMetas(outcomes.single.bookId!)).length,
          greaterThan(0),
        );
      },
    );

    test(
      'controller: referenced EPUB reads descriptor in place, no copy',
      () async {
        final controller = LibraryController(
          repository: repo,
          importService: service,
        );
        addTearDown(controller.dispose);
        final epubFile = await writeEpub('引用之书.epub');
        const uri = 'content://docs/book1';
        access.register(uri, epubFile);
        final outcomes = await controller.importNativeFiles([
          PickedBookFile(
            name: '引用之书.epub',
            path: '',
            size: await epubFile.length(),
            uri: uri,
            persistable: true,
          ),
        ]);
        final outcome = outcomes.single;
        expect(outcome.isSuccess, isTrue, reason: outcome.message);
        // 1.0.8: the descriptor is read with pread, never reopened
        // by path, so no app-storage copy is made.
        expect(outcome.message, isNull);
        final book = await repo.getBook(outcome.bookId!);
        expect(book!.sourcePath, uri);
        final chapter = await repo.getChapter(book.id, 0);
        final loaded = await repo.loadChapterContent(book, chapter!);
        expect(loaded.blocks.map((b) => b.text).join(), contains('引用正文一'));
        // The user's file is untouched.
        expect(await epubFile.exists(), isTrue);
      },
    );

    test('controller: one bad book does not lose the batch', () async {
      final controller = LibraryController(
        repository: repo,
        importService: service,
      );
      addTearDown(controller.dispose);
      final bad = File('${tempDir.path}/incoming-bad.epub');
      await bad.writeAsBytes(List<int>.filled(2048, 0x41));
      final good = File('${tempDir.path}/incoming-good.txt');
      await good.writeAsString(_txtBook());
      final outcomes = await controller.importNativeFiles([
        PickedBookFile(name: 'bad.epub', path: bad.path, size: 2048),
        PickedBookFile(
          name: '本地之书.txt',
          path: good.path,
          size: await good.length(),
        ),
      ]);
      expect(outcomes, hasLength(2));
      expect(outcomes[0].status, ImportStatus.failed);
      expect(outcomes[0].failureKind, BookImportFailureKind.parse);
      expect(outcomes[1].isSuccess, isTrue, reason: outcomes[1].message);
      expect(controller.allItems, hasLength(1));
    });
  });

  group('size=0 不判空（实际字节为准）', () {
    test(
      'declared SIZE=0 with counted bytes imports, real size kept',
      () async {
        final epubFile = await writeEpub('引用之书.epub');
        const uri = 'content://docs/size0';
        access.register(uri, epubFile);
        access.declaredSize = 0;
        final outcome = await service.importReferencedBook(
          uri: uri,
          displayName: '引用之书.epub',
          booksDirectory: booksDir,
        );
        expect(outcome.isSuccess, isTrue, reason: outcome.message);
        final book = await repo.getBook(outcome.bookId!);
        expect(book!.sourceBytes, await epubFile.length());
        expect(await service.brokenReasonOf(book), isNull);
      },
    );

    test('unknown size (no counted bytes) still imports, not broken', () async {
      final epubFile = await writeEpub('引用之书.epub');
      const uri = 'content://docs/size-unknown';
      access.register(uri, epubFile);
      access.declaredSize = 0;
      access.digestSizeUnknown = true;
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '引用之书.epub',
        booksDirectory: booksDir,
      );
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourceBytes, 0);
      expect(await service.brokenReasonOf(book), isNull);
    });

    test('really empty file: kind=empty, clean message', () async {
      final empty = File('${tempDir.path}/空.epub');
      await empty.writeAsBytes(const []);
      const uri = 'content://docs/empty';
      access.register(uri, empty);
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '空.epub',
        booksDirectory: booksDir,
      );
      expect(outcome.status, ImportStatus.failed);
      expect(outcome.failureKind, BookImportFailureKind.empty);
      expect(outcome.message, contains('空'));
    });

    test('oversize counted bytes: kind=tooLarge', () async {
      final epubFile = await writeEpub('大书.epub');
      const uri = 'content://docs/too-large';
      access.register(uri, epubFile);
      access.digestError = ExternalDigestError.tooLarge;
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '大书.epub',
        booksDirectory: booksDir,
      );
      expect(outcome.status, ImportStatus.failed);
      expect(outcome.failureKind, BookImportFailureKind.tooLarge);
      expect(outcome.message, contains('太大了'));
    });
  });

  group('引用失败降级复制（能用优先）', () {
    test('non-seekable EPUB copies into app storage and imports', () async {
      final epubFile = await writeEpub('引用之书.epub');
      const uri = 'content://cloud/book1';
      access.register(uri, epubFile);
      access.seekable = false;
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '引用之书.epub',
        booksDirectory: booksDir,
      );
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      expect(outcome.message, contains('已复制到应用内存储'));
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, startsWith(booksDir.path));
      expect(await File(book.sourcePath!).exists(), isTrue);
      expect(book.sourceBytes, await epubFile.length());
      // Second attempt: duplicate, no second copy left behind.
      final again = await service.importReferencedBook(
        uri: uri,
        displayName: '引用之书.epub',
        booksDirectory: booksDir,
      );
      expect(again.status, ImportStatus.duplicate);
      expect(await booksDir.list().length, 1);
    });

    test('non-seekable without booksDirectory keeps clear refusal', () async {
      final epubFile = await writeEpub('引用之书.epub');
      const uri = 'content://cloud/book1';
      access.register(uri, epubFile);
      access.seekable = false;
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '引用之书.epub',
      );
      expect(outcome.status, ImportStatus.failed);
      expect(outcome.failureKind, BookImportFailureKind.unreadable);
      expect(outcome.message, contains('保存到本地存储'));
    });

    test('corrupt EPUB: parse failure, no fallback copy wasted', () async {
      final bad = File('${tempDir.path}/坏书.epub');
      await bad.writeAsBytes(List<int>.filled(4096, 0x42));
      const uri = 'content://docs/bad';
      access.register(uri, bad);
      final outcome = await service.importReferencedBook(
        uri: uri,
        displayName: '坏书.epub',
        booksDirectory: booksDir,
      );
      expect(outcome.status, ImportStatus.failed);
      expect(outcome.failureKind, BookImportFailureKind.parse);
      expect(outcome.message, isNot(contains('Exception')));
      expect(await booksDir.list().length, 0);
    });

    test(
      'broken referenced book heals via fallback copy, progress kept',
      () async {
        final epubFile = await writeEpub('引用之书.epub');
        const uri = 'content://docs/book1';
        access.register(uri, epubFile);
        final first = await service.importReferencedBook(
          uri: uri,
          displayName: '引用之书.epub',
          booksDirectory: booksDir,
        );
        expect(first.isSuccess, isTrue, reason: first.message);
        final bookId = first.bookId!;
        await repo.saveProgress(
          bookId: bookId,
          chapterIndex: 1,
          blockIndex: 0,
          charOffset: 3,
          percent: 0.5,
          finished: false,
        );
        // User deletes the referenced file, then re-imports the same
        // book from a provider that cannot be read in place. Reuse
        // the exact bytes (ZIP timestamps drift the digest).
        final originalBytes = await epubFile.readAsBytes();
        await epubFile.delete();
        final moved = File('${tempDir.path}/moved.epub');
        await moved.writeAsBytes(originalBytes);
        const newUri = 'content://cloud/moved';
        access.register(newUri, moved);
        access.seekable = false;
        final healed = await service.importReferencedBook(
          uri: newUri,
          displayName: 'moved.epub',
          booksDirectory: booksDir,
        );
        expect(healed.isSuccess, isTrue, reason: healed.message);
        expect(healed.bookId, bookId);
        final book = await repo.getBook(bookId);
        expect(book!.sourcePath, startsWith(booksDir.path));
        expect(await File(book.sourcePath!).exists(), isTrue);
        expect(await service.brokenReasonOf(book), isNull);
        final progress = await repo.getProgress(bookId);
        expect(progress!.chapterIndex, 1);
        expect(progress.charOffset, 3);
      },
    );
  });

  test('referenced TXT parses straight from the descriptor', () async {
    final txtFile = File('${tempDir.path}/本地之书.txt');
    await txtFile.writeAsString(_txtBook());
    const uri = 'content://docs/txt-fd';
    access.register(uri, txtFile);
    final outcome = await service.importReferencedBook(
      uri: uri,
      displayName: '本地之书.txt',
      booksDirectory: booksDir,
    );
    expect(outcome.isSuccess, isTrue, reason: outcome.message);
    final book = await repo.getBook(outcome.bookId!);
    expect(book!.sourcePath, isNull);
    expect(await txtFile.exists(), isTrue);
  });

  test(
    'rebind from non-seekable provider heals via app-storage copy',
    () async {
      final epubFile = await writeEpub('引用之书.epub');
      const uri = 'content://docs/book1';
      access.register(uri, epubFile);
      final first = await service.importReferencedBook(
        uri: uri,
        displayName: '引用之书.epub',
        booksDirectory: booksDir,
      );
      expect(first.isSuccess, isTrue, reason: first.message);
      final originalBytes = await epubFile.readAsBytes();
      await epubFile.delete();
      final moved = File('${tempDir.path}/moved.epub');
      await moved.writeAsBytes(originalBytes);
      const newUri = 'content://cloud/moved';
      access.register(newUri, moved);
      access.seekable = false;
      final healed = await service.rebindBookSource(
        bookId: first.bookId!,
        uri: newUri,
        displayName: 'moved.epub',
        booksDirectory: booksDir,
      );
      expect(healed.isSuccess, isTrue, reason: healed.message);
      final book = await repo.getBook(first.bookId!);
      expect(book!.sourcePath, startsWith(booksDir.path));
      expect(await service.brokenReasonOf(book), isNull);
    },
  );

  group('大 EPUB 路径与上限', () {
    test('231MB fits single/batch ceilings and takes the lazy path', () {
      const mib = 1024 * 1024;
      // Single-file ceiling 600MB, batch ceiling 2GB (native side):
      // two 231MB books fit both.
      expect(231 * mib, lessThan(ImportService.maxImportBytes));
      expect(2 * 231 * mib, lessThan(2 * 1024 * mib));
      // Above the 4MB lazy threshold, so the 128MB eager budget
      // never applies; lazy decompression ceiling is 8GB total /
      // 256MB per entry, far above a 231MB illustrated book.
      expect(231 * mib, greaterThan(ImportService.lazyEpubThresholdBytes));
      expect(EpubArchiveBudget.eager.maxTotalBytes, 128 * mib);
      expect(EpubArchiveBudget.lazy.maxTotalBytes, greaterThan(231 * mib));
      expect(EpubArchiveBudget.lazy.maxEntryBytes, greaterThan(231 * mib ~/ 2));
    });

    test(
      '>lazy-threshold EPUB: referenced without copy, local lazy copy',
      () async {
        final big = await writeEpub('大部头.epub', paddingBytes: 6 * 1024 * 1024);
        expect(
          await big.length(),
          greaterThan(ImportService.lazyEpubThresholdBytes),
        );
        const uri = 'content://docs/big';
        access.register(uri, big);
        final referenced = await service.importReferencedBook(
          uri: uri,
          displayName: '大部头.epub',
          booksDirectory: booksDir,
        );
        expect(referenced.isSuccess, isTrue, reason: referenced.message);
        final refBook = await repo.getBook(referenced.bookId!);
        expect(refBook!.sourcePath, uri);
        expect(await booksDir.list().length, 0);

        // Same shape through the local path (fallback/native): lazy
        // index only, original moved into the books directory.
        final big2 = await writeEpub(
          '大部头二.epub',
          title: '大部头二',
          paddingBytes: 6 * 1024 * 1024,
        );
        final local = await service.importNativeFile(
          file: big2,
          displayName: '大部头二.epub',
          booksDirectory: booksDir,
        );
        expect(local.isSuccess, isTrue, reason: local.message);
        final localBook = await repo.getBook(local.bookId!);
        expect(localBook!.sourcePath, startsWith(booksDir.path));
        expect((await repo.getChapterMetas(local.bookId!)).length, 2);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });

  group('真实样本两条路', () {
    test('fixture EPUB + synthetic TXT via native local path', () async {
      final epubIncoming = File('${tempDir.path}/incoming-sample.epub');
      await File('test/fixtures/sample_epub.epub').copy(epubIncoming.path);
      final epubOutcome = await service.importNativeFile(
        file: epubIncoming,
        displayName: 'sample_epub.epub',
        booksDirectory: booksDir,
      );
      expect(epubOutcome.isSuccess, isTrue, reason: epubOutcome.message);

      final txtIncoming = File('${tempDir.path}/incoming-本地之书.txt');
      await txtIncoming.writeAsString(_txtBook());
      final txtOutcome = await service.importNativeFile(
        file: txtIncoming,
        displayName: '本地之书.txt',
        booksDirectory: booksDir,
      );
      expect(txtOutcome.isSuccess, isTrue, reason: txtOutcome.message);
      expect((await repo.listShelf()).length, 2);
    });
  });

  group('错误透传可区分且不被 sanitize 吞', () {
    test('empty/tooLarge/unreadable/parse messages survive the UI', () async {
      final messages = <String>{};

      final empty = File('${tempDir.path}/空.epub');
      await empty.writeAsBytes(const []);
      access.register('content://docs/empty', empty);
      final emptyOutcome = await service.importReferencedBook(
        uri: 'content://docs/empty',
        displayName: '空.epub',
        booksDirectory: booksDir,
      );
      messages.add(emptyOutcome.message!);

      final epubFile = await writeEpub('大书.epub');
      access.register('content://docs/big', epubFile);
      access.digestError = ExternalDigestError.tooLarge;
      final bigOutcome = await service.importReferencedBook(
        uri: 'content://docs/big',
        displayName: '大书.epub',
        booksDirectory: booksDir,
      );
      access.digestError = null;
      messages.add(bigOutcome.message!);

      access.seekable = false;
      final unreadableOutcome = await service.importReferencedBook(
        uri: 'content://docs/big',
        displayName: '大书.epub',
      );
      access.seekable = true;
      messages.add(unreadableOutcome.message!);

      final bad = File('${tempDir.path}/坏书.epub');
      await bad.writeAsBytes(List<int>.filled(4096, 0x42));
      access.register('content://docs/bad', bad);
      final parseOutcome = await service.importReferencedBook(
        uri: 'content://docs/bad',
        displayName: '坏书.epub',
        booksDirectory: booksDir,
      );
      messages.add(parseOutcome.message!);

      // Four distinguishable reasons…
      expect(messages, hasLength(4));
      expect(emptyOutcome.failureKind, BookImportFailureKind.empty);
      expect(bigOutcome.failureKind, BookImportFailureKind.tooLarge);
      expect(unreadableOutcome.failureKind, BookImportFailureKind.unreadable);
      expect(parseOutcome.failureKind, BookImportFailureKind.parse);
      // …and none collapses to the generic device message.
      for (final message in messages) {
        expect(sanitizeUserMessage(message, '导入失败，请确认文件完整后重试。'), message);
      }
    });
  });
}
