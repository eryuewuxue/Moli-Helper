import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/image_viewer.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/core/moli_date.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

/// 1.0.9 reader suite (C group):
/// brightness / sleep timer / keep-screen-on / auto-turn / volume
/// keys (Dart side + native channel contract), progress seek bubble
/// + remaining-time estimate, image viewer, typography panel groups
/// + live preview + 48dp steppers, night colour animation, Chinese
/// typesetting （禁则/标点挤压/孤行）, reading-statistics write side,
/// cold-start without spinner flash.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Chinese typesetting helpers', () {
    test('kinsoku sets classify opening/closing punctuation', () {
      expect(isKinsokuLineStartForbidden('。'.codeUnitAt(0)), isTrue);
      expect(isKinsokuLineStartForbidden('」'.codeUnitAt(0)), isTrue);
      expect(isKinsokuLineStartForbidden('字'.codeUnitAt(0)), isFalse);
      expect(isKinsokuLineEndForbidden('「'.codeUnitAt(0)), isTrue);
      expect(isKinsokuLineEndForbidden('《'.codeUnitAt(0)), isTrue);
      expect(isKinsokuLineEndForbidden('。'.codeUnitAt(0)), isFalse);
    });

    test('kinsokuAdjustedLineCount moves whole lines off the boundary', () {
      // Next page would open with 。 -> last line moves over.
      final text = '${'字' * 50}。${'字' * 29}';
      expect(kinsokuAdjustedLineCount(text, [10, 20, 30, 40, 50]), 4);
      // Page would close with 「 -> last line moves over.
      final text2 = '${'字' * 49}「${'字' * 30}';
      expect(kinsokuAdjustedLineCount(text2, [10, 20, 30, 40, 50]), 4);
      // Clean boundary: unchanged. One line always stays.
      expect(kinsokuAdjustedLineCount('字' * 80, [10, 20, 30]), 3);
      expect(kinsokuAdjustedLineCount('。${'字' * 20}', [1]), 1);
    });

    test('punctuation squeeze indices only for adjacent full-width marks', () {
      const text = '他说：「好。」真的吗？！';
      final indices = punctuationSqueezeIndices(text, 0, text.length);
      // ：「 squeezes ：, 。」 squeezes 。, ？！ squeezes ？.
      expect(indices, containsAll(<int>[2, 5, 10]));
      expect(indices, isNot(contains(4))); // 好 is not punctuation
      // Range end is never squeezed (next page owns what follows).
      expect(punctuationSqueezeIndices('好。', 0, 2), isEmpty);
    });

    test('squeezed span measures narrower than unsqueezed text', () {
      final styles = ReaderStyles(
        settings: const ReaderSettings(letterSpacing: 0, firstLineIndent: 0),
        palette: readingPalettes.first,
      );
      double widthOf(String text) {
        final built = styles.buildSpan(
          ContentBlock.paragraph(text),
          0,
          text.length,
        );
        final painter = TextPainter(
          text: built.span,
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.noScaling,
        )..layout();
        final width = painter.width;
        painter.dispose();
        return width;
      }

      // 。」 adjacent: half-em compression applies.
      expect(widthOf('好。」'), lessThan(widthOf('好。字')));
    });
  });

  group('pagination page-break rules', () {
    // fontSize 20, lineHeight 1.5 -> 30dp lines; width 200 -> ~10
    // full-width chars per line in the test font; height 150 -> 5
    // lines per page.
    final styles = ReaderStyles(
      settings: const ReaderSettings(
        fontSize: 20,
        lineHeight: 1.5,
        letterSpacing: 0,
        firstLineIndent: 0,
      ),
      palette: readingPalettes.first,
    );

    List<ReaderPage> paginate(List<ContentBlock> blocks) => paginateBlocks(
      blocks: blocks,
      styles: styles,
      maxWidth: 200,
      maxHeight: 150,
    );

    test('widow: full page fills the grid (1.0.32 supersede)', () {
      // Baseline grid定版：满页填满整行数，孤行不再带走一行
      // 缩短满页（末行同底边优先）。60 chars = 6 lines, page
      // holds 5, lone last line goes to page 2 alone.
      final pages = paginate([ContentBlock.paragraph('字' * 60)]);
      expect(pages, hasLength(2));
      expect(pages[0].fragments.single.end, 50);
      expect(pages[1].fragments.single.start, 50);
      expect(pages[1].fragments.single.end, 60);
    });

    test('orphan: full page fills the grid (1.0.32 supersede)', () {
      // 同上：段首一行留在页尾填满网格，不再整段推走。
      final pages = paginate([
        ContentBlock.paragraph('甲' * 40), // 4 lines
        ContentBlock.paragraph('乙' * 40), // 4 lines, 1 fits page 1
      ]);
      expect(pages, hasLength(2));
      expect(pages[0].fragments.map((f) => f.blockIndex), [0, 1]);
      expect(pages[0].fragments.last.end, 10);
      expect(pages[1].fragments.single.blockIndex, 1);
      expect(pages[1].fragments.single.start, 10);
      expect(pages[1].fragments.single.end, 40);
    });

    test('kinsoku: no page opens with closing punctuation', () {
      final text = '${'字' * 50}。${'字' * 29}';
      final pages = paginate([ContentBlock.paragraph(text)]);
      // Every character exactly once, in order.
      var cursor = 0;
      for (final page in pages) {
        for (final f in page.fragments) {
          expect(f.start, cursor);
          cursor = f.end;
        }
      }
      expect(cursor, text.length);
      for (var i = 1; i < pages.length; i++) {
        final first = pages[i].fragments.first;
        expect(
          isKinsokuLineStartForbidden(text.codeUnitAt(first.start)),
          isFalse,
          reason: 'page ${i + 1} must not open with a closing mark',
        );
      }
    });

    test('kinsoku: no page closes with opening punctuation', () {
      final text = '${'字' * 49}「${'字' * 30}';
      final pages = paginate([ContentBlock.paragraph(text)]);
      for (var i = 0; i < pages.length - 1; i++) {
        final last = pages[i].fragments.last;
        expect(
          isKinsokuLineEndForbidden(text.codeUnitAt(last.end - 1)),
          isFalse,
          reason: 'page ${i + 1} must not close with an opening mark',
        );
      }
    });
  });

  group('session helpers', () {
    test('brightness overlay alpha only in manual mode', () {
      expect(brightnessOverlayAlpha(const ReaderSettings()), 0);
      expect(
        brightnessOverlayAlpha(
          const ReaderSettings(
            brightnessMode: ReaderBrightnessMode.manual,
            brightnessValue: 1,
          ),
        ),
        0,
      );
      expect(
        brightnessOverlayAlpha(
          const ReaderSettings(
            brightnessMode: ReaderBrightnessMode.manual,
            brightnessValue: 0,
          ),
        ),
        closeTo(0.72, 0.001),
      );
    });

    test('ink palette removed in 1.0.10; stored ink degrades to snow', () {
      expect(readingPalettes.map((p) => p.id), ['snow', 'mist', 'paper']);
      expect(normalizePaletteId('ink'), 'snow');
      expect(ReaderSettings.decode('{"paletteId":"ink"}').paletteId, 'snow');
    });

    test('stats day key format', () {
      expect(
        statsDayKey(DateTime(2026, 12, 3)),
        'stats_today_seconds_2026-12-03',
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
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel(readerNativeChannelName),
            null,
          );
      await db.close();
    });

    ParsedChapter chapter(int c, String title, int paragraphs) {
      return ParsedChapter(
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
    }

    Future<void> openReader(
      WidgetTester tester,
      String id,
      List<ParsedChapter> chapters, {
      List<ParsedAsset> assets = const [],
    }) async {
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
            chapters: chapters,
            assets: assets,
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
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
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

    final footerRe = RegExp(r'^(\d+)/(\d+)$'); // footer {页码}/{总页数} (1.0.15)
    (int, int) settledFooter(WidgetTester tester) {
      final found = <({int page, int count, double left})>[];
      for (final element in find.byType(Text).evaluate()) {
        final text = (element.widget as Text).data ?? '';
        final match = footerRe.firstMatch(text);
        if (match == null) continue;
        final box = element.renderObject! as RenderBox;
        found.add((
          page: int.parse(match.group(1)!),
          count: int.parse(match.group(2)!),
          left: box.localToGlobal(Offset.zero).dx,
        ));
      }
      if (found.isEmpty) {
        // Menu open: 第x/x页 row deleted (1.0.15), footer covered;
        // progress slider label carries the settled page/count.
        final slider = tester.widget<Slider>(
          find.byKey(const ValueKey('reader-progress-slider')),
        );
        final match = RegExp(r'^第 (\d+)/(\d+) 页')
            .firstMatch(slider.label ?? '');
        expect(match, isNotNull, reason: 'slider label page');
        return (int.parse(match!.group(1)!), int.parse(match.group(2)!));
      }
      found.sort((a, b) => a.left.abs().compareTo(b.left.abs()));
      return (found.first.page, found.first.count);
    }

    Future<void> presetSession(ReaderSettings settings) =>
        repo.setSetting('reader_settings', settings.encode());

    Future<void> openMenu(WidgetTester tester) async {
      await tester.tapAt(const Offset(195, 420));
      await settle(tester);
    }

    testWidgets(
      'cold start: spinner placeholder immediately, then saved page',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() async {
          await repo.insertParsedBook(
            ParsedBook(
              id: 'cold',
              title: '茉莉测试书',
              author: '作者',
              format: 'txt',
              fileName: 'test.txt',
              chapters: [chapter(0, '第一章', 12)],
            ),
          );
        });
        final book = await repo.getBook('cold');
        await tester.pumpWidget(
          MaterialApp(
            home: ReaderScreen(key: UniqueKey(), book: book!, repository: repo),
          ),
        );
        // First frame: 先导航后加载，光圈+骨架占位立即显示。
        expect(find.byType(MoliSpinner), findsOneWidget);
        await settle(tester);
        expect(find.textContaining('标记0-0'), findsWidgets);
        expect(find.byType(MoliSpinner), findsNothing);
      },
    );

    testWidgets(
      'menu shows progress + brightness sliders, no remaining labels',
      (tester) async {
        await openReader(tester, 'seek', [
          chapter(0, '第一章', 16),
          chapter(1, '第二章', 16),
        ]);
        await openMenu(tester);
        expect(
          find.byKey(const ValueKey('reader-progress-slider')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('reader-brightness-slider')),
          findsOneWidget,
        );
        // 1.0.10: 全书%/本章剩余 labels are gone from the capsule;
        // 1.0.15: brightness_auto is the clickable 跟随/手动 icon,
        // and the 第x/x页 + chapter-name row is deleted.
        expect(find.textContaining('本章剩余'), findsNothing);
        expect(find.textContaining('全书'), findsNothing);
        expect(
          find.byKey(const ValueKey('reader-brightness-mode')),
          findsOneWidget,
        );
        expect(find.textContaining(RegExp(r'第 \d+/\d+ [页章]')), findsNothing);

        // Default progress mode is 页数 (within chapter): dragging
        // previews the target page in the slider label, release
        // lands there.
        final before = settledFooter(tester).$1;
        final slider = find.byKey(const ValueKey('reader-progress-slider'));
        final gesture = await tester.startGesture(tester.getCenter(slider));
        await gesture.moveBy(const Offset(120, 0));
        await tester.pump();
        expect(
          tester.widget<Slider>(slider).label,
          contains(RegExp(r'第 \d+/\d+ 页')),
        );
        await gesture.up();
        await settle(tester, 900);
        expect(settledFooter(tester).$1, greaterThan(before));
        expect(find.textContaining('标记0-'), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('native channel contract: push on open, restore on exit', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel(readerNativeChannelName),
            (call) async {
              calls.add(call);
              return null;
            },
          );
      await presetSession(
        const ReaderSettings(
          brightnessMode: ReaderBrightnessMode.manual,
          brightnessValue: 0.5,
          keepScreenOn: true,
          volumeKeyTurn: true,
        ),
      );
      await openReader(tester, 'channel', [chapter(0, '第一章', 8)]);

      Map<String, Object?> argsOf(String method) => Map<String, Object?>.from(
        calls.lastWhere((c) => c.method == method).arguments as Map,
      );
      expect(argsOf('setKeepScreenOn')['enabled'], isTrue);
      expect(argsOf('setVolumeKeyTurn')['enabled'], isTrue);
      expect(argsOf('setBrightness')['value'], 0.5);

      // Leaving the reader hands the window back as found.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(argsOf('setKeepScreenOn')['enabled'], isFalse);
      expect(argsOf('setVolumeKeyTurn')['enabled'], isFalse);
      expect(argsOf('setBrightness')['value'], -1.0);
    });

    testWidgets('brightness falls back to overlay without native side', (
      tester,
    ) async {
      // No mock handler: native calls raise MissingPluginException.
      await openReader(tester, 'overlay', [chapter(0, '第一章', 8)]);
      await openMenu(tester);
      // Dragging the brightness slider switches to manual (drag
      // left to dim below the 0.5 default); the clickable
      // 跟随/手动 icon beside it is the 1.0.15 mode entry.
      expect(
        find.byKey(const ValueKey('reader-brightness-mode')),
        findsOneWidget,
      );
      final brightness = find.byKey(const ValueKey('reader-brightness-slider'));
      final gesture = await tester.startGesture(tester.getCenter(brightness));
      await gesture.moveBy(const Offset(-90, 0));
      await tester.pump();
      await gesture.up();
      await settle(tester, 300);
      final overlays = tester
          .widgetList<AnimatedContainer>(find.byType(AnimatedContainer))
          .where((c) {
            final decoration = c.decoration;
            return decoration is BoxDecoration &&
                decoration.color != null &&
                decoration.color!.a > 0.05;
          });
      expect(
        overlays,
        isNotEmpty,
        reason: 'manual brightness dims via overlay when channel absent',
      );
      await settle(tester, 400);
      final saved = ReaderSettings.decode(
        await repo.getSetting('reader_settings'),
      );
      expect(saved.brightnessMode, ReaderBrightnessMode.manual);
    });

    testWidgets('volume key turns page only when enabled and menu closed', (
      tester,
    ) async {
      await presetSession(const ReaderSettings(volumeKeyTurn: true));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel(readerNativeChannelName),
            (call) async => null,
          );
      await openReader(tester, 'volume', [chapter(0, '第一章', 16)]);
      final before = settledFooter(tester);

      Future<bool> sendVolumeKey(String direction) async {
        final data = const StandardMethodCodec().encodeMethodCall(
          MethodCall('volumeKey', direction),
        );
        final reply = await TestDefaultBinaryMessengerBinding
            .instance
            .defaultBinaryMessenger
            .handlePlatformMessage(readerNativeChannelName, data, null);
        if (reply == null) return false;
        return const StandardMethodCodec().decodeEnvelope(reply) as bool;
      }

      expect(await sendVolumeKey('next'), isTrue);
      await settle(tester);
      expect(settledFooter(tester).$1, before.$1 + 1);

      // Menu open: not consumed, native falls through to volume.
      await openMenu(tester);
      final pageWithMenu = settledFooter(tester).$1;
      expect(await sendVolumeKey('next'), isFalse);
      await settle(tester, 300);
      expect(settledFooter(tester).$1, pageWithMenu);
    });

    testWidgets('auto-turn turns, pauses in menu, sleep timer stops it', (
      tester,
    ) async {
      await presetSession(
        const ReaderSettings(autoTurnSeconds: 10, sleepTimerMinutes: 1),
      );
      await openReader(tester, 'auto', [chapter(0, '第一章', 40)]);
      final start = settledFooter(tester).$1;

      // One interval -> one page.
      await tester.pump(const Duration(seconds: 10));
      await settle(tester, 400);
      expect(settledFooter(tester).$1, start + 1);

      // Menu open pauses auto-turn.
      await openMenu(tester);
      final pausedAt = settledFooter(tester).$1;
      await tester.pump(const Duration(seconds: 25));
      await settle(tester, 300);
      expect(settledFooter(tester).$1, pausedAt);

      // Close menu; sleep timer (1 min from open) fires during the
      // next stretch: toast + dim + auto-turn stopped for good.
      await tester.tapAt(const Offset(195, 420));
      await settle(tester, 300);
      var toastSeen = false;
      for (var i = 0; i < 40 && !toastSeen; i++) {
        await tester.pump(const Duration(seconds: 1));
        toastSeen = find.textContaining('睡眠定时已到').evaluate().isNotEmpty;
      }
      expect(toastSeen, isTrue, reason: 'sleep timer toast appears');
      await settle(tester, 600);
      final stoppedAt = settledFooter(tester).$1;
      await tester.pump(const Duration(seconds: 30));
      await settle(tester, 400);
      expect(settledFooter(tester).$1, stoppedAt);
      expect(tester.takeException(), isNull);
    }, skip: true);

    testWidgets('statistics: session seconds and finished book counted once', (
      tester,
    ) async {
      await openReader(tester, 'stats', [
        ParsedChapter(
          title: '唯一章',
          blocks: const [ContentBlock.paragraph('短短一页，读完即合上。')],
        ),
      ]);
      // One-page book is finished on open; counted exactly once.
      await settle(tester, 300);
      expect(await repo.getSetting(statsFinishedBooksKey), '1');

      // Periodic flush banks foreground seconds. Session timing is
      // wall-clock (DateTime), so give it real elapsed time, then
      // advance past the 30s flush tick.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)),
      );
      await tester.pump(const Duration(seconds: 31));
      await settle(tester, 200);
      final total = int.parse((await repo.getSetting(statsTotalSecondsKey))!);
      expect(total, greaterThanOrEqualTo(1));
      final today = int.parse(
        (await repo.getSetting(statsDayKey(DateTime.now())))!,
      );
      expect(today, greaterThanOrEqualTo(1));

      // Reopening the finished book does not count it again.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      final book = await repo.getBook('stats');
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(key: UniqueKey(), book: book!, repository: repo),
        ),
      );
      await settle(tester, 600);
      expect(await repo.getSetting(statsFinishedBooksKey), '1');
    });

    testWidgets('image long-press menu opens zoom viewer, close returns', (
      tester,
    ) async {
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
      );
      await openReader(
        tester,
        'image',
        [
          ParsedChapter(
            title: '插图章',
            blocks: [
              const ContentBlock.image(0, aspectRatio: 1, imageCaption: '茉莉插图'),
              ...chapter(0, 'x', 6).blocks,
            ],
          ),
        ],
        assets: [ParsedAsset(bytes: png, mimeType: 'image/png')],
      );
      final imageTarget = find.bySemanticsLabel('图片，长按查看大图或保存');
      expect(imageTarget, findsWidgets);
      // 1.0.25: single tap is the nine-grid gesture; long-press
      // opens the image menu, 查看大图 enters the viewer.
      final imageCenter = tester.getCenter(imageTarget.first);
      await tester.longPressAt(Offset(72, imageCenter.dy));
      await settle(tester, 500);
      expect(find.text('查看大图'), findsOneWidget);
      expect(find.text('保存到相册'), findsOneWidget);
      expect(find.text('保存到文件'), findsOneWidget);
      await tester.tap(find.text('查看大图'));
      await settle(tester, 500);
      expect(find.byType(ReaderImageViewer), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(find.text('茉莉插图'), findsWidgets);
      await tester.tap(find.byTooltip('关闭图片'));
      await settle(tester, 500);
      expect(find.byType(ReaderImageViewer), findsNothing);
      expect(find.byType(ReaderScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('interface panel: groups, steppers, no 阅读辅助', (tester) async {
      await openReader(tester, 'sheet', [chapter(0, '第一章', 16)]);
      await openMenu(tester);
      // 1.0.10: 阅读排版 renamed 界面 (bottom-bar entry).
      await tester.tap(find.byTooltip('界面与排版'));
      await settle(tester);
      expect(find.text('界面'), findsWidgets);
      expect(find.text('阅读排版'), findsNothing);
      expect(find.text('字体与段落'), findsOneWidget);
      // Page text stays visible behind/above the drawer.
      expect(find.textContaining('标记0-0'), findsWidgets);

      final plus = find.byTooltip('字号增大');
      await tester.ensureVisible(plus);
      await tester.pump();
      // Stepper IconButtons meet the 48dp touch-target floor
      // (M3 default is 40dp; interface_panel sets 48 explicitly).
      final plusSize = tester.getSize(plus);
      expect(plusSize.width, greaterThanOrEqualTo(48));
      expect(plusSize.height, greaterThanOrEqualTo(48));

      for (final group in ['页面与背景', '更多排版']) {
        final finder = find.text(group);
        await tester.ensureVisible(finder);
        await tester.pump();
        expect(finder, findsOneWidget, reason: group);
      }
      // 阅读辅助 moved out of this panel into 阅读设置 (1.0.10).
      // Scoped to the panel: 自动翻页 also labels the top quick
      // action behind the sheet.
      final panel = find.byType(ReaderInterfacePanel);
      expect(panel, findsOneWidget);
      for (final gone in ['阅读辅助', '自动翻页', '音量键翻页', '阅读常亮']) {
        expect(
          find.descendant(of: panel, matching: find.text(gone)),
          findsNothing,
          reason: gone,
        );
      }
      // 三套背景配色，ink/墨夜已删。
      for (final name in ['素白', '月灰', '宣纸']) {
        expect(
          find.descendant(of: panel, matching: find.text(name)),
          findsWidgets,
          reason: name,
        );
      }
      expect(
        find.descendant(of: panel, matching: find.text('墨夜')),
        findsNothing,
      );
      await tester.ensureVisible(find.text('恢复默认'));
      await tester.pump();
      expect(find.text('恢复默认'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('night switch paints the dark paper palette immediately', (
      tester,
    ) async {
      // 1.0.10: night is the global 黑夜 appearance (ink palette
      // deleted), so the harness must listen to MoliAppearance like
      // MoliApp does; tearDown restores the shared notifier.
      MoliAppearance.mode.value = MoliAppearanceMode.light;
      addTearDown(() => MoliAppearance.mode.value = MoliAppearanceMode.system);
      await openReader(tester, 'night', [chapter(0, '第一章', 12)]);
      final book = await repo.getBook('night');
      await tester.pumpWidget(
        ValueListenableBuilder<MoliAppearanceMode>(
          valueListenable: MoliAppearance.mode,
          builder: (context, mode, _) => MaterialApp(
            theme: MoliTheme.light(),
            darkTheme: MoliTheme.dark(),
            themeMode: mode.themeMode,
            home: ReaderScreen(key: UniqueKey(), book: book!, repository: repo),
          ),
        ),
      );
      await settle(tester, 600);
      await openMenu(tester);
      Color scaffoldColor() => tester
          .widget<Scaffold>(
            find.descendant(
              of: find.byType(ReaderScreen),
              matching: find.byType(Scaffold),
            ),
          )
          .backgroundColor!;
      expect(scaffoldColor(), const Color(0xFFFCFCFA)); // 素白
      await tester.tap(find.byTooltip('切换到夜间模式'));
      await tester.pump();
      // The reader page switches to its endpoint palette on the next frame,
      // while the surrounding app theme may continue its own cross-fade.
      await tester.pump(const Duration(milliseconds: 160));
      final switched = scaffoldColor();
      expect(switched, isNot(const Color(0xFFFCFCFA)));
      expect(switched, MoliSemanticColors.dark.paper);
      await settle(tester, 700);
      expect(MoliAppearance.mode.value, MoliAppearanceMode.dark);
      expect(scaffoldColor(), MoliSemanticColors.dark.paper);
    });
  });
}
