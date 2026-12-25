import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/highlight_colors.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/backup.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_file_picker.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/features/reader/text_selection.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/features/library/bookmarks_list.dart';
import 'package:moli_reader/widgets/book_cover.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';
import 'package:moli_reader/widgets/export_text.dart';
import 'package:moli_reader/widgets/moli_bottom_bar.dart';
import 'package:provider/provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('import refresh (item 1)', () {
    late AppDatabase db;
    late LibraryController controller;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      final repo = LibraryRepository(db);
      controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
    });
    tearDown(() async {
      controller.dispose();
      await db.close();
    });

    ImportFileData book(String name) => ImportFileData(
      name: '$name.txt',
      bytes: Uint8List.fromList(
        utf8.encode('第一章 开始\n$name 的正文。茉莉在窗边读书，雨声很轻。' * 20),
      ),
    );

    test('2nd and 3rd imports appear in 全部 without switching filter', () async {
      await controller.reload();
      expect(controller.visibleItems, isEmpty);
      await controller.importData([book('第一本')]);
      expect(controller.visibleItems.length, 1);
      expect(controller.countFor(ShelfFilter.all), 1);
      await controller.importData([book('第二本')]);
      expect(controller.visibleItems.length, 2);
      expect(controller.countFor(ShelfFilter.all), 2);
      await controller.importData([book('第三本')]);
      expect(controller.visibleItems.length, 3);
      expect(controller.countFor(ShelfFilter.all), 3);
      expect(
        controller.visibleItems.map((i) => i.book.title),
        containsAll(['第一本', '第二本', '第三本']),
      );
    });

    test('native-file (third-party) import path also refreshes', () async {
      final dir = await Directory.systemTemp.createTemp('moli_import');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/外来书.txt');
      await file.writeAsString('第一章 远行\n${'外来正文，山海之间，茉莉读书。' * 30}');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => dir.path,
          );
      await controller.reload();
      await controller.importData([book('第一本')]);
      expect(controller.visibleItems.length, 1);
      await controller.importNativeFiles([
        PickedBookFile(
          name: '外来书.txt',
          path: file.path,
          size: await file.length(),
        ),
      ]);
      expect(controller.visibleItems.length, 2);
      expect(controller.countFor(ShelfFilter.all), 2);
    });
  });

  group('selection span + underline (items 2,4,5)', () {
    test('cross-block span text keeps paragraph breaks', () {
      final span = SelectionSpan(SelectionAnchor(2, 3), SelectionAnchor(0, 1));
      expect(span.start.blockIndex, 0);
      expect(span.rangeInBlock(1, 5), (start: 0, end: 5));
      expect(span.textOf(['甲乙丙丁', '戊己庚辛', '壬癸子丑']), '乙丙丁\n\n戊己庚辛\n\n壬癸子');
    });

    test('underline highlight merges as decoration, not background', () {
      final block = ContentBlock.paragraph('茉莉在窗边读书');
      final styles = ReaderStyles(
        settings: const ReaderSettings(),
        palette: readingPalettes.first,
      );
      final built = styles.buildSpan(
        block,
        0,
        block.text.length,
        highlights: const [
          HighlightSpan(
            start: 0,
            end: 2,
            colorArgb: 0xFFF2A93B,
            kind: HighlightKind.underline,
          ),
        ],
      );
      final collected = <TextStyle>[];
      built.span.visitChildren((span) {
        if (span.style != null) collected.add(span.style!);
        return true;
      });
      final underlined = collected.where(
        (s) => s.decoration == TextDecoration.underline,
      );
      expect(underlined, isNotEmpty);
      expect(underlined.first.decorationColor, const Color(0xFFF2A93B));
      expect(
        collected.every((s) => s.backgroundColor == null),
        isTrue,
        reason: 'saved highlight must be a line, not a colour block',
      );
    });

    test('legacy highlight colour maps to a saturated line colour', () {
      for (final c in highlightColors) {
        expect(underlineArgbFor(c.argb), c.underlineArgb);
      }
      expect(underlineArgbFor(0xFF123456), 0xFF123456);
    });
  });

  group('margins + typography settings (items 8,9)', () {
    test('settings round-trip incl. margins/title; extremes clamp', () {
      const settings = ReaderSettings(
        marginTop: 0,
        marginBottom: 0,
        marginLeft: 8,
        marginRight: 40,
        titleAlign: 'center',
        titleFontSize: 30,
        letterSpacing: 0.6,
      );
      final restored = ReaderSettings.decode(settings.encode());
      expect(restored, settings);
      final clamped = settings.copyWith(marginLeft: 999, marginTop: -5);
      expect(clamped.marginLeft, ReaderSettings.maxMargin);
      expect(clamped.marginTop, 0);
      expect(settings.copyWith(clearMargins: true).marginLeft, isNull);
      expect(
        const ReaderSettings().effectiveTitleFontSize,
        closeTo(19 * 1.42, 0.001),
      );
    });

    test('full text pages share top and bottom edges', () {
      final styles = ReaderStyles(
        settings: const ReaderSettings(),
        palette: readingPalettes.first,
      );
      final blocks = [
        for (var i = 0; i < 60; i++)
          ContentBlock.paragraph('第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，窗外雨声很轻。'),
      ];
      final pages = paginateBlocks(
        blocks: blocks,
        styles: styles,
        maxWidth: 342,
        maxHeight: 640,
      );
      expect(pages.length, greaterThan(2));
      for (final page in pages.take(pages.length - 1)) {
        // Top edge: first fragment starts at the chapter-title
        // reserve, never shifted down to meet the bottom edge.
        expect(page.fragments.first.leadingGap, 0);
        final used = page.fragments.fold<double>(
          0,
          (sum, f) => sum + f.leadingGap + f.height + f.trailingGap,
        );
        // Bottom edge on baseline grid (1.0.32): 612 = 17x36,
        // raw 640 remainder goes to divider gaps in geometry.
        expect(used, closeTo(612, 0.01));
      }
    });

    test('image decode is bounded in both dimensions', () {
      final provider = decodedPageImageProvider(
        Uint8List.fromList([1, 2, 3]),
        342,
        640,
        3,
      ) as ResizeImage;
      expect(provider.width, 1026);
      expect(provider.height, 1920);
      expect(provider.policy, ResizeImagePolicy.fit);
    });
  });

  group('cross-block highlight storage + backup (item 2)', () {
    test('endBlockIndex persists; backup round-trips; old backup ok', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      final controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      addTearDown(controller.dispose);
      await controller.importData([
        ImportFileData(
          name: '跨段.txt',
          bytes: Uint8List.fromList(
            utf8.encode('第一章 开始\n${'茉莉在窗边读书，雨声很轻。' * 40}'),
          ),
        ),
      ]);
      final bookId = controller.allItems.single.book.id;
      await repo.addHighlight(
        bookId: bookId,
        chapterIndex: 0,
        blockIndex: 1,
        startOffset: 2,
        endOffset: 5,
        endBlockIndex: 3,
        excerpt: '跨段摘录',
        colorArgb: highlightColors.first.argb,
      );
      final saved = await repo.listAllHighlights();
      expect(saved.single.endBlockIndex, 3);

      final backup = await buildBackupJson(db);
      await repo.deleteHighlight(saved.single.id);
      expect(await repo.listAllHighlights(), isEmpty);
      await applyBackupJson(db, backup, mode: BackupImportMode.merge);
      final restored = await repo.listAllHighlights();
      expect(restored.single.endBlockIndex, 3);
    });
  });

  group('widget: double handles, overlay, rapid centre (items 2,3,5)', () {
    late AppDatabase db;
    late LibraryRepository repo;
    late LibraryController controller;
    setUp(() {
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

    Future<void> openBook(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final text = StringBuffer('第一章 风从海上来\n');
      for (var i = 0; i < 90; i++) {
        text.writeln(
          '第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
          '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，又忍不住再读一遍。',
        );
        text.writeln();
      }
      await tester.runAsync(() async {
        await controller.importData([
          ImportFileData(
            name: '选文.txt',
            bytes: Uint8List.fromList(utf8.encode(text.toString())),
          ),
        ]);
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: const MoliApp(),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.tap(find.byType(BookCover).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(ReaderScreen), findsOneWidget);
    }

    double page(WidgetTester tester) =>
        tester.widget<PageView>(find.byType(PageView)).controller!.page!;

    testWidgets('long-press shows overlay block + both handles + menu; '
        'dragging end handle expands; blank tap cancels', (tester) async {
      await openBook(tester);
      await tester.longPressAt(const Offset(150, 320));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byKey(const ValueKey('selection-overlay')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('selection-handle-start')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('selection-handle-end')),
        findsOneWidget,
      );
      expect(find.text('复制'), findsOneWidget);
      expect(find.text('划线'), findsOneWidget);

      // Drag the end handle down-right across lines: selection grows,
      // menu hides while dragging and returns on release.
      final endCentre = tester.getCenter(
        find.byKey(const ValueKey('selection-handle-end')),
      );
      final gesture = await tester.startGesture(endCentre);
      await gesture.moveBy(const Offset(60, 90));
      await tester.pump();
      expect(find.text('复制'), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('复制'), findsOneWidget);

      // Copy puts the selected interval on the clipboard.
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(copied, isNotNull);
      expect(copied!.length, greaterThan(8));
      expect(find.byKey(const ValueKey('selection-overlay')), findsNothing);
      // Drain the 1.2s toast timer (1.0.6 top capsule).
      await tester.pump(const Duration(milliseconds: 1300));
    });

    testWidgets('rapid forward taps then centre-left menu only (1.0.34); '
        'rapid backward then centre-right menu only', (tester) async {
      await openBook(tester);
      // 1.0.34 supersede: centre cells summon menu, add no turn.
      for (var i = 0; i < 3; i++) {
        await tester.tapAt(const Offset(360, 420));
        await tester.pump(const Duration(milliseconds: 150));
      }
      await tester.tapAt(const Offset(150, 420)); // centre-left, rapid
      await tester.pumpAndSettle(const Duration(milliseconds: 60));
      expect(page(tester), 3);
      for (var i = 0; i < 2; i++) {
        await tester.tapAt(const Offset(30, 420));
        await tester.pump(const Duration(milliseconds: 150));
      }
      await tester.tapAt(const Offset(240, 420)); // centre-right, rapid
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tapAt(const Offset(30, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 60));
      // Menu-close taps add no turn: 3 -1 = 2.
      expect(page(tester), 2);
    });
  });

  group('bookmarks + share preview + blur (items 10,11,12)', () {
    test('bookmark share text keeps order and sources', () {
      Bookmark bm(int id, String excerpt) => Bookmark(
        id: id,
        bookId: 'b1',
        chapterIndex: 0,
        blockIndex: 0,
        charOffset: 0,
        chapterTitle: '第一章',
        excerpt: excerpt,
        createdAt: 0,
      );
      final text = buildBookmarksShareText([
        bm(2, '第二条'),
        bm(1, '第一条'),
      ], const {});
      expect(text.indexOf('第二条'), lessThan(text.indexOf('第一条')));
      expect(text, contains('第一章'));
    });

    testWidgets('share preview: long text scrolls, actions stay visible', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showSharePreview(
                  context,
                  title: '分享划线与笔记',
                  items: [
                    for (var i = 0; i < 40; i++)
                      ShareItem(text: '第 $i 条摘录，茉莉在窗边读书。' * 3, source: '出处 $i'),
                  ],
                  fullText: 'x',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('分享'), findsOneWidget);
      expect(find.text('复制'), findsOneWidget);
      // 1.0.33 supersede: 分享抽屉右上 ✕ 已删（手柄/scrim/返回关闭）。
      expect(find.byTooltip('关闭'), findsNothing);
      await tester.fling(
        find.byKey(const ValueKey('share-preview-list')),
        const Offset(0, -3000),
        4000,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('第 19 条'), findsWidgets);
      expect(find.text('分享'), findsOneWidget);
    });

    testWidgets('edge blur visibly melts content at the top edge', (
      tester,
    ) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: key,
            child: Stack(
              children: [
                // High-contrast stripes: blur must wash them out at top.
                Column(
                  children: [
                    for (var i = 0; i < 40; i++)
                      Container(
                        height: 10,
                        color: i.isEven ? Colors.black : Colors.white,
                      ),
                  ],
                ),
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: 160,
                  child: EdgeBlurBand(fromTop: true, tint: Colors.white),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final image = await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        return boundary.toImage(pixelRatio: 1);
      });
      final bytes = await tester.runAsync(
        () => image!.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      int redAt(int x, int y) => bytes!.getUint8((y * image!.width + x) * 4);
      // Near the edge the black stripe is heavily lifted toward white;
      // deep below the band stripes stay crisp black.
      expect(redAt(100, 4), greaterThan(150));
      expect(redAt(100, 385), lessThan(60));
    });
  });

  group('predictive back config (item 13)', () {
    test('theme uses predictive-back builder on Android', () {
      for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
        // 1.0.7: framework PredictiveBackPageTransitionsBuilder;
        // the hand-written 1.0.6 builder was deleted (it ghosted
        // the outgoing page over the one underneath).
        expect(
          theme.pageTransitionsTheme.builders[TargetPlatform.android],
          isA<PredictiveBackPageTransitionsBuilder>(),
        );
      }
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, contains('android:enableOnBackInvokedCallback="true"'));
      expect(Directory('ios').existsSync(), isFalse);
      expect(Directory('windows').existsSync(), isFalse);
    });
  });

  group('bottom bar (item 16)', () {
    testWidgets('wide capsule, settings reachable, narrow no overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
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
                    onTap: () => tapped = true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final size = tester.getSize(
        find.byKey(const ValueKey('moli-bottom-bar')),
      );
      // 1.0.9: side margin tokenised to MoliSpace.lg (16) per side,
      // was a literal 14 — capsule is 360 - 2*16 = 328, not 332.
      expect(size.width, 360 - MoliSpace.lg * 2);
      expect(size.height, MoliBottomBarSpec.height);
      await tester.tap(find.text('设置'));
      expect(tapped, isTrue);
      expect(tester.takeException(), isNull);
    });
  });
}
