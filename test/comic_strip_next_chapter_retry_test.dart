// 漫画条漫章间衔接滑不动修复：邻章段取图失败不再静默，
// 章尾提示条显示失败并可点按重试，拼上后继续连续滚动；
// 接近拼接窗口边缘时按已拼最后一章提前预拼再下一章。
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

Future<void> _pumpFor(WidgetTester tester, int rounds) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  testWidgets('条漫下一章取图失败章尾可重试，拼上后继续滚并预拼再下一章', (tester) async {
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
          id: 'ext:strip-retry',
          title: '星尘旅人',
          author: '画师甲',
          format: 'extension',
          fileName: 'comic',
          chapters: [
            ParsedChapter(title: '第1话', blocks: const [], locator: 'c1'),
            ParsedChapter(title: '第2话', blocks: const [], locator: 'c2'),
            ParsedChapter(title: '第3话', blocks: const [], locator: 'c3'),
          ],
        ),
      );
      book = (await repo.getBook('ext:strip-retry'))!;
      png = await _panelPng();
    });

    // 第2话首次取图失败（模拟扩展通道故障），重试成功。
    final loaderCalls = <int>[];
    var chapter2Attempts = 0;
    Future<List<ComicImage>> loader(int chapter) async {
      loaderCalls.add(chapter);
      if (chapter == 1 && ++chapter2Attempts == 1) {
        throw StateError('扩展取图失败（模拟）');
      }
      return [
        ComicImage(url: 'https://example.com/c$chapter-p1.jpg'),
        ComicImage(url: 'https://example.com/c$chapter-p2.jpg'),
      ];
    }

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) =>
            RepaintBoundary(key: const ValueKey('shot'), child: child),
        home: ComicReaderScreen(
          book: book,
          repository: repo,
          initialChapter: 0,
          debugChapterLoader: loader,
          debugImageBytes: png,
        ),
      ),
    );
    await _pumpFor(tester, 12);
    expect(find.byType(Image), findsWidgets);
    expect(loaderCalls, contains(1), reason: '落章应立即预拼下一章段');

    // 滚到章尾：失败不再是死提示，显示原因可点按重试。
    for (var i = 0; i < 6; i++) {
      await tester.dragFrom(const Offset(206, 700), const Offset(0, -700));
      await tester.pump(const Duration(milliseconds: 350));
      if (find.text('下一章加载失败，点按重试').evaluate().isNotEmpty) break;
    }
    await _pumpFor(tester, 4);
    expect(find.text('下一章加载失败，点按重试'), findsOneWidget);
    expect(find.textContaining('扩展取图失败'), findsOneWidget);
    await _shot(tester, 'comic-strip-next-retry.png');

    // 点按重试：第2话段拼上，章尾提示条被顶替为第3话。
    await tester.tap(find.byKey(const ValueKey('comic-strip-next-boundary')));
    await _pumpFor(tester, 8);
    expect(chapter2Attempts, 2);
    expect(find.text('下一章加载失败，点按重试'), findsNothing);

    // 继续下滑滚进第2话，并接近窗口边缘预拼第3话。
    for (var i = 0; i < 10; i++) {
      await tester.dragFrom(const Offset(206, 700), const Offset(0, -700));
      await tester.pump(const Duration(milliseconds: 350));
      if (loaderCalls.contains(2)) break;
    }
    await _pumpFor(tester, 6);
    expect(loaderCalls, contains(2), reason: '接近边缘应按已拼最后一章预拼再下一章');
    expect(tester.takeException(), isNull);
  });
}
