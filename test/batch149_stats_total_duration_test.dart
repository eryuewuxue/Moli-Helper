// batch149：累计浏览长时长完整显示不省略。
// 旧实现左侧 Flexible+ellipsis 只占半行，时长一长就变省略号；
// 现左侧拿剩余宽度等比缩小，右侧距下一级自然宽占位。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/stats_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });
  tearDown(() => db.close());

  testWidgets('累计浏览 5993小时59分钟完整显示无省略号，截图', (tester) async {
    // 接近满级（Lv.999）的真实长时长，右侧同时有距下一级。
    await repo.setSetting('stats_total_seconds', '${5993 * 3600 + 59 * 60}');
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot149'),
          child: StatsScreen(repository: repo),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final total = find.text('累计浏览 5993小时59分钟');
    expect(total, findsOneWidget);
    final widget = tester.widget<Text>(total);
    expect(widget.overflow, isNot(TextOverflow.ellipsis));
    expect(widget.softWrap, isFalse);
    // 等比缩小容器在卡片内，不溢出屏幕宽。
    final fitted = find.ancestor(of: total, matching: find.byType(FittedBox));
    expect(fitted, findsOneWidget);
    expect(tester.getSize(fitted).width, lessThanOrEqualTo(412));
    expect(find.text('距下一级 1分钟'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot149')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch149-stats-total-duration.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
