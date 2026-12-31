// batch161：「我的工具」抽屉里「我的布局」放到「我的分组」
// 下面——顺序改为我的管理 / 我的分组 / 我的布局。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/shelf_tools.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  testWidgets('我的布局在我的分组下面', (tester) async {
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
    await controller.reload();

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot'), child: navigator),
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

    expect(find.text('我的工具'), findsOneWidget);
    final manageY = tester.getCenter(find.text('我的管理')).dy;
    final groupsY = tester.getCenter(find.text('我的分组')).dy;
    final layoutY = tester.getCenter(find.text('我的布局')).dy;
    expect(manageY, lessThan(groupsY));
    expect(groupsY, lessThan(layoutY));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch161-my-tools-layout-below-groups.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 点「我的布局」仍进布局抽屉，功能不受换位影响。
    await tester.tap(find.text('我的布局'));
    await tester.pumpAndSettle();
    expect(find.text('我的布局'), findsWidgets);
  });
}
