import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_file_picker.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/import/text_encoding.dart';

import 'fake_fd.dart';

/// C组 1.0.11：导入排队丢失窗口、引用书懒 EPUB worker 缓存、
/// 低危卫生（SVG url 空格、编码错误文案）。
Uint8List _epubBytes(String title) {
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
        'media-type="application/xhtml+xml"/></manifest>'
        '<spine><itemref idref="c1"/></spine></package>',
  );
  addText(
    'OEBPS/c1.xhtml',
    '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>第一章</title>'
        '</head><body><h1>第一章</h1><p>$title 的懒加载正文。</p></body></html>',
  );
  return ZipEncoder().encodeBytes(archive);
}

String _txtBook(String title) => '第一章 开始\n${'$title 的正文内容，足够长的一段文字。\n' * 20}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('lazy EPUB worker cache', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('moli111c');
    });

    tearDown(() async {
      await shutdownLazyEpubWorker();
      clearLazyEpubCache();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    test(
      'referenced fd chapters reuse one archive; caller fd may close',
      () async {
        final file = File('${tempDir.path}/ref.epub')
          ..writeAsBytesSync(_epubBytes('引用书'));
        final size = await file.length();

        Future<EpubLazyChapterContent> read(String key) async {
          final fd = openRealFd(file);
          try {
            return await readLazyEpubChapterCached(
              fd: fd,
              size: size,
              cacheKey: key,
              locator: 'OEBPS/c1.xhtml',
              chapterTitle: '第一章',
            );
          } finally {
            // Caller closes its descriptor after every chapter,
            // exactly like LibraryRepository.loadChapterContent;
            // the worker's duplicate must keep the cache alive.
            closeRealFd(fd);
          }
        }

        final first = await read('book1|content://docs/ref');
        expect(first.blocks.last.text, contains('引用书'));
        final opensAfterFirst = lazyEpubArchiveOpenCount;

        final second = await read('book1|content://docs/ref');
        expect(second.blocks.last.text, contains('引用书'));
        expect(
          lazyEpubArchiveOpenCount,
          opensAfterFirst,
          reason: 'second chapter must not reopen the ZIP',
        );

        // A different book evicts and reopens.
        await read('book2|content://docs/other');
        expect(lazyEpubArchiveOpenCount, opensAfterFirst + 1);

        // Explicit clear closes the duplicate; next read reopens.
        await clearLazyEpubWorkerCache();
        await read('book2|content://docs/other');
        expect(lazyEpubArchiveOpenCount, opensAfterFirst + 2);
      },
    );

    test('file-path chapters reuse one archive across calls', () async {
      final file = File('${tempDir.path}/local.epub')
        ..writeAsBytesSync(_epubBytes('本地书'));

      Future<EpubLazyChapterContent> read() => readLazyEpubChapterCached(
        filePath: file.path,
        cacheKey: 'book3|${file.path}',
        locator: 'OEBPS/c1.xhtml',
        chapterTitle: '第一章',
      );

      expect((await read()).blocks.last.text, contains('本地书'));
      final opens = lazyEpubArchiveOpenCount;
      expect((await read()).blocks.last.text, contains('本地书'));
      expect(lazyEpubArchiveOpenCount, opens);
    });

    test('a failed chapter clears the cache and keeps the kind', () async {
      final file = File('${tempDir.path}/err.epub')
        ..writeAsBytesSync(_epubBytes('错误书'));
      final size = await file.length();

      Future<EpubLazyChapterContent> read(String locator) async {
        final fd = openRealFd(file);
        try {
          return await readLazyEpubChapterCached(
            fd: fd,
            size: size,
            cacheKey: 'book4|content://docs/err',
            locator: locator,
            chapterTitle: '第一章',
          );
        } finally {
          closeRealFd(fd);
        }
      }

      await read('OEBPS/c1.xhtml');
      final opens = lazyEpubArchiveOpenCount;
      await expectLater(
        read('OEBPS/missing.xhtml'),
        throwsA(isA<BookImportException>()),
      );
      // Poisoned-cache guard: the next good read reopens.
      await read('OEBPS/c1.xhtml');
      expect(lazyEpubArchiveOpenCount, opens + 1);
    });
  });

  group('import queue', () {
    late Directory tempDir;
    late AppDatabase db;
    late LibraryController controller;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('moli111cq');
      db = AppDatabase(NativeDatabase.memory());
      final repo = LibraryRepository(db);
      controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => tempDir.path,
          );
    });

    tearDown(() async {
      controller.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.moli.reader/native_files'),
            null,
          );
      await db.close();
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    Future<PickedBookFile> writeTxt(String name, String title) async {
      final file = File('${tempDir.path}/$name');
      await file.writeAsString(_txtBook(title));
      return PickedBookFile(
        name: name,
        path: file.path,
        size: await file.length(),
      );
    }

    test('share arriving mid-import completes with its own outcomes', () async {
      final a = await writeTxt('a.txt', '甲书');
      final b = await writeTxt('b.txt', '乙书');
      // Do not await the first: the second arrives while the
      // first import is running and must queue, not vanish or
      // return an empty outcome list.
      final futureA = controller.importNativeFiles([a]);
      final futureB = controller.importNativeFiles([b]);
      final outcomesA = await futureA;
      final outcomesB = await futureB;
      expect(outcomesA.single.status, ImportStatus.imported);
      expect(outcomesB.single.status, ImportStatus.imported);
      expect(
        controller.allItems.map((e) => e.book.title),
        containsAll(['a', 'b']),
      );
    });

    test('share arriving during picker import is drained afterwards', () async {
      final picked = await writeTxt('picked.txt', '选书');
      final shared = await writeTxt('shared.txt', '分享书');
      final pickerGate = Completer<void>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.moli.reader/native_files'),
            (call) async {
              if (call.method == 'pickBooks') {
                await pickerGate.future;
                return [
                  {
                    'path': picked.path,
                    'uri': '',
                    'persistable': false,
                    'name': picked.name,
                    'size': picked.size,
                  },
                ];
              }
              return null;
            },
          );

      final pickFuture = controller.pickAndImport();
      // The picker is still open (import flag held); a share
      // intent lands now. The old code queued it and nobody
      // ever drained the queue after a picker import.
      final shareFuture = controller.importNativeFiles([shared]);
      pickerGate.complete();

      final pickOutcomes = await pickFuture;
      expect(pickOutcomes.single.status, ImportStatus.imported);
      final shareOutcomes = await shareFuture.timeout(
        const Duration(seconds: 10),
      );
      expect(shareOutcomes.single.status, ImportStatus.imported);
      expect(
        controller.allItems.map((e) => e.book.title),
        containsAll(['picked', 'shared']),
      );
    });
  });

  group('low hygiene', () {
    test('SVG style with url( #id) keeps the attribute', () {
      final svg =
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<defs><linearGradient id="g"/></defs>'
          '<rect style="fill:url( #g)" width="10" height="10"/>'
          '</svg>';
      final cleaned = utf8.decode(sanitiseSvgBytes(utf8.encode(svg)));
      expect(cleaned, contains('url( #g)'));
    });

    test('SVG style with external url is still stripped', () {
      final svg =
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<rect style="fill:url( https://example.com/x.png )" '
          'width="10" height="10"/></svg>';
      final cleaned = utf8.decode(sanitiseSvgBytes(utf8.encode(svg)));
      expect(cleaned, isNot(contains('example.com')));
      expect(cleaned, isNot(contains('style=')));
    });

    test('garble rejection does not call an EPUB a TXT', () {
      // UTF-16LE BOM + mostly control characters trips _checked.
      final bytes = BytesBuilder()
        ..add([0xFF, 0xFE])
        ..add([
          for (var i = 0; i < 200; i++) ...[0x01, 0x00],
        ]);
      expect(
        () => decodeBookText(bytes.toBytes()),
        throwsA(
          isA<BookImportException>().having(
            (e) => e.message,
            'message',
            allOf(contains('这本书'), isNot(contains('TXT'))),
          ),
        ),
      );
    });
  });
}
