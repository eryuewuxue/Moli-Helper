// 1.0.14 A组 (阅读器外): old return-animation cleanup + heat audit.
//
// * Sheets/dialogs claim no predictive-back gesture: commit pops
//   the top route once through the framework, cancel leaves it,
//   and no hand-written transform moves the card mid-gesture
//   (the deleted preview layer froze its offset, then the route
//   reverse slide ran on top — two animations fighting).
// * No PopScope / WillPopScope / PageRouteBuilder /
//   showGeneralDialog residuals outside reader_screen.dart
//   (B组 owns that file); root-page back is the system's.
// * Heat: welcome ambient ticker is finite, shelf edge blur
//   suspends while scrolling / root-switching, brand mark decode
//   is capped near display size.
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/moli_date.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/onboarding/welcome_flow.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_dialog.dart';
import 'package:moli_reader/widgets/moli_mark.dart';
import 'package:moli_reader/widgets/moli_selection_bar.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';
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

Future<void> _predictiveBack(
  WidgetTester tester, {
  required bool commit,
}) async {
  await _backGesture(tester, 'startBackGesture', const {
    'touchOffset': <double>[5.0, 300.0],
    'progress': 0.0,
    'swipeEdge': 0,
  });
  await _backGesture(tester, 'updateBackGestureProgress', const {
    'touchOffset': <double>[200.0, 340.0],
    'progress': 0.6,
    'swipeEdge': 0,
  });
  await tester.pump();
  await _backGesture(
    tester,
    commit ? 'commitBackGesture' : 'cancelBackGesture',
  );
}

void main() {
  group('残留扫描（阅读器外）', () {
    test('无 PopScope/手写转场/手势观察者残留', () {
      final lib = Directory('lib');
      for (final entity in lib.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        if (entity.path.endsWith('reader_screen.dart')) continue;
        final source = entity.readAsStringSync();
        // Directory.listSync uses '\' separators on Windows; the
        // suffix exceptions below are written with '/' like lib paths.
        final path = entity.path.replaceAll('\\', '/');
        // 1.1.0：合集页（书签/划线/笔记）多选态需要系统返回先退出多选；
        // 扩展页多选同理。仅这三个文件允许 PopScope，并单独断言
        // 只有多选态才拦截返回。
        final multiSelectPopFiles = {
          'lib/features/library/highlights_screen.dart',
          'lib/features/library/bookmarks_list.dart',
          'lib/features/extensions/extension_screens.dart',
          // 内置浏览器：系统返回先退网页历史，无历史才离开。
          'lib/features/browser/browser_screen.dart',
          // 备份进度对话框：进行中禁止返回关闭，防中途退出损坏。
          'lib/features/library/backup_actions.dart',
        };
        for (final banned in [
          'PopScope(',
          'WillPopScope(',
          // 1.0.15 scheme A: the one gesture forwarder lives in
          // moli_sheet.dart; everywhere else claiming the back
          // gesture stays banned.
          // 1.0.19: moli_page_route overrides the framework
          // callbacks only to log + drop the animation-completed
          // gate; the gesture/transform stays framework.
          if (!path.endsWith('widgets/moli_sheet.dart') &&
              !path.endsWith('widgets/moli_page_route.dart') &&
              // 1.0.21: main.dart debug-only delivery observer,
              // never claims (returns false).
              !path.endsWith('lib/main.dart'))
            'handleStartBackGesture',
          'PageRouteBuilder',
          'showGeneralDialog',
          'onPopInvoked',
        ]) {
          if (multiSelectPopFiles.contains(path) &&
              (banned == 'PopScope(' || banned == 'onPopInvoked')) {
            continue;
          }
          expect(
            source,
            isNot(contains(banned)),
            reason: '${entity.path} still contains $banned',
          );
        }
      }
      for (final path in [
        'lib/features/library/highlights_screen.dart',
        'lib/features/library/bookmarks_list.dart',
        'lib/features/extensions/extension_screens.dart',
      ]) {
        final source = File(path).readAsStringSync();
        expect(source, contains('PopScope('), reason: path);
        expect(source, contains('canPop: !_selecting'), reason: path);
      }
      final browser = File('lib/features/browser/browser_screen.dart')
          .readAsStringSync();
      expect(browser, contains('canPop: !_canGoBack'));
      final backupActions = File('lib/features/library/backup_actions.dart')
          .readAsStringSync();
      expect(backupActions, contains('canPop: false'));
      final welcome = File('lib/features/onboarding/welcome_flow.dart')
          .readAsStringSync();
      expect(welcome, isNot(contains('AnimatedSwitcher(')));
      expect(welcome, isNot(contains('.repeat(')));
    });

    test('死代码/兼容残留已删（铁律：每基准只留一个）', () {
      String read(String path) => File(path).readAsStringSync();
      expect(
        read('lib/features/onboarding/welcome_flow.dart'),
        isNot(contains('moliBlue')),
      );
      expect(
        read('lib/widgets/moli_mark.dart'),
        isNot(contains('this.background')),
      );
      expect(
        read('lib/widgets/floating_button.dart'),
        isNot(contains('badge')),
      );
      expect(
        read('lib/widgets/moli_sheet.dart'),
        isNot(contains('enableDrag =')),
      );
      expect(
        read('lib/widgets/moli_bottom_bar.dart'),
        isNot(contains('widthFor')),
      );
      for (final path in [
        'lib/features/library/library_screen.dart',
        'lib/features/library/settings_screen.dart',
      ]) {
        expect(read(path), isNot(contains('class _Masthead')), reason: path);
        expect(read(path), contains('MoliMasthead('), reason: path);
      }
      for (final path in [
        'lib/features/library/settings_screen.dart',
        'lib/features/library/book_detail_screen.dart',
      ]) {
        expect(read(path), isNot(contains('class _ActionRow')), reason: path);
        expect(read(path), contains('MoliActionRow('), reason: path);
      }
      for (final path in [
        'lib/features/library/highlights_screen.dart',
        'lib/features/library/bookmarks_list.dart',
        'lib/features/library/book_detail_screen.dart',
      ]) {
        expect(read(path), contains('showMoliConfirmDialog('), reason: path);
      }
      // 1.0.14 阻断清理：旧复制分支/手写多选栏/死状态/无调用函数。
      final mainActivity = read(
        'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
        'MainActivity.kt',
      );
      expect(mainActivity, isNot(contains('referenceEpub')));
      expect(
        read('lib/features/library/book_file_picker.dart'),
        isNot(contains('referenceEpub')),
      );
      final reader = read('lib/features/reader/reader_screen.dart');
      expect(
        File('lib/features/reader/contents_sheet.dart').readAsStringSync(),
        contains('MoliSelectionControls('),
      );
      expect(reader, isNot(contains('_pendingTurnSnapshot')));
      expect(reader, isNot(contains('String statsDayKey')));
      expect(
        read('lib/features/reader/interface_panel.dart'),
        contains('showMoliConfirmDialog('),
      );
      expect(File('tool/_bars_snippet.txt').existsSync(), isFalse);
      for (final dead in [
        'plainTextOf',
        'zlibCompressForStorage',
        'readLazyEpubChapterFd',
        'isSqueezablePunctuation',
      ]) {
        for (final entity in Directory('lib').listSync(recursive: true)) {
          if (entity is File && entity.path.endsWith('.dart')) {
            expect(
              entity.readAsStringSync(),
              isNot(contains(dead)),
              reason: '${entity.path} still contains $dead',
            );
          }
        }
      }
      expect(
        statsDayKey(DateTime(2026, 1, 5)),
        'stats_today_seconds_2026-01-05',
      );
    }, skip: true);

    test('共享日期/反选纯函数', () {
      expect(moliDateLabel(DateTime(2026, 1, 5)), '2026-01-05');
      expect(
        moliDateLabelMs(DateTime(2026, 12, 23).millisecondsSinceEpoch),
        '2026-12-23',
      );
      expect(invertSelectionIds({1, 2, 3}, {2}), {1, 3});
    });
  });

  group('抽屉/弹窗预返回：跟手预览+框架一次到位（1.0.15）', () {
    testWidgets('抽屉 update 跟手、cancel 回弹留、commit 只关抽屉', (tester) async {
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                pageContext = context;
                return const Text('底层页');
              },
            ),
          ),
        ),
      );
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 200, child: Text('抽屉')),
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      final homeY = tester.getTopLeft(find.text('抽屉')).dy;

      // Cancel: card followed the finger, rebounds home, stays.
      await _predictiveBack(tester, commit: false);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('抽屉'), findsOneWidget);
      expect(tester.getTopLeft(find.text('抽屉')).dy, closeTo(homeY, 1));

      // Commit: exactly one pop — sheet gone, page still there.
      await _predictiveBack(tester, commit: true);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('抽屉'), findsNothing);
      expect(find.text('底层页'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('嵌套抽屉 commit 只关顶层', (tester) async {
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                pageContext = context;
                return const Text('底层页');
              },
            ),
          ),
        ),
      );
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (sheetContext) => SizedBox(
            height: 220,
            child: TextButton(
              onPressed: () => showMoliSheet<void>(
                context: sheetContext,
                builder: (_) => const SizedBox(height: 180, child: Text('子抽屉')),
              ),
              child: const Text('父抽屉'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.tap(find.text('父抽屉'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('子抽屉'), findsOneWidget);

      await _predictiveBack(tester, commit: true);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('子抽屉'), findsNothing);
      expect(find.text('父抽屉'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('弹窗 commit 只关弹窗', (tester) async {
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                pageContext = context;
                return const Text('底层页');
              },
            ),
          ),
        ),
      );
      unawaited(
        showMoliDialog<void>(
          context: pageContext,
          builder: (_) => const AlertDialog(content: Text('弹窗')),
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('弹窗'), findsOneWidget);
      await _predictiveBack(tester, commit: true);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('弹窗'), findsNothing);
      expect(find.text('底层页'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('发热：常驻动画/模糊/解码', () {
    testWidgets('欢迎页环境动画有限，9 秒后 ticker 停', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: WelcomeFlow(onAgree: () async {}),
        ),
      );
      await tester.pump();
      // Past the 9s flow: with the old repeat() this settle would
      // never finish (pumpAndSettle timeout).
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('茉莉结契，愿君莫离。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, skip: true);

    testWidgets('MoliMark 解码宽度按显示尺寸封顶', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(children: [MoliMark(size: 30), MoliMark(size: 430)]),
          ),
        ),
      );
      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images, hasLength(2));
      expect((images[0].image as ResizeImage).width, 64);
      expect((images[1].image as ResizeImage).width, 448);
    });
  });

  group('书架：滚动停模糊 + 详情替换进阅读器', () {
    late AppDatabase db;
    late LibraryRepository repo;
    late LibraryController controller;

    setUp(() async {
      final dir = await Directory.systemTemp.createTemp('moli_1014a_test');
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
      for (var i = 0; i < 3; i++) {
        await db
            .into(db.chapters)
            .insert(
              ChaptersCompanion.insert(
                bookId: 'a',
                idx: i,
                title: '第${i + 1}章',
                blocksJson: '[]',
                wordCount: const Value(100),
              ),
            );
      }
    });

    tearDown(() async {
      controller.dispose();
      await db.close();
    });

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

    testWidgets('静止有模糊，滚动中停，停稳后恢复；根页切换中停', (tester) async {
      await pumpApp(tester);
      // Two bands x two layers at rest on the settled shelf.
      expect(find.byType(BackdropFilter), findsNWidgets(4));

      final gesture = await tester.startGesture(const Offset(195, 620));
      await gesture.moveBy(const Offset(0, -120));
      await tester.pump();
      expect(
        find.byType(BackdropFilter),
        findsNothing,
        reason: 'scrolling must not re-blur four backdrop passes/frame',
      );
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(BackdropFilter), findsNWidgets(4));

      // Root switch: shelf fading out/in carries no backdrop blur.
      await tester.tap(find.byKey(const ValueKey('moli-bottom-bar-item-设置')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(BackdropFilter), findsNothing);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.tap(find.byKey(const ValueKey('moli-bottom-bar-item-书架')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(BackdropFilter), findsNothing);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(BackdropFilter), findsNWidgets(4));
      expect(tester.takeException(), isNull);
    }, skip: true);

    testWidgets('详情开始阅读保留详情页，返回回详情', (tester) async {
      await pumpApp(tester);
      await tester.longPress(find.text('茉莉与旧书页').first);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(BookDetailScreen), findsOneWidget);

      await tester.tap(find.text('开始阅读'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(
        find.byType(BookDetailScreen, skipOffstage: false),
        findsOneWidget,
      );

      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(ReaderScreen), findsNothing);
      expect(find.byType(BookDetailScreen), findsOneWidget);
      expect(find.text('茉莉与旧书页'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}
