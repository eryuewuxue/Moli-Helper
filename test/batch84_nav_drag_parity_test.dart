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

  testWidgets('导航栏拖动同扩展页：框架拖动、代理、手柄、让位落位', (tester) async {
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

    // 与扩展页同为框架 Reorderable 拖动（扩展页 Sliver 版）。
    expect(find.byType(ReorderableListView), findsOneWidget);
    expect(find.byType(ReorderableDragStartListener), findsNWidgets(4));

    final settingsRow = find.byKey(const ValueKey('settings-nav-settings'));
    final extensionsRow = find.byKey(const ValueKey('settings-nav-extensions'));
    final handle = find.byKey(const ValueKey('settings-nav-drag-settings'));
    // 手柄内边距与扩展页一致（横 6 纵 10）。
    final handlePadding = tester.widget<Padding>(handle);
    expect(
      handlePadding.padding,
      const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
    );

    final startDy = tester.getTopLeft(settingsRow).dy;
    final extensionsStartDy = tester.getTopLeft(extensionsRow).dy;
    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    final scrollBefore = scrollable.position.pixels;

    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 50));

    // 小移：拖起行跟随手指（代理在 Overlay 中）。
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump();
    final proxyMaterials = find
        .byType(Material)
        .evaluate()
        .map((e) => e.widget as Material)
        .where((m) => m.elevation == 6)
        .toList();
    expect(proxyMaterials, isNotEmpty, reason: '拖起代理应为 elevation 6，同扩展页');
    expect(RootNav.config.value.order.last, RootTab.settings);

    // 继续上拖：其它行让位一格（框架 250ms 让位动画）。
    await gesture.moveBy(const Offset(0, -70));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final yieldedDy = tester.getTopLeft(extensionsRow).dy;
    expect(
      yieldedDy - extensionsStartDy,
      inInclusiveRange(58, 70),
      reason: '其它行应让位一格',
    );
    // 页面本身不滚动（手柄按下锁滚动）。
    expect(scrollable.position.pixels, scrollBefore);

    // 拖动中截图。
    await tester.pump(const Duration(milliseconds: 150));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch84-nav-drag-parity.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 松手落位并持久化，行回到列表位置。
    await gesture.up();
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
    expect(tester.getTopLeft(settingsRow).dy, lessThan(startDy));

    // 开关仍可用：隐藏扩展。
    await tester.tap(
      find.byKey(const ValueKey('settings-nav-switch-extensions')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(RootNav.config.value.isVisible(RootTab.extensions), isFalse);
  });
}
