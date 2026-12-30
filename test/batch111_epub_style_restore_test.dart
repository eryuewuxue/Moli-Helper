// batch111：EPUB 样式还原（标题背景/页眉装饰图/段落样式）。
// 根因：番茄正文是 EPUB 式 XHTML（<style> 里 pageBg 页眉图、
// titleBg 标题竖线、chapterTitleNum 小字标题号、title-l 楷体
// 棕字），扩展此前剥样式只交纯文本，软件按纯文本排版。
// 修复：getContent 返回 {text, html}，软件用 EPUB 解析器还原
// 富文本 blocks，远程背景图/装饰图经扩展通道下载，夜间变体
// 图随暗色调色板切换；设计标题不再叠加合成标题。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_html_content.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _fanqieHtml = '''
<html><head><style>
.pageBg { background-image: url(https://img.test/header.png);
  background-position: right top; background-size: 390px 190px;
  bd-page-background: 1; }
.titleBg { background-image: url(https://img.test/title-line.png);
  background-position: left center;
  background-size: 4px calc(100% - 0.4em); }
.chapterTitle { font-size: 1em !important; margin-top: 0em; }
.chapterTitleNum { font-size: 0.7em !important; margin: 0em; }
.title-l { font-family: Kaiti; text-align: left; text-indent: 0em;
  font-weight: bold; color: #946C47 !important;
  padding-left: 16px !important; }
.note { color: #B03A2E; text-align: center; text-indent: 0em; }
@media (prefers-color-scheme: dark) {
  .pageBg { background-image: url(https://img.test/header_dark.png); }
  .titleBg { background-image: url(https://img.test/title-line_dark.png); }
}
</style></head><body>
<h1 class="chapterTitle titleBg title-l"><blk><span class="chapterTitleNum">第一章</span><br/>空屋</blk></h1>
<div class="pageBg"></div>
<p><blk>一个老旧的钨丝灯被黑色的电线悬在屋子中央，闪烁着昏暗的光芒。</blk></p>
<p class="note">作者的话：样式段落。</p>
<p><img src="https://img.test/inline.jpg" alt="插图"/></p>
</body></html>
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

  test('HTML 还原：标题背景/页眉装饰/段落样式/夜间变体', () {
    final blocks = extensionHtmlToBlocks(_fanqieHtml);
    final heading = blocks.firstWhere((b) => b.type == BlockType.heading);
    expect(heading.text, contains('第一章'));
    expect(heading.text, contains('空屋'));
    expect(heading.colorArgb, 0xFF946C47);
    expect(heading.align, ContentTextAlign.start);
    expect(heading.backgroundImageUrl, 'https://img.test/title-line.png');
    expect(
      heading.darkBackgroundImageUrl,
      'https://img.test/title-line_dark.png',
    );
    expect(
      heading.spans.any((s) => (s.style.fontScale ?? 1) < 0.85),
      isTrue,
      reason: 'chapterTitleNum 小字标题号应保留',
    );

    final header = blocks.firstWhere((b) => b.imageRole == 'pageHeader');
    expect(header.imageUrl, 'https://img.test/header.png');
    expect(header.darkBackgroundImageUrl, 'https://img.test/header_dark.png');
    expect(header.aspectRatio, closeTo(390 / 190, 0.01));

    final note = blocks.firstWhere((b) => b.text.contains('作者的话'));
    expect(note.colorArgb, 0xFFB03A2E);
    expect(note.align, ContentTextAlign.center);

    final inline = blocks.firstWhere(
      (b) => b.type == BlockType.image && b.imageRole == 'inline',
    );
    expect(inline.imageUrl, 'https://img.test/inline.jpg');

    // JSON 往返保留背景图 URL（章节缓存落盘重开仍还原）。
    final round = ContentBlock.fromJson(heading.toJson());
    expect(round.backgroundImageUrl, heading.backgroundImageUrl);
    expect(round.darkBackgroundImageUrl, heading.darkBackgroundImageUrl);
    final headerRound = ContentBlock.fromJson(header.toJson());
    expect(headerRound.imageRole, 'pageHeader');
    expect(headerRound.darkBackgroundImageUrl, header.darkBackgroundImageUrl);

    // 设计标题不叠加合成标题；普通同名标题仍按原来源双显。
    expect(chapterNeedsTitleBlock(blocks, '第1章 空屋'), isFalse);
    expect(
      chapterNeedsTitleBlock(const [
        ContentBlock.heading('第1章 空屋'),
        ContentBlock.paragraph('正文。'),
      ], '第1章 空屋'),
      isTrue,
    );

    // pageHeader 不占正文分页。
    final styles = ReaderStyles(
      settings: const ReaderSettings(),
      palette: const ReaderSettings().palette,
      fontFamilies: const {},
    );
    final pages = paginateBlocks(
      // 模拟宿主下载落资产后分页（无资产图片不进分页）。
      blocks: [
        for (final b in blocks)
          if (b.type == BlockType.image && b.imageRole == 'inline')
            b.withDownloadedImage(7, 1.6)
          else
            b,
      ],
      styles: styles,
      maxWidth: 360,
      maxHeight: 700,
      chapterTitle: '第1章 空屋',
    );
    expect(pages.first.chapterTitle, isNull);
    expect(
      pages.expand((p) => p.fragments).where((f) => f.isImage).length,
      1,
      reason: '只有正文插图进分页，页眉装饰不占流',
    );
  });

  testWidgets('真跑扩展：html 正文走富文本，段评气泡保留', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    await tester.runAsync(() async {
      final ext = await store.importScript(r'''
var config = { id: "com.demo.htmlbook", name: "HTML示例", version: "1", type: "book",
  homepage: "https://example.com" };
async function search(k) { return [{ id: "1", title: "十日终焉" }]; }
async function getChapters(i) { return [{ id: "c1", title: "第1章 空屋" }]; }
async function getContent(c, i) {
  return {
    text: "一个老旧的钨丝灯。\n第二段。",
    html: "<html><head><style>.t{color:#946C47;text-align:left}</style></head>" +
      "<body><h1 class=\"t\">第一章<br/>空屋</h1>" +
      "<p>一个老旧的钨丝灯。</p><p>第二段。</p></body></html>",
    paragraphComments: [{ index: 0, count: 108991, url: "https://example.com/r" }]
  };
}
''');
      const item = ExtensionItem(id: '1', title: '十日终焉');
      final chapters = await store.getChapters(ext, item);
      final bookId = await store.ensurePreviewBook(ext, item, chapters);
      final blocks = await store.fetchChapterBlocks(bookId, 'c1');
      expect(blocks.first.type, BlockType.heading);
      expect(blocks.first.colorArgb, 0xFF946C47);
      expect(
        blocks.any((b) => b.text.contains('💬10.9万')),
        isTrue,
        reason: 'HTML 正文段评气泡应保留',
      );
      // 纯文本链不受影响。
      expect(
        await store.getContent(ext, chapters.single, item),
        contains('钨丝灯'),
      );
    });
  });

  testWidgets('EPUB 样式还原截图：页眉装饰+标题竖线+棕字标题', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    late Uint8List headerPng;
    late Uint8List linePng;
    await tester.runAsync(() async {
      // 页眉装饰占位（真机为扩展下载的 header 图）：右上淡金纹样。
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      const rect = Rect.fromLTWH(0, 0, 390, 190);
      canvas.drawRect(rect, Paint()..color = const Color(0x00FFFFFF));
      final paint = Paint()
        ..color = const Color(0x66C9A227)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2;
      for (var i = 0; i < 5; i++) {
        canvas.drawCircle(Offset(330, 30 + i * 4), 26 + i * 22, paint);
      }
      canvas.drawLine(const Offset(250, 150), const Offset(390, 60), paint);
      final image = await recorder.endRecording().toImage(390, 190);
      headerPng = (await image.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();
      // 标题竖线占位。
      final recorder2 = ui.PictureRecorder();
      final canvas2 = Canvas(recorder2);
      canvas2.drawRect(
        const Rect.fromLTWH(0, 0, 8, 160),
        Paint()..color = const Color(0xFF946C47),
      );
      final image2 = await recorder2.endRecording().toImage(8, 160);
      linePng = (await image2.toByteData(format: ui.ImageByteFormat.png))!
          .buffer
          .asUint8List();

      final blocks = extensionHtmlToBlocks(_fanqieHtml);
      // 模拟宿主下载落资产：页眉图 asset 0、标题竖线 asset 1。
      final withAssets = [
        for (final b in blocks)
          if (b.imageRole == 'pageHeader')
            b.withDownloadedImage(0, 390 / 190)
          else if (b.type == BlockType.heading)
            b.withDownloadedBackground(1)
          else if (b.type == BlockType.image)
            b.withDownloadedImage(0, 1.6)
          else
            b,
      ];
      await repo.insertParsedBook(
        ParsedBook(
          id: 'epub-style-book',
          title: '十日终焉',
          author: '杀虫队队员',
          format: 'extension',
          fileName: 'test',
          assets: [
            ParsedAsset(bytes: headerPng, mimeType: 'image/png'),
            ParsedAsset(bytes: linePng, mimeType: 'image/png'),
          ],
          chapters: [ParsedChapter(title: '第1章 空屋', blocks: withAssets)],
        ),
      );
    });
    final book = await repo.getBook('epub-style-book');
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot111'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo),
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
    expect(find.byType(ReaderScreen), findsOneWidget);
    // 页眉装饰图全宽绘制在第一页顶部。
    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images, isNotEmpty);
    expect(
      images.any((im) => tester.getSize(find.byWidget(im)).width >= 400),
      isTrue,
      reason: 'pageHeader 应全宽绘制',
    );
    await _shot(tester, 'shot111', 'batch111-epub-style.png');
  });
}
