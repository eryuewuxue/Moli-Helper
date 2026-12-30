import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _comicScript = '''
var config = {
  id: "com.demo.comic", name: "示例漫画", version: "1.0.0", type: "comic",
  icon: "🎨", homepage: "https://example.com",
  categories: [{ id: "hot", title: "热门" }],
  search: { placeholder: "搜漫画名", hotKeywords: ["示例"] }
};
const COMICS = [
  { id: "m1", title: "星尘旅人", author: "画师甲", kind: "冒险", tags: ["热血", "连载"],
    latest: "第12话", intro: "少年与星尘兽一起旅行，在每一座浮岛上收集失落的星图碎片。" },
  { id: "m2", title: "海边小镇", author: "画师乙", kind: "日常", latest: "完结" }
];
async function search(key, page) { return COMICS; }
async function explore(categoryId, filters, page) { return COMICS; }
async function getDetail(item) { return item; }
async function getChapters(item) {
  return Array.from({length: 12}, (_, i) => ({ id: "ch" + i, title: "第" + (i+1) + "话" }));
}
async function getContent(chapter, item) {
  return { images: [
    "https://example.com/p1.jpg",
    { url: "/p2.jpg", headers: { Referer: "https://example.com/" } },
    { src: "https://example.com/p3.jpg", referer: "https://example.com/" }
  ]};
}
''';

Future<Uint8List> _panelPng(int seed) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const size = Size(412, 560);
  final paint = Paint()
    ..shader = ui.Gradient.linear(
      Offset.zero,
      Offset(size.width, size.height),
      [Color(0xFF7FB2E5).withValues(alpha: 1), const Color(0xFF2F5D8A)],
    );
  canvas.drawRect(Offset.zero & size, paint);
  final circle = Paint()..color = Colors.white.withValues(alpha: 0.85);
  canvas.drawCircle(Offset(110 + seed * 60, 170), 62, circle);
  canvas.drawRect(
    Rect.fromLTWH(40, 360, 332, 26),
    Paint()..color = Colors.white.withValues(alpha: 0.55),
  );
  canvas.drawRect(
    Rect.fromLTWH(40, 402, 250, 26),
    Paint()..color = Colors.white.withValues(alpha: 0.4),
  );
  final image = await recorder.endRecording().toImage(412, 560);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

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

void main() {
  test('comic 契约解析：images/数组/对象/相对 URL/headers', () {
    final base = Uri.parse('https://example.com/comic/');
    final a = parseComicImages({
      'images': [
        'https://cdn.example.com/1.jpg',
        {
          'url': '2.jpg',
          'headers': {'Referer': 'https://example.com/'},
        },
        {'src': '3.jpg', 'referer': 'https://example.com/x'},
        '',
        42,
      ],
    }, base: base)!;
    expect(a.length, 3);
    expect(a[1].url, 'https://example.com/comic/2.jpg');
    expect(a[1].headers['Referer'], 'https://example.com/');
    expect(a[2].headers['Referer'], 'https://example.com/x');
    expect(
      parseComicImages(['a.jpg'], base: base)!.single.url,
      'https://example.com/comic/a.jpg',
    );
    expect(parseComicImages('正文'), isNull);
    expect(parseComicImages({'text': 'x'}), isNull);
  });

  test('comic/video 可导入、未知类型报错、getComicImages 全链', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final ext = await store.importScript(_comicScript);
    expect(ext.config.type, 'comic');
    final videoExt = await store.importScript(
      _comicScript
          .replaceAll('"comic"', '"video"')
          .replaceAll('com.demo.comic', 'com.demo.video'),
    );
    expect(videoExt.config.type, 'video');
    await expectLater(
      store.importScript(_comicScript.replaceAll('"comic"', '"music"')),
      throwsA(isA<FormatException>()),
    );
    final items = await store.search(ext, '星尘', 1);
    final chapters = await store.getChapters(ext, items.first);
    final images = await store.getComicImages(ext, chapters.first, items.first);
    expect(images.length, 3);
    expect(images[1].url, 'https://example.com/p2.jpg');
    expect(images[1].headers['Referer'], 'https://example.com/');
    // 入架后类型判定与移除删缓存同逻辑
    final bookId = await store.addToShelf(ext, items.first, chapters);
    expect(await store.bookType(bookId), 'comic');
    expect((await repo.listShelf()).map((e) => e.book.id), contains(bookId));
    await store.removeFromShelf(ext.config.id, items.first.id);
    expect(await repo.getBook(bookId), isNull);
  });

  testWidgets('漫画详情/条漫/翻页/菜单截图与模式切换持久化', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final store = ExtensionStore(repo);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);

    late InstalledExtension ext;
    late Book book;
    late Uint8List png;
    await tester.runAsync(() async {
      ext = await store.importScript(_comicScript);
      final item = (await store.search(ext, '', 1)).first;
      final chapters = await store.getChapters(ext, item);
      final bookId = await store.addToShelf(ext, item, chapters);
      book = (await repo.getBook(bookId))!;
      png = await _panelPng(1);
    });

    Widget wrap(Widget child) => MultiProvider(
      providers: [
        ChangeNotifierProvider<LibraryController>.value(value: controller),
        Provider<ExtensionStore>.value(value: store),
      ],
      child: MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, appChild) =>
            RepaintBoundary(key: const ValueKey('shot'), child: appChild),
        home: child,
      ),
    );

    // 详情：与书籍同一共享骨架
    final item = (await tester.runAsync(() => store.search(ext, '', 1)))!.first;
    await tester.pumpWidget(
      wrap(ExtensionDetailPage(extension: ext, item: item)),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('星尘旅人'), findsWidgets);
    expect(find.text('开始阅读'), findsOneWidget);
    await _shoot(tester, 'batch34-comic-detail.png');

    // 条漫
    await tester.pumpWidget(
      wrap(
        ComicReaderScreen(
          book: book,
          repository: repo,
          debugImages: const [
            ComicImage(url: 'https://example.com/p1.jpg'),
            ComicImage(url: 'https://example.com/p2.jpg'),
            ComicImage(url: 'https://example.com/p3.jpg'),
          ],
          debugImageBytes: png,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('comic-scroll-view')), findsOneWidget);
    await _shoot(tester, 'batch34-comic-scroll.png');

    // 菜单切换翻页（全屏沉浸：先点中间呼出顶底悬浮菜单）
    await tester.tapAt(
      tester.getCenter(find.byKey(const ValueKey('comic-scroll-view'))),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('comic-bottom-mode')), findsOneWidget);
    await _shoot(tester, 'batch34-comic-menu.png');
    await tester.tap(find.byKey(const ValueKey('comic-bottom-mode')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('comic-page-view')), findsOneWidget);
    expect(
      await tester.runAsync(
        () => repo.getSetting(ComicReaderScreen.modeSettingKey),
      ),
      'page',
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    await _shoot(tester, 'batch34-comic-page.png');

    // 进度已保存（章/页）
    final progress = await tester.runAsync(() => repo.getProgress(book.id));
    expect(progress, isNotNull);
  });
}
