// Batch78: 阅读器/漫画/音频更多功能进入详情页 + TTS 竖三点
// （回到原文/进入详情页）。Batch79: 导入本地文件（音频/视频/
// 漫画进对应容器，第三方引用同支持）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart'
    show showMoliImportDrawer;
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/features/reader/tts_engine.dart';
import 'package:moli_reader/features/reader/tts_screen.dart';
import 'package:moli_reader/import/epub_source_channel.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart' show BookImportFailureKind;

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String key, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

class _FakeSourceAccess extends EpubSourceAccess {
  _FakeSourceAccess(this.files);
  final Map<String, Uint8List> files;

  @override
  Future<ExternalSourceCheck> check(String uri) async {
    final bytes = files[uri];
    return ExternalSourceCheck(
      exists: bytes != null,
      readable: bytes != null,
      size: bytes?.length ?? 0,
      hasPersistablePermission: true,
    );
  }

  @override
  Future<String?> sha256(String uri) async {
    final bytes = files[uri];
    if (bytes == null) return null;
    // 与 ImportService 字节摘要同口径由测试注入固定摘要。
    return 'fake-digest-${uri.hashCode.abs()}';
  }

  @override
  Future<ExternalSourceFd?> openFd(String uri) async => null;

  @override
  Future<void> closeFd(int fd) async {}

  @override
  Future<void> releasePersistable(String uri) async {}

  @override
  Future<String?> copyToTemp(String uri, String displayName) async {
    final bytes = files[uri];
    if (bytes == null) return null;
    final file = File(
      '${Directory.systemTemp.path}/moli_fake_${uri.hashCode.abs()}_$displayName',
    );
    await file.writeAsBytes(bytes);
    return file.path;
  }
}

Uint8List _png() {
  // 1x1 透明 PNG。
  return base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
  );
}

void main() {
  test('本地媒体分类与不支持格式', () {
    expect(localMediaTypeForExtension('.mp3'), 'audio');
    expect(localMediaTypeForExtension('.MP4'), 'video');
    expect(localMediaTypeForExtension('.cbz'), 'comic');
    expect(localMediaTypeForExtension('.png'), 'comic');
    expect(localMediaTypeForExtension('.avi'), isNull);
    expect(isSupportedLocalFileExtension('.epub'), isTrue);
  });

  test('导入本地音频/视频/漫画落书架 payload 与重复/不支持', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final service = ImportService(repo);
    final dir = await Directory.systemTemp.createTemp('moli_media_');
    addTearDown(() => dir.delete(recursive: true));

    final audio = await service.importFileData(
      ImportFileData(name: '星尘电台.mp3', bytes: Uint8List.fromList([1, 2, 3])),
      booksDirectory: dir,
    );
    expect(audio.isSuccess, isTrue, reason: '${audio.message}');
    final audioBook = await repo.getBook(audio.bookId!);
    expect(audioBook?.format, 'audio');
    expect(audioBook?.title, '星尘电台');
    final audioChapter = await repo.getChapter(audio.bookId!, 0);
    expect(audioChapter?.blocksJson, startsWith('audio:'));
    expect(audioChapter?.blocksJson, contains('.mp3'));

    final video = await service.importFileData(
      ImportFileData(
        name: '短剧第1集.mp4',
        bytes: Uint8List.fromList([4, 5, 6, 7]),
      ),
      booksDirectory: dir,
    );
    expect(video.isSuccess, isTrue);
    expect((await repo.getBook(video.bookId!))?.format, 'video');
    expect(
      (await repo.getChapter(video.bookId!, 0))?.blocksJson,
      startsWith('video:'),
    );

    // cbz 两页自然序解图。
    final archive = Archive()
      ..addFile(ArchiveFile('10.png', _png().length, _png()))
      ..addFile(ArchiveFile('2.png', _png().length, _png()))
      ..addFile(ArchiveFile('readme.txt', 3, [97, 98, 99]));
    final cbz = ZipEncoder().encode(archive);
    final comic = await service.importFileData(
      ImportFileData(name: '漫剧.cbz', bytes: Uint8List.fromList(cbz)),
      booksDirectory: dir,
    );
    expect(comic.isSuccess, isTrue, reason: '${comic.message}');
    expect((await repo.getBook(comic.bookId!))?.format, 'comic');
    final comicChapter = await repo.getChapter(comic.bookId!, 0);
    final pages = jsonDecode(comicChapter!.blocksJson.substring(6)) as List;
    expect(pages, hasLength(2));
    expect(await File(pages.first['url'] as String).exists(), isTrue);
    expect(
      await service.brokenReasonOf((await repo.getBook(comic.bookId!))!),
      isNull,
    );

    final dup = await service.importFileData(
      ImportFileData(name: '星尘电台.mp3', bytes: Uint8List.fromList([1, 2, 3])),
      booksDirectory: dir,
    );
    expect(dup.status, ImportStatus.duplicate);

    final avi = await service.importFileData(
      ImportFileData(name: '旧片.avi', bytes: Uint8List.fromList([1])),
      booksDirectory: dir,
    );
    expect(avi.status, ImportStatus.failed);
    expect(avi.failureKind, BookImportFailureKind.unsupported);

    // 容器分发：本地媒体进对应容器。
    expect(
      await buildReaderForBook(book: audioBook!, repository: repo),
      isA<Widget>(),
    );
    final shelf = await repo.listShelf();
    expect(
      shelf.map((e) => e.book.format),
      containsAll(['audio', 'video', 'comic']),
    );
  });

  test('第三方引用音频/漫画同支持', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final dir = await Directory.systemTemp.createTemp('moli_media_ref_');
    addTearDown(() => dir.delete(recursive: true));
    final access = _FakeSourceAccess({
      'content://media/audio1': Uint8List.fromList([9, 9, 9]),
      'content://media/pic1': _png(),
    });
    final service = ImportService(repo, sourceAccess: access);

    final audio = await service.importReferencedBook(
      uri: 'content://media/audio1',
      displayName: '有声书.m4a',
      booksDirectory: dir,
    );
    expect(audio.isSuccess, isTrue, reason: '${audio.message}');
    final book = await repo.getBook(audio.bookId!);
    expect(book?.format, 'audio');
    expect(book?.sourcePath, 'content://media/audio1');
    expect(
      (await repo.getChapter(audio.bookId!, 0))?.blocksJson,
      contains('content://media/audio1'),
    );

    final comic = await service.importReferencedBook(
      uri: 'content://media/pic1',
      displayName: '一页漫画.png',
      booksDirectory: dir,
    );
    expect(comic.isSuccess, isTrue, reason: '${comic.message}');
    expect((await repo.getBook(comic.bookId!))?.format, 'comic');
  });

  testWidgets('导入抽屉改名 + TTS 竖三点更多功能截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    const book = Book(
      id: 'b78',
      title: '重生都市仙帝',
      author: '十里剑神',
      format: 'txt',
      fileName: 'b78.txt',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '/tmp/b78.txt',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot78'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  key: const ValueKey('open-import'),
                  onPressed: () =>
                      showMoliImportDrawer(context, onImportBook: () async {}),
                  child: const Text('导入'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-import')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('导入本地文件'), findsOneWidget);
    await _shot(tester, 'shot78', 'batch79-import-local-file.png');
    await tester.tapAt(const Offset(206, 100));
    await tester.pump(const Duration(milliseconds: 400));

    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot78tts'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: TtsScreen(
            repository: repo,
            book: book,
            chapterIndex: 0,
            fromReader: true,
            chapterSource: TtsChapterSource(
              chapters: const [
                ChapterMeta(index: 0, title: '第23章', wordCount: 0),
              ],
              load: (_) async => const LoadedChapterContent(
                blocks: [ContentBlock.paragraph('张逸风笑了。')],
                assets: {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('tts-more')), findsOneWidget);
    expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tts-more')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('更多功能'), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-back-original')), findsOneWidget);
    expect(find.text('回到原文'), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-open-detail')), findsOneWidget);
    expect(find.text('进入详情页'), findsOneWidget);
    await _shot(tester, 'shot78tts', 'batch78-tts-more-menu.png');
  });
}
