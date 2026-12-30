// Batch53: 漫画菜单呼出时锁定底层——不能滑动/翻页、
// 不能捏合/长按控制图片，点空白只关菜单；关菜单后
// 滑动立即恢复。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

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
    const Offset(400, 520),
    190,
    Paint()..color = const Color(0xFFF5EFE0),
  );
  final image = await recorder.endRecording().toImage(800, 1200);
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

Future<({LibraryRepository repo, Book book, Uint8List png})> _setup(
  WidgetTester tester, {
  required String mode,
  required String id,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final repo = LibraryRepository(db);
  addTearDown(db.close);
  late Book book;
  late Uint8List png;
  await tester.runAsync(() async {
    await repo.setSetting(ComicReaderScreen.modeSettingKey, mode);
    await repo.insertParsedBook(
      ParsedBook(
        id: id,
        title: '星尘旅人',
        author: '画师甲',
        format: 'extension',
        fileName: 'comic',
        chapters: [
          ParsedChapter(title: '第1话 初遇', blocks: const [], locator: 'c1'),
        ],
      ),
    );
    book = (await repo.getBook(id))!;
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
  for (var i = 0; i < 15; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
    await tester.pump(const Duration(milliseconds: 120));
    if (find.byType(Image).evaluate().isNotEmpty) break;
  }
  expect(find.byType(Image), findsWidgets);
  return (repo: repo, book: book, png: png);
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tapAt(const Offset(206, 457));
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
  expect(find.byKey(const ValueKey('comic-chrome-barrier')), findsOneWidget);
  expect(find.byKey(const ValueKey('comic-menu-controls')), findsOneWidget);
}

void main() {
  testWidgets('条漫菜单开着不能滑动/捏合/长按，点空白只关菜单', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await _setup(tester, mode: 'scroll', id: 'ext:lock-comic:scroll');
    expect(find.byKey(const ValueKey('comic-scroll-view')), findsOneWidget);

    double scrollPixels() => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('comic-scroll-view')),
            matching: find.byType(Scrollable),
          ),
        )
        .position
        .pixels;

    await _openMenu(tester);
    await _shot(tester, 'batch53-comic-menu-lock.png');
    final before = scrollPixels();

    // 菜单开着上下拖：底层不滑动，菜单也不误关。
    await tester.dragFrom(const Offset(206, 500), const Offset(0, -320));
    await tester.pump(const Duration(milliseconds: 400));
    expect(scrollPixels(), before);
    expect(find.byKey(const ValueKey('comic-menu-controls')), findsOneWidget);

    // 长按图片区：不出图片菜单，菜单仍开着。
    await tester.longPressAt(const Offset(206, 457));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('保存到相册'), findsNothing);
    expect(find.text('查看大图'), findsNothing);
    expect(find.byKey(const ValueKey('comic-menu-controls')), findsOneWidget);
    expect(scrollPixels(), before);

    // 双指捏合：图片不放大，底层不滑动，菜单不误关。
    final g1 = await tester.startGesture(const Offset(150, 457));
    final g2 = await tester.startGesture(const Offset(262, 457));
    await g1.moveBy(const Offset(-70, 0));
    await g2.moveBy(const Offset(70, 0));
    await tester.pump(const Duration(milliseconds: 100));
    await g1.up();
    await g2.up();
    await tester.pump(const Duration(milliseconds: 300));
    final transforms = tester.widgetList<Transform>(
      find.descendant(
        of: find.byKey(const ValueKey('comic-scroll-view')),
        matching: find.byType(Transform),
      ),
    );
    expect(transforms, isNotEmpty);
    for (final t in transforms) {
      expect(t.transform.getMaxScaleOnAxis(), closeTo(1, 0.001));
    }
    expect(scrollPixels(), before);
    expect(find.byKey(const ValueKey('comic-menu-controls')), findsOneWidget);

    // 点空白只关菜单：不滑动、不翻页。
    await tester.tapAt(const Offset(206, 457));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.byKey(const ValueKey('comic-menu-controls')), findsNothing);
    expect(scrollPixels(), before);

    // 关菜单后滑动立即恢复。
    await tester.dragFrom(const Offset(206, 500), const Offset(0, -320));
    await tester.pump(const Duration(milliseconds: 400));
    expect(scrollPixels(), greaterThan(before));
    expect(tester.takeException(), isNull);
  });

  testWidgets('翻页模式菜单开着不能翻页，点边缘空白只关菜单', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await _setup(tester, mode: 'page', id: 'ext:lock-comic:page');
    expect(find.byKey(const ValueKey('comic-page-view')), findsOneWidget);

    await _openMenu(tester);
    expect(find.textContaining('1/4 页'), findsOneWidget);

    // 菜单开着横拖：不翻页，菜单不误关。
    await tester.dragFrom(const Offset(320, 457), const Offset(-260, 0));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('1/4 页'), findsOneWidget);
    expect(find.byKey(const ValueKey('comic-menu-controls')), findsOneWidget);

    // 点右边缘（原翻页区）空白：只关菜单，不翻页。
    await tester.tapAt(const Offset(390, 457));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.byKey(const ValueKey('comic-menu-controls')), findsNothing);
    // 菜单已关，页码文字随顶栏卸载；重开菜单确认仍在第 1 页。
    await _openMenu(tester);
    expect(find.textContaining('1/4 页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
