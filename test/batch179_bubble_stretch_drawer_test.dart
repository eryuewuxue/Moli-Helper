// batch179：气泡九宫格拉伸不变形（尖角/圆角等比、只长直边），
// 段评抽屉标记不丢失（fetchParagraphComments 全链进抽屉不进浏览器）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/reader/bubble_rule.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

/// 加载真实字体再截图/测宽，避免测试方块字把 999+ 撑出气泡。
Future<void> _loadFonts() async {
  Future<void> load(String family, String path) async {
    final file = File(path);
    if (!file.existsSync()) return;
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(file.readAsBytesSync().buffer)));
    await loader.load();
  }

  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    final fontsDir = '${dir.path}/bin/cache/artifacts/material_fonts';
    if (File('$fontsDir/Roboto-Regular.ttf').existsSync()) {
      await load('Roboto', '$fontsDir/Roboto-Regular.ttf');
      break;
    }
    if (dir.parent.path == dir.path) break;
    dir = dir.parent;
  }
  await load('Noto Serif SC', 'assets/fonts/NotoSerifSC-VF.ttf');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('变宽时尖角与圆角等比不变形，只拉长中间直边', () {
    final shape = parseSvgBubble(BubbleRule.defaultSvg)!;
    const size = Size(58, 24.3);
    final scale = size.height / shape.viewBox.height;
    // 左侧 body 边 x=16、右侧圆角起点 x=44、右缘 x=48：
    // 固定区按等比 scale 映射，不随总宽拉伸。
    final leftBody = svgBubblePoint(shape, size, const Offset(16, 20));
    expect(leftBody.dx, closeTo((16 - 5) * scale, 0.01));
    final rightCorner = svgBubblePoint(shape, size, const Offset(44, 16));
    final rightEdge = svgBubblePoint(shape, size, const Offset(48, 20));
    expect(rightEdge.dx - rightCorner.dx, closeTo(4 * scale, 0.01));
    expect(rightEdge.dx, closeTo(size.width - 2 * scale, 0.01));
    // 尖角尖端 x≈6 仍贴左，不被横向拉开。
    final tip = svgBubblePoint(shape, size, const Offset(6, 32));
    expect(tip.dx, closeTo(1 * scale, 0.01));
    // 数量居 body 中心（约总宽 55%），不随拉伸段漂移。
    final center = bubbleTextCenter(shape, size, BubbleRule.defaultRule);
    expect(center.dx / size.width, inInclusiveRange(0.52, 0.58));
    expect(center.dy, closeTo(size.height / 2, 0.01));
  });

  test('数量超过 999 显示 999+，字号按位数分档（batch285）', () {
    expect(paragraphCommentBubbleLabel('56'), '56');
    expect(paragraphCommentBubbleLabel('999'), '999');
    expect(paragraphCommentBubbleLabel('1000'), '999+');
    expect(paragraphCommentBubbleLabel('2843'), '999+');
    expect(paragraphCommentBubbleLabel('1.8万'), '999+');
    final size = paragraphCommentBubbleSize(19);
    expect(size, const Size(19 * 1.67, 19 * 1.17));
    expect(size.width, lessThan(19 * 1.85));
    expect(size.height, lessThan(19 * 1.30));
    // batch285：不再一刀切 0.36 高，位数越少字越大。
    expect(
      paragraphCommentBubbleFontSize(size, '1'),
      closeTo(size.height * 0.62, 0.01),
    );
    expect(
      paragraphCommentBubbleFontSize(size, '999+'),
      closeTo(size.height * 0.46, 0.01),
    );
  });

  testWidgets('正文气泡截图：大小固定不随数量变长', (tester) async {
    await tester.runAsync(_loadFonts);
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    const bubbleStyle = TextStyle(
      fontSize: 15,
      color: Color(0xFF666666),
      fontFamily: 'Roboto',
    );
    // 真实字体下 999+ 不超出气泡可用宽。
    final bubbleSize = paragraphCommentBubbleSize(19);
    final painter = TextPainter(
      text: TextSpan(
        text: '999+',
        style: bubbleStyle.copyWith(
          fontSize: paragraphCommentBubbleFontSize(bubbleSize),
          height: 1,
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    )..layout();
    // batch285：可用宽放宽到 body 实际范围 68%（painter 兜底收缩）。
    expect(
      painter.width,
      lessThanOrEqualTo(
        bubbleSize.width * paragraphCommentBubbleMaxTextWidthFactor * 1.15,
      ),
    );
    painter.dispose();
    // 大小固定：只随正文字号（19），数量位数不影响尺寸。
    Widget bubble(String count) => ParagraphCommentBubble(
      count: count,
      style: bubbleStyle,
      size: paragraphCommentBubbleSize(19),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: Scaffold(
            backgroundColor: const Color(0xFFFAF8F5),
            body: Padding(
              padding: const EdgeInsets.fromLTRB(24, 80, 24, 24),
              child: Text.rich(
                TextSpan(
                  style: const TextStyle(
                    fontSize: 19,
                    height: 1.7,
                    fontFamily: 'Noto Serif SC',
                  ),
                  children: [
                    const TextSpan(text: '大家好，又见面了。 '),
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: bubble('1.8万'),
                    ),
                    const TextSpan(text: '\n休息了几个月，对大家甚是想念。 '),
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: bubble('2843'),
                    ),
                    const TextSpan(text: '\n不知不觉，从2008年开始。 '),
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: bubble('3214'),
                    ),
                    const TextSpan(text: '\n她看不见。 '),
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: bubble('56'),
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
    expect(find.byType(ParagraphCommentBubble), findsNWidgets(4));
    final sizes = tester
        .widgetList<ParagraphCommentBubble>(find.byType(ParagraphCommentBubble))
        .map((w) => w.size)
        .toSet();
    expect(sizes, {paragraphCommentBubbleSize(19)});
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch179-bubble-fixed-size.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
