// 1.0.17 page-turn modes: 滑动/覆盖/上下滚动/无动画 — persisted
// selection, reader applies immediately, tap/swipe/cross-chapter
// consistent, and pagination geometry (margins, last-line
// baseline) identical across modes. Plus TOC 回到当前章 button
// visibility (only when the current chapter is off-screen).
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/contents_sheet.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/moli_page_scroll_physics.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('mode persistence', () {
    test('four modes round-trip by id, unknown degrades to slide', () {
      expect(PageTurnMode.values.map((m) => m.label), [
        '滑动',
        '覆盖',
        '滚动',
        '无动画',
        '仿真',
      ]);
      for (final mode in PageTurnMode.values) {
        final settings = const ReaderSettings().copyWith(pageTurnMode: mode);
        expect(ReaderSettings.decode(settings.encode()).pageTurnMode, mode);
      }
      expect(PageTurnMode.fromId('仿真'), PageTurnMode.slide);
      expect(PageTurnMode.fromId(null), PageTurnMode.slide);
    });

    test('pagination geometry identical across modes', () {
      final blocks = [
        for (var i = 0; i < 40; i++)
          ContentBlock.paragraph('第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气。' * 3),
      ];
      List<String> signature(PageTurnMode mode) {
        final styles = ReaderStyles(
          settings: const ReaderSettings().copyWith(pageTurnMode: mode),
          palette: readingPalettes.first,
        );
        final pages = paginateBlocks(
          blocks: blocks,
          styles: styles,
          maxWidth: 340,
          maxHeight: 560,
          chapterTitle: '第一章',
        );
        return [
          for (final page in pages)
            '${page.startBlockIndex}/${page.startOffset}/'
                '${page.fragments.length}/'
                '${page.fragments.fold<double>(0, (s, f) => s + f.leadingGap + f.height + f.trailingGap).toStringAsFixed(3)}',
        ];
      }

      final base = signature(PageTurnMode.slide);
      for (final mode in PageTurnMode.values) {
        expect(signature(mode), base, reason: '$mode pagination drifted');
      }
    });
  });

  group('reader modes', () {
    late AppDatabase db;
    late LibraryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() async => db.close());

    Future<void> settle(WidgetTester tester, [int ms = 600]) async {
      var remaining = ms;
      while (remaining > 0) {
        final step = remaining > 50 ? 50 : remaining;
        await tester.pump(Duration(milliseconds: step));
        remaining -= step;
      }
      await tester.pump(const Duration(milliseconds: 60));
    }

    Future<Book> insertBook(WidgetTester tester, String id) async {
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
            chapters: [
              for (var c = 0; c < 2; c++)
                ParsedChapter(
                  title: '第${c + 1}章',
                  blocks: [
                    for (var i = 0; i < 24; i++)
                      ContentBlock.paragraph(
                        '标记$c-$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                        '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
                        '又忍不住再读一遍，心里想着明天要去的地方和要见的人。',
                      ),
                  ],
                ),
            ],
          ),
        );
      });
      return (await repo.getBook(id))!;
    }

    Future<void> openReader(
      WidgetTester tester,
      String id,
      PageTurnMode mode,
    ) async {
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings().copyWith(pageTurnMode: mode).encode(),
      );
      final book = await insertBook(tester, id);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(key: UniqueKey(), book: book, repository: repo),
        ),
      );
      await settle(tester, 700);
      expect(find.byType(ReaderScreen), findsOneWidget);
    }

    String footer(WidgetTester tester) {
      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data ?? '')
          .where((t) => RegExp(r'^\d+/\d+$').hasMatch(t))
          .toList();
      return texts.isEmpty ? '' : texts.first;
    }

    for (final mode in PageTurnMode.values) {
      testWidgets('$mode: tap turns, geometry sane', (tester) async {
        await openReader(tester, 'mode-${mode.id}', mode);
        final pageView = tester.widget<PageView>(
          find.byKey(const ValueKey('reader-pages')),
        );
        expect(
          pageView.scrollDirection,
          mode == PageTurnMode.vertical ? Axis.vertical : Axis.horizontal,
        );
        if (mode == PageTurnMode.none) {
          expect(pageView.physics, isA<NeverScrollableScrollPhysics>());
        } else if (mode == PageTurnMode.vertical) {
          // 1.0.19: continuous free scroll, no page snap.
          expect(pageView.physics.runtimeType, ClampingScrollPhysics);
        } else {
          expect(pageView.physics.runtimeType, MoliPageScrollPhysics);
        }
        final before = footer(tester);
        expect(before, startsWith('1/'));
        // Right-zone tap turns one page in every mode.
        await tester.tapAt(const Offset(350, 420));
        await settle(tester, 500);
        expect(footer(tester), startsWith('2/'));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('无动画 swipe switches instantly, cross-chapter too', (
      tester,
    ) async {
      await openReader(tester, 'none-swipe', PageTurnMode.none);
      await tester.flingFrom(
        const Offset(320, 420),
        const Offset(-220, 0),
        900,
      );
      await settle(tester, 300);
      expect(footer(tester), startsWith('2/'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('纯阅读无边缘模糊，菜单开有、关消失', (tester) async {
      await openReader(tester, 'blur-menu', PageTurnMode.slide);
      List<double> opacities() => tester
          .widgetList<AnimatedOpacity>(
            find.ancestor(
              of: find.byType(EdgeBlurBand),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .map((w) => w.opacity)
          .toList();
      expect(find.byType(EdgeBlurBand), findsNWidgets(2));
      expect(opacities(), [0, 0]);
      expect(
        tester
            .widgetList<EdgeBlurBand>(find.byType(EdgeBlurBand))
            .every((b) => !b.blurEnabled),
        isTrue,
      );
      // Centre tap summons the menu: bands fade in.
      await tester.tapAt(const Offset(195, 420));
      await settle(tester, 500);
      expect(opacities(), [1, 1]);
      // Centre tap again closes it: bands gone.
      await tester.tapAt(const Offset(195, 420));
      await settle(tester, 500);
      expect(opacities(), [0, 0]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('上下滚动 swipe turns vertically', (tester) async {
      await openReader(tester, 'vertical-swipe', PageTurnMode.vertical);
      await tester.dragFrom(const Offset(195, 650), const Offset(0, -600));
      await settle(tester, 700);
      expect(footer(tester), isNot(startsWith('1/')));
      expect(tester.takeException(), isNull);
    });
  });

  group('目录回到当前章显隐', () {
    testWidgets('当前章可见无按钮，滚离出现，点回消失', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      final metas = [
        for (var i = 0; i < 60; i++)
          ChapterMeta(index: i, title: '第${i + 1}章', wordCount: 100),
      ];
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: ContentsSheet(
              metas: metas,
              currentIndex: 30,
              repository: repo,
              book: const Book(
                id: 'a',
                title: '测试书',
                author: '作者',
                format: 'txt',
                fileName: 'a.txt',
                totalWords: 1000,
                addedAt: 0,
                sourceBytes: 0,
              ),
              chapterTitleAt: (i) => metas[i].title,
              onSelectChapter: (_) {},
              onSelectBookmark: (_) {},
              onSelectHighlight: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      double buttonOpacity() => tester
          .widget<AnimatedOpacity>(
            find.ancestor(
              of: find.text('回到当前章'),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity;
      // Landed on the current chapter: no button.
      expect(find.text('第31章'), findsOneWidget);
      expect(buttonOpacity(), 0);
      // Scroll far away: button appears.
      await tester.drag(
        find.byKey(const ValueKey('toc-list')),
        const Offset(0, -2400),
      );
      await tester.pumpAndSettle();
      expect(buttonOpacity(), 1);
      // Tap it: back to current chapter, button hides again.
      await tester.tap(find.text('回到当前章'));
      await tester.pumpAndSettle();
      expect(find.text('第31章'), findsOneWidget);
      expect(buttonOpacity(), 0);
      expect(tester.takeException(), isNull);
    });
  });
}
