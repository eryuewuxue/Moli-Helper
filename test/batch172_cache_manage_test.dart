// batch172：缓存管理——全部/小说/漫画/音频/视频分类列表，
// 展开看已缓存章节目录，单本清理只清正文缓存保留目录。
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
import 'package:moli_reader/features/library/cache_manage_screen.dart';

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

  testWidgets('categories, expand cached chapters, clear one book', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);

    Future<void> seed(
      String id,
      String title,
      String format,
      String? type,
      bool onShelf,
      List<(String, String)> chapters,
    ) async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: id,
              title: title,
              author: const Value('作者甲'),
              format: format,
              fileName: id,
              addedAt: 0,
            ),
          );
      for (var i = 0; i < chapters.length; i++) {
        await db
            .into(db.chapters)
            .insert(
              ChaptersCompanion.insert(
                bookId: id,
                idx: i,
                title: chapters[i].$1,
                blocksJson: chapters[i].$2,
              ),
            );
      }
      if (type != null) await repo.setSetting('ext_type:$id', type);
      await repo.setSetting('ext_shelf:$id', onShelf ? '1' : '0');
    }

    await tester.runAsync(() async {
      await seed('ext:fanqie:1', '缓存小说甲', 'extension', 'book', true, [
        ('第一章 开始', '[{"text":"正文一"}]'),
        ('第二章 继续', '[{"text":"正文二"}]'),
        ('第三章 未缓存', ''),
      ]);
      await seed('ext:comic:2', '缓存漫画乙', 'extension', 'comic', false, [
        ('第1话', '[{"images":["https://x/1.jpg"]}]'),
      ]);
      await seed('ext:audio:3', '缓存音频丙', 'extension', 'audio', true, [
        ('第1集', 'audio:{"url":"https://x/1.mp3"}'),
      ]);
      await seed('local1', '本地小说丁', 'txt', null, true, [
        ('第一章 本地', '[{"text":"本地正文"}]'),
      ]);
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: CacheManagePage(repository: repo),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));

    for (final label in ['全部', '小说', '漫画', '音频', '视频']) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    expect(find.text('缓存小说甲'), findsOneWidget);
    expect(find.text('缓存漫画乙'), findsOneWidget);
    expect(find.text('缓存音频丙'), findsOneWidget);
    expect(find.text('本地小说丁'), findsOneWidget);
    expect(find.textContaining('未加入宝藏'), findsOneWidget);
    await _shot(tester, 'batch172-cache-manage.png');

    // 漫画分类只剩漫画。
    await tester.tap(find.byKey(const ValueKey('cache-category-comic')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('缓存漫画乙'), findsOneWidget);
    expect(find.text('缓存小说甲'), findsNothing);

    // 回全部，展开小说看已缓存章节目录（未缓存章不显示）。
    await tester.tap(find.byKey(const ValueKey('cache-category-all')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('cache-expand-ext:fanqie:1')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('第一章 开始'), findsOneWidget);
    expect(find.text('第二章 继续'), findsOneWidget);
    expect(find.text('第三章 未缓存'), findsNothing);
    await _shot(tester, 'batch172-cache-manage-expanded.png');

    // 清理这本：确认后条目消失，目录行保留（blocks 清空）。
    await tester.tap(find.byKey(const ValueKey('cache-clear-ext:fanqie:1')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('清理'));
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('缓存小说甲'), findsNothing);
    final stats = await repo.bookCacheStats();
    final novel = stats.firstWhere((s) => s.book.id == 'ext:fanqie:1');
    expect(novel.total, 3, reason: '目录保留');
    expect(novel.cached, 0, reason: '正文缓存清掉');
    // 本地书无清理按钮。
    expect(find.byKey(const ValueKey('cache-clear-local1')), findsNothing);
    await tester.pump(const Duration(milliseconds: 1400));
  });
}
