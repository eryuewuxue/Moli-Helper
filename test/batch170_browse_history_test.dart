// batch170：浏览记录——所有浏览都记，包括未加入宝藏的
// 扩展预览；入口在「我的工具」，点回详情，长按删单条。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/browse_history.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/browse_history_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/shelf_tools.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

BrowseHistoryEntry _entry(
  String key,
  String title, {
  int lastAt = 1000,
  String? extensionId,
  String? type,
}) => BrowseHistoryEntry(
  key: key,
  title: title,
  author: '作者',
  lastAt: lastAt,
  type: type,
  extensionId: extensionId,
  sourceName: extensionId == null ? null : '番茄小说',
  itemJson: extensionId == null
      ? null
      : {'id': key.split(':').last, 'title': title, 'author': '作者'},
);

void main() {
  test('未入宝藏预览与本地书都记，重复浏览合并计数', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = BrowseHistoryStore(LibraryRepository(db));
    await store.record(
      _entry('ext:fanqie:1', '预览书', extensionId: 'fanqie', lastAt: 1000),
    );
    await store.record(_entry('local-1', '本地书', lastAt: 2000));
    // 详情→容器 60 秒内重复记录不重复计数。
    await store.record(
      _entry('ext:fanqie:1', '预览书', extensionId: 'fanqie', lastAt: 3000),
    );
    var entries = await store.list();
    expect(entries.length, 2);
    expect(entries.first.title, '预览书');
    expect(entries.first.count, 1);
    expect(entries.first.itemJson, isNotNull);
    // 隔天再看计数 +1。
    await store.record(
      _entry(
        'ext:fanqie:1',
        '预览书',
        extensionId: 'fanqie',
        lastAt: 3000 + 24 * 3600 * 1000,
      ),
    );
    entries = await store.list();
    expect(entries.first.count, 2);
    await store.remove('local-1');
    expect((await store.list()).length, 1);
    await store.clear();
    expect(await store.list(), isEmpty);
  });

  testWidgets('我的工具进浏览记录，未入宝藏也显示', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    final now = DateTime.now().millisecondsSinceEpoch;
    final store = BrowseHistoryStore(repo);
    await tester.runAsync(() async {
      await store.record(
        _entry('ext:fanqie:1', '我不是戏神', extensionId: 'fanqie', lastAt: now),
      );
      await repo.setSetting('ext_shelf:ext:fanqie:1', '0');
      await store.record(
        _entry(
          'ext:comic:2',
          '某漫画',
          extensionId: 'comic',
          type: 'comic',
          lastAt: now - 1000,
        ),
      );
      await repo.setSetting('ext_shelf:ext:comic:2', '1');
      await store.record(_entry('local-1', '本地小说', lastAt: now - 2000));
      await controller.reload();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot170'), child: navigator),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showShelfToolsSheet(
                  context: context,
                  controller: controller,
                  onDetail: (_) {},
                ),
                child: const Text('打开我的工具'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开我的工具'));
    await tester.pumpAndSettle();
    expect(find.text('浏览记录'), findsOneWidget);
    await tester.tap(find.text('浏览记录'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();

    expect(find.byType(BrowseHistoryPage), findsOneWidget);
    expect(find.byKey(const ValueKey('browse-history-ext:fanqie:1')), findsOneWidget);
    expect(find.textContaining('未加入宝藏'), findsOneWidget);
    expect(find.textContaining('· 在宝藏'), findsNWidgets(2));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot170')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch170-browse-history.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 长按删单条。
    await tester.longPress(find.byKey(const ValueKey('browse-history-local-1')));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('browse-history-local-1')), findsNothing);
    expect((await tester.runAsync(() => store.list()))!.length, 2);
  });
}
