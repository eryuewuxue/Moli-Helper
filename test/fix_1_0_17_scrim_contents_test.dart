// 1.0.17: (a) sheet/dialog scrim lives on the route barrier —
// outside the transition subtree — so predictive back and the
// enter/exit animations transform only the panel; the scrim
// stays full-screen and only fades. (b) The detail page 目录
// opens the reader's own ContentsSheet （目录|书签|划线|笔记）
// and picks open the reader at the chapter/bookmark/highlight
// anchor.
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/reader/contents_sheet.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_dialog.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';
import 'package:moli_reader/widgets/moli_snackbar.dart';
import 'package:provider/provider.dart';

Future<void> _backGesture(
  WidgetTester tester,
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

Future<void> _startBack(WidgetTester tester) =>
    _backGesture(tester, 'startBackGesture', const <String, dynamic>{
      'touchOffset': <double>[5.0, 300.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });

Future<void> _updateBack(WidgetTester tester, double progress) =>
    _backGesture(tester, 'updateBackGestureProgress', <String, dynamic>{
      'touchOffset': <double>[5.0 + progress * 300, 340.0],
      'progress': progress,
      'swipeEdge': 0,
    });

Finder _scrim() => find.byWidgetPredicate(
  (w) => w is ModalBarrier && w.color != null && w.color!.a > 0,
);

double _scrimAlpha(WidgetTester tester) =>
    tester.widget<ModalBarrier>(_scrim().last).color!.a;

void _expectScrimFullScreen(WidgetTester tester) {
  final size = tester.view.physicalSize / tester.view.devicePixelRatio;
  expect(tester.getRect(_scrim().last), Offset.zero & size);
}

void main() {
  Future<BuildContext> pumpHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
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
              return const Text('底层');
            },
          ),
        ),
      ),
    );
    return pageContext;
  }

  testWidgets('抽屉进入/预返回/退出：scrim 全屏只淡，面板单独变换', (tester) async {
    final pageContext = await pumpHome(tester);
    unawaited(
      showMoliSheet<void>(
        context: pageContext,
        builder: (_) => const SizedBox(height: 200, child: Text('抽屉面板')),
      ),
    );
    // Mid-entrance: scrim already full-screen, alpha mid-fade.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    _expectScrimFullScreen(tester);
    expect(_scrimAlpha(tester), inInclusiveRange(0.01, 0.33));
    await tester.pumpAndSettle();
    _expectScrimFullScreen(tester);
    expect(_scrimAlpha(tester), closeTo(0.34, 0.001));
    final restWidth = tester.getRect(find.text('抽屉面板')).width;

    // Predictive back half-way: panel shrinks, scrim does not.
    await _startBack(tester);
    await _updateBack(tester, 0.5);
    await tester.pump();
    _expectScrimFullScreen(tester);
    expect(_scrimAlpha(tester), lessThan(0.34));
    expect(_scrimAlpha(tester), greaterThan(0));
    expect(tester.getRect(find.text('抽屉面板')).width, lessThan(restWidth));

    // Cancel: everything settles back, scrim alpha restored.
    await _backGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    _expectScrimFullScreen(tester);
    expect(_scrimAlpha(tester), closeTo(0.34, 0.001));
    expect(find.text('抽屉面板'), findsOneWidget);

    // Commit: closes once.
    await _startBack(tester);
    await _updateBack(tester, 0.5);
    await tester.pump();
    await _backGesture(tester, 'commitBackGesture');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    if (_scrim().evaluate().isNotEmpty) {
      _expectScrimFullScreen(tester);
    }
    await tester.pumpAndSettle();
    expect(find.text('抽屉面板'), findsNothing);
  });

  testWidgets('弹窗预返回：scrim 全屏只淡', (tester) async {
    final pageContext = await pumpHome(tester);
    unawaited(
      showMoliDialog<void>(
        context: pageContext,
        builder: (_) => const AlertDialog(content: Text('弹窗面板')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    _expectScrimFullScreen(tester);
    await tester.pumpAndSettle();
    expect(_scrimAlpha(tester), closeTo(0.34, 0.001));
    await _startBack(tester);
    await _updateBack(tester, 0.5);
    await tester.pump();
    _expectScrimFullScreen(tester);
    expect(_scrimAlpha(tester), lessThan(0.34));
    await _backGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(_scrimAlpha(tester), closeTo(0.34, 0.001));
    expect(find.text('弹窗面板'), findsOneWidget);
  });

  testWidgets('嵌套抽屉预返回提交只关顶层，scrim 仍全屏', (tester) async {
    final pageContext = await pumpHome(tester);
    unawaited(
      showMoliSheet<void>(
        context: pageContext,
        builder: (sheetContext) => SizedBox(
          height: 200,
          child: TextButton(
            onPressed: () => showMoliSheet<void>(
              context: sheetContext,
              builder: (_) => const SizedBox(height: 160, child: Text('内层抽屉')),
            ),
            child: const Text('开内层'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('开内层'));
    await tester.pumpAndSettle();
    expect(find.text('内层抽屉'), findsOneWidget);
    await _startBack(tester);
    await _updateBack(tester, 0.5);
    await tester.pump();
    _expectScrimFullScreen(tester);
    await _backGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('内层抽屉'), findsNothing);
    expect(find.text('开内层'), findsOneWidget);
    _expectScrimFullScreen(tester);
    expect(_scrimAlpha(tester), closeTo(0.34, 0.001));
  });

  testWidgets('抽屉内短提示走 SnackBar 且在顶层显示', (tester) async {
    final pageContext = await pumpHome(tester);
    unawaited(
      showMoliSheet<void>(
        context: pageContext,
        builder: (sheetContext) => SizedBox(
          height: 200,
          child: TextButton(
            onPressed: () => showMoliSnackBar(sheetContext, '抽屉内提示'),
            child: const Text('发提示'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('发提示'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text('抽屉内提示'), findsOneWidget);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  test('所有动画统一 medium1 250ms（1.0.19）', () {
    expect(MoliMotion.pageTransition, Durations.medium1);
    expect(MoliMotion.pageTransition.inMilliseconds, 250);
    expect(MoliMotion.fast, Durations.medium1);
    expect(MoliMotion.normal, Durations.medium1);
    expect(MoliMotion.slow, Durations.medium1);
    expect(MoliMotion.themeSwitch, Durations.medium1);
    for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
      final builders = theme.pageTransitionsTheme.builders;
      final android = builders[TargetPlatform.android]!;
      final windows = builders[TargetPlatform.windows]!;
      final linux = builders[TargetPlatform.linux]!;
      expect(android, isA<PredictiveBackPageTransitionsBuilder>());
      expect(android.transitionDuration, Durations.medium1);
      expect(android.reverseTransitionDuration, Durations.medium1);
      expect(windows.transitionDuration, Durations.medium1);
      expect(linux.transitionDuration, Durations.medium1);
    }
  });

  test('旧顶部胶囊 toast 零残留', () {
    expect(File('lib/widgets/moli_toast.dart').existsSync(), isFalse);
    final lib = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .map((f) => f.readAsStringSync())
        .join();
    for (final gone in ['MoliToast', 'moli-toast', 'showMoliToast']) {
      expect(lib, isNot(contains(gone)), reason: 'lib keeps $gone');
    }
    expect(lib, contains('ScaffoldMessenger'));
    expect(lib, contains('hideCurrentSnackBar'));
  });

  group('详情目录复用阅读器 ContentsSheet', () {
    late AppDatabase db;
    late LibraryRepository repo;
    late LibraryController controller;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
      controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'a',
              title: '茉莉与旧书页',
              author: const Value('沈知白'),
              format: 'txt',
              fileName: 'a.txt',
              totalWords: const Value(123456),
              addedAt: 1000,
            ),
          );
      const chapters = <(String, String)>[
        ('第一卷 风起', 'volume'),
        ('第一章 初见', 'chapter'),
        ('第二章 夜话', 'chapter'),
        ('第三章 远行', 'chapter'),
      ];
      for (var i = 0; i < chapters.length; i++) {
        await db
            .into(db.chapters)
            .insert(
              ChaptersCompanion.insert(
                bookId: 'a',
                idx: i,
                title: chapters[i].$1,
                blocksJson: '[]',
                wordCount: const Value(100),
                kind: Value(chapters[i].$2),
              ),
            );
      }
      await repo.saveProgress(
        bookId: 'a',
        chapterIndex: 2,
        blockIndex: 0,
        charOffset: 0,
        percent: 0.42,
        finished: false,
      );
      await repo.addBookmark(
        bookId: 'a',
        chapterIndex: 3,
        blockIndex: 5,
        charOffset: 42,
        chapterTitle: '第三章 远行',
        excerpt: '书签摘录',
      );
      await repo.addHighlight(
        bookId: 'a',
        chapterIndex: 1,
        blockIndex: 7,
        startOffset: 11,
        endOffset: 15,
        excerpt: '划线摘录',
        colorArgb: 0xFFFFD54F,
        note: '一条笔记',
      );
      await controller.reload();
    });

    tearDown(() async {
      controller.dispose();
      await db.close();
    });

    testWidgets('四页切换，点章/书签/划线定位进阅读器', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final picks = <(int, int?, int?)>[];
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: BookDetailScreen(
              bookId: 'a',
              onRead: (_) {},
              onReadChapter: (item, chapter, {block, offset}) =>
                  picks.add((chapter, block, offset)),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      Future<void> openToc() async {
        await tester.tap(find.byKey(const ValueKey('detail-toc-button')));
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(milliseconds: 100));
          if (find.byType(ContentsSheet).evaluate().isNotEmpty) break;
        }
        await tester.pump(const Duration(milliseconds: 400));
        // Same component as the reader, four tabs (1.0.22).
        expect(find.byType(ContentsSheet), findsOneWidget);
        expect(find.text('目录'), findsWidgets);
        expect(find.text('书签'), findsWidgets);
        expect(find.text('划线'), findsWidgets);
        expect(find.text('笔记'), findsWidgets);
      }

      // Chapter pick.
      await openToc();
      expect(find.text('第二章 夜话'), findsOneWidget);
      await tester.tap(find.text('第三章 远行'));
      await tester.pumpAndSettle();
      expect(picks, [(3, null, null)]);

      // Bookmark pick carries its anchor.
      await openToc();
      await tester.tap(
        find.ancestor(of: find.text('书签'), matching: find.byType(ChoiceChip)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('书签摘录'));
      await tester.pumpAndSettle();
      expect(picks.last, (3, 5, 42));

      // Highlight pick carries its anchor. The seeded highlight
      // carries a note, so since the 1.0.23 disjoint split it
      // lives on the 笔记 page, not 划线.
      await openToc();
      await tester.tap(
        find.ancestor(of: find.text('笔记'), matching: find.byType(ChoiceChip)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('划线摘录'));
      await tester.pumpAndSettle();
      expect(picks.last, (1, 7, 11));
      expect(tester.takeException(), isNull);
    });

    testWidgets('书架导入加号保持原位（顶部浮栏最右）', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: const LibraryScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final rect = tester.getRect(
        find.byKey(const ValueKey('shelf-import-button')),
      );
      // Original spot (1.0.15 and before, unchanged in 1.0.16):
      // top floating bar, right edge at the bar's right padding,
      // same row as the logo capsule.
      expect(rect.right, closeTo(390 - 18, 1));
      expect(rect.top, lessThan(80));
      expect(rect.height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
    }, skip: true);
  });
}
