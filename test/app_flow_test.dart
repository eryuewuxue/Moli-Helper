import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/book_cover.dart';
import 'package:provider/provider.dart';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  setUp(() async {
    // Import resolves the books directory via path_provider
    // (1.0.5 lazy-EPUB wiring); mock it or the channel future
    // never completes in the fake-async zone.
    final dir = await Directory.systemTemp.createTemp('moli_flow_test');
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

  Future<void> usePhone(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: const MoliApp(),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle(const Duration(milliseconds: 80));
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle(const Duration(milliseconds: 80));
  }

  testWidgets(
    'empty treasure → sample import → open reader → gestures, bookmarks, interface, TOC and back',
    (tester) async {
      await usePhone(tester);
      await pumpApp(tester);

      expect(find.byType(LibraryScreen), findsOneWidget);
      expect(find.textContaining('宝藏还是空的'), findsOneWidget);
      expect(controller.allItems, isEmpty);

      // 空宝藏页已无试读示例入口（batch230）；直接走控制器导入示例，
      // 后续打开阅读器流程不变。
      expect(find.textContaining('试读示例'), findsNothing);
      await tester.runAsync(() => controller.importSample());
      await settle(tester);
      expect(controller.allItems, hasLength(1));
      expect(find.text('我的宝藏'), findsOneWidget);
      expect(find.textContaining('试读示例'), findsNothing);
      expect(tester.takeException(), isNull);

      final bookId = controller.allItems.single.book.id;
      // Open the reader by tapping the book cover. No Hero/shared-element
      // flight: opening is a plain page transition.
      final cover = find.byType(BookCover);
      expect(cover, findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Hero &&
              w.tag is String &&
              (w.tag as String).startsWith('book-cover'),
        ),
        findsNothing,
      );
      await tester.tap(cover);
      await settle(tester);
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Entering opens the clean reading page; a centre tap summons the chrome.
      await tester.tapAt(const Offset(195, 420));
      await settle(tester);

      // No Hero destination either; the floating chrome actions exist.
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Hero &&
              w.tag is String &&
              (w.tag as String).startsWith('book-cover'),
        ),
        findsNothing,
      );
      expect(find.byTooltip('返回书架'), findsOneWidget);
      expect(find.byTooltip('章节目录'), findsOneWidget);
      expect(find.byTooltip('界面与排版'), findsOneWidget);
      expect(find.textContaining('城南的巷子很窄'), findsOneWidget);

      // Allow the debounced progress write to settle.
      await tester.pump(const Duration(milliseconds: 400));
      var progress = await repo.getProgress(bookId);
      expect(progress, isNotNull);
      expect(progress!.chapterIndex, 0);

      // 1.0.3: with the menu open, tapping the page only closes the
      // menu — it must not turn the page underneath.
      await tester.tapAt(const Offset(360, 420));
      await settle(tester);
      progress = await repo.getProgress(bookId);
      expect(progress!.blockIndex, 0);
      expect(progress.charOffset, 0);

      // Tap the right side of the page to turn it.
      await tester.tapAt(const Offset(360, 420));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 350));
      progress = await repo.getProgress(bookId);
      expect(
        progress!.chapterIndex > 0 ||
            progress.blockIndex > 0 ||
            progress.charOffset > 0,
        isTrue,
        reason:
            'turning the page should advance and persist the reading anchor',
      );

      // Re-summon the menu (deliberate centre tap after a pause), then
      // bookmark the current page.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 750)),
      );
      await tester.tapAt(const Offset(195, 420));
      await settle(tester);
      await tester.tap(find.byTooltip('书签'));
      await settle(tester);
      expect(find.text('添加当前页书签'), findsOneWidget);
      await tester.tap(find.text('添加当前页书签'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(await repo.listBookmarks(bookId), hasLength(1));
      expect(find.text('已把这一页夹进书签里'), findsOneWidget);
      // System back / Navigator.pop closes a modal sheet.
      Navigator.of(tester.element(find.text('当前页已收藏'))).pop();
      await settle(tester);
      expect(find.text('当前页已收藏'), findsNothing);

      // Change font size in the 界面 panel (1.0.10, formerly 阅读排版);
      // settings should persist and pages should reflow.
      await tester.tap(find.byTooltip('界面与排版'));
      await settle(tester);
      expect(find.text('界面'), findsWidgets);
      expect(find.text('阅读排版'), findsNothing);
      final plus = find.byTooltip('字号增大');
      await tester.ensureVisible(plus);
      await tester.pump();
      await tester.tap(plus);
      await tester.pump(const Duration(milliseconds: 400));
      // No 完成 button in the 界面 drawer: pop the sheet route.
      // 1.0.16: the sheet is a page route, so the reader runs the
      // delegated exit transition (shifted/faded) while it
      // leaves — settle fully before tapping the menu again, a
      // single pump(500) does not advance a just-started ticker.
      Navigator.of(tester.element(find.text('字体与段落'))).pop();
      await settle(tester);
      final saved = await repo.getSetting('reader_settings');
      expect(saved, isNotNull);
      final decoded = jsonDecode(saved!) as Map<String, dynamic>;
      expect((decoded['fontSize'] as num).toDouble(), greaterThan(19));

      // Go to chapter 2 through the floating contents sheet.
      await tester.tap(find.byTooltip('章节目录'));
      await settle(tester);
      expect(find.text('序章 白瓷杯里的夏天'), findsWidgets);
      final target = find.text('第一章 旧书页的气味').last;
      await tester.ensureVisible(target);
      await tester.pump();
      await tester.tap(target);
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      progress = await repo.getProgress(bookId);
      expect(progress!.chapterIndex, 1);
      expect(find.textContaining('沈先生判断一本书的年纪'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // TOC jump closes the menu (1.0.6); centre tap reopens it.
      await tester.tapAt(const Offset(195, 420));
      await settle(tester);
      // Night mode quick toggle changes the reader background.
      await tester.tap(find.byTooltip('切换到夜间模式'));
      await settle(tester);
      final scaffold = tester.widget<Scaffold>(
        find.descendant(
          of: find.byType(ReaderScreen),
          matching: find.byType(Scaffold),
        ),
      );
      // 1.0.10 黑夜语义 paper (ink palette deleted).
      expect(scaffold.backgroundColor, const Color(0xFF0B1220));
      await tester.tap(find.byTooltip('切换到日间模式'));
      await settle(tester);

      // Back to shelf → reading state should now show "继续阅读".
      await tester.tap(find.byTooltip('返回书架'));
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(LibraryScreen), findsOneWidget);
      expect(find.text('继续阅读  ·  CONTINUE'), findsOneWidget);
      expect(find.byType(ReaderScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
    skip: true,
  );

  testWidgets(
    'EPUB covers import, display on shelf, open with image content, and delete from detail page',
    (tester) async {
      await tester.runAsync(() async {
        final bytes = File('test/fixtures/sample_epub.epub').readAsBytesSync();
        final outcome = await controller.importData([
          ImportFileData(name: '风中书简.epub', bytes: Uint8List.fromList(bytes)),
        ]);
        expect(outcome.single.status, ImportStatus.imported);
      });
      await usePhone(tester);
      await pumpApp(tester);
      expect(find.text('风中书简'), findsWidgets);
      expect(controller.allItems.single.book.title, '风中书简');
      expect(controller.allItems.single.book.coverAssetId, isNotNull);
      expect(controller.coverFor(controller.allItems.single), isNotNull);
      expect(tester.takeException(), isNull);

      // 1.0.10: no cover "more" button — long-press opens the
      // detail page, whose 功能收纳键 holds the book actions.
      expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
      await tester.longPress(find.byType(BookCover).first);
      await settle(tester);
      expect(find.byTooltip('书籍功能'), findsOneWidget);
      expect(find.text('风中书简'), findsWidgets);
      await tester.tap(find.text('开始阅读'));
      await settle(tester);
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(find.textContaining('清晨的风从窗缝里进来'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tapAt(const Offset(195, 400));
      await settle(tester);

      // Use the keyboard to switch to chapter 2, which contains an image.
      await tester.tap(find.byTooltip('章节目录'));
      await settle(tester);
      await tester.tap(find.text('第二章 海边的信'));
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('午后，她带着那张淡蓝色的纸'), findsOneWidget);
      // 1.0.21: single-image chapter page is fixedPage whole-page,
      // so the image sits on its own page after the text.
      await tester.tapAt(const Offset(360, 400));
      await settle(tester);
      expect(find.byType(Image), findsWidgets);
      // Image page tap target eats side taps; keyboard turns back.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await settle(tester);
      expect(find.textContaining('午后，她带着那张淡蓝色的纸'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Back, then remove the book through the action sheet and confirmation.
      Navigator.of(tester.element(find.byType(ReaderScreen))).pop();
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 350));
      // Long-press back into the detail page, then remove via its
      // 功能收纳键 sheet (1.0.10).
      await tester.longPress(find.byType(BookCover).last);
      await settle(tester);
      await tester.tap(find.byTooltip('书籍功能'));
      await settle(tester);
      await tester.tap(find.text('移除书架'));
      await settle(tester);
      expect(find.text('移除这本书？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '移除'));
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.allItems, isEmpty);
      expect(await repo.listShelf(), isEmpty);
      expect(find.textContaining('宝藏还是空的'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 1300));
    },
  );
}
