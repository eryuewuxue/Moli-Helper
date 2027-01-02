// batch291：段评气泡与前字间距收紧。旧版靠正文 ASCII 空格
// （19 号字约 4.8dp + 字距）撑开，尖角距前字约 5.7dp；
// 现在分页吃掉空格，槽内显式间距 0.16em 夹 2–4dp，
// 行首不加，分页占位/点击区按槽算。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';
import 'package:moli_reader/features/reader/bubble_rule.dart';
import 'package:moli_reader/features/reader/pagination.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _loadFonts() async {
  final file = File('assets/fonts/NotoSerifSC-VF.ttf');
  if (!file.existsSync()) return;
  final loader = FontLoader('Noto Serif SC')
    ..addFont(Future.value(ByteData.view(file.readAsBytesSync().buffer)));
  await loader.load();
}

ContentBlock _bubbleBlock(String text) {
  final start = text.indexOf('💬');
  return ContentBlock.paragraph(
    text,
    spans: [
      InlineSpanData(
        start: start,
        end: text.length,
        style: const InlineStyle(
          fontScale: 0.82,
          linkHref: 'moli-comment://x?count=12',
          linkKind: paragraphCommentLinkKind,
        ),
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final styles = ReaderStyles(
    settings: const ReaderSettings(),
    palette: readingPalettes.first,
  );

  test('间距函数 0.16em 夹 2–4dp，槽宽 = 间距 + 气泡', () {
    expect(paragraphCommentBubbleGap(10), 2.0);
    expect(paragraphCommentBubbleGap(19), closeTo(3.04, 0.001));
    expect(paragraphCommentBubbleGap(30), 4.0);
    final slot = paragraphCommentBubbleSlotSize(19, withGap: true);
    expect(slot.width, closeTo(19 * 1.67 + 3.04, 0.001));
    expect(
      paragraphCommentBubbleSlotSize(19, withGap: false),
      paragraphCommentBubbleSize(19),
    );
  });

  test('行内气泡吃掉旧空格，占位含 2–4dp 间距', () {
    const text = '春日读书，字句铺开。 💬12';
    final built = styles.buildSpan(
      _bubbleBlock(text),
      0,
      text.length,
      onLinkTap: (_, _, _) {},
    );
    // 空格被吃掉，显示文本里气泡紧跟前字（槽内留间距）。
    expect(built.plainText.endsWith('字句铺开。\uFFFC'), isTrue);
    expect(built.plainText.contains(' '), isFalse);
    final slot = built.placeholderDimensions.last.size;
    final bubble = paragraphCommentBubbleSize(slot.height / 1.17);
    final gap = slot.width - bubble.width;
    expect(gap, inInclusiveRange(2.0, 4.0));
  });

  test('行首气泡不加间距，贴行首', () {
    const text = '💬12';
    final built = styles.buildSpan(
      _bubbleBlock(text),
      0,
      text.length,
      onLinkTap: (_, _, _) {},
    );
    final slot = built.placeholderDimensions.last.size;
    expect(slot, paragraphCommentBubbleSize(slot.height / 1.17));
  });

  test('新正文用窄空格，扩展自有气泡也收紧且 TTS 去后缀', () {
    final blocks = extensionBlocksWithParagraphComments('第一段。', [
      const ParagraphCommentRef(index: 0, count: 12, url: 'https://x/p'),
    ]);
    expect(blocks.single.text, '第一段。\u2009💬12');
    expect(stripParagraphCommentBubble(blocks.single.text), '第一段。');
  });

  testWidgets('收紧前后对比截图', (tester) async {
    await tester.runAsync(_loadFonts);
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    const style = TextStyle(
      fontSize: 19,
      height: 1.7,
      fontFamily: 'Noto Serif SC',
      color: Color(0xFF222222),
    );
    Widget bubble() => ParagraphCommentBubble(
      count: '12',
      style: style,
      size: paragraphCommentBubbleSize(19 * 0.82),
    );
    final gap = paragraphCommentBubbleGap(19 * 0.82);
    Widget row(String label, Widget child) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 72,
            child: Text(label, style: style.copyWith(fontSize: 15)),
          ),
          child,
        ],
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: Scaffold(
            backgroundColor: const Color(0xFFFAF8F5),
            body: Padding(
              padding: const EdgeInsets.fromLTRB(24, 90, 24, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  row(
                    '收紧前',
                    Row(
                      children: [
                        const Text('春日读书，字句铺开。 ', style: style),
                        bubble(),
                      ],
                    ),
                  ),
                  row(
                    '收紧后',
                    Row(
                      children: [
                        const Text('春日读书，字句铺开。', style: style),
                        SizedBox(width: gap),
                        bubble(),
                      ],
                    ),
                  ),
                  row(
                    '行首',
                    Row(
                      children: [
                        bubble(),
                        const Text('春日读书，字句铺开。', style: style),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch291-bubble-gap.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
