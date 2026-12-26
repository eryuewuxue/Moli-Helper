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

  // Day/night switching is instant: there is no interpolated palette
  // frame. The first frame after the switch already paints the full
  // target endpoint — background, surface and ink together.
  test('日间到夜间：第一帧即夜间终点色，无中间帧', () {
    for (final base in readingPalettes) {
      final settings = ReaderSettings(paletteId: base.id);
      final night = readerPaletteFor(
        settings: settings,
        brightness: Brightness.dark,
        semantic: MoliSemanticColors.dark,
      );
      expect(night.background, MoliSemanticColors.dark.paper);
      expect(night.surface, MoliSemanticColors.dark.card);
      expect(night.text, MoliSemanticColors.dark.ink);
      expect(night.secondary, MoliSemanticColors.dark.secondary);
      expect(night.isDark, isTrue);
      expect(contrast(night.background, night.text), greaterThan(3.7));
    }
  });

  test('夜间到日间：第一帧即日间终点色，无中间帧', () {
    for (final base in readingPalettes) {
      final settings = ReaderSettings(paletteId: base.id);
      final day = readerPaletteFor(
        settings: settings,
        brightness: Brightness.light,
        semantic: MoliSemanticColors.light,
      );
      expect(day.background, base.background);
      expect(day.surface, base.surface);
      expect(day.text, base.text);
      expect(day.secondary, base.secondary);
      expect(day.isDark, isFalse);
      expect(contrast(day.background, day.text), greaterThan(3.7));
    }
  });
}
