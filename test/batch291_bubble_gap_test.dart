// batch291：段评气泡与前字间距收紧。旧版靠正文 ASCII 空格
// （19 号字约 4.8dp + 字距）撑开，尖角距前字约 5.7dp；
// 现在分页吃掉空格，行首不加，分页占位/点击区按槽算。
// batch307 按尖角透明内边反推负间距，标点后更贴、汉字后
// 保留空隙，只吃透明内边不压前字墨迹。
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

  test('batch307 按尖角内边反推，标点后更贴且不压汉字', () {
    const em = 19 * 0.82;
    final shape = parseSvgBubble(BubbleRule.defaultSvg)!;
    final size = paragraphCommentBubbleSize(em);
    var tipCenterlineInset = double.infinity;
    for (final metric in svgPathToFlutter(shape, size).computeMetrics()) {
      for (var i = 0; i <= 200; i++) {
        final tangent = metric.getTangentForOffset(metric.length * i / 200);
        if (tangent != null && tangent.position.dx < tipCenterlineInset) {
          tipCenterlineInset = tangent.position.dx;
        }
      }
    }
    // 默认尖角中心线内边约 1.52dp，描边半宽 0.5dp。
    expect(tipCenterlineInset, closeTo(1.52, 0.03));

    final punctuationGap = paragraphCommentBubbleGap(em, precedingChar: '。');
    final characterGap = paragraphCommentBubbleGap(em, precedingChar: '开');
    // batch306 槽内 +0.94dp；307 标点后约 -1.10dp、
    // 汉字后约 -0.32dp，分别左移约 2.03dp / 1.25dp。
    expect(punctuationGap, closeTo(-1.10, 0.03));
    expect(characterGap, closeTo(-0.32, 0.03));
    expect(0.94 - punctuationGap, closeTo(2.03, 0.04));
    expect(0.94 - characterGap, closeTo(1.25, 0.04));
    // 汉字后尖角墨迹距前字占位右缘仍约 0.70dp，不压字。
    expect(characterGap + tipCenterlineInset - 0.5, closeTo(0.70, 0.03));

    final slot = paragraphCommentBubbleSlotSize(
      em,
      withGap: true,
      gap: punctuationGap,
    );
    expect(slot.width, closeTo(size.width + punctuationGap, 0.001));
    expect(
      paragraphCommentBubbleSlotSize(em, withGap: false),
      paragraphCommentBubbleSize(em),
    );
  });

  test('行内气泡吃掉旧空格，标点与汉字占位间距不同', () {
    for (final (text, low, high) in [
      ('春日读书，字句铺开。 💬12', -1.2, -1.0),
      ('春日读书，字句铺开 💬12', -0.42, -0.22),
    ]) {
      final built = styles.buildSpan(
        _bubbleBlock(text),
        0,
        text.length,
        onLinkTap: (_, _, _) {},
      );
      expect(built.plainText.contains(' '), isFalse);
      final slot = built.placeholderDimensions.last.size;
      final bubble = paragraphCommentBubbleSize(slot.height / 1.17);
      final gap = slot.width - bubble.width;
      expect(gap, inInclusiveRange(low, high), reason: text);
    }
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
    tester.view.physicalSize = const Size(412 * 2, 420 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    const style = TextStyle(
      fontSize: 19,
      height: 1.7,
      letterSpacing: 0.25,
      fontFamily: 'Noto Serif SC',
      color: Color(0xFF222222),
    );
    Widget bubble() => ParagraphCommentBubble(
      count: '12',
      style: style,
      size: paragraphCommentBubbleSize(19 * 0.82),
    );
    // 与分页槽同构：负间距不能用负宽 SizedBox，气泡在槽内
    // 左移并允许溢出槽左界，只吃掉气泡盒透明内边。
    Widget bubbleSlot(double gap) {
      final slot = paragraphCommentBubbleSlotSize(
        19 * 0.82,
        withGap: true,
        gap: gap,
      );
      return SizedBox(
        width: slot.width,
        height: slot.height,
        child: Stack(
          clipBehavior: Clip.none,
          children: [Positioned(left: gap, top: 0, child: bubble())],
        ),
      );
    }

    final punctuationGap = paragraphCommentBubbleGap(
      19 * 0.82,
      precedingChar: '。',
    );
    final characterGap = paragraphCommentBubbleGap(
      19 * 0.82,
      precedingChar: '开',
    );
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
              padding: const EdgeInsets.fromLTRB(24, 36, 24, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  row(
                    '306后',
                    Row(
                      children: [
                        const Text('春日读书，字句铺开。', style: style),
                        bubbleSlot(0.94),
                      ],
                    ),
                  ),
                  row(
                    '307标点',
                    Row(
                      children: [
                        const Text('春日读书，字句铺开。', style: style),
                        bubbleSlot(punctuationGap),
                      ],
                    ),
                  ),
                  row(
                    '307汉字',
                    Row(
                      children: [
                        const Text('春日读书，字句铺开', style: style),
                        bubbleSlot(characterGap),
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
      await File('${dir.path}/batch307-bubble-gap.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
