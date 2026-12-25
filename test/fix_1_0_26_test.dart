// 1.0.26: ①进入书籍初次切换翻页动画后单击连翻两页——同一击双投递
// （页面探测器 + 原始指针兜底）顺序不定时去重失效；②EPUB 边框压字
// + 边框断成一段段——padding 简写只取首值、长hand 不读、横向 margin
// 不读、visualTop 与 boxTop 判定不一致、合并盒段间隙不画左右边框；
// ③仿真与无动画换位（仿真进四项一行、无动画单独一行）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';

/// One-chapter EPUB around [body] (same shape as epub_rich_text_test).
List<ContentBlock> blocksOf(String body) {
  final archive = Archive();
  void add(String path, String content) {
    archive.add(
      ArchiveFile.bytes(path, Uint8List.fromList(utf8.encode(content))),
    );
  }

  add('mimetype', 'application/epub+zip');
  add(
    'META-INF/container.xml',
    '<?xml version="1.0"?><container version="1.0" '
        'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles><rootfile full-path="OEBPS/content.opf" '
        'media-type="application/oebps-package+xml"/></rootfiles></container>',
  );
  add(
    'OEBPS/content.opf',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
        'unique-identifier="book-id">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:identifier id="book-id">urn:uuid:fix1026</dc:identifier>'
        '<dc:title>测试书</dc:title><dc:creator>测试</dc:creator>'
        '<dc:language>zh-CN</dc:language></metadata>'
        '<manifest><item id="ch1" href="ch1.xhtml" '
        'media-type="application/xhtml+xml"/></manifest>'
        '<spine><itemref idref="ch1"/></spine></package>',
  );
  add(
    'OEBPS/ch1.xhtml',
    '<?xml version="1.0" encoding="utf-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml">'
        '<head><title>第一章</title></head><body>$body</body></html>',
  );
  final book = EpubParser.parse(
    bytes: ZipEncoder().encodeBytes(archive),
    fileName: 'fix1026.epub',
    fileHash: 'fix1026-hash',
  );
  return book.chapters.first.blocks;
}

ReaderStyles _styles() => ReaderStyles(
  settings: const ReaderSettings(),
  palette: readingPalettes.first,
  fontFamilies: const {},
);

void main() {
  test('版本升至 1.1.0+110 且标签/README 同步', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: 1.1.0+110'),
    );
    expect(MoliAppInfo.versionLabel, '1.1.0');
    expect(File('README.md').readAsStringSync(), contains('当前版本：1.1.0'));
  });

  group('点按双投递去重不依赖顺序 (1.0.26)', () {
    const pos = Offset(360, 700);

    test('兜底先到、探测器后到：同一击只处理一次', () {
      final dedup = ReaderTapDedup();
      dedup.pointerDown(7, const Duration(milliseconds: 1000), pos);
      final identity = dedup.pointerUp(7, pos);
      expect(identity, isNotNull);
      // Fallback (post-frame) wins the race after a mode switch
      // remounted the recognizers.
      expect(dedup.claimFallback(identity!), isTrue);
      // Detector copy arrives afterwards: down record already
      // cleared, but the retained identity recognises it.
      expect(dedup.claimDetector(pos), isFalse);
    });

    test('探测器先到、兜底后到：同一击只处理一次', () {
      final dedup = ReaderTapDedup();
      dedup.pointerDown(7, const Duration(milliseconds: 1000), pos);
      // Detector fires while the pointer is still recorded down.
      expect(dedup.claimDetector(pos), isTrue);
      final identity = dedup.pointerUp(7, pos);
      expect(dedup.claimFallback(identity!), isFalse);
    });

    test('连击不被吃：同位置同指针 id、不同按下时间戳各处理一次', () {
      final dedup = ReaderTapDedup();
      for (var i = 0; i < 5; i++) {
        final stamp = Duration(milliseconds: 1000 + i * 120);
        dedup.pointerDown(7, stamp, pos);
        expect(dedup.claimDetector(pos), isTrue, reason: 'tap $i');
        final identity = dedup.pointerUp(7, pos);
        expect(dedup.claimFallback(identity!), isFalse, reason: 'dup $i');
      }
    });

    test('迟到的上一击兜底在下一击已处理后仍被挡', () {
      final dedup = ReaderTapDedup();
      dedup.pointerDown(7, const Duration(milliseconds: 1000), pos);
      final first = dedup.pointerUp(7, pos)!;
      expect(dedup.claimDetector(pos), isTrue);
      dedup.pointerDown(7, const Duration(milliseconds: 1150), pos);
      expect(dedup.claimDetector(pos), isTrue);
      dedup.pointerUp(7, pos);
      // First tap's fallback finally runs: already handled.
      expect(dedup.claimFallback(first), isFalse);
    });

    test('同指针同时间戳的连击靠按下序号区分，不误吃', () {
      // Synthetic/coarse clocks can stamp every press identically;
      // identity must still differ per press.
      final dedup = ReaderTapDedup();
      for (var i = 0; i < 5; i++) {
        dedup.pointerDown(1, Duration.zero, pos);
        expect(dedup.claimDetector(pos), isTrue, reason: 'tap $i');
        final identity = dedup.pointerUp(1, pos);
        expect(dedup.claimFallback(identity!), isFalse, reason: 'dup $i');
      }
    });

    test('同位置后续未跟踪连击不被上一击身份误吃', () {
      // Turn-animation snapshot can cover the raw layer so rapid
      // next presses never register pointerDown; their detector
      // deliveries must not resolve to the previous tap identity.
      final dedup = ReaderTapDedup();
      dedup.pointerDown(7, const Duration(milliseconds: 1000), pos);
      final identity = dedup.pointerUp(
        7,
        pos,
        stamp: const Duration(milliseconds: 1100),
      )!;
      expect(dedup.claimDetector(pos), isTrue);
      expect(dedup.claimFallback(identity), isFalse);
      // Genuine rapid taps land >80ms after the previous release
      // (1.0.27 duplicate window); same-frame copies are dropped.
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 1300)),
        isTrue,
        reason: 'rapid tap 2',
      );
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 1500)),
        isTrue,
        reason: 'rapid tap 3',
      );
    });

    test('未跟踪的点按照常处理，不误吃', () {
      final dedup = ReaderTapDedup();
      expect(dedup.claimDetector(const Offset(20, 20)), isTrue);
      dedup.pointerDown(3, const Duration(milliseconds: 500), pos);
      dedup.pointerUp(3, pos);
      expect(dedup.claimDetector(pos), isTrue);
      // A different position is a different tap.
      expect(dedup.claimDetector(const Offset(30, 700)), isTrue);
    });
  });

  group('EPUB padding/margin 横纵两值 (1.0.26)', () {
    test('padding:0 1em 横向不再丢失，纵向走最小下限', () {
      final blocks = blocksOf(
        '<div style="border:1px solid #00f; background-color:#eef;'
        ' padding:0 1em"><p>联盟标题</p><p>正文一段</p></div>',
      );
      expect(blocks, hasLength(2));
      for (final block in blocks) {
        expect(block.boxPaddingEm, closeTo(0, 0.001));
        expect(block.boxPaddingHorizontalEm, closeTo(1, 0.001));
      }
      final styles = _styles();
      final em = styles.settings.fontSize;
      expect(
        styles.boxHorizontalPadding(blocks.first),
        closeTo(em + styles.boxBorderWidth(blocks.first), 0.01),
      );
      // Declared 0 vertical still keeps glyphs off the top border.
      expect(
        styles.boxVerticalPadding(blocks.first),
        closeTo(em * 0.8 + styles.boxBorderWidth(blocks.first), 0.01),
      );
      // JSON round-trip keeps both axes.
      final decoded = decodeBlocks(encodeBlocks(blocks)).first;
      expect(decoded.boxPaddingEm, closeTo(0, 0.001));
      expect(decoded.boxPaddingHorizontalEm, closeTo(1, 0.001));
    });

    test('padding 长hand 与三/四值简写', () {
      final longhand = blocksOf(
        '<div style="border:1px solid #00f; padding-left:1.2em;'
        ' padding-right:0.6em; padding-top:0.4em;'
        ' padding-bottom:0.9em"><p>长hand</p></div>',
      ).single;
      expect(longhand.boxPaddingHorizontalEm, closeTo(1.2, 0.001));
      expect(longhand.boxPaddingEm, closeTo(0.9, 0.001));

      final three = blocksOf(
        '<div style="border:1px solid #00f; padding:0.2em 1em 0.8em">'
        '<p>三值</p></div>',
      ).single;
      expect(three.boxPaddingEm, closeTo(0.8, 0.001));
      expect(three.boxPaddingHorizontalEm, closeTo(1, 0.001));

      final four = blocksOf(
        '<div style="border:1px solid #00f;'
        ' padding:0.1em 0.3em 0.5em 1.1em"><p>四值</p></div>',
      ).single;
      expect(four.boxPaddingEm, closeTo(0.5, 0.001));
      expect(four.boxPaddingHorizontalEm, closeTo(1.1, 0.001));

      // Longhand overrides its side of the shorthand.
      final override = blocksOf(
        '<div style="border:1px solid #00f; padding:0.5em;'
        ' padding-left:1.5em; padding-right:1.5em"><p>覆盖</p></div>',
      ).single;
      expect(override.boxPaddingEm, closeTo(0.5, 0.001));
      expect(override.boxPaddingHorizontalEm, closeTo(1.5, 0.001));
    });

    test('横向 margin 简写与长hand 都读，auto 不误伤', () {
      final shorthand = blocksOf(
        '<div style="border:1px solid #00f; margin:0.5em 1em">'
        '<p>边距</p></div>',
      ).single;
      expect(shorthand.marginHorizontalEm, closeTo(1, 0.001));
      // 1.0.31: vertical margin is not inherited by descendants
      // (container margin stamped on every paragraph tripled
      // spacing); horizontal margin still insets the merged box.
      expect(shorthand.spaceBeforeEm, isNull);
      expect(shorthand.spaceAfterEm, isNull);

      final longhand = blocksOf(
        '<p style="margin-left:2em; margin-right:1em">段落边距</p>',
      ).single;
      expect(longhand.marginHorizontalEm, closeTo(2, 0.001));

      final auto = blocksOf('<p style="margin:0 auto">居中</p>').single;
      expect(auto.marginHorizontalEm, isNull);

      final decoded = decodeBlocks(encodeBlocks([shorthand])).single;
      expect(decoded.marginHorizontalEm, closeTo(1, 0.001));
    });

    test('旧书单值 pd 横向回退同值且有下限', () {
      final legacy = decodeBlocks(
        '[{"t":"paragraph","x":"旧色框","bg":4293982463,'
        '"bd":4278190335,"pd":0}]',
      ).single;
      final styles = _styles();
      final em = styles.settings.fontSize;
      expect(styles.boxHorizontalPadding(legacy), closeTo(em * 0.5 + 1, 0.01));
      expect(styles.boxVerticalPadding(legacy), closeTo(em * 0.8 + 1, 0.01));
    });

    test('合并盒身份不被内层 padding 拆散，内容宽扣 margin+padding', () {
      const title = ContentBlock.heading(
        '联盟',
        backgroundArgb: 0xFFDDE6FF,
        borderColorArgb: 0xFF2244CC,
        boxPaddingEm: 0,
        boxPaddingHorizontalEm: 0.5,
        marginHorizontalEm: 1,
      );
      const body = ContentBlock.paragraph(
        '正文',
        backgroundArgb: 0xFFDDE6FF,
        borderColorArgb: 0xFF2244CC,
        boxPaddingEm: 0.8,
        boxPaddingHorizontalEm: 1,
        marginHorizontalEm: 1,
      );
      final styles = _styles();
      expect(styles.boxSignature(title), styles.boxSignature(body));
      final em = styles.settings.fontSize;
      expect(
        styles.contentWidthFor(body, 360),
        closeTo(360 - 2 * em - 2 * (em + 1), 0.01),
      );
      // Pagination: only the first fragment carries box top.
      final pages = paginateBlocks(
        blocks: const [title, body],
        styles: styles,
        maxWidth: 360,
        maxHeight: 700,
      );
      final fragments = pages.expand((p) => p.fragments).toList();
      expect(fragments.first.boxTop, isTrue);
      expect(fragments.last.boxTop, isFalse);
    });
  });

  group('合并盒边框连续整框 (1.0.26)', () {
    late AppDatabase db;
    late LibraryRepository repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() async => db.close());

    testWidgets('段间隙左右边框不断，整框一条链', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      ContentBlock boxed(String text, {bool heading = false}) => heading
          ? ContentBlock.heading(
              text,
              backgroundArgb: 0xFFDDE6FF,
              borderColorArgb: 0xFF2244CC,
              boxPaddingEm: 0,
              boxPaddingHorizontalEm: 1,
              spaceAfterEm: 0.6,
            )
          : ContentBlock.paragraph(
              text,
              backgroundArgb: 0xFFDDE6FF,
              borderColorArgb: 0xFF2244CC,
              boxPaddingEm: 0,
              boxPaddingHorizontalEm: 1,
              spaceAfterEm: 0.6,
            );
      await tester.runAsync(() async {
        await repo.insertParsedBook(
          ParsedBook(
            id: 'box1026',
            title: '边框测试书',
            author: '作者',
            format: 'txt',
            fileName: 'test.txt',
            chapters: [
              ParsedChapter(
                title: '第一章',
                blocks: [
                  boxed('联盟标题', heading: true),
                  boxed('第一段正文，茉莉在窗边慢慢翻着旧书。'),
                  boxed('第二段正文，纸页间有淡淡的香气。'),
                  boxed('第三段正文，窗外的雨声一阵一阵。'),
                ],
              ),
            ],
          ),
        );
      });
      final book = await repo.getBook('box1026');
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      // 1.0.28: one run, one whole-rect CustomPaint border —
      // no per-fragment DecoratedBox border chain any more.
      var runPainters = 0;
      for (final element in find.byType(CustomPaint).evaluate()) {
        final box = element.renderObject! as RenderBox;
        if (box.size.width > 300 && box.size.height > 100) runPainters++;
      }
      expect(
        runPainters,
        greaterThanOrEqualTo(1),
        reason: 'merged box painted as one whole rect',
      );
      for (final element in find.byType(DecoratedBox).evaluate()) {
        final widget = element.widget as DecoratedBox;
        final decoration = widget.decoration;
        if (decoration is! BoxDecoration) continue;
        final border = decoration.border;
        if (border is Border &&
            border.left.width > 0 &&
            border.left.color == const Color(0xFF2244CC)) {
          final box = element.renderObject! as RenderBox;
          expect(
            box.size.width,
            lessThan(300),
            reason: 'no per-fragment border chain',
          );
        }
      }
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('翻页动画：仿真进四项一行，无动画单独一行 (1.0.26)', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    PageTurnMode? chosen;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.6)),
          child: child!,
        ),
        home: Scaffold(
          body: ReaderInterfacePanel(
            settings: const ReaderSettings(
              pageTurnMode: PageTurnMode.simulation,
            ),
            onChanged: (settings) => chosen = settings.pageTurnMode,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('翻页动画'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    final row = <String, Offset>{};
    for (final label in ['滑动', '覆盖', '滚动', '仿真', '无动画']) {
      final finder = find.text(label);
      expect(finder, findsOneWidget, reason: label);
      row[label] = tester.getCenter(finder);
      final rect = tester.getRect(finder);
      expect(rect.left, greaterThanOrEqualTo(0), reason: label);
      expect(rect.right, lessThanOrEqualTo(320), reason: label);
    }
    // Animated four share one row, left to right in order.
    for (final label in ['覆盖', '滚动', '仿真']) {
      expect(row[label]!.dy, closeTo(row['滑动']!.dy, 1), reason: label);
    }
    expect(row['滑动']!.dx, lessThan(row['覆盖']!.dx));
    expect(row['覆盖']!.dx, lessThan(row['滚动']!.dx));
    expect(row['滚动']!.dx, lessThan(row['仿真']!.dx));
    // 无动画 sits alone on the row below.
    expect(row['无动画']!.dy, greaterThan(row['仿真']!.dy + 20));
    // Selection follows the mode: tapping 无动画 selects none,
    // tapping 仿真 selects simulation.
    await tester.tap(find.text('无动画'));
    await tester.pump();
    expect(chosen, PageTurnMode.none);
    await tester.tap(find.text('仿真'));
    await tester.pump();
    expect(chosen, PageTurnMode.simulation);
    expect(tester.takeException(), isNull);
  });
}
