// batch154：设置 · 导航栏删小字说明——此前卡片顶部有一行
// 「拖动手柄排序，关闭后底栏不显示；「我的」「设置」不可关闭。」
// 小字，现整行删除，只留四行本身（图标+名字+开关/拖柄）。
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

  testWidgets('导航栏无小字说明，四行与开关拖柄照常', (tester) async {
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

    // 小字说明整行不在了。
    expect(find.textContaining('拖动手柄排序'), findsNothing);
    expect(find.textContaining('关闭后底栏不显示'), findsNothing);
    expect(find.textContaining('不可关闭'), findsNothing);

    // 导航栏组与四行都在，开关/拖柄不受影响。
    expect(find.text('导航栏'), findsOneWidget);
    for (final tab in RootTab.values) {
      expect(find.byKey(ValueKey('settings-nav-${tab.id}')), findsOneWidget);
      expect(
        find.byKey(ValueKey('settings-nav-drag-${tab.id}')),
        findsOneWidget,
      );
    }
    expect(
      find.byKey(const ValueKey('settings-nav-switch-extensions')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('settings-nav-switch-stats')),
      findsOneWidget,
    );
    // 「我的」「设置」仍无开关。
    expect(
      find.byKey(const ValueKey('settings-nav-switch-mine')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('settings-nav-switch-settings')),
      findsNothing,
    );

    // 第一行紧贴卡片顶部（只剩 sm 间距），没有小字占的高。
    final listTop = tester.getTopLeft(find.byType(ReorderableListView)).dy;
    final firstRowTop = tester
        .getTopLeft(find.byKey(const ValueKey('settings-nav-mine')))
        .dy;
    expect(firstRowTop - listTop, lessThan(1));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch154-settings-nav-no-hint.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
