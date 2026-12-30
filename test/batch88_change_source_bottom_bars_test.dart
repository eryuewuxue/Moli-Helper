import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/change_source.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _bookScript(
  String id,
  String name, {
  String author = '天蚕土豆',
  String chapterPrefix = '第',
}) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门" }] };
async function search(key, page) {
  return [{ id: "b1", title: "斗破苍穹", author: "$author", latest: "第3章" }];
}
async function explore(categoryId, filters, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [1, 2, 3].map(i => ({ id: "c" + i, title: "$chapterPrefix" + i + "章 标题" + i }));
}
async function getContent(chapter, item) { return "正文。"; }
''';

const _comicScript = '''
var config = { id: "com.demo.comic88", name: "漫画源", version: "1.0.0",
  type: "comic", categories: [{ id: "hot", title: "热门" }] };
async function search(key, page) {
  return [{ id: "m1", title: "斗破苍穹", author: "天蚕土豆" }];
}
async function explore(categoryId, filters, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [{ id: "c1", title: "第1话" }, { id: "c2", title: "第2话" }];
}
async function getContent(chapter, item) {
  return { images: ["https://example.com/p1.jpg"] };
}
''';

Future<void> _shoot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

double _dx(WidgetTester tester, Finder finder) => tester.getCenter(finder).dx;

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
  });

  tearDown(() async {
    MoliAppearance.mode.value = MoliAppearanceMode.system;
    await db.close();
  });

  test('parseExtensionBookId / matchChapterIndex 对齐规则', () {
    expect(parseExtensionBookId('ext:com.a:item:1')?.extensionId, 'com.a');
    expect(parseExtensionBookId('ext:com.a:item:1')?.itemId, 'item:1');
    expect(parseExtensionBookId('local-1'), isNull);

    const chapters = [
      ExtensionChapter(id: 'v', title: '第一卷', isVolume: true),
      ExtensionChapter(id: '1', title: '第1章 陨落'),
      ExtensionChapter(id: '2', title: '第2章 斗气'),
      ExtensionChapter(id: '3', title: '第3章 客人'),
    ];
    // 标题全等优先。
    expect(
      matchChapterIndex(oldTitle: '第2章 斗气', oldIndex: 0, chapters: chapters),
      2,
    );
    // 标题不同按章号对齐。
    expect(
      matchChapterIndex(oldTitle: '第3章', oldIndex: 0, chapters: chapters),
      3,
    );
    // 无标题无章号按旧下标钳制且跳过卷行。
    expect(matchChapterIndex(oldTitle: '', oldIndex: 0, chapters: chapters), 1);
    expect(
      matchChapterIndex(oldTitle: '尾声', oldIndex: 99, chapters: chapters),
      3,
    );
  });

  test('跨扩展换源：同名同作者候选、迁移进度书签划线、删旧留新', () async {
    final extA = await store.importScript(_bookScript('com.a', '甲源'));
    await store.importScript(_bookScript('com.b', '乙源'));
    await store.importScript(
      _bookScript('com.c', '丙源', author: '别人'),
    ); // 作者不同排除
    await store.importScript(_comicScript); // 漫画类型不混入书籍换源

    final item = (await store.search(extA, '斗破', 1)).single;
    final chapters = await store.getChapters(extA, item);
    final oldId = await store.addToShelf(extA, item, chapters);
    await repo.saveProgress(
      bookId: oldId,
      chapterIndex: 1,
      blockIndex: 3,
      charOffset: 10,
      percent: 0.5,
      finished: false,
    );
    await repo.addBookmark(
      bookId: oldId,
      chapterIndex: 2,
      blockIndex: 0,
      charOffset: 0,
      chapterTitle: '第3章 标题3',
      excerpt: '摘录',
    );
    await repo.addHighlight(
      bookId: oldId,
      chapterIndex: 1,
      blockIndex: 1,
      startOffset: 0,
      endOffset: 4,
      excerpt: '划线句',
      colorArgb: 0xFFFFFF00,
      note: '笔记',
    );
    final oldBook = (await repo.getBook(oldId))!;

    final candidates = await searchChangeSources(
      store,
      title: oldBook.title,
      author: oldBook.author,
      currentExtensionId: 'com.a',
      currentItemId: item.id,
    );
    expect(candidates.map((c) => c.extension.config.id), ['com.b', 'com.a']);
    expect(candidates.last.isCurrent, isTrue);

    final result = await switchBookSource(
      store: store,
      repository: repo,
      oldBook: oldBook,
      candidate: candidates.first,
      currentChapterIndex: 1,
      currentChapterTitle: '第2章 标题2',
    );
    expect(result.bookId, 'ext:com.b:b1');
    expect(result.chapterIndex, 1);
    expect(await repo.getBook(oldId), isNull);
    expect(await store.isOnShelf('com.b', 'b1'), isTrue);
    final progress = await repo.getProgress(result.bookId);
    expect(progress?.chapterIndex, 1);
    final bookmarks = await repo.listBookmarks(result.bookId);
    expect(bookmarks.single.chapterIndex, 2);
    expect(bookmarks.single.excerpt, '摘录');
    final highlights = await repo.listHighlights(result.bookId);
    expect(highlights.single.chapterIndex, 1);
    expect(highlights.single.note, '笔记');

    // 漫画换源只搜漫画扩展。
    final comicCandidates = await searchChangeSources(
      store,
      title: '斗破苍穹',
      author: '天蚕土豆',
      currentExtensionId: 'com.other',
      currentItemId: 'x',
      type: 'comic',
    );
    expect(comicCandidates.map((c) => c.extension.config.id), [
      'com.demo.comic88',
    ]);
  });

  testWidgets('阅读器底栏：目录|界面|换源|日夜|设置', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(
      () => repo.insertParsedBook(
        ParsedBook(
          id: 'local88',
          title: '茉莉测试书',
          author: '作者',
          format: 'txt',
          fileName: 'test.txt',
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [
                for (var i = 0; i < 16; i++)
                  ContentBlock.paragraph('茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气。' * 4),
              ],
            ),
          ],
        ),
      ),
    );
    final book = await repo.getBook('local88');
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) =>
            RepaintBoundary(key: const ValueKey('shot'), child: child),
        home: ReaderScreen(book: book!, repository: repo),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tapAt(const Offset(206, 450));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    for (final label in ['目录', '界面', '换源', '夜间', '设置']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(
      _dx(tester, find.text('目录')),
      lessThan(_dx(tester, find.text('界面'))),
    );
    expect(
      _dx(tester, find.text('界面')),
      lessThan(_dx(tester, find.text('换源'))),
    );
    expect(
      _dx(tester, find.text('换源')),
      lessThan(_dx(tester, find.text('夜间'))),
    );
    expect(
      _dx(tester, find.text('夜间')),
      lessThan(_dx(tester, find.text('设置'))),
    );
    await _shoot(tester, 'batch88-reader-bottom-bar.png');
  });

  testWidgets('漫画底栏：目录|滚动|换源|日夜|设置，无条漫字样', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late Book book;
    late Uint8List png;
    await tester.runAsync(() async {
      final ext = await store.importScript(_comicScript);
      final item = (await store.search(ext, '', 1)).single;
      final chapters = await store.getChapters(ext, item);
      final bookId = await store.addToShelf(ext, item, chapters);
      book = (await repo.getBook(bookId))!;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 412, 560),
        Paint()..color = const Color(0xFF7FB2E5),
      );
      final image = await recorder.endRecording().toImage(412, 560);
      png = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
          .asUint8List();
    });
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, child) =>
              RepaintBoundary(key: const ValueKey('shot'), child: child),
          home: ComicReaderScreen(
            book: book,
            repository: repo,
            debugImages: const [ComicImage(url: 'https://example.com/p1.jpg')],
            debugImageBytes: png,
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tapAt(const Offset(206, 450));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('条漫'), findsNothing);
    for (final label in ['目录', '滚动', '换源', '夜间', '设置']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(
      _dx(tester, find.text('目录')),
      lessThan(_dx(tester, find.text('滚动'))),
    );
    expect(
      _dx(tester, find.text('滚动')),
      lessThan(_dx(tester, find.text('换源'))),
    );
    expect(
      _dx(tester, find.text('换源')),
      lessThan(_dx(tester, find.text('夜间'))),
    );
    expect(
      _dx(tester, find.text('夜间')),
      lessThan(_dx(tester, find.text('设置'))),
    );
    await _shoot(tester, 'batch88-comic-bottom-bar.png');

    // 设置抽屉翻页方式同样改名滚动。
    await tester.tap(find.byKey(const ValueKey('comic-menu-button')));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('翻页方式'), findsOneWidget);
    // 底栏与设置 pill 各一个「滚动」。
    expect(find.text('滚动'), findsNWidgets(2));
    expect(find.text('条漫'), findsNothing);
    await _shoot(tester, 'batch88-comic-settings.png');
  });
}
