// batch108：番茄筛选分类挤压 + 卷首图卷页全屏。
// 根因一：频道/分类字段默认并排半屏，且分类 54 个选项同 row
// 被塞进同一行挤成竖线。修复：多选项 select 默认整行、选项
// 同 row 按 weight 容量换行（0.25 四列）、落单保持列宽。
// 根因二：卷首图混在卷首章正文小图显示。修复：volumeCover
// 契约（卷行声明/现取/卷首章回填），卷扉页全屏显示。
import 'dart:io';
import 'dart:typed_data';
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
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_panels.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

Future<void> _shot(WidgetTester tester, String key, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    const outDir = '/home/hatch/workspace/your_files/screenshots';
    Directory(outDir).createSync(recursive: true);
    File('$outDir/$name').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('字段分行：多选项 select 默认整行，显式同 row 仍并排', () {
    final fields = ExtensionPanelField.parseList([
      {
        'id': 'channel',
        'title': '频道',
        'type': 'select',
        'options': [
          {'id': 'male', 'title': '男频', 'row': 'channel', 'weight': 0.5},
          {'id': 'female', 'title': '女频', 'row': 'channel', 'weight': 0.5},
        ],
      },
      {
        'id': 'category',
        'title': '分类',
        'type': 'select',
        'dependsOn': 'channel',
        'options': [
          for (var i = 0; i < 54; i++)
            {'id': '$i', 'title': '分类$i', 'row': 'category', 'weight': 0.25},
        ],
      },
    ]);
    final rows = ExtensionPanelField.rows(fields);
    expect(rows.length, 2);
    expect(rows[0].single.id, 'channel');
    expect(rows[1].single.id, 'category');
  });

  testWidgets('番茄筛选抽屉：频道整行、分类四列换行不挤压', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late final InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript('''
var config = { id: "com.demo.fanqie", name: "番茄小说", version: "1", type: "book",
  categories: [{ id: "discover", title: "发现" }] };
async function search(k, p) { return []; }
async function explore(c, f, p) { return []; }
async function getChapters(i) { return []; }
async function getContent(c, i) { return ""; }
''');
    });
    const names = [
      '都市',
      '都市生活',
      '奇幻',
      '玄幻',
      '科幻末世',
      '仙侠',
      '悬疑',
      '乡村',
      '历史',
      '军事',
      '体育',
      '武侠',
      '鉴宝',
      '系统',
      '神豪',
      '修真',
    ];
    final fields = ExtensionPanelField.parseList([
      {
        'id': 'channel',
        'title': '频道',
        'type': 'select',
        'row': 'channel-field',
        'weight': 1,
        'default': 'male',
        'options': [
          {'id': 'male', 'title': '男频', 'row': 'channel', 'weight': 0.5},
          {'id': 'female', 'title': '女频', 'row': 'channel', 'weight': 0.5},
        ],
      },
      {
        'id': 'category',
        'title': '分类',
        'type': 'select',
        'row': 'category-field',
        'weight': 1,
        'dependsOn': 'channel',
        'default': '0',
        'options': [
          for (var i = 0; i < 54; i++)
            {
              'id': '$i',
              'title': i < names.length ? names[i] : '分类$i',
              'row': 'category',
              'weight': 0.25,
            },
        ],
      },
    ]);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot108-filter'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ExtensionFilterSheet(
                store: store,
                extension: ext,
                categoryId: 'discover',
                fields: fields,
                values: const {'channel': 'male', 'category': '0'},
                categories: const [
                  (id: 'discover', label: '发现', weight: null, row: null),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    Rect chip(String key) =>
        tester.getRect(find.byKey(ValueKey('extension-filter-$key')));
    // 频道两个选项各占半行宽，不再和分类并排。
    expect(chip('channel-male').width, greaterThan(412 * 0.4));
    expect(chip('channel-female').top, chip('channel-male').top);
    // 分类前四个同行四列、第五个换行，列宽约四分之一。
    final y0 = chip('category-0').top;
    expect(y0, greaterThan(chip('channel-male').bottom));
    for (var i = 1; i < 4; i++) {
      expect(chip('category-$i').top, y0);
      expect(
        chip('category-$i').left,
        greaterThan(chip('category-${i - 1}').left),
      );
    }
    expect(chip('category-0').width, greaterThan(412 * 0.18));
    expect(chip('category-0').width, lessThan(412 * 0.3));
    expect(chip('category-4').top, greaterThan(y0));
    await _shot(tester, 'shot108-filter', 'batch108-fanqie-filter.png');
  });

  test('卷首图分页：卷页带图、正文不重复', () {
    final styles = ReaderStyles(
      settings: const ReaderSettings(),
      palette: const ReaderSettings().palette,
      fontFamilies: const {},
    );
    final blocks = [
      const ContentBlock.image(
        null,
        text: '卷首图',
        imageUrl: 'https://img.test/volume.png',
        imageRole: 'volumeCover',
      ),
      const ContentBlock.paragraph('一个老旧的钨丝灯被黑色的电线悬在屋子中央。'),
    ];
    final pages = paginateBlocks(
      blocks: blocks,
      styles: styles,
      maxWidth: 360,
      maxHeight: 700,
      volumeTitle: '第一卷：我听到了你们',
    );
    expect(pages.first.isVolumePage, isTrue);
    expect(pages.first.volumeCoverBlockIndex, 0);
    expect(
      pages.skip(1).expand((p) => p.fragments).where((f) => f.isImage),
      isEmpty,
    );
    // alt 卷首图 Markdown 归卷页角色。
    final parsed = extensionTextToContentBlocks(
      '![卷首图](https://img.test/v.png)\n正文段。',
    );
    expect(parsed.first.imageRole, 'volumeCover');
    expect(parsed.first.imageCaption, isNull);
  });

  testWidgets('真跑扩展：卷行现取 volumeCover、失败回退不报错', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    await tester.runAsync(() async {
      final ext = await store.importScript('''
var config = { id: "com.demo.volcover", name: "卷首图示例", version: "1", type: "book" };
async function search(k) { return [{ id: "1", title: "十日终焉" }]; }
async function getChapters(i) { return [
  { id: "volume:第一卷", title: "第一卷", isVolume: true, volumeName: "第一卷",
    extra: { firstChapterId: "c1", firstChapterTitle: "第1章 空屋" } },
  { id: "c1", title: "第1章 空屋", volumeName: "第一卷" },
  { id: "volume:第二卷", title: "第二卷", isVolume: true, volumeName: "第二卷" }
]; }
async function getContent(c, i) {
  if (c.isVolume) return { text: "", volumeCover: "https://img.test/volume1.png" };
  return { text: "一个老旧的钨丝灯。", volumeCover: "https://img.test/volume1.png" };
}
''');
      const item = ExtensionItem(id: '1', title: '十日终焉');
      final chapters = await store.getChapters(ext, item);
      final bookId = await store.ensurePreviewBook(ext, item, chapters);
      final volumeBlocks = await store.fetchChapterBlocks(bookId, 'volume:第一卷');
      expect(volumeBlocks.single.imageRole, 'volumeCover');
      expect(volumeBlocks.single.imageUrl, 'https://img.test/volume1.png');
      // 未声明取图的卷行不调扩展、回空出卷名扉页。
      expect(await store.fetchChapterBlocks(bookId, 'volume:第二卷'), isEmpty);
      // repository 全链：卷行打开取图落缓存，重开走缓存。
      LibraryRepository.extensionChapterBlocksFetcher =
          store.fetchChapterBlocks;
      LibraryRepository.extensionChapterFetcher = store.fetchChapterText;
      addTearDown(() {
        LibraryRepository.extensionChapterFetcher = null;
        LibraryRepository.extensionChapterBlocksFetcher = null;
      });
      final book = await repo.getBook(bookId);
      final row = await repo.getChapter(bookId, 0);
      final loaded = await repo.loadChapterContent(book!, row!);
      expect(loaded.blocks.single.imageRole, 'volumeCover');
      final cachedRow = await repo.getChapter(bookId, 0);
      expect(cachedRow!.blocksJson, isNotEmpty);
    });
  });

  testWidgets('卷扉页卷首图全屏截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    // 生成一张竖版卷首图占位（真机为扩展下载的真实图）。
    late Uint8List png;
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      const rect = Rect.fromLTWH(0, 0, 390, 844);
      canvas.drawRect(
        rect,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFF6C177), Color(0xFFE4572E)],
          ).createShader(rect),
      );
      canvas.drawCircle(
        const Offset(195, 560),
        90,
        Paint()..color = const Color(0xFF3A2A20),
      );
      final image = await recorder.endRecording().toImage(390, 844);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      png = data!.buffer.asUint8List();
      await repo.insertParsedBook(
        ParsedBook(
          id: 'volcover-book',
          title: '十日终焉',
          author: '杀虫队队员',
          format: 'epub',
          fileName: 'test.epub',
          assets: [ParsedAsset(bytes: png, mimeType: 'image/png')],
          chapters: [
            ParsedChapter(
              title: '第一卷：我听到了你们',
              kind: 'volume',
              blocks: const [
                ContentBlock.image(
                  0,
                  text: '卷首图',
                  imageRole: 'volumeCover',
                  aspectRatio: 390 / 844,
                ),
              ],
            ),
            ParsedChapter(
              title: '第1章 空屋',
              blocks: const [ContentBlock.paragraph('一个老旧的钨丝灯被黑色的电线悬在屋子中央。')],
            ),
          ],
        ),
      );
    });
    final book = await repo.getBook('volcover-book');
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot108-volume'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    expect(find.byType(ReaderScreen), findsOneWidget);
    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images, isNotEmpty);
    expect(images.first.fit, BoxFit.cover);
    expect(tester.getSize(find.byWidget(images.first)), const Size(412, 915));
    await _shot(
      tester,
      'shot108-volume',
      'batch108-volume-cover-fullscreen.png',
    );
  });
}
