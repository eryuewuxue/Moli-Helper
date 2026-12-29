// Batch41: 漫画翻页卡顿优化——邻页预取预解码、按屏宽
// 降采样解码、占位按真实宽高比预留高度。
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
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<Uint8List> _panelPng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const size = Size(800, 1200);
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
    const Offset(400, 480),
    200,
    Paint()..color = Colors.white.withValues(alpha: 0.85),
  );
  final image = await recorder.endRecording().toImage(800, 1200);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

Future<void> _pumpComic(
  WidgetTester tester, {
  bool hold = false,
  String mode = 'page',
}) async {
  tester.view.physicalSize = const Size(412 * 2, 915 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final repo = LibraryRepository(db);
  addTearDown(db.close);
  late Book book;
  late Uint8List png;
  await tester.runAsync(() async {
    await repo.setSetting(ComicReaderScreen.modeSettingKey, mode);
    await repo.insertParsedBook(
      ParsedBook(
        id: 'comic-gesture',
        title: '星尘旅人',
        author: '画师甲',
        format: 'extension',
        fileName: 'comic',
        chapters: [
          ParsedChapter(title: '第1话', blocks: const [], locator: 'ch0'),
          ParsedChapter(title: '第2话', blocks: const [], locator: 'ch1'),
        ],
      ),
    );
    book = (await repo.getBook('comic-gesture'))!;
    png = await _panelPng();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, child) =>
          RepaintBoundary(key: const ValueKey('shot'), child: child),
      home: ComicReaderScreen(
        book: book,
        repository: repo,
        debugImages: const [
          ComicImage(url: 'https://example.com/p1.jpg'),
          ComicImage(url: 'https://example.com/p2.jpg'),
          ComicImage(url: 'https://example.com/p3.jpg'),
          ComicImage(url: 'https://example.com/p4.jpg'),
          ComicImage(url: 'https://example.com/p5.jpg'),
        ],
        debugImageBytes: png,
        debugHoldImages: hold,
      ),
    ),
  );
  for (var i = 0; i < 15; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pump(const Duration(milliseconds: 150));
    if (find.byKey(const ValueKey('comic-page-view')).evaluate().isNotEmpty &&
        (hold ||
            find.byType(Image).evaluate().isNotEmpty ||
            find
                .byKey(const ValueKey('comic-scroll-view'))
                .evaluate()
                .isNotEmpty)) {
      break;
    }
  }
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
  test('文件头宽高比解析 PNG/JPEG/WebP/GIF', () {
    final png = Uint8List(24)
      ..setAll(0, [0x89, 0x50, 0x4E, 0x47])
      ..buffer.asByteData().setUint32(16, 800)
      ..buffer.asByteData().setUint32(20, 1200);
    expect(comicImageAspectFromBytes(png), closeTo(800 / 1200, 0.001));

    // JPEG: SOI + APP0 + SOF0(高600 宽900)
    final jpg = Uint8List.fromList([
      0xFF,
      0xD8,
      0xFF,
      0xE0,
      0x00,
      0x10,
      ...List.filled(14, 0),
      0xFF,
      0xC0,
      0x00,
      0x11,
      0x08,
      0x02,
      0x58,
      0x03,
      0x84,
      ...List.filled(10, 0),
    ]);
    expect(comicImageAspectFromBytes(jpg), closeTo(900 / 600, 0.001));

    final gif = Uint8List(10)..setAll(0, [0x47, 0x49, 0x46]);
    gif.buffer.asByteData().setUint16(6, 480, Endian.little);
    gif.buffer.asByteData().setUint16(8, 720, Endian.little);
    expect(comicImageAspectFromBytes(gif), closeTo(480 / 720, 0.001));

    expect(comicImageAspectFromBytes(Uint8List.fromList([1, 2, 3])), isNull);
  });

  testWidgets('翻页模式邻页预构建+按屏宽降采样解码', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    late Book book;
    late Uint8List png;
    await tester.runAsync(() async {
      await repo.setSetting(ComicReaderScreen.modeSettingKey, 'page');
      await repo.insertParsedBook(
        ParsedBook(
          id: 'comic-prefetch',
          title: '星尘旅人',
          author: '画师甲',
          format: 'extension',
          fileName: 'comic',
          chapters: [
            ParsedChapter(title: '第1话', blocks: const [], locator: 'ch0'),
          ],
        ),
      );
      book = (await repo.getBook('comic-prefetch'))!;
      png = await _panelPng();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) =>
            RepaintBoundary(key: const ValueKey('shot'), child: child),
        home: ComicReaderScreen(
          book: book,
          repository: repo,
          debugImages: const [
            ComicImage(url: 'https://example.com/p1.jpg'),
            ComicImage(url: 'https://example.com/p2.jpg'),
            ComicImage(url: 'https://example.com/p3.jpg'),
            ComicImage(url: 'https://example.com/p4.jpg'),
          ],
          debugImageBytes: png,
        ),
      ),
    );
    for (var i = 0; i < 15 && find.byType(Image).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    // 给预取定时器+预解码留时间。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byKey(const ValueKey('comic-page-view')), findsOneWidget);
    final pageView = tester.widget<PageView>(
      find.byKey(const ValueKey('comic-page-view')),
    );
    expect(pageView.allowImplicitScrolling, isTrue);
    // 邻页已预构建（当前页之外至少还有一页 Image 在树里）。
    expect(
      find.byType(Image, skipOffstage: false).evaluate().length,
      greaterThanOrEqualTo(2),
    );
    // 解码走 ResizeImage 按屏幕物理宽 412*2=824 降采样。
    final img = tester.widget<Image>(find.byType(Image).first);
    expect(img.image, isA<ResizeImage>());
    expect((img.image as ResizeImage).width, 824);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch41-comic-page-prefetch.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });

  testWidgets('单击非翻页区呼出菜单、双击不缩放、长按看图存图', (tester) async {
    await _pumpComic(tester);
    expect(find.byKey(const ValueKey('comic-menu-button')), findsNothing);
    // 平时全屏无模糊带不洗图。
    expect(find.byType(EdgeBlurBand), findsNothing);
    // x=100 是旧翻页区（24%），现在单击呼出菜单。
    await tester.tapAt(const Offset(100, 457));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('comic-menu-button')), findsOneWidget);
    // 菜单呼出时上下模糊带出现。
    expect(find.byType(EdgeBlurBand), findsNWidgets(2));
    await _shot(tester, 'batch42-comic-chrome-summon.png');
    await tester.tapAt(const Offset(100, 457));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('comic-menu-button')), findsNothing);
    // 双击只是两次单击（呼出又收起），不放大。
    final before = tester.getSize(find.byType(Image).first);
    await tester.tapAt(const Offset(206, 457));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(const Offset(206, 457));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('comic-menu-button')), findsNothing);
    expect(tester.getSize(find.byType(Image).first), before);
    // 长按图片菜单。
    await tester.longPressAt(const Offset(206, 457));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('查看大图'), findsOneWidget);
    expect(find.text('保存到相册'), findsOneWidget);
    expect(find.text('保存到文件'), findsOneWidget);
    await _shot(tester, 'batch42-comic-longpress-menu.png');
    await tester.tap(find.text('查看大图'));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('保存到相册'), findsWidgets);
    expect(find.byTooltip('关闭预览'), findsOneWidget);
    await _shot(tester, 'batch42-comic-preview.png');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
  });

  testWidgets('未加载页可一直连翻，显示加载占位不卡手', (tester) async {
    await _pumpComic(tester, hold: true);
    expect(find.text('第 1 页加载中'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.tapAt(const Offset(400, 457));
      await tester.pump(const Duration(milliseconds: 70));
    }
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.text('第 4 页加载中'), findsOneWidget);
    await _shot(tester, 'batch42-comic-unloaded-flip.png');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
  });

  testWidgets('翻页翻过末页无缝接下一章首图', (tester) async {
    await _pumpComic(tester, hold: true);
    // 连翻 5 次：4 页到末页，第 5 次过末页接第2话。
    for (var i = 0; i < 5; i++) {
      await tester.tapAt(const Offset(400, 457));
      await tester.pump(const Duration(milliseconds: 450));
    }
    await tester.pump(const Duration(milliseconds: 900));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    // 已在第2话第1页（占位页码回到 1），无下一章按钮。
    expect(find.text('第 1 页加载中'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '下一章'), findsNothing);
    await _shot(tester, 'batch42-comic-seamless-page.png');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
  });

  testWidgets('条漫滚到底自动接下一章无按钮', (tester) async {
    await _pumpComic(tester, mode: 'scroll');
    expect(find.byKey(const ValueKey('comic-scroll-view')), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '下一章'), findsNothing);
    // 反复上滑滚到底触发自动衔接。
    for (var i = 0; i < 6; i++) {
      await tester.fling(
        find.byKey(const ValueKey('comic-scroll-view')),
        const Offset(0, -800),
        3000,
      );
      await tester.pump(const Duration(milliseconds: 700));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    // 呼出菜单看底栏章号应已是第 2 章。
    await tester.tapAt(const Offset(206, 457));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('第 2 章'), findsWidgets);
    await _shot(tester, 'batch42-comic-seamless-scroll.png');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
  });
}
