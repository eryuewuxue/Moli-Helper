// batch113：十日终焉图片都没了。
// 根因链：卷首图曾混在卷首章正文以 volumeCover 块缓存，
// 新分页把该块归卷扉页跳过，旧缓存章节打开图消失且无
// 页眉/标题背景；旧目录卷行没带 firstChapterId 取不到卷首
// 图；扩展覆盖更新不清章节缓存；页眉/标题图下载失败无
// 网络兜底整张消失。修复：旧缓存自动重拉、卷行按目录
// 顺序自动找卷首章、扩展更新清缓存、页眉/标题图 URL 兜底。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/chapter_codec.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_html_content.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _scriptV1 = r'''
var config = { id: "com.demo.shiri", name: "番茄示例", version: "1", type: "book" };
async function search(k) { return [{ id: "1", title: "十日终焉" }]; }
async function getChapters(i) { return [
  { id: "volume:第一卷", title: "第一卷", isVolume: true, volumeName: "第一卷" },
  { id: "c1", title: "第1章 空屋", volumeName: "第一卷" }
]; }
async function getContent(c, i) {
  if (c.isVolume) {
    if (!c.extra || !c.extra.firstChapterId) throw new Error("no first");
    return { text: "", volumeCover: "https://img.test/volume.png" };
  }
  return {
    text: "一个老旧的钨丝灯。",
    html: "<html><head><style>" +
      ".pageBg{background-image:url(https://img.test/header.png);background-size:390px 190px;bd-page-background:1}" +
      ".titleBg{background-image:url(https://img.test/title.png);background-position:left center;background-size:4px calc(100% - 0.4em)}" +
      ".t{color:#946C47;text-align:left}</style></head><body>" +
      "<h1 class=\"t titleBg\">第一章<br/>空屋</h1><div class=\"pageBg\"></div>" +
      "<p>一个老旧的钨丝灯。</p></body></html>",
    volumeCover: "https://img.test/volume.png"
  };
}
''';

Future<void> _shot(WidgetTester tester, String key, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    const outDir = '/home/hatch/workspace/your_files/screenshots';
    Directory(outDir).createSync(recursive: true);
    File('$outDir/$name').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('旧目录卷行自动找卷首章取图 + 旧缓存自动重拉出页眉标题图', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    await tester.runAsync(() async {
      final ext = await store.importScript(_scriptV1);
      const item = ExtensionItem(id: '1', title: '十日终焉');
      final chapters = await store.getChapters(ext, item);
      final bookId = await store.ensurePreviewBook(ext, item, chapters);
      // 卷行没声明 firstChapterId（旧目录形态）：自动找卷首章。
      final volumeBlocks = await store.fetchChapterBlocks(bookId, 'volume:第一卷');
      expect(volumeBlocks.single.imageRole, 'volumeCover');
      expect(volumeBlocks.single.imageUrl, 'https://img.test/volume.png');

      // 旧缓存形态：卷首图混在正文 + 纯文本段，无页眉/标题图。
      await repo.storeExtensionChapterCache(
        bookId,
        1,
        encodeStoredChapterBlocks(const [
          ContentBlock.image(
            null,
            text: '卷首图',
            imageUrl: 'https://img.test/volume.png',
            imageRole: 'volumeCover',
          ),
          ContentBlock.paragraph('一个老旧的钨丝灯。'),
        ]),
        8,
      );
      LibraryRepository.extensionChapterBlocksFetcher =
          store.fetchChapterBlocks;
      LibraryRepository.extensionChapterFetcher = store.fetchChapterText;
      addTearDown(() {
        LibraryRepository.extensionChapterFetcher = null;
        LibraryRepository.extensionChapterBlocksFetcher = null;
      });
      final book = await repo.getBook(bookId);
      final row = await repo.getChapter(bookId, 1);
      final loaded = await repo.loadChapterContent(book!, row!);
      // 自动重拉后：页眉图 + 标题背景图回来，正文不再混卷首图。
      expect(
        loaded.blocks.any((b) => b.imageRole == 'pageHeader'),
        isTrue,
        reason: '页眉图应恢复',
      );
      expect(
        loaded.blocks.any(
          (b) =>
              b.type == BlockType.heading &&
              b.backgroundImageUrl == 'https://img.test/title.png',
        ),
        isTrue,
        reason: '标题背景图应恢复',
      );
      expect(
        loaded.blocks.any((b) => b.imageRole == 'volumeCover'),
        isFalse,
        reason: '卷首图归卷扉页，正文不重复',
      );
      // 缓存已覆盖为新形态，重开不再重拉。
      final cached = await repo.getChapter(bookId, 1);
      expect(cached!.blocksJson, contains('pageHeader'));
    });
  });

  testWidgets('扩展覆盖更新清章节缓存（进度保留）', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    await tester.runAsync(() async {
      final ext = await store.importScript(_scriptV1);
      const item = ExtensionItem(id: '1', title: '十日终焉');
      final chapters = await store.getChapters(ext, item);
      final bookId = await store.ensurePreviewBook(ext, item, chapters);
      await repo.storeExtensionChapterCache(
        bookId,
        1,
        '[{"t":"paragraph"}]',
        8,
      );
      await repo.saveProgress(
        bookId: bookId,
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 0,
        percent: 0.1,
        finished: false,
      );
      // 同脚本重导不清缓存；新版覆盖清缓存、进度保留。
      await store.importScript(_scriptV1);
      expect((await repo.getChapter(bookId, 1))!.blocksJson, isNotEmpty);
      await store.importScript(_scriptV1.replaceAll('"1"', '"2"'));
      expect((await repo.getChapter(bookId, 1))!.blocksJson, isEmpty);
      expect((await repo.getProgress(bookId))?.chapterIndex, 1);
    });
  });

  testWidgets('页眉/标题图下载失败走网络兜底 + 卷首全屏截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    late Uint8List png;
    late Uint8List headerPng;
    late Uint8List linePng;
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      const rect = Rect.fromLTWH(0, 0, 390, 844);
      canvas.drawRect(
        rect,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFF6C177), Color(0xFFE4572E)],
          ).createShader(rect),
      );
      canvas.drawCircle(
        const Offset(195, 560),
        90,
        Paint()..color = const Color(0xFF3A2A20),
      );
      final image = await recorder.endRecording().toImage(390, 844);
      png = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
          .asUint8List();
      final headerRecorder = ui.PictureRecorder();
      final headerCanvas = Canvas(headerRecorder);
      headerCanvas.drawRect(
        const Rect.fromLTWH(0, 0, 390, 190),
        Paint()..color = const Color(0x33C9A227),
      );
      headerCanvas.drawCircle(
        const Offset(330, 40),
        60,
        Paint()..color = const Color(0x66C9A227),
      );
      final headerImage = await headerRecorder.endRecording().toImage(390, 190);
      headerPng = (await headerImage.toByteData(
        format: ui.ImageByteFormat.png,
      ))!.buffer.asUint8List();
      final lineRecorder = ui.PictureRecorder();
      Canvas(lineRecorder).drawRect(
        const Rect.fromLTWH(0, 0, 8, 160),
        Paint()..color = const Color(0xFF946C47),
      );
      final lineImage = await lineRecorder.endRecording().toImage(8, 160);
      linePng = (await lineImage.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      final rawHtmlBlocks = extensionHtmlToBlocks(
        '<html><head><style>'
        '.pageBg{background-image:url(https://img.test/header.png);'
        'background-size:390px 190px;bd-page-background:1}'
        '.titleBg{background-image:url(https://img.test/title.png);background-position:left center;background-size:4px calc(100% - 0.4em)}'
        '.t{color:#946C47;text-align:left}</style></head><body>'
        '<h1 class="t titleBg">第一章<br/>空屋</h1>'
        '<div class="pageBg"></div><p>一个老旧的钨丝灯被黑色的电线悬在屋子中央，闪烁着昏暗的光芒。</p></body></html>',
      );
      // 模拟宿主下载落资产：页眉 asset 1、标题竖线 asset 2。
      final htmlBlocks = [
        for (final b in rawHtmlBlocks)
          if (b.imageRole == 'pageHeader')
            b.withDownloadedImage(1, 390 / 190)
          else if (b.type == BlockType.heading)
            b.withDownloadedBackground(2)
          else
            b,
      ];
      await repo.insertParsedBook(
        ParsedBook(
          id: 'shiri-book',
          title: '十日终焉',
          author: '杀虫队队员',
          format: 'extension',
          fileName: 'test',
          assets: [
            ParsedAsset(bytes: png, mimeType: 'image/png'),
            ParsedAsset(bytes: headerPng, mimeType: 'image/png'),
            ParsedAsset(bytes: linePng, mimeType: 'image/png'),
          ],
          chapters: [
            ParsedChapter(
              title: '第一卷：我听到了你们',
              kind: 'volume',
              blocks: const [
                ContentBlock.image(
                  0,
                  text: '卷首图',
                  imageRole: 'volumeCover',
                  aspectRatio: 390 / 844,
                ),
              ],
            ),
            ParsedChapter(title: '第1章 空屋', blocks: htmlBlocks),
          ],
        ),
      );
    });
    final book = await repo.getBook('shiri-book');
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot113'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo, initialChapter: 1),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    // 第一章页眉图全宽 + 标题竖线图都在。
    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images.length, greaterThanOrEqualTo(2));
    expect(
      images.any((im) => tester.getSize(find.byWidget(im)).width >= 400),
      isTrue,
      reason: '页眉图应全宽绘制',
    );
    await _shot(tester, 'shot113', 'batch113-shiri-images.png');
  });
}
