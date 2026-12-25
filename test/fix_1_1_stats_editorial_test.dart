// 1.1.0: 统计页 / 设置页去圆角卡片（hairline ledger + 下划线页签），
// 并接入与书架一致的上下 EdgeBlurBand；同时锁住滚动门控、开关门控与
// 窄屏 2 倍字下不溢出的回归。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/moli_date.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/data/reading_stats.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/library/stats_screen.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';

void main() {
  group('1.1.0 统计/设置：Editorial 去卡片 + 上下模糊', () {
    late AppDatabase db;
    late LibraryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    Future<void> seedReading() async {
      final today = DateTime.now();
      await repo.setSetting(statsDayKey(today), '${42 * 60}');
      await repo.setSetting(statsDayKey(statsAddDays(today, -1)), '${30 * 60}');
      await repo.setSetting(statsDayKey(statsAddDays(today, -2)), '${65 * 60}');
      await repo.setSetting('stats_total_seconds', '${600 * 60}');
      await repo.setSetting('stats_finished_books', '2');
    }

    Future<void> pumpApp(
      WidgetTester tester,
      Widget home, {
      Size size = const Size(390, 844),
      double textScale = 1,
      bool dark = false,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? MoliTheme.dark() : MoliTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: home,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    List<EdgeBlurBand> bands(WidgetTester tester, {bool skipOffstage = true}) =>
        tester
            .widgetList<EdgeBlurBand>(
              find.byType(EdgeBlurBand, skipOffstage: skipOffstage),
            )
            .toList();

    testWidgets('统计页：上下两条带，静止开启 / 滚动暂停 / 停下恢复', (tester) async {
      await seedReading();
      await pumpApp(tester, StatsScreen(repository: repo, blurEnabled: true));

      expect(find.text('阅读统计'), findsOneWidget);
      expect(find.text('累计阅读'), findsOneWidget);

      var list = bands(tester);
      expect(list.length, 2);
      expect(list[0].fromTop, isTrue);
      expect(list[1].fromTop, isFalse);
      expect(list.map((b) => b.blurEnabled), [true, true]);
      expect(
        list.every((b) => b.tint == MoliTheme.light().colorScheme.surface),
        isTrue,
      );

      final gesture = await tester.startGesture(const Offset(195, 400));
      await gesture.moveBy(const Offset(0, -120));
      await tester.pump();
      expect(bands(tester).map((b) => b.blurEnabled), [false, false]);
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 200));
      expect(bands(tester).map((b) => b.blurEnabled), [true, true]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('统计页：blurEnabled=false 时两条带都不模糊，黑夜用深色 tint', (tester) async {
      await seedReading();
      await pumpApp(tester, StatsScreen(repository: repo));
      expect(bands(tester).map((b) => b.blurEnabled), [false, false]);

      await pumpApp(
        tester,
        StatsScreen(repository: repo, blurEnabled: true),
        dark: true,
      );
      final dark = bands(tester);
      expect(dark.map((b) => b.blurEnabled), [true, true]);
      expect(dark.every((b) => b.isDark), isTrue);
      expect(
        dark.every((b) => b.tint == MoliTheme.dark().colorScheme.surface),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('设置页：上下带随激活/上层覆盖/滚动门控', (tester) async {
      await pumpApp(tester, SettingsScreen(repository: repo, active: false));
      expect(bands(tester).map((b) => b.blurEnabled), [false, false]);

      await pumpApp(tester, SettingsScreen(repository: repo, active: true));
      expect(bands(tester).map((b) => b.blurEnabled), [true, true]);
      expect(
        find.byKey(const ValueKey('settings-source-manage')),
        findsOneWidget,
      );

      final gesture = await tester.startGesture(const Offset(195, 500));
      await gesture.moveBy(const Offset(0, -150));
      await tester.pump();
      expect(bands(tester).map((b) => b.blurEnabled), [false, false]);
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 200));
      expect(bands(tester).map((b) => b.blurEnabled), [true, true]);

      // 被上层页覆盖（仍留在树里、offstage）：模糊必须暂停。
      Navigator.of(tester.element(find.byType(SettingsScreen))).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text('上层页'))),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('上层页'), findsOneWidget);
      expect(bands(tester, skipOffstage: false).map((b) => b.blurEnabled), [
        false,
        false,
      ]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(bands(tester).map((b) => b.blurEnabled), [true, true]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('统计页与设置页都不再渲染 Card 圆角卡片，设置保留书源入口', (tester) async {
      await seedReading();
      await pumpApp(tester, StatsScreen(repository: repo, blurEnabled: true));
      expect(find.byType(Card), findsNothing);
      await pumpApp(tester, SettingsScreen(repository: repo));
      expect(find.byType(Card), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
      for (final key in [
        'settings-source-manage',
        'settings-source-explore',
        'settings-source-network',
        'settings-source-local',
      ]) {
        expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
      }
      expect(tester.takeException(), isNull);
    });

    test('源码：去卡片化与模糊接线', () {
      final stats = File('lib/features/library/stats_screen.dart')
          .readAsStringSync();
      final settings = File('lib/features/library/settings_screen.dart')
          .readAsStringSync();
      final highlights = File('lib/features/library/highlights_screen.dart')
          .readAsStringSync();

      for (final token in [
        'MoliShadow',
        'MoliRadius.mediumBorder',
        'MoliRadius.largeBorder',
        'MoliRadius.pillBorder',
        'StadiumBorder',
      ]) {
        expect(stats.contains(token), isFalse, reason: 'stats_screen: $token');
      }
      for (final token in [
        'MoliShadow',
        'MoliRadius',
        'StadiumBorder',
        'ChoiceChip',
      ]) {
        expect(
          settings.contains(token),
          isFalse,
          reason: 'settings_screen: $token',
        );
      }
      // 划线/笔记列表也改成细线账本行：不再有 Card / 圆角。
      expect(highlights.contains('Card('), isFalse);
      expect(highlights.contains('MoliRadius'), isFalse);
      expect(stats.contains('EdgeBlurBand'), isTrue);
      expect(settings.contains('EdgeBlurBand'), isTrue);
      expect(settings.contains('blurAtRest'), isTrue);
    });

    testWidgets('320dp × 2 倍字：统计四页签与设置滚动全程不溢出', (tester) async {
      await seedReading();
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await pumpApp(
        tester,
        StatsScreen(
          repository: repo,
          blurEnabled: true,
          scrollController: controller,
        ),
        size: const Size(320, 700),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      for (var i = 0; i < 5; i++) {
        await tester.drag(find.byType(StatsScreen), const Offset(0, -450));
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull, reason: 'stats scroll $i');
      }
      for (final tab in ['trend', 'books', 'trail', 'overview']) {
        controller.jumpTo(0);
        await tester.pump();
        await tester.tap(find.byKey(ValueKey('stats-tab-$tab')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull, reason: 'stats tab $tab');
        for (var i = 0; i < 3; i++) {
          await tester.drag(find.byType(StatsScreen), const Offset(0, -400));
          await tester.pump(const Duration(milliseconds: 250));
          expect(
            tester.takeException(),
            isNull,
            reason: 'stats $tab scroll $i',
          );
        }
      }

      await pumpApp(
        tester,
        SettingsScreen(repository: repo),
        size: const Size(320, 700),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byType(SettingsScreen), const Offset(0, -450));
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull, reason: 'settings scroll $i');
      }
      expect(find.text('关于茉莉'), findsOneWidget);
    });
  });
}
