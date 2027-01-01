// batch211：玻璃整体删除（设置无入口、原材质）、设置行
// 名字靠左+垂直居中、后台重回防闪（主题动画后台归零、统计
// 恢复节流）、阅读器导入背景图首帧色调占位（batch210 保留）。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/browse_history.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/data/reading_stats.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/about_screen.dart';
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/browse_history_screen.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/library/stats_screen.dart';
import 'package:moli_reader/features/reader/custom_background.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/widgets/moli_action_row.dart';
import 'package:moli_reader/widgets/moli_loading.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String key, String file) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$file').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(412 * 2, 915 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
}

class _CountingRepo extends LibraryRepository {
  _CountingRepo(super.db);
  int statsLoads = 0;
  @override
  Future<ReadingStatsSnapshot> readingStats() {
    statsLoads++;
    return super.readingStats();
  }
}

void main() {
  test('背景图首帧占位用图片自身色调，不闪白', () {
    const bg = CustomReaderBackground(
      id: 'b1',
      name: '夜',
      fileName: 'b1.png',
      averageColorArgb: 0xFF102040,
    );
    final c = customBackgroundPlaceholderColor(bg, Colors.white);
    expect(c, const Color(0xFF102040));
    // 旧记录无平均色：用亮度灰。
    const old = CustomReaderBackground(
      id: 'b2',
      name: '旧',
      fileName: 'b2.png',
      averageLuminance: 0.2,
    );
    final g = customBackgroundPlaceholderColor(old, Colors.white);
    expect((g.r * 255).round(), 51);
    expect(
      averageColorFromRgba(Uint8List.fromList([16, 32, 64, 255])),
      0xFF102040,
    );
  });

  testWidgets('设置外观无玻璃入口，行名字靠左垂直居中', (tester) async {
    _phone(tester);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot211-settings'),
          child: SettingsScreen(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('外观'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-liquid-glass')), findsNothing);
    final row = find.byType(MoliActionRow).first;
    final title = find.descendant(of: row, matching: find.byType(Text)).first;
    // 靠左：标题左缘贴近行左（图标+间距内），不是长度居中。
    expect(
      tester.getTopLeft(title).dx - tester.getTopLeft(row).dx,
      lessThan(90),
    );
    // 垂直居中：标题中心与行中心同高。
    expect(
      (tester.getCenter(title).dy - tester.getCenter(row).dy).abs(),
      lessThan(2),
    );
    await _shot(tester, 'shot211-settings', 'batch211-settings.png');
    // 导航栏拖动行：字高低居中（行高 64，标签中心=行中心）。
    final navRow = find.byKey(const ValueKey('settings-nav-mine'));
    await tester.ensureVisible(navRow);
    await tester.pump(const Duration(milliseconds: 300));
    final navLabel = find.descendant(of: navRow, matching: find.byType(Text));
    expect(
      (tester.getCenter(navLabel.first).dy - tester.getCenter(navRow).dy).abs(),
      lessThan(2),
    );
    await _shot(tester, 'shot211-settings', 'batch211-settings-nav.png');
  });

  testWidgets('宝藏截图（原材质底栏）', (tester) async {
    _phone(tester);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: const RepaintBoundary(
            key: ValueKey('shot211-shelf'),
            child: LibraryScreen(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    // 底栏：图标+字整组高低居中于胶囊。
    final bar = find.byKey(const ValueKey('moli-bottom-bar'));
    final label = find.descendant(of: bar, matching: find.byType(Text)).first;
    final icon = find.descendant(of: bar, matching: find.byType(Icon)).first;
    final groupCenter =
        (tester.getTopLeft(icon).dy + tester.getBottomLeft(label).dy) / 2;
    expect((groupCenter - tester.getCenter(bar).dy).abs(), lessThan(2));
    await _shot(tester, 'shot211-shelf', 'batch211-shelf.png');
  });

  testWidgets('统计恢复节流：快速重回不重载', (tester) async {
    _phone(tester);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = _CountingRepo(db);
    addTearDown(db.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot211-stats'),
          child: StatsScreen(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    final loadsAfterEntry = repo.statsLoads;
    expect(loadsAfterEntry, greaterThan(0));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 300));
    expect(repo.statsLoads, loadsAfterEntry, reason: '60 秒内恢复不整页重载');
    await _shot(tester, 'shot211-stats', 'batch211-stats.png');
  });

  testWidgets('主题动画后台归零，前台恢复', (tester) async {
    _phone(tester);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: const MoliApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    Duration duration() => tester
        .widget<MaterialApp>(find.byType(MaterialApp))
        .themeAnimationDuration;
    expect(duration(), MoliMotion.themeSwitch);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(duration(), Duration.zero, reason: '恢复首帧日夜翻转瞬间生效不闪');
    // batch229: 淡入延后恢复，晚到的日夜翻转也不交叉淡入。
    await tester.pump(const Duration(milliseconds: 300));
    expect(duration(), Duration.zero);
    await tester.pump(const Duration(milliseconds: 400));
    expect(duration(), MoliMotion.themeSwitch);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('阅读器截图（原材质菜单底）', (tester) async {
    _phone(tester);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await tester.runAsync(() async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'batch211-book',
          title: '防闪测试书',
          author: 'Ey',
          format: 'txt',
          fileName: 'test',
          assets: [],
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [
                ContentBlock.paragraph('正文第一段，验证阅读器原材质。'),
                ContentBlock.paragraph('正文第二段。'),
              ],
            ),
          ],
        ),
      );
    });
    final book = await repo.getBook('batch211-book');
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot211-reader'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    expect(find.byType(ReaderScreen), findsOneWidget);
    await _shot(tester, 'shot211-reader', 'batch211-reader.png');
  });

  testWidgets('关于页无检测更新，有项目地址', (tester) async {
    _phone(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: const RepaintBoundary(
          key: ValueKey('shot211-about'),
          child: AboutMoliPage(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump();
    expect(find.textContaining('检测更新'), findsNothing);
    expect(find.byKey(const ValueKey('about-version')), findsOneWidget);
    final project = find.byKey(const ValueKey('about-project'));
    await tester.ensureVisible(project);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('项目地址'), findsOneWidget);
    expect(
      tester.widget<MoliActionRow>(project).onTap,
      isNotNull,
      reason: '点击进内置浏览器打开项目地址',
    );
    await _shot(tester, 'shot211-about', 'batch211-about.png');
  });

  test('扩展分组与扩展+分组数据独立', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final normal = await store.createGroup('普通组');
    final plus = await store.createGroup('增强组', plus: true);
    expect(normal, isNotNull);
    expect(plus, isNotNull);
    expect((await store.groups()).map((g) => g.name), ['普通组']);
    expect((await store.groups(plus: true)).map((g) => g.name), ['增强组']);
    await store.moveExtensionsToGroup(['a.book'], normal!.id);
    await store.moveExtensionsToGroup(['b.plus'], plus!.id, plus: true);
    expect(await store.extensionGroupIds(), {'a.book': normal.id});
    expect(await store.extensionGroupIds(plus: true), {'b.plus': plus.id});
    // 同名可分别建（互不重名冲突）。
    expect(await store.createGroup('普通组', plus: true), isNotNull);
    expect((await store.groupRow()).$1, contains('custom:${normal.id}'));
    expect(
      (await store.groupRow(plus: true)).$1,
      isNot(contains('custom:${normal.id}')),
    );
  });

  testWidgets('扩展页工具只留扩展管理/分组，扩展+页只留扩展+管理/分组', (tester) async {
    _phone(tester);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    Future<void> pumpPage(bool plus, String key) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<LibraryController>.value(value: controller),
            Provider<ExtensionStore>.value(value: store),
          ],
          child: MaterialApp(
            theme: MoliTheme.light(),
            builder: (context, navigator) =>
                RepaintBoundary(key: ValueKey(key), child: navigator),
            home: ExtensionDiscoverPage(plusOnly: plus),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byKey(const ValueKey('extension-tools')));
      await tester.pumpAndSettle();
    }

    await pumpPage(false, 'shot211-ext-tools');
    expect(find.text('扩展管理'), findsOneWidget);
    expect(find.text('扩展分组'), findsOneWidget);
    expect(find.text('扩展+管理'), findsNothing);
    expect(find.text('扩展+分组'), findsNothing);
    await _shot(tester, 'shot211-ext-tools', 'batch211-ext-tools.png');
    await tester.tap(find.text('扩展分组'));
    await tester.pumpAndSettle();
    expect(find.text('扩展分组'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    await pumpPage(true, 'shot211-plus-tools');
    expect(find.text('扩展+管理'), findsOneWidget);
    expect(find.text('扩展+分组'), findsOneWidget);
    expect(find.text('扩展管理'), findsNothing);
    expect(find.text('扩展分组'), findsNothing);
    await _shot(tester, 'shot211-plus-tools', 'batch211-plus-tools.png');
    await tester.tap(find.text('扩展+分组'));
    await tester.pumpAndSettle();
    expect(find.text('扩展+分组'), findsOneWidget);
    await _shot(tester, 'shot211-plus-tools', 'batch211-plus-groups.png');
  });

  testWidgets('加载圈槽固定高度无骨架，扩展页加载态截图', (tester) async {
    _phone(tester);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Column(children: [MoliSpinnerSlot()])),
      ),
    );
    expect(find.byKey(const ValueKey('moli-spinner-slot')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('moli-spinner-slot'))).height,
      320,
    );
    expect(find.byKey(const ValueKey('moli-skeleton-list')), findsNothing);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) => RepaintBoundary(
            key: const ValueKey('shot211-loading'),
            child: navigator,
          ),
          home: const ExtensionDiscoverPage(plusOnly: true),
        ),
      ),
    );
    // 首帧加载态：只有固定槽加载圈，没有骨架行。
    expect(find.byKey(const ValueKey('moli-skeleton-list')), findsNothing);
    await tester.pump(const Duration(milliseconds: 600));
    await _shot(tester, 'shot211-loading', 'batch211-plus-loading.png');
  });

  testWidgets('浏览记录点击直进容器：有进度续章，无进度第一章', (tester) async {
    _phone(tester);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    ParsedBook book(String id, String title) => ParsedBook(
      id: id,
      title: title,
      author: 'Ey',
      format: 'txt',
      fileName: 'test',
      assets: const [],
      chapters: [
        ParsedChapter(
          title: '第一章 起点',
          blocks: [ContentBlock.paragraph('第一章正文。')],
        ),
        ParsedChapter(
          title: '第二章 继续',
          blocks: [ContentBlock.paragraph('第二章正文。')],
        ),
      ],
    );
    await tester.runAsync(() async {
      await repo.insertParsedBook(book('hist-progress', '有进度书'));
      await repo.insertParsedBook(book('hist-fresh', '无进度书'));
      await repo.saveProgress(
        bookId: 'hist-progress',
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 0,
        percent: 0.5,
        finished: false,
      );
      final store = BrowseHistoryStore(repo);
      final now = DateTime.now().millisecondsSinceEpoch;
      await store.record(
        BrowseHistoryEntry(
          key: 'hist-progress',
          title: '有进度书',
          author: 'Ey',
          lastAt: now,
        ),
      );
      await store.record(
        BrowseHistoryEntry(
          key: 'hist-fresh',
          title: '无进度书',
          author: 'Ey',
          lastAt: now - 1000,
        ),
      );
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: BrowseHistoryPage(controller: controller),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));

    Future<void> openAndCheck(String key, String chapterTitle) async {
      await tester.tap(find.byKey(ValueKey('browse-history-$key')));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(find.byType(BookDetailScreen), findsNothing);
      expect(find.textContaining(chapterTitle), findsWidgets);
      Navigator.of(tester.element(find.byType(ReaderScreen))).pop();
      await tester.pumpAndSettle();
    }

    await openAndCheck('hist-progress', '第二章 继续');
    await openAndCheck('hist-fresh', '第一章 起点');
  });
}
