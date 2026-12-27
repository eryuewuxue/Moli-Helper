import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/sources/source_manage_screen.dart';
import 'package:moli_reader/features/sources/source_store.dart';

/// 书源管理页截图：412×915 Golden 画布（无状态栏/底部导航，
/// 一屏比真机多；截图字体缺字形会显方块，真机正常）。
/// 源带 weight 字段，验证管理页不再显示「权重 N」标签。
const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  testWidgets('source manage screenshot without weight tag', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    await tester.runAsync(() => BookSourceStore.instance.bind(repo));
    Map<String, dynamic> src(String name, String host, int weight) =>
        <String, dynamic>{
          'bookSourceName': name,
          'bookSourceUrl': 'https://$host',
          'enabled': true,
          'enabledExplore': true,
          'weight': weight,
          'searchUrl': 'https://$host/search?q={{key}}&page={{page}}',
          'exploreUrl': '分类::https://$host/list',
        };
    await tester.runAsync(
      () => BookSourceStore.instance.importText(
        jsonEncode([
          src('番茄小说', 'fq.example.com', 99),
          src('塔读小说', 'tadu.example.com', 50),
          src('得间小说', 'dejian.example.com', 0),
        ]),
      ),
    );
    expect(BookSourceStore.instance.all.first.weight, 99);

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: const RepaintBoundary(
          key: ValueKey('source-manage-shot'),
          child: BookSourceManageScreen(),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('权重'), findsNothing);
    expect(tester.takeException(), isNull);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('source-manage-shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/source-manage-no-weight.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
