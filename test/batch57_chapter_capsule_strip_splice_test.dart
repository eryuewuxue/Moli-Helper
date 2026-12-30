// Batch57: 两容器章节行在书名胶囊内书名下、按胶囊居中；
// 漫画条漫多章图片连续拼接，上下滑动无缝跨章不整章切换。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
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

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  testWidgets('漫画章节行胶囊内居中 + 条漫拼接连续跨章', (tester) async {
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
          id: 'ext:strip-splice',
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
      book = (await repo.getBook('ext:strip-splice'))!;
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
          initialChapter: 1,
          debugImages: const [
            ComicImage(url: 'https://example.com/p1.jpg'),
            ComicImage(url: 'https://example.com/p2.jpg'),
          ],
          debugImageBytes: png,
        ),
      ),
    );
    await _settle(tester);
    expect(find.byKey(const ValueKey('comic-scroll-view')), findsOneWidget);
    expect(find.byType(Image), findsWidgets);
    // 邻章段已拼入同一列表（上一章/下一章段都在树里）。
    expect(
      find.byKey(const ValueKey('comic-strip-chapter-0'), skipOffstage: false),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('comic-strip-chapter-2'), skipOffstage: false),
      findsOneWidget,
    );

    // 菜单：章节·页码在书名胶囊内书名下，按胶囊居中。
    await tester.tapAt(const Offset(206, 457));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    final titleCapsule = tester.getRect(
      find.byKey(const ValueKey('comic-title-capsule')),
    );
    expect(find.byKey(const ValueKey('comic-chapter-capsule')), findsNothing);
    final chapterLine = tester.getRect(find.textContaining('第2话 · 1/2 页'));
    final bookLine = tester.getRect(find.text('星尘旅人'));
    expect(chapterLine.center.dx, closeTo(titleCapsule.center.dx, 1));
    expect(chapterLine.top, greaterThan(bookLine.bottom - 1));
    expect(chapterLine.bottom, lessThanOrEqualTo(titleCapsule.bottom));
    await _shot(tester, 'batch57-comic-chapter-in-capsule.png');
    // 关菜单。
    await tester.tapAt(const Offset(206, 457));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    // 连续上滑跨进第3话：无衔接转圈、无整章切换回顶，
    // 滚动偏移单调前进。
    double offset() => tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .pixels;
    var last = offset();
    for (var i = 0; i < 8; i++) {
      await tester.dragFrom(const Offset(206, 700), const Offset(0, -650));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('正在衔接…'), findsNothing);
      final now = offset();
      expect(now, greaterThanOrEqualTo(last - 1));
      last = now;
      if (find
          .textContaining('第3话', skipOffstage: false)
          .evaluate()
          .isNotEmpty) {
        // 章节行口径已切到第3话（菜单关着也更新）。
        final capsuleText = find.textContaining('第3话 ·', skipOffstage: false);
        if (capsuleText.evaluate().isNotEmpty) break;
      }
    }
    await _settle(tester);
    expect(find.textContaining('第3话 ·', skipOffstage: false), findsWidgets);

    // 连续下滑跨回第1话（往前拼接段同样连续）。
    for (var i = 0; i < 10; i++) {
      await tester.dragFrom(const Offset(206, 250), const Offset(0, 650));
      await tester.pump(const Duration(milliseconds: 350));
      if (find
          .textContaining('第1话 ·', skipOffstage: false)
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    await _settle(tester);
    expect(find.textContaining('第1话 ·', skipOffstage: false), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('书籍阅读器章节行胶囊内居中', (tester) async {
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
          id: 'reader-chapter-in-capsule',
          title: '茉莉测试书',
          author: '作者',
          format: 'txt',
          fileName: 'test.txt',
          chapters: [
            ParsedChapter(
              title: '第一章 初遇',
              blocks: [
                for (var i = 0; i < 16; i++)
                  ContentBlock.paragraph(
                    '标记$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                    '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。',
                  ),
              ],
            ),
          ],
        ),
      );
      book = (await repo.getBook('reader-chapter-in-capsule'))!;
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
    final titleCapsule = tester.getRect(
      find.byKey(const ValueKey('reader-title-capsule')),
    );
    expect(find.byKey(const ValueKey('reader-chapter-capsule')), findsNothing);
    final chapterLine = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('reader-chapter-scroll')),
        matching: find.text('第一章 初遇'),
      ),
    );
    final bookLine = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('reader-title-scroll')),
        matching: find.text('茉莉测试书'),
      ),
    );
    expect(chapterLine.center.dx, closeTo(titleCapsule.center.dx, 1));
    expect(chapterLine.top, greaterThan(bookLine.bottom - 1));
    expect(chapterLine.bottom, lessThanOrEqualTo(titleCapsule.bottom));
    await _shot(tester, 'batch57-reader-chapter-in-capsule.png');
    expect(tester.takeException(), isNull);
  });
}
