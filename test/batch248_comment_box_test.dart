// batch248：正文评论框（文中/文后插入，不破坏排版分页）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/core/reader_settings.dart';

/// widget test 不加载图标/系统字体，截图前显式加载内置宋体与
/// MaterialIcons（同 browser_top_bar_test 做法，缺失则跳过）。
Future<void> _loadScreenshotFonts() async {
  Future<void> load(String family, String path) async {
    final file = File(path);
    if (!file.existsSync()) return;
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(file.readAsBytesSync().buffer)));
    await loader.load();
  }

  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    final candidate =
        '${dir.path}/bin/cache/artifacts/material_fonts/'
        'MaterialIcons-Regular.otf';
    if (File(candidate).existsSync()) {
      await load('MaterialIcons', candidate);
      break;
    }
    if (dir.parent.path == dir.path) break;
    dir = dir.parent;
  }
  await load('Noto Serif SC', 'assets/fonts/NotoSerifSC-VF.ttf');
  await load(
    'Noto Sans CJK SC',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
  );
  await load(
    'Noto Sans CJK SC',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
  );
}

void main() {
  test('解析与插入：文中 afterIndex / 文后 end / 文前 start / 超界落文后', () {
    final boxes = parseCommentBoxes([
      {'afterIndex': 0, 'title': '神评', 'count': 60, 'id': 'p0'},
      {'position': 'end', 'kind': 'chapter', 'count': 46},
      {'position': 'start', 'title': '作者的话', 'count': 3},
      {'afterIndex': 99, 'title': '尾巴框', 'count': 1},
    ]);
    expect(boxes.length, 4);
    expect(boxes[1].ref.title, '本章讨论');
    expect(boxes[1].ref.isChapterCommentBox, isTrue);

    final blocks = insertCommentBoxes(
      extensionBlocksWithParagraphComments('第一段。\n第二段。', const [
        ParagraphCommentRef(index: 1, count: 5),
      ]),
      boxes,
    );
    final texts = [for (final b in blocks) b.text];
    expect(texts[0], contains('作者的话'));
    expect(texts[1], '第一段。');
    expect(texts[2], contains('神评'));
    expect(texts[2], contains('60条讨论'));
    expect(texts[3], '第二段。 💬5', reason: '段评下标不被评论框挤动');
    expect(texts[4], contains('本章讨论'));
    expect(texts[4], contains('46条讨论'));
    expect(texts[5], contains('尾巴框'));

    // href / JSON 往返保留标题、类型、内联评论。
    final ref = paragraphCommentRefFromHref(
      blocks[4].spans.first.style.linkHref!,
    );
    expect(ref?.title, '本章讨论');
    expect(ref?.kind, 'chapter');
    expect(ref?.count, 46);
    final round = ContentBlock.fromJson(blocks[4].toJson());
    expect(isCommentBoxBlock(round), isTrue);
    expect(round.backgroundArgb, blocks[4].backgroundArgb);

    // 字数不计评论框。
    expect(
      countReadableCharacters(blocks),
      countReadableCharacters([
        const ContentBlock.paragraph('第一段。'),
        const ContentBlock.paragraph('第二段。 💬5'),
      ]),
    );
  });

  test('分页：评论框整框一个 fragment，不拆、不丢字', () {
    final blocks = insertCommentBoxes(
      extensionBlocksWithParagraphComments(
        List.filled(30, '这是一段足够长的正文，用来把页面填满看分页。').join('\n'),
        const [],
      ),
      parseCommentBoxes([
        {'afterIndex': 4, 'title': '神评', 'count': 60},
        {'position': 'end', 'kind': 'chapter', 'count': 46},
      ]),
    );
    final styles = ReaderStyles(
      settings: const ReaderSettings(),
      palette: const ReaderSettings().palette,
      fontFamilies: const {},
    );
    final pages = paginateBlocks(
      blocks: blocks,
      styles: styles,
      maxWidth: 360,
      maxHeight: 640,
    );
    final boxIndexes = [
      for (var i = 0; i < blocks.length; i++)
        if (isCommentBoxBlock(blocks[i])) i,
    ];
    expect(boxIndexes.length, 2);
    for (final index in boxIndexes) {
      final fragments = pages
          .expand((p) => p.fragments)
          .where((f) => f.blockIndex == index)
          .toList();
      expect(fragments.length, 1, reason: '评论框整框分页不拆');
      expect(fragments.single.start, 0);
      expect(fragments.single.end, blocks[index].text.length);
    }
    // 正文字符完整保留。
    final bodyChars = pages
        .expand((p) => p.fragments)
        .where((f) => !isCommentBoxBlock(blocks[f.blockIndex]))
        .fold<int>(0, (sum, f) => sum + (f.end - f.start));
    final expected = blocks
        .where((b) => !isCommentBoxBlock(b))
        .fold<int>(0, (sum, b) => sum + b.text.length);
    expect(bodyChars, expected);
  });

  testWidgets('真跑扩展 getContent：paragraphs 附框 + commentBoxes 文后章评框', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    await tester.runAsync(() async {
      final ext = await store.importScript(r'''
var config = { id: "com.demo.box", name: "评论框示例", version: "1", type: "book" };
async function search(k) { return [{ id: "1", title: "书" }]; }
async function getChapters(i) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(c, i) {
  return {
    paragraphs: [
      { text: "第一段正文。", commentBox: { title: "神评", count: 60, id: "p0" } },
      { commentBox: { title: "插楼", count: 2, id: "mid" } },
      { text: "第二段正文。" }
    ],
    commentBoxes: [{ position: "end", kind: "chapter", count: 46 }]
  };
}
async function getChapterComments(c, i, ctx) {
  return { comments: [{ author: "甲", text: "章评一条" }], total: 46 };
}
''');
      final data = await store.getContentData(
        ext,
        const ExtensionChapter(id: 'c1', title: '第1章'),
        const ExtensionItem(id: '1', title: '书'),
      );
      expect(data.commentBoxes.length, 3);
      final blocks = insertCommentBoxes(
        extensionBlocksWithParagraphComments(data.text, data.paragraphComments),
        data.commentBoxes,
      );
      final texts = [for (final b in blocks) b.text];
      expect(texts[0], '第一段正文。');
      expect(texts[1], contains('神评'));
      expect(texts[2], contains('插楼'));
      expect(texts[3], '第二段正文。');
      expect(texts[4], contains('本章讨论'));
    });
  });

  test('独立条目形态：commentBox:true / type:commentBox 字段在条目本身', () {
    final a = commentBoxOfParagraphEntry({
      'commentBox': true,
      'title': '插楼',
      'count': 2,
      'id': 'mid',
    }, afterIndex: 0);
    expect(a?.ref.title, '插楼');
    expect(a?.ref.count, 2);
    expect(a?.afterIndex, 0);
    expect(
      isStandaloneCommentBoxEntry({'commentBox': true, 'text': '插楼'}),
      isTrue,
    );
    final b = commentBoxOfParagraphEntry({
      'type': 'chapterComment',
      'text': '本章讨论',
      'count': 46,
    }, afterIndex: 3);
    expect(b?.ref.isChapterCommentBox, isTrue);
    expect(b?.ref.title, '本章讨论');
    expect(isStandaloneCommentBoxEntry({'type': 'chapterComment'}), isTrue);
    expect(isStandaloneCommentBoxEntry({'text': '正文'}), isFalse);
    // 框居中：start/justify 会被首行缩进顶进框内。
    final block = commentBoxBlock(a!, 0);
    expect(block.align, ContentTextAlign.center);
  });

  testWidgets('真实阅读器：扩展正文评论框渲染 + 点框开抽屉 + 截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    LibraryRepository.extensionChapterBlocksFetcher = store.fetchChapterBlocks;
    LibraryRepository.extensionChapterFetcher = store.fetchChapterText;
    addTearDown(() {
      LibraryRepository.extensionChapterBlocksFetcher = null;
      LibraryRepository.extensionChapterFetcher = null;
    });
    await _loadScreenshotFonts();
    late Book book;
    await tester.runAsync(() async {
      final ext = await store.importScript(r'''
var config = { id: "com.demo.boxreader", name: "评论框示例", version: "1",
  type: "book", homepage: "https://x.test" };
async function search(k) { return [{ id: "1", title: "长街灯火", author: "甲" }]; }
async function getChapters(i) { return [{ id: "c1", title: "第1章 长街" }]; }
async function getContent(c, i) {
  return {
    paragraphs: [
      { text: "“今天便是你这位陆家麒麟子洗脱尘埃，展露锋芒，登凌绝顶的起始。”",
        commentBox: { title: "神评", count: 60, id: "p0" } },
      { commentBox: true, title: "插楼", count: 2, id: "mid" },
      { text: "他抬起头，望向远处灯火通明的长街，心里再没有半分犹豫。" },
      { text: "夜风穿过巷口，吹得灯笼轻轻摇晃，影子在青石板上拉得很长很长。" }
    ],
    commentBoxes: [{ position: "end", kind: "chapter", count: 46 }],
    chapterCommentBox: { position: "end", title: "作者的话", count: 1,
      comments: [{ author: "作者", text: "明天加更" }] }
  };
}
async function getParagraphComments(c, i, p) {
  return [{ author: "读者乙", text: "神评内容一条", likes: 42 }];
}
async function getChapterComments(c, i, ctx) {
  return { comments: [{ author: "甲", text: "章评一条" }], total: 46 };
}
''');
      const item = ExtensionItem(id: '1', title: '长街灯火', author: '甲');
      final chapters = await store.getChapters(ext, item);
      final bookId = await store.addToShelf(ext, item, chapters);
      // 预取正文落缓存（真跑 getContent -> blocks，含三键合并的框）。
      final blocks = await store.fetchChapterBlocks(bookId, 'c1');
      final texts = [for (final b in blocks) b.text];
      expect(texts.where((t) => t.contains('神评')), hasLength(1));
      expect(texts.where((t) => t.contains('插楼')), hasLength(1));
      expect(texts.where((t) => t.contains('本章讨论')), hasLength(1));
      expect(
        texts.where((t) => t.contains('作者的话')),
        hasLength(1),
        reason: 'commentBoxes 与 chapterCommentBox 同时声明不互吞',
      );
      final row = await repo.getChapter(bookId, 0);
      book = (await repo.getBook(bookId))!;
      await repo.loadChapterContent(book, row!);
    });

    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot248'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book, repository: repo),
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.textContaining('神评'), findsWidgets);
    expect(find.textContaining('本章讨论'), findsWidgets);
    expect(tester.takeException(), isNull);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot248')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch248-comment-box.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });

    // 点文中神评框（框内任意处）开段评抽屉。
    Offset onScreenCenter(String text) {
      for (final e in find.textContaining(text).evaluate()) {
        final center = tester.getCenter(find.byWidget(e.widget));
        if (center.dx >= 0 &&
            center.dx <= 412 &&
            center.dy >= 0 &&
            center.dy <= 915) {
          return center;
        }
      }
      fail('找不到屏内「$text」');
    }

    Future<void> settleSheet() async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
      }
      await tester.pump(const Duration(milliseconds: 100));
    }

    await tester.tapAt(onScreenCenter('神评'));
    await settleSheet();
    expect(
      find.textContaining('神评内容一条'),
      findsWidgets,
      reason:
          '屏上文本: ${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).whereType<String>().take(20).join(' | ')}',
    );
    // 关抽屉后点文后章评框，走 getChapterComments。
    await tester.tapAt(const Offset(206, 80));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tapAt(onScreenCenter('本章讨论'));
    await settleSheet();
    expect(find.textContaining('章评一条'), findsWidgets);
  });
}
