// Batch55: 原文地址胶囊无域名兜底时只显地址本身，
// 不带「来源：」前缀（漫画+书籍两容器）。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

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

Future<Uint8List> _png() async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 800, 1200),
    Paint()..color = const Color(0xFF8FB8E8),
  );
  final image = await recorder.endRecording().toImage(800, 1200);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

void main() {
  testWidgets('漫画胶囊兜底无来源前缀', (tester) async {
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
          id: 'ext:api-comic:item9',
          title: '星尘旅人',
          author: '画师甲',
          format: 'extension',
          fileName: 'comic',
          chapters: [
            ParsedChapter(title: '第1话', blocks: const [], locator: 'c1'),
          ],
        ),
      );
      // 无 homepage/baseUrl：走兜底分支。
      await repo.setSetting(
        'ext_book:ext:api-comic:item9',
        jsonEncode({
          'extensionId': 'api-comic',
          'type': 'comic',
          'chapters': [
            {'id': 'c1', 'title': '第1话'},
          ],
        }),
      );
      book = (await repo.getBook('ext:api-comic:item9'))!;
      png = await _png();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) =>
            RepaintBoundary(key: const ValueKey('shot'), child: child),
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
    await tester.tapAt(const Offset(206, 457));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('api-comic · 章节 c1'), findsOneWidget);
    expect(find.textContaining('来源：'), findsNothing);
    await _shot(tester, 'batch55-comic-url-no-source.png');
    expect(tester.takeException(), isNull);
  });

  testWidgets('书籍胶囊兜底无来源前缀', (tester) async {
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
          id: 'ext:api-book:item9',
          title: '茉莉测试书',
          author: '作者',
          format: 'extension',
          fileName: 'book',
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [
                for (var i = 0; i < 16; i++)
                  ContentBlock.paragraph('标记$i。茉莉在窗边慢慢翻着旧书。'),
              ],
              locator: 'ch1',
            ),
          ],
        ),
      );
      await repo.setSetting(
        'ext_book:ext:api-book:item9',
        jsonEncode({
          'extensionId': 'api-book',
          'chapters': [
            {'id': 'ch1', 'title': '第一章'},
          ],
        }),
      );
      book = (await repo.getBook('ext:api-book:item9'))!;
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
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tapAt(const Offset(206, 450));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('api-book · 章节 ch1'), findsOneWidget);
    expect(find.textContaining('来源：'), findsNothing);
    await _shot(tester, 'batch55-reader-url-no-source.png');
    expect(tester.takeException(), isNull);
  });
}
