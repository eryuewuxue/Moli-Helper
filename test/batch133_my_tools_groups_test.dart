// batch133：我的工具/我的管理/我的布局/我的分组；我的管理可
// 批量移动分组，宝藏页按组筛选。batch135 起固定分类与自建
// 分组同一行（自建在后面），整行可拖动、每项可开关。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/backup.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/shelf_tools.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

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

  Future<void> seed(String id, String title, String format) async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: id,
            title: title,
            author: const Value('作者'),
            format: format,
            fileName: '$id.$format',
            addedAt: 1000,
          ),
        );
  }

  testWidgets('我的分组新建拖动开关，管理移动并筛选截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await seed('a', '玄幻小说', 'txt');
    await seed('b', '热血漫画', 'comic');
    await seed('c', '深夜音频', 'audio');
    await controller.reload();
    final favorite = controller.createGroup('最爱')!;
    final later = controller.createGroup('稍后看')!;
    controller.moveBooksToGroup(['a'], favorite.id);
    expect(controller.createGroup('最爱'), isNull);
    expect(backupSettingsWhitelist, contains('treasure_groups_v1'));
    expect(backupSettingsWhitelist, contains('treasure_book_groups_v1'));

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot133'), child: navigator),
          home: Scaffold(
            body: Builder(
              builder: (context) => Padding(
                padding: const EdgeInsets.fromLTRB(18, 80, 18, 0),
                child: Column(
                  children: [
                    ShelfControls(controller: controller),
                    const SizedBox(height: 40),
                    FilledButton(
                      onPressed: () => showShelfToolsSheet(
                        context: context,
                        controller: controller,
                        onDetail: (_) {},
                      ),
                      child: const Text('打开我的工具'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    // 固定分类与自建分组同一行：最爱在视频后面、同高，不另开一行。
    expect(find.text('全部分组 3'), findsNothing);
    expect(find.text('最爱 1'), findsOneWidget);
    final videoPill = find.byKey(const ValueKey('shelf-content-video'));
    final favoritePill = find.byKey(ValueKey('shelf-group-${favorite.id}'));
    expect(tester.getCenter(favoritePill).dy, tester.getCenter(videoPill).dy);
    expect(
      tester.getCenter(favoritePill).dx,
      greaterThan(tester.getCenter(videoPill).dx),
    );

    await tester.tap(find.text('打开我的工具'));
    await tester.pumpAndSettle();
    expect(find.text('我的工具'), findsOneWidget);
    expect(find.text('我的管理'), findsOneWidget);
    expect(find.text('我的布局'), findsOneWidget);
    expect(find.text('我的分组'), findsOneWidget);
    expect(find.text('书架工具'), findsNothing);

    await tester.tap(find.text('我的分组'));
    await tester.pumpAndSettle();
    expect(find.text('我的分组'), findsOneWidget);
    // 固定五项 + 自建两项，每项一个显示开关。
    expect(find.byType(Switch), findsNWidgets(7));
    expect(find.text('全部'), findsOneWidget);
    expect(find.text('小说'), findsOneWidget);

    // 新建分组。
    await tester.tap(find.byTooltip('新建分组'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('shelf-group-name-input')),
      '收藏夹',
    );
    await tester.tap(find.text('新建'));
    await tester.pumpAndSettle();
    expect(controller.groups.map((e) => e.name), ['最爱', '稍后看', '收藏夹']);

    // 拖动「稍后看」到第一位，顺序持久化。
    final handle = find.byKey(ValueKey('shelf-group-drag-${later.id}'));
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(0, -18));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(controller.groups.first.name, '稍后看');
    expect(await repo.getSetting('treasure_groups_v1'), contains('稍后看'));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot133')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch133-my-groups.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });

    // 返回后进我的管理，把漫画移动到收藏夹。
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开我的工具'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的管理'));
    await tester.pumpAndSettle();
    expect(find.text('我的管理'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shelf-manage-b')));
    await tester.pump();
    await tester.tap(find.text('移动分组'));
    await tester.pumpAndSettle();
    expect(find.text('移动分组'), findsNWidgets(2));
    await tester.tap(find.text('收藏夹'));
    await tester.pumpAndSettle();
    expect(controller.groupForBook('b')?.name, '收藏夹');
    expect(find.textContaining('收藏夹'), findsWidgets);

    // 回宝藏筛选行点收藏夹，只剩漫画。
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    final groupPill = find.byKey(
      ValueKey('shelf-group-${controller.groups.last.id}'),
    );
    await tester.scrollUntilVisible(
      groupPill,
      120,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('shelf-group-row')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(groupPill);
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.visibleItems.map((e) => e.book.id), ['b']);
    expect(tester.takeException(), isNull);
  });
}
