import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/custom_background.dart';
import 'package:moli_reader/features/reader/custom_font_import.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

/// 1.0.10 C group （界面面板）: settings fields + persistence/backup
/// compatibility, 简繁 conversion, custom font/background import,
/// and the panel widget itself.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('palettes: three remain, 墨夜 degrades', () {
    test('only 素白/月灰/宣纸 are offered', () {
      expect(readingPalettes.map((p) => p.id), ['snow', 'mist', 'paper']);
      expect(readingPalettes.map((p) => p.name), ['素白', '月灰', '宣纸']);
    });

    test('stored ink/unknown palette degrades to snow everywhere', () {
      expect(normalizePaletteId('ink'), 'snow');
      expect(normalizePaletteId('whatever'), 'snow');
      expect(readingPaletteById('ink').id, 'snow');
      expect(
        const ReaderSettings().copyWith(paletteId: 'ink').paletteId,
        'snow',
      );
      final restored = ReaderSettings.fromJson({'_v': 2, 'paletteId': 'ink'});
      expect(restored.paletteId, 'snow');
    });
  });

  group('settings persistence + old-backup compatibility', () {
    test('old backup without 1.0.10 fields gets defaults', () {
      final restored = ReaderSettings.fromJson({
        '_v': 2,
        'paletteId': 'paper',
        'fontSize': 21,
        'showDividers': false,
      });
      expect(restored.paletteId, 'paper');
      expect(restored.fontSize, 21);
      expect(restored.fontWeightMode, ReaderFontWeightMode.medium);
      expect(restored.chineseConversion, ChineseConversion.off);
      expect(restored.customFonts, isEmpty);
      expect(restored.customBackgrounds, isEmpty);
      expect(restored.customBackgroundId, isNull);
      // Legacy combined divider switch seeds both sides.
      expect(restored.showHeaderDivider, isFalse);
      expect(restored.showFooterDivider, isFalse);
      expect(restored.headerLeft, '{章节}');
      expect(restored.headerRight, '{时间} {电量图标}');
      expect(restored.footerLeft, '{页码}/{总页数}');
      expect(restored.footerCenter, '{书名}');
      expect(restored.footerRight, '{阅读进度}');
      expect(restored.headerFontSize, 12);
      expect(restored.footerFontSize, 12);
      expect(restored.infoTextColorArgb, isNull);
      expect(restored.infoDividerColorArgb, isNull);
    });

    test('full 1.0.10 settings round-trip through JSON', () {
      const font = CustomReaderFont(
        id: 'abc123',
        name: '我的字体',
        fileName: 'abc123.ttf',
        variableWeight: true,
      );
      const background = CustomReaderBackground(
        id: 'bg1',
        name: '海边',
        fileName: 'bg1.jpg',
        opacity: 0.55,
        textColorArgb: 0xFFF2EFE6,
        averageLuminance: 0.2,
      );
      final settings = const ReaderSettings().copyWith(
        paletteId: 'mist',
        fontId: font.fontId,
        fontWeightMode: ReaderFontWeightMode.bold,
        chineseConversion: ChineseConversion.simplifiedToTraditional,
        customFonts: const [font],
        customBackgrounds: const [background],
        customBackgroundId: 'bg1',
        firstLineIndent: 4,
        showHeaderDivider: false,
        headerMarginTop: 12,
        headerMarginBottom: 8,
        headerMarginLeft: 16,
        footerMarginTop: 4,
        footerMarginBottom: 20,
        footerMarginRight: 24,
        titleAlign: 'hidden',
        titleMarginTop: 6,
        titleMarginBottom: 18,
        headerCenter: '{书名}',
        footerRight: '{阅读进度} · {页码}',
        headerFontSize: 13,
        footerFontSize: 12,
        infoTextColorArgb: 0xFF2F5D8A,
        infoDividerColorArgb: 0xFFC9A36B,
      );
      final restored = ReaderSettings.decode(settings.encode());
      expect(restored, settings);
      expect(restored.fontDisplayName, '我的字体');
      expect(restored.customBackground?.name, '海边');
      expect(restored.fontWeightAdjustable, isTrue);
    });

    test('wrong-typed new fields degrade per-field, not wholesale', () {
      final restored = ReaderSettings.fromJson({
        '_v': 3,
        'fontWeightMode': 42,
        'chineseConversion': 'nope',
        'customFonts': 'junk',
        'customBackgrounds': [
          {'id': 'x', 'fileName': '../escape.jpg'},
          {'id': 'ok', 'name': '好', 'fileName': 'ok.jpg', 'opacity': 9},
        ],
        'customBackgroundId': 'missing',
        'headerMarginTop': 'wide',
        'headerLeft': 7,
        'infoTextColorArgb': 'blue',
        'titleAlign': 'diagonal',
      });
      expect(restored.fontWeightMode, ReaderFontWeightMode.medium);
      expect(restored.chineseConversion, ChineseConversion.off);
      expect(restored.customFonts, isEmpty);
      // Path-traversal record rejected; opacity clamped.
      expect(restored.customBackgrounds.single.id, 'ok');
      expect(restored.customBackgrounds.single.opacity, 1.0);
      // Dangling active-background id clears itself.
      expect(restored.customBackgroundId, isNull);
      expect(restored.headerMarginTop, -8);
      expect(restored.headerLeft, '{章节}');
      expect(restored.infoTextColorArgb, isNull);
      expect(restored.titleAlign, 'left');
    });

    test('indent clamps to 0..4 and divider switches stay in sync', () {
      expect(
        const ReaderSettings().copyWith(firstLineIndent: 9).firstLineIndent,
        4,
      );
      expect(
        const ReaderSettings().copyWith(firstLineIndent: -1).firstLineIndent,
        0,
      );
      final oneOff = const ReaderSettings()
          .copyWith(showDividers: true)
          .copyWith(showHeaderDivider: false);
      expect(oneOff.showHeaderDivider, isFalse);
      expect(oneOff.showFooterDivider, isTrue);
      expect(oneOff.showDividers, isFalse);
      final bothOff = const ReaderSettings().copyWith(showDividers: false);
      expect(bothOff.showHeaderDivider, isFalse);
      expect(bothOff.showFooterDivider, isFalse);
      final bothOn = bothOff.copyWith(showDividers: true);
      expect(bothOn.showDividers, isTrue);
    });

    test('resetInterfaceDefaults keeps session + imported records', () {
      const font = CustomReaderFont(id: 'f', name: 'F', fileName: 'f.ttf');
      final settings = const ReaderSettings().copyWith(
        fontSize: 28,
        fontId: font.fontId,
        customFonts: const [font],
        keepScreenOn: true,
        autoTurnSeconds: 30,
        chineseConversion: ChineseConversion.traditionalToSimplified,
      );
      final reset = settings.resetInterfaceDefaults();
      expect(reset.fontSize, const ReaderSettings().fontSize);
      expect(reset.fontId, 'serif');
      expect(reset.chineseConversion, ChineseConversion.off);
      expect(reset.customFonts, const [font]);
      expect(reset.keepScreenOn, isTrue);
      expect(reset.autoTurnSeconds, 30);
    });

    test('samePaginationLayoutAs: paint-only vs layout fields', () {
      const base = ReaderSettings();
      // Paint-only: no re-pagination.
      expect(
        base.samePaginationLayoutAs(base.copyWith(paletteId: 'paper')),
        isTrue,
      );
      expect(
        base.samePaginationLayoutAs(
          base.copyWith(
            headerLeft: '{书名}',
            infoTextColorArgb: 0xFF000000,
            titleAlign: 'center',
          ),
        ),
        isTrue,
      );
      // Layout-affecting: must re-paginate.
      expect(
        base.samePaginationLayoutAs(
          base.copyWith(fontWeightMode: ReaderFontWeightMode.bold),
        ),
        isFalse,
      );
      expect(
        base.samePaginationLayoutAs(
          base.copyWith(
            chineseConversion: ChineseConversion.simplifiedToTraditional,
          ),
        ),
        isFalse,
      );
      expect(
        base.samePaginationLayoutAs(base.copyWith(headerMarginTop: 20)),
        isFalse,
      );
      expect(
        base.samePaginationLayoutAs(base.copyWith(titleAlign: 'hidden')),
        isFalse,
      );
      expect(
        base.samePaginationLayoutAs(base.copyWith(firstLineIndent: 3)),
        isFalse,
      );
    });
  });

  group('info templates', () {
    final ctx = InfoTemplateContext(
      chapterTitle: '第一章',
      bookTitle: '茉莉',
      page: 3,
      totalPages: 28,
      progress: 0.42,
      time: DateTime(2026, 12, 23, 9, 5),
      batteryPercent: 80,
    );

    test('renders every token', () {
      expect(renderInfoTemplate('{章节}', ctx), '第一章');
      expect(renderInfoTemplate('{时间} {电量图标}', ctx), '09:05 80%');
      expect(renderInfoTemplate('{页码}/{总页数}', ctx), '3/28');
      expect(renderInfoTemplate('{书名} · {阅读进度}', ctx), '茉莉 · 42%');
      expect(renderInfoTemplate('', ctx), '');
      expect(renderInfoTemplate('{未知}保留', ctx), '{未知}保留');
    });

    test('battery icon stays a segment for icon rendering', () {
      final segments = parseInfoTemplate('{时间} {电量图标}', ctx);
      expect(segments.length, 2);
      expect(segments[0].text, '09:05 ');
      expect(segments[1].isBatteryIcon, isTrue);
      // Unknown battery renders empty in plain text.
      expect(renderInfoTemplate('{电量图标}', const InfoTemplateContext()), '');
    });

    test('{电量} is an alias of {电量图标}', () {
      expect(infoTemplateTokens, containsAll(['{电量}', '{电量图标}']));
      expect(renderInfoTemplate('{时间} {电量}', ctx), '09:05 80%');
      final segments = parseInfoTemplate('{电量}', ctx);
      expect(segments.single.isBatteryIcon, isTrue);
      expect(renderInfoTemplate('{电量}', const InfoTemplateContext()), '');
    });
  });

  group('pagination layout key + chrome geometry', () {
    test('layout key: paint-only stable, layout fields change it', () {
      const base = ReaderSettings();
      // Paint-only changes must not invalidate pagination caches.
      expect(
        base.copyWith(paletteId: 'paper').paginationLayoutKey,
        base.paginationLayoutKey,
      );
      expect(
        base
            .copyWith(
              headerLeft: '{书名}',
              infoTextColorArgb: 0xFF000000,
              titleAlign: 'center',
            )
            .paginationLayoutKey,
        base.paginationLayoutKey,
      );
      // Every layout-affecting 1.0.10 field changes the key.
      for (final changed in [
        base.copyWith(fontWeightMode: ReaderFontWeightMode.bold),
        base.copyWith(
          chineseConversion: ChineseConversion.simplifiedToTraditional,
        ),
        base.copyWith(headerMarginTop: 20),
        base.copyWith(footerMarginLeft: 8),
        base.copyWith(showFooterDivider: true),
        base.copyWith(headerFontSize: 16),
        base.copyWith(titleAlign: 'hidden'),
        base.copyWith(titleMarginBottom: 40),
        base.copyWith(firstLineIndent: 0),
      ]) {
        expect(changed.paginationLayoutKey, isNot(base.paginationLayoutKey));
        expect(base.samePaginationLayoutAs(changed), isFalse);
      }
    });

    test('geometry defaults on baseline grid (1.0.32)', () {
      const settings = ReaderSettings();
      // Compact phone: legacy headerHeight 18, footerHeight 18,
      // 6dp gaps, no divider rules by default (batch203), body
      // margins 10/10, side margin 24, edge margins -8/-8
      // (batch237).
      final g = ReaderChromeGeometry.compute(
        390,
        844,
        settings: settings,
        topInset: 24,
        bottomInset: 16,
      );
      expect(g.compact, isTrue);
      expect(g.left, 24);
      expect(g.contentWidth, 390 - 48);
      expect(g.topPad, 40); // base 34 + remainder half 6 (1.0.34)
      expect(g.bottomPad, 32);
      expect(g.headerHeight, 18);
      expect(g.footerHeight, 18);
      // Baseline grid: raw content 732 -> 720 (20x36), remainder
      // 12 split into safe-area pads (1.0.34); totals declared.
      expect(g.headerTotal, -8 + 18 + 6 + 0 + 10);
      expect(g.footerTotal, 10 + 0 + 6 + 18 - 8);
      expect(g.contentHeight, 720);
      expect(g.contentHeight % 36, 0);
      // Header/footer sides follow the body until separated.
      expect(g.headerLeft, g.left);
      expect(g.footerRight, g.right);
    });

    test('geometry honours margins, dividers and info font sizes', () {
      final settings = const ReaderSettings().copyWith(
        headerMarginTop: 12,
        headerMarginBottom: 2,
        headerMarginLeft: 8,
        footerMarginTop: 0,
        footerMarginBottom: 20,
        footerMarginRight: 40,
        showHeaderDivider: false,
        headerFontSize: 20, // 20 * 1.2 = 24 > legacy row
        footerFontSize: 8, // legacy 18dp row still wins
      );
      final g = ReaderChromeGeometry.compute(390, 844, settings: settings);
      expect(g.headerHeight, 24);
      expect(g.footerHeight, 18);
      // Raw content 699 -> grid 684, remainder 15 halves into
      // safe-area pads (1.0.34); declared margins unchanged.
      expect(g.headerTotal, 12 + 24 + 2 + 0 + 10);
      expect(g.footerTotal, 10 + 0 + 0 + 18 + 20);
      expect(g.contentHeight, 684);
      expect(g.headerLeft, 8);
      expect(g.headerRight, g.right); // unset side still follows body
      expect(g.footerLeft, g.left);
      expect(g.footerRight, 40);
      // Hidden chrome: declared body margin only (1.0.34;
      // raw 776 -> 756, remainder into pads).
      final hidden = ReaderChromeGeometry.compute(
        390,
        844,
        settings: settings.copyWith(showHeader: false, showFooter: false),
      );
      expect(hidden.headerTotal, 10);
      expect(hidden.footerTotal, 10);
      expect(hidden.contentHeight, 756);
    });
  });

  group('简繁 conversion', () {
    test('table covers common characters', () {
      expect(chineseConversionTableSize, greaterThan(800));
    });

    test('simplified to traditional', () {
      expect(
        convertChineseText(
          '这本书里写着国与家的故事',
          ChineseConversion.simplifiedToTraditional,
        ),
        '這本書裡寫著國與家的故事',
      );
      expect(
        convertChineseText('头发与梦想', ChineseConversion.simplifiedToTraditional),
        '頭發與夢想', // 发 takes the common 发行 reading, not 頭髮
      );
    });

    test('traditional to simplified, incl. traditional-only forms', () {
      expect(
        convertChineseText(
          '這本書裡寫著國與家的故事',
          ChineseConversion.traditionalToSimplified,
        ),
        '这本书里写着国与家的故事',
      );
      expect(
        convertChineseText('頭髮乾淨麵條', ChineseConversion.traditionalToSimplified),
        '头发干净面条',
      );
    });

    test('length is always preserved; off is identity', () {
      const text = '茉莉结契，愿君莫离。ABC 123 《书名》';
      for (final mode in ChineseConversion.values) {
        expect(convertChineseText(text, mode).length, text.length);
      }
      expect(convertChineseText(text, ChineseConversion.off), same(text));
    });

    test('search variants cover both scripts', () {
      final variants = chineseSearchVariants('国与家');
      expect(variants, containsAll(['国与家', '國與家']));
      expect(chineseSearchVariants('茉莉'), ['茉莉']);
    });
  });

  group('pagination integration', () {
    ReaderStyles stylesFor(ReaderSettings settings) =>
        ReaderStyles(settings: settings, palette: settings.palette);

    test('body weight follows 中/粗/细', () {
      expect(
        stylesFor(const ReaderSettings()).body.fontWeight,
        FontWeight.w400,
      );
      expect(
        stylesFor(
          const ReaderSettings().copyWith(
            fontWeightMode: ReaderFontWeightMode.bold,
          ),
        ).body.fontWeight,
        FontWeight.w700,
      );
      expect(
        stylesFor(
          const ReaderSettings().copyWith(
            fontWeightMode: ReaderFontWeightMode.thin,
          ),
        ).body.fontWeight,
        FontWeight.w300,
      );
    });

    test('converted span text keeps original offsets', () {
      final styles = stylesFor(
        const ReaderSettings().copyWith(
          chineseConversion: ChineseConversion.simplifiedToTraditional,
          firstLineIndent: 0,
        ),
      );
      const block = ContentBlock.paragraph('这本书里写着故事。');
      final built = styles.buildSpan(block, 0, block.text.length);
      expect(built.plainText, '這本書裡寫著故事。');
      // Segments still index the original text 1:1.
      expect(built.textOffsetForDisplay(built.plainLength), block.text.length);
      expect(built.displayOffsetForText(3), 3);
    });

    test('four-character indent reserves a measured prefix', () {
      final styles = stylesFor(
        const ReaderSettings().copyWith(firstLineIndent: 4),
      );
      const block = ContentBlock.paragraph('正文。');
      final built = styles.buildSpan(block, 0, block.text.length);
      // Reader indentation is a measured prefix, not four font-dependent
      // U+3000 glyphs. TextPainter sees one placeholder character.
      expect(built.plainText, '\uFFFC正文。');
      expect(built.placeholderDimensions, isNotEmpty);
      expect(
        built.placeholderDimensions.any((d) => d.size.width > 0),
        isTrue,
        reason: 'the measured indent prefix must reserve real width',
      );
    });

    test('hidden title reserves nothing; margins move the reserve', () {
      final visible = stylesFor(const ReaderSettings());
      final hidden = stylesFor(
        const ReaderSettings().copyWith(titleAlign: 'hidden'),
      );
      expect(hidden.chapterTitleHeight('第一章', 320), 0);
      final base = visible.chapterTitleHeight('第一章', 320);
      expect(base, greaterThan(0));
      final roomier = stylesFor(
        const ReaderSettings().copyWith(
          titleMarginTop: 40,
          titleMarginBottom: 40,
        ),
      );
      expect(roomier.chapterTitleHeight('第一章', 320), greaterThan(base));
    });

    test('dark custom background flips body text to light ink', () {
      const background = CustomReaderBackground(
        id: 'dark',
        name: '夜',
        fileName: 'dark.jpg',
        averageLuminance: 0.1,
      );
      final settings = const ReaderSettings().copyWith(
        customBackgrounds: const [background],
        customBackgroundId: 'dark',
      );
      expect(settings.effectiveTextColor, const Color(0xFFF2EFE6));
      expect(stylesFor(settings).body.color, const Color(0xFFF2EFE6));
      // Explicit colour wins over the protection.
      final explicit = settings.copyWith(
        customBackgrounds: [background.copyWith(textColorArgb: 0xFF112233)],
      );
      expect(explicit.effectiveTextColor, const Color(0xFF112233));
    });

    test('custom font id resolves to its registered family', () {
      final option = readerFontById('custom:abc123');
      expect(option.fontFamily, 'MoliCustomFont-abc123');
      expect(normalizeReaderFontId('custom:abc123'), 'custom:abc123');
      expect(normalizeReaderFontId('sans'), 'system');
    });
  });

  group('custom font import', () {
    test('inspect rejects woff and garbage, detects fvar', () {
      expect(
        () => inspectFontBytes(
          Uint8List.fromList('wOFF'.codeUnits + List.filled(20, 0)),
        ),
        throwsA(isA<CustomFontImportException>()),
      );
      expect(
        () => inspectFontBytes(Uint8List.fromList(List.filled(20, 7))),
        throwsA(isA<CustomFontImportException>()),
      );
      // Synthetic sfnt: header + one 'fvar' table record.
      final bytes = Uint8List(12 + 16);
      final data = ByteData.sublistView(bytes);
      data.setUint32(0, 0x00010000);
      data.setUint16(4, 1);
      bytes.setRange(12, 16, 'fvar'.codeUnits);
      final info = inspectFontBytes(bytes);
      expect(info.extension, 'ttf');
      expect(info.variableWeight, isTrue);
    });

    test('bundled serif imports, registers and is variable-weight', () async {
      final asset = await rootBundle.load('assets/fonts/NotoSerifSC-VF.ttf');
      final bytes = asset.buffer.asUint8List();
      final dir = await Directory.systemTemp.createTemp('moli_font_test');
      addTearDown(() => dir.delete(recursive: true));
      final font = await saveCustomFontBytes(
        dir: dir,
        sourceName: '我的宋体.ttf',
        bytes: bytes,
      );
      expect(font.name, '我的宋体');
      expect(font.variableWeight, isTrue);
      expect(await File('${dir.path}/${font.fileName}').exists(), isTrue);
      expect(await registerCustomFont(font, directory: dir), isTrue);
      // Same bytes again: same record id, no duplicate file.
      final again = await saveCustomFontBytes(
        dir: dir,
        sourceName: 'other.ttf',
        bytes: bytes,
      );
      expect(again.id, font.id);
      await deleteCustomFontFile(font, directory: dir);
      expect(await File('${dir.path}/${font.fileName}').exists(), isFalse);
      expect(await registerCustomFont(font, directory: dir), isFalse);
    });
  });

  group('custom background import', () {
    // 1x1 transparent PNG.
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAADklEQVR4nGP4DwUMMAYAj4IP8TylVlEAAAAASUVORK5CYII=',
    );

    test('magic validation + luminance sampling', () async {
      expect(inspectBackgroundImageBytes(png), 'png');
      expect(
        () =>
            inspectBackgroundImageBytes(Uint8List.fromList(List.filled(20, 3))),
        throwsA(isA<CustomBackgroundImportException>()),
      );
      expect(averageLuminanceFromRgba(Uint8List.fromList([0, 0, 0, 255])), 0);
      expect(
        averageLuminanceFromRgba(Uint8List.fromList([255, 255, 255, 255])),
        closeTo(1, 0.001),
      );
      // Transparent composites over white.
      expect(
        averageLuminanceFromRgba(Uint8List.fromList([0, 0, 0, 0])),
        closeTo(1, 0.001),
      );
      final sampled = await sampleImageLuminance(png);
      expect(sampled, isNotNull);
    });

    test('save + resolve + delete round-trip', () async {
      final dir = await Directory.systemTemp.createTemp('moli_bg_test');
      addTearDown(() => dir.delete(recursive: true));
      final background = await saveCustomBackgroundBytes(
        dir: dir,
        sourceName: '海边.png',
        bytes: png,
        averageLuminance: 0.9,
      );
      expect(background.name, '海边');
      final file = await resolveCustomBackgroundFile(
        background,
        directory: dir,
      );
      expect(file, isNotNull);
      await deleteCustomBackgroundFile(background, directory: dir);
      expect(
        await resolveCustomBackgroundFile(background, directory: dir),
        isNull,
      );
    });

    testWidgets('ReaderBackgroundLayer paints palette without custom bg', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderBackgroundLayer(
            settings: ReaderSettings(),
            palette: readingPalettes.first,
          ),
        ),
      );
      final box = tester.widget<ColoredBox>(
        find.descendant(
          of: find.byType(ReaderBackgroundLayer),
          matching: find.byType(ColoredBox),
        ),
      );
      expect(box.color, readingPalettes.first.background);
    });
  });

  group('interface panel widget', () {
    Future<ReaderSettings Function()> pumpPanel(
      WidgetTester tester, {
      ReaderSettings settings = const ReaderSettings(),
      Future<CustomReaderFont?> Function()? onImportFont,
      Future<CustomReaderBackground?> Function()? onImportBackground,
    }) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var current = settings;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ReaderInterfacePanel(
                settings: current,
                onChanged: (next) => setState(() => current = next),
                onImportFont: onImportFont,
                onImportBackground: onImportBackground,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return () => current;
    }

    testWidgets('first screen: 字形层 + sliders + three backgrounds', (
      tester,
    ) async {
      await pumpPanel(tester);
      expect(find.text('字体与段落'), findsOneWidget);
      expect(find.text('页面与背景'), findsOneWidget);
      expect(find.text('字体'), findsOneWidget);
      expect(find.text('缩进'), findsOneWidget);
      expect(find.text('简/繁'), findsOneWidget);
      expect(find.text('字号'), findsOneWidget);
      expect(find.text('字距'), findsOneWidget);
      expect(find.text('行距'), findsOneWidget);
      expect(find.text('段距'), findsOneWidget);
      expect(find.text('素白'), findsWidgets);
      expect(find.text('月灰'), findsWidgets);
      expect(find.text('宣纸'), findsWidgets);
      expect(find.text('墨夜'), findsNothing);
      // 翻页动画 in the deleted 亮度 section's place (1.0.15).
      expect(find.text('翻页动画'), findsOneWidget);
      expect(find.text('滑动'), findsOneWidget);
      // Low-frequency controls start collapsed.
      expect(find.text('边距'), findsNothing);
      await tester.tap(find.text('更多排版'));
      await tester.pumpAndSettle();
      expect(find.text('边距'), findsOneWidget);
      expect(find.text('信息'), findsOneWidget);
      expect(find.text('滑动'), findsOneWidget);
    });

    testWidgets('indent and conversion sheets update settings', (tester) async {
      final current = await pumpPanel(tester);
      await tester.tap(find.text('缩进'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('四字符缩进'));
      await tester.pumpAndSettle();
      expect(current().firstLineIndent, 4);
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('简/繁'));
      await tester.pumpAndSettle();
      // 1.0.22: conversion sheet bottom note removed per user.
      expect(find.textContaining('搜索时简繁互转匹配'), findsNothing);
      await tester.tap(find.text('繁体转简体'));
      await tester.pumpAndSettle();
      expect(
        current().chineseConversion,
        ChineseConversion.traditionalToSimplified,
      );
    });

    testWidgets('font import override adds and selects the font', (
      tester,
    ) async {
      const imported = CustomReaderFont(
        id: 'imp1',
        name: '导入字体',
        fileName: 'imp1.ttf',
      );
      final current = await pumpPanel(
        tester,
        onImportFont: () async => imported,
      );
      await tester.tap(find.text('字体'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导入手机字体（ttf / otf）'));
      await tester.pumpAndSettle();
      expect(current().customFonts, const [imported]);
      expect(current().fontId, imported.fontId);
      await tester.pump(const Duration(seconds: 2)); // flush toast timer
    });

    testWidgets('single-weight imported font greys out 细/粗', (tester) async {
      const font = CustomReaderFont(
        id: 'single',
        name: '单字重',
        fileName: 'single.ttf',
      );
      await pumpPanel(
        tester,
        settings: const ReaderSettings().copyWith(
          customFonts: const [font],
          fontId: font.fontId,
        ),
      );
      await tester.tap(find.bySemanticsLabel(RegExp('字重')).first);
      await tester.pumpAndSettle();
      expect(find.textContaining('仅含单一字重'), findsOneWidget);
    });

    testWidgets('background import, long-press edit and delete', (
      tester,
    ) async {
      const imported = CustomReaderBackground(
        id: 'bgx',
        name: '测试背景',
        fileName: 'bgx.png',
        averageLuminance: 0.9,
      );
      final current = await pumpPanel(
        tester,
        onImportBackground: () async => imported,
      );
      await tester.tap(find.text('导入').last); // 背景行导入圆钮（标题行另有排版包导入）
      await tester.pumpAndSettle();
      expect(current().customBackgroundId, 'bgx');
      await tester.pump(const Duration(seconds: 2));

      await tester.longPress(find.text('测试背景').last);
      await tester.pumpAndSettle();
      expect(find.text('自定义背景'), findsOneWidget);
      expect(find.text('透明度'), findsOneWidget);
      await tester.tap(find.text('删除这个背景'));
      await tester.pumpAndSettle();
      expect(current().customBackgrounds, isEmpty);
      expect(current().customBackgroundId, isNull);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('恢复默认 resets interface fields after confirm', (tester) async {
      final current = await pumpPanel(
        tester,
        settings: const ReaderSettings().copyWith(fontSize: 28),
      );
      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '恢复默认'));
      await tester.pumpAndSettle();
      expect(current().fontSize, const ReaderSettings().fontSize);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('drawer height stays within 35%-92% band', (tester) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                // Production entry shape (_openInterfaceSheet):
                // panel embedded in the shared sheet.
                onPressed: () => showMoliSheet<void>(
                  context: context,
                  builder: (_) => ReaderInterfacePanel(
                    settings: const ReaderSettings(),
                    onChanged: (_) {},
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final size = tester.getSize(find.byType(ReaderInterfacePanel));
      expect(size.height, greaterThanOrEqualTo(350));
      expect(size.height, lessThanOrEqualTo(920));
      // Sub-sheet drawer obeys the same band (showMoliSheet is
      // the one constraint owner; no duplicate wrapper).
      await tester.tap(find.text('缩进'));
      await tester.pumpAndSettle();
      final sub = tester.getSize(find.byType(SingleChildScrollView).last);
      expect(sub.height, lessThanOrEqualTo(920));
      expect(tester.takeException(), isNull);
    });

    testWidgets('margin and info sheets expose every control', (tester) async {
      final current = await pumpPanel(tester);
      await tester.tap(find.text('更多排版'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('边距'));
      await tester.pumpAndSettle();
      expect(find.text('页眉'), findsOneWidget);
      expect(find.text('正文'), findsOneWidget);
      expect(find.text('页脚'), findsOneWidget);
      expect(find.text('显示分隔线'), findsNWidgets(2));
      expect(find.text('上边距'), findsNWidgets(3));
      expect(find.text('左边距'), findsNWidgets(3));
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('信息'));
      await tester.pumpAndSettle();
      expect(find.text('正文标题'), findsOneWidget);
      for (final label in ['靠左', '居中', '隐藏', '靠右']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('{章节}'), findsOneWidget);
      expect(find.text('{时间} {电量图标}'), findsOneWidget);
      expect(find.text('{页码}/{总页数}'), findsOneWidget);
      expect(find.text('文字颜色'), findsOneWidget);
      expect(find.text('分隔线颜色'), findsOneWidget);
      await tester.tap(find.text('隐藏'));
      await tester.pumpAndSettle();
      expect(current().titleAlign, 'hidden');
    });
  });
}
