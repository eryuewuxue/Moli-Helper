import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';

/// Guards the font-slimming decision: only Noto Serif SC is bundled; UI and
/// reading sans resolve to each platform's system font stack.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('UI sans is the system font, serif stays bundled', () {
    expect(MoliType.sansFamily, isNull);
    expect(MoliType.sans(fontSize: 14).fontFamily, isNull);
    expect(MoliType.sansFallback, contains('PingFang SC'));
    expect(MoliType.sansFallback, contains('Microsoft YaHei'));
    expect(MoliType.serifFamily, 'Noto Serif SC');
    for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
      expect(theme.textTheme.bodyMedium?.fontFamily, isNot('Noto Sans SC'));
      expect(
        theme.textTheme.bodyMedium?.fontFamilyFallback,
        MoliType.sansFallback,
      );
    }
  });

  test('removed 黑体 option degrades to the system stack', () {
    final sans = readerFontById('sans');
    expect(sans.id, 'system');
    expect(sans.name, '系统');
    expect(sans.fontFamily, isNull);
    expect(sans.fallback, contains('Noto Sans CJK SC'));
    expect(readerFontById('serif').fontFamily, 'Noto Serif SC');
    // A saved fontId from before the slimming still resolves.
    expect(ReaderSettings.decode('{"fontId":"sans"}').font.id, 'system');
  });

  test('sans reading layout paginates and anchors round-trip', () {
    final blocks = <ContentBlock>[
      const ContentBlock.heading('第一章 风从海上来', level: 2),
      for (var i = 0; i < 6; i++)
        ContentBlock.paragraph(
          '第${i + 1}段。清晨的风从窗缝里进来，带着一点海盐的味道。'
                  '她把桌上的信纸压好，听见远处的钟敲了七下。' *
              3,
        ),
    ];
    for (final fontId in ['serif', 'sans']) {
      final styles = ReaderStyles(
        settings: ReaderSettings(fontId: fontId),
        palette: readingPalettes.first,
      );
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 320,
        maxHeight: 430,
      );
      expect(pages.length, greaterThan(1), reason: fontId);
      for (var i = 0; i < pages.length; i++) {
        final first = pages[i].fragments.first;
        expect(
          findPageForAnchor(pages, first.blockIndex, first.start),
          i,
          reason: '$fontId page=$i',
        );
      }
      // Every character placed exactly once, whichever face measures it.
      for (var b = 0; b < blocks.length; b++) {
        final fragments = [
          for (final page in pages)
            for (final f in page.fragments)
              if (f.blockIndex == b) f,
        ];
        var cursor = 0;
        for (final f in fragments) {
          expect(f.start, cursor, reason: '$fontId block=$b');
          cursor = f.end;
        }
        expect(cursor, blocks[b].text.length, reason: '$fontId block=$b');
      }
    }
  });

  testWidgets('UI sans text lays out under both themes', (tester) async {
    for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Column(
              children: [
                Text('茉莉书架', style: MoliType.sans(fontSize: 15)),
                Text('茉莉结契，愿君莫离。', style: MoliType.serif(fontSize: 19)),
                const Text('系统默认正文'),
              ],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('茉莉书架'), findsOneWidget);
    }
  });
}
