// Batch36: 漫画全屏沉浸——图片铺满、悬浮层默认隐藏、
// 点中间唤出，模糊带不占图片区。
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

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<Uint8List> _panelPng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const size = Size(412, 700);
  canvas.drawRect(
    Offset.zero & size,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(size.width, size.height),
        [const Color(0xFF7FB2E5), const Color(0xFF2F5D8A)],
      ),
  );
  canvas.drawCircle(
    const Offset(206, 280),
    110,
    Paint()..color = Colors.white.withValues(alpha: 0.85),
  );
  canvas.drawRect(
    const Rect.fromLTWH(40, 520, 332, 30),
    Paint()..color = Colors.white.withValues(alpha: 0.55),
  );
  final image = await recorder.endRecording().toImage(412, 700);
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
  testWidgets('漫画全屏沉浸：默认隐藏悬浮层、点中间唤出、图片宽满', (tester) async {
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
          id: 'comic-fullscreen',
          title: '星尘旅人',
          author: '画师甲',
          format: 'extension',
          fileName: 'comic',
          chapters: [
            ParsedChapter(title: '第1话', blocks: const [], locator: 'ch0'),
          ],
        ),
      );
      book = (await repo.getBook('comic-fullscreen'))!;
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
          ],
          debugImageBytes: png,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    for (var i = 0; i < 10 && find.byType(Image).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }

    // 条漫全屏：无悬浮层、图片宽满 412。
    expect(find.byKey(const ValueKey('comic-scroll-view')), findsOneWidget);
    expect(find.byKey(const ValueKey('comic-menu-button')), findsNothing);
    final imgSize = tester.getSize(find.byType(Image).first);
    expect(imgSize.width, closeTo(412, 1));
    await _shoot(tester, 'batch36-comic-scroll-fullscreen.png');

    // 点中间唤出悬浮层。
    await tester.tapAt(const Offset(206, 457));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('comic-menu-button')), findsOneWidget);
    await _shoot(tester, 'batch36-comic-chrome.png');

    // 切翻页后点中间收起，整页全屏。
    await tester.tap(find.byKey(const ValueKey('comic-menu-button')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.textContaining('翻页左右翻'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('comic-page-view')), findsOneWidget);
    await tester.tapAt(const Offset(206, 457));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('comic-menu-button')), findsNothing);
    await _shoot(tester, 'batch36-comic-page-fullscreen.png');
  });
}
