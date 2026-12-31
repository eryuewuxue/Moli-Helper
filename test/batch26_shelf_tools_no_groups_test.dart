import 'dart:io';
import 'dart:ui' as ui;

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

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  testWidgets('我的工具含我的分组且旧分组记录清理', (tester) async {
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
    // 存量分组记录：加载书架偏好时应被清理，书不受影响。
    await repo.setSetting('shelf_groups_v1', '[{"id":"g1","name":"旧分组"}]');
    await repo.setSetting('shelf_book_groups_v1', '{"book1":"g1"}');
    await controller.reload();
    await tester.pump(const Duration(milliseconds: 50));
    expect(await repo.getSetting('shelf_groups_v1'), isNull);
    expect(await repo.getSetting('shelf_book_groups_v1'), isNull);
    // 旧备份里的分组键静默忽略，不进白名单。
    expect(isLegacySourceSettingKey('shelf_groups_v1'), isTrue);
    expect(isLegacySourceSettingKey('shelf_book_groups_v1'), isTrue);
    expect(backupSettingsWhitelist, isNot(contains('shelf_groups_v1')));

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot'), child: navigator),
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                const SizedBox(height: 60),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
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
                    child: const Text('打开我的工具'),
                  ),
                ),
                const Spacer(),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开我的工具'));
    await tester.pumpAndSettle();

    expect(find.text('我的工具'), findsOneWidget);
    expect(find.text('我的管理'), findsOneWidget);
    expect(find.text('我的布局'), findsOneWidget);
    expect(find.text('我的分组'), findsOneWidget);
    expect(find.textContaining('旧分组'), findsNothing);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch26-shelf-tools.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
