// batch197/198：段评/章评抽屉删顶部英文小字；浏览量完整数字不省略、
// 长行换行不截断；点赞灰色描边爱心图标固定行尾，不用红心字形。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/extensions/paragraph_comment_sheet.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  test('阅读器段评/章评抽屉不再传英文 overline', () {
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src.contains('PARAGRAPH COMMENTS'), isFalse);
    expect(src.contains('CHAPTER COMMENTS'), isFalse);
  });

  testWidgets('浏览量完整显示、点赞灰色爱心图标 + 截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final initial = parseParagraphCommentResult({
      'comments': [
        {
          'id': 'c1',
          'author': '想你的每天每夜',
          'text': '额嗯对我们来一起快乐二刷吧 😄',
          'likes': 12800,
          'time': '2027-01-01 13:20',
          'replyCount': 42,
          'level': '粉丝榜 36',
          'badges': [
            {'label': 'svip'},
            {'label': '辅助员'},
          ],
          'location': '广东深圳',
          'floor': '沙发',
          'views': 108991,
          'pinned': true,
          'signature': '二刷十日终焉中',
        },
        {
          'id': 'c2',
          'author': '路人读者',
          'text': '写得真好，继续追更。',
          'likes': 9,
          'time': '2027-01-01 12:01',
          'views': 1234567,
        },
      ],
      'hasMore': false,
      'total': 185,
    })!;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot197'),
          child: Scaffold(
            backgroundColor: const Color(0xFFF4F7FC),
            body: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SheetHeading(title: '段评 185'),
                  Expanded(child: ParagraphCommentList(initial: initial)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // 顶部无英文小字
    expect(find.text('PARAGRAPH COMMENTS'), findsNothing);
    // 浏览量完整数字，不缩「万」、不省略
    expect(find.textContaining('浏览 108991'), findsOneWidget);
    expect(find.textContaining('浏览 1234567'), findsOneWidget);
    expect(find.textContaining('10.9万'), findsNothing);
    // 点赞：灰色描边爱心图标，无拇指、无红心字形；固定行尾不跳
    expect(find.byIcon(Icons.favorite_border), findsNWidgets(2));
    expect(find.byIcon(Icons.thumb_up_alt_outlined), findsNothing);
    expect(find.textContaining('♥'), findsNothing);
    final muted = MoliTheme.light().colorScheme.onSurfaceVariant;
    for (final icon in tester.widgetList<Icon>(
      find.byIcon(Icons.favorite_border),
    )) {
      expect(icon.color, muted);
      expect(icon.size, 14);
    }
    // 两条点赞都在右边缘同一列（行尾固定，不随徽章换行跳动）
    final heartRights = find
        .byIcon(Icons.favorite_border)
        .evaluate()
        .map((e) => tester.getRect(find.byWidget(e.widget)).right)
        .toList();
    // 数字宽度不同，爱心左移量不同；改查点赞数字右边缘齐平
    final likeRight1 = tester.getRect(find.text('1.3万')).right;
    final likeRight2 = tester.getRect(find.text('9')).right;
    expect((likeRight1 - likeRight2).abs(), lessThan(1));
    expect(heartRights.length, 2);
    expect(find.text('1.3万'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot197')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch198-para-like-heart.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
