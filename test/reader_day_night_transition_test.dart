import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

double _contrast(Color background, Color foreground) {
  final a = background.computeLuminance();
  final b = foreground.computeLuminance();
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every built-in palette endpoint keeps ink readable, no fade', () {
    // Day/night switching is instant: only the two endpoint palettes
    // are ever painted, so readability is asserted on the endpoints
    // themselves rather than on interpolated frames.
    for (final base in readingPalettes) {
      final settings = ReaderSettings(paletteId: base.id);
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

      for (final (label, palette) in [('day', day), ('night', night)]) {
        final styles = ReaderStyles(settings: settings, palette: palette);
        final body = styles.body.color!;
        final quote = styles.quote.color!;
        final info = Color.lerp(palette.secondary, palette.text, 0.38)!;
        final reason = '${base.id} $label bg=${palette.background}';

        expect(body, palette.text, reason: reason);
        expect(
          _contrast(palette.background, body),
          greaterThan(3.7),
          reason: '$reason body=$body',
        );
        expect(quote, palette.secondary, reason: reason);
        expect(
          _contrast(palette.background, quote),
          greaterThan(3.7),
          reason: '$reason quote=$quote',
        );
        expect(
          _contrast(palette.background, info),
          greaterThan(3.7),
          reason: '$reason header/footer=$info',
        );
      }
      // The endpoints are the settled colours themselves: night is
      // the semantic night set, day is the chosen light palette.
      expect(night.background, MoliSemanticColors.dark.paper);
      expect(night.text, MoliSemanticColors.dark.ink);
      expect(day.background, base.background);
      expect(day.text, base.text);
    }
  });

  test('resolved custom day palette keeps the reader effective ink', () {
    const custom = CustomReaderBackground(
      id: 'bg1',
      name: '我的背景',
      fileName: 'bg1.jpg',
      textColorArgb: 0xFF112233,
      averageLuminance: 0.9,
    );
    const settings = ReaderSettings(
      customBackgrounds: [custom],
      customBackgroundId: 'bg1',
    );
    final day = readerPaletteFor(
      settings: settings,
      brightness: Brightness.light,
      semantic: MoliSemanticColors.light,
    );
    expect(day.text, settings.effectiveTextColor);
    expect(day.usesResolvedInk, isTrue);
    final styles = ReaderStyles(settings: settings, palette: day);
    expect(styles.body.color, settings.effectiveTextColor);
    expect(styles.quote.color, day.secondary);

    // Raw ReadingPalette values still accept custom-background settings:
    // existing callers that pass readingPalettes directly keep old ink.
    final rawStyles = ReaderStyles(
      settings: settings,
      palette: readingPalettes.first,
    );
    expect(rawStyles.body.color, settings.effectiveTextColor);
  });

  testWidgets('real day/night taps switch instantly on the first frame', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    addTearDown(() => MoliAppearance.mode.value = MoliAppearanceMode.light);
    final repo = LibraryRepository(db);
    MoliAppearance.mode.value = MoliAppearanceMode.light;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'theme-regression',
          title: '茉莉测试书',
          author: '作者',
          format: 'txt',
          fileName: 'test.txt',
          chapters: [
            ParsedChapter(
              title: '第1章',
              blocks: [
                for (var i = 0; i < 16; i++)
                  ContentBlock.paragraph(
                    '标记0-$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                    '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
                    '又忍不住再读一遍，心里想着明天要去的地方和要见的人。',
                  ),
              ],
            ),
          ],
        ),
      );
    });
    final book = (await repo.getBook('theme-regression'))!;
    await tester.pumpWidget(
      ValueListenableBuilder<MoliAppearanceMode>(
        valueListenable: MoliAppearance.mode,
        builder: (context, mode, _) => MaterialApp(
          theme: MoliTheme.light(),
          darkTheme: MoliTheme.dark(),
          themeMode: mode.themeMode,
          home: ReaderScreen(book: book, repository: repo),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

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

    Color uniqueColor(String what, bool Function(Text) matches) {
      final colors = tester
          .widgetList<Text>(find.byType(Text))
          .where(matches)
          .map((text) => text.style?.color)
          .whereType<Color>()
          .toSet();
      expect(colors, hasLength(1), reason: '$what should have one painted ink');
      return colors.single;
    }

    ({Color bg, Color body, Color header, Color footer}) sample(String label) {
      final bg = tester
          .widget<Scaffold>(find.byType(Scaffold).first)
          .backgroundColor!;
      final body = uniqueColor(
        '$label body',
        (text) =>
            (text.data ?? text.textSpan?.toPlainText() ?? '').contains(
              '标记0-0',
            ) &&
            text.style?.fontSize == 19,
      );
      final header = uniqueColor(
        '$label header',
        (text) =>
            (text.data ?? text.textSpan?.toPlainText() ?? '').trim() == '第1章' &&
            text.style?.fontSize == 11,
      );
      final footer = uniqueColor(
        '$label footer',
        (text) =>
            RegExp(r'^\d+/\d+$').hasMatch(
              (text.data ?? text.textSpan?.toPlainText() ?? '').trim(),
            ) &&
            text.style?.fontSize == 10,
      );
      for (final (part, ink) in [
        ('body', body),
        ('header', header),
        ('footer', footer),
      ]) {
        expect(
          _contrast(bg, ink),
          greaterThanOrEqualTo(4.5),
          reason: '$label $part bg=$bg ink=$ink',
        );
      }
      expect({day.text, night.text}, contains(body), reason: label);
      return (bg: bg, body: body, header: header, footer: footer);
    }

    final settledDay = sample('settled day');
    expect(settledDay.bg, day.background);
    expect(settledDay.body, day.text);

    await tester.tapAt(const Offset(195, 420));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byTooltip('切换到夜间模式'));
    await tester.pump();
    final dayToNight = <({Color bg, Color body, Color header, Color footer})>[];
    for (final ms in [0, 16, 24, 24, 36, 50]) {
      if (ms > 0) await tester.pump(Duration(milliseconds: ms));
      dayToNight.add(sample('day-to-night +${dayToNight.length}'));
    }
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final settledNight = sample('settled night');
    expect(settledNight.bg, night.background);
    expect(settledNight.body, night.text);
    // Instant switch: the very first frame after the tap already
    // paints the full night endpoint, background and ink together,
    // and no sampled frame shows an intermediate background.
    expect(dayToNight.first.bg, night.background);
    expect(
      dayToNight.first.body,
      night.text,
      reason: 'first frame must already carry night ink',
    );
    expect(dayToNight.map((frame) => frame.bg).toSet(), {night.background});
    expect(dayToNight.map((frame) => frame.body).toSet(), {night.text});

    await tester.tap(find.byTooltip('切换到日间模式'));
    await tester.pump();
    final nightToDay = <({Color bg, Color body, Color header, Color footer})>[];
    for (final ms in [0, 16, 24, 24, 36, 50]) {
      if (ms > 0) await tester.pump(Duration(milliseconds: ms));
      nightToDay.add(sample('night-to-day +${nightToDay.length}'));
    }
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final settledDayAgain = sample('settled day again');
    expect(settledDayAgain.bg, day.background);
    expect(settledDayAgain.body, day.text);
    expect(nightToDay.first.bg, day.background);
    expect(
      nightToDay.first.body,
      day.text,
      reason: 'first frame must already carry day ink',
    );
    expect(nightToDay.map((frame) => frame.bg).toSet(), {day.background});
    expect(nightToDay.map((frame) => frame.body).toSet(), {day.text});
  });
}
