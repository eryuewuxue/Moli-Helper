import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

/// 1.0.11 A group: reader menu-open reflow + frame drops, drawer
/// token/dedup follow-ups, day/night label source, selection accent,
/// and return-animation unification for reader drawers.
///
/// Root cause pinned here: reading hides both system bars, the menu
/// shows them, Android reports that as a MediaQuery padding change,
/// and the live padding used to feed the pagination geometry — the
/// content box shrank and the chapter re-paginated under the menu.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('stable insets', () {
    test('bars show/hide never shrinks the reserved insets', () {
      const shown = EdgeInsets.only(top: 36, bottom: 24);
      const hidden = EdgeInsets.zero;
      // Loading / menu open: bars shown, real insets observed.
      var stable = readerStableInsets(
        padding: shown,
        viewPadding: shown,
        previous: null,
      );
      expect(stable, (top: 36.0, bottom: 24.0));
      // Reading: bars hidden, padding collapses to zero.
      stable = readerStableInsets(
        padding: hidden,
        viewPadding: hidden,
        previous: stable,
      );
      expect(stable, (top: 36.0, bottom: 24.0));
      // Menu open again: same values, no geometry change either way.
      stable = readerStableInsets(
        padding: shown,
        viewPadding: shown,
        previous: stable,
      );
      expect(stable, (top: 36.0, bottom: 24.0));
      // viewPadding alone (keyboard consumed padding) also counts.
      final fromView = readerStableInsets(
        padding: hidden,
        viewPadding: shown,
        previous: null,
      );
      expect(fromView, (top: 36.0, bottom: 24.0));
    });

    test('pagination geometry identical across bar visibility', () {
      const settings = ReaderSettings();
      ReaderChromeGeometry geometry(({double top, double bottom}) insets) =>
          ReaderChromeGeometry.compute(
            390,
            844,
            settings: settings,
            topInset: insets.top,
            bottomInset: insets.bottom,
          );
      const shown = EdgeInsets.only(top: 36, bottom: 24);
      final latched = readerStableInsets(
        padding: shown,
        viewPadding: shown,
        previous: null,
      );
      final afterHide = readerStableInsets(
        padding: EdgeInsets.zero,
        viewPadding: EdgeInsets.zero,
        previous: latched,
      );
      final a = geometry(latched);
      final b = geometry(afterHide);
      expect(b.contentWidth, a.contentWidth);
      expect(b.contentHeight, a.contentHeight);
      expect(b.topPad, a.topPad);
      expect(b.bottomPad, a.bottomPad);
      // The old live-padding path really did shrink the content box:
      // this is the reflow being guarded against.
      final live = geometry((top: 0.0, bottom: 0.0));
      expect(live.contentHeight, greaterThan(a.contentHeight));
    });
  });

  group('palette accent', () {
    test('selection accent follows semantic accent in every branch', () {
      const paper = ReaderSettings(paletteId: 'paper');
      expect(
        readerPaletteFor(
          settings: paper,
          brightness: Brightness.light,
          semantic: MoliSemanticColors.light,
        ).accent,
        MoliSemanticColors.light.accent,
      );
      expect(
        readerPaletteFor(
          settings: paper,
          brightness: Brightness.dark,
          semantic: MoliSemanticColors.dark,
        ).accent,
        MoliSemanticColors.dark.accent,
      );
      // Custom background + global 黑夜 (1.0.13): dedicated night
      // palette overrides the custom background entirely.
      const custom = ReaderSettings(
        customBackgrounds: [
          CustomReaderBackground(id: 'bg1', name: '图', fileName: 'bg.jpg'),
        ],
        customBackgroundId: 'bg1',
      );
      final customNight = readerPaletteFor(
        settings: custom,
        brightness: Brightness.dark,
        semantic: MoliSemanticColors.dark,
      );
      expect(customNight.isDark, isTrue);
      expect(customNight.accent, MoliSemanticColors.dark.accent);
      expect(
        readerPaletteFor(
          settings: custom,
          brightness: Brightness.light,
          semantic: MoliSemanticColors.light,
        ).accent,
        MoliSemanticColors.light.accent,
      );
    });
  });

  group('reader widget behaviour', () {
    late AppDatabase db;
    late LibraryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() async {
      MoliAppearance.mode.value = MoliAppearanceMode.system;
      await db.close();
    });

    ParsedChapter chapter(int c, int paragraphs) => ParsedChapter(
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

    Future<void> settle(WidgetTester tester, [int ms = 600]) async {
      var remaining = ms;
      while (remaining > 0) {
        final step = remaining > 50 ? 50 : remaining;
        await tester.pump(Duration(milliseconds: step));
        remaining -= step;
      }
      await tester.pump(const Duration(milliseconds: 60));
    }

    Future<Book> insertBook(
      WidgetTester tester,
      String id, {
      int chapters = 2,
      int paragraphs = 16,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await repo.setSetting(
        readerMenuPrefsKey,
        const ReaderMenuPrefs().encode(),
      );
      await tester.runAsync(() async {
        await repo.insertParsedBook(
          ParsedBook(
            id: id,
            title: '茉莉测试书',
            author: '作者',
            format: 'txt',
            fileName: 'test.txt',
            chapters: [
              for (var c = 0; c < chapters; c++) chapter(c, paragraphs),
            ],
          ),
        );
      });
      return (await repo.getBook(id))!;
    }

    testWidgets('menu open with system bars appearing does not reflow', (
      tester,
    ) async {
      final book = await insertBook(tester, 'reflow');
      // Simulated system-bar insets: shown while loading, hidden
      // while reading, shown again when the menu opens — exactly
      // what Android reports across readerSystemUiMode switches.
      final padding = ValueNotifier<EdgeInsets>(
        const EdgeInsets.only(top: 36, bottom: 24),
      );
      addTearDown(padding.dispose);
      final readerKey = UniqueKey();
      await tester.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder<EdgeInsets>(
            valueListenable: padding,
            builder: (context, pad, _) => MediaQuery(
              data: MediaQueryData(
                size: const Size(390, 844),
                padding: pad,
                viewPadding: pad,
              ),
              child: ReaderScreen(key: readerKey, book: book, repository: repo),
            ),
          ),
        ),
      );
      await tester.pump();
      await settle(tester, 400);
      expect(tester.takeException(), isNull);

      Rect bodyRect() {
        final finder = find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains('标记0-0'),
        );
        expect(finder, findsWidgets);
        // The on-screen copy (cached neighbours sit off-screen).
        var best = tester.getRect(finder.first);
        for (final element in finder.evaluate()) {
          final rect = tester.getRect(find.byWidget(element.widget));
          if (rect.left.abs() < best.left.abs()) best = rect;
        }
        return best;
      }

      String footer() {
        final re = RegExp(r'^(\d+)/(\d+)$'); // footer {页码}/{总页数} (1.0.15)
        for (final element in find.byType(Text).evaluate()) {
          final data = (element.widget as Text).data ?? '';
          if (re.hasMatch(data)) return data;
        }
        return '';
      }

      final shownRect = bodyRect();
      final shownFooter = footer();
      expect(shownFooter, isNotEmpty);

      // Bars hide for reading: geometry must not move.
      padding.value = EdgeInsets.zero;
      await settle(tester, 400);
      expect(bodyRect(), shownRect);
      expect(footer(), shownFooter);

      // Menu opens and the bars come back: still no reflow, even
      // past the 120ms size-debounce that used to re-paginate.
      await tester.tapAt(const Offset(195, 420));
      padding.value = const EdgeInsets.only(top: 36, bottom: 24);
      await settle(tester, 800);
      expect(find.text('目录'), findsOneWidget); // menu is up
      expect(bodyRect(), shownRect);
      expect(footer(), shownFooter);
      expect(tester.takeException(), isNull);
    });

    testWidgets('custom background + global dark: button says 日间', (
      tester,
    ) async {
      final book = await insertBook(tester, 'night-label');
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(
          customBackgrounds: [
            CustomReaderBackground(id: 'bg1', name: '图', fileName: 'bg.jpg'),
          ],
          customBackgroundId: 'bg1',
        ).encode(),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.dark(),
          home: ReaderScreen(key: UniqueKey(), book: book, repository: repo),
        ),
      );
      await tester.pump();
      await settle(tester, 400);
      await tester.tapAt(const Offset(195, 420));
      await settle(tester);
      // isNight follows the global Theme brightness (the source
      // _toggleNight acts on), not the light built-in palette the
      // custom background keeps: in global 黑夜 the button must
      // offer 日间， never 夜间.
      expect(find.text('日间'), findsOneWidget);
      expect(find.text('夜间'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('contents drawer: scrub keeps sheet, predictive back unified', (
      tester,
    ) async {
      final book = await insertBook(
        tester,
        'contents-drawer',
        chapters: 40,
        paragraphs: 4,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(key: UniqueKey(), book: book, repository: repo),
        ),
      );
      await tester.pump();
      await settle(tester, 400);
      await tester.tapAt(const Offset(195, 420));
      await settle(tester);
      await tester.tap(find.text('目录'));
      await settle(tester);
      final dragbar = find.byKey(const ValueKey('toc-dragbar'));
      expect(dragbar, findsOneWidget);

      // Scrubbing the TOC rail must not drag the drawer away
      // (arena claim; 1.0.16 the drawer is a page route with
      // no drag-to-dismiss at all).
      await tester.drag(dragbar, const Offset(0, 220));
      await settle(tester, 400);
      expect(dragbar, findsOneWidget);

      // Predictive back (1.0.16): no hand-written preview
      // layer — the drawer is a non-opaque page route, so the
      // framework detector seeks its controller and the sheet
      // page shrinks/shifts following the finger, cancel
      // rebounds it home, and a commit pops it once. There is
      // no drag-to-dismiss any more (that was the popup
      // route's sheet drag); scrim tap / back / ✕ close it,
      // same as every drawer.
      Future<void> backGesture(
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

      final homeRect = tester.getRect(dragbar);
      final homeTop = homeRect.top;
      await backGesture('startBackGesture', const <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      });
      await backGesture('updateBackGestureProgress', <String, dynamic>{
        'touchOffset': <double>[155.0, 340.0],
        'progress': 0.5,
        'swipeEdge': 0,
      });
      await tester.pump();
      expect(
        tester.getRect(dragbar).width,
        lessThan(homeRect.width),
        reason: 'sheet page follows the finger (1.0.16 page route)',
      );
      await backGesture('cancelBackGesture');
      await settle(tester, 600);
      expect(dragbar, findsOneWidget);
      expect(tester.getTopLeft(dragbar).dy, closeTo(homeTop, 2));
      expect(tester.getRect(dragbar).width, closeTo(homeRect.width, 2));

      // Commit pops the drawer once, back to the reader.
      await backGesture('startBackGesture', const <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      });
      await backGesture('updateBackGestureProgress', <String, dynamic>{
        'touchOffset': <double>[155.0, 340.0],
        'progress': 0.5,
        'swipeEdge': 0,
      });
      await tester.pump();
      await backGesture('commitBackGesture');
      await settle(tester, 600);
      expect(dragbar, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tap turn velocity profile has no crawl tail', (tester) async {
      final book = await insertBook(tester, 'turn-curve');
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(key: UniqueKey(), book: book, repository: repo),
        ),
      );
      await tester.pump();
      await settle(tester, 500);
      double markerLeft() {
        final finder = find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains('标记0-0'),
        );
        var best = tester.getRect(finder.first).left;
        for (final element in finder.evaluate()) {
          final left = tester.getRect(find.byWidget(element.widget)).left;
          if (left.abs() < best.abs()) best = left;
        }
        return best;
      }

      final startLeft = markerLeft();
      await tester.tapAt(const Offset(340, 420)); // right zone: next page
      final lefts = <double>[];
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        lefts.add(markerLeft());
      }
      // Monotonic travel, no stall/reverse frames.
      for (var i = 1; i < lefts.length; i++) {
        expect(lefts[i], lessThanOrEqualTo(lefts[i - 1] + 0.5));
      }
      // ~128ms into the 250ms turn the page must be well under way
      // but not already parked: emphasizedDecelerate covered ~97%
      // by here and crawled the rest (the perceived frame-drop
      // tail); Easing.standard spreads velocity across the turn.
      final fraction = (startLeft - lefts.last) / 390;
      expect(fraction, greaterThan(0.45));
      expect(fraction, lessThan(0.94));
      await settle(tester, 500);
      expect(find.textContaining(RegExp(r'^2\/\d+$')), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    // One back, done (1.0.11 iron rule): the menu/selection are
    // overlays on the reader page, so a single back leaves the book
    // whether or not they are open; a drawer is its own route and
    // closes with its own single back.
    group('one back exits', () {
      Future<void> openOverHome(WidgetTester tester, String id) async {
        final book = await insertBook(tester, id);
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ReaderScreen(
                          key: UniqueKey(),
                          book: book,
                          repository: repo,
                        ),
                      ),
                    ),
                    child: const Text('打开书'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开书'));
        await settle(tester, 700);
        expect(find.byType(ReaderScreen), findsOneWidget);
      }

      Future<void> expectOneBackExits(WidgetTester tester) async {
        await tester.binding.handlePopRoute();
        await settle(tester, 700);
        expect(find.byType(ReaderScreen), findsNothing);
        expect(find.text('打开书'), findsOneWidget);
      }

      testWidgets('no layer: one back leaves the book', (tester) async {
        await openOverHome(tester, 'back-none');
        await expectOneBackExits(tester);
      });

      testWidgets('menu open: one back leaves the book directly', (
        tester,
      ) async {
        await openOverHome(tester, 'back-menu');
        await tester.tapAt(const Offset(195, 420));
        await settle(tester);
        expect(find.text('目录'), findsOneWidget);
        await expectOneBackExits(tester);
      });

      testWidgets('selection open: one back leaves the book directly', (
        tester,
      ) async {
        await openOverHome(tester, 'back-selection');
        await tester.longPressAt(const Offset(150, 320));
        await settle(tester, 300);
        expect(find.byKey(const ValueKey('selection-overlay')), findsOneWidget);
        await expectOneBackExits(tester);
      });

      testWidgets('drawer open: one back closes drawer, next leaves', (
        tester,
      ) async {
        await openOverHome(tester, 'back-drawer');
        await tester.tapAt(const Offset(195, 420));
        await settle(tester);
        await tester.tap(find.text('目录'));
        await settle(tester);
        expect(find.byKey(const ValueKey('toc-dragbar')), findsOneWidget);
        await tester.binding.handlePopRoute();
        await settle(tester, 600);
        expect(find.byKey(const ValueKey('toc-dragbar')), findsNothing);
        expect(find.byType(ReaderScreen), findsOneWidget);
        // Menu is still up underneath; iron rule: one more back
        // leaves the book, it does not just close the menu.
        await expectOneBackExits(tester);
      });
    });
  });
}
