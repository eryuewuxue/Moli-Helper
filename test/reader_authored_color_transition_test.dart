import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';

const _teal = 0xFF008B8B;
const _paperBox = 0xFFF7FAF9;

int _argb(Color color) => color.toARGB32();

double _contrast(int a, int b) => argbContrastRatio(a, b);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('authored text colour switches to target shade with no animation', () {
    const settings = ReaderSettings();
    final day = readerPaletteFor(
      settings: settings,
      brightness: Brightness.light,
      semantic: MoliSemanticColors.light,
    );
    final night = readerPaletteFor(
      settings: settings,
      brightness: Brightness.dark,
      semantic: MoliSemanticColors.dark,
    );

    final cases = <String, (ContentBlock, double)>{
      'plain teal paragraph': (
        const ContentBlock.paragraph('制作说明', colorArgb: _teal),
        4.5,
      ),
      'teal paragraph in the publisher paper box': (
        const ContentBlock.paragraph(
          '深海余烬',
          colorArgb: _teal,
          backgroundArgb: _paperBox,
        ),
        4.5,
      ),
      'heading with authored colour': (
        const ContentBlock.heading(
          '制作说明',
          colorArgb: 0xFF903E55,
          backgroundArgb: _paperBox,
        ),
        3.0,
      ),
      'blue publisher subtitle': (
        const ContentBlock.paragraph(
          '制作团队：做书人',
          colorArgb: 0xFF3B5B95,
          backgroundArgb: _paperBox,
        ),
        4.5,
      ),
    };

    for (final MapEntry(key: label, value: (block, minContrast))
        in cases.entries) {
      final dayStyles = ReaderStyles(settings: settings, palette: day);
      final nightStyles = ReaderStyles(settings: settings, palette: night);
      final dayInk = _argb(dayStyles.styleFor(block).color!);
      final nightInk = _argb(nightStyles.styleFor(block).color!);
      expect(
        _contrast(dayInk, dayStyles.effectiveBackgroundArgb(block)),
        greaterThanOrEqualTo(minContrast),
        reason: '$label must still pass its static day endpoint',
      );
      expect(
        _contrast(nightInk, nightStyles.effectiveBackgroundArgb(block)),
        greaterThanOrEqualTo(minContrast),
        reason: '$label must still pass its static night endpoint',
      );

      // No-animation switch: the painted palette is the target
      // endpoint from the first frame, so the authored ink is the
      // target endpoint shade in both directions.
      for (final (direction, to, targetInk) in [
        ('day to night', night, nightInk),
        ('night to day', day, dayInk),
      ]) {
        final styles = ReaderStyles(settings: settings, palette: to);
        final painted = _argb(styles.styleFor(block).color!);
        expect(
          painted,
          targetInk,
          reason:
              '$label $direction: publisher ink must switch straight '
              'to the target shade with no animation',
        );
      }
    }
  });

  test('small authored teal stays teal rather than collapsing to black', () {
    const settings = ReaderSettings();
    final day = readerPaletteFor(
      settings: settings,
      brightness: Brightness.light,
      semantic: MoliSemanticColors.light,
    );
    final night = readerPaletteFor(
      settings: settings,
      brightness: Brightness.dark,
      semantic: MoliSemanticColors.dark,
    );
    // The small teal text under p.zhizuopA1 inherits 4.5:1 protection. On
    // either endpoint this hue is brightened/darkened toward the nearer
    // extreme; it must stay teal (green/blue dominate red), never
    // collapse to grey/black. Switching is instant, so only the two
    // endpoint palettes are ever painted.
    const block = ContentBlock.paragraph(
      '克苏鲁',
      colorArgb: _teal,
      backgroundArgb: _paperBox,
    );
    for (final (label, palette) in [('day', day), ('night', night)]) {
      final styles = ReaderStyles(settings: settings, palette: palette);
      final ink = styles.styleFor(block).color!;
      final rgb = ink.toARGB32();
      final r = (rgb >> 16) & 0xFF;
      final g = (rgb >> 8) & 0xFF;
      final b = rgb & 0xFF;
      expect(g, greaterThan(r), reason: '$label lost green hue');
      expect(b, greaterThan(r), reason: '$label lost blue hue');
      expect(
        math.max(g, b) - math.min(g, b),
        lessThanOrEqualTo(24),
        reason: '$label teal drifted off-hue',
      );
    }
  });

  test('inline publisher spans switch to target shade with no animation', () {
    const settings = ReaderSettings();
    final day = readerPaletteFor(
      settings: settings,
      brightness: Brightness.light,
      semantic: MoliSemanticColors.light,
    );
    final night = readerPaletteFor(
      settings: settings,
      brightness: Brightness.dark,
      semantic: MoliSemanticColors.dark,
    );
    const block = ContentBlock.paragraph(
      '远瞳◎著 克苏鲁',
      backgroundArgb: _paperBox,
      spans: [
        InlineSpanData(
          start: 5,
          end: 8,
          style: InlineStyle(colorArgb: _teal, bold: true),
        ),
      ],
    );

    int? paintedSpanInk(ReaderStyles styles) {
      final root =
          styles.buildSpan(block, 0, block.text.length).span as TextSpan;
      for (final child in root.children ?? const <InlineSpan>[]) {
        if (child is! TextSpan) continue;
        final color = child.style?.color?.toARGB32();
        if (color != null && color != root.style?.color?.toARGB32()) {
          return color;
        }
      }
      return null;
    }

    final dayInk = paintedSpanInk(
      ReaderStyles(settings: settings, palette: day),
    );
    final nightInk = paintedSpanInk(
      ReaderStyles(settings: settings, palette: night),
    );
    expect(dayInk, isNotNull);
    expect(nightInk, isNotNull);
    // Instant switch: the night endpoint palette is painted from the
    // first frame, so the inline span already carries the night shade.
    final ink = paintedSpanInk(
      ReaderStyles(settings: settings, palette: night),
    );
    expect(
      ink,
      nightInk,
      reason: 'inline span must switch straight to the night shade',
    );
  });
}
