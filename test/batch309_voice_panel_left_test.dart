// batch309：配置面板音色整行靠左与标题左对齐，不挤中间窄列。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/tts_rule.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('batch309 Edge 配置面板音色靠左整行', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot309'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: TtsRulesPage(repository: repo),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('tts-rule-edge-tts')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final title = tester.getRect(
      find.byKey(const ValueKey('tts-rule-config-title')),
    );
    final v1 = tester.getRect(
      find.byKey(const ValueKey('tts-rule-voice-zh-CN-XiaoxiaoNeural')),
    );
    final v2 = tester.getRect(
      find.byKey(const ValueKey('tts-rule-voice-zh-CN-XiaoyiNeural')),
    );
    // 卡片边距 10 + 面板内边距 20，标题与左列音色同左缘 30；
    // batch310 配置面板两个一行等宽：(352-12)/2=170，
    // 晓晓/晓伊同行，右列左缘 30+170+12=212。
    expect(title.left, closeTo(30, 1));
    expect(v1.left, closeTo(title.left, 1));
    expect(v1.width, closeTo(170, 1));
    expect(v2.width, closeTo(v1.width, 1));
    expect(v2.left, closeTo(212, 1));
    expect(v2.top, closeTo(v1.top, 1));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot309')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const dir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(dir).create(recursive: true);
      await File('$dir/batch309-edge-voice-panel-left.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await db.close();
  });
}
