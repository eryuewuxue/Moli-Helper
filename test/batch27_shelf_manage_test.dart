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
import 'package:moli_reader/features/library/shelf_tools.dart';
import 'package:moli_reader/import/import_service.dart';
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

  Future<void> seed(
    String id,
    String title, {
    String format = 'txt',
    double? percent,
    int addedAt = 1000,
  }) async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: id,
            title: title,
            author: const Value('沈知白'),
            format: format,
            fileName: '$id.$format',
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
              title: '第${i + 1}章',
              blocksJson: '[{"t":"正文"}]',
              wordCount: const Value(100),
            ),
          );
    }
    if (percent != null) {
      await repo.saveProgress(
        bookId: id,
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 0,
        percent: percent,
        finished: false,
      );
    }
  }

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 120));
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

  void setView(WidgetTester tester) {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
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

  testWidgets('管理页多选/全选/清缓存保留进度/批量删除', (tester) async {
    setView(tester);
    await seed('a', '茉莉与旧书页', percent: 0.42);
    await seed('b', '扩展里的长安', format: 'extension', percent: 0.6);
    await seed('c', '山外山', addedAt: 2000);
    await controller.reload();

    await tester.pumpWidget(
      app(ShelfManagePage(controller: controller, onDetail: (_) {})),
    );
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('我的管理'), findsOneWidget);
    expect(find.text('共 3 本，点按选择'), findsOneWidget);
    await shot(tester, 'batch27-shelf-manage.png');

    // 单选扩展书 -> 清理缓存，进度保留、正文清掉。
    await tester.tap(find.byKey(const ValueKey('shelf-manage-b')));
    await tester.pump();
    expect(find.text('已选 1 / 3 本'), findsOneWidget);
    await shot(tester, 'batch27-shelf-manage-selected.png');
    await tester.tap(find.text('清理缓存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('清理所选 1 本扩展书的正文缓存'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '清理'));
    await tester.pump(const Duration(milliseconds: 300));
    final chapters = await (db.select(
      db.chapters,
    )..where((t) => t.bookId.equals('b'))).get();
    expect(chapters.every((c) => c.blocksJson.isEmpty), isTrue);
    final itemB = controller.allItems.firstWhere((e) => e.book.id == 'b');
    expect(itemB.fraction, closeTo(0.6, 0.01));

    // 全选 -> 删除二次确认 -> 全删。
    await tester.tap(find.text('全选'));
    await tester.pump();
    expect(find.text('已选 3 / 3 本'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.textContaining('删除所选 3 本书'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.allItems, isEmpty);
  });

  testWidgets('布局页五档排列+排序+书名作者开关，筛选行无排序', (tester) async {
    setView(tester);
    await seed('a', '茉莉与旧书页', percent: 0.42);
    await controller.reload();
    expect(controller.sort, ShelfSort.recent);

    await tester.pumpWidget(
      app(
        Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                const SizedBox(height: 80),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: ShelfControls(controller: controller),
                ),
                const Spacer(),
                Center(
                  child: FilledButton(
                    onPressed: () => showShelfToolsSheet(
                      context: context,
                      controller: controller,
                      onDetail: (_) {},
                    ),
                    child: const Text('打开工具'),
                  ),
                ),
                const SizedBox(height: 120),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('最近阅读'), findsNothing);
    await tester.tap(find.text('打开工具'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的布局'));
    await tester.pumpAndSettle();
    for (final label in ['二列网格', '三列网格', '四列网格', '宽松列表', '紧凑列表']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('排序方式'), findsOneWidget);
    expect(find.text('显示书名'), findsOneWidget);
    expect(find.text('显示作者'), findsOneWidget);
    for (final name in ['large', 'grid', 'compact', 'list', 'compactList']) {
      expect(find.byKey(ValueKey('shelf-layout-$name')), findsOneWidget);
    }
    // 五档色块等宽等高，排序色块等宽等高。
    final layoutSizes = [
      for (final name in ['large', 'grid', 'compact', 'list', 'compactList'])
        tester.getSize(find.byKey(ValueKey('shelf-layout-$name'))),
    ];
    for (final size in layoutSizes) {
      expect(size.width, closeTo(layoutSizes.first.width, 0.01));
      expect(size.height, closeTo(layoutSizes.first.height, 0.01));
    }
    final sortSizes = [
      for (final name in ['recent', 'title', 'imported', 'progress'])
        tester.getSize(find.byKey(ValueKey('shelf-sort-$name'))),
    ];
    for (final size in sortSizes) {
      expect(size.width, closeTo(sortSizes.first.width, 0.01));
      expect(size.height, closeTo(sortSizes.first.height, 0.01));
    }
    await shot(tester, 'batch31-shelf-layout-names.png');

    await tester.tap(find.text('四列网格'));
    await tester.pump();
    expect(controller.layout, ShelfLayout.compact);
    await tester.tap(find.byKey(const ValueKey('shelf-sort-title')));
    await tester.pump();
    expect(controller.sort, ShelfSort.title);
    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    expect(controller.showTitle, isFalse);
    expect(await repo.getSetting('shelf_show_title_v1'), 'false');
  });

  testWidgets('书架开关效果：隐藏书名作者、进度条贴封面下', (tester) async {
    setView(tester);
    await seed('a', '茉莉与旧书页', percent: 0.42);
    await seed('b', '山外山', percent: 0.2, addedAt: 2000);
    await seed('c', '长安夜话', addedAt: 3000);
    await controller.reload();
    controller.setShowTitle(false);
    controller.setShowAuthor(false);

    await tester.pumpWidget(app(const LibraryScreen()));
    await tester.pump(const Duration(milliseconds: 400));
    // 网格卡不显示书名（长安夜话非继续阅读书）；作者行同隐。
    expect(find.text('长安夜话'), findsOneWidget); // 仅封面内书名
    await shot(tester, 'batch27-shelf-hide-title-author.png');

    controller.setShowTitle(true);
    controller.setShowAuthor(true);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('长安夜话'), findsNWidgets(2)); // 封面+卡片书名
    // 进度条在书名上方。
    final bar = tester.getRect(find.byType(LinearProgressIndicator).first);
    final title = tester.getRect(find.text('长安夜话').last);
    expect(bar.bottom, lessThanOrEqualTo(title.top + 1));
    await shot(tester, 'batch27-shelf-progress-up.png');
  });
}
