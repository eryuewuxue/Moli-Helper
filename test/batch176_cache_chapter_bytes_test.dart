// batch176：缓存管理逐章真实大小（含漫画图片）与总数对账，
// 漫画同页旧图去重，设置数据组排序。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/cache_manage_screen.dart';
import 'package:moli_reader/features/library/settings_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('同章同页换图地址后旧图被删，不留孤儿', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final tmp = await Directory.systemTemp.createTemp('comic-dedupe-');
    addTearDown(() => tmp.delete(recursive: true));
    final store = ExtensionStore(repo, comicCacheDirProvider: () async => tmp);
    await store.importScript('''
var config = { id: "com.demo.dedupe", name: "去重漫画", version: "1", type: "comic" };
async function search(k,p){ return [{id:"m1",title:"去重漫画"}]; }
async function getChapters(i){ return [{id:"c0",title:"第1话"}]; }
async function getContent(c,i){ return {images:[]}; }
''');
    const bookId = 'ext:com.demo.dedupe:m1';
    final first = ComicImage(
      url: 'data:image/png;base64,${base64Encode([1, 2, 3])}',
    );
    final second = ComicImage(
      url: 'data:image/png;base64,${base64Encode([4, 5, 6, 7])}',
    );
    await store.fetchComicImageByBook(bookId, first, chapter: 0, page: 0);
    await store.fetchComicImageByBook(bookId, second, chapter: 0, page: 0);
    final byChapter = await store.comicCacheBytesByChapter(bookId);
    expect(byChapter.byChapter, {0: 4}, reason: '只剩新图 4 字节');
    expect(byChapter.total, 4);
    expect(byChapter.otherBytes, 0);
  });

  testWidgets('漫画逐章含图片大小，明细合计等于书目总数', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final tmp = Directory.systemTemp.createTempSync('cache-chapters-');
    addTearDown(() => tmp.deleteSync(recursive: true));

    const bookId = 'ext:comic:big';
    // 章节缓存含中文，真实字节按 UTF-8 算（旧 LENGTH 按字符少算）。
    final blocks0 = '[{"images":["https://x/1.jpg"],"note":"中文中文"}]';
    final blocks1 = '[{"images":["https://x/2.jpg"]}]';
    await tester.runAsync(() async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: bookId,
              title: '大漫画',
              author: const Value('作者甲'),
              format: 'extension',
              fileName: bookId,
              addedAt: 0,
            ),
          );
      final chapters = [('第1话', blocks0), ('第2话', blocks1), ('第3话', '')];
      for (var i = 0; i < chapters.length; i++) {
        await db
            .into(db.chapters)
            .insert(
              ChaptersCompanion.insert(
                bookId: bookId,
                idx: i,
                title: chapters[i].$1,
                blocksJson: chapters[i].$2,
              ),
            );
      }
      await repo.setSetting('ext_type:$bookId', 'comic');
      await repo.setSetting('ext_shelf:$bookId', '1');

      // 落盘图：章0 两页、章2 一页（正文未缓存）、目录外章9、
      // 解析不出章号的文件。
      final store = ExtensionStore(
        repo,
        comicCacheDirProvider: () async => tmp,
      );
      // 借 byChapter 的目录定位：先写一个文件再按 hash 目录找。
      // 直接复刻 hash 不行，改用 fetch 落盘一页后定位目录。
      await store.importScript('''
var config = { id: "comic", name: "大漫画源", version: "1", type: "comic" };
async function search(k,p){ return [{id:"big",title:"大漫画"}]; }
async function getChapters(i){ return [{id:"c0",title:"第1话"}]; }
async function getContent(c,i){ return {images:[]}; }
''');
      await store.fetchComicImageByBook(
        bookId,
        ComicImage(url: 'data:image/png;base64,${base64Encode([9])}'),
        chapter: 0,
        page: 0,
      );
      final root = Directory('${tmp.path}/comic_image_cache');
      final bookDir = root.listSync().whereType<Directory>().single;
      Future<void> write(String name, int size) =>
          File('${bookDir.path}/$name').writeAsBytes(List.filled(size, 7));
      // 覆盖 fetch 落的那页为已知大小，再补其余。
      for (final f in bookDir.listSync().whereType<File>()) {
        await f.delete();
      }
      await write('0_0_aaaa.bin', 100000);
      await write('0_1_bbbb.bin', 50000);
      await write('2_0_cccc.bin', 200000);
      await write('9_0_dddd.bin', 30000);
      await write('junk.bin', 7000);
    });

    final blocksBytes =
        utf8.encode(blocks0).length + utf8.encode(blocks1).length;
    final imageBytes = 100000 + 50000 + 200000 + 30000 + 7000;
    final total = blocksBytes + imageBytes;

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: CacheManagePage(
            repository: repo,
            comicCacheDirProvider: () async => tmp,
          ),
        ),
      ),
    );
    await tester.pump();
    // 图片目录是真 IO，fake async 下要 runAsync 等它读完。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 800)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));

    // 书目总数含全部图片；已缓存章数 = 正文章(0,1) ∪ 图片章(0,2,9)。
    expect(
      find.textContaining('已缓存 4/3 章 · ${formatCacheBytes(total)}'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('cache-expand-$bookId')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    // 逐章：章0 = 正文 + 150000 图，章1 = 正文，章2 = 200000 图，
    // 其它 = 目录外章9 30000 + junk 7000。
    expect(find.text('第1话'), findsOneWidget);
    expect(
      find.text(formatCacheBytes(utf8.encode(blocks0).length + 150000)),
      findsOneWidget,
    );
    expect(find.text('第2话'), findsOneWidget);
    expect(
      find.text(formatCacheBytes(utf8.encode(blocks1).length)),
      findsOneWidget,
    );
    expect(find.text('第3话'), findsOneWidget);
    expect(find.text(formatCacheBytes(200000)), findsOneWidget);
    expect(find.text('其它图片缓存'), findsOneWidget);
    expect(find.text(formatCacheBytes(37000)), findsOneWidget);
    // 合计与书目总数同值，对得上。
    final totalWidget = tester.widget<Text>(
      find.byKey(const ValueKey('cache-expanded-total-$bookId')),
    );
    expect(totalWidget.data, formatCacheBytes(total));
    await _shot(tester, 'batch176-cache-chapter-bytes.png');
  });

  testWidgets('设置数据组顺序：笔记、备份、缓存、第三方', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: SettingsScreen(repository: repo),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    // 滚到数据组。
    await tester.scrollUntilVisible(
      find.text('第三方导入目录'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    double dy(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(dy('划线、笔记与书签') < dy('数据备份与恢复'), isTrue);
    expect(dy('数据备份与恢复') < dy('缓存管理'), isTrue);
    expect(dy('缓存管理') < dy('第三方导入目录'), isTrue);
    await _shot(tester, 'batch176-settings-data-order.png');
  });
}
