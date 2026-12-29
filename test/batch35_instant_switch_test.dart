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
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_loading.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Future<void> seed(String id, String title, {int addedAt = 1000}) async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: id,
            title: title,
            author: const Value('沈知白'),
            format: 'txt',
            fileName: '$id.txt',
            totalWords: const Value(123456),
            addedAt: addedAt,
          ),
        );
    for (var i = 0; i < 3; i++) {
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: id,
              idx: i,
              title: '第${i + 1}章 风起',
              blocksJson:
                  '[{"t":"茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气。'
                  '她把这一页读完，又忍不住再读一遍。"}]',
              wordCount: const Value(100),
            ),
          );
    }
    await repo.saveProgress(
      bookId: id,
      chapterIndex: 0,
      blockIndex: 0,
      charOffset: 0,
      percent: 0.3,
      finished: false,
    );
  }

  void setView(WidgetTester tester) {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
  }

  Future<void> shot(WidgetTester tester, String name) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  Widget app(Widget home) => ChangeNotifierProvider<LibraryController>.value(
    value: controller,
    child: MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, navigator) =>
          RepaintBoundary(key: const ValueKey('shot'), child: navigator),
      home: home,
    ),
  );

  testWidgets('冷启动预热：首帧直接出书架列表，无加载页', (tester) async {
    setView(tester);
    await seed('a', '茉莉与旧书页');
    await seed('b', '长安夜话', addedAt: 2000);
    await seed('c', '山外山', addedAt: 3000);
    await seed('d', '江海寄余生', addedAt: 4000);

    // main() 在 runApp 前 preload：列表/进度/偏好备齐。
    await controller.preload();
    expect(controller.loading, isFalse);
    expect(controller.allItems.length, 4);
    expect(controller.allItems.first.progress?.percent, 0.3);

    await tester.pumpWidget(app(const LibraryScreen()));
    await tester.pump(); // 第一帧
    expect(find.text('正在整理书架…'), findsNothing);
    expect(find.byKey(const ValueKey('moli-skeleton-list')), findsNothing);
    expect(find.text('江海寄余生'), findsWidgets);
    await tester.pump(const Duration(milliseconds: 300));
    await shot(tester, 'batch35-shelf-cold-start.png');
  });

  testWidgets('占位页：光圈+骨架立即显示，失败原位重试', (tester) async {
    setView(tester);
    var retries = 0;
    await tester.pumpWidget(
      app(
        Scaffold(
          body: MoliLoadingPlaceholder(
            title: '第3章 风起',
            message: '正在加载这一章…',
            showSkeleton: true,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('moli-loading-spinner')), findsOneWidget);
    expect(find.byKey(const ValueKey('moli-skeleton-list')), findsOneWidget);
    expect(find.text('第3章 风起'), findsOneWidget);
    await shot(tester, 'batch35-chapter-placeholder.png');

    await tester.pumpWidget(
      app(
        Scaffold(
          body: MoliLoadingPlaceholder(
            title: '第3章 风起',
            error: '这一章暂时打不开，请稍后重试。',
            onRetry: () => retries++,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('重试'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('moli-loading-retry')));
    expect(retries, 1);
    await shot(tester, 'batch35-chapter-placeholder-error.png');
  });

  testWidgets('容器分发：点开立即进占位，解析后原位进阅读器', (tester) async {
    setView(tester);
    await seed('a', '茉莉与旧书页');
    await controller.reload();
    final book = controller.allItems.single.book;

    await tester.pumpWidget(
      app(ReaderContainer(book: book, repository: repo)),
    );
    await tester.pump();
    // 第一帧是占位或已进阅读器，绝不空白卡在上一页。
    final placeholder = find.byKey(
      const ValueKey('reader-container-loading'),
    );
    final reader = find.byType(ReaderScreen);
    expect(
      placeholder.evaluate().isNotEmpty || reader.evaluate().isNotEmpty,
      isTrue,
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(ReaderScreen), findsOneWidget);
  });
}
