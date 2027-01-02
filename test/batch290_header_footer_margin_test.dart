// batch290：页眉下边距/页脚上边距每档精确生效。
// 旧几何把内容高吸附整行、余数均分进上下 pad：调 1dp
// 页眉/页脚/正文各漂移 0.5dp，跨行界跳约半行，调整
// 看起来不生效/方向乱。修后 pad 固定、内容高取原始
// 剩余，余数留内容盒末行下方：每档只动自己那条边 1dp。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/reader_chrome_geometry.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

ReaderChromeGeometry _geo(ReaderSettings s) => ReaderChromeGeometry.compute(
  412,
  915,
  settings: s,
  topInset: 24,
  bottomInset: 0,
);

void main() {
  test('页眉下边距每档：页眉不动、正文顶下移1、页脚不动', () {
    const base = ReaderSettings(showHeaderDivider: true);
    var prev = _geo(base.copyWith(headerMarginBottom: 0));
    for (var v = 1; v <= 64; v++) {
      final g = _geo(base.copyWith(headerMarginBottom: v.toDouble()));
      expect(
        g.topPad + g.headerTopOffset,
        prev.topPad + prev.headerTopOffset,
        reason: 'v=$v 页眉不动',
      );
      expect(
        g.topPad + g.headerTotal,
        prev.topPad + prev.headerTotal + 1,
        reason: 'v=$v 正文顶下移1',
      );
      expect(
        g.bottomPad + g.footerBottomOffset,
        prev.bottomPad + prev.footerBottomOffset,
        reason: 'v=$v 页脚不动',
      );
      expect(g.contentHeight, prev.contentHeight - 1, reason: 'v=$v 内容高-1');
      expect(g.headerDividerGap, v.toDouble());
      prev = g;
    }
  });

  test('页脚上边距每档：页脚不动、正文底上移1、页眉不动', () {
    const base = ReaderSettings(showFooterDivider: true);
    var prev = _geo(base.copyWith(footerMarginTop: 0));
    for (var v = 1; v <= 64; v++) {
      final g = _geo(base.copyWith(footerMarginTop: v.toDouble()));
      expect(
        g.bottomPad + g.footerBottomOffset,
        prev.bottomPad + prev.footerBottomOffset,
        reason: 'v=$v 页脚不动',
      );
      expect(
        g.topPad + g.headerTotal,
        prev.topPad + prev.headerTotal,
        reason: 'v=$v 正文顶不动',
      );
      expect(
        g.topPad + g.headerTotal + g.contentHeight,
        prev.topPad + prev.headerTotal + prev.contentHeight - 1,
        reason: 'v=$v 正文底上移1',
      );
      expect(g.footerDividerGap, v.toDouble());
      prev = g;
    }
  });

  test('负值截断0、与正文边距叠加口径不变', () {
    const base = ReaderSettings();
    expect(base.copyWith(headerMarginBottom: -10).headerMarginBottom, 0);
    expect(base.copyWith(footerMarginTop: -10).footerMarginTop, 0);
    // 页眉文字底到正文顶 = 下边距 + 分隔线(开时1) + 正文上边距。
    final g = _geo(base.copyWith(headerMarginBottom: 6));
    expect(
      g.headerTotal - g.headerTopOffset - g.headerHeight,
      6 + base.effectiveMarginTop,
    );
    final g2 = _geo(base.copyWith(footerMarginTop: 6, showFooterDivider: true));
    expect(
      g2.footerTotal - g2.footerBottomOffset - g2.footerHeight,
      base.effectiveMarginBottom + 1 + 6,
    );
  });

  testWidgets('截图对比：下边距0/30、上边距0/30', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    Widget shot(String key, ReaderSettings s) {
      final g = _geo(s);
      return RepaintBoundary(
        key: ValueKey(key),
        child: Container(
          color: const Color(0xFFF7F3EA),
          child: Stack(
            children: [
              Positioned(
                top: g.topPad + g.headerTopOffset,
                left: 24,
                right: 24,
                child: const Text('页眉 第3章', style: TextStyle(fontSize: 12)),
              ),
              Positioned(
                top: g.topPad + g.headerTotal,
                left: 24,
                right: 24,
                height: g.contentHeight,
                child: Container(
                  color: const Color(0xFFE8DFC8),
                  alignment: Alignment.topLeft,
                  child: const Text(
                    '正文第一行\n正文第二行',
                    style: TextStyle(fontSize: 18, height: 1.6),
                  ),
                ),
              ),
              Positioned(
                bottom: g.bottomPad + g.footerBottomOffset,
                left: 24,
                right: 24,
                child: const Text('页脚 3/20', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
      );
    }

    const base = ReaderSettings();
    await tester.pumpWidget(
      MaterialApp(
        home: Row(
          children: [
            Expanded(
              child: shot(
                'h0',
                base.copyWith(headerMarginBottom: 0, footerMarginTop: 0),
              ),
            ),
            Expanded(
              child: shot(
                'h30',
                base.copyWith(headerMarginBottom: 30, footerMarginTop: 30),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    for (final key in ['h0', 'h30']) {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(ValueKey(key)),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final png = data!.buffer.asUint8List();
        await Directory(_outDir).create(recursive: true);
        await File('$_outDir/batch290-margin-$key.png').writeAsBytes(png);
        expect(png.length, greaterThan(1000));
      });
    }
  });
}
