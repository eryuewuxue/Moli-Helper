// EPUB full-page illustrations: an isolated fixedPage plate must really
// cover the viewport.  BoxFit.contain kept the artwork's aspect ratio but
// exposed the paper palette as bars along the unmatched edges.
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

// Existing reader test fixture: a real, decodable PNG.
const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

Future<void> _pumpReader(
  WidgetTester tester, {
  required LibraryRepository repository,
  required String bookId,
}) async {
  final book = await tester.runAsync(() => repository.getBook(bookId));
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: MoliTheme.light(),
      home: ReaderScreen(book: book!, repository: repository),
    ),
  );
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('孤立 fixedPage 插图以 cover 铺到整屏四边，不再露纸色条', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = LibraryRepository(db);
    await tester.runAsync(() async {
      await repository.insertParsedBook(
        ParsedBook(
          id: 'fullBleedCover',
          title: '全屏插图样本',
          author: '作者',
          format: 'epub',
          fileName: 'full-bleed.epub',
          assets: [
            ParsedAsset(bytes: base64Decode(_png1x1), mimeType: 'image/png'),
          ],
          chapters: [
            ParsedChapter(
              title: '',
              blocks: [
                const ContentBlock.image(
                  0,
                  imageRole: 'background',
                  fixedPage: true,
                  aspectRatio: 0.7,
                ),
              ],
            ),
          ],
        ),
      );
    });
    await _pumpReader(tester, repository: repository, bookId: 'fullBleedCover');

    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images, hasLength(1));
    expect(
      images.single.fit,
      BoxFit.cover,
      reason: '全屏插图必须裁切多余部分铺满，不能用 contain 留下纸色背景条',
    );
    expect(
      tester.getSize(find.byWidget(images.single)),
      const Size(390, 844),
      reason: '图片绘制区域就是整屏，而不是正文栏或去掉页眉页脚后的大小',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('有独立图注的 fixedPage 插图保持 contain，图注可见', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = LibraryRepository(db);
    await tester.runAsync(() async {
      await repository.insertParsedBook(
        ParsedBook(
          id: 'captionedIllustration',
          title: '带图注样本',
          author: '作者',
          format: 'epub',
          fileName: 'captioned.epub',
          assets: [
            ParsedAsset(bytes: base64Decode(_png1x1), mimeType: 'image/png'),
          ],
          chapters: [
            ParsedChapter(
              title: '',
              blocks: [
                const ContentBlock.image(
                  0,
                  fixedPage: true,
                  aspectRatio: 0.7,
                  imageCaption: '图一 茉莉花',
                ),
              ],
            ),
          ],
        ),
      );
    });
    await _pumpReader(
      tester,
      repository: repository,
      bookId: 'captionedIllustration',
    );

    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images, hasLength(1));
    expect(
      images.single.fit,
      BoxFit.contain,
      reason: '图注与插图同页时是普通插图排版，不能为了全出血裁掉带说明的内容',
    );
    expect(find.textContaining('图一 茉莉花'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('全屏 CSS 背景只绘制一张，叠在背景上的说明文字仍正常显示', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = LibraryRepository(db);
    await tester.runAsync(() async {
      await repository.insertParsedBook(
        ParsedBook(
          id: 'backgroundWithNotes',
          title: '制作说明样本',
          author: '排版者',
          format: 'epub',
          fileName: 'background-notes.epub',
          assets: [
            ParsedAsset(bytes: base64Decode(_png1x1), mimeType: 'image/png'),
          ],
          chapters: [
            ParsedChapter(
              title: '',
              blocks: [
                const ContentBlock.image(
                  0,
                  imageRole: 'background',
                  fixedPage: true,
                  aspectRatio: 0.467,
                ),
                const ContentBlock.paragraph('本书仅供个人排版参考学习使用。'),
                const ContentBlock.paragraph('校对、排版与发布说明。'),
              ],
            ),
          ],
        ),
      );
    });
    await _pumpReader(
      tester,
      repository: repository,
      bookId: 'backgroundWithNotes',
    );

    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images, hasLength(1), reason: 'CSS 背景已经是整页画布，不能再作为正文插图重复绘制');
    expect(images.single.fit, BoxFit.cover);
    expect(tester.getSize(find.byWidget(images.single)), const Size(390, 844));
    expect(find.textContaining('本书仅供个人排版参考学习使用。'), findsOneWidget);
    expect(find.textContaining('校对、排版与发布说明。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
