import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/widgets/moli_dialog.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

/// 1.1.0 reader defect fixes: true refresh with a small in-button spinner
/// (no toast), edit-then-reload via cache eviction, symmetric day/night
/// palette fade from the first frame, slider tracks without tick dots, and
/// dark dialog/sheet surfaces taken from the theme.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('reader 1.1.0 fixes', () {
    late AppDatabase db;
    late LibraryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });

    tearDown(() async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel(readerNativeChannelName),
        null,
      );
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      MoliAppearance.mode.value = MoliAppearanceMode.system;
      await db.close();
    });

    ParsedChapter chapter(int c, int paragraphs) {
      return ParsedChapter(
        title: '第${c + 1}章',
        blocks: [
          for (var i = 0; i < paragraphs; i++)
            ContentBlock.paragraph(
              '标记$c-$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
              '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
              '又忍不住再读一遍，心里想着明天要去的地方和要见的人。',
            ),
        ],
      );
    }

    Future<void> settle(WidgetTester tester, [int ms = 600]) async {
      var remaining = ms;
      while (remaining > 0) {
        final step = remaining > 50 ? 50 : remaining;
        await tester.pump(Duration(milliseconds: step));
        remaining -= step;
      }
      await tester.pump(const Duration(milliseconds: 60));
    }

    Future<void> openReader(WidgetTester tester, String id) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await repo.insertParsedBook(
          ParsedBook(
            id: id,
            title: '茉莉测试书',
            author: '作者',
            format: 'txt',
            fileName: 'test.txt',
            chapters: [chapter(0, 16)],
          ),
        );
      });
      final book = await repo.getBook(id);
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(key: UniqueKey(), book: book!, repository: repo),
        ),
      );
      await tester.pump();
      await settle(tester, 400);
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    Future<void> openMenu(WidgetTester tester) async {
      await tester.tapAt(const Offset(195, 420));
      await settle(tester);
    }

    testWidgets(
      'refresh shows a small spinner, re-reads the chapter, keeps the page and never toasts',
      (tester) async {
        await openReader(tester, 'refresh');
        expect(find.textContaining('标记0-0'), findsWidgets);

        // Change the stored chapter behind the reader's back: exactly the
        // situation where a stale _chapterContentCache hides the new text.
        await tester.runAsync(
          () => repo.replaceChapterContent('refresh', 0, [
            ContentBlock.paragraph('刷新后的新正文，来自仓库重读。'),
          ]),
        );
        expect(find.textContaining('刷新后的新正文'), findsNothing);

        await openMenu(tester);
        await tester.tap(find.byKey(const ValueKey('reader-refresh')));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('reader-refresh-spinner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('reader-page-refreshing')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('reader-page-refreshing')),
            matching: find.byType(MoliPageSpinner),
          ),
          findsOneWidget,
        );
        // The top-bar button must not carry the loading spinner any more.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('reader-refresh')),
            matching: find.byKey(const ValueKey('reader-refresh-spinner')),
          ),
          findsNothing,
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.byKey(const ValueKey('reader-refresh-spinner')),
          findsOneWidget,
        );

        await settle(tester, 900);
        expect(
          find.byKey(const ValueKey('reader-refresh-spinner')),
          findsNothing,
        );
        expect(find.textContaining('刷新后的新正文'), findsWidgets);
        expect(find.textContaining('标记0-0'), findsNothing);
        // 1.1.0: the refresh no longer confirms with a toast/dialog.
        expect(find.text('已刷新'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('edited chapter text is visible right after saving', (
      tester,
    ) async {
      await openReader(tester, 'edit');
      await openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('reader-more')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('reader-edit-content')));
      await settle(tester);
      expect(find.byKey(const ValueKey('reader-edit-field')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('reader-edit-field')),
        '编辑后的新正文，应当立即显示。',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('reader-edit-save')));
      await settle(tester, 1200);
      expect(find.textContaining('编辑后的新正文，应当立即显示。'), findsWidgets);
      expect(find.textContaining('标记0-0'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('edit dialog restore-original needs confirm and resets text', (
      tester,
    ) async {
      await openReader(tester, 'edit');
      await openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('reader-more')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('reader-edit-content')));
      await settle(tester);
      final field = find.byKey(const ValueKey('reader-edit-field'));
      final original = tester.widget<TextField>(field).controller!.text;
      // 恢复原文常驻可点击（未改动也不变灰）。
      final restore = find.byKey(const ValueKey('reader-edit-restore'));
      expect(tester.widget<TextButton>(restore).onPressed, isNotNull);
      await tester.enterText(field, '改动后的正文');
      await tester.pump();
      expect(tester.widget<TextButton>(restore).onPressed, isNotNull);
      // 二次确认：取消保留改动。
      await tester.tap(restore);
      await settle(tester);
      expect(find.text('恢复原文？'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await settle(tester);
      expect(tester.widget<TextField>(field).controller!.text, '改动后的正文');
      // 确认恢复：回到原文，按钮仍常驻可点。
      await tester.tap(restore);
      await settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('reader-edit-restore-confirm')),
      );
      await settle(tester);
      expect(tester.widget<TextField>(field).controller!.text, original);
      expect(tester.widget<TextButton>(restore).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'day/night paints the target reader palette immediately in both directions',
      (tester) async {
        MoliAppearance.mode.value = MoliAppearanceMode.light;
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() async {
          await repo.insertParsedBook(
            ParsedBook(
              id: 'nightfade',
              title: '茉莉测试书',
              author: '作者',
              format: 'txt',
              fileName: 'test.txt',
              chapters: [chapter(0, 16)],
            ),
          );
        });
        final book = await repo.getBook('nightfade');
        final readerKey = GlobalKey();
        await tester.pumpWidget(
          ValueListenableBuilder<MoliAppearanceMode>(
            valueListenable: MoliAppearance.mode,
            builder: (context, mode, _) => MaterialApp(
              theme: MoliTheme.light(),
              darkTheme: MoliTheme.dark(),
              themeMode: mode.themeMode,
              home: ReaderScreen(key: readerKey, book: book!, repository: repo),
            ),
          ),
        );
        await settle(tester, 500);
        Color scaffoldColor() => tester
            .widget<Scaffold>(
              find.descendant(
                of: find.byType(ReaderScreen),
                matching: find.byType(Scaffold),
              ),
            )
            .backgroundColor!;
        const lightBg = Color(0xFFFCFCFA); // 素白
        expect(scaffoldColor(), lightBg);
        await openMenu(tester);

        // White -> black. The reader endpoint must be visible on the first
        // frames, rather than waiting for the surrounding app theme to flip.
        await tester.tap(find.byTooltip('切换到夜间模式'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        final toDark = scaffoldColor();
        expect(toDark, isNot(lightBg));
        expect(
          toDark,
          MoliSemanticColors.dark.paper,
          reason: 'the reader must use the final night palette immediately',
        );
        await settle(tester, 700);
        expect(MoliAppearance.mode.value, MoliAppearanceMode.dark);
        expect(scaffoldColor(), MoliSemanticColors.dark.paper);

        // Black -> white uses the same immediate endpoint behaviour.
        await tester.tap(find.byTooltip('切换到日间模式'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        final toLight = scaffoldColor();
        expect(toLight, isNot(MoliSemanticColors.dark.paper));
        expect(toLight, lightBg);
        await settle(tester, 700);
        expect(MoliAppearance.mode.value, MoliAppearanceMode.light);
        expect(scaffoldColor(), lightBg);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('interface sliders draw no division tick dots and still step', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var current = const ReaderSettings();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ReaderInterfacePanel(
                settings: current,
                onChanged: (next) => setState(() => current = next),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('行距'), findsOneWidget);
      final sliders = tester.widgetList<Slider>(find.byType(Slider)).toList();
      expect(sliders.length, greaterThanOrEqualTo(4));
      for (final slider in sliders) {
        expect(
          slider.divisions,
          isNull,
          reason: '1.1.0 removes the tick-dot track from every slider',
        );
      }
      final lineHeight = sliders.firstWhere(
        (s) => s.min == 1.4 && s.max == 2.4,
      );
      lineHeight.onChanged!(1.83);
      await tester.pump();
      expect(current.lineHeight, closeTo(1.8, 0.0001));
      expect(tester.takeException(), isNull);
    });

    final footerRe = RegExp(r'^(\d+)/(\d+)$');
    int settledPage(WidgetTester tester) {
      final found = <({int page, double left})>[];
      for (final element in find.byType(Text).evaluate()) {
        final match = footerRe.firstMatch((element.widget as Text).data ?? '');
        if (match == null) continue;
        final box = element.renderObject! as RenderBox;
        found.add((
          page: int.parse(match.group(1)!),
          left: box.localToGlobal(Offset.zero).dx,
        ));
      }
      expect(found, isNotEmpty, reason: 'reader footer page indicator');
      found.sort((a, b) => a.left.abs().compareTo(b.left.abs()));
      return found.first.page;
    }

    Future<void> pointerTap(WidgetTester tester, Offset at, int pointer) async {
      final gesture = await tester.startGesture(at, pointer: pointer);
      await tester.pump(const Duration(milliseconds: 30));
      await gesture.up();
      await settle(tester, 700);
    }

    testWidgets(
      'a long press never leaves the next same-pointer taps swallowed (page stays turnable)',
      (tester) async {
        await openReader(tester, 'gesture-longpress');
        final before = settledPage(tester);

        // Android reuses pointer id 0 (here 7) for every single-finger touch.
        final longPress = await tester.startGesture(
          const Offset(195, 420),
          pointer: 7,
        );
        await tester.pump(const Duration(milliseconds: 650));
        await longPress.up();
        await settle(tester, 500);

        // The first tap after the long press may only dismiss a selection;
        // the following tap must be able to turn a page again.
        await pointerTap(tester, const Offset(360, 420), 7);
        await pointerTap(tester, const Offset(360, 420), 7);
        expect(
          settledPage(tester),
          greaterThan(before),
          reason:
              'tap-to-turn must survive a long press on the same pointer id',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a pointer whose up was lost (lifecycle interruption) never leaves the reader tap-dead',
      (tester) async {
        await openReader(tester, 'gesture-lost-up');
        final before = settledPage(tester);

        // Down with no matching up: the system swallowed it (shade, switcher).
        final lost = await tester.startGesture(
          const Offset(195, 420),
          pointer: 9,
        );
        await tester.pump(const Duration(milliseconds: 50));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        await lost.cancel();
        await settle(tester, 300);

        await tester.tapAt(const Offset(360, 420));
        await settle(tester, 800);
        expect(
          settledPage(tester),
          greaterThan(before),
          reason: 'a lost pointer-up must not latch the single-finger owner',
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('dark dialog and sheet surfaces', () {
    testWidgets('dialog and sheet use the same theme surfaces in dark mode', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          darkTheme: MoliTheme.dark(),
          themeMode: ThemeMode.dark,
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    key: const ValueKey('open-dialog'),
                    onPressed: () {
                      unawaited(
                        showMoliDialog<void>(
                          context: context,
                          builder: (_) => const AlertDialog(
                            title: Text('夜间弹窗'),
                            content: Text('弹窗正文'),
                          ),
                        ),
                      );
                    },
                    child: const Text('打开弹窗'),
                  ),
                  TextButton(
                    key: const ValueKey('open-sheet'),
                    onPressed: () {
                      unawaited(
                        showMoliSheet<void>(
                          context: context,
                          builder: (_) => const SizedBox(
                            height: 140,
                            child: Center(child: Text('夜间弹层内容')),
                          ),
                        ),
                      );
                    },
                    child: const Text('打开弹层'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-dialog')));
      await tester.pumpAndSettle();
      expect(find.text('夜间弹窗'), findsOneWidget);
      final dialogCard = tester.widget<Material>(
        find
            .ancestor(of: find.text('夜间弹窗'), matching: find.byType(Material))
            .first,
      );
      expect(dialogCard.color, MoliSemanticColors.dark.card);
      expect(dialogCard.color, isNot(Colors.white));
      Navigator.of(tester.element(find.text('夜间弹窗'))).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('open-sheet')));
      await tester.pumpAndSettle();
      expect(find.text('夜间弹层内容'), findsOneWidget);
      final sheetMaterials = tester
          .widgetList<Material>(
            find.ancestor(
              of: find.text('夜间弹层内容'),
              matching: find.byType(Material),
            ),
          )
          .toList();
      expect(
        sheetMaterials.any(
          (m) => m.color == MoliTheme.dark().colorScheme.surfaceContainerLowest,
        ),
        isTrue,
      );
      expect(sheetMaterials.any((m) => m.color == Colors.white), isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  group('artwork and full-bleed source guards', () {
    String readerSource() =>
        File('lib/features/reader/reader_screen.dart').readAsStringSync();

    test('EPUB chapter artwork keeps its own colours in both palettes', () {
      final source = readerSource();
      expect(
        source.contains('if (palette.isDark) return content;'),
        isFalse,
        reason: 'dark mode must not skip the chapter plate any more',
      );
      expect(
        source.contains('palette.isDark ? 0.68 : 0.62'),
        isFalse,
        reason:
            'box artwork scrim strength must not differ between day and night',
      );
      expect(
        source.contains('palette.background.withValues(alpha: 0.62)'),
        isTrue,
      );
      expect(
        source.contains('EPUB chapter artwork is painted in BOTH palettes'),
        isTrue,
      );
    });

    test('a single fixedPage illustration page is laid out full-bleed', () {
      final source = readerSource();
      expect(source.contains('final fullBleedImagePage ='), isTrue);
      expect(source.contains('FragmentLayout.fixedPage'), isTrue);
      expect(source.contains('visualHeight: layout.height,'), isTrue);
    });
  });
}
