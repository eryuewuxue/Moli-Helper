import 'dart:io';
import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/features/reader/moli_page_scroll_physics.dart';
import 'package:moli_reader/import/parsed_book.dart';

/// 1.0.14 B group: pure-reading double back, page-turn feel
/// (curve / swipe snap / boundary continuation), and the
/// per-frame heat waste around a turn.
///
/// Double-back root cause: pure reading hid both system bars
/// with immersiveSticky, so the first edge swipe only revealed
/// the bars and the second was the back; with the menu up the
/// bars were already shown and one swipe left. The gesture bar
/// is now never hidden and the reader carries no PopScope.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('one back from pure reading', () {
    test('system-bar matrix never hides the gesture bar', () {
      for (final hideStatus in [true, false]) {
        {
          final prefs = ReaderMenuPrefs(hideStatusBar: hideStatus);
          for (final chrome in [true, false]) {
            final mode = readerSystemUiMode(
              chromeVisible: chrome,
              prefs: prefs,
            );
            expect(mode.mode, isNot(SystemUiMode.immersiveSticky));
            expect(mode.mode, isNot(SystemUiMode.immersive));
            // The bottom (gesture/navigation) overlay is always
            // present, so the first edge swipe is the back.
            expect(mode.overlays, contains(SystemUiOverlay.bottom));
          }
        }
      }
      // Reading with defaults hides only the status bar.
      final reading = readerSystemUiMode(
        chromeVisible: false,
        prefs: const ReaderMenuPrefs(),
      );
      expect(reading.mode, SystemUiMode.manual);
      expect(reading.overlays, [SystemUiOverlay.bottom]);
      // Legacy stored JSON carrying the deleted key still decodes.
      final legacy = ReaderMenuPrefs.decode(
        '{"hideStatusBar":false,"hideNavigationBar":true}',
      );
      expect(legacy.hideStatusBar, isFalse);
    });

    test('reader source has no back interception residue', () {
      final source = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(source, isNot(contains('PopScope(')));
      expect(source, isNot(contains('WillPopScope')));
      expect(source, isNot(contains('onPopInvoked')));
      expect(source, isNot(contains('maybePop')));
      expect(source, isNot(contains('SystemUiMode.immersiveSticky')));
      expect(source, isNot(contains('SystemUiMode.immersive,')));
    });
  });

  group('turn feel', () {
    test('ease curve peak velocity is far below standard lurch', () {
      // 390dp page, 250ms, 120Hz frame steps.
      double peakStep(Curve curve) {
        var peak = 0.0;
        var prev = 0.0;
        for (var i = 1; i <= 30; i++) {
          final v = curve.transform(i / 30);
          peak = math.max(peak, (v - prev) * 390);
          prev = v;
        }
        return peak;
      }

      final ease = peakStep(Curves.ease);
      final standard = peakStep(Easing.standard);
      // Measured: ease ~30dp/frame, standard ~52dp/frame.
      expect(ease, lessThan(36));
      expect(ease, lessThan(standard * 0.7));
      // Responsive first frame (no ease-in lag) yet no jump.
      final first = Curves.ease.transform(1 / 30) * 390;
      expect(first, greaterThan(3));
      expect(first, lessThan(14));
      // Soft landing: 90% covered by ~65% of the duration.
      expect(Curves.ease.transform(0.65), greaterThan(0.88));
    });
  });

  group('reader widget behaviour', () {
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
              for (var c = 0; c < 2; c++)
                ParsedChapter(
                  title: '第${c + 1}章',
                  blocks: [
                    for (var i = 0; i < 16; i++)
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

    testWidgets('pure reading: one system back leaves the book', (
      tester,
    ) async {
      await openOverHome(tester, 'back-pure');
      // No PopScope anywhere in the reader subtree (menu widgets
      // stay mounted hidden, so presence proves nothing).
      expect(find.byWidgetPredicate((w) => w is PopScope), findsNothing);
      await tester.binding.handlePopRoute();
      await settle(tester, 700);
      expect(find.byType(ReaderScreen), findsNothing);
      expect(find.text('打开书'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('menu open: still one system back leaves the book', (
      tester,
    ) async {
      await openOverHome(tester, 'back-menu');
      await tester.tapAt(const Offset(195, 420));
      await settle(tester, 500);
      expect(find.text('目录'), findsWidgets);
      await tester.binding.handlePopRoute();
      await settle(tester, 700);
      expect(find.byType(ReaderScreen), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('page physics: tuned MoliPageScrollPhysics', (tester) async {
      final book = await insertBook(tester, 'physics');
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(key: UniqueKey(), book: book, repository: repo),
        ),
      );
      await settle(tester, 500);
      final pageView = tester.widget<PageView>(find.byType(PageView));
      final physics = pageView.physics!;
      expect(physics.runtimeType, MoliPageScrollPhysics);
      final spring = physics.spring;
      expect(spring.mass, 0.5);
      expect(spring.stiffness, 380);
      final ratio =
          spring.damping / (2 * math.sqrt(spring.stiffness * spring.mass));
      expect(ratio, closeTo(1.0, 0.01));
      expect(physics.minFlingVelocity, 18);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tap turn: responsive, bounded steps, lands page 2', (
      tester,
    ) async {
      final book = await insertBook(tester, 'tap-feel');
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(key: UniqueKey(), book: book, repository: repo),
        ),
      );
      await settle(tester, 500);
      var lastMarkerLeft = 24.0;
      double markerLeft() {
        final finder = find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains('标记0-0'),
        );
        if (finder.evaluate().isEmpty) return lastMarkerLeft;
        var best = tester.getRect(finder.first).left;
        for (final element in finder.evaluate()) {
          final left = tester.getRect(find.byWidget(element.widget)).left;
          if (left.abs() < best.abs()) best = left;
        }
        lastMarkerLeft = best;
        return best;
      }

      final start = markerLeft();
      await tester.tapAt(const Offset(340, 420));
      final lefts = <double>[];
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        lefts.add(markerLeft());
      }
      // Monotonic, first sampled step already moving, and no
      // single 16ms step lurches (standard peaked ~95dp/16ms;
      // ease peaks ~58dp).
      for (var i = 1; i < lefts.length; i++) {
        expect(lefts[i], lessThanOrEqualTo(lefts[i - 1] + 0.5));
      }
      // First tick is the controller's zero frame; by the second
      // sampled frame the page is visibly moving (no ease-in lag).
      expect(start - lefts[1], greaterThan(1));
      var peak = 0.0;
      var prev = start;
      for (final left in lefts) {
        peak = math.max(peak, prev - left);
        prev = left;
      }
      expect(peak, lessThan(76)); // 1.0.17 shorter turn, larger per-frame step
      await settle(tester, 500);
      expect(find.textContaining(RegExp(r'^2/\d+$')), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('blur suspends during turn, returns after settle', (
      tester,
    ) async {
      final book = await insertBook(tester, 'blur-cycle');
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(key: UniqueKey(), book: book, repository: repo),
        ),
      );
      await settle(tester, 600);
      // 1.0.17: pure reading has no edge blur at all.
      expect(find.byType(BackdropFilter), findsNothing);
      await tester.tapAt(const Offset(340, 420));
      await tester.pump(const Duration(milliseconds: 32));
      await tester.pump(const Duration(milliseconds: 32));
      // Mid-turn: zero backdrop passes.
      expect(find.byType(BackdropFilter), findsNothing);
      await settle(tester, 900);
      expect(find.byType(BackdropFilter), findsNothing);
      // Menu up: both bands blur (2 layers each).
      await tester.tapAt(const Offset(195, 420));
      await settle(tester, 600);
      expect(find.byType(BackdropFilter), findsNWidgets(4));
      expect(find.textContaining(RegExp(r'^2/\d+$')), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('swipe release snaps to next page without long crawl', (
      tester,
    ) async {
      final book = await insertBook(tester, 'swipe-snap');
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(key: UniqueKey(), book: book, repository: repo),
        ),
      );
      await settle(tester, 500);
      // Slow drag past half a page, then release with ~no fling:
      // the spring alone must finish the snap promptly.
      final gesture = await tester.startGesture(const Offset(330, 420));
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(const Offset(-24, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      var elapsed = 0;
      var landed = false;
      while (elapsed < 700) {
        await tester.pump(const Duration(milliseconds: 50));
        elapsed += 50;
        if (find.textContaining(RegExp(r'^2/\d+$')).evaluate().isNotEmpty) {
          landed = true;
          break;
        }
      }
      expect(landed, isTrue);
      expect(elapsed, lessThanOrEqualTo(500));
      await settle(tester, 500);
      expect(tester.takeException(), isNull);
    });
  });
}
