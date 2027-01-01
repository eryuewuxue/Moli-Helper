import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/custom_background.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';

/// 1.0.13: 黑夜专用背景/字体 + 翻页模糊降本.
///
/// User reports: at night text was invisible on some backgrounds,
/// and with an imported custom background the day/night button
/// appeared dead. Root causes pinned here: readerPaletteFor let a
/// custom background short-circuit the night branch (light palette
/// stayed), and ReaderStyles painted settings.effectiveTextColor
/// (daytime ink) on the night background.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const custom = CustomReaderBackground(
    id: 'bg1',
    name: '我的背景',
    fileName: 'bg1.jpg',
    textColorArgb: 0xFF112233,
    averageLuminance: 0.9,
  );
  const withCustom = ReaderSettings(
    customBackgrounds: [custom],
    customBackgroundId: 'bg1',
  );

  double contrast(Color a, Color b) {
    double lum(Color c) {
      double ch(double v) => v <= 0.03928
          ? v / 12.92
          : math.pow((v + 0.055) / 1.055, 2.4) as double;
      return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
    }

    final la = lum(a);
    final lb = lum(b);
    return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
  }

  group('黑夜专用 palette', () {
    test('dark overrides custom background (day/night button works)', () {
      final dark = readerPaletteFor(
        settings: withCustom,
        brightness: Brightness.dark,
        semantic: MoliSemanticColors.dark,
      );
      expect(dark.isDark, isTrue);
      expect(dark.background, MoliColors.night);
      expect(dark.text, MoliColors.nightText);
      // 白天 returns to the custom background's light palette.
      final light = readerPaletteFor(
        settings: withCustom,
        brightness: Brightness.light,
        semantic: MoliSemanticColors.light,
      );
      expect(light.isDark, isFalse);
      // batch234: 白天 ground/menu derive from the image tone
      // (luminance grey for this pre-mean-colour record), not the
      // built-in palette white.
      expect(light.background, const Color(0xFFE6E6E6));
      expect(light.surface, isNot(Colors.white));
    });

    test('dark without custom background is the same night palette', () {
      for (final id in ['snow', 'mist', 'paper']) {
        final dark = readerPaletteFor(
          settings: ReaderSettings(paletteId: id),
          brightness: Brightness.dark,
          semantic: MoliSemanticColors.dark,
        );
        expect(dark.background, MoliColors.night, reason: id);
        expect(dark.text, MoliColors.nightText, reason: id);
      }
    });

    test('night ink/secondary/accent contrast >= 4.5 on night grounds', () {
      for (final ground in [MoliColors.night, MoliColors.nightCard]) {
        expect(
          contrast(MoliColors.nightText, ground),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          contrast(MoliColors.nightSecondary, ground),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          contrast(MoliColors.nightAccent, ground),
          greaterThanOrEqualTo(4.5),
        );
      }
    });

    test('body text paints night ink at night, custom colour by day', () {
      final nightPalette = readerPaletteFor(
        settings: withCustom,
        brightness: Brightness.dark,
        semantic: MoliSemanticColors.dark,
      );
      final nightStyles = ReaderStyles(
        settings: withCustom,
        palette: nightPalette,
      );
      expect(nightStyles.body.color, MoliColors.nightText);
      expect(nightStyles.quote.color, MoliColors.nightSecondary);

      final dayStyles = ReaderStyles(
        settings: withCustom,
        palette: readingPalettes.first,
      );
      expect(dayStyles.body.color, const Color(0xFF112233));
    });

    testWidgets('background layer paints no custom image at night', (
      tester,
    ) async {
      final nightPalette = readerPaletteFor(
        settings: withCustom,
        brightness: Brightness.dark,
        semantic: MoliSemanticColors.dark,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderBackgroundLayer(
            settings: withCustom,
            palette: nightPalette,
          ),
        ),
      );
      expect(find.byType(Image), findsNothing);
      final box = tester.widget<ColoredBox>(
        find.descendant(
          of: find.byType(ReaderBackgroundLayer),
          matching: find.byType(ColoredBox),
        ),
      );
      expect(box.color, MoliColors.night);
    });
  });

  group('翻页模糊降本', () {
    testWidgets('blurEnabled false paints gradient only, no BackdropFilter', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: SizedBox(
            height: 120,
            child: EdgeBlurBand(
              fromTop: true,
              tint: MoliColors.night,
              isDark: true,
              blurEnabled: false,
            ),
          ),
        ),
      );
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(DecoratedBox), findsWidgets);
    });

    testWidgets('blurEnabled true keeps the two backdrop layers', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: SizedBox(
            height: 120,
            child: EdgeBlurBand(fromTop: false, tint: MoliColors.paper),
          ),
        ),
      );
      expect(find.byType(BackdropFilter), findsNWidgets(2));
    });

    test('boundary overscroll/recoil also suspends blur (WB wiring)', () {
      final src = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(src, contains('_boundaryDispPx.addListener(_noteBoundaryMotion)'));
      expect(
        src,
        contains('_boundaryDispPx.removeListener(_noteBoundaryMotion)'),
      );
      expect(
        src,
        contains('if (_boundaryDispPx.value != 0) _notePageMotion();'),
      );
    });
  });
}
