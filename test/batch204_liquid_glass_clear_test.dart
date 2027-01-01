// batch204：液态玻璃通透灵动重做 + 闪烁修复 + 统计页补玻璃
// + 设置导航栏拖动底部框去除。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/liquid_glass.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/core/moli_date.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/root_nav.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/library/stats_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_bottom_bar.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String file) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot204')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$file').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void _view(WidgetTester tester) {
  tester.view.physicalSize = const Size(412 * 2, 915 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
}

Widget _wrap(Widget home) => MaterialApp(
  theme: MoliTheme.light(glass: MoliLiquidGlass.config.value),
  builder: (context, child) =>
      RepaintBoundary(key: const ValueKey('shot204'), child: child),
  home: home,
);

void main() {
  tearDown(() => MoliLiquidGlass.setConfig(const MoliGlassConfig()));

  test('更通透：默认强度下各档 alpha 明显低于 batch202', () {
    const glass = MoliGlassTheme(
      config: MoliGlassConfig(enabled: true),
      brightness: Brightness.light,
    );
    expect(glass.alphaFor(MoliGlassStrength.control), lessThan(0.32));
    expect(glass.alphaFor(MoliGlassStrength.floating), lessThan(0.40));
    expect(glass.alphaFor(MoliGlassStrength.overlay), lessThan(0.72));
  });

  testWidgets('点击不闪：按压不重建 BackdropFilter、滤镜对象不变', (tester) async {
    _view(tester);
    MoliLiquidGlass.setConfig(const MoliGlassConfig(enabled: true));
    await tester.pumpWidget(
      _wrap(
        const Scaffold(
          body: Center(
            child: MoliGlassSurface(
              interactive: true,
              fallbackColor: Colors.white,
              child: SizedBox(width: 160, height: 56, child: Text('按钮')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final before = tester.widget<BackdropFilter>(find.byType(BackdropFilter));
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('按钮')),
    );
    await tester.pump(const Duration(milliseconds: 120));
    final during = tester.widget<BackdropFilter>(find.byType(BackdropFilter));
    expect(identical(before.filter, during.filter), isTrue);
    await gesture.up();
    await tester.pumpAndSettle();
    final after = tester.widget<BackdropFilter>(find.byType(BackdropFilter));
    expect(identical(before.filter, after.filter), isTrue);
  });

  testWidgets('换页不闪：转场中不挂 BackdropFilter，落定后才挂', (tester) async {
    _view(tester);
    MoliLiquidGlass.setConfig(const MoliGlassConfig(enabled: true));
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const Scaffold(
                      body: Center(
                        child: MoliGlassSurface(
                          fallbackColor: Colors.white,
                          child: SizedBox(
                            width: 160,
                            height: 56,
                            child: Text('新页'),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                child: const Text('去新页'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('去新页'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('新页', skipOffstage: false), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('统计页开/关对比截图，卡片与页签上玻璃', (tester) async {
    _view(tester);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final today = DateTime.now();
    await repo.setSetting(statsDayKey(today), '${42 * 60}');
    await repo.setSetting('stats_total_seconds', '${600 * 60}');

    MoliLiquidGlass.setConfig(const MoliGlassConfig(enabled: true));
    await tester.pumpWidget(_wrap(StatsScreen(repository: repo)));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('我的统计'), findsOneWidget);
    expect(find.byType(MoliGlassSurface), findsWidgets);
    await _shot(tester, 'batch204-glass-stats-on.png');

    MoliLiquidGlass.setConfig(const MoliGlassConfig());
    await tester.pumpWidget(_wrap(StatsScreen(repository: repo)));
    await tester.pump(const Duration(milliseconds: 400));
    await _shot(tester, 'batch204-glass-stats-off.png');
  });

  testWidgets('设置导航栏拖动无底部框截图，拖动排序不变', (tester) async {
    _view(tester);
    RootNav.setConfig(RootNavConfig.defaults);
    addTearDown(() => RootNav.setConfig(RootNavConfig.defaults));
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    MoliLiquidGlass.setConfig(const MoliGlassConfig(enabled: true));
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: _wrap(SettingsScreen(repository: repo)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.scrollUntilVisible(
      find.text('导航栏'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 300));
    for (final tab in RootTab.values) {
      expect(
        find.byKey(ValueKey('settings-nav-drag-${tab.id}')),
        findsOneWidget,
      );
    }
    expect(tester.getSize(find.byType(ReorderableListView)).height, 320);
    await _shot(tester, 'batch204-settings-nav-drag.png');
  });

  testWidgets('底栏扩展/扩展+图标对比截图（拼图内加号，无闪电）', (tester) async {
    _view(tester);
    MoliLiquidGlass.setConfig(const MoliGlassConfig(enabled: true));
    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: const Center(child: Text('扩展+')),
          bottomNavigationBar: MoliBottomBar(
            items: [
              MoliBottomBarItem(
                icon: Icons.extension_outlined,
                label: '扩展',
                onTap: () {},
              ),
              MoliBottomBarItem(
                icon: Icons.extension_rounded,
                label: '扩展+',
                selected: true,
                plusBadge: true,
                onTap: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byIcon(Icons.add_rounded), findsOneWidget);
    expect(find.byIcon(Icons.bolt_rounded), findsNothing);
    await _shot(tester, 'batch204-bottom-bar-plus-icon.png');
  });
}
