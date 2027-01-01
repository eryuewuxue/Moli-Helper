// batch215：统计页固定内容不再闪一下像加载。
// 根因：首次进入 inactive 不加载，进页才跑聚合查询、骨架占位
// 先闪；之后每次进页/恢复都无条件 setState 换新快照整页重绘。
// 修复：inactive 延迟预载、进程内缓存先行首帧、进页静默核对、
// 数据未变零重绘、数据变了单次换入、全程无加载圈。
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/moli_date.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/data/reading_stats.dart';
import 'package:moli_reader/features/library/stats_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

class _GatedRepo extends LibraryRepository {
  _GatedRepo(super.db);
  int statsLoads = 0;
  Completer<void>? gate;

  @override
  Future<ReadingStatsSnapshot> readingStats() async {
    statsLoads++;
    final g = gate;
    if (g != null) await g.future;
    return super.readingStats();
  }
}

void main() {
  testWidgets('预载+缓存先行：进页首帧即内容，静默核对不闪，变了才换', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = _GatedRepo(db);
    await repo.setSetting('stats_total_seconds', '3600');
    await repo.setSetting(statsDayKey(DateTime.now()), '3600');

    Widget page(bool active) => MaterialApp(
      theme: MoliTheme.light(),
      home: RepaintBoundary(
        key: const ValueKey('shot215-stats'),
        child: StatsScreen(repository: repo, active: active),
      ),
    );

    // 冷启动 inactive：延迟预载后（未进页）内容已就绪。
    await tester.pumpWidget(page(false));
    expect(find.text('累计浏览 1小时'), findsNothing);
    // 预载延迟 700ms（避开书架首帧）；pumpAndSettle 不推进 Timer。
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    expect(repo.statsLoads, 1, reason: 'inactive 只预载一次');
    expect(find.text('累计浏览 1小时'), findsOneWidget);

    // 进页：查询被闸住时首帧仍是缓存内容，无占位无加载圈。
    repo.gate = Completer<void>();
    await tester.pumpWidget(page(true));
    await tester.pump();
    expect(find.text('累计浏览 1小时'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    repo.gate!.complete();
    repo.gate = null;
    await tester.pumpAndSettle();
    expect(repo.statsLoads, 2, reason: '进页只做一次静默核对');
    expect(find.text('累计浏览 1小时'), findsOneWidget);

    // 切走再回来（数据未变）：首帧内容，不重闪。
    await tester.pumpWidget(page(false));
    await tester.pump();
    repo.gate = Completer<void>();
    await tester.pumpWidget(page(true));
    await tester.pump();
    expect(find.text('累计浏览 1小时'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    repo.gate!.complete();
    repo.gate = null;
    await tester.pumpAndSettle();

    // 阅读后数据变了：进页先画旧缓存，核对完成单次换成新数。
    await repo.setSetting('stats_total_seconds', '7200');
    await tester.pumpWidget(page(false));
    await tester.pump();
    repo.gate = Completer<void>();
    await tester.pumpWidget(page(true));
    await tester.pump();
    expect(find.text('累计浏览 1小时'), findsOneWidget, reason: '缓存先行');
    repo.gate!.complete();
    repo.gate = null;
    await tester.pumpAndSettle();
    expect(find.text('累计浏览 2小时'), findsOneWidget);

    // State 重建（同 repository）：缓存种子首帧即内容。
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
    repo.gate = Completer<void>();
    await tester.pumpWidget(page(true));
    await tester.pump();
    expect(find.text('累计浏览 2小时'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    repo.gate!.complete();
    repo.gate = null;
    await tester.pumpAndSettle();

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot215-stats')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch215-stats.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
