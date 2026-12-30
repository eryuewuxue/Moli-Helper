// Batch47: 漫画菜单改版——底栏目录/翻页方式/设置三项，
// 顶栏书名下居中章节·页码（可左右滑），其下与书籍阅读器
// 同一套进度（页数/章节设置里调）+自动亮度滑条；书籍
// 阅读器顶栏书名/章节改居中。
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
    const Offset(400, 480),
    200,
    Paint()..color = Colors.white.withValues(alpha: 0.85),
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

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 300)),
  );
}

void main() {
  testWidgets('漫画菜单：底栏三项+顶栏居中章页+进度亮度滑条+设置调章节', (tester) async {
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
          id: 'comic-menu-align',
          title: '星尘旅人',
          author: '画师甲',
          format: 'extension',
          fileName: 'comic',
          chapters: [
            ParsedChapter(title: '第1话 初遇', blocks: const [], locator: 'ch0'),
            ParsedChapter(title: '第2话 远行', blocks: const [], locator: 'ch1'),
            ParsedChapter(title: '第3话 归途', blocks: const [], locator: 'ch2'),
          ],
        ),
      );
      book = (await repo.getBook('comic-menu-align'))!;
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
        ),
      ),
    );
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 150));
      if (find
              .byKey(const ValueKey('comic-scroll-view'))
              .evaluate()
              .isNotEmpty &&
          find.byType(Image).evaluate().isNotEmpty) {
        break;
      }
    }
    // 点中间呼出菜单。
    await tester.tapAt(const Offset(206, 457));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    // 底栏三项：目录 / 条漫（翻页方式）/ 设置。
    expect(find.byKey(const ValueKey('comic-bottom-contents')), findsOneWidget);
    expect(find.byKey(const ValueKey('comic-bottom-mode')), findsOneWidget);
    expect(find.byKey(const ValueKey('comic-menu-button')), findsOneWidget);
    expect(find.text('目录'), findsOneWidget);
    expect(find.text('条漫'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);

    // 顶栏书名居中、章节·页码在书名下面居中。
    final titleCenter = tester.getCenter(find.text('星尘旅人'));
    expect(titleCenter.dx, closeTo(206, 2));
    final chapterPage = find.text('第1话 初遇 · 1/5 页');
    expect(chapterPage, findsOneWidget);
    final cpCenter = tester.getCenter(chapterPage);
    expect(cpCenter.dx, closeTo(206, 2));
    expect(cpCenter.dy, greaterThan(titleCenter.dy));
    expect(find.byKey(const ValueKey('comic-title-scroll')), findsOneWidget);

    // 底栏上面控件卡：进度+亮度滑条、自动亮度钮、上下章。
    expect(find.byKey(const ValueKey('comic-progress-slider')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('comic-brightness-slider')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('comic-brightness-mode')), findsOneWidget);
    // 竖三点 + 复制|原文网址|刷新行（左/中/右）。
    expect(find.byKey(const ValueKey('comic-more-button')), findsOneWidget);
    expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
    final copyC = tester.getCenter(
      find.byKey(const ValueKey('comic-copy-url')),
    );
    final urlC = tester.getCenter(
      find.byKey(const ValueKey('comic-chapter-url')),
    );
    final refreshC = tester.getCenter(
      find.byKey(const ValueKey('comic-refresh')),
    );
    expect(copyC.dx, lessThan(urlC.dx));
    expect(urlC.dx, lessThan(refreshC.dx));
    expect(urlC.dy, closeTo(copyC.dy, 2));
    await _shot(tester, 'batch49-comic-menu.png');

    // 进度滑条拖到末页（页数模式）。
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('comic-progress-slider')),
    );
    slider.onChanged!(1.0);
    slider.onChangeEnd!(1.0);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('第1话 初遇 · 5/5 页'), findsOneWidget);

    // 设置里把进度条调成章节，滑条变章节刻度。
    await tester.tap(find.byKey(const ValueKey('comic-menu-button')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('漫画设置'), findsOneWidget);
    expect(find.text('进度条'), findsOneWidget);
    expect(find.text('翻页方式'), findsOneWidget);
    // 多功能删重复项：书签/刷新/上下章不在设置里。
    expect(find.textContaining('添加书签'), findsNothing);
    expect(find.text('刷新本章图片'), findsNothing);
    await _shot(tester, 'batch49-comic-settings.png');
    await tester.tap(find.text('章节'));
    await tester.pump(const Duration(milliseconds: 300));
    final rawPrefs = await tester.runAsync<String?>(
      () => repo.getSetting(readerMenuPrefsKey),
    );
    final prefs = ReaderMenuPrefs.decode(rawPrefs);
    expect(prefs.progressBarMode, ReaderProgressBarMode.chapter);
    await tester.tapAt(const Offset(206, 120));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    final chapterSlider = tester.widget<Slider>(
      find.byKey(const ValueKey('comic-progress-slider')),
    );
    expect(chapterSlider.divisions, 2);
    expect(chapterSlider.label, contains('第 1/3 章'));

    // 底栏翻页方式直接切换两档。
    await tester.tap(find.byKey(const ValueKey('comic-bottom-mode')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('comic-page-view')), findsOneWidget);
    expect(find.text('翻页'), findsOneWidget);
    await _teardown(tester);
  });

  testWidgets('书籍阅读器顶栏书名章节居中', (tester) async {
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
          id: 'reader-center-title',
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
      book = (await repo.getBook('reader-center-title'))!;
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
    expect(find.byKey(const ValueKey('reader-title-scroll')), findsOneWidget);
    // 顶栏胶囊内书名/章节居中（胶囊中心即标题中心）。
    final scrollBox = tester.getRect(
      find.byKey(const ValueKey('reader-title-scroll')),
    );
    final title = find.text('茉莉测试书');
    expect(title, findsWidgets);
    // 取顶栏那一份（y 最小）。
    var topTitle = tester.getCenter(title.first);
    for (final e in title.evaluate()) {
      final c = tester.getCenter(find.byWidget(e.widget));
      if (c.dy < topTitle.dy) topTitle = c;
    }
    expect(topTitle.dx, closeTo(scrollBox.center.dx, 2));
    // 竖三点 + 复制|原文网址|刷新行。
    expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
    final copyC = tester.getCenter(
      find.byKey(const ValueKey('reader-copy-url')),
    );
    final urlC = tester.getCenter(
      find.byKey(const ValueKey('reader-chapter-url')),
    );
    final refreshC = tester.getCenter(
      find.byKey(const ValueKey('reader-refresh')),
    );
    expect(copyC.dx, lessThan(urlC.dx));
    expect(urlC.dx, lessThan(refreshC.dx));
    expect(find.text('本地书籍'), findsOneWidget); // 本地书胶囊显本地书籍
    expect(
      find.byKey(const ValueKey('reader-chapter-url-scroll')),
      findsOneWidget,
    );
    // 胶囊同高同边距量高（与漫画 batch51 对照）：网址胶囊
    // 48、控件卡 102、底栏 56；复制图标在胶囊内左侧。
    final urlCapsule = tester.getRect(
      find.byKey(const ValueKey('reader-chapter-url')),
    );
    final controls = tester.getRect(
      find.byKey(const ValueKey('reader-menu-progress')),
    );
    final bottomBar = tester.getRect(
      find.byKey(const ValueKey('reader-bottom-bar')),
    );
    expect(urlCapsule.height, 36);
    expect(urlCapsule.width, 272); // 与顶部书名胶囊齐平
    expect(urlCapsule.left, closeTo(70, 1));
    expect(controls.height, 102);
    expect(controls.left, closeTo(16, 1));
    expect(bottomBar.height, greaterThan(56));
    final refreshBtn = tester.getRect(
      find.byKey(const ValueKey('reader-refresh')),
    );
    expect(refreshBtn.height, 36);
    expect(refreshBtn.top, closeTo(urlCapsule.top, 1));
    expect(refreshBtn.right, lessThan(urlCapsule.right));
    final copyIcon = tester.getRect(
      find.byKey(const ValueKey('reader-copy-url')),
    );
    expect(copyIcon.left, greaterThan(urlCapsule.left));
    expect(copyIcon.right, lessThan(urlCapsule.right));
    await _shot(tester, 'batch49-reader-menu.png');
    await _teardown(tester);
  });
}
