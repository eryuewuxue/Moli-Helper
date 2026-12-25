// 1.0.22 EPUB artwork regression (device report, 4 screenshots):
// cover / production pages painted the same asset three times
// (page background + block-box background + foreground <img>),
// tiled/cropped, and a title-page absolute watermark glyph block
// blew up over the title/author. Samples below mirror those page
// shapes generically (no book-specific special cases).
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/contents_sheet.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/widgets/export_text.dart';

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

ParsedBook parseBody(
  String body, {
  String css = '',
  String head = '',
  Map<String, Object> extraFiles = const {},
}) {
  final archive = Archive();
  void add(String path, Object content) {
    final bytes = content is String
        ? Uint8List.fromList(utf8.encode(content))
        : content as Uint8List;
    archive.add(ArchiveFile.bytes(path, bytes));
  }

  add('mimetype', 'application/epub+zip');
  add(
    'META-INF/container.xml',
    '<?xml version="1.0"?><container version="1.0" '
        'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles><rootfile full-path="OEBPS/content.opf" '
        'media-type="application/oebps-package+xml"/></rootfiles></container>',
  );
  final manifest = StringBuffer(
    '<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>',
  );
  if (css.isNotEmpty) {
    manifest.write('<item id="css" href="style.css" media-type="text/css"/>');
    add('OEBPS/style.css', css);
  }
  var i = 0;
  for (final entry in extraFiles.entries) {
    manifest.write(
      '<item id="extra${i++}" href="${entry.key}" media-type="image/png"/>',
    );
    add('OEBPS/${entry.key}', entry.value);
  }
  add(
    'OEBPS/content.opf',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
        'unique-identifier="book-id">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:identifier id="book-id">urn:uuid:artwork-1022</dc:identifier>'
        '<dc:title>测试书</dc:title><dc:creator>测试</dc:creator>'
        '<dc:language>zh-CN</dc:language></metadata>'
        '<manifest>$manifest</manifest>'
        '<spine><itemref idref="ch1"/></spine></package>',
  );
  add(
    'OEBPS/ch1.xhtml',
    '<?xml version="1.0" encoding="utf-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml">'
        '<head><title>第一章</title>$head</head>'
        '<body>$body</body></html>',
  );
  return EpubParser.parse(
    bytes: ZipEncoder().encodeBytes(archive),
    fileName: 'artwork.epub',
    fileHash: 'artwork-hash',
  );
}

List<ContentBlock> blocksOf(
  String body, {
  String css = '',
  String head = '',
  Map<String, Object> extraFiles = const {},
}) => parseBody(
  body,
  css: css,
  head: head,
  extraFiles: extraFiles,
).chapters.first.blocks;

/// Every route that would paint [assetId] on the page: page-background
/// role, foreground image, or a block-box background.
int paintCount(List<ContentBlock> blocks, int assetId) {
  var count = 0;
  for (final b in blocks) {
    if (b.type == BlockType.image && b.assetId == assetId) count++;
    if (b.backgroundAssetId == assetId) count++;
  }
  return count;
}

void main() {
  final png = base64Decode(_png1x1);

  group('same asset via background + block box + <img> paints once', () {
    test('cover page: wrapper div background + same <img>', () {
      final blocks = blocksOf(
        '<div class="cover"><img src="cover.png" alt="封面"/>'
        '<p>书名题字</p></div>',
        css: '.cover { background-image: url(cover.png); }',
        extraFiles: {'cover.png': png},
      );
      final images = blocks.where((b) => b.type == BlockType.image).toList();
      expect(images, hasLength(1), reason: 'one foreground cover image');
      expect(images.single.imageRole, isNot('background'));
      expect(
        paintCount(blocks, images.single.assetId!),
        1,
        reason: 'page bg / box bg / foreground must not triple-paint',
      );
    });

    test('production page: body background + same <img> + credits', () {
      final blocks = blocksOf(
        '<div class="page"><img src="pen.png" alt="笔尖"/>'
        '<p>制作信息第一行</p><p>制作信息第二行</p></div>',
        css:
            'body { background: url(pen.png) no-repeat center; }'
            '.page { background-image: url(pen.png); }',
        extraFiles: {'pen.png': png},
      );
      final images = blocks.where((b) => b.type == BlockType.image).toList();
      expect(images, hasLength(1));
      expect(paintCount(blocks, images.single.assetId!), 1);
      // Credits survive as ordinary text.
      expect(blocks.where((b) => b.text.contains('制作信息')), hasLength(2));
    });

    test('deep decorative class background is not a page background', () {
      final blocks = blocksOf(
        '<p>正文第一段，内容足够长，不应被装饰图盖住。</p>'
        '<div class="note"><p>小注</p></div>'
        '<p>正文第二段，继续讲述故事的发展与人物。</p>',
        css: '.note { background-image: url(icon.png); }',
        extraFiles: {'icon.png': png},
      );
      expect(
        blocks.where(
          (b) => b.type == BlockType.image && b.imageRole == 'background',
        ),
        isEmpty,
        reason: 'a nested note icon must not become the whole-page plate',
      );
    });

    test('background-only wrapper still yields one page plate', () {
      final blocks = blocksOf(
        '<div class="plate"></div>',
        css: '.plate { background-image: url(plate.png); }',
        extraFiles: {'plate.png': png},
      );
      final images = blocks.where((b) => b.type == BlockType.image).toList();
      expect(images, hasLength(1));
      expect(images.single.imageRole, 'background');
    });
  });

  group('block-box artwork defaults: contain, no tile, no repaint', () {
    test('undeclared size/repeat normalise to contain + no-repeat', () {
      final blocks = blocksOf(
        '<div style="background-image:url(bg.png)"><p>底图框</p></div>'
        '<p>框外正文</p>',
        extraFiles: {'bg.png': png},
      );
      final block = blocks.singleWhere((b) => b.text.contains('底图框'));
      expect(block.backgroundAssetId, isNotNull);
      expect(block.backgroundSize, 'contain');
      expect(block.backgroundRepeat, isFalse);
    });

    test('shorthand no-repeat/contain are honoured', () {
      final blocks = blocksOf(
        '<div class="art"><p>简写底图</p></div><p>框外正文</p>',
        css: '.art { background: url(bg.png) no-repeat center / contain; }',
        extraFiles: {'bg.png': png},
      );
      final block = blocks.singleWhere((b) => b.text.contains('简写'));
      expect(block.backgroundSize, 'contain');
      expect(block.backgroundRepeat, isFalse);
    });

    test('explicit repeat texture keeps tiling on every box paragraph', () {
      final blocks = blocksOf(
        '<div class="paper"><p>甲段</p><p>乙段</p></div><p>框外正文</p>',
        css:
            '.paper { background-image: url(bg.png);'
            ' background-repeat: repeat; }',
        extraFiles: {'bg.png': png},
      );
      final boxed = blocks.where((b) => b.backgroundAssetId != null).toList();
      expect(boxed, hasLength(2));
      expect(boxed.every((b) => b.backgroundRepeat == true), isTrue);
    });

    test('non-repeat artwork inherited by a run paints on first only', () {
      final blocks = blocksOf(
        '<div class="art"><p>甲段文字</p><p>乙段文字</p><p>丙段文字</p></div>'
        '<p>框外正文</p>',
        css: '.art { background-image: url(bg.png); }',
        extraFiles: {'bg.png': png},
      );
      final boxed = blocks.where((b) => b.backgroundAssetId != null).toList();
      expect(
        boxed,
        hasLength(1),
        reason: 'each paragraph repainting the plate reads as tiling',
      );
      expect(boxed.single.text, contains('甲'));
    });
  });

  group('title-page watermark', () {
    test('absolute giant faint glyphs demote to clamped in-flow', () {
      final blocks = blocksOf(
        '<div class="titlepage">'
        '<div class="wm">文集</div>'
        '<h1>某本书名</h1><p>作者甲</p></div>',
        css:
            '.titlepage { position: relative; }'
            '.wm { position: absolute; top: 5%; left: 10%;'
            ' font-size: 8em; color: #e8e8e8; }',
      );
      final wm = blocks.singleWhere((b) => b.text.contains('文集'));
      expect(
        wm.positionMode,
        isNull,
        reason: 'decorative watermark must not overlay title/author',
      );
      expect(wm.fontScale ?? 1, lessThanOrEqualTo(1.3));
      expect(blocks.singleWhere((b) => b.text.contains('作者')).text, '作者甲');
    });

    test('ordinary absolute annotation stays overlay', () {
      final blocks = blocksOf(
        '<p class="abs">定位批注。</p><p>普通段落文字。</p>',
        css: '.abs { position: absolute; top: 10%; left: 25%; }',
      );
      expect(
        blocks.singleWhere((b) => b.text.contains('批注')).positionMode,
        'absolute',
      );
    });

    test('pagination: wide overlay text box fits its glyphs on-page', () {
      final styles = ReaderStyles(
        settings: const ReaderSettings(
          fontSize: 16,
          lineHeight: 1.5,
          firstLineIndent: 0,
        ),
        palette: readingPalettes.first,
      );
      final pages = paginateBlocks(
        blocks: [
          const ContentBlock.paragraph(
            '起点中文网文集',
            positionMode: 'absolute',
            posTop: 0.05,
            posLeft: 0.1,
            fontScale: 2.5,
            colorArgb: 0xFFE8E8E8,
          ),
          const ContentBlock.heading('某本书名', level: 1),
          const ContentBlock.paragraph('作者甲'),
        ],
        styles: styles,
        maxWidth: 360,
        maxHeight: 600,
      );
      final overlay = pages.first.fragments.firstWhere(
        (f) => f.layout == FragmentLayout.overlay,
      );
      // 7 glyphs at 2.5em x 16px = 280px of 360: box must be at
      // least that wide (one line, no vertical giant stack) and
      // never wider than the page.
      expect(overlay.visualWidthFraction, greaterThanOrEqualTo(280 / 360));
      expect(overlay.visualWidthFraction, lessThanOrEqualTo(1));
      expect(overlay.visualHeight, lessThan(120));
    });
  });

  group('fixed-page judgement does not hijack text chapters', () {
    test('viewport chapter with real text: image stays in flow', () {
      final styles = ReaderStyles(
        settings: const ReaderSettings(
          fontSize: 16,
          lineHeight: 1.5,
          firstLineIndent: 0,
        ),
        palette: readingPalettes.first,
      );
      final longText = '这是一段足够长的正文文字，用来证明本章不是单图整页。' * 6;
      final pages = paginateBlocks(
        blocks: [
          const ContentBlock.image(1, fixedPage: true, aspectRatio: 0.7),
          ContentBlock.paragraph(longText),
        ],
        styles: styles,
        maxWidth: 360,
        maxHeight: 600,
      );
      final image = pages.first.fragments.firstWhere((f) => f.blockIndex == 0);
      expect(
        image.layout,
        isNot(FragmentLayout.fixedPage),
        reason: 'a text chapter image must not own a whole page',
      );
      expect(image.height, lessThan(600));
    });
  });

  group('stored chapters (imported before 1.0.22) render once', () {
    test('watermark colour is not contrast-boosted', () {
      final styles = ReaderStyles(
        settings: const ReaderSettings(fontSize: 16, firstLineIndent: 0),
        palette: readingPalettes.first,
      );
      const wm = ContentBlock.paragraph(
        '文集',
        positionMode: 'absolute',
        fontScale: 2.5,
        colorArgb: 0xFFE8E8E8,
      );
      expect(isDecorativeWatermarkBlock(wm), isTrue);
      expect(styles.styleFor(wm).color, const Color(0xFFE8E8E8));
    });

    testWidgets('plate + foreground + box copy paint one contain image', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      await tester.runAsync(() async {
        await repo.insertParsedBook(
          ParsedBook(
            id: 'artwork1022',
            title: '旧导入样本',
            author: '作者',
            format: 'epub',
            fileName: 'old.epub',
            assets: [
              ParsedAsset(bytes: base64Decode(_png1x1), mimeType: 'image/png'),
            ],
            chapters: [
              ParsedChapter(
                title: '封面',
                blocks: [
                  const ContentBlock.image(0, imageRole: 'background'),
                  const ContentBlock.image(0, aspectRatio: 0.7),
                  const ContentBlock.paragraph('题字', backgroundAssetId: 0),
                ],
              ),
            ],
          ),
        );
      });
      final book = await tester.runAsync(() => repo.getBook('artwork1022'));
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo),
        ),
      );
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images, hasLength(1), reason: 'same asset painted once');
      expect(images.single.fit, BoxFit.contain);
      expect(find.textContaining('题字'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('翻页动画四选项一行：滚动改名，窄屏大字体不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.6)),
          child: child!,
        ),
        home: Scaffold(
          body: ReaderInterfacePanel(
            settings: const ReaderSettings(),
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('翻页动画'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    final centers = <double>[];
    // 1.0.26: 仿真 swapped into the row, 无动画 on its own row.
    for (final label in ['滑动', '覆盖', '滚动', '仿真']) {
      final finder = find.text(label);
      expect(finder, findsOneWidget, reason: label);
      centers.add(tester.getCenter(finder).dy);
      final rect = tester.getRect(finder);
      expect(rect.left, greaterThanOrEqualTo(0), reason: label);
      expect(rect.right, lessThanOrEqualTo(320), reason: label);
    }
    for (final dy in centers) {
      expect(dy, closeTo(centers.first, 1), reason: 'one shared row');
    }
    expect(
      tester.getCenter(find.text('无动画')).dy,
      greaterThan(centers.first + 20),
      reason: '无动画单独一行',
    );
    expect(find.text('上下滚动'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  Future<void> pumpPanel(WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.6)),
          child: child!,
        ),
        home: Scaffold(
          body: ReaderInterfacePanel(
            settings: const ReaderSettings(),
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('更多排版'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(find.text('更多排版'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.ensureVisible(find.text('信息'));
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('信息页正文标题四选项一行，窄屏大字体不溢出', (tester) async {
    await pumpPanel(tester);
    await tester.tap(find.text('信息'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('正文标题'), findsOneWidget);
    final centers = <double>[];
    for (final label in ['靠左', '居中', '隐藏', '靠右']) {
      final finder = find.text(label);
      expect(finder, findsOneWidget, reason: label);
      centers.add(tester.getCenter(finder).dy);
      final rect = tester.getRect(finder);
      expect(rect.left, greaterThanOrEqualTo(0), reason: label);
      expect(rect.right, lessThanOrEqualTo(320), reason: label);
    }
    for (final dy in centers) {
      expect(dy, closeTo(centers.first, 1), reason: 'one shared row');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('边距页删底部说明，恢复自动按钮保留', (tester) async {
    await pumpPanel(tester);
    await tester.tap(find.text('边距'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.textContaining('正文左右边距未调整时'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('边距恢复自动'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump();
    expect(find.text('边距恢复自动'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('目录抽屉四页：划线/笔记互斥拆分，各自多选', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await tester.runAsync(() async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'toc1022',
          title: '四页样本',
          author: '作者',
          format: 'epub',
          fileName: 'toc.epub',
          assets: const [],
          chapters: [
            ParsedChapter(title: '第一章', blocks: [ContentBlock.paragraph('正文')]),
          ],
        ),
      );
      await repo.addHighlight(
        bookId: 'toc1022',
        chapterIndex: 0,
        blockIndex: 0,
        startOffset: 0,
        endOffset: 2,
        excerpt: '纯划线摘录',
        colorArgb: 0xFFFFD54F,
      );
      await repo.addHighlight(
        bookId: 'toc1022',
        chapterIndex: 0,
        blockIndex: 0,
        startOffset: 2,
        endOffset: 4,
        excerpt: '带笔记摘录',
        colorArgb: 0xFFFFD54F,
        note: '我的想法',
      );
    });
    final book = await tester.runAsync(() => repo.getBook('toc1022'));
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: ContentsSheet(
            metas: const [ChapterMeta(index: 0, title: '第一章', wordCount: 2)],
            currentIndex: 0,
            repository: repo,
            book: book!,
            chapterTitleAt: (_) => '第一章',
            onSelectChapter: (_) {},
            onSelectBookmark: (_) {},
            onSelectHighlight: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    for (final label in ['目录', '书签', '划线', '笔记']) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    expect(find.text('笔记与划线'), findsNothing);

    await tester.tap(find.text('划线'));
    await tester.pumpAndSettle();
    expect(find.textContaining('纯划线摘录'), findsOneWidget);
    // 1.0.23 disjoint split: noted highlights live on 笔记 only.
    expect(find.textContaining('带笔记摘录'), findsNothing);
    // Multi-select entry kept on the 划线 page.
    await tester.longPress(find.textContaining('纯划线摘录'));
    await tester.pump();
    expect(find.textContaining('已选'), findsWidgets);
    await tester.tap(find.text('取消'));
    await tester.pump();

    await tester.tap(
      find.ancestor(of: find.text('笔记'), matching: find.byType(ChoiceChip)),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(find.textContaining('带笔记摘录'), findsOneWidget);
    expect(find.textContaining('我的想法'), findsOneWidget);
    expect(find.textContaining('纯划线摘录'), findsNothing);
    await tester.longPress(find.textContaining('带笔记摘录'));
    await tester.pump();
    expect(find.textContaining('已选'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  group('存图权限 (1.0.22)', () {
    test('gallery channel statuses pass through', () async {
      const channel = MethodChannel('com.moli.reader/share');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      for (final status in ['saved', 'permissionDenied', 'failed']) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'saveImageToGallery');
          expect((call.arguments as Map)['name'], '茉莉-分享卡.png');
          return status;
        });
        expect(
          await savePngToGallery(Uint8List.fromList([1, 2]), '茉莉-分享卡.png'),
          status,
        );
      }
      // No native channel -> null, caller falls back to save dialog.
      messenger.setMockMethodCallHandler(channel, null);
      expect(await savePngToGallery(Uint8List.fromList([1]), 'x.png'), isNull);
    });

    test('manifest storage permission is legacy-only', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, contains('WRITE_EXTERNAL_STORAGE'));
      expect(manifest, contains('android:maxSdkVersion="28"'));
      expect(manifest, isNot(contains('READ_EXTERNAL_STORAGE')));
      expect(manifest, isNot(contains('READ_MEDIA_IMAGES')));
      final native = File(
        'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
        'MainActivity.kt',
      ).readAsStringSync();
      expect(native, contains('MediaStore.Images.Media'));
      expect(native, contains('requestPermissions'));
      expect(native, contains('permissionDenied'));
    });
  });

  testWidgets('滑动整页：页眉页脚背景随页一起滑（帧采样）', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await tester.runAsync(() async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'slide1022',
          title: '滑动样本',
          author: '作者',
          format: 'epub',
          fileName: 'slide.epub',
          assets: const [],
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [
                for (var i = 0; i < 60; i++)
                  ContentBlock.paragraph(
                    '第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                            '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。' *
                        2,
                  ),
              ],
            ),
          ],
        ),
      );
    });
    final book = await tester.runAsync(() => repo.getBook('slide1022'));
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderScreen(book: book!, repository: repo),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    Finder footerOf(int page) => find.byWidgetPredicate(
      (w) => w is Text && RegExp('^$page/\\d+\$').hasMatch(w.data ?? ''),
    );
    expect(footerOf(1), findsOneWidget);
    // Drag left in sampled frames, holding mid-turn: both pages'
    // footers must be on screen, one page-width apart, moving
    // together (whole page incl. header/footer/background).
    final gesture = await tester.startGesture(const Offset(320, 420));
    final samples = <(double, double)>[];
    for (var step = 0; step < 6; step++) {
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump(const Duration(milliseconds: 16));
      if (footerOf(1).evaluate().isNotEmpty &&
          footerOf(2).evaluate().isNotEmpty) {
        samples.add((
          tester.getTopLeft(footerOf(1)).dx,
          tester.getTopLeft(footerOf(2)).dx,
        ));
      }
    }
    expect(samples.length, greaterThanOrEqualTo(3), reason: 'frame samples');
    for (final (first, second) in samples) {
      expect(second - first, closeTo(390, 2), reason: 'one page apart');
    }
    // Both footers travelled left with their pages.
    expect(samples.last.$1, lessThan(samples.first.$1 - 50));
    expect(samples.last.$2, lessThan(samples.first.$2 - 50));
    // Header (chapter title) also exists per page mid-turn.
    expect(find.text('第一章'), findsWidgets);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('覆盖语义：往前当前页退场露出下一页，往回上一页滑入（帧采样）', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await tester.runAsync(() async {
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(pageTurnMode: PageTurnMode.cover).encode(),
      );
      await repo.insertParsedBook(
        ParsedBook(
          id: 'cover1022',
          title: '覆盖样本',
          author: '作者',
          format: 'epub',
          fileName: 'cover.epub',
          assets: const [],
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [
                for (var i = 0; i < 60; i++)
                  ContentBlock.paragraph(
                    '第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                            '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。' *
                        2,
                  ),
              ],
            ),
          ],
        ),
      );
    });
    final book = await tester.runAsync(() => repo.getBook('cover1022'));
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderScreen(book: book!, repository: repo),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    Finder footerOf(int page) => find.byWidgetPredicate(
      (w) => w is Text && RegExp('^$page/\\d+\$').hasMatch(w.data ?? ''),
    );
    expect(footerOf(1), findsOneWidget);
    final restDx = tester.getTopLeft(footerOf(1)).dx;

    // Forward: current page (footer 1) slides away left; next
    // page (footer 2) already in place — its footer does not
    // travel in from the right.
    var gesture = await tester.startGesture(const Offset(320, 420));
    final forward = <(double, double)>[];
    for (var step = 0; step < 6; step++) {
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump(const Duration(milliseconds: 16));
      if (footerOf(1).evaluate().isNotEmpty &&
          footerOf(2).evaluate().isNotEmpty) {
        forward.add((
          tester.getTopLeft(footerOf(1)).dx,
          tester.getTopLeft(footerOf(2)).dx,
        ));
      }
    }
    expect(forward.length, greaterThanOrEqualTo(3));
    expect(
      forward.last.$1,
      lessThan(forward.first.$1 - 50),
      reason: 'current page departs',
    );
    for (final sample in forward) {
      expect(
        sample.$2,
        closeTo(restDx, 2),
        reason: 'next page already in place beneath',
      );
    }
    await gesture.up();
    await tester.pumpAndSettle();
    // Landed on page 2 (drag passed half? if not, tap to page 2).
    if (footerOf(2).evaluate().isEmpty ||
        tester.getTopLeft(footerOf(2)).dx > restDx + 2) {
      await tester.tapAt(const Offset(350, 420));
      await tester.pumpAndSettle();
    }
    expect(footerOf(2), findsOneWidget);

    // Backward: previous page stationary beneath, current page
    // slides right over it (unchanged semantics).
    gesture = await tester.startGesture(const Offset(70, 420));
    final backward = <(double, double)>[];
    for (var step = 0; step < 6; step++) {
      await gesture.moveBy(const Offset(30, 0));
      await tester.pump(const Duration(milliseconds: 16));
      if (footerOf(1).evaluate().isNotEmpty &&
          footerOf(2).evaluate().isNotEmpty) {
        backward.add((
          tester.getTopLeft(footerOf(1)).dx,
          tester.getTopLeft(footerOf(2)).dx,
        ));
      }
    }
    expect(backward.length, greaterThanOrEqualTo(3));
    for (final sample in backward) {
      expect(
        sample.$1,
        closeTo(restDx, 2),
        reason: 'previous page in place beneath',
      );
    }
    expect(
      backward.last.$2,
      greaterThan(backward.first.$2 + 50),
      reason: 'current page slides right',
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('覆盖中途反向回拖/点按后退无瞬跳（帧采样连续性）', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await tester.runAsync(() async {
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(pageTurnMode: PageTurnMode.cover).encode(),
      );
      await repo.insertParsedBook(
        ParsedBook(
          id: 'coverrev1022',
          title: '覆盖回拖样本',
          author: '作者',
          format: 'epub',
          fileName: 'cover-rev.epub',
          assets: const [],
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [
                for (var i = 0; i < 60; i++)
                  ContentBlock.paragraph(
                    '第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                            '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。' *
                        2,
                  ),
              ],
            ),
          ],
        ),
      );
    });
    final book = await tester.runAsync(() => repo.getBook('coverrev1022'));
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderScreen(book: book!, repository: repo),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    Finder footerOf(int page) => find.byWidgetPredicate(
      (w) => w is Text && RegExp('^$page/\\d+\$').hasMatch(w.data ?? ''),
    );
    expect(footerOf(1), findsOneWidget);
    final restDx = tester.getTopLeft(footerOf(1)).dx;

    // Drag forward ~0.3 page, then reverse back to cancel: the
    // departing page must retrace continuously (per-step travel
    // bounded by the finger step), never snap back to rest, and
    // the revealed next page stays in place the whole time.
    final gesture = await tester.startGesture(const Offset(320, 420));
    final samples = <(double, double)>[];
    Future<void> sample() async {
      await tester.pump(const Duration(milliseconds: 16));
      if (footerOf(1).evaluate().isNotEmpty &&
          footerOf(2).evaluate().isNotEmpty) {
        samples.add((
          tester.getTopLeft(footerOf(1)).dx,
          tester.getTopLeft(footerOf(2)).dx,
        ));
      }
    }

    for (var step = 0; step < 4; step++) {
      await gesture.moveBy(const Offset(-30, 0));
      await sample();
    }
    expect(
      samples.last.$1,
      lessThan(restDx - 60),
      reason: 'current page departed ~0.3 page',
    );
    final turnPoint = samples.length;
    for (var step = 0; step < 8; step++) {
      await gesture.moveBy(const Offset(15, 0));
      await sample();
    }
    for (var i = 1; i < samples.length; i++) {
      expect(
        (samples[i].$1 - samples[i - 1].$1).abs(),
        lessThanOrEqualTo(36),
        reason:
            'frame $i footer1 jump '
            '${samples[i - 1].$1} -> ${samples[i].$1}',
      );
      expect(
        samples[i].$2,
        closeTo(restDx, 2),
        reason: 'frame $i next page stays in place',
      );
    }
    // Reversal retraces: footer1 only moves right after the turn.
    for (var i = turnPoint; i < samples.length; i++) {
      expect(
        samples[i].$1,
        greaterThanOrEqualTo(samples[i - 1].$1 - 1),
        reason: 'reversal frame $i monotonic right',
      );
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(footerOf(1), findsOneWidget);
    expect(tester.getTopLeft(footerOf(1)).dx, closeTo(restDx, 2));

    // Tap forward, then tap back mid-animation: same continuity.
    await tester.tapAt(const Offset(350, 420));
    // Per-frame samples of the visible page's footer (page 2):
    // stationary while page 1 departs, then sliding right on
    // the queued back turn. Page 1's footer teleports from
    // off-screen to stationary-beneath at the integer landing —
    // invisible, and the only point the rendering may flip.
    final tapSamples = <double?>[];
    final tapDeparting = <double?>[];
    Future<void> tapSample() async {
      // 8ms sampling: queued back turn runs at 90ms/page rapid
      // speed (~48px per 8ms at peak); a style-flip snap would
      // add ~0.3 page on top in a single sample.
      await tester.pump(const Duration(milliseconds: 8));
      tapSamples.add(
        footerOf(2).evaluate().isNotEmpty
            ? tester.getTopLeft(footerOf(2)).dx
            : null,
      );
      tapDeparting.add(
        footerOf(1).evaluate().isNotEmpty
            ? tester.getTopLeft(footerOf(1)).dx
            : null,
      );
    }

    for (var i = 0; i < 8; i++) {
      await tapSample();
    }
    expect(
      tapDeparting.last,
      lessThan(restDx - 20),
      reason: 'tap turn under way',
    );
    await tester.tapAt(const Offset(40, 420));
    for (var i = 0; i < 80; i++) {
      await tapSample();
    }
    // Position continuity via bounded velocity change: peak
    // legitimate travel is ~65px/8ms at rapid speed, but it
    // ramps smoothly; a style-flip snap would spike one delta
    // by the departed fraction of a page.
    double? lastDelta;
    for (var i = 1; i < tapSamples.length; i++) {
      final prev = tapSamples[i - 1];
      final cur = tapSamples[i];
      if (prev == null || cur == null || prev > 390 || cur > 390) {
        // Off-screen transit / page recycling is invisible.
        lastDelta = null;
        continue;
      }
      final delta = cur - prev;
      expect(
        delta.abs(),
        lessThanOrEqualTo(100),
        reason: 'tap reversal frame $i visible jump $prev -> $cur',
      );
      if (lastDelta != null) {
        expect(
          (delta - lastDelta).abs(),
          lessThanOrEqualTo(40),
          reason:
              'tap reversal frame $i velocity spike '
              '$lastDelta -> $delta',
        );
      }
      lastDelta = delta;
    }
    // While page 1's footer is on screen it never jumps either.
    for (var i = 1; i < tapDeparting.length; i++) {
      final prev = tapDeparting[i - 1];
      final cur = tapDeparting[i];
      if (prev == null || cur == null) continue;
      if (prev < -40 || cur < -40) continue; // off-screen transit
      expect(
        (cur - prev).abs(),
        lessThanOrEqualTo(60),
        reason: 'tap reversal frame $i departing jump $prev -> $cur',
      );
    }
    await tester.pumpAndSettle();
    expect(footerOf(1), findsOneWidget);
    expect(tester.getTopLeft(footerOf(1)).dx, closeTo(restDx, 2));
    expect(tester.takeException(), isNull);
  });
}
