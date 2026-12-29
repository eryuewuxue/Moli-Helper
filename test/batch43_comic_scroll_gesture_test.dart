// Batch43: 条漫上下滑不跟手修复——单指滑动让给 ListView
// （含斜滑），双指捏合才接管缩放，放大后纵向仍可滚动；
// 光圈加载完立即消失不残留。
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
import 'package:moli_reader/widgets/moli_spinner.dart';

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

Future<void> _pumpComic(WidgetTester tester, {bool hold = false}) async {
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
        id: 'comic-scroll-gesture',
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
    book = (await repo.getBook('comic-scroll-gesture'))!;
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
    if (find.byKey(const ValueKey('comic-scroll-view')).evaluate().isNotEmpty &&
        (hold || find.byType(Image).evaluate().isNotEmpty)) {
      break;
    }
  }
}

double _scrollPixels(WidgetTester tester) {
  final state = tester.state<ScrollableState>(find.byType(Scrollable).first);
  return state.position.pixels;
}

double _maxTransformScale(WidgetTester tester) {
  var maxScale = 1.0;
  for (final element in find.byType(Transform).evaluate()) {
    final widget = element.widget as Transform;
    final scale = widget.transform.getMaxScaleOnAxis();
    if (scale > maxScale) maxScale = scale;
  }
  return maxScale;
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
  testWidgets('条漫单指小步斜滑跟手滚动不被缩放抢', (tester) async {
    await _pumpComic(tester);
    expect(find.byKey(const ValueKey('comic-scroll-view')), findsOneWidget);
    // 光圈加载完立即消失：首图已出，视口内无光圈残留。
    expect(find.byType(MoliSpinner), findsNothing);
    final before = _scrollPixels(tester);
    // 真机式小步斜滑：每步横移 6、纵移 -14，共 10 步。
    // 旧 InteractiveViewer 在斜滑时缩放识别器先赢竞技场，
    // 列表滑不动；新识别器单指超 slop 立即让给列表。
    final gesture = await tester.startGesture(const Offset(206, 700));
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(6, -14));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await _shot(tester, 'batch43-comic-scroll-drag.png');
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_scrollPixels(tester), greaterThan(before + 60));
    await _teardown(tester);
  });

  testWidgets('条漫双指捏合缩放，放大后纵向仍可滚动', (tester) async {
    await _pumpComic(tester);
    final g1 = await tester.startGesture(const Offset(156, 457));
    final g2 = await tester.startGesture(const Offset(256, 457));
    for (var i = 0; i < 8; i++) {
      await g1.moveBy(const Offset(-12, 0));
      await g2.moveBy(const Offset(12, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g1.up();
    await g2.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_maxTransformScale(tester), greaterThan(1.3));
    await _shot(tester, 'batch43-comic-pinch-zoom.png');
    // 放大后单指纵向滑动仍让给列表，不卡在图片平移。
    final before = _scrollPixels(tester);
    final gesture = await tester.startGesture(const Offset(206, 700));
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -16));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_scrollPixels(tester), greaterThan(before + 60));
    await _teardown(tester);
  });

  testWidgets('未加载光圈在，加载完立即消失', (tester) async {
    await _pumpComic(tester, hold: true);
    expect(find.byType(MoliSpinner), findsWidgets);
    await _shot(tester, 'batch43-comic-loading-spinner.png');
    await _teardown(tester);
  });
}
