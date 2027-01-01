// batch195：段评页重设计（图片/emoji/回复/滚动加载更多）+ 章评。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';
import 'package:moli_reader/features/extensions/extension_cover_image.dart';
import 'package:moli_reader/features/extensions/paragraph_comment_sheet.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAZAAAAGQCAIAAAAP3aGbAAAFNUlEQVR4nO3UMQ0AIADAMEAN/vUgBgt8ZEmrYNfm2XsAFKzfAQCvDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwgw7CADMMCMgwLyDAsIMOwgAzDAjIMC8gwLCDDsIAMwwIyDAvIMCwg4wK5yQRM0n/1qAAAAABJRU5ErkJggg==',
);

void main() {
  tearDown(() {
    ExtensionCoverImage.debugFetcher = null;
    ExtensionCoverImage.debugClearCache();
  });

  test('评论解析：图片/emoji/回复/cursor，旧写法归一', () {
    final result = parseParagraphCommentResult({
      'comments': [
        {
          'id': 'c1',
          'author': '甲',
          'text': '好看 😄 [吃瓜]\n[图片] https://img.x.com/1.jpg\n（回复 42）',
          'likes': 9,
          'emojis': {'吃瓜': 'https://img.x.com/e.png'},
          'images': [
            {'url': 'https://img.x.com/2.jpg'},
          ],
          'replies': [
            {'author': '乙', 'text': '同感', 'replyTo': '甲'},
          ],
        },
      ],
      'cursor': '30',
      'hasMore': true,
      'total': 109166,
    })!;
    final c = result.comments.single;
    expect(c.id, 'c1');
    expect(c.text, '好看 😄 [吃瓜]');
    expect(c.images, ['https://img.x.com/2.jpg', 'https://img.x.com/1.jpg']);
    expect(c.emojis['吃瓜'], 'https://img.x.com/e.png');
    expect(c.replyCount, 42);
    expect(
      parseParagraphCommentResult({
        'comments': [
          {
            'author': '甲',
            'text': 'x',
            'level': 'Lv.12',
            'badges': ['作家'],
            'pinned': true,
          },
        ],
      })!.comments.single.badges.single.label,
      '作家',
    );
    expect(c.replies.single.replyTo, '甲');
    expect(result.cursor, '30');
    expect(result.hasMore, isTrue);
    expect(result.total, 109166);
    // copyWith 保全分页字段（batch179 同类坑）。
    final copied = result.copyWith(cookies: 'a=b');
    expect(copied.cursor, '30');
    expect(copied.hasMore, isTrue);
  });

  testWidgets('段评列表：图片/emoji/回复展开/滚动加载更多 + 截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    ExtensionCoverImage.debugFetcher = (url) async => _png;
    var loadMoreCalls = 0;
    final initial = parseParagraphCommentResult({
      'comments': [
        {
          'id': 'c1',
          'author': '想你的每天每夜',
          'text': '额嗯对我们来一起快乐二刷吧 😄 [吃瓜]',
          'likes': 128,
          'time': '2027-01-01 13:20',
          'avatar': 'https://img.x.com/a.jpg',
          'images': ['https://img.x.com/1.jpg', 'https://img.x.com/2.jpg'],
          'emojis': {'吃瓜': 'https://img.x.com/e.png'},
          'replyCount': 42,
          'level': '粉丝榜 36',
          'badges': [
            {'label': 'svip', 'icon': 'https://img.x.com/vip.png'},
            {'label': '辅助员'},
          ],
          'location': '广东',
          'floor': '沙发',
          'views': 1390,
          'pinned': true,
          'signature': '二刷十日终焉中',
        },
        for (var i = 2; i <= 8; i++)
          {
            'id': 'c$i',
            'author': '读者$i',
            'text': '第 $i 条段评，写得真好，继续追更。',
            'likes': i,
            'time': '2027-01-01 12:0$i',
          },
      ],
      'cursor': '8',
      'hasMore': true,
      'total': 185,
    })!;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot195'),
          child: Scaffold(
            backgroundColor: const Color(0xFFF4F7FC),
            body: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SheetHeading(
                    overline: 'PARAGRAPH COMMENTS',
                    title: '段评 185',
                  ),
                  Expanded(
                    child: ParagraphCommentList(
                      initial: initial,
                      onLoadMore: (cursor, page) async {
                        loadMoreCalls++;
                        expect(cursor, '8');
                        expect(page, 2);
                        return parseParagraphCommentResult({
                          'comments': [
                            {'id': 'c9', 'author': '读者9', 'text': '加载更多的评论'},
                          ],
                          'hasMore': false,
                        })!;
                      },
                      onLoadReplies: (comment, cursor, page) async {
                        expect(comment.id, 'c1');
                        return parseParagraphCommentResult({
                          'comments': [
                            {
                              'author': '欲あ，',
                              'text': '有',
                              'likes': 6,
                              'time': '2026-08-08 10:00',
                            },
                            {
                              'author': '路人',
                              'text': '二刷报到 🍉',
                              'replyTo': '想你的每天每夜',
                            },
                          ],
                          'total': 42,
                        })!;
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    expect(find.textContaining('快乐二刷'), findsOneWidget);
    // 展开回复
    await tester.tap(find.byKey(const ValueKey('para-replies-c1')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('有'), findsOneWidget);
    expect(find.textContaining('回复 @'), findsOneWidget);
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    // 截图（回复展开态）
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot195')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch195-para-comments.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    // 滚到底加载更多
    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await tester.pump(const Duration(milliseconds: 500));
    expect(loadMoreCalls, greaterThanOrEqualTo(1));
    expect(find.text('加载更多的评论'), findsOneWidget);
    expect(find.text('没有更多了'), findsOneWidget);
  });
}
