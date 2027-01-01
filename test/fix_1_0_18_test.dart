// 1.0.18: page transition 200ms (asserted in fix_1_0_17 file),
// SnackBar 1.2s + day/night theme + raised position, sheet scrim
// first-frame flash, fixed single header/footer with live info,
// cover = whole opaque page over stationary old page.
import 'dart:math' as math;

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/custom_background.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';
import 'package:moli_reader/widgets/moli_snackbar.dart';
import 'package:provider/provider.dart';

double _contrast(Color a, Color b) {
  double lum(Color c) {
    double f(double v) =>
        v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4) as double;
    return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
  }

  final la = lum(a), lb = lum(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late LibraryRepository repo;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });
  tearDown(() async => db.close());

  ParsedChapter chapter(int c, String title, int paragraphs) => ParsedChapter(
    title: title,
    blocks: [
      for (var i = 0; i < paragraphs; i++)
        ContentBlock.paragraph(
          '标记$c-$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
          '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
          '又忍不住再读一遍，心里想着明天要去的地方和要见的人。',
        ),
    ],
  );

  Future<void> openReader(
    WidgetTester tester,
    String id,
    PageTurnMode mode, {
    ReaderSettings? settings,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await repo.setSetting(
        'reader_settings',
        (settings ?? ReaderSettings(pageTurnMode: mode)).encode(),
      );
      await repo.insertParsedBook(
        ParsedBook(
          id: id,
          title: '茉莉测试书',
          author: '作者',
          format: 'txt',
          fileName: 'test.txt',
          chapters: [chapter(1, '第一章 甲', 40), chapter(2, '第二章 乙', 40)],
        ),
      );
    });
    final book = await repo.getBook(id);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderScreen(book: book!, repository: repo),
      ),
    );
    await tester.pump();
    // Chunked pagination (1.0.19) settles over several frames.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(ReaderScreen), findsOneWidget);
  }

  final footerRe = RegExp(r'^(\d+)/(\d+)$');
  List<String> footers(WidgetTester tester) => [
    for (final e in find.byType(Text).evaluate())
      if (footerRe.hasMatch((e.widget as Text).data ?? ''))
        (e.widget as Text).data!,
  ];

  test('所有应用内动画统一 250ms 令牌', () {
    for (final d in [
      MoliMotion.fast,
      MoliMotion.normal,
      MoliMotion.slow,
      MoliMotion.themeSwitch,
      MoliMotion.pageTransition,
    ]) {
      expect(d, const Duration(milliseconds: 250));
    }
  });

  test('SnackBar 日夜主题对比度与位置令牌', () {
    for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
      final s = theme.snackBarTheme;
      expect(s.behavior, SnackBarBehavior.floating);
      expect(s.insetPadding!.bottom, 96);
      expect(
        _contrast(s.backgroundColor!, s.contentTextStyle!.color!),
        greaterThanOrEqualTo(4.5),
      );
    }
    expect(
      MoliTheme.light().snackBarTheme.backgroundColor,
      isNot(MoliTheme.dark().snackBarTheme.backgroundColor),
    );
  });

  testWidgets('SnackBar 1.2 秒消失且位置抬高', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (c) {
            ctx = c;
            return const Scaffold(body: SizedBox.expand());
          },
        ),
      ),
    );
    showMoliSnackBar(ctx, '已保存');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(SnackBar), findsOneWidget);
    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(bar.duration, const Duration(milliseconds: 1200));
    final rect = tester.getRect(find.text('已保存'));
    expect(844 - rect.bottom, greaterThanOrEqualTo(90));
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('抽屉进入 scrim 首帧不闪：alpha 从 0 单调升', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (c) {
              ctx = c;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    showMoliSheet<void>(
      context: ctx,
      builder: (_) => const SizedBox(height: 300, child: Text('面板')),
    );
    final alphas = <double>[];
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final barriers = find.byWidgetPredicate(
        (w) => w is ModalBarrier && w.color != null,
      );
      if (barriers.evaluate().isNotEmpty) {
        alphas.add(tester.widget<ModalBarrier>(barriers.last).color!.a);
      }
    }
    expect(alphas.first, lessThan(0.05), reason: '首帧不得全 alpha 闪: $alphas');
    for (var i = 1; i < alphas.length; i++) {
      expect(
        alphas[i],
        greaterThanOrEqualTo(alphas[i - 1] - 0.001),
        reason: 'alpha 单调: $alphas',
      );
    }
    expect(alphas.last, closeTo(0.34, 0.01));
  });

  testWidgets('覆盖翻页中途：整页（含页眉页脚）盖住当前页', (tester) async {
    await openReader(tester, 'cover', PageTurnMode.cover);
    final gesture = await tester.startGesture(const Offset(300, 420));
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    // 1.0.19 semantics: the incoming WHOLE page (background +
    // header + footer) covers the current one, so mid-turn two
    // complete footers exist with different page numbers.
    final mid = footers(tester).toSet();
    expect(mid.length, greaterThanOrEqualTo(2), reason: '$mid');
    // Incoming whole page carries its own opaque background layer
    // (plus the fixed global one): old page cannot double-expose.
    expect(find.byType(ReaderBackgroundLayer), findsWidgets);
    expect(
      find.byType(ReaderBackgroundLayer).evaluate().length,
      greaterThanOrEqualTo(2),
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 800));
    expect(tester.takeException(), isNull);
  });

  testWidgets('上下滚动：连续无吸附、页眉页脚固定遮挡、信息实时', (tester) async {
    await openReader(tester, 'vertical', PageTurnMode.vertical);
    final before = footers(tester);
    expect(before, hasLength(1));
    // Continuous free scroll: clamping physics, no page snap.
    final pageView = tester.widget<PageView>(find.byType(PageView));
    expect(pageView.physics, isA<ClampingScrollPhysics>());
    expect(pageView.physics, isNot(isA<PageScrollPhysics>()));
    final footerRectBefore = tester.getRect(find.text(before.single));
    final gesture = await tester.startGesture(const Offset(195, 600));
    for (var i = 0; i < 13; i++) {
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final during = footers(tester);
    expect(during, hasLength(1));
    // Info already follows the real position mid-scroll (not on
    // settle): dragged past half a page, footer shows next page.
    expect(during.single, isNot(before.single));
    // Chrome itself did not move.
    expect(tester.getRect(find.text(during.single)), footerRectBefore);
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 800));
    expect(tester.takeException(), isNull);
  });

  testWidgets('书架长书名单行省略，进度条与%保留（网格）', (tester) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('moli_1018_shelf'),
    );
    addTearDown(() => dir!.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => dir!.path,
        );
    const longTitle = '这是一本名字特别特别长的书长到一行绝对放不下还要继续长下去的书';
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'long',
            title: longTitle,
            author: const Value('作者'),
            format: 'txt',
            fileName: 'long.txt',
            totalWords: const Value(123456),
            addedAt: 1000,
            lastOpenedAt: const Value(2000),
          ),
        );
    for (var i = 0; i < 3; i++) {
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: 'long',
              idx: i,
              title: '第${i + 1}章',
              blocksJson: '[]',
              wordCount: const Value(100),
            ),
          );
    }
    await repo.saveProgress(
      bookId: 'long',
      chapterIndex: 1,
      blockIndex: 0,
      charOffset: 0,
      percent: 0.42,
      finished: false,
    );
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: const MoliApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    // Grid card title: one line + ellipsis.
    final titles = find
        .byType(Text)
        .evaluate()
        .map((e) => e.widget as Text)
        .where((w) => w.data == longTitle && w.style?.fontSize == 15)
        .toList();
    expect(titles, isNotEmpty);
    for (final title in titles) {
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
    }
    // Progress bar and percent both present.
    expect(find.byType(LinearProgressIndicator), findsWidgets);
    expect(find.textContaining('42%'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('页眉页脚同字号不缩放，超长省略，电量图标横向', (tester) async {
    await openReader(
      tester,
      'bigchrome',
      PageTurnMode.slide,
      settings: const ReaderSettings(headerFontSize: 30, footerFontSize: 30),
    );
    // batch237 supersedes 1.0.18 shrink-to-fit: long header text
    // ellipsizes at the configured size instead of scaling down
    // below the footer size.
    final srcSlot = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    final slot = srcSlot.substring(
      srcSlot.indexOf('Widget _slot('),
      srcSlot.indexOf('Widget _row('),
    );
    expect(slot, isNot(contains('FittedBox')));
    expect(slot, isNot(contains('BoxFit.scaleDown')));
    expect(slot, contains('TextOverflow.ellipsis'));
    expect(tester.takeException(), isNull);
    // Battery glyph horizontal (1.0.20 supersedes 1.0.18): the
    // Material battery_* glyphs are vertical, rotated 90° CW so
    // the cap is on the right and fill runs left-to-right.
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src.contains('RotatedBox'), isTrue);
    expect(src.contains('quarterTurns: 1'), isTrue);
    expect(src.contains('Icons.battery_'), isTrue);
  });

  test('directory chapter jump lands directly, no turn animation', () {
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src, contains('bool directJump = false'));
    expect(src, contains('!directJump &&'));
    expect(
      src,
      contains('onSelectChapter: (i) => _goToChapter(i, directJump: true)'),
    );
    // Tap/swipe crossings keep the animation (no directJump there).
    expect(src, contains('resetTurnQueue: false,\n            );'));
  });
}
