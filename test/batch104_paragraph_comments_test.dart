// batch104：扩展段评气泡。正文段末 💬数量 气泡，点击评论
// （原生抽屉/段评页浏览器）；光遇聚合 review 源接通。
import 'dart:io';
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
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';

void main() {
  test('段评引用解析：数组/对象/万字计数/无内容丢弃', () {
    final refs = parseParagraphCommentRefs([
      {'index': 0, 'count': 108991, 'url': 'https://x.test/p0'},
      {'para': 2, 'count': '5.7万'},
      {'index': 3, 'count': 0},
      {
        'index': 4,
        'comments': [
          {'author': '甲', 'text': '好', 'likes': 9},
        ],
      },
    ]);
    expect(refs.map((r) => r.index), [0, 2, 4]);
    expect(refs[1].count, 57000);
    expect(refs[2].count, 1);
    expect(formatParagraphCommentCount(108991), '10.9万');
    expect(formatParagraphCommentCount(5667), '5667');
    final round = paragraphCommentRefFromHref(paragraphCommentHref(refs[0]));
    expect(round?.index, 0);
    expect(round?.url, 'https://x.test/p0');
  });

  test('blocks 气泡后缀+链接样式，TTS 去后缀', () {
    final blocks = extensionBlocksWithParagraphComments('第一段。\n第二段。', [
      const ParagraphCommentRef(index: 0, count: 108991, url: 'https://x/p'),
    ]);
    expect(blocks[0].text, '第一段。\u2009💬10.9万');
    expect(blocks[0].spans.single.style.linkKind, paragraphCommentLinkKind);
    expect(
      blocks[0].text.substring(
        blocks[0].spans.single.start,
        blocks[0].spans.single.end,
      ),
      '💬10.9万',
    );
    expect(blocks[1].spans, isEmpty);
    expect(stripParagraphCommentBubble(blocks[0].text), '第一段。');
  });

  testWidgets('真跑扩展 getContent 段评 + 气泡页截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late List<ContentBlock> blocks;
    await tester.runAsync(() async {
      final ext = await store.importScript('''
var config = { id: "com.demo.para", name: "段评示例", version: "1", type: "book" };
async function search(k) { return [{ id: "1", title: "书", author: "甲" }]; }
async function getChapters(i) { return [{ id: "c1", title: "第1章 空屋" }]; }
async function getContent(c, i) {
  return { text: "一个老旧的钨丝灯被黑色的电线悬在屋子中央，闪烁着昏暗的光芒。\\n静谧的气氛犹如墨汁滴入清水，正在房间内晕染蔓延。\\n房间的正中央放着一张大圆桌，看起来已经斑驳不堪。",
    paragraphComments: [
      { index: 0, count: 108991, url: "https://example.com/get_para_review?para=0" },
      { index: 1, count: 5667, comments: [{ author: "读者甲", text: "开篇氛围拉满", likes: 128 }] },
      { index: 2, count: 3157, url: "https://example.com/get_para_review?para=2" }
    ] };
}
async function getParagraphComments(c, i, p) {
  return [{ author: "读者乙", text: "第" + p.index + "段神评论", likes: 42, time: "2026-12-30" }];
}
''');
      final data = await store.getContentData(
        ext,
        const ExtensionChapter(id: 'c1', title: '第1章 空屋'),
        const ExtensionItem(id: '1', title: '书'),
      );
      expect(data.paragraphComments.length, 3);
      blocks = extensionBlocksWithParagraphComments(
        data.text,
        data.paragraphComments,
      );
      expect(blocks[0].text, contains('💬10.9万'));
    });

    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot104'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      '第1章 空屋',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 24),
                    for (final block in blocks)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 18),
                        child: RichText(
                          text: TextSpan(
                            style: const TextStyle(
                              fontSize: 19,
                              height: 1.9,
                              color: Colors.black87,
                            ),
                            children: [
                              TextSpan(
                                text: block.text.substring(
                                  0,
                                  block.spans.isEmpty
                                      ? block.text.length
                                      : block.spans.single.start,
                                ),
                              ),
                              if (block.spans.isNotEmpty)
                                TextSpan(
                                  text: block.text.substring(
                                    block.spans.single.start,
                                  ),
                                  style: const TextStyle(
                                    color: Color(0xFF2F7CF6),
                                    fontSize: 16,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(RichText), findsWidgets);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot104')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch104-paragraph-comments.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
