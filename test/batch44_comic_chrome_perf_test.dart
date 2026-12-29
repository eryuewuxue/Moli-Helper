// Batch44: 漫画容器掉帧排查——呼出/收起菜单不重建图片层、
// 点开目录时模糊带暂停、菜单动作不等抽屉退场、长按预览
// 降采样解码。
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
  final image = await recorder.endRecording().toImage(800, 1200);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

Future<void> _pumpComic(WidgetTester tester) async {
  tester.view.physicalSize = const Size(412 * 2, 915 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final repo = LibraryRepository(db);
  addTearDown(db.close);
  late Book book;
  late Uint8List png;
  await tester.runAsync(() async {
    await repo.setSetting(ComicReaderScreen.modeSettingKey, 'scroll');
    await repo.insertParsedBook(
      ParsedBook(
        id: 'comic-chrome-perf',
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
    book = (await repo.getBook('comic-chrome-perf'))!;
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
        ],
        debugImageBytes: png,
      ),
    ),
  );
  for (var i = 0; i < 15; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pump(const Duration(milliseconds: 150));
    if (find.byType(Image).evaluate().isNotEmpty) break;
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

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 300)),
  );
}

void main() {
  testWidgets('呼出收起菜单不重建图片层，目录打开时模糊暂停', (tester) async {
    await _pumpComic(tester);
    final listElement = find
        .byKey(const ValueKey('comic-scroll-view'))
        .evaluate()
        .single;
    await tester.tapAt(const Offset(206, 457));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('comic-menu-button')), findsOneWidget);
    expect(find.byType(EdgeBlurBand), findsNWidgets(2));
    // 图片层 element 未被替换（覆盖层局部更新）。
    expect(
      find.byKey(const ValueKey('comic-scroll-view')).evaluate().single,
      same(listElement),
    );
    await _shot(tester, 'batch44-comic-chrome.png');
    // 点开目录：抽屉出现，模糊带 blurEnabled 暂停。
    await tester.tap(find.byIcon(Icons.list_alt_rounded));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await _shot(tester, 'batch44-comic-contents.png');
    expect(find.byKey(const ValueKey('toc-list')), findsOneWidget);
    for (final e in find.byType(EdgeBlurBand).evaluate()) {
      expect((e.widget as EdgeBlurBand).blurEnabled, isFalse);
    }
    await _teardown(tester);
  });

  testWidgets('菜单切翻页不等抽屉退场立即生效', (tester) async {
    await _pumpComic(tester);
    await tester.tapAt(const Offset(206, 457));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('comic-menu-button')));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.text('翻页左右翻'));
    // 只泵两帧：退场动画未播完，容器已切换。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(find.byKey(const ValueKey('comic-page-view')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    await _teardown(tester);
  });

  testWidgets('长按预览降采样解码', (tester) async {
    await _pumpComic(tester);
    await tester.longPressAt(const Offset(206, 300));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.text('查看大图'));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final images = find.byType(Image).evaluate().map((e) => e.widget as Image);
    expect(images.any((i) => i.image is ResizeImage), isTrue);
    await _shot(tester, 'batch44-comic-preview.png');
    await _teardown(tester);
  });
}
