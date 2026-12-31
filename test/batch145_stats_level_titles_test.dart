// batch145: stats level titles are media-neutral (novel/comic/audio/
// video share one ladder) instead of novel-only names like 初读者/藏书家.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/data/reading_stats.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/stats_screen.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  test('八档等级名四类通用，边界不变', () {
    expect(statsLevelTitle(1), '初探者');
    expect(statsLevelTitle(9), '初探者');
    expect(statsLevelTitle(10), '漫游者');
    expect(statsLevelTitle(29), '漫游者');
    expect(statsLevelTitle(30), '沉浸者');
    expect(statsLevelTitle(49), '沉浸者');
    expect(statsLevelTitle(50), '收藏家');
    expect(statsLevelTitle(99), '收藏家');
    expect(statsLevelTitle(100), '博览家');
    expect(statsLevelTitle(299), '博览家');
    expect(statsLevelTitle(300), '巡游者');
    expect(statsLevelTitle(599), '巡游者');
    expect(statsLevelTitle(600), '星海行者');
    expect(statsLevelTitle(999), '星海行者');
    expect(statsLevelTitle(1000), '万象宗师');
    // No novel-only wording left in any band.
    for (final level in [1, 10, 30, 50, 100, 300, 600, 1000]) {
      expect(statsLevelTitle(level), isNot(contains('书')));
      expect(statsLevelTitle(level), isNot(contains('读')));
      expect(statsLevelTitle(level), isNot(contains('阅')));
    }
  });

  testWidgets('统计页等级卡显示新等级名并截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: ExtensionStore(repo)),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) => RepaintBoundary(
            key: const ValueKey('batch145-stats'),
            child: navigator,
          ),
          home: StatsScreen(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('我的统计'), findsOneWidget);
    expect(find.text('Lv.1 · 初探者'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('batch145-stats')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch145-stats-level-title.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
