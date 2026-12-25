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

  test('authored text colour stays on its two endpoint shades in a fade', () {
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

      for (final (direction, from, to) in [
        ('day to night', day, night),
        ('night to day', night, day),
      ]) {
        final seen = <int>{};
        for (var step = 0; step <= 100; step++) {
          final palette = lerpReaderPaletteForTesting(from, to, step / 100);
          final styles = ReaderStyles(settings: settings, palette: palette);
          final painted = _argb(styles.styleFor(block).color!);
          seen.add(painted);
          expect(
            {dayInk, nightInk},
            contains(painted),
            reason:
                '$label $direction t=${step / 100}: transient publisher ink '
                'must be one of the endpoint-adapted shades, not a colour '
                'invented from a temporary grey background',
          );
        }
        expect(
          seen.length,
          lessThanOrEqualTo(2),
          reason: '$label $direction changed colour family during the fade',
        );
        expect(seen, contains(dayInk));
        expect(seen, contains(nightInk));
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
    // extreme; during the fade it must stay teal (green/blue dominate red),
    // never collapse to grey/black.
    const block = ContentBlock.paragraph(
      '克苏鲁',
      colorArgb: _teal,
      backgroundArgb: _paperBox,
    );
    for (var step = 0; step <= 100; step++) {
      final styles = ReaderStyles(
        settings: settings,
        palette: lerpReaderPaletteForTesting(day, night, step / 100),
      );
      final ink = styles.styleFor(block).color!;
      final rgb = ink.toARGB32();
      final r = (rgb >> 16) & 0xFF;
      final g = (rgb >> 8) & 0xFF;
      final b = rgb & 0xFF;
      expect(g, greaterThan(r), reason: 't=${step / 100} lost green hue');
      expect(b, greaterThan(r), reason: 't=${step / 100} lost blue hue');
      expect(
        math.max(g, b) - math.min(g, b),
        lessThanOrEqualTo(24),
        reason: 't=${step / 100} teal drifted off-hue',
      );
    }
  });

  test('inline publisher spans use the same stable endpoint shades', () {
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
    for (var step = 0; step <= 100; step++) {
      final ink = paintedSpanInk(
        ReaderStyles(
          settings: settings,
          palette: lerpReaderPaletteForTesting(day, night, step / 100),
        ),
      );
      expect(
        {dayInk, nightInk},
        contains(ink),
        reason: 'inline t=${step / 100} flashed a third, transient ink',
      );
    }
  });
}
