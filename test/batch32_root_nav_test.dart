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
import 'package:moli_reader/features/library/library_screen.dart';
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

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 150));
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

  test('配置编解码容错：未知/重复丢弃、缺失补齐、我的设置不可隐藏', () {
    final decoded = RootNavConfig.decode(
      '{"order":["stats","mine","stats","bogus"],'
      '"hidden":["mine","settings","extensions"]}',
    );
    expect(decoded.order, [
      RootTab.stats,
      RootTab.mine,
      RootTab.extensions,
      RootTab.extensionsPlus,
      RootTab.settings,
    ]);
    // 扩展+旧存量默认关闭（batch184）。
    expect(decoded.hidden, {RootTab.extensions, RootTab.extensionsPlus});
    expect(decoded.visibleTabs, [
      RootTab.stats,
      RootTab.mine,
      RootTab.settings,
    ]);

    expect(RootNavConfig.decode(null), RootNavConfig.defaults);
    expect(RootNavConfig.decode('not json'), RootNavConfig.defaults);
    expect(
      RootNavConfig.defaults.setHidden(RootTab.mine, true),
      RootNavConfig.defaults,
    );
    expect(
      RootNavConfig.defaults.setHidden(RootTab.settings, true),
      RootNavConfig.defaults,
    );

    final roundTrip = RootNavConfig.decode(
      RootNavConfig.defaults
          .reorder(4, 0)
          .setHidden(RootTab.stats, true)
          .encode(),
    );
    expect(roundTrip.order.first, RootTab.settings);
    expect(roundTrip.hidden, {RootTab.stats, RootTab.extensionsPlus});
    expect(roundTrip.fallbackFor(RootTab.stats), RootTab.settings);
    expect(roundTrip.fallbackFor(RootTab.mine), RootTab.mine);
  });

  testWidgets('设置导航栏：开关隐藏、我的设置锁定、拖动排序并持久化', (tester) async {
    setView(tester);
    await tester.pumpWidget(app(SettingsScreen(repository: repo)));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('导航栏'), findsOneWidget);
    // 我的/设置不可关闭：没有开关、也没有锁图标；扩展/统计有开关。
    for (final id in ['mine', 'settings']) {
      expect(
        find.byKey(ValueKey('settings-nav-switch-$id')),
        findsNothing,
        reason: id,
      );
    }
    expect(find.byIcon(Icons.lock_outline_rounded), findsNothing);
    for (final id in ['extensions', 'stats']) {
      expect(
        find.byKey(ValueKey('settings-nav-switch-$id')),
        findsOneWidget,
        reason: id,
      );
    }
    await shot(tester, 'batch32-settings-nav.png');

    // 关闭统计 -> 配置与持久化同步。
    await tester.tap(find.byKey(const ValueKey('settings-nav-switch-stats')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(RootNav.config.value.hidden, {
      RootTab.stats,
      RootTab.extensionsPlus,
    });
    final stored = await repo.getSetting(RootNav.settingKey);
    expect(RootNavConfig.decode(stored).hidden, {
      RootTab.stats,
      RootTab.extensionsPlus,
    });

    // 拖设置手柄到最前 -> 顺序变更并持久化。
    final handle = find.descendant(
      of: find.byKey(const ValueKey('settings-nav-settings')),
      matching: find.byIcon(Icons.drag_handle_rounded),
    );
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 12; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    // 框架拖动落位动画逐帧推进后才提交顺序（同扩展页）。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(RootNav.config.value.order.first, RootTab.settings);
    final stored2 = await repo.getSetting(RootNav.settingKey);
    expect(RootNavConfig.decode(stored2).order.first, RootTab.settings);
    await shot(tester, 'batch32-settings-nav-reordered.png');
  });

  testWidgets('底栏按配置排序隐藏，隐藏当前页安全回退', (tester) async {
    setView(tester);
    await tester.pumpWidget(app(const LibraryScreen()));
    await tester.pump(const Duration(milliseconds: 300));

    // 默认四页签都在。
    for (final label in ['我的', '扩展', '统计', '设置']) {
      expect(
        find.byKey(ValueKey('moli-bottom-bar-item-$label')),
        findsOneWidget,
      );
    }

    // 切到统计，再从配置隐藏统计 -> 回退到第一个可见页（我的）。
    await tester.tap(find.byKey(const ValueKey('moli-bottom-bar-item-统计')));
    await tester.pump(const Duration(milliseconds: 400));
    RootNav.setConfig(RootNavConfig.defaults.setHidden(RootTab.stats, true));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('moli-bottom-bar-item-统计')), findsNothing);
    // 我的页签重新选中（accentSoft 胶囊由 selected 驱动，查语义）。
    final mineSemantics = tester.getSemantics(
      find.byKey(const ValueKey('moli-bottom-bar-item-我的')),
    );
    expect(mineSemantics.flagsCollection.isSelected, ui.Tristate.isTrue);

    // 重排：设置到最前、隐藏扩展 -> 底栏只剩设置/我的且设置在左。
    RootNav.setConfig(
      RootNavConfig.defaults
          .reorder(4, 0)
          .setHidden(RootTab.extensions, true)
          .setHidden(RootTab.stats, true),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('moli-bottom-bar-item-扩展')), findsNothing);
    final settingsX = tester
        .getTopLeft(find.byKey(const ValueKey('moli-bottom-bar-item-设置')))
        .dx;
    final mineX = tester
        .getTopLeft(find.byKey(const ValueKey('moli-bottom-bar-item-我的')))
        .dx;
    expect(settingsX, lessThan(mineX));
    await shot(tester, 'batch32-bottom-bar-custom.png');
  });
}
