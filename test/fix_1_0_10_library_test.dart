// 1.0.10 A组 (书架/详情/设置): root-tab ghost fix + unified
// framework transition, tap-to-read / long-press-to-detail with
// the detail page's 功能收纳键， white-blue 白天/黑夜/跟随系统，
// and the 阅读 group leaving settings (it moves into the reader).
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';
import 'package:provider/provider.dart';

double _contrast(Color fg, Color bg) {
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
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('moli_1010_test');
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
  });

  tearDown(() async {
    MoliAppearance.mode.value = MoliAppearanceMode.system;
    controller.dispose();
    await db.close();
  });

  Future<void> seedBook({
    required String id,
    required String title,
    String author = '沈知白',
    double? percent,
    int? lastOpenedAt,
  }) async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: id,
            title: title,
            author: Value(author),
            format: 'txt',
            fileName: '$id.txt',
            totalWords: const Value(123456),
            addedAt: 1000,
            lastOpenedAt: Value(lastOpenedAt),
          ),
        );
    for (var i = 0; i < 3; i++) {
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: id,
              idx: i,
              title: '第${i + 1}章',
              blocksJson: '[]',
              wordCount: const Value(100),
            ),
          );
    }
    if (percent != null) {
      await repo.saveProgress(
        bookId: id,
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 0,
        percent: percent,
        finished: percent >= 1,
      );
    }
  }

  Future<void> pumpApp(WidgetTester tester) async {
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
    await tester.pumpAndSettle(const Duration(milliseconds: 80));
  }

  group('白蓝主题', () {
    test('豆包核实 token：白天/黑夜关键色值，无暖砂', () {
      final light = MoliTheme.light();
      expect(light.colorScheme.surface, const Color(0xFFF4F8FF));
      expect(light.colorScheme.surfaceContainerLowest, const Color(0xFFFFFFFF));
      expect(light.colorScheme.primary, const Color(0xFF1565E8));
      expect(light.colorScheme.onSurface, const Color(0xFF101828));
      expect(light.colorScheme.onSurfaceVariant, const Color(0xFF5A6B82));
      expect(light.colorScheme.primaryContainer, const Color(0xFFE6F0FF));
      expect(light.colorScheme.outlineVariant, const Color(0xFFDCE6F2));
      final lightSemantic = light.extension<MoliSemanticColors>()!;
      expect(lightSemantic.paper, const Color(0xFFF4F8FF));
      expect(lightSemantic.card, const Color(0xFFFFFFFF));
      expect(lightSemantic.accent, const Color(0xFF1565E8));
      expect(lightSemantic.accentSoft, const Color(0xFFE6F0FF));
      expect(lightSemantic.hairline, const Color(0xFFDCE6F2));

      final dark = MoliTheme.dark();
      expect(dark.colorScheme.surface, const Color(0xFF0B1220));
      expect(dark.colorScheme.surfaceContainer, const Color(0xFF141D2E));
      expect(dark.colorScheme.primary, const Color(0xFF6FA8FF));
      expect(dark.colorScheme.onSurface, const Color(0xFFE8EEF7));
      expect(dark.colorScheme.onSurfaceVariant, const Color(0xFF9AA9BD));
      // No warm colour left: secondary/highlight are cold blue.
      expect(dark.colorScheme.secondary, const Color(0xFFA9C8FF));
      expect(
        dark.extension<MoliSemanticColors>()!.highlight,
        const Color(0xFFA9C8FF),
      );
      // Cold shadow by day (blue channel dominates), never grey.
      final shadow = MoliShadow.floating(Brightness.light).single;
      expect(shadow.color.b, greaterThan(shadow.color.r));
    });

    test('次级文字与 accent 对比度 ≥4.5（双主题）', () {
      for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
        final scheme = theme.colorScheme;
        for (final bg in [
          scheme.surface,
          scheme.surfaceContainerLowest,
          scheme.surfaceContainer,
          scheme.primaryContainer,
        ]) {
          expect(
            _contrast(scheme.onSurfaceVariant, bg),
            greaterThanOrEqualTo(4.5),
            reason: 'onSurfaceVariant on $bg',
          );
          expect(
            _contrast(scheme.primary, bg),
            greaterThanOrEqualTo(4.5),
            reason: 'primary on $bg',
          );
        }
      }
    });

    test('外观三档标签与持久化 id 不变', () {
      expect(MoliAppearanceMode.system.label, '跟随系统');
      expect(MoliAppearanceMode.light.label, '白天');
      expect(MoliAppearanceMode.dark.label, '黑夜');
      expect(MoliAppearanceMode.light.id, 'light');
      expect(MoliAppearanceMode.dark.id, 'dark');
      expect(MoliAppearanceMode.fromId('light'), MoliAppearanceMode.light);
    });

    testWidgets('切换黑夜/白天全软件同步（书架主题随之翻转）', (tester) async {
      await seedBook(id: 'a', title: '茉莉与旧书页');
      await pumpApp(tester);

      MoliAppearance.mode.value = MoliAppearanceMode.dark;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      var app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.dark);
      expect(
        Theme.of(tester.element(find.byType(LibraryScreen))).brightness,
        Brightness.dark,
      );

      MoliAppearance.mode.value = MoliAppearanceMode.light;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.light);
      expect(
        Theme.of(tester.element(find.byType(LibraryScreen))).brightness,
        Brightness.light,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('统一框架转场', () {
    test('每平台单一框架 builder，根页签镜像 FadeForwards 时序', () {
      for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
        final builders = theme.pageTransitionsTheme.builders;
        expect(
          builders[TargetPlatform.android],
          isA<PredictiveBackPageTransitionsBuilder>(),
        );
        expect(
          builders[TargetPlatform.iOS],
          isA<CupertinoPageTransitionsBuilder>(),
        );
        expect(
          builders[TargetPlatform.windows],
          isA<FadeForwardsPageTransitionsBuilder>(),
        );
        expect(
          builders[TargetPlatform.linux],
          isA<FadeForwardsPageTransitionsBuilder>(),
        );
      }
      // Root-tab fade: incoming = full page transition, outgoing =
      // first quarter only, so the shelf cannot ghost through.
      expect(MoliMotion.pageTransition, Durations.medium1);
      expect(MoliMotion.rootSwitchIn, Duration.zero); // batch188 不淡入露底
      expect(
        MoliMotion.rootSwitchOut.inMilliseconds,
        lessThanOrEqualTo(MoliMotion.pageTransition.inMilliseconds ~/ 4),
      );
      expect(MoliMotion.rootSwitchCurve, Curves.easeInOutCubicEmphasized);
    });

    testWidgets('切到设置：书架先淡出完毕，设置仍在淡入（无重影）', (tester) async {
      await seedBook(
        id: 'a',
        title: '茉莉与旧书页',
        percent: 0.42,
        lastOpenedAt: 2000,
      );
      await pumpApp(tester);
      expect(find.text('继续阅读  ·  CONTINUE'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('moli-bottom-bar-item-设置')));
      await tester.pump();
      // Past the outgoing quarter (112ms), well inside the
      // incoming 450ms: shelf opacity must already be 0 while
      // settings is still fading in over the surface backing.
      await tester.pump(const Duration(milliseconds: 160));
      double fadeOf(Finder page) => tester
          .widget<FadeTransition>(
            find
                .ancestor(of: page, matching: find.byType(FadeTransition))
                .first,
          )
          .opacity
          .value;
      final shelfOpacity = fadeOf(find.text('我的宝藏'));
      final settingsOpacity = fadeOf(find.byType(SettingsScreen));
      expect(shelfOpacity, 0);
      expect(settingsOpacity, greaterThan(0));
      expect(settingsOpacity, lessThan(1));

      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      // Settled: shelf truly offstage, settings onstage.
      expect(find.text('我的宝藏'), findsNothing);
      expect(find.text('外观'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // And back: same timing in reverse, shelf state intact.
      await tester.tap(find.text('书架'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('我的宝藏'), findsOneWidget);
      expect(find.text('继续阅读  ·  CONTINUE'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, skip: true);
  });

  group('书架 tab 滑动重影', () {
    testWidgets('筛选 chips 硬裁剪，不滑到最近阅读排序固定区上', (tester) async {
      await seedBook(id: 'a', title: '茉莉与旧书页');
      await pumpApp(tester);

      final chips = find.ancestor(
        of: find.text('全部'),
        matching: find.byType(SingleChildScrollView),
      );
      expect(chips, findsOneWidget);
      final scroll = tester.widget<SingleChildScrollView>(chips);
      expect(scroll.scrollDirection, Axis.horizontal);
      // Clip.none let sliding chips paint over the fixed sort /
      // layout buttons beside them （排序固定区重影）.
      expect(scroll.clipBehavior, Clip.hardEdge);
      // The chips viewport ends where the fixed sort area begins.
      expect(
        tester.getRect(chips).right,
        lessThanOrEqualTo(tester.getRect(find.text('最近阅读')).left),
      );
      expect(tester.takeException(), isNull);
    }, skip: true);
  });

  group('单击阅读 / 长按详情', () {
    testWidgets('网格：点书名区直接进阅读器（不再进详情）', (tester) async {
      await seedBook(id: 'a', title: '茉莉与旧书页');
      await pumpApp(tester);

      await tester.tap(find.text('茉莉与旧书页').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(find.byType(BookDetailScreen), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('列表：点行进阅读器', (tester) async {
      await seedBook(id: 'a', title: '茉莉与旧书页');
      await controller.reload();
      controller.setLayout(ShelfLayout.list);
      await pumpApp(tester);

      await tester.tap(find.text('茉莉与旧书页').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('长按进详情，右上角收纳键含原抽屉全部功能，置顶生效', (tester) async {
      await seedBook(id: 'a', title: '茉莉与旧书页', percent: 0.42);
      await pumpApp(tester);

      await tester.longPress(find.text('茉莉与旧书页').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));

      // Detail page: book information on show, no drawer yet.
      expect(find.byType(BookDetailScreen), findsOneWidget);
      expect(find.textContaining('约 12.3 万字'), findsOneWidget);
      expect(find.textContaining('3 章'), findsWidgets);
      expect(find.byTooltip('书籍功能'), findsOneWidget);
      expect(find.text('编辑书名 / 作者 / 封面'), findsNothing);

      await tester.tap(find.byTooltip('书籍功能'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      for (final label in ['继续阅读', '编辑书籍', '置顶', '移除书架']) {
        expect(find.text(label), findsWidgets, reason: label);
      }

      await tester.tap(find.text('置顶'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(controller.isPinned('a'), isTrue);
      expect(find.textContaining('已置顶'), findsOneWidget);

      // Reopen: pin entry flips to 取消置顶.
      await tester.tap(find.byTooltip('书籍功能'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('取消置顶'), findsOneWidget);
      await tester.tap(find.text('取消置顶'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(controller.isPinned('a'), isFalse);
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('详情收纳键里编辑书名可保存', (tester) async {
      await seedBook(id: 'a', title: '茉莉与旧书页');
      await pumpApp(tester);

      await tester.longPress(find.text('茉莉与旧书页').first);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.tap(find.byTooltip('书籍功能'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.tap(find.text('编辑书籍').last);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.enterText(find.widgetWithText(TextField, '茉莉与旧书页'), '新书名');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect((await repo.getBook('a'))!.title, '新书名');
      expect(find.text('新书名'), findsWidgets);
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
    });
  });

  group('设置页', () {
    Future<void> pumpSettings(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          darkTheme: MoliTheme.dark(),
          home: SettingsScreen(repository: repo),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('三档外观在，阅读板块与介绍段已移除，统计已独立成页', (tester) async {
      await pumpSettings(tester);
      for (final text in ['外观', '导航栏', '跟随系统', '白天', '黑夜', '数据']) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      expect(find.text('设置'), findsNWidgets(2)); // 标题 + 导航栏行
      // 阅读 group moved into the reader (B group); its switches
      // must not linger here.
      // 1.0.16: 阅读统计 is its own root page now, not a settings card.
      for (final gone in [
        '阅读时屏幕常亮',
        '音量键翻页',
        '自动翻页间隔',
        '外观、阅读习惯与数据，都只属于你。',
        '阅读统计',
        '今日阅读',
        '累计阅读',
      ]) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
      expect(find.textContaining('素笺'), findsNothing);
      expect(find.textContaining('夜航'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('点黑夜/白天真生效并持久化', (tester) async {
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
  });

  group('抽屉统一规范', () {
    test('令牌：最短35% / 最长92%屏高', () {
      expect(MoliDrawerSpec.minHeightFactor, 0.35);
      expect(MoliDrawerSpec.maxHeightFactor, 0.92);
      final c = MoliDrawerSpec.constraintsFor(const Size(390, 844));
      expect(c.minHeight, closeTo(844 * 0.35, 0.01));
      expect(c.maxHeight, closeTo(844 * 0.92, 0.01));
      expect(c.maxWidth, MoliDrawerSpec.maxWidth);
    });

    Future<double> pumpSheet(WidgetTester tester, Widget content) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                pageContext = context;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );
      unawaited(
        showMoliSheet<void>(context: pageContext, builder: (_) => content),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      final card = find
          .ancestor(
            of: find.byKey(const ValueKey('sheet-content')),
            matching: find.byType(Material),
          )
          .first;
      return tester.getSize(card).height;
    }

    testWidgets('短内容抽屉不低于35%屏高', (tester) async {
      final height = await pumpSheet(
        tester,
        const SizedBox(
          key: ValueKey('sheet-content'),
          height: 40,
          child: Text('短'),
        ),
      );
      // Card sits inside the 10dp bottom margin of the token box.
      expect(height, greaterThanOrEqualTo(844 * 0.35 - 10 - 1));
      expect(height, lessThan(844 * 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('超长内容抽屉不高于92%屏高且内部滚动', (tester) async {
      final height = await pumpSheet(
        tester,
        SingleChildScrollView(
          key: const ValueKey('sheet-content'),
          child: Column(
            children: [
              for (var i = 0; i < 100; i++)
                SizedBox(height: 40, child: Text('行 $i')),
            ],
          ),
        ),
      );
      expect(height, lessThanOrEqualTo(844 * 0.92));
      expect(height, greaterThan(844 * 0.8));
      // Internal scroll: dragging reveals later rows.
      await tester.drag(
        find.byKey(const ValueKey('sheet-content')),
        const Offset(0, -600),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('行 30'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
