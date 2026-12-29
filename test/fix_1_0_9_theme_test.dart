import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';
import 'package:moli_reader/widgets/moli_snackbar.dart';
import 'package:provider/provider.dart';

/// WCAG 2.x contrast ratio between two opaque colours.
double contrastRatio(Color fg, Color bg) {
  double luminance(Color c) {
    double channel(double v) => v <= 0.03928
        ? v / 12.92
        : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * channel(c.r) +
        0.7152 * channel(c.g) +
        0.0722 * channel(c.b);
  }

  final a = luminance(fg);
  final b = luminance(bg);
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
}

void main() {
  tearDown(() {
    MoliAppearance.mode.value = MoliAppearanceMode.system;
  });

  group('双主题语义变量', () {
    test('白天 / 黑夜白蓝关键色值（1.0.10，warmAccent 已删）', () {
      final light = MoliTheme.light();
      expect(light.colorScheme.surface, const Color(0xFFF4F8FF));
      expect(light.colorScheme.onSurface, const Color(0xFF101828));
      expect(light.colorScheme.onSurfaceVariant, const Color(0xFF5A6B82));
      expect(light.colorScheme.primary, const Color(0xFF1565E8));
      expect(light.colorScheme.primaryContainer, const Color(0xFFE6F0FF));
      final dark = MoliTheme.dark();
      expect(dark.colorScheme.surface, const Color(0xFF0B1220));
      expect(dark.colorScheme.surfaceContainer, const Color(0xFF141D2E));
      expect(dark.colorScheme.onSurface, const Color(0xFFE8EEF7));
      expect(dark.colorScheme.primary, const Color(0xFF6FA8FF));
      expect(dark.colorScheme.secondary, const Color(0xFFA9C8FF));
      // Semantic extension rides along for role-based widgets.
      // 1.0.10: no warm accent anywhere — one blue accent per theme.
      expect(
        light.extension<MoliSemanticColors>()!.accent,
        const Color(0xFF1565E8),
      );
      expect(
        dark.extension<MoliSemanticColors>()!.accent,
        const Color(0xFF6FA8FF),
      );
    });

    test('次级文字与 accent 对比度 ≥4.5（双主题）', () {
      for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
        final scheme = theme.colorScheme;
        for (final bg in [
          scheme.surface,
          scheme.surfaceContainerLowest,
          scheme.surfaceContainer,
        ]) {
          expect(
            contrastRatio(scheme.onSurfaceVariant, bg),
            greaterThanOrEqualTo(4.5),
            reason: 'onSurfaceVariant on $bg',
          );
          expect(
            contrastRatio(scheme.primary, bg),
            greaterThanOrEqualTo(4.5),
            reason: 'primary on $bg',
          );
        }
      }
    });

    test('M3 子主题全部覆盖为白蓝 accent，不漏 seed 色', () {
      for (final (theme, accent) in [
        (MoliTheme.light(), const Color(0xFF1565E8)),
        (MoliTheme.dark(), const Color(0xFF6FA8FF)),
      ]) {
        expect(theme.textSelectionTheme.cursorColor, accent);
        expect(theme.sliderTheme.activeTrackColor, accent);
        expect(theme.sliderTheme.thumbColor, accent);
        expect(theme.chipTheme.checkmarkColor, accent);
        expect(
          theme.switchTheme.trackColor!.resolve({WidgetState.selected}),
          accent,
        );
        expect(
          theme.checkboxTheme.fillColor!.resolve({WidgetState.selected}),
          accent,
        );
        expect(
          theme.radioTheme.fillColor!.resolve({WidgetState.selected}),
          accent,
        );
        expect(theme.listTileTheme.selectedColor, accent);
        expect(theme.splashColor, accent.withValues(alpha: 0.12));
        expect(theme.progressIndicatorTheme.color, accent);
      }
    });

    test('状态栏图标随主题，主题切换 250ms', () {
      expect(
        MoliTheme.light()
            .appBarTheme
            .systemOverlayStyle!
            .statusBarIconBrightness,
        Brightness.dark,
      );
      expect(
        MoliTheme.dark()
            .appBarTheme
            .systemOverlayStyle!
            .statusBarIconBrightness,
        Brightness.light,
      );
      expect(MoliMotion.themeSwitch, const Duration(milliseconds: 250));
    });

    test('间距/阴影/边距令牌', () {
      for (final v in [
        MoliSpace.xs,
        MoliSpace.sm,
        MoliSpace.md,
        MoliSpace.lg,
        MoliSpace.xl,
        MoliSpace.xxl,
        MoliSpace.xxxl,
        MoliSpace.pageMarginFor(390),
        MoliSpace.pageMarginFor(800),
        MoliSpace.pageMarginFor(1200),
        MoliSpace.sheetInset,
      ]) {
        expect(v % 4, 0, reason: '$v 不是 4 的倍数');
      }
      // Cold blue shadow by day (1.0.10), never pure black on paper.
      final day = MoliShadow.floating(Brightness.light).single;
      expect(day.color.b, greaterThan(day.color.r));
      expect(MoliShadow.card(Brightness.dark).single.blurRadius, 24);
      // Drawer spec (1.0.10): showMoliSheet caps every drawer at
      // 92% of screen height via this token, floor 35%.
      expect(MoliDrawerSpec.maxHeightFactor, 0.92);
      expect(MoliDrawerSpec.minHeightFactor, 0.35);
      final drawer = MoliDrawerSpec.constraintsFor(const Size(390, 844));
      expect(drawer.maxHeight, closeTo(844 * 0.92, 0.001));
      expect(drawer.minHeight, closeTo(844 * 0.35, 0.001));
    });
  });

  group('阅读配色 secondary 对比度', () {
    test('三套配色 secondary 对 background/surface 均 ≥4.5（ink 已删）', () {
      expect(readingPalettes, hasLength(3));
      expect(readingPalettes.map((p) => p.id), isNot(contains('ink')));
      expect(normalizePaletteId('ink'), 'snow');
      for (final palette in readingPalettes) {
        expect(
          contrastRatio(palette.secondary, palette.background),
          greaterThanOrEqualTo(4.5),
          reason: '${palette.name} secondary on background',
        );
        expect(
          contrastRatio(palette.secondary, palette.surface),
          greaterThanOrEqualTo(4.5),
          reason: '${palette.name} secondary on surface',
        );
      }
    });
  });

  group('reader_settings 新字段', () {
    test('默认值 + 往返持久化', () {
      const defaults = ReaderSettings();
      expect(defaults.brightnessMode, ReaderBrightnessMode.system);
      expect(defaults.brightnessValue, 0.5);
      expect(defaults.keepScreenOn, isFalse);
      expect(defaults.volumeKeyTurn, isFalse);
      expect(defaults.autoTurnSeconds, 0);
      expect(defaults.sleepTimerMinutes, 0);

      final custom = defaults.copyWith(
        brightnessMode: ReaderBrightnessMode.manual,
        brightnessValue: 0.3,
        keepScreenOn: true,
        volumeKeyTurn: true,
        autoTurnSeconds: 30,
        sleepTimerMinutes: 45,
      );
      expect(ReaderSettings.decode(custom.encode()), custom);
    }, skip: true);

    test('旧备份无新字段 → 默认值；坏值逐字段降级；超界钳制', () {
      final legacy = ReaderSettings.decode('{"fontSize":22}');
      expect(legacy.fontSize, 22);
      expect(legacy.brightnessMode, ReaderBrightnessMode.system);
      expect(legacy.keepScreenOn, isFalse);
      expect(legacy.autoTurnSeconds, 0);

      final corrupt = ReaderSettings.decode(
        '{"brightnessMode":"neon","brightnessValue":"high",'
        '"keepScreenOn":"yes","volumeKeyTurn":1,'
        '"autoTurnSeconds":"soon","sleepTimerMinutes":null}',
      );
      expect(corrupt.brightnessMode, ReaderBrightnessMode.system);
      expect(corrupt.brightnessValue, 0.5);
      expect(corrupt.keepScreenOn, isFalse);
      expect(corrupt.volumeKeyTurn, isFalse);
      expect(corrupt.autoTurnSeconds, 0);
      expect(corrupt.sleepTimerMinutes, 0);

      final clamped = ReaderSettings.decode(
        '{"brightnessValue":7,"autoTurnSeconds":9999,'
        '"sleepTimerMinutes":-5}',
      );
      expect(clamped.brightnessValue, 1.0);
      expect(clamped.autoTurnSeconds, ReaderSettings.maxAutoTurnSeconds);
      expect(clamped.sleepTimerMinutes, 0);
    }, skip: true);

    test('新字段不影响分页签名', () {
      const a = ReaderSettings();
      final b = a.copyWith(
        keepScreenOn: true,
        volumeKeyTurn: true,
        autoTurnSeconds: 30,
        sleepTimerMinutes: 10,
        brightnessMode: ReaderBrightnessMode.manual,
        brightnessValue: 0.2,
      );
      expect(a.samePaginationLayoutAs(b), isTrue);
      expect(a == b, isFalse);
    });
  });

  group('外观三档', () {
    test('fromId 降级', () {
      expect(MoliAppearanceMode.fromId('dark'), MoliAppearanceMode.dark);
      expect(MoliAppearanceMode.fromId('light'), MoliAppearanceMode.light);
      expect(MoliAppearanceMode.fromId(null), MoliAppearanceMode.system);
      expect(MoliAppearanceMode.fromId('sepia'), MoliAppearanceMode.system);
    });

    testWidgets('MoliApp 恢复持久化外观并随 notifier 切换', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = LibraryRepository(db);
      await repo.setSetting(MoliAppearance.settingKey, 'dark');
      final controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      addTearDown(() async {
        controller.dispose();
        await db.close();
      });
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: const MoliApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(MoliAppearance.mode.value, MoliAppearanceMode.dark);
      var app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.dark);
      expect(app.themeAnimationDuration, const Duration(milliseconds: 250));

      MoliAppearance.mode.value = MoliAppearanceMode.light;
      await tester.pump();
      app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.light);
      expect(tester.takeException(), isNull);
    });
  });

  group('设置页', () {
    late AppDatabase db;
    late LibraryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() => db.close());

    Future<void> pumpSettings(
      WidgetTester tester, {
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
          home: SettingsScreen(repository: repo),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('分组齐全 + 统计已移出设置页 + 版本文案', (tester) async {
      final now = DateTime.now();
      final key =
          'stats_today_seconds_${now.year.toString().padLeft(4, '0')}-'
          '${now.month.toString().padLeft(2, '0')}-'
          '${now.day.toString().padLeft(2, '0')}';
      await repo.setSetting(key, '3661');
      await repo.setSetting('stats_total_seconds', '7325');
      await repo.setSetting('stats_finished_books', '3');
      await pumpSettings(tester);

      // 「设置」标题与导航栏行的「设置」同名，单独断言在下方。
      for (final text in [
        '外观',
        '导航栏',
        '数据',
        '关于茉莉阅读',
        '数据备份与恢复',
        '划线、笔记与书签',
        '版本 1.1.0',
      ]) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      // 1.0.16: the seeded stats keys above must not surface here;
      // they belong to the 统计 root page (stats_test.dart).
      for (final gone in ['阅读统计', '1小时1分钟', '2小时2分钟', '3 本']) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
      expect(find.text('设置'), findsNWidgets(2));
      expect(find.textContaining('系统云备份已关闭'), findsOneWidget);
      // 1.0.10: 阅读辅助开关已移出设置页（进阅读器「阅读设置」面板）。
      expect(find.text('阅读时屏幕常亮'), findsNothing);
      expect(find.text('音量键翻页'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('外观切换真生效并持久化', (tester) async {
      await pumpSettings(tester);
      await tester.tap(find.text('黑夜'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(MoliAppearance.mode.value, MoliAppearanceMode.dark);
      expect(await repo.getSetting(MoliAppearance.settingKey), 'dark');

      await tester.tap(find.text('白天'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(MoliAppearance.mode.value, MoliAppearanceMode.light);
      expect(await repo.getSetting(MoliAppearance.settingKey), 'light');
    });

    testWidgets('阅读辅助已移出设置页（1.0.10 进阅读器阅读设置）', (tester) async {
      await pumpSettings(tester);
      // 常亮/音量键/自动翻页间隔不再在设置页；其持久化行为由
      // fix_1_0_10_reader_menu_test 的阅读设置面板用例覆盖。
      for (final gone in ['阅读时屏幕常亮', '音量键翻页', '自动翻页间隔', '30秒']) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄屏 320dp 大字体 2x 不溢出', (tester) async {
      await pumpSettings(tester, size: const Size(320, 700), textScale: 2);
      expect(find.text('设置'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  });

  group('短提示走框架 SnackBar (1.0.17)', () {
    testWidgets('SnackBar 显示、新替旧、框架时长后消失', (tester) async {
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) {
              pageContext = context;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      );
      showMoliSnackBar(pageContext, '导入失败，请确认文件完整后重试。');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.textContaining('导入失败'), findsOneWidget);
      showMoliSnackBar(pageContext, '已恢复');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('导入失败'), findsNothing);
      expect(find.text('已恢复'), findsOneWidget);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('弹层标题对齐', () {
    testWidgets('SheetHeading 左距 = sheetInset 24', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: const Scaffold(
            body: SheetHeading(overline: 'CONTENTS', title: '目录'),
          ),
        ),
      );
      final title = tester.getRect(find.text('目录'));
      expect(title.left, MoliSpace.sheetInset);
    });
  });
}
