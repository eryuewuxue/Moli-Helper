import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';

void main() {
  double contrast(Color background, Color foreground) {
    final a = background.computeLuminance();
    final b = foreground.computeLuminance();
    return (a > b ? a + 0.05 : b + 0.05) / (a > b ? b + 0.05 : a + 0.05);
  }

  test('日间到夜间：背景平滑，正文只在高对比的深/浅字之间交接，不经过灰字', () {
    final from = readingPalettes[0];
    final semantic = MoliSemanticColors.dark;
    final to = ReadingPalette(
      id: 'night',
      name: '黑夜',
      description: '',
      background: semantic.paper,
      surface: semantic.card,
      text: semantic.ink,
      secondary: semantic.secondary,
      divider: semantic.hairline,
      brightness: Brightness.dark,
    );
    expect(lerpReaderPaletteForTesting(from, to, 0).text, from.text);
    expect(lerpReaderPaletteForTesting(from, to, 1).text, to.text);
    final seen = <Color>{};
    for (var i = 1; i < 100; i++) {
      final step = i / 100;
      final mid = lerpReaderPaletteForTesting(from, to, step);
      expect(mid.text == from.text || mid.text == to.text, isTrue);
      expect(contrast(mid.background, mid.text), greaterThan(3.7));
      seen.add(mid.text);
    }
    expect(seen, {from.text, to.text});
  });

  test('夜间到日间使用同一高对比交接规则', () {
    final from = ReadingPalette(
      id: 'night',
      name: '黑夜',
      description: '',
      background: MoliSemanticColors.dark.paper,
      surface: MoliSemanticColors.dark.card,
      text: MoliSemanticColors.dark.ink,
      secondary: MoliSemanticColors.dark.secondary,
      divider: MoliSemanticColors.dark.hairline,
      brightness: Brightness.dark,
    );
    final to = readingPalettes[2];
    expect(lerpReaderPaletteForTesting(from, to, 0.25).text, from.text);
    expect(lerpReaderPaletteForTesting(from, to, 0.75).text, to.text);
    final mid = lerpReaderPaletteForTesting(from, to, 0.5);
    expect(mid.text == from.text || mid.text == to.text, isTrue);
    expect(contrast(mid.background, mid.text), greaterThan(3.7));
  });
}
