// 1.0.16 阅读统计独立页： pure aggregation (streaks across
// month/year, today-blank, illegal entries, 30-day window,
// 26-week alignment, chart scale tiers), the repository's one
// prefix query + counts, the page's empty/error/loading states,
// and the three-root shell （书架/统计/设置） incl. 320dp at 2x font.
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/duration_format.dart';
import 'package:moli_reader/core/moli_date.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/data/reading_stats.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/library/stats_profile.dart';
import 'package:moli_reader/features/library/stats_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';
import 'package:provider/provider.dart';

Map<DateTime, int> _days(Map<String, int> entries) => {
  for (final entry in entries.entries) DateTime.parse(entry.key): entry.value,
};

void main() {
  group('纯函数：连续天数', () {
    test('跨月跨年不断连', () {
      final byDay = _days({
        '2026-12-30': 600,
        '2026-12-31': 600,
        '2027-01-01': 600,
      });
      expect(statsCurrentStreak(byDay, DateTime(2027, 1, 1)), 3);
      expect(statsLongestStreak(byDay), 3);
    });

    test('今日未读不断连，从昨日倒推；昨日也未读则为 0', () {
      final byDay = _days({'2026-12-21': 600, '2026-12-22': 600});
      expect(statsCurrentStreak(byDay, DateTime(2026, 12, 23)), 2);
      expect(statsCurrentStreak(byDay, DateTime(2026, 12, 24)), 0);
      expect(statsCurrentStreak(const {}, DateTime(2026, 12, 23)), 0);
    });

    test('最长连续取历史最长一段，缺口断开', () {
      final byDay = _days({
        '2026-11-01': 60,
        '2026-11-02': 60,
        '2026-11-03': 60,
        '2026-11-05': 60,
        '2026-11-06': 60,
      });
      expect(statsLongestStreak(byDay), 3);
      expect(statsReadingDayCount(byDay), 5);
      expect(statsEarliestDay(byDay), DateTime(2026, 11, 1));
    });

    test('最佳单日取最大，并列取最早', () {
      final byDay = _days({
        '2026-12-03': 3600,
        '2026-12-01': 3600,
        '2026-12-02': 1800,
      });
      final best = statsBestDay(byDay)!;
      expect(best.day, DateTime(2026, 12, 1));
      expect(best.seconds, 3600);
      expect(statsBestDay(const {}), isNull);
      expect(statsEarliestDay(const {}), isNull);
    });
  });

  group('纯函数：日键解析', () {
    test('合法键入账，缺失/非法/零/负/假日期全部丢弃', () {
      final byDay = parseStatsDayEntries({
        'stats_today_seconds_2026-12-23': '2520',
        'stats_today_seconds_2026-12-22': 'abc',
        'stats_today_seconds_2026-12-21': '-5',
        'stats_today_seconds_2026-12-20': '0',
        'stats_today_seconds_2026-02-30': '600',
        'stats_today_seconds_2026-13-01': '600',
        'stats_today_seconds_junk': '600',
        'stats_today_seconds_2026-12-19extra': '600',
        // LIKE 下划线通配的形近键：正则必须挡住。
        'statsXtodayXseconds_2026-12-18': '600',
        'stats_total_seconds': '9999',
        'stats_finished_book_b1': '1',
      });
      expect(byDay, {DateTime(2026, 12, 23): 2520});
    });

    test('累计计数解析：非法/负数/缺失读作 0', () {
      expect(parseStatsCounter('3600'), 3600);
      expect(parseStatsCounter(null), 0);
      expect(parseStatsCounter(''), 0);
      expect(parseStatsCounter('-3'), 0);
      expect(parseStatsCounter('x'), 0);
    });
  });

  group('纯函数：窗口与对齐', () {
    // 2026-12-23 is a Wednesday; its week runs Mon 21 – Sun 27.
    final today = DateTime(2026, 12, 23);

    test('本周周一至周日', () {
      final week = statsWeekDays(today);
      expect(week.length, 7);
      expect(week.first, DateTime(2026, 12, 21));
      expect(week.last, DateTime(2026, 12, 27));
      expect(week.first.weekday, DateTime.monday);
      expect(week.last.weekday, DateTime.sunday);
    });

    test('近 30 天窗：含今日共 30 天，跨月连续', () {
      final window = statsLastDays(today, 30);
      expect(window.length, 30);
      expect(window.first, DateTime(2026, 11, 24));
      expect(window.last, today);
      for (var i = 1; i < window.length; i++) {
        expect(window[i], statsAddDays(window[i - 1], 1));
      }
    });

    test('26 周热力图：26 列 × 周一至周日，末列含今日', () {
      final weeks = statsHeatmapWeeks(today);
      expect(weeks.length, 26);
      for (final week in weeks) {
        expect(week.length, 7);
        expect(week.first.weekday, DateTime.monday);
        expect(week.last.weekday, DateTime.sunday);
      }
      expect(weeks.last[2], today); // Wednesday = row 2
      expect(weeks.first.first, DateTime(2026, 6, 29));
      // Columns are consecutive weeks.
      expect(weeks[1].first, statsAddDays(weeks[0].first, 7));
      expect(weeks.last.first, DateTime(2026, 12, 21));
    });
  });

  group('纯函数：柱图刻度与热力阶', () {
    test('刻度向上取整 1/5/10/15/30/60 档，之后整小时', () {
      expect(statsChartScaleMinutes(0), 1);
      expect(statsChartScaleMinutes(30), 1);
      expect(statsChartScaleMinutes(3 * 60), 5);
      expect(statsChartScaleMinutes(8 * 60), 10);
      expect(statsChartScaleMinutes(14 * 60), 15);
      expect(statsChartScaleMinutes(15 * 60), 15);
      expect(statsChartScaleMinutes(15 * 60 + 1), 30);
      expect(statsChartScaleMinutes(30 * 60), 30);
      expect(statsChartScaleMinutes(42 * 60), 60);
      expect(statsChartScaleMinutes(60 * 60), 60);
      expect(statsChartScaleMinutes(61 * 60), 120);
      expect(statsChartScaleMinutes(125 * 60), 180);
    });

    test('热力阶阈值 15/30/60 分钟', () {
      expect(statsHeatLevel(0), 0);
      expect(statsHeatLevel(1), 1);
      expect(statsHeatLevel(14 * 60), 1);
      expect(statsHeatLevel(15 * 60), 2);
      expect(statsHeatLevel(29 * 60), 2);
      expect(statsHeatLevel(30 * 60), 3);
      expect(statsHeatLevel(59 * 60), 3);
      expect(statsHeatLevel(60 * 60), 4);
    });

    test('时长文案', () {
      expect(formatReadingDuration(0), '0分钟');
      expect(formatReadingDuration(30), '不足1分钟');
      expect(formatReadingDuration(42 * 60), '42分钟');
      expect(formatReadingDuration(72 * 60), '1小时12分钟');
      expect(formatReadingDuration(120 * 60), '2小时');
    });
  });

  group('仓库：一条前缀查询 + 计数', () {
    late AppDatabase db;
    late LibraryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() => db.close());

    test('日键/累计/读完/划线/笔记/书签一次读齐，形近键不入账', () async {
      await repo.setSetting('stats_today_seconds_2026-12-23', '2520');
      await repo.setSetting('stats_today_seconds_2026-12-22', '1800');
      await repo.setSetting('stats_today_seconds_junk', '9999');
      await repo.setSetting('statsXtodayXseconds_2026-12-21', '9999');
      await repo.setSetting('stats_total_seconds', '10000');
      await repo.setSetting('stats_finished_books', '3');
      await repo.setSetting('stats_finished_book_b1', '1');

      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'b1',
              title: '茉莉与旧书页',
              format: 'txt',
              fileName: 'b1.txt',
              addedAt: 1000,
            ),
          );
      Future<void> highlight(String? note, int offset) => db
          .into(db.highlights)
          .insert(
            HighlightsCompanion.insert(
              bookId: 'b1',
              chapterIndex: 0,
              blockIndex: 0,
              startOffset: offset,
              endOffset: offset + 4,
              excerpt: '摘录',
              colorArgb: 0xFF1565E8,
              note: Value(note),
              createdAt: 1000,
            ),
          );
      await highlight(null, 0);
      await highlight('', 10);
      await highlight('写得真好', 20);
      await db
          .into(db.bookmarks)
          .insert(
            BookmarksCompanion.insert(
              bookId: 'b1',
              chapterIndex: 0,
              blockIndex: 0,
              charOffset: 0,
              chapterTitle: '第一章',
              excerpt: '摘录',
              createdAt: 1000,
            ),
          );

      final snapshot = await repo.readingStats();
      expect(snapshot.byDay, {
        DateTime(2026, 12, 23): 2520,
        DateTime(2026, 12, 22): 1800,
      });
      expect(snapshot.totalSeconds, 10000);
      expect(snapshot.finishedBooks, 3);
      expect(snapshot.highlightCount, 2);
      expect(snapshot.noteCount, 1);
      expect(snapshot.bookmarkCount, 1);
      expect(snapshot.isEmpty, isFalse);
    });

    test('累计计数丢失时不低于已知日账之和；全空 isEmpty', () async {
      expect((await repo.readingStats()).isEmpty, isTrue);
      await repo.setSetting('stats_today_seconds_2026-12-23', '2520');
      final snapshot = await repo.readingStats();
      expect(snapshot.totalSeconds, 2520);
      expect(snapshot.isEmpty, isFalse);
    });
  });

  group('资料头像缓存：切换页面不闪', () {
    // 1x1 transparent PNG.
    const pngA =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';
    const pngB =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

    setUp(debugResetStatsProfileCache);
    tearDown(debugResetStatsProfileCache);

    test('同一图片跨实例只解码一次，Provider 实例稳定', () {
      const a = StatsProfile(avatarImageBase64: pngA);
      const b = StatsProfile(avatarImageBase64: pngA);
      expect(identical(a.avatarImageBytes, b.avatarImageBytes), isTrue);
      expect(identical(a.avatarImageProvider, b.avatarImageProvider), isTrue);
    });

    test('换图片后字节与 Provider 刷新，损坏值回落预设', () {
      const a = StatsProfile(avatarImageBase64: pngA);
      const b = StatsProfile(avatarImageBase64: pngB);
      final providerA = a.avatarImageProvider;
      expect(identical(providerA, b.avatarImageProvider), isFalse);
      expect(b.avatarImageBytes, isNot(a.avatarImageBytes));
      const corrupt = StatsProfile(avatarImageBase64: '!!!not-base64!!!');
      expect(corrupt.avatarImageBytes, isNull);
      expect(corrupt.avatarImageProvider, isNull);
      // Corrupt value stays cached as corrupt, no retry storm.
      expect(corrupt.avatarImageBytes, isNull);
      expect(const StatsProfile().avatarImageProvider, isNull);
    });

    test('load/save 后缓存资料，重进页面首帧即真实头像', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      expect(cachedStatsProfile, isNull);
      await saveStatsProfile(
        repo,
        const StatsProfile(name: '小茉', avatarImageBase64: pngA),
      );
      expect(cachedStatsProfile?.name, '小茉');
      expect(cachedStatsProfile?.hasCustomImage, isTrue);
      debugResetStatsProfileCache();
      final loaded = await loadStatsProfile(repo);
      expect(loaded.name, '小茉');
      expect(cachedStatsProfile?.avatarImageBase64, pngA);
    });
  });

  group('统计页', () {
    late AppDatabase db;
    late LibraryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() => db.close());

    Future<void> pumpStats(
      WidgetTester tester, {
      LibraryRepository? repository,
      VoidCallback? onGoShelf,
      ValueChanged<String>? onOpenBook,
      Size size = const Size(390, 844),
      double textScale = 1,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          darkTheme: MoliTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: StatsScreen(
            repository: repository ?? repo,
            onGoShelf: onGoShelf,
            onOpenBook: onOpenBook,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> seedReading() async {
      final today = DateTime.now();
      await repo.setSetting(statsDayKey(today), '${42 * 60}');
      await repo.setSetting(statsDayKey(statsAddDays(today, -1)), '${30 * 60}');
      await repo.setSetting(statsDayKey(statsAddDays(today, -2)), '${65 * 60}');
      await repo.setSetting('stats_total_seconds', '${600 * 60}');
      await repo.setSetting('stats_finished_books', '2');
    }

    testWidgets('全页：等级卡/概览/趋势周月切换/拖动读值/时长/足迹', (tester) async {
      await seedReading();
      await pumpStats(tester);

      expect(find.text('我的统计'), findsOneWidget);
      // Default profile + level card (600 分钟 = Lv.2, 距下一级 2小时…
      // level span is 6h, in-level 4小时 → 距下一级 2小时).
      expect(find.text('用户'), findsOneWidget);
      expect(find.text('Lv.2 · 初探者'), findsOneWidget);
      expect(find.text('累计浏览 10小时'), findsOneWidget);
      expect(find.text('距下一级 2小时'), findsOneWidget);
      // 概览六卡（累计浏览在等级卡）+ 摘录三等分.
      expect(find.text('累计阅读'), findsNothing);
      expect(find.text('读完书籍'), findsOneWidget);
      expect(find.text('2 本'), findsOneWidget);
      expect(find.text('阅读天数'), findsOneWidget);
      expect(find.text('连续阅读'), findsOneWidget);
      expect(find.text('3 天'), findsWidgets);
      expect(find.text('划线'), findsOneWidget);
      expect(find.text('笔记'), findsOneWidget);
      expect(find.text('书签'), findsOneWidget);
      // 概览下方小字数据说明已删除。
      expect(find.textContaining('不会随数据备份导出'), findsNothing);

      // 趋势 tab: week window, then 30-day window with all seeded days.
      await tester.tap(find.text('趋势'));
      await tester.pump();
      final description = find.byKey(const ValueKey('stats-trend-description'));
      expect(tester.widget<Text>(description).data, startsWith('本周合计'));
      await tester.tap(find.text('月'));
      await tester.pump();
      expect(tester.widget<Text>(description).data, '近30天合计 2小时17分钟 · 日均 4分钟');
      final chart = find.byKey(const ValueKey('stats-trend-chart'));
      final rect = tester.getRect(chart);
      await tester.tapAt(Offset(rect.right - 2, rect.center.dy));
      await tester.pump();
      expect(tester.widget<Text>(description).data, contains('（今天） · 42分钟'));

      // 时长 tab: no per-book counters seeded → empty hint.
      await tester.tap(find.text('时长'));
      await tester.pump();
      expect(find.text('还没有浏览时长'), findsOneWidget);

      // 足迹 tab: heatmap + summary.
      await tester.tap(find.text('足迹'));
      await tester.pump();
      expect(find.text('少'), findsOneWidget);
      expect(find.text('多'), findsOneWidget);
      expect(find.text('本月阅读'), findsOneWidget);
      expect(find.text('最长连续'), findsOneWidget);
      expect(find.textContaining('最佳单日 ·'), findsOneWidget);
      expect(find.text('近 15 周 · 每格一天'), findsOneWidget);
      expect(find.text('点按格子，查看某一天的浏览时长'), findsOneWidget);
      // Tap today's cell (last column, today's weekday row).
      final heat = find.byKey(const ValueKey('stats-heatmap-chart'));
      final heatRect = tester.getRect(heat);
      final slot = heatRect.width / 15;
      await tester.tapAt(
        Offset(
          heatRect.right - slot / 2,
          heatRect.top + slot * (DateTime.now().weekday - 0.5),
        ),
      );
      await tester.pump();
      final selected = find.byKey(const ValueKey('stats-heatmap-selected'));
      expect(tester.widget<Text>(selected).data, contains('（今天） · 42分钟'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('趋势页头：窄屏大字体完整显示不截断，周月切换保留', (tester) async {
      await seedReading();
      await pumpStats(tester, size: const Size(320, 700), textScale: 1.6);
      await tester.tap(find.text('趋势'));
      await tester.pump();
      final header = find.textContaining('每根柱子是一天');
      expect(header, findsOneWidget);
      expect(tester.widget<Text>(header).overflow, isNull);
      expect(find.text('周'), findsOneWidget);
      expect(find.text('月'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('时长页签：单书按时长降序，封面书名作者时长齐全，已删书跳过', (tester) async {
      Future<void> addBook(String id, String title, String author) {
        return db
            .into(db.books)
            .insert(
              BooksCompanion.insert(
                id: id,
                title: title,
                author: Value(author),
                format: 'txt',
                fileName: '$id.txt',
                addedAt: 1,
              ),
            );
      }

      await addBook('b1', '短书', '甲');
      const longTitle = '这是一本名字特别特别长的书长到一行根本放不下需要左右滑动才能看全名';
      await addBook('b2', longTitle, '乙');
      await repo.setSetting(statsBookSecondsKey('b1'), '${30 * 60}');
      await repo.setSetting(statsBookSecondsKey('b2'), '${90 * 60}');
      await repo.setSetting(statsBookSecondsKey('gone'), '${999 * 60}');
      await repo.setSetting('stats_total_seconds', '${120 * 60}');
      String? openedId;
      await pumpStats(tester, onOpenBook: (id) => openedId = id);
      await tester.tap(find.text('时长'));
      await tester.pump();

      expect(find.text(longTitle), findsWidgets);
      expect(find.text('短书'), findsWidgets);
      expect(find.text('乙'), findsWidgets);
      expect(find.text('1小时30分钟'), findsOneWidget);
      expect(find.text('30分钟'), findsOneWidget);
      expect(find.text('75%'), findsOneWidget);
      expect(find.text('25%'), findsOneWidget);
      // Longest first.
      expect(
        tester.getTopLeft(find.text(longTitle).first).dy,
        lessThan(tester.getTopLeft(find.text('短书').first).dy),
      );
      // 长书名限宽横向滑动：拖动书名不溢出、不误触打开。
      final titleScroll = find.byKey(const ValueKey('stats-book-title-b2'));
      expect(titleScroll, findsOneWidget);
      await tester.drag(titleScroll, const Offset(-160, 0));
      await tester.pump(const Duration(milliseconds: 300));
      expect(openedId, isNull);
      expect(tester.takeException(), isNull);
      // 点整行进阅读：回调收到书籍 id。
      await tester.tap(find.byKey(const ValueKey('stats-book-row-b2')));
      await tester.pump();
      expect(openedId, 'b2');
      expect(tester.takeException(), isNull);
    });

    testWidgets('编辑资料：改昵称选默认头像，保存后落库', (tester) async {
      await seedReading();
      await pumpStats(tester);
      await tester.tap(find.byTooltip('编辑资料'));
      await tester.pumpAndSettle();
      expect(find.text('编辑资料'), findsWidgets);
      expect(find.text('从相册导入头像'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '小茉');
      await tester.tap(find.bySemanticsLabel('头像：猫'));
      await tester.pump();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('小茉'), findsOneWidget);
      expect(await repo.getSetting('stats_profile_name'), '小茉');
      expect(await repo.getSetting('stats_profile_avatar'), 'cat');
      expect(tester.takeException(), isNull);
    });

    testWidgets('空状态卡 + 去书架回调', (tester) async {
      var wentShelf = false;
      await pumpStats(tester, onGoShelf: () => wentShelf = true);
      expect(find.text('还没有阅读记录'), findsOneWidget);
      expect(find.text('用户'), findsOneWidget);
      expect(find.text('Lv.1 · 初探者'), findsOneWidget);
      expect(find.text('概览'), findsOneWidget);
      expect(find.text('42分钟'), findsNothing);
      // 六卡概览后空状态卡在屏下，先滚到它。
      await tester.ensureVisible(find.text('去书架'));
      await tester.pump();
      await tester.tap(find.text('去书架'));
      await tester.pump();
      expect(wentShelf, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('失败单卡重试，不假装 0', (tester) async {
      await repo.setSetting('stats_total_seconds', '3600');
      final flaky = _FlakyStatsRepo(db);
      await pumpStats(tester, repository: flaky);
      expect(find.text('统计读取失败'), findsOneWidget);
      expect(find.text('0分钟'), findsNothing);
      flaky.fail = false;
      await tester.tap(find.text('重试'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('统计读取失败'), findsNothing);
      expect(find.text('累计浏览 1小时'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('加载静止占位：无 spinner、无假 0', (tester) async {
      final handle = tester.ensureSemantics();
      final pending = _PendingStatsRepo(db);
      await pumpStats(tester, repository: pending);
      expect(find.byType(MoliSpinner), findsNothing);
      expect(find.text('0分钟'), findsNothing);
      expect(find.bySemanticsLabel('正在读取阅读统计'), findsOneWidget);
      pending.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('还没有阅读记录'), findsOneWidget);
      handle.dispose();
    });
  });

  group('壳层：三根页', () {
    late AppDatabase db;
    late LibraryRepository repo;
    late LibraryController controller;

    setUp(() async {
      final dir = await Directory.systemTemp.createTemp('moli_stats_test');
      addTearDown(() => dir.delete(recursive: true));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => dir.path,
          );
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
      controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      await repo.setSetting(statsDayKey(DateTime.now()), '${42 * 60}');
      await repo.setSetting('stats_total_seconds', '${42 * 60}');
    });

    tearDown(() async {
      controller.dispose();
      await db.close();
    });

    Future<void> pumpShell(
      WidgetTester tester, {
      Size size = const Size(390, 844),
      double textScale = 1,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: MaterialApp(
            theme: MoliTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: const LibraryScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> tapTab(WidgetTester tester, String label) async {
      await tester.tap(find.byKey(ValueKey('moli-bottom-bar-item-$label')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('底栏三项切换保活：统计趋势模式往返不丢，设置无统计', (tester) async {
      await pumpShell(tester);
      for (final label in ['书架', '统计', '设置']) {
        expect(
          find.byKey(ValueKey('moli-bottom-bar-item-$label')),
          findsOneWidget,
          reason: label,
        );
      }
      expect(find.byType(StatsScreen), findsNothing);

      await tapTab(tester, '统计');
      expect(find.byType(StatsScreen), findsOneWidget);
      // 累计阅读 reads 42分钟 with this seed.
      expect(find.text('42分钟'), findsWidgets);
      expect(find.byTooltip('返回'), findsNothing);
      // Pick the month window, leave, come back: state survives.
      await tester.tap(find.text('趋势'));
      await tester.pump();
      await tester.tap(find.text('月'));
      await tester.pump();
      expect(find.textContaining('近30天合计'), findsOneWidget);

      // Re-tapping the selected 统计 tab scrolls back to the top.
      await tester.drag(find.byType(StatsScreen), const Offset(0, -400));
      await tester.pump(const Duration(milliseconds: 300));
      final statsScrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(StatsScreen),
          matching: find.byType(Scrollable),
        ),
      );
      expect(statsScrollable.position.pixels, greaterThan(0));
      await tapTab(tester, '统计');
      expect(statsScrollable.position.pixels, 0);

      await tapTab(tester, '设置');
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.text('我的统计'), findsNothing);
      expect(find.byType(StatsScreen), findsNothing);

      await tapTab(tester, '统计');
      expect(find.textContaining('近30天合计'), findsOneWidget);

      await tapTab(tester, '书架');
      expect(find.byType(StatsScreen), findsNothing);
      expect(find.byType(SettingsScreen), findsNothing);
      expect(tester.takeException(), isNull);
    }, skip: true);

    testWidgets('书架边缘模糊：push/预返回转场期间暂停，停稳恢复', (tester) async {
      await pumpShell(tester);
      // Shelf bands are the first two EdgeBlurBands in tree order
      // (root pages stack shelf, stats, settings); stats bands
      // stay gated off while the shelf tab is settled.
      List<bool> shelfBlur() => tester
          .widgetList<EdgeBlurBand>(
            find.byType(EdgeBlurBand, skipOffstage: false),
          )
          .take(2)
          .map((band) => band.blurEnabled)
          .toList();
      expect(shelfBlur(), [true, true]);

      // Push a page over the shell: mid-entrance the shelf is
      // being transitioned, so its backdrop passes must be off.
      final shellContext = tester.element(find.byType(LibraryScreen));
      unawaited(
        Navigator.of(shellContext).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Center(child: Text('上层页'))),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(shelfBlur(), [false, false]);
      await tester.pumpAndSettle();
      expect(find.text('上层页'), findsOneWidget);
      // Settled under an opaque page: gate reopens (the bands are
      // offstage then, so nothing actually re-blurs).
      expect(shelfBlur(), [true, true]);

      // Predictive-back preview: secondary animation runs in
      // reverse, blur pauses again; cancel rebounds and the gate
      // reopens once settled.
      Future<void> backGesture(
        String method, [
        Map<String, dynamic>? arguments,
      ]) async {
        final data = const StandardMethodCodec().encodeMethodCall(
          MethodCall(method, arguments),
        );
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/backgesture',
          data,
          (_) {},
        );
      }

      await backGesture('startBackGesture', const <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      });
      await backGesture('updateBackGestureProgress', const <String, dynamic>{
        'touchOffset': <double>[140.0, 340.0],
        'progress': 0.45,
        'swipeEdge': 0,
      });
      await tester.pump();
      expect(shelfBlur(), [false, false]);
      await backGesture('cancelBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('上层页'), findsOneWidget);
      expect(shelfBlur(), [true, true]);

      // Commit pop: exit transition pauses, settled shelf resumes.
      await backGesture('startBackGesture', const <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      });
      await backGesture('updateBackGestureProgress', const <String, dynamic>{
        'touchOffset': <double>[140.0, 340.0],
        'progress': 0.45,
        'swipeEdge': 0,
      });
      await tester.pump();
      await backGesture('commitBackGesture');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(shelfBlur(), [false, false]);
      await tester.pumpAndSettle();
      expect(find.text('上层页'), findsNothing);
      expect(shelfBlur(), [true, true]);

      // Sheet over the shelf: canTransitionFrom=false keeps the
      // shelf static and visible around the card (no secondary
      // fade/shift), so its backdrop passes never re-blur per
      // frame and blur stays on through entrance and settle.
      unawaited(
        showMoliSheet<void>(
          context: shellContext,
          builder: (_) => const SizedBox(height: 200, child: Text('抽屉')),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(shelfBlur(), [true, true]);
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsOneWidget);
      expect(shelfBlur(), [true, true]);
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      expect(find.text('抽屉'), findsNothing);
      expect(shelfBlur(), [true, true]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('320dp × 2 倍字：底栏三项不溢出，三页可达，统计页可滚到底', (tester) async {
      await pumpShell(tester, size: const Size(320, 700), textScale: 2);
      expect(tester.takeException(), isNull);
      final bar = tester.getRect(find.byKey(const ValueKey('moli-bottom-bar')));
      expect(bar.left, greaterThanOrEqualTo(0));
      expect(bar.right, lessThanOrEqualTo(320));
      for (final label in ['书架', '统计', '设置']) {
        final item = tester.getRect(
          find.byKey(ValueKey('moli-bottom-bar-item-$label')),
        );
        expect(item.left, greaterThanOrEqualTo(0), reason: label);
        expect(item.right, lessThanOrEqualTo(320), reason: label);
      }

      await tapTab(tester, '统计');
      expect(find.byType(StatsScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      // Scroll the whole stats page at 2x: no overflow anywhere.
      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byType(StatsScreen), const Offset(0, -500));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
      }
      await tapTab(tester, '设置');
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tapTab(tester, '书架');
      expect(tester.takeException(), isNull);
    }, skip: true);
  });
}

class _FlakyStatsRepo extends LibraryRepository {
  _FlakyStatsRepo(super.db);

  bool fail = true;

  @override
  Future<ReadingStatsSnapshot> readingStats() {
    if (fail) return Future.error(StateError('db gone'));
    return super.readingStats();
  }
}

class _PendingStatsRepo extends LibraryRepository {
  _PendingStatsRepo(super.db);

  final _completer = Completer<ReadingStatsSnapshot>();

  @override
  Future<ReadingStatsSnapshot> readingStats() => _completer.future;

  void complete() => _completer.complete(
    const ReadingStatsSnapshot(
      byDay: {},
      totalSeconds: 0,
      finishedBooks: 0,
      highlightCount: 0,
      noteCount: 0,
      bookmarkCount: 0,
    ),
  );
}
