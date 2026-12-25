import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/text_selection.dart';
import 'package:moli_reader/widgets/book_cover.dart';
import 'package:moli_reader/widgets/export_text.dart';

/// 1.0.10 D group: selection-overlay long-line fix, whole-app
/// transition unification audit, styled share preview (no auto-copy).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('selection boxes: no long thin line before paragraphs', () {
    List<Rect> boxesFor(
      ContentBlock block, {
      int firstLineIndent = 2,
    }) {
      final styles = ReaderStyles(
        settings: ReaderSettings(firstLineIndent: firstLineIndent),
        palette: readingPalettes.first,
      );
      final built = styles.buildSpan(block, 0, block.text.length);
      final painter = TextPainter(
        text: built.span,
        textAlign: styles.alignFor(block),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      );
      if (built.placeholderDimensions.isNotEmpty) {
        painter.setPlaceholderDimensions(built.placeholderDimensions);
      }
      painter.layout(maxWidth: 340);
      final boxes = painter
          .getBoxesForSelection(
            TextSelection(
              baseOffset: built.displayOffsetForText(0),
              extentOffset: built.displayOffsetForText(block.text.length),
            ),
          )
          .map((b) => Rect.fromLTRB(b.left, b.top, b.right, b.bottom))
          .toList();
      painter.dispose();
      return boxes;
    }

    const text =
        '这是一个段落的正文内容，用来测试自由复制选区色块的几何形状是否正常。'
        '第二句继续把段落撑到多行，看看每段之前还会不会出现一条长线。';

    test('EPUB first-line-indent placeholder is a 1dp sliver raw, '
        'gone after sanitising', () {
      final raw = boxesFor(
        const ContentBlock.paragraph(text, firstLineIndentEm: 2),
      );
      // The bug, reproduced geometrically: an indent-wide, 1dp-tall
      // box at the paragraph head.
      final slivers = raw.where((b) => b.height <= 1.01).toList();
      expect(slivers, hasLength(1));
      expect(slivers.single.width, greaterThan(30));

      final clean = sanitizeSelectionBoxes(raw);
      expect(clean.length, raw.length - 1);
      for (final box in clean) {
        expect(box.height, greaterThan(10), reason: 'no thin line: $box');
      }
      // First line box starts at the indent edge, not the margin.
      expect(clean.first.left, greaterThan(30));
    });

    test('every selected paragraph is sliver-free after sanitising', () {
      for (var i = 0; i < 3; i++) {
        final clean = sanitizeSelectionBoxes(
          boxesFor(const ContentBlock.paragraph(text, firstLineIndentEm: 2)),
        );
        expect(clean.where((b) => b.height < 10), isEmpty);
      }
    });

    test('TXT U+3000 indent paragraph has no sliver to begin with', () {
      // With reader indentation off, TXT leading U+3000 glyphs belong to
      // the text itself and must not create a reader-owned sliver box.
      final raw = boxesFor(
        const ContentBlock.paragraph(text),
        firstLineIndent: 0,
      );
      expect(raw.where((b) => b.height <= 1.01), isEmpty);
      expect(sanitizeSelectionBoxes(raw), raw);
    });

    test('sanitiser keeps short final lines and all-sliver input', () {
      const boxes = [
        Rect.fromLTRB(0, 0, 300, 24),
        Rect.fromLTRB(0, 24, 300, 48),
        Rect.fromLTRB(0, 48, 40, 72), // short last line, full height
      ];
      expect(sanitizeSelectionBoxes(boxes), boxes);
      const sliversOnly = [Rect.fromLTRB(0, 0, 38, 1)];
      expect(sanitizeSelectionBoxes(sliversOnly), sliversOnly);
      expect(sanitizeSelectionBoxes(const []), isEmpty);
    });
  });

  group('styled share text', () {
    const items = [
      ShareItem(
        text: '茉莉结契，愿君莫离。',
        source: '《茉莉与旧书页》· 第一章',
        bookTitle: '茉莉与旧书页',
        author: '某作者',
      ),
    ];

    test('each style carries book, author and excerpt, distinctly', () {
      final sujian = buildStyledShareText(items, ShareCardStyle.sujian);
      final yehang = buildStyledShareText(items, ShareCardStyle.yehang);
      final jian = buildStyledShareText(items, ShareCardStyle.jian);
      for (final styled in [sujian, yehang, jian]) {
        expect(styled, contains('《茉莉与旧书页》'));
        expect(styled, contains('某作者'));
        expect(styled, contains('茉莉结契，愿君莫离。'));
        expect(styled, contains('第一章'));
      }
      expect(sujian, contains('❀ 茉莉'));
      expect(yehang, contains('夜航'));
      expect(jian, isNot(contains('❀ 茉莉')));
      expect({sujian, yehang, jian}, hasLength(3));
    });

    test('empty items fall back to the legacy plain text', () {
      expect(
        buildStyledShareText(
          const [],
          ShareCardStyle.sujian,
          fallbackText: '旧文本',
        ),
        '旧文本',
      );
    });
  });

  group('share preview widget', () {
    final clipboardWrites = <String>[];

    setUp(() {
      clipboardWrites.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboardWrites.add((call.arguments as Map)['text'] as String);
            }
            return null;
          });
      // System share channel: unavailable, like a device with no
      // share target — the preview must not silently copy instead.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.moli.reader/share'),
            (call) async => false,
          );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.moli.reader/share'),
            null,
          );
    });

    Future<void> openPreview(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showSharePreview(
                    context,
                    title: '分享划线与笔记',
                    items: const [
                      ShareItem(
                        text: '茉莉结契，愿君莫离。',
                        source: '《茉莉与旧书页》· 第一章',
                        bookTitle: '茉莉与旧书页',
                        author: '某作者',
                        coverSeed: 'book-1',
                      ),
                    ],
                    fullText: '旧版纯文本',
                  ),
                  child: const Text('open-share'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-share'));
      await tester.pumpAndSettle();
    }

    testWidgets('opening the preview copies nothing; card shows '
        'generated cover, title and author', (tester) async {
      await openPreview(tester);
      expect(clipboardWrites, isEmpty);
      expect(find.byKey(const ValueKey('share-card')), findsOneWidget);
      expect(find.byType(BookCover), findsOneWidget);
      expect(find.text('《茉莉与旧书页》'), findsOneWidget);
      expect(find.text('某作者'), findsWidgets);
      // Style picker + actions are 48dp targets.
      for (final style in ShareCardStyle.values) {
        final chip = find.byKey(ValueKey('share-style-${style.name}'));
        expect(chip, findsOneWidget);
        expect(tester.getSize(chip).height, greaterThanOrEqualTo(48));
      }
      expect(tester.getSize(find.text('分享')).height, greaterThan(0));
    });

    testWidgets('drawer height follows the unified 35%-92% spec, '
        'card scrolls internally', (tester) async {
      await openPreview(tester);
      final sheet = tester.getSize(
        find
            .ancestor(
              of: find.byKey(const ValueKey('share-card')),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(sheet.height, greaterThanOrEqualTo(844 * 0.35));
      expect(sheet.height, lessThanOrEqualTo(844 * 0.92));
      expect(find.byType(SingleChildScrollView), findsOneWidget);
    });

    testWidgets('share with no system target does not copy and '
        'keeps the preview open', (tester) async {
      await openPreview(tester);
      await tester.tap(find.text('分享'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 6)); // toast expires
      await tester.pumpAndSettle();
      expect(clipboardWrites, isEmpty);
      expect(find.byKey(const ValueKey('share-card')), findsOneWidget);
    });

    testWidgets('copy happens only on tapping 复制， in the chosen '
        'style', (tester) async {
      await openPreview(tester);
      await tester.tap(find.byKey(const ValueKey('share-style-yehang')));
      await tester.pumpAndSettle();
      expect(clipboardWrites, isEmpty);
      await tester.tap(find.text('复制'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 6)); // toast expires
      await tester.pumpAndSettle();
      expect(clipboardWrites, hasLength(1));
      expect(clipboardWrites.single, contains('夜航'));
      expect(clipboardWrites.single, contains('《茉莉与旧书页》'));
      expect(clipboardWrites.single, contains('茉莉结契，愿君莫离。'));
    });
  });

  group('whole-app transition unification', () {
    test('light and dark themes use the same framework builders', () {
      for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
        final builders = theme.pageTransitionsTheme.builders;
        expect(
          builders[TargetPlatform.android],
          isA<PredictiveBackPageTransitionsBuilder>(),
        );
        expect(
          builders[TargetPlatform.iOS],
          isA<CupertinoPageTransitionsBuilder>(),
        );
        expect(
          builders[TargetPlatform.windows],
          isA<FadeForwardsPageTransitionsBuilder>(),
        );
      }
    });

    test('no page builds its own route transition; every sheet goes '
        'through moli_sheet', () {
      final lib = Directory('lib');
      final offenders = <String>[];
      var pushes = 0;
      for (final entity in lib.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        for (final banned in [
          'PageRouteBuilder',
          'CupertinoPageRoute',
          'showGeneralDialog',
        ]) {
          if (source.contains(banned)) {
            offenders.add('${entity.path}: $banned');
          }
        }
        if ((source.contains('showModalBottomSheet<') ||
                source.contains('showModalBottomSheet(')) &&
            !entity.path.endsWith('widgets/moli_sheet.dart')) {
          offenders.add('${entity.path}: raw showModalBottomSheet');
        }
        pushes += 'MaterialPageRoute'.allMatches(source).length;
      }
      expect(offenders, isEmpty);
      // Reader / detail / highlights / settings / search / legal /
      // image viewer pushes all exist and are MaterialPageRoute,
      // i.e. all governed by the unified theme builders above.
      expect(pushes, greaterThanOrEqualTo(10));
    });
  });
}
