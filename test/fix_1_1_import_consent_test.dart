import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_file_picker.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/epub_source_channel.dart';
import 'package:moli_reader/import/import_consent.dart';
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

/// Scripted consent answers; records every request so tests can assert that
/// the dialog was (or was not) shown, and with which flags.
class ScriptedPrompt extends ImportConsentPrompt {
  ScriptedPrompt(this.choices);

  final List<ImportConsentChoice> choices;
  final requests = <ImportConsentRequest>[];

  @override
  Future<ImportConsentChoice> ask(ImportConsentRequest request) async {
    requests.add(request);
    if (choices.isEmpty) {
      throw StateError('unexpected import consent prompt for ${request.name}');
    }
    return choices.removeAt(0);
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

  LibraryController newController(ScriptedPrompt prompt) {
    final controller = LibraryController(
      repository: repo,
      importService: service,
      consentPrompt: prompt,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  group('wire: pending 候选', () {
    test('decodeBatch keeps pending candidates (path 为空) and flags', () {
      final batch = NativeBookPicker.decodeBatch([
        pendingJson(
          '时间之书.epub',
          'content://docs/epub-a',
          size: 1234,
          referenceable: true,
        ),
        pendingJson(
          '笔记.txt',
          'content://docs/txt-a',
          size: 4321,
          referenceable: false,
        ),
        {
          'name': '旧格式.epub',
          'path': '/data/incoming/旧格式.epub',
          'size': 10,
          'uri': '',
          'persistable': false,
        },
      ]);
      expect(batch.failures, isEmpty);
      expect(batch.files, hasLength(3));
      expect(batch.files[0].isPending, isTrue);
      expect(batch.files[0].referenceable, isTrue);
      expect(batch.files[0].persistable, isFalse);
      expect(batch.files[0].isReferenced, isFalse);
      expect(batch.files[1].isPending, isTrue);
      expect(batch.files[1].referenceable, isFalse);
      expect(batch.files[2].isPending, isFalse);
      expect(batch.files[2].path, isNotEmpty);
    });

    test('persisted pending candidate 直接可引用（isReferenced 仍为 false）', () {
      final file = PickedBookFile(
        name: 'a.epub',
        path: '',
        size: 1,
        uri: 'content://docs/a',
        persistable: true,
        pending: true,
        referenceable: true,
      );
      expect(file.isPending, isTrue);
      // persistable + uri still satisfies the legacy getter; the pending
      // branch in _importPicked runs first, so the consent flow decides.
      expect(file.isReferenced, isTrue);
      expect(file.persistable, isTrue);
    });
  });

  group('外部选择/分享：先询问，再授权引用或复制', () {
    test('EPUB pending → 授权引用原文件（不复制）', () async {
      final epubFile = await writeEpub('时间之书.epub', title: '时间之书');
      final size = await epubFile.length();
      const uri = 'content://docs/epub-ref';
      access.register(uri, epubFile);
      final prompt = ScriptedPrompt([ImportConsentChoice.reference]);
      final controller = newController(prompt);
      pickBooksResult = [
        pendingJson('时间之书.epub', uri, size: size, referenceable: true),
      ];

      final outcomes = await controller.pickAndImport();

      expect(outcomes, hasLength(1));
      final outcome = outcomes.single;
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      expect(outcome.message, isNull);
      expect(takeCalls, [uri]);
      expect(prompt.requests, hasLength(1));
      expect(prompt.requests.single.name, '时间之书.epub');
      expect(prompt.requests.single.referenceable, isTrue);
      expect(prompt.requests.single.rebind, isFalse);
      expect(prompt.requests.single.sizeBytes, size);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, uri);
      expect(controller.allItems, hasLength(1));
      expect(controller.legacyKeptEpubCopies, isEmpty);
      final chapter = await repo.getChapter(book.id, 0);
      final loaded = await repo.loadChapterContent(book, chapter!);
      expect(loaded.blocks.map((b) => b.text).join(), contains('引用正文一'));
      // The original is read in place and left untouched.
      expect(await epubFile.exists(), isTrue);
    });

    test('已授权（persisted）的 EPUB：不再弹窗，也不重复 takePersistable', () async {
      final epubFile = await writeEpub('已授权.epub');
      const uri = 'content://docs/epub-persisted';
      access.register(uri, epubFile);
      final prompt = ScriptedPrompt(const []);
      final controller = newController(prompt);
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
      expect(prompt.requests, isEmpty);
      expect(takeCalls, isEmpty);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, uri);
    });

    test('EPUB pending → 选复制（小文件）：说明已读入书架，不谎称留了副本', () async {
      final epubFile = await writeEpub('小书.epub');
      const uri = 'content://docs/epub-copy-small';
      access.register(uri, epubFile);
      final prompt = ScriptedPrompt([ImportConsentChoice.copy]);
      final controller = newController(prompt);
      pickBooksResult = [
        pendingJson('小书.epub', uri, size: await epubFile.length()),
      ];

      final outcomes = await controller.pickAndImport();

      final outcome = outcomes.single;
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      expect(takeCalls, isEmpty);
      expect(outcome.message, contains('已复制并读入书架'));
      expect(outcome.message, isNot(contains('设置中重新选择')));
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, isNull);
      expect(controller.legacyKeptEpubCopies, isEmpty);
      expect(await epubFile.exists(), isTrue);
    });

    test('EPUB pending → 选复制（大文件）：保留应用内副本，提示可在设置释放', () async {
      final epubFile = await writeEpub(
        '大部头.epub',
        paddingBytes: 5 * 1024 * 1024,
      );
      const uri = 'content://docs/epub-copy-large';
      access.register(uri, epubFile);
      final prompt = ScriptedPrompt([ImportConsentChoice.copy]);
      final controller = newController(prompt);
      pickBooksResult = [
        pendingJson('大部头.epub', uri, size: await epubFile.length()),
      ];

      final outcomes = await controller.pickAndImport();

      final outcome = outcomes.single;
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      expect(outcome.message, contains('已复制一份到应用内'));
      expect(outcome.message, contains('设置中重新选择原文件'));
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, isNotNull);
      expect(book.sourcePath, startsWith(booksDir.path));
      expect(await File(book.sourcePath!).exists(), isTrue);
      expect(
        controller.legacyKeptEpubCopies.map((c) => c.bookId),
        contains(book.id),
      );
      expect(await epubFile.exists(), isTrue);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('takePersistable 被拒 → 明确回退复制，不静默失败', () async {
      takeGranted = false;
      final epubFile = await writeEpub('被拒.epub');
      const uri = 'content://docs/epub-refused';
      access.register(uri, epubFile);
      final prompt = ScriptedPrompt([ImportConsentChoice.reference]);
      final controller = newController(prompt);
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

    test('takePersistable 被拒（大文件）→ 回退复制并提示设置释放路径', () async {
      takeGranted = false;
      final epubFile = await writeEpub(
        '被拒大部头.epub',
        paddingBytes: 5 * 1024 * 1024,
      );
      const uri = 'content://docs/epub-refused-large';
      access.register(uri, epubFile);
      final prompt = ScriptedPrompt([ImportConsentChoice.reference]);
      final controller = newController(prompt);
      pickBooksResult = [
        pendingJson('被拒大部头.epub', uri, size: await epubFile.length()),
      ];

      final outcomes = await controller.pickAndImport();

      final outcome = outcomes.single;
      expect(outcome.isSuccess, isTrue, reason: outcome.message);
      expect(outcome.message, contains('该位置无法长期授权'));
      expect(outcome.message, contains('已改为复制一份到应用内'));
      expect(outcome.message, contains('设置中重新选择原文件'));
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, startsWith(booksDir.path));
      expect(
        controller.legacyKeptEpubCopies.map((c) => c.bookId),
        contains(book.id),
      );
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('用户取消：不导入、不取授权、不报失败', () async {
      final epubFile = await writeEpub('取消.epub');
      const uri = 'content://docs/epub-cancel';
      access.register(uri, epubFile);
      final prompt = ScriptedPrompt([ImportConsentChoice.cancel]);
      final controller = newController(prompt);
      pickBooksResult = [
        pendingJson('取消.epub', uri, size: await epubFile.length()),
      ];

      final outcomes = await controller.pickAndImport();

      expect(outcomes, isEmpty);
      expect(controller.allItems, isEmpty);
      expect(takeCalls, isEmpty);
      expect(prompt.requests, hasLength(1));
    });

    test('TXT pending：不申请长期授权；说明后读入书架（不保留副本）', () async {
      final txtFile = await writeTxt('笔记.txt');
      const uri = 'content://docs/txt-one';
      access.register(uri, txtFile);
      final prompt = ScriptedPrompt([ImportConsentChoice.importInPlace]);
      final controller = newController(prompt);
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
      expect(prompt.requests, hasLength(1));
      expect(prompt.requests.single.referenceable, isFalse);
      expect(takeCalls, isEmpty);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, isNull);
      final chapter = await repo.getChapter(book.id, 1);
      final loaded = await repo.loadChapterContent(book, chapter!);
      expect(loaded.blocks.map((b) => b.text).join(), contains('窗外的风很轻'));
      expect(await txtFile.exists(), isTrue);
    });

    test('TXT pending 取消：不导入', () async {
      final txtFile = await writeTxt('笔记.txt');
      const uri = 'content://docs/txt-cancel';
      access.register(uri, txtFile);
      final prompt = ScriptedPrompt([ImportConsentChoice.cancel]);
      final controller = newController(prompt);
      pickBooksResult = [
        pendingJson(
          '笔记.txt',
          uri,
          size: await txtFile.length(),
          referenceable: false,
        ),
      ];

      final outcomes = await controller.pickAndImport();

      expect(outcomes, isEmpty);
      expect(controller.allItems, isEmpty);
    });

    test('外部 VIEW/SEND（importNativeFiles）走同一套询问流程', () async {
      final epubFile = await writeEpub('分享来的.epub');
      const uri = 'content://docs/epub-share';
      access.register(uri, epubFile);
      final prompt = ScriptedPrompt([ImportConsentChoice.reference]);
      final controller = newController(prompt);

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
      expect(prompt.requests, hasLength(1));
      expect(takeCalls, [uri]);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, uri);
    });

    test('旧式带 path 条目不弹窗，照旧导入（向后兼容）', () async {
      final file = await writeTxt('旧路径.txt');
      final prompt = ScriptedPrompt(const []);
      final controller = newController(prompt);

      final outcomes = await controller.importNativeFiles([
        PickedBookFile(
          name: '旧路径.txt',
          path: file.path,
          size: await file.length(),
        ),
      ]);

      expect(outcomes.single.isSuccess, isTrue);
      expect(prompt.requests, isEmpty);
    });
  });

  group('重新关联原文件（设置→释放旧版副本）', () {
    Future<(String, File, String)> importOld() async {
      final first = await writeEpub('旧书.epub', title: '旧书');
      const oldUri = 'content://docs/old-home';
      access.register(oldUri, first);
      final imported = await service.importReferencedBook(
        uri: oldUri,
        displayName: '旧书.epub',
        booksDirectory: booksDir,
      );
      expect(imported.isSuccess, isTrue, reason: imported.message);
      return (imported.bookId!, first, oldUri);
    }

    Future<(File, String)> movedCopy(File first) async {
      final dir = Directory('${tempDir.path}/新位置');
      await dir.create(recursive: true);
      final second = await first.copy('${dir.path}/旧书.epub');
      const newUri = 'content://docs/new-home';
      access.register(newUri, second);
      return (second, newUri);
    }

    test('pickBooks 返回 pending → 询问后授权新位置并释放旧授权', () async {
      final (bookId, first, oldUri) = await importOld();
      final (second, newUri) = await movedCopy(first);
      final prompt = ScriptedPrompt([ImportConsentChoice.reference]);
      final controller = newController(prompt);
      pickBooksResult = [
        pendingJson('旧书.epub', newUri, size: await second.length()),
      ];

      final message = await controller.rebindBookSource(bookId);

      expect(message, isNull);
      expect(prompt.requests.single.rebind, isTrue);
      expect(takeCalls, [newUri]);
      expect(access.released, contains(oldUri));
      final book = await repo.getBook(bookId);
      expect(book!.sourcePath, newUri);
    });

    test('取消重新选择 → 返回已取消，不改 source', () async {
      final (bookId, first, oldUri) = await importOld();
      final (second, newUri) = await movedCopy(first);
      final prompt = ScriptedPrompt([ImportConsentChoice.cancel]);
      final controller = newController(prompt);
      pickBooksResult = [
        pendingJson('旧书.epub', newUri, size: await second.length()),
      ];

      final message = await controller.rebindBookSource(bookId);

      expect(message, '已取消重新选择');
      expect(takeCalls, isEmpty);
      final book = await repo.getBook(bookId);
      expect(book!.sourcePath, oldUri);
    });

    test('新位置无法长期授权 → 明确报错，不改 source', () async {
      takeGranted = false;
      final (bookId, first, oldUri) = await importOld();
      final (second, newUri) = await movedCopy(first);
      final prompt = ScriptedPrompt([ImportConsentChoice.reference]);
      final controller = newController(prompt);
      pickBooksResult = [
        pendingJson('旧书.epub', newUri, size: await second.length()),
      ];

      final message = await controller.rebindBookSource(bookId);

      expect(message, contains('不支持长期授权'));
      final book = await repo.getBook(bookId);
      expect(book!.sourcePath, oldUri);
    });

    test('重新选择的是 TXT → 说明只有 EPUB 可引用，不弹窗', () async {
      final (bookId, first, oldUri) = await importOld();
      final txt = await writeTxt('不是书.txt');
      const txtUri = 'content://docs/txt-rebind';
      access.register(txtUri, txt);
      final prompt = ScriptedPrompt(const []);
      final controller = newController(prompt);
      pickBooksResult = [
        pendingJson(
          '不是书.txt',
          txtUri,
          size: await txt.length(),
          referenceable: false,
        ),
      ];

      final message = await controller.rebindBookSource(bookId);

      expect(message, contains('只有 EPUB'));
      expect(prompt.requests, isEmpty);
      final book = await repo.getBook(bookId);
      expect(book!.sourcePath, oldUri);
    });
  });

  group('Editorial 权限对话框（NavigatorImportConsentPrompt）', () {
    Future<void> pumpHost(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
    }

    testWidgets('EPUB：授权引用（不复制）为主按钮，另有复制与取消', (tester) async {
      await pumpHost(tester);
      ImportConsentChoice? choice;
      unawaited(
        const NavigatorImportConsentPrompt()
            .ask(
              const ImportConsentRequest(
                name: '时间之书.epub',
                sizeBytes: 12 * 1024 * 1024,
                referenceable: true,
              ),
            )
            .then((value) => choice = value),
      );
      await tester.pumpAndSettle();

      expect(find.text('导入《时间之书.epub》'), findsOneWidget);
      expect(find.text('授权引用原文件（不复制）'), findsOneWidget);
      expect(find.text('复制一份（约 12.0 MB）'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);
      expect(find.textContaining('不复制、不占应用空间'), findsOneWidget);

      await tester.tap(find.text('授权引用原文件（不复制）'));
      await tester.pumpAndSettle();

      expect(choice, ImportConsentChoice.reference);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('EPUB：复制选项返回 copy', (tester) async {
      await pumpHost(tester);
      ImportConsentChoice? choice;
      unawaited(
        const NavigatorImportConsentPrompt()
            .ask(
              const ImportConsentRequest(
                name: '时间之书.epub',
                sizeBytes: 12 * 1024 * 1024,
                referenceable: true,
              ),
            )
            .then((value) => choice = value),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('复制一份（约 12.0 MB）'));
      await tester.pumpAndSettle();

      expect(choice, ImportConsentChoice.copy);
    });

    testWidgets('TXT：不提供授权引用，只说明不留副本、无需长期权限', (tester) async {
      await pumpHost(tester);
      ImportConsentChoice? choice;
      unawaited(
        const NavigatorImportConsentPrompt()
            .ask(
              const ImportConsentRequest(
                name: '笔记.txt',
                sizeBytes: 3 * 1024,
                referenceable: false,
              ),
            )
            .then((value) => choice = value),
      );
      await tester.pumpAndSettle();

      expect(find.text('导入《笔记.txt》'), findsOneWidget);
      expect(find.text('授权引用原文件（不复制）'), findsNothing);
      expect(find.text('复制一份（约 3.0 KB）'), findsNothing);
      expect(find.textContaining('不用申请长期文件权限'), findsOneWidget);
      expect(find.text('读入书架'), findsOneWidget);

      await tester.tap(find.text('读入书架'));
      await tester.pumpAndSettle();

      expect(choice, ImportConsentChoice.importInPlace);
    });

    testWidgets('重新关联：只给授权并重新关联 / 取消，不给复制', (tester) async {
      await pumpHost(tester);
      ImportConsentChoice? choice;
      unawaited(
        const NavigatorImportConsentPrompt()
            .ask(
              const ImportConsentRequest(
                name: '旧书.epub',
                sizeBytes: 2048,
                referenceable: true,
                rebind: true,
              ),
            )
            .then((value) => choice = value),
      );
      await tester.pumpAndSettle();

      expect(find.text('重新关联《旧书.epub》'), findsOneWidget);
      expect(find.text('授权并重新关联'), findsOneWidget);
      expect(find.textContaining('复制一份'), findsNothing);
      expect(find.text('取消'), findsOneWidget);

      await tester.tap(find.text('授权并重新关联'));
      await tester.pumpAndSettle();

      expect(choice, ImportConsentChoice.reference);
    });

    testWidgets('批次里显示第几本 / 共几本', (tester) async {
      await pumpHost(tester);
      ImportConsentChoice? choice;
      unawaited(
        const NavigatorImportConsentPrompt()
            .ask(
              const ImportConsentRequest(
                name: '第二本.epub',
                sizeBytes: 1024,
                referenceable: true,
                index: 2,
                total: 3,
              ),
            )
            .then((value) => choice = value),
      );
      await tester.pumpAndSettle();

      expect(find.text('第 2 本 · 共 3 本'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(choice, ImportConsentChoice.cancel);
    });
  });
}
