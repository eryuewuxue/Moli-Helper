// Batch52: EPUB 长按图片保存与漫画对齐——查看大图 /
// 保存到相册 / 保存到文件；大图页底部同样可存相册/文件。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/features/reader/image_viewer.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<Uint8List> _platePng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const size = Size(800, 1000);
  canvas.drawRect(
    Offset.zero & size,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(size.width, size.height),
        [const Color(0xFF8FB8E8), const Color(0xFF33587F)],
      ),
  );
  canvas.drawCircle(
    const Offset(400, 420),
    180,
    Paint()..color = const Color(0xFFF5EFE0),
  );
  final image = await recorder.endRecording().toImage(800, 1000);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

Future<void> _shot(WidgetTester tester, String name) async {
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
  testWidgets('EPUB长按图片三项菜单+存文件+大图页存相册', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final shareCalls = <MethodCall>[];
    final fileCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.moli.reader/share'),
      (call) async {
        shareCalls.add(call);
        return 'saved';
      },
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.moli.reader/native_files'),
      (call) async {
        fileCalls.add(call);
        return call.method == 'createDocument' ? 'content://x/52' : true;
      },
    );
    addTearDown(() {
      for (final name in [
        'com.moli.reader/share',
        'com.moli.reader/native_files',
      ]) {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          MethodChannel(name),
          null,
        );
      }
    });

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    late Book book;
    await tester.runAsync(() async {
      final png = await _platePng();
      await repo.insertParsedBook(
        ParsedBook(
          id: 'epub-image-save',
          title: '茉莉测试书',
          author: '作者',
          format: 'epub',
          fileName: 'test.epub',
          chapters: [
            ParsedChapter(
              title: '插图章',
              blocks: [
                const ContentBlock.image(
                  0,
                  aspectRatio: 0.8,
                  imageCaption: '茉莉插图',
                ),
                for (var i = 0; i < 20; i++)
                  ContentBlock.paragraph('第$i段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气。'),
              ],
            ),
          ],
          assets: [ParsedAsset(bytes: png, mimeType: 'image/png')],
        ),
      );
      book = (await repo.getBook('epub-image-save'))!;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) =>
            RepaintBoundary(key: const ValueKey('shot'), child: child),
        home: ReaderScreen(book: book, repository: repo),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ReaderScreen), findsOneWidget);

    Future<void> longPressImage() async {
      final image = find.bySemanticsLabel('图片，长按查看大图或保存');
      expect(image, findsWidgets);
      final centre = tester.getCenter(image.first);
      await tester.longPressAt(Offset(206, centre.dy));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
    }

    // 长按菜单三项与漫画一致，顺序查看/相册/文件。
    await longPressImage();
    expect(find.text('查看大图'), findsOneWidget);
    expect(find.text('保存到相册'), findsOneWidget);
    expect(find.text('保存到文件'), findsOneWidget);
    expect(find.text('保存图片'), findsNothing);
    final viewY = tester.getCenter(find.text('查看大图')).dy;
    final galleryY = tester.getCenter(find.text('保存到相册')).dy;
    final fileY = tester.getCenter(find.text('保存到文件')).dy;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(viewY, lessThan(galleryY));
    expect(galleryY, lessThan(fileY));
    await _shot(tester, 'batch52-epub-image-menu.png');

    // 保存到文件走原生 SAF 选择器，不走相册通道。
    await tester.tap(find.text('保存到文件'));
    for (var i = 0; i < 20 && fileCalls.length < 2; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(fileCalls.map((c) => c.method), ['createDocument', 'copyFileToUri']);
    final createArgs = fileCalls.first.arguments as Map;
    expect(createArgs['mimeType'], 'image/png');
    expect(createArgs['suggestedName'], endsWith('.png'));
    expect(shareCalls, isEmpty);
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find.text('图片已保存').evaluate().isNotEmpty) break;
    }
    expect(find.text('图片已保存'), findsWidgets);

    // 查看大图：底部保存到相册/文件两按钮（同漫画预览）。
    await longPressImage();
    await tester.tap(find.text('查看大图'));
    await tester.pumpAndSettle(const Duration(milliseconds: 40));
    expect(find.byType(ReaderImageViewer), findsOneWidget);
    expect(find.text('保存到相册'), findsOneWidget);
    expect(find.text('保存到文件'), findsOneWidget);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await _shot(tester, 'batch52-epub-image-viewer.png');
    await tester.tap(find.text('保存到相册'));
    await tester.pumpAndSettle(const Duration(milliseconds: 40));
    expect(shareCalls, hasLength(1));
    expect(shareCalls.single.method, 'saveImageToGallery');
    expect(find.text('图片已保存到相册'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本地书网址胶囊显本地书籍', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    late Book book;
    await tester.runAsync(() async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'local-book-capsule',
          title: '茉莉测试书',
          author: '作者',
          format: 'epub',
          fileName: 'test.epub',
          chapters: [
            ParsedChapter(
              title: '第一章 初遇',
              blocks: [
                for (var i = 0; i < 16; i++)
                  ContentBlock.paragraph('标记$i。茉莉在窗边慢慢翻着旧书。'),
              ],
            ),
          ],
        ),
      );
      book = (await repo.getBook('local-book-capsule'))!;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) =>
            RepaintBoundary(key: const ValueKey('shot'), child: child),
        home: ReaderScreen(book: book, repository: repo),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tapAt(const Offset(206, 450));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('reader-chapter-url')), findsOneWidget);
    expect(find.text('本地书籍'), findsOneWidget);
    expect(find.text('原文网址'), findsNothing);
    await _shot(tester, 'batch52-local-book-menu.png');
    expect(tester.takeException(), isNull);
  });

  testWidgets('漫画菜单退场模糊与菜单同步淡出不闪', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    late Book book;
    late Uint8List png;
    await tester.runAsync(() async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'ext:api-comic:blur',
          title: '星尘旅人',
          author: '画师甲',
          format: 'extension',
          fileName: 'comic',
          chapters: [
            ParsedChapter(title: '第1话', blocks: const [], locator: 'c1'),
          ],
        ),
      );
      book = (await repo.getBook('ext:api-comic:blur'))!;
      png = await _platePng();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ComicReaderScreen(
          book: book,
          repository: repo,
          debugImages: const [ComicImage(url: 'https://example.com/p1.jpg')],
          debugImageBytes: png,
        ),
      ),
    );
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byType(Image).evaluate().isNotEmpty) break;
    }
    // 呼出菜单，模糊带全显。
    await tester.tapAt(const Offset(206, 457));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    for (final key in ['comic-blur-top', 'comic-blur-bottom']) {
      final opacity = tester.widget<AnimatedOpacity>(find.byKey(ValueKey(key)));
      expect(opacity.opacity, 1);
      expect(opacity.duration, const Duration(milliseconds: 220));
    }
    // 关闭菜单退场中途：模糊仍启用（不瞬间消失），
    // 整带透明度已在 0..1 之间与菜单同步淡出。
    await tester.tapAt(const Offset(206, 457));
    await tester.pump(const Duration(milliseconds: 100));
    final bands = tester.widgetList<EdgeBlurBand>(find.byType(EdgeBlurBand));
    expect(bands, hasLength(2));
    expect(bands.every((b) => b.blurEnabled), isTrue);
    for (final key in ['comic-blur-top', 'comic-blur-bottom']) {
      final opacity = tester.widget<AnimatedOpacity>(find.byKey(ValueKey(key)));
      expect(opacity.opacity, 0);
    }
    // 退场播完卸载，不残留。
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.byType(EdgeBlurBand), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
