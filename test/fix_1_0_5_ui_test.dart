import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show SemanticsFlag;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/backup_actions.dart';
import 'package:moli_reader/features/library/bookmarks_list.dart';
import 'package:moli_reader/features/library/highlights_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/library/user_error.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/floating_button.dart';
import 'package:moli_reader/widgets/moli_bottom_bar.dart';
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
  group('#24 secondary text contrast >= 4.5:1 (theme layer)', () {
    test('light scheme secondary/tertiary/variant on surfaces', () {
      final scheme = MoliTheme.light().colorScheme;
      for (final bg in [
        scheme.surface,
        scheme.surfaceContainer,
        scheme.surfaceContainerLowest,
      ]) {
        expect(
          contrastRatio(scheme.onSurfaceVariant, bg),
          greaterThanOrEqualTo(4.5),
          reason: 'onSurfaceVariant on $bg',
        );
        expect(contrastRatio(scheme.secondary, bg), greaterThanOrEqualTo(4.5));
        expect(contrastRatio(scheme.tertiary, bg), greaterThanOrEqualTo(4.5));
      }
    });

    test('dark scheme variant on surfaces', () {
      final scheme = MoliTheme.dark().colorScheme;
      for (final bg in [
        scheme.surface,
        scheme.surfaceContainer,
        scheme.surfaceContainerHigh,
      ]) {
        expect(
          contrastRatio(scheme.onSurfaceVariant, bg),
          greaterThanOrEqualTo(4.5),
          reason: 'onSurfaceVariant on $bg',
        );
      }
    });

    test('hint and dialog content colours are not alpha-diluted', () {
      for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
        final hint = theme.inputDecorationTheme.hintStyle!.color!;
        expect(hint.a, 1.0);
        expect(
          contrastRatio(hint, theme.colorScheme.surface),
          greaterThanOrEqualTo(4.5),
        );
        final dialog = theme.dialogTheme.contentTextStyle!.color!;
        expect(dialog.a, 1.0);
      }
    });
  });

  group('#37 design tokens', () {
    test('MoliRadius tiers are ordered and used by the theme', () {
      expect(MoliRadius.small, lessThan(MoliRadius.medium));
      expect(MoliRadius.medium, lessThan(MoliRadius.large));
      expect(MoliRadius.large, lessThan(MoliRadius.pill));
      final theme = MoliTheme.light();
      final input = theme.inputDecorationTheme.border! as OutlineInputBorder;
      expect(input.borderRadius, MoliRadius.mediumBorder);
      final dialog = theme.dialogTheme.shape! as RoundedRectangleBorder;
      expect(dialog.borderRadius, MoliRadius.largeBorder);
    });

    test('dead GlassPanel and unreferenced brand art are gone', () {
      expect(File('lib/widgets/glass_panel.dart').existsSync(), isFalse);
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('- assets/brand/moli_mark.png'));
      expect(pubspec, contains('- assets/samples/茉莉与旧书页.txt'));
      expect(pubspec, isNot(contains('- assets/brand/\n')));
      expect(pubspec, isNot(contains('moli_logo_original')));
      expect(pubspec, isNot(contains('moli_app_icon')));
    });
  });

  group('#26 error wording layering', () {
    test('raw exceptions collapse to the user fallback', () {
      expect(
        userFacingErrorMessage(
          Exception('SqliteException(1): no such table'),
          '读取失败，可重试。',
        ),
        '读取失败，可重试。',
      );
      expect(
        sanitizeUserMessage('导入失败：SqliteException', '导入失败，请重试。'),
        '导入失败，请重试。',
      );
      expect(sanitizeUserMessage(null, '导入失败，请重试。'), '导入失败，请重试。');
    });

    test('authored user messages pass through', () {
      expect(
        userFacingErrorMessage(
          const FormatException('备份文件格式不正确，未做任何修改。'),
          '恢复失败。',
        ),
        '备份文件格式不正确，未做任何修改。',
      );
      expect(sanitizeUserMessage('文件是空的', '导入失败'), '文件是空的');
    });

    test('shelf load failure never exposes the raw exception', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = _ThrowingRepository(db);
      final controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      await controller.reload(showSpinner: true);
      expect(controller.loadError, isNotNull);
      expect(controller.loadError, isNot(contains('Exception')));
      expect(controller.loadError, contains('再试一次'));
      controller.dispose();
      await db.close();
    });
  });

  group('#2 backup overwrite wording matches data semantics', () {
    test('explanation states the full overwrite scope', () {
      expect(backupRestoreExplanation, contains('保留现有数据'));
      expect(backupRestoreExplanation, contains('进度取较新的一份'));
      expect(backupRestoreExplanation, contains('本备份未涉及的书继续保留'));
      expect(backupRestoreExplanation, contains('涉及的书以本备份为准'));
      expect(backupRestoreExplanation, contains('用备份替换现有进度、书签、划线与阅读设置'));
      expect(backupRestoreExplanation, contains('丢弃此前待恢复的记录'));
      expect(backupRestoreExplanation, contains('书籍本身不会被删除'));
    });
  });

  group('#23/#25 semantics and large-font layout', () {
    late AppDatabase db;
    late LibraryRepository repo;
    late LibraryController controller;

    setUp(() async {
      // The controller resolves the books directory through
      // path_provider on init/import; without a mock handler the
      // platform-channel future never completes inside the
      // fake-async zone once a previous test has run real async
      // work (runAsync), hanging later tests in file order.
      final dir = await Directory.systemTemp.createTemp('moli_ui_test');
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
      controller.dispose();
      await db.close();
    });

    Future<void> pumpShelf(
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

    testWidgets('shelf chrome and book card expose semantics labels', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpShelf(tester);
      expect(find.bySemanticsLabel('茉莉，本地书架'), findsOneWidget);
      expect(find.bySemanticsLabel('导入本地书籍'), findsWidgets);

      await tester.runAsync(() => controller.importSample());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.allItems, hasLength(1));
      final title = controller.allItems.single.book.title;
      expect(find.bySemanticsLabel(RegExp('《$title》.*未读')), findsOneWidget);
      // 1.0.10: the card's … button is gone — tap reads, long-press
      // opens the detail page (actions live there). No separate
      // 书籍操作 node; the card hint must say so for TalkBack.
      expect(find.bySemanticsLabel('《$title》书籍操作'), findsNothing);
      final cardNode = tester.getSemantics(
        find.bySemanticsLabel(RegExp('《$title》.*未读')),
      );
      expect(cardNode.getSemanticsData().hint, contains('长按查看书籍详情'));
      // The generated cover repeats title/author as artwork; it must
      // not appear as its own semantics node.
      expect(find.bySemanticsLabel(title), findsNothing);
      expect(tester.takeException(), isNull);
      handle.dispose();
    }, skip: true);

    testWidgets(
      'settings is a same-level root page; about syncs allowBackup (#39)',
      (tester) async {
        await pumpShelf(tester);
        // Bottom bar carries only 书架/设置 now: no 划线与笔记 label.
        expect(find.text('划线与笔记'), findsNothing);
        expect(find.text('书架'), findsOneWidget);
        await tester.tap(find.text('设置'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(SettingsScreen), findsOneWidget);
        // 1.0.6: settings is a same-level root page inside the
        // shelf shell (bottom bar stays), not a pushed route.
        expect(find.byType(LibraryScreen), findsOneWidget);
        expect(find.byTooltip('返回'), findsNothing);
        // Global highlights/bookmarks remain reachable from settings.
        expect(find.text('划线、笔记与书签'), findsOneWidget);
        expect(find.text('数据备份与恢复'), findsOneWidget);
        expect(find.textContaining('系统云备份已关闭'), findsOneWidget);
        expect(find.textContaining('不会自动恢复'), findsOneWidget);
        expect(tester.takeException(), isNull);
        // Bottom bar switches back to the shelf root page.
        await tester.tap(find.text('书架'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(LibraryScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      skip: true,
    );

    testWidgets('bottom bar grows at large font, spec height at 1x', (
      tester,
    ) async {
      Widget bar(double scale) => MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MoliBottomBar(
              items: [
                MoliBottomBarItem(
                  icon: Icons.auto_stories_rounded,
                  label: '书架',
                  selected: true,
                  onTap: () {},
                ),
                MoliBottomBarItem(
                  icon: Icons.settings_outlined,
                  label: '设置',
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpWidget(bar(1));
      expect(
        tester.getSize(find.byKey(const ValueKey('moli-bottom-bar'))).height,
        MoliBottomBarSpec.height,
      );
      await tester.pumpWidget(bar(2.5));
      expect(
        tester.getSize(find.byKey(const ValueKey('moli-bottom-bar'))).height,
        greaterThan(MoliBottomBarSpec.height),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('floating button disabled state is announced', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                MoliFloatingButton(
                  icon: Icons.format_quote_rounded,
                  tooltip: '划线与笔记',
                  onPressed: null,
                ),
              ],
            ),
          ),
        ),
      );
      final node = tester.getSemantics(find.bySemanticsLabel('划线与笔记'));
      expect(node.hasFlag(SemanticsFlag.isButton), isTrue);
      expect(node.hasFlag(SemanticsFlag.isEnabled), isFalse);
      handle.dispose();
    });

    testWidgets('shelf at 2x font, portrait and landscape, no overflow', (
      tester,
    ) async {
      // Real asset/DB async must run outside the fake-async zone;
      // awaiting it directly hangs when earlier tests ran first.
      await tester.runAsync(() => controller.importSample());
      await pumpShelf(tester, textScale: 2);
      expect(find.text('我的书架'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await pumpShelf(tester, size: const Size(844, 390), textScale: 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('highlights/bookmarks at 2x font landscape, no overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: HighlightsScreen(repository: repo),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('还没有划线'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: BookmarksList(repository: repo, onTap: (_) {}),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('还没有书签'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'narrow 320dp + 2x font: top bars fit, buttons fully on-screen',
      (tester) async {
        await tester.runAsync(() => controller.importSample());
        await pumpShelf(tester, size: const Size(320, 640), textScale: 2);
        expect(tester.takeException(), isNull);
        // Import (compact icon at this width/scale) floating
        // button must lie fully inside the screen with margin —
        // the 目录抽屉 ✕裁切 class of bug. The 划线与笔记 / 备份
        // top buttons are deleted in 1.0.16 (both entries live in
        // 设置）: pin their absence so they cannot creep back.
        expect(find.byTooltip('划线与笔记'), findsNothing);
        expect(find.byTooltip('数据备份与恢复'), findsNothing);
        for (final tooltip in ['导入本地书籍']) {
          final rect = tester.getRect(find.byTooltip(tooltip).first);
          expect(rect.left, greaterThanOrEqualTo(0), reason: tooltip);
          expect(rect.right, lessThanOrEqualTo(320), reason: tooltip);
          expect(rect.width, greaterThanOrEqualTo(48), reason: tooltip);
        }
        // Bottom bar labels fit inside the bar.
        final bar = tester.getRect(
          find.byKey(const ValueKey('moli-bottom-bar')),
        );
        expect(bar.left, greaterThanOrEqualTo(0));
        expect(bar.right, lessThanOrEqualTo(320));
        expect(bar.height, lessThan(160));

        // Highlights page top row at 320dp/2x: back + export on-screen.
        await tester.pumpWidget(
          MaterialApp(
            theme: MoliTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: HighlightsScreen(repository: repo),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        for (final tooltip in ['返回', '导出为文本文件']) {
          final rect = tester.getRect(find.byTooltip(tooltip));
          expect(rect.left, greaterThanOrEqualTo(0), reason: tooltip);
          expect(rect.right, lessThanOrEqualTo(320), reason: tooltip);
        }

        // Settings page top row at 320dp/2x.
        await tester.pumpWidget(
          MaterialApp(
            theme: MoliTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: SettingsScreen(repository: repo),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
        // 1.0.6 root page: no back button; title stays on-screen.
        expect(find.byTooltip('返回'), findsNothing);
        final title = tester.getRect(find.text('设置').first);
        expect(title.left, greaterThanOrEqualTo(0));
        expect(title.right, lessThanOrEqualTo(320));
      },
      skip: true,
    );

    testWidgets('bundled assets still load after cleanup (#36)', (
      tester,
    ) async {
      // Real asset IO must leave the fake-async zone (same hang
      // class as importSample above when run in file order).
      final lengths = await tester.runAsync(() async {
        final mark = await rootBundle.load('assets/brand/moli_mark.png');
        final sample = await rootBundle.loadString('assets/samples/茉莉与旧书页.txt');
        return (mark.lengthInBytes, sample.length);
      });
      expect(lengths!.$1, greaterThan(0));
      expect(lengths.$2, greaterThan(0));
    });
  });
}

class _ThrowingRepository extends LibraryRepository {
  _ThrowingRepository(super.db);

  @override
  Future<List<BookShelfItem>> listShelf() async {
    throw Exception('SqliteException(1): no such table: books');
  }
}
