// batch205：《这游戏也太真实了》聊天名字行黑白双层重影。
// 昵称 text-shadow:0 2px 2px #fff 原样绘制时白色副本偏移
// 2px 落在黑字下方形成第二层；修复后偏移收紧到亚像素、
// 模糊加大、阴影变淡，只剩柔边。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';

void main() {
  testWidgets('管理员/群主名字行无黑白双层，截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final styles = ReaderStyles(
      settings: const ReaderSettings(fontSize: 18, lineHeight: 1.6),
      palette: readingPalettes.first,
    );
    const lines = ['管理员八级大狂风', '管理员来日方长', '群主白驹过隙'];
    final built = <BuiltSpan>[];
    for (final line in lines) {
      final labelEnd = line.startsWith('群主') ? 2 : 3;
      built.add(
        styles.buildInlineSpan(
          text: line,
          start: 0,
          end: line.length,
          spans: [
            InlineSpanData(
              start: 0,
              end: labelEnd,
              style: const InlineStyle(
                colorArgb: 0xFFFFFFFF,
                backgroundArgb: 0xFF3B82F6,
                bold: true,
                fontScale: 0.65,
              ),
            ),
            InlineSpanData(
              start: 0,
              end: line.length,
              style: const InlineStyle(
                colorArgb: 0xFF111111,
                fontScale: 0.85,
                textShadows: [
                  CssShadow(
                    dxEm: 0,
                    dyEm: 0.17,
                    blurEm: 0.17,
                    colorArgb: 0xFFFFFFFF,
                  ),
                ],
              ),
            ),
          ],
          baseStyle: const TextStyle(fontSize: 18, color: Color(0xFF111111)),
          effectiveBackground: 0xFFDCE7F5,
        ),
      );
    }
    // 阴影偏移被收紧、变淡，不再是独立副本。
    final shadows = <Shadow>[];
    void collect(InlineSpan span) {
      if (span is TextSpan) {
        shadows.addAll(span.style?.shadows ?? const []);
        span.children?.forEach(collect);
      }
    }

    for (final b in built) {
      collect(b.span);
    }
    expect(shadows, isNotEmpty);
    for (final shadow in shadows) {
      expect(shadow.offset.distance, lessThanOrEqualTo(0.8));
      expect(shadow.color.a, lessThan(0.6));
      expect(shadow.blurRadius, greaterThanOrEqualTo(1.2));
    }

    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: const ValueKey('shot205'),
          child: Scaffold(
            backgroundColor: const Color(0xFFDCE7F5),
            body: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final b in built)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 18),
                      child: Text.rich(b.span),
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
      find.byKey(const ValueKey('shot205')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '/home/hatch/workspace/your_files/screenshots/batch205-chat-name-shadow.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
