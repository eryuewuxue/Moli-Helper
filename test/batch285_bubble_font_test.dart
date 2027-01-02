// batch285：段评气泡不改变大小、按位数放大数量字号
// （1 位最大 → 999+），可用宽放宽到 body 实际范围，
// 等宽数字 + 适度加粗；尺寸/位置/点击区不变。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/reader/bubble_rule.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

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

  test('字号按位数分档递减，全部大于旧一刀切 0.36 高', () {
    final size = paragraphCommentBubbleSize(19);
    final old = size.height * 0.36;
    final f1 = paragraphCommentBubbleFontSize(size, '1');
    final f2 = paragraphCommentBubbleFontSize(size, '12');
    final f3 = paragraphCommentBubbleFontSize(size, '123');
    final f4 = paragraphCommentBubbleFontSize(size, '999+');
    expect(f1, closeTo(size.height * 0.62, 0.001));
    expect(f2, closeTo(size.height * 0.56, 0.001));
    expect(f3, closeTo(size.height * 0.50, 0.001));
    expect(f4, closeTo(size.height * 0.46, 0.001));
    expect(f1, greaterThan(f2));
    expect(f2, greaterThan(f3));
    expect(f3, greaterThan(f4));
    expect(f4, greaterThan(old));
    // 气泡尺寸不变（batch179 定版）。
    expect(size, const Size(19 * 1.67, 19 * 1.17));
  });

  testWidgets('四档真实字体测宽不超 body 可用宽 + 截图对比', (tester) async {
    await tester.runAsync(_loadFonts);
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final size = paragraphCommentBubbleSize(19);
    final maxTextWidth = size.width * paragraphCommentBubbleMaxTextWidthFactor;
    for (final label in ['1', '12', '123', '999+']) {
      final painter = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            fontSize: paragraphCommentBubbleFontSize(size, label),
            height: 1,
            fontFamily: 'Roboto',
            fontWeight: FontWeight.w600,
            letterSpacing: 0,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout();
      // painter 兜底收缩前的分档字号本身就应装得下（999+ 允许
      // 轻微收缩，收缩后仍大于旧字号）。
      if (label != '999+') {
        expect(painter.width, lessThanOrEqualTo(maxTextWidth), reason: label);
      } else {
        final shrunk =
            paragraphCommentBubbleFontSize(size, label) *
            (painter.width > maxTextWidth ? maxTextWidth / painter.width : 1.0);
        expect(shrunk, greaterThan(size.height * 0.36), reason: '999+ 仍比旧大');
      }
      painter.dispose();
    }

    Widget bubble(String count) => ParagraphCommentBubble(
      count: count,
      style: const TextStyle(fontSize: 19, fontFamily: 'Noto Serif SC'),
      size: paragraphCommentBubbleSize(19),
    );
    Widget row(String label, String count) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: const TextStyle(fontSize: 16, fontFamily: 'Roboto'),
            ),
          ),
          Text(
            '春日读书，字句铺开。',
            style: const TextStyle(
              fontSize: 19,
              height: 1.7,
              fontFamily: 'Noto Serif SC',
            ),
          ),
          bubble(count),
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
              padding: const EdgeInsets.fromLTRB(24, 80, 24, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  row('1 位', '1'),
                  row('2 位', '12'),
                  row('3 位', '123'),
                  row('999+', '2843'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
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
      await File('${dir.path}/batch285-bubble-font.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
