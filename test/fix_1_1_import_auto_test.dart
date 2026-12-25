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
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/epub_source_channel.dart';
import 'package:moli_reader/import/import_service.dart';

import 'fake_fd.dart';

/// Fake SAF access backed by real temp files and real OS descriptors
/// (same fixture shape as fix_1_0_7_import_test.dart).
class FakeSourceAccess extends EpubSourceAccess {
  final files = <String, File>{};
  final released = <String>[];
  var readable = true;
  var seekable = true;
  int? declaredSize;
  ExternalDigestError? digestError;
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

/// Wire shape the Android side now returns for a picked/shared document:
/// only a pending candidate, no grant persisted and no copy made yet.
Map<String, Object?> pendingJson(
  String name,
  String uri, {
  required int size,
  bool referenceable = true,
  bool persisted = false,
}) => {
  'name': name,
  'path': '',
  'size': size,
  'uri': uri,
  'persistable': persisted,
  'pending': true,
  'referenceable': referenceable,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const nativeChannel = MethodChannel('com.moli.reader/native_files');
  late Directory tempDir;
  late Directory booksDir;
  late AppDatabase db;
  late FakeSourceAccess access;
  late LibraryRepository repo;
  late ImportService service;
  late List<Map<String, Object?>> pickBooksResult;
  late List<String> takeCalls;
  var takeGranted = true;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('moli111consent');
    booksDir = Directory('${tempDir.path}${Platform.pathSeparator}moli_books');
    db = AppDatabase(NativeDatabase.memory());
    access = FakeSourceAccess();
    repo = LibraryRepository(db, sourceAccess: access);
    service = ImportService(repo, sourceAccess: access);
    pickBooksResult = <Map<String, Object?>>[];
    takeCalls = <String>[];
    takeGranted = true;

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDir.path,
    );
    messenger.setMockMethodCallHandler(nativeChannel, (call) async {
      switch (call.method) {
        case 'pickBooks':
          return pickBooksResult;
        case 'takePersistable':
          final args = (call.arguments as Map).cast<String, Object?>();
          takeCalls.add(args['uri'] as String);
          return takeGranted;
      }
      return null;
    });
  });

  tearDown(() async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(nativeChannel, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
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

  Future<File> writeTxt(String name) async {
    final file = File('${tempDir.path}/$name');
    await file.writeAsString(_txtBook());
    return file;
  }

  LibraryController newController() {
    final controller = LibraryController(
      repository: repo,
      importService: service,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  group('pending 导入自动授权，无二次授权弹窗', () {
    test('EPUB：自动 takePersistable 并直接引用，原文件不改动', () async {
      final epubFile = await writeEpub('时间之书.epub', title: '时间之书');
      final size = await epubFile.length();
      const uri = 'content://docs/epub-auto-reference';
      access.register(uri, epubFile);
      final controller = newController();
      pickBooksResult = [
        pendingJson('时间之书.epub', uri, size: size, referenceable: true),
      ];

      final outcomes = await controller.pickAndImport();

      expect(outcomes, hasLength(1));
      final outcome = outcomes.single;
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      expect(outcome.message, isNull);
      expect(takeCalls, [uri]);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, uri);
      expect(controller.allItems, hasLength(1));
      expect(controller.legacyKeptEpubCopies, isEmpty);
      final chapter = await repo.getChapter(book.id, 0);
      final loaded = await repo.loadChapterContent(book, chapter!);
      expect(loaded.blocks.map((b) => b.text).join(), contains('引用正文一'));
      expect(await epubFile.exists(), isTrue);
    });

    test('已持久授权的 EPUB：不重复 takePersistable，直接引用', () async {
      final epubFile = await writeEpub('已授权.epub');
      const uri = 'content://docs/epub-persisted';
      access.register(uri, epubFile);
      final controller = newController();
      pickBooksResult = [
        pendingJson(
          '已授权.epub',
          uri,
          size: await epubFile.length(),
          persisted: true,
        ),
      ];

      final outcomes = await controller.pickAndImport();

      final outcome = outcomes.single;
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      expect(takeCalls, isEmpty);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, uri);
    });

    test('系统拒绝持久授权：不弹窗阻断，自动回退复制并说明', () async {
      takeGranted = false;
      final epubFile = await writeEpub('被拒.epub');
      const uri = 'content://docs/epub-auto-refused';
      access.register(uri, epubFile);
      final controller = newController();
      pickBooksResult = [
        pendingJson('被拒.epub', uri, size: await epubFile.length()),
      ];

      final outcomes = await controller.pickAndImport();

      final outcome = outcomes.single;
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      expect(takeCalls, [uri]);
      expect(outcome.message, contains('该位置无法长期授权'));
      expect(outcome.message, contains('已改为读入书架'));
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, isNull);
      expect(await epubFile.exists(), isTrue);
    });

    test('TXT pending：不申请长期授权，直接读入书架且不保留副本', () async {
      final txtFile = await writeTxt('笔记.txt');
      const uri = 'content://docs/txt-one';
      access.register(uri, txtFile);
      final controller = newController();
      pickBooksResult = [
        pendingJson(
          '笔记.txt',
          uri,
          size: await txtFile.length(),
          referenceable: false,
        ),
      ];

      final outcomes = await controller.pickAndImport();

      final outcome = outcomes.single;
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      expect(takeCalls, isEmpty);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, isNull);
      final chapter = await repo.getChapter(book.id, 1);
      final loaded = await repo.loadChapterContent(book, chapter!);
      expect(loaded.blocks.map((b) => b.text).join(), contains('窗外的风很轻'));
      expect(await txtFile.exists(), isTrue);
    });

    test('第三方 VIEW/SEND 分享的 EPUB 同样自动授权引用', () async {
      final epubFile = await writeEpub('分享来的.epub');
      const uri = 'content://docs/epub-share';
      access.register(uri, epubFile);
      final controller = newController();

      final outcomes = await controller.importNativeFiles([
        PickedBookFile(
          name: '分享来的.epub',
          path: '',
          size: await epubFile.length(),
          uri: uri,
          pending: true,
          referenceable: true,
        ),
      ]);

      final outcome = outcomes.single;
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      expect(takeCalls, [uri]);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, uri);
    });
  });

  group('重新关联原文件也自动授权，无二次弹窗', () {
    Future<(String, File)> importOld() async {
      final first = await writeEpub('旧书.epub', title: '旧书');
      const oldUri = 'content://docs/old-home';
      access.register(oldUri, first);
      final imported = await service.importReferencedBook(
        uri: oldUri,
        displayName: '旧书.epub',
        booksDirectory: booksDir,
      );
      expect(imported.isSuccess, isTrue, reason: imported.message);
      return (imported.bookId!, first);
    }

    test('pickBooks 返回 pending → 自动授权新位置并释放旧授权', () async {
      final (bookId, first) = await importOld();
      final dir = Directory('${tempDir.path}/新位置');
      await dir.create(recursive: true);
      final second = await first.copy('${dir.path}/旧书.epub');
      const newUri = 'content://docs/new-home';
      access.register(newUri, second);
      final controller = newController();
      pickBooksResult = [
        pendingJson('旧书.epub', newUri, size: await second.length()),
      ];

      final message = await controller.rebindBookSource(bookId);

      expect(message, isNull);
      expect(takeCalls, [newUri]);
      expect(access.released, contains('content://docs/old-home'));
      final book = await repo.getBook(bookId);
      expect(book!.sourcePath, newUri);
    });

    test('新位置无法长期授权 → 明确报错且不改 source', () async {
      takeGranted = false;
      final (bookId, first) = await importOld();
      final dir = Directory('${tempDir.path}/新位置');
      await dir.create(recursive: true);
      final second = await first.copy('${dir.path}/旧书.epub');
      const newUri = 'content://docs/new-home-refused';
      access.register(newUri, second);
      final controller = newController();
      pickBooksResult = [
        pendingJson('旧书.epub', newUri, size: await second.length()),
      ];

      final message = await controller.rebindBookSource(bookId);

      expect(message, contains('不支持长期授权'));
      final book = await repo.getBook(bookId);
      expect(book!.sourcePath, 'content://docs/old-home');
    });
  });
}
