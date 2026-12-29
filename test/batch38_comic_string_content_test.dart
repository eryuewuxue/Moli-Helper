// Batch38: comic getContent 误返回 String 兼容——JSON/单URL/
// HTML img/换行逗号分隔；全失败报错附返回前200字并进调试日志。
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
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String contentReturn) =>
    '''
var config = { id: "com.demo.stringcomic", name: "字符串漫画",
  version: "1.0.0", type: "comic", homepage: "https://example.com" };
async function search(key, page) { return [{id:"m1", title:"星尘旅人"}]; }
async function getChapters(item) { return [{id:"ch0", title:"第1话"}]; }
async function getContent(chapter, item) { return $contentReturn; }
''';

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
  final image = await recorder.endRecording().toImage(412, 700);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

void main() {
  test('String 四形态：JSON/单URL/HTML/分隔列表', () {
    final base = Uri.parse('https://example.com/comic/');
    // JSON 数组与对象
    expect(
      parseComicImages(
        '["https://cdn.example.com/1.jpg", "2.jpg"]',
        base: base,
      )!.map((e) => e.url),
      ['https://cdn.example.com/1.jpg', 'https://example.com/comic/2.jpg'],
    );
    expect(
      parseComicImages(
        '{"images":[{"url":"/a.jpg","referer":"https://example.com/"}]}',
      )!.single.headers['Referer'],
      'https://example.com/',
    );
    expect(
      parseComicImages('"https://cdn.example.com/x.jpg"')!.single.url,
      'https://cdn.example.com/x.jpg',
    );
    // 单 URL（绝对/相对/协议相对）
    expect(
      parseComicImages('https://cdn.example.com/only.jpg')!.single.url,
      'https://cdn.example.com/only.jpg',
    );
    expect(
      parseComicImages('/p/only.jpg', base: base)!.single.url,
      'https://example.com/p/only.jpg',
    );
    expect(
      parseComicImages('//cdn.example.com/only.jpg', base: base)!.single.url,
      'https://cdn.example.com/only.jpg',
    );
    // HTML img：懒加载属性优先、实体解码、相对补全、去重
    final html = parseComicImages(
      '<div><img src="https://example.com/loading.gif" '
      'data-src="https://cdn.example.com/1.jpg?a=1&amp;b=2">'
      "<img src='/p/2.jpg'>"
      '<img data-original="3.jpg">'
      '<img src="https://cdn.example.com/1.jpg?a=1&b=2"></div>',
      base: base,
    )!;
    expect(html.map((e) => e.url), [
      'https://cdn.example.com/1.jpg?a=1&b=2',
      'https://example.com/p/2.jpg',
      'https://example.com/comic/3.jpg',
    ]);
    // 换行/逗号分隔
    expect(
      parseComicImages(
        'https://cdn.example.com/1.jpg\nhttps://cdn.example.com/2.jpg, /p/3.jpg',
        base: base,
      )!.map((e) => e.url),
      [
        'https://cdn.example.com/1.jpg',
        'https://cdn.example.com/2.jpg',
        'https://example.com/p/3.jpg',
      ],
    );
    // 普通正文/空/无图 HTML 仍判空，不误判
    expect(parseComicImages('这一话讲的是少年出发的故事。'), isNull);
    expect(parseComicImages(''), isNull);
    expect(parseComicImages('<p>没有图片</p>'), isNull);
    expect(parseComicImages({'text': 'x'}), isNull);
  });

  test('getComicImages 全链：HTML String 可读，垃圾 String 报错带预览进日志', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final ext = await store.importScript(
      _script(
        "'<img src=\"https://cdn.example.com/1.jpg\">"
        "<img data-src=\"/p/2.jpg\">'",
      ),
    );
    final item = (await store.search(ext, '', 1)).first;
    final chapter = (await store.getChapters(ext, item)).first;
    final images = await store.getComicImages(ext, chapter, item);
    expect(images.map((e) => e.url), [
      'https://cdn.example.com/1.jpg',
      'https://example.com/p/2.jpg',
    ]);

    final junk = '源站维护中，请稍后再试。' * 30; // >200 字
    final bad = await store.importScript(_script("'$junk'"));
    final badItem = (await store.search(bad, '', 1)).first;
    final badChapter = (await store.getChapters(bad, badItem)).first;
    await expectLater(
      store.getComicImages(bad, badChapter, badItem),
      throwsA(
        isA<ExtensionException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('实际返回 String'),
            contains('返回前200字：${junk.substring(0, 200)}'),
          ),
        ),
      ),
    );
    final logs = store.runtimeFor(bad).logs.map((e) => e.message).join('\n');
    expect(logs, contains('返回前200字：${junk.substring(0, 200)}'));
  });

  testWidgets('HTML String 解析后进漫画全屏截图', (tester) async {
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
          id: 'comic-string',
          title: '星尘旅人',
          author: '画师甲',
          format: 'extension',
          fileName: 'comic',
          chapters: [
            ParsedChapter(title: '第1话', blocks: const [], locator: 'ch0'),
          ],
        ),
      );
      book = (await repo.getBook('comic-string'))!;
      png = await _panelPng();
    });
    final images = parseComicImages(
      '<img src="https://cdn.example.com/1.jpg">'
      '<img src="https://cdn.example.com/2.jpg">',
    )!;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) =>
            RepaintBoundary(key: const ValueKey('shot'), child: child),
        home: ComicReaderScreen(
          book: book,
          repository: repo,
          debugImages: images,
          debugImageBytes: png,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    for (var i = 0; i < 10 && find.byType(Image).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.byKey(const ValueKey('comic-scroll-view')), findsOneWidget);
    expect(find.byType(Image), findsWidgets);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch38-comic-string-html.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });

  testWidgets('导入按钮文案统一「确认导入」截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, child) =>
              RepaintBoundary(key: const ValueKey('shot'), child: child),
          home: const ExtensionImportPage(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    // 链接导入与粘贴导入两处确认按钮统一文案，旧文案消失。
    expect(find.text('确认导入'), findsNWidgets(2));
    expect(find.text('下载并导入'), findsNothing);
    expect(find.text('导入粘贴的代码'), findsNothing);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch38-import-confirm-label.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
