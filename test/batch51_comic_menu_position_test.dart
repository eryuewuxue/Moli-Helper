// Batch51: 漫画亮度/进度控件卡移到底栏上面（与书籍阅读器
// 同位置，顶部只留标题+网址行）；右上角竖三点更多功能加
// 加入书签；API 型扩展章节是 id 不是网址时，原文胶囊显
// homepage + 章节标识，不空白、可复制。
import 'dart:convert';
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
import 'package:moli_reader/features/extensions/extension_http.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';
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

void main() {
  testWidgets('控件卡在底栏上面+竖三点加入书签+API章节来源地址', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final clipboardWrites = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardWrites.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    late Book book;
    late Uint8List png;
    await tester.runAsync(() async {
      await repo.setSetting(ComicReaderScreen.modeSettingKey, 'scroll');
      await repo.insertParsedBook(
        ParsedBook(
          id: 'ext:api-comic:item1',
          title: '星尘旅人',
          author: '画师甲',
          format: 'extension',
          fileName: 'comic',
          chapters: [
            ParsedChapter(
              title: '第1话 初遇',
              blocks: const [],
              locator: '7078280876018270727',
            ),
            ParsedChapter(
              title: '第2话 远行',
              blocks: const [],
              locator: '7078280876018270728',
            ),
          ],
        ),
      );
      // API 型扩展：章节只有 id，来源域名在 ext_book 元数据。
      await repo.setSetting(
        'ext_book:ext:api-comic:item1',
        jsonEncode({
          'extensionId': 'api-comic',
          'type': 'comic',
          'homepage': 'https://m.example.com',
          'item': {'id': 'item1', 'title': '星尘旅人'},
          'chapters': [
            {'id': '7078280876018270727', 'title': '第1话 初遇'},
            {'id': '7078280876018270728', 'title': '第2话 远行'},
          ],
        }),
      );
      book = (await repo.getBook('ext:api-comic:item1'))!;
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
    await tester.tapAt(const Offset(206, 457));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    // 控件卡（进度+亮度）在底栏上面、屏幕下半部，不在顶部。
    final controls = tester.getRect(
      find.byKey(const ValueKey('comic-menu-controls')),
    );
    final contents = tester.getRect(
      find.byKey(const ValueKey('comic-bottom-contents')),
    );
    final title = tester.getRect(find.text('星尘旅人'));
    expect(controls.top, greaterThan(915 / 2));
    expect(controls.bottom, lessThan(contents.top));
    // 控件卡与底栏容器间隔 6，目录钮在容器内还有 4 内边距。
    expect(contents.top - controls.bottom, closeTo(10, 2));
    expect(title.bottom, lessThan(controls.top));
    expect(find.byKey(const ValueKey('comic-progress-slider')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('comic-brightness-slider')),
      findsOneWidget,
    );
    // 胶囊同高同边距（与书籍阅读器量高对照）：标题/网址
    // 胶囊 48、控件卡 102、底栏 56；顶左右 14 上 8，
    // 底左右 16 下 8。
    final titleCapsule = tester.getRect(
      find.byKey(const ValueKey('comic-title-capsule')),
    );
    final urlCapsule = tester.getRect(
      find.byKey(const ValueKey('comic-chapter-url')),
    );
    expect(titleCapsule.height, 48);
    expect(urlCapsule.height, 36);
    // 标题胶囊下 8 间距。
    expect(urlCapsule.top - titleCapsule.bottom, closeTo(8, 1));
    expect(controls.height, 102);
    expect(contents.height, 48);
    expect(titleCapsule.top, closeTo(8, 1));
    expect(urlCapsule.width, titleCapsule.width);
    expect(urlCapsule.left, closeTo(titleCapsule.left, 1));
    expect(urlCapsule.right, closeTo(titleCapsule.right, 1));
    expect(controls.left, closeTo(16, 1));
    expect(controls.right, closeTo(412 - 16, 1));
    expect(contents.bottom, closeTo(915 - 8 - 4, 1));
    // 复制图标在网址胶囊内左侧，刷新单独在右。
    final copyIcon = tester.getRect(
      find.byKey(const ValueKey('comic-copy-url')),
    );
    expect(copyIcon.left, greaterThan(urlCapsule.left));
    expect(copyIcon.right, lessThan(urlCapsule.right));
    final refresh = tester.getRect(find.byKey(const ValueKey('comic-refresh')));
    expect(refresh.left, greaterThan(urlCapsule.left));
    expect(refresh.right, lessThan(urlCapsule.right));
    expect(refresh.height, 36);
    expect(refresh.top, closeTo(urlCapsule.top, 1));

    // 原文胶囊显来源地址（homepage + 章节 id），不空白。
    const sourceText = 'https://m.example.com/7078280876018270727';
    expect(find.text(sourceText), findsOneWidget);
    await _shot(tester, 'batch51-comic-menu.png');

    // 点网址框不复制；网址可左右滑动看长地址（文字左移）；
    // 只有点复制按钮才复制。
    expect(
      find.byKey(const ValueKey('comic-chapter-url-scroll')),
      findsOneWidget,
    );
    // 点网址框可见区（长地址文字中心已超出胶囊，属空白区）。
    await tester.tapAt(
      tester.getCenter(find.byKey(const ValueKey('comic-chapter-url-scroll'))),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(clipboardWrites, isEmpty);
    final urlTextBefore = tester.getRect(find.text(sourceText));
    await tester.drag(
      find.byKey(const ValueKey('comic-chapter-url-scroll')),
      const Offset(-120, 0),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final urlTextAfter = tester.getRect(find.text(sourceText));
    expect(urlTextAfter.left, lessThan(urlTextBefore.left - 20));
    expect(clipboardWrites, isEmpty);
    await tester.tap(find.byKey(const ValueKey('comic-copy-url')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(clipboardWrites, [sourceText]);

    // 右上角竖三点：更多功能里加入书签。
    await tester.tap(find.byKey(const ValueKey('comic-more-button')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('更多功能'), findsOneWidget);
    expect(find.byKey(const ValueKey('comic-add-bookmark')), findsOneWidget);
    expect(find.text('加入书签'), findsOneWidget);
    await _shot(tester, 'batch51-comic-more-menu.png');
    await tester.tap(find.byKey(const ValueKey('comic-add-bookmark')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    final bookmarks = await tester.runAsync(() => repo.listBookmarks(book.id));
    expect(bookmarks, hasLength(1));
    expect(bookmarks!.single.chapterIndex, 0);
    expect(bookmarks.single.blockIndex, 0);

    // 再开更多功能变取消书签，点了真删。
    await tester.tap(find.byKey(const ValueKey('comic-more-button')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('取消书签'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('comic-add-bookmark')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    final after = await tester.runAsync(() => repo.listBookmarks(book.id));
    expect(after, isEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
  });

  testWidgets('退出重进恢复章+页+页内位置（预览/入架同记录）', (tester) async {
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
          id: 'ext:api-comic:item2',
          title: '星尘旅人',
          author: '画师甲',
          format: 'extension',
          fileName: 'comic',
          chapters: [
            ParsedChapter(title: '第1话', blocks: const [], locator: 'c0'),
            ParsedChapter(title: '第2话', blocks: const [], locator: 'c1'),
            ParsedChapter(title: '第3话', blocks: const [], locator: 'c2'),
          ],
        ),
      );
      await repo.saveProgress(
        bookId: 'ext:api-comic:item2',
        chapterIndex: 1,
        blockIndex: 4,
        charOffset: 500,
        percent: 0.5,
        finished: false,
      );
      book = (await repo.getBook('ext:api-comic:item2'))!;
      png = await _panelPng();
    });
    Widget app() => MaterialApp(
      theme: MoliTheme.light(),
      home: ComicReaderScreen(
        book: book,
        repository: repo,
        debugImages: [
          for (var i = 0; i < 8; i++)
            ComicImage(url: 'https://example.com/p$i.jpg'),
        ],
        debugImageBytes: png,
      ),
    );
    for (var round = 0; round < 2; round++) {
      await tester.pumpWidget(app());
      for (var i = 0; i < 20; i++) {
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
      // 恢复到第2话第5页，不是从头。
      expect(find.text('第2话 · 5/8 页'), findsOneWidget);
      final progress = await tester.runAsync(() => repo.getProgress(book.id));
      expect(progress?.chapterIndex, 1);
      expect(progress?.blockIndex, 4);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      final afterExit = await tester.runAsync(() => repo.getProgress(book.id));
      expect(afterExit?.chapterIndex, 1);
      expect(afterExit?.blockIndex, 4);
    }
  });

  test('原生通道直传字节 + 宿主直取不经 JS base64', () async {
    final raw = ExtensionHttpResponse.fromChannel({
      'status': 200,
      'statusText': 'OK',
      'headers': <String, List<String>>{},
      'bodyBytes': Uint8List.fromList([1, 2, 3, 250]),
      'url': 'https://example.com/p.jpg',
      'redirected': false,
      'engine': 'okhttp',
    });
    expect(raw.bodyBytes, [1, 2, 3, 250]);

    ExtensionHttp.debugTransport = (request) async => ExtensionHttpResponse(
      status: 200,
      statusText: 'OK',
      headers: const {},
      bodyBytes: Uint8List.fromList([9, 8, 7]),
      url: request.url,
      redirected: false,
      engine: 'okhttp',
    );
    addTearDown(ExtensionHttp.resetForTest);
    final runtime = ExtensionRuntime(
      const InstalledExtension(
        config: ExtensionConfig(
          id: 'api-comic',
          name: '漫画源',
          version: '1',
          type: 'comic',
          homepage: 'https://m.example.com',
        ),
        script: '',
      ),
      loadStorage: () async => {},
      saveStorage: (_) async {},
    );
    final bytes = await runtime.fetchBytes(
      'https://m.example.com/p.jpg',
      headers: const {'Referer': 'https://m.example.com/'},
    );
    expect(bytes, [9, 8, 7]);
  });
}
