import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/native.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/import/diagnostic_log.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/epub_source_channel.dart';
import 'package:moli_reader/import/fd_file_handle.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/import/pick_batch.dart';
import 'package:moli_reader/import/text_encoding.dart';

import 'fake_fd.dart';

/// 1.0.9 data/import suite (D组):
/// * fd short reads throw instead of silently truncating;
/// * diagnostic log text is sanitised (no URIs/paths);
/// * EPUB text entries reuse the TXT encoding recogniser
///   (GBK EPUBs no longer shelve as mojibake);
/// * native pick batches isolate per-file failures;
/// * import progress events fire per book;
/// * re-importing a book with a healthy app-storage copy does
///   not copy the whole file again to discover "duplicate";
/// * reader native channel contract (volume keys/keep-on).
class CountingSourceAccess extends EpubSourceAccess {
  final files = <String, File>{};
  var seekable = true;
  var copyCount = 0;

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
  Future<void> releasePersistable(String uri) async {}

  @override
  Future<String?> copyToTemp(String uri, String displayName) async {
    copyCount++;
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

Uint8List epubBytes({required bool gbkChapter}) {
  final archive = Archive();
  void add(String name, List<int> bytes) =>
      archive.add(ArchiveFile.bytes(name, bytes));
  void addText(String name, String text) => add(name, utf8.encode(text));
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
        '<dc:title>编码之书</dc:title><dc:creator>测试作者</dc:creator>'
        '</metadata>'
        '<manifest><item id="c1" href="c1.xhtml" '
        'media-type="application/xhtml+xml"/></manifest>'
        '<spine><itemref idref="c1"/></spine></package>',
  );
  const body =
      '第一章 风起青萍之末。江湖夜雨十年灯，桃李春风一杯酒。'
      '这是一个足够长的段落，用来让编码识别有把握地区分简体中文与乱码，'
      '也让章节解析能产出真实正文而不是空章。';
  final chapter =
      '<?xml version="1.0" encoding="${gbkChapter ? 'gbk' : 'utf-8'}"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>第一章</title>'
      '</head><body><h1>第一章</h1><p>$body</p></body></html>';
  add(
    'OEBPS/c1.xhtml',
    gbkChapter ? gbk.encode(chapter) : utf8.encode(chapter),
  );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('fd short read', () {
    late Directory tempDir;
    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('moli109fd');
    });
    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    test('readAllFdBytes throws when EOF precedes declared size', () async {
      final file = File('${tempDir.path}/short.txt');
      await file.writeAsBytes(List.filled(10, 0x61));
      final fd = openRealFd(file);
      try {
        expect(
          () => readAllFdBytes(fd, 20),
          throwsA(isA<FileSystemException>()),
        );
        // Exact length still reads cleanly.
        expect(readAllFdBytes(fd, 10), hasLength(10));
      } finally {
        closeRealFd(fd);
      }
    });

    test('FdFileHandle.readInto throws on truncated document', () async {
      final file = File('${tempDir.path}/short.epub');
      await file.writeAsBytes(List.filled(8, 0x62));
      final fd = openRealFd(file);
      final handle = FdFileHandle(fd, 64);
      try {
        expect(
          () => handle.readInto(Uint8List(64)),
          throwsA(isA<FileSystemException>()),
        );
      } finally {
        handle.closeSync();
        closeRealFd(fd);
      }
    });
  });

  group('diagnostic log sanitising', () {
    test('strips content URIs and absolute paths, caps length', () {
      final cleaned = sanitizeLogText(
        'open content://com.android.externalstorage.documents/tree/'
        'primary%3ABooks failed at /data/user/0/com.moli.reader/files/'
        'books/abc.epub and /storage/emulated/0/Books/x.txt',
      );
      expect(cleaned, isNot(contains('content://')));
      expect(cleaned, isNot(contains('/data/user')));
      expect(cleaned, isNot(contains('/storage')));
      expect(cleaned, contains('<uri>'));
      expect(cleaned, contains('<path>'));
      expect(sanitizeLogText('x' * 500).length, lessThanOrEqualTo(301));
      // Ordinary prose with slashes survives.
      expect(sanitizeLogText('merge/overwrite restore'), contains('merge/'));
    });
  });

  group('EPUB encoding', () {
    const prose =
        '江湖夜雨十年灯，桃李春风一杯酒。这是一个足够长的简体中文段落，'
        '用来验证编码识别不会把 GBK 误判成 Big5，也不会静默产生乱码。';

    test('declared GBK markup decodes as Chinese, not mojibake', () {
      final bytes = Uint8List.fromList(
        gbk.encode('<?xml version="1.0" encoding="gbk"?><p>$prose</p>'),
      );
      final text = decodeEpubText(bytes);
      expect(text, contains(prose));
      expect(text, isNot(contains('\uFFFD')));
    });

    test('GBK mislabelled as UTF-8 still decodes via recogniser', () {
      final bytes = Uint8List.fromList(
        gbk.encode('<?xml version="1.0" encoding="utf-8"?><p>$prose</p>'),
      );
      expect(decodeEpubText(bytes), contains(prose));
    });

    test('clean UTF-8 takes the fast path unchanged', () {
      const markup = '<?xml version="1.0" encoding="utf-8"?><p>你好，世界。</p>';
      expect(decodeEpubText(Uint8List.fromList(utf8.encode(markup))), markup);
    });

    test('unrecognisable bytes throw strict, degrade lenient', () {
      final junk = Uint8List.fromList([
        for (var i = 0; i < 512; i++) (i * 37 + 0x80) & 0xFF,
      ]);
      expect(() => decodeEpubText(junk), throwsA(isA<BookImportException>()));
      expect(decodeEpubText(junk, strict: false), isNotEmpty);
    });

    test('GBK chapter EPUB parses with readable text end to end', () {
      final parsed = EpubParser.parse(
        bytes: epubBytes(gbkChapter: true),
        fileName: '编码之书.epub',
        fileHash: 'gbk-epub-hash',
      );
      expect(parsed.chapters, isNotEmpty);
      final text = parsed.chapters.first.blocks.map((b) => b.text).join();
      expect(text, contains('江湖夜雨十年灯'));
      expect(text, isNot(contains('\uFFFD')));
    });
  });

  group('pick batch isolation (Dart side)', () {
    test('error entries split out and map to failure outcomes', () {
      final split = splitPickBatch([
        {
          'path': '/tmp/a.txt',
          'uri': '',
          'persistable': false,
          'name': 'a.txt',
          'size': 10,
        },
        {
          'path': '',
          'uri': '',
          'persistable': false,
          'name': 'big.epub',
          'size': 0,
          'error': '「big.epub」太大了，已跳过',
          'errorCode': 'too_large',
        },
        {
          'path': '',
          'uri': 'content://docs/b',
          'persistable': true,
          'name': 'b.epub',
          'size': 20,
        },
        {
          'path': '',
          'uri': '',
          'persistable': false,
          'name': 'empty.txt',
          'size': 0,
          'error': '「empty.txt」是空的或无法读取，已跳过',
          'errorCode': 'empty',
        },
      ]);
      expect(split.picked, hasLength(2));
      expect(split.failures, hasLength(2));
      expect(split.failures[0].name, 'big.epub');
      expect(
        split.failures[0].toOutcome().failureKind,
        BookImportFailureKind.tooLarge,
      );
      expect(
        split.failures[1].toOutcome().failureKind,
        BookImportFailureKind.empty,
      );
      expect(split.failures[0].toOutcome().status, ImportStatus.failed);
    });
  });

  group('import progress + copy免复制', () {
    late Directory tempDir;
    late Directory booksDir;
    late AppDatabase db;
    late CountingSourceAccess access;
    late LibraryRepository repo;
    late ImportService service;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('moli109data');
      booksDir = Directory('${tempDir.path}/books');
      await booksDir.create();
      db = AppDatabase(NativeDatabase.memory());
      access = CountingSourceAccess();
      repo = LibraryRepository(db, sourceAccess: access);
      service = ImportService(repo, sourceAccess: access);
    });

    tearDown(() async {
      await db.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    test('importFiles emits started/finished per book in order', () async {
      final viaCallback = <ImportProgress>[];
      final viaStream = <ImportProgress>[];
      final sub = service.progressEvents.listen(viaStream.add);
      final outcomes = await service.importFiles(
        [
          ImportFileData(
            name: '甲.txt',
            bytes: Uint8List.fromList(utf8.encode('第一章 甲\n甲的正文。')),
          ),
          ImportFileData(
            name: '乙.txt',
            bytes: Uint8List.fromList(utf8.encode('第一章 乙\n乙的正文。')),
          ),
        ],
        booksDirectory: booksDir,
        onProgress: viaCallback.add,
      );
      await pumpEventQueue();
      await sub.cancel();
      expect(outcomes.every((o) => o.isSuccess), isTrue);
      expect(viaCallback.map((p) => '${p.index}/${p.total} ${p.phase.name}'), [
        '1/2 started',
        '1/2 finished',
        '2/2 started',
        '2/2 finished',
      ]);
      expect(viaCallback[1].outcome?.isSuccess, isTrue);
      expect(viaCallback[1].fraction, 0.5);
      expect(viaCallback[3].fraction, 1.0);
      expect(viaStream, hasLength(4));
    });

    test('non-seekable EPUB: refused twice, never copied', () async {
      // Since 9e4ff18 the private-copy fallback is removed on
      // purpose: a document that cannot be read in place is
      // refused with guidance, and retrying it must not copy
      // the whole book either.
      final original = File('${tempDir.path}/原文件.epub');
      await original.writeAsBytes(epubBytes(gbkChapter: false));
      const uri = 'content://docs/nonseekable';
      access.register(uri, original);
      access.seekable = false;

      for (var attempt = 0; attempt < 2; attempt++) {
        final outcome = await service.importReferencedBook(
          uri: uri,
          displayName: '原文件.epub',
          booksDirectory: booksDir,
        );
        expect(outcome.status, ImportStatus.failed);
        expect(outcome.failureKind, BookImportFailureKind.unreadable);
        expect(outcome.message, contains('保存到本地存储'));
      }
      expect(access.copyCount, 0, reason: 'must not copy the book');
      expect(await booksDir.list().length, 0);
      expect(await repo.listShelf(), isEmpty);
    });
  });
}
