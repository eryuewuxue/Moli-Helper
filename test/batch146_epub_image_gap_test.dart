// batch146：EPUB 章首图片上下留白过大。
// 真书实查（桐城地图章）：标题预留精确高 74.5dp 被基线网格
// gridCeil 撑到 108dp，33dp 余量全落在标题横线与图片之间；
// 图片下方说明段的相位垫又只向上补，声明边距 1.5em(28.5dp)
// 被撑成 67dp。修复：标题预留精确高度，相位改就近对齐网格
// （声明间距最多缩一半），满页末行底边仍在网格上。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

// 288x171 示意地图（真书 a40.jpg 为 1440x854，比例一致）。
const _mapPng =
    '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';

// 真书桐城地图章解析结果：背景图 + 地图（aspect 1.686、
// margin 1.5em）+ 说明段（margin 1em）。
List<ContentBlock> _mapBlocks() => [
  const ContentBlock.image(0, imageRole: 'background'),
  const ContentBlock.image(
    1,
    aspectRatio: 1.6861826697892273,
    widthFraction: 1.0,
    marginTopEm: 1.5,
    marginBottomEm: 1.5,
  ),
  const ContentBlock.paragraph(
    '滁州之战态势图',
    marginTopEm: 1.0,
    marginBottomEm: 1.0,
    spaceBeforeEm: 1.0,
    spaceAfterEm: 1.0,
    fontScale: 0.9,
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const settings = ReaderSettings();
  final styles = ReaderStyles(
    settings: settings,
    palette: settings.palette,
    fontFamilies: const {},
  );

  test('章首图片：标题预留精确高，图下说明间距回到声明边距量级', () {
    final pages = paginateBlocks(
      blocks: _mapBlocks(),
      styles: styles,
      maxWidth: 372,
      maxHeight: 760,
      chapterTitle: '桐城地图',
    );
    final page = pages.first;
    // 旧值 108（gridCeil 撑满 3 行）；精确高约 74.5。
    expect(page.chapterTitleHeight, lessThan(90));
    expect(page.chapterTitleHeight, greaterThan(60));
    final image = page.fragments.firstWhere((f) => f.isImage);
    expect(image.leadingGap, 0);
    final caption = page.fragments.firstWhere((f) => f.blockIndex == 2);
    // 旧值 67.4；声明边距折叠 1.5em=28.5，就近对齐后约 29。
    expect(caption.leadingGap, lessThan(40));
    expect(caption.leadingGap, greaterThan(14));
    // 说明段仍落在基线网格上。
    final captionTop =
        page.chapterTitleHeight +
        image.leadingGap +
        image.height +
        caption.leadingGap;
    expect(captionTop % styles.lineUnit, closeTo(0, 0.6));
  });

  test('普通章首正文：首行落在网格，标题与正文间距不撑大', () {
    final blocks = [
      ContentBlock.paragraph('正文第一段，' * 60),
      ContentBlock.paragraph('正文第二段，' * 60),
    ];
    final pages = paginateBlocks(
      blocks: blocks,
      styles: styles,
      maxWidth: 372,
      maxHeight: 760,
      chapterTitle: '第一章 开始',
    );
    final page = pages.first;
    final first = page.fragments.first;
    final firstTop = page.chapterTitleHeight + first.leadingGap;
    expect(firstTop % styles.lineUnit, closeTo(0, 0.6));
    // 标题横线到首行 ≈ 标题下边距 ± 半行，不再多一整行余量。
    expect(firstTop, lessThan(90));
    // 满页末行底边仍在网格上。
    final used = page.fragments.fold<double>(
      page.chapterTitleHeight,
      (s, f) => s + f.leadingGap + f.height + f.trailingGap,
    );
    expect(used % styles.lineUnit, closeTo(0, 0.6));
  });

  testWidgets('阅读器截图：桐城地图章图片上下留白', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await tester.runAsync(() async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'batch146',
          title: '铁血残明',
          author: '作者',
          format: 'epub',
          fileName: 'batch146.epub',
          assets: [
            ParsedAsset(
              bytes: base64Decode(
                'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAFUlEQVR4nGP8+vkdAzbAhFV00EoAADixAuYLtkWOAAAAAElFTkSuQmCC',
              ),
              mimeType: 'image/png',
            ),
            ParsedAsset(bytes: base64Decode(_mapPng), mimeType: 'image/png'),
          ],
          chapters: [ParsedChapter(title: '桐城地图', blocks: _mapBlocks())],
        ),
      );
    });
    final book = await tester.runAsync(() => repo.getBook('batch146'));
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot146'),
          child: ReaderScreen(book: book!, repository: repo),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(Image), findsWidgets);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot146')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch146-epub-image-gap.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
