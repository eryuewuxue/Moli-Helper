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
import 'package:moli_reader/features/library/root_nav.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  setUp(() {
    RootNav.setConfig(RootNavConfig.defaults);
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
  });

  tearDown(() async {
    RootNav.setConfig(RootNavConfig.defaults);
    controller.dispose();
    await db.close();
  });

  testWidgets('导航栏拖动：行跟随手指、其它行让位、松手落位', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot'), child: navigator),
          home: SettingsScreen(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    final settingsRow = find.byKey(const ValueKey('settings-nav-settings'));
    final extensionsRow = find.byKey(const ValueKey('settings-nav-extensions'));
    final handle = find.descendant(
      of: settingsRow,
      matching: find.byIcon(Icons.drag_handle_rounded),
    );
    final startDy = tester.getTopLeft(settingsRow).dy;
    final extensionsStartDy = tester.getTopLeft(extensionsRow).dy;

    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 50));

    // Small move (< half a row): the row itself follows the finger
    // 1:1 instead of staying put until a swap threshold.
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump();
    final followedDy = tester.getTopLeft(settingsRow).dy;
    expect(
      startDy - followedDy,
      inInclusiveRange(28, 32),
      reason: '拖动行应跟随手指移动约 30dp',
    );
    // Order not committed mid-drag.
    expect(RootNav.config.value.order.last, RootTab.settings);

    // Drag further up: target slot opens, the extensions row yields
    // one slot down with animation while the finger is still down.
    await gesture.moveBy(const Offset(0, -70));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final yieldedDy = tester.getTopLeft(extensionsRow).dy;
    expect(
      yieldedDy - extensionsStartDy,
      inInclusiveRange(60, 70),
      reason: '其它行应让位一格',
    );

    // Screenshot mid-drag: lifted row between slots.
    await tester.pump(const Duration(milliseconds: 150));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch33-nav-drag-follow.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // Release: settles into slot 1 and commits + persists.
    await gesture.up();
    // 框架拖动落位动画逐帧推进后才提交顺序（同扩展页）。
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(RootNav.config.value.order, [
      RootTab.mine,
      RootTab.settings,
      RootTab.extensions,
      RootTab.stats,
    ]);
    final stored = await repo.getSetting(RootNav.settingKey);
    expect(RootNavConfig.decode(stored).order[1], RootTab.settings);
  });
}
