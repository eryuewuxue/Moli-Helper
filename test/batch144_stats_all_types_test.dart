// batch144：我的统计改版——不只统计加入宝藏的（预览记录也算），
// 累计阅读卡删除、累计浏览移到等级卡进度条处，新增追完漫画 /
// 听完音频 / 看完视频（单位：部），时长页固定分类
// 全部/小说/漫画/音频/视频，足迹改「查看某一天的浏览时长」。
// 漫画/音频/视频容器开始记浏览时长（StatsTimeBanker）。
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
import 'package:moli_reader/features/reader/stats_banking.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });
  tearDown(() => db.close());

  Future<void> addBook(
    String id,
    String title,
    String format, {
    bool finished = false,
    int seconds = 0,
  }) async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: id,
            title: title,
            format: format,
            fileName: '$id.$format',
            addedAt: 1000,
          ),
        );
    if (finished) {
      await repo.saveProgress(
        bookId: id,
        chapterIndex: 9,
        blockIndex: 0,
        charOffset: 0,
        percent: 1,
        finished: true,
      );
    }
    if (seconds > 0) {
      await repo.setSetting(statsBookSecondsKey(id), '$seconds');
    }
  }

  Future<void> seedAllTypes() async {
    await repo.setSetting(statsDayKey(DateTime.now()), '${42 * 60}');
    await repo.setSetting('stats_total_seconds', '${600 * 60}');
    await addBook('novel1', '小说甲', 'txt', finished: true, seconds: 3600);
    // 扩展预览漫画（未入宝藏）：ext_type 定型 + onShelf=false。
    await addBook('ext:c1', '漫画乙', 'extension', finished: true, seconds: 1800);
    await repo.setSetting('ext_type:ext:c1', 'comic');
    await repo.setSetting('ext_shelf:ext:c1', '0');
    await addBook('audio1', '音频丙', 'audio', finished: true, seconds: 2700);
    await addBook('video1', '视频丁', 'video', seconds: 900);
    // 已移除的追完漫画只剩计数器：仍计数。
    await repo.setSetting('stats_finished_comics', '2');
    await repo.setSetting('stats_finished_videos', '1');
  }

  test('快照：四类完成数、预览计入、计数器与进度取大', () async {
    await seedAllTypes();
    final snapshot = await repo.readingStats();
    expect(snapshot.finishedBooks, 1);
    // 进度里 1 部 + 计数器 2 部取大。
    expect(snapshot.finishedComics, 2);
    expect(snapshot.finishedAudios, 1);
    expect(snapshot.finishedVideos, 1);
    expect(snapshot.books['ext:c1']?.type, 'comic');
    expect(snapshot.books.length, 4);
    expect(snapshot.finishedForType('audio'), 1);
  });

  test('记账：播放段落落盘到日/累计/单本，暂停不计', () async {
    await addBook('video1', '视频丁', 'video');
    var now = DateTime(2026, 12, 31, 23, 59, 30);
    final banker = StatsTimeBanker(now: () => now);
    banker.bind(repo, 'video1');
    banker.setCounting(true);
    now = now.add(const Duration(seconds: 90));
    banker.setCounting(false);
    // 暂停期间不计。
    now = now.add(const Duration(minutes: 10));
    banker.setCounting(true);
    now = now.add(const Duration(seconds: 30));
    banker.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final snapshot = await repo.readingStats();
    // 跨午夜：12-31 记 30 秒，01-01 记 60+30 秒。
    expect(snapshot.byDay[DateTime(2026, 12, 31)], 30);
    expect(snapshot.byDay[DateTime(2027, 1, 1)], 90);
    expect(snapshot.totalSeconds, 120);
    expect(snapshot.byBook['video1'], 120);
  });

  testWidgets('概览六卡+等级卡累计浏览，时长分类过滤，足迹文案，截图', (tester) async {
    await seedAllTypes();
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot144'),
          child: StatsScreen(repository: repo),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 等级卡进度条处：累计浏览；概览不再有累计阅读卡。
    expect(find.text('累计浏览 10小时'), findsOneWidget);
    expect(find.text('累计阅读'), findsNothing);
    expect(find.text('读完书籍'), findsOneWidget);
    expect(find.text('1 本'), findsOneWidget);
    expect(find.text('追完漫画'), findsOneWidget);
    expect(find.text('2 部'), findsOneWidget);
    expect(find.text('听完音频'), findsOneWidget);
    expect(find.text('看完视频'), findsOneWidget);
    expect(find.text('1 部'), findsWidgets);

    Future<void> shot(String name) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot144')),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(_outDir).create(recursive: true);
        await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    await shot('batch144-stats-overview.png');

    // 时长页：固定分类行，全部含预览漫画，点漫画只剩漫画。
    await tester.tap(find.text('时长'));
    await tester.pump();
    for (final label in ['全部', '小说', '漫画', '音频', '视频']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('小说甲'), findsWidgets);
    expect(find.text('漫画乙'), findsWidgets);
    expect(find.text('音频丙'), findsWidgets);
    expect(find.text('视频丁'), findsWidgets);
    await shot('batch144-stats-duration.png');
    await tester.tap(find.byKey(const ValueKey('stats-duration-comic')));
    await tester.pump();
    expect(find.text('漫画乙'), findsWidgets);
    expect(find.text('小说甲'), findsNothing);
    expect(find.text('音频丙'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('stats-duration-video')));
    await tester.pump();
    expect(find.text('视频丁'), findsWidgets);
    expect(find.text('漫画乙'), findsNothing);

    // 足迹文案。
    await tester.tap(find.text('足迹'));
    await tester.pump();
    expect(find.text('点按格子，查看某一天的浏览时长'), findsOneWidget);
  });
}
