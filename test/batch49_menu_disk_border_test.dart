// Batch49: 竖三点+复制/原文网址/刷新行（两容器）、漫画图片
// 落盘缓存（重开不重拉、清缓存删）、带边框输入框随内容撑高
// 整页滚动。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _script = '''
var config = { id: "com.demo.disk", name: "落盘漫画", version: "1", type: "comic" };
async function search(k,p){ return [{id:"m1",title:"落盘漫画"}]; }
async function getChapters(i){ return [{id:"c0",title:"第1话"}]; }
async function getContent(c,i){ return {images:[]}; }
''';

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
  test('漫画图片落盘：重开命中不重拉，清缓存删除', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final tmp = await Directory.systemTemp.createTemp('comic-cache-');
    addTearDown(() => tmp.delete(recursive: true));
    final store = ExtensionStore(repo, comicCacheDirProvider: () async => tmp);
    await store.importScript(_script);
    final payload = base64Encode([1, 2, 3, 4, 5]);
    final image = ComicImage(url: 'data:image/png;base64,$payload');
    const bookId = 'ext:com.demo.disk:m1';
    final first = await store.fetchComicImageByBook(
      bookId,
      image,
      chapter: 0,
      page: 0,
    );
    expect(first, [1, 2, 3, 4, 5]);
    // 删扩展后仍命中落盘（证明没重新拉取）。
    final ext = (await store.list()).single;
    await store.remove(ext.config.id);
    final second = await store.fetchComicImageByBook(
      bookId,
      image,
      chapter: 0,
      page: 0,
    );
    expect(second, [1, 2, 3, 4, 5]);
    // 清整本缓存后文件消失，再拉因扩展已删报错。
    await store.clearComicImageCache(bookId);
    final cacheDir = Directory('${tmp.path}/comic_image_cache');
    var remaining = 0;
    if (await cacheDir.exists()) {
      await for (final e in cacheDir.list(recursive: true)) {
        if (e is File) remaining++;
      }
    }
    expect(remaining, 0);
    await expectLater(
      store.fetchComicImageByBook(bookId, image, chapter: 0, page: 0),
      throwsA(isA<ExtensionException>()),
    );
  });

  testWidgets('导入页边框随内容撑高、框内滑动滚整页', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) =>
            RepaintBoundary(key: const ValueKey('shot'), child: child),
        home: Provider<ExtensionStore>.value(
          value: ExtensionStore(repo),
          child: const ExtensionImportPage(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final paste = find.byKey(const ValueKey('extension-import-paste'));
    final before = tester.getSize(paste).height;
    await tester.enterText(
      paste,
      List.generate(30, (i) => 'https://example.com/$i.js').join('\n'),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final after = tester.getSize(paste).height;
    expect(after, greaterThan(before * 2));
    // 在边框内上滑：整页 ListView 跟随滚动。
    final list = find.byType(ListView).first;
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: list, matching: find.byType(Scrollable)).first,
    );
    await tester.ensureVisible(paste);
    await tester.pump(const Duration(milliseconds: 300));
    final offsetBefore = scrollable.position.pixels;
    final rect = tester.getRect(paste);
    await tester.dragFrom(
      Offset(rect.center.dx, rect.top + 60),
      const Offset(0, -300),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(scrollable.position.pixels, greaterThan(offsetBefore));
    await _shot(tester, 'batch49-import-border.png');
  });
}
