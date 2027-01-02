// batch291：段评气泡与前字间距收紧。旧版靠正文 ASCII 空格
// （19 号字约 4.8dp + 字距）撑开，尖角距前字约 5.7dp；
// 现在分页吃掉空格，行首不加，分页占位/点击区按槽算。
// batch313 用户定版：尖角墨迹距前字约 2.0dp，
// 标点与汉字视觉统一。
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

  test('batch313 尖角视觉距离约2.0dp，标点汉字统一', () {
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
    // 标点/汉字槽内间距一致约 +0.98dp，尖角墨迹距前字
    // 占位右缘约 2.0dp。
    expect(punctuationGap, closeTo(characterGap, 0.001));
    expect(punctuationGap, closeTo(0.98, 0.03));
    expect(characterGap + tipCenterlineInset - 0.5, closeTo(2.0, 0.03));
    expect(punctuationGap + tipCenterlineInset - 0.5, closeTo(2.0, 0.03));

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

  test('行内气泡吃掉旧空格，标点与汉字占位间距一致', () {
    for (final (text, low, high) in [
      ('春日读书，字句铺开。 💬12', 0.88, 1.08),
      ('春日读书，字句铺开 💬12', 0.88, 1.08),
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
    // 与分页槽同构：气泡在槽内按间距定位，允许溢出槽左界。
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
                    '312标点',
                    Row(
                      children: [
                        const Text('春日读书，字句铺开。', style: style),
                        bubbleSlot(0.48),
                      ],
                    ),
                  ),
                  row(
                    '313标点',
                    Row(
                      children: [
                        const Text('春日读书，字句铺开。', style: style),
                        bubbleSlot(punctuationGap),
                      ],
                    ),
                  ),
                  row(
                    '313汉字',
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
      await File('${dir.path}/batch313-bubble-gap.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
