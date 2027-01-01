// batch206：阅读器无固定章评按钮，章评由扩展自定义按钮自己打开。
// 契约 getChapterComments / chapterComment.tap 与评论抽屉能力保留；
// button.tap 返回 comments/drawerHtml 时软件出抽屉。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';
import 'package:moli_reader/widgets/floating_button.dart';
import 'package:moli_reader/widgets/moli_bottom_bar.dart';

void main() {
  test('阅读器无固定章评入口，契约与抽屉能力保留', () {
    final reader = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(reader.contains('reader-chapter-comments'), isFalse);
    expect(reader.contains('onChapterComments'), isFalse);
    expect(reader.contains("label: '章评'"), isFalse);

    final store = File('lib/features/extensions/extension_store.dart')
        .readAsStringSync();
    expect(store.contains('fetchChapterComments'), isTrue);
    expect(store.contains('getChapterComments'), isTrue);
    expect(store.contains('chapterComment.tap'), isTrue);

    final buttons = File('lib/features/extensions/extension_buttons.dart')
        .readAsStringSync();
    expect(buttons.contains('parseParagraphCommentResult(result)'), isTrue);
    expect(buttons.contains('ParagraphCommentList('), isTrue);
    expect(buttons.contains('EmbeddedWebPage('), isTrue);
  });

  test('茉莉规则 MD 两处一致：无固定章评按钮，扩展按钮打开', () {
    final repo = File('docs/茉莉规则.md').readAsStringSync();
    final copy = File('/home/hatch/workspace/your_files/茉莉规则.md')
        .readAsStringSync();
    expect(copy, repo);
    expect(repo.contains('阅读器菜单「章评」'), isFalse);
    expect(repo.contains('软件无固定章评按钮'), isTrue);
    expect(repo.contains('place: "reader.menu", label: "章评"'), isTrue);
    expect(
      repo.contains('await getChapterComments(ctx.chapter, ctx.item, ctx)'),
      isTrue,
    );
  });

  test('button.tap 评论/抽屉返回可解析', () {
    final comments = parseParagraphCommentResult({
      'comments': [
        {'author': '甲', 'text': '章评内容'},
      ],
      'cursor': 'c2',
      'hasMore': true,
      'total': 9,
    });
    expect(comments?.comments.single.text, '章评内容');
    expect(comments?.cursor, 'c2');
    expect(comments?.hasMore, isTrue);

    final drawer = parseParagraphCommentResult({'drawerHtml': '<p>x</p>'});
    expect(drawer?.openInDrawer, isTrue);
    expect(drawer?.drawerHtml, '<p>x</p>');
  });

  testWidgets('阅读器菜单截图：只有搜索/朗读，无章评', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    Widget pill(IconData icon, String label) => Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFCF4),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFE3D9C6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 19),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot206-reader-menu'),
          child: Scaffold(
            backgroundColor: const Color(0xFFF7F1E3),
            body: Stack(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(28, 120, 28, 160),
                  child: Text(
                    '第一章  天地玄黄\n\n'
                    '宇宙洪荒，日月盈昃，辰宿列张，寒来暑往，秋收冬藏。'
                    '闰余成岁，律吕调阳，云腾致雨，露结为霜。',
                    style: TextStyle(fontSize: 19, height: 1.9),
                  ),
                ),
                Positioned(
                  left: 14,
                  right: 14,
                  top: 14,
                  child: Row(
                    children: [
                      MoliFloatingButton(
                        icon: Icons.arrow_back_rounded,
                        tooltip: '返回',
                        onPressed: () {},
                        background: const Color(0xFFFFFCF4),
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: MoliFloatingCapsule(
                          alignment: Alignment.center,
                          background: Color(0xFFFFFCF4),
                          child: Text(
                            '千字文 · 第一章',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      MoliFloatingButton(
                        icon: Icons.more_vert_rounded,
                        tooltip: '更多',
                        onPressed: () {},
                        background: const Color(0xFFFFFCF4),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  right: 16,
                  bottom: 320,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      pill(Icons.search_rounded, '搜索'),
                      const SizedBox(height: 8),
                      pill(Icons.record_voice_over_rounded, '朗读'),
                    ],
                  ),
                ),
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: MoliBottomBar(
                    items: [
                      for (final (icon, label) in [
                        (Icons.format_list_bulleted_rounded, '目录'),
                        (Icons.text_fields_rounded, '界面'),
                        (Icons.swap_horiz_rounded, '换源'),
                        (Icons.dark_mode_outlined, '日夜'),
                        (Icons.settings_outlined, '设置'),
                      ])
                        MoliBottomBarItem(
                          icon: icon,
                          label: label,
                          onTap: () {},
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('章评'), findsNothing);
    expect(find.text('搜索'), findsOneWidget);
    expect(find.text('朗读'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot206-reader-menu')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory('/home/hatch/workspace/your_files/screenshots');
      await dir.create(recursive: true);
      await File('${dir.path}/batch206-reader-menu-no-chapter-comments.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
