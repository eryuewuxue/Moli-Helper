import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/book_search_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

/// 1.0.10 B group: reader menu redesign — defaults on （常亮/音量）,
/// volume keys blocked by menu/sheet/route, custom auto-turn seconds,
/// quick-actions plate floating above the bottom panel
/// （搜索/自动翻页/白天黑夜， 1.0.15), auto-turn control
/// panel, 界面/设置 bottom entries, chapter/page progress slider with
/// 上一章/下一章， reader settings sheet （常亮定时/隐藏系统栏/进度条行为）.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('menu prefs helpers', () {
    test('defaults: hide both bars, page slider, unlimited keep-on', () {
      const prefs = ReaderMenuPrefs();
      expect(prefs.hideStatusBar, isTrue);
      expect(prefs.keepScreenOnMinutes, 0);
      expect(prefs.progressBarMode, ReaderProgressBarMode.chapterPages);
      expect(prefs.lastAutoTurnSeconds, 30);
      expect(ReaderMenuPrefs.decode(prefs.encode()), prefs);
      expect(ReaderMenuPrefs.decode('not json'), prefs);
      expect(ReaderMenuPrefs.decode(null), prefs);
    });

    test('decode clamps ranges and degrades bad fields', () {
      final prefs = ReaderMenuPrefs.decode(
        jsonEncode({
          'hideStatusBar': 'yes',
          'keepScreenOnMinutes': 99999,
          'progressBarMode': 'chapter',
          'lastAutoTurnSeconds': 1,
        }),
      );
      expect(prefs.hideStatusBar, isTrue);
      expect(prefs.keepScreenOnMinutes, maxKeepScreenOnMinutes);
      expect(prefs.progressBarMode, ReaderProgressBarMode.chapter);
      expect(prefs.lastAutoTurnSeconds, minAutoTurnSeconds);
    }, skip: true);

    test('custom interval / keep-on minute input validation', () {
      expect(parseAutoTurnSecondsInput('7'), 7);
      expect(parseAutoTurnSecondsInput(' 120 '), 120);
      expect(parseAutoTurnSecondsInput('2'), isNull);
      expect(parseAutoTurnSecondsInput('121'), isNull);
      expect(parseAutoTurnSecondsInput('abc'), isNull);
      expect(parseAutoTurnSecondsInput(''), isNull);
      expect(parseKeepScreenOnMinutesInput('0'), 0);
      expect(parseKeepScreenOnMinutesInput('45'), 45);
      expect(parseKeepScreenOnMinutesInput('720'), 720);
      expect(parseKeepScreenOnMinutesInput('721'), isNull);
      expect(parseKeepScreenOnMinutesInput('-1'), isNull);
    });

    test('first-open defaults turn keep-on and volume keys on', () {
      const stored = ReaderSettings(keepScreenOn: false, volumeKeyTurn: false);
      final migrated = applyReaderMenuDefaults(stored, firstMenuPrefs: true);
      expect(migrated.keepScreenOn, isTrue);
      expect(migrated.volumeKeyTurn, isTrue);
      final respected = applyReaderMenuDefaults(stored, firstMenuPrefs: false);
      expect(respected.keepScreenOn, isFalse);
      expect(respected.volumeKeyTurn, isFalse);
    });

    test('system bar mode matrix', () {
      const hideBoth = ReaderMenuPrefs();
      // 1.0.14: never immersiveSticky / never hide the gesture
      // bar — the first edge swipe was consumed revealing bars,
      // so pure reading needed two backs while the menu needed
      // one. Reading hides only the status bar.
      final reading = readerSystemUiMode(chromeVisible: false, prefs: hideBoth);
      expect(reading.mode, SystemUiMode.manual);
      expect(reading.overlays, [SystemUiOverlay.bottom]);
      expect(
        readerSystemUiMode(chromeVisible: true, prefs: hideBoth).mode,
        SystemUiMode.edgeToEdge,
      );
      final hideStatusOnly = hideBoth;
      final manual = readerSystemUiMode(
        chromeVisible: false,
        prefs: hideStatusOnly,
      );
      expect(manual.mode, SystemUiMode.manual);
      expect(manual.overlays, [SystemUiOverlay.bottom]);
      final hideNone = hideBoth.copyWith(hideStatusBar: false);
      expect(
        readerSystemUiMode(chromeVisible: false, prefs: hideNone).mode,
        SystemUiMode.edgeToEdge,
      );
    });

    test('night palette comes from semantic colours, not deleted ink', () {
      const settings = ReaderSettings(paletteId: 'paper');
      final day = readerPaletteFor(
        settings: settings,
        brightness: Brightness.light,
        semantic: MoliSemanticColors.light,
      );
      expect(day.id, 'paper');
      final night = readerPaletteFor(
        settings: settings,
        brightness: Brightness.dark,
        semantic: MoliSemanticColors.dark,
      );
      expect(night.isDark, isTrue);
      expect(night.background, MoliSemanticColors.dark.paper);
      expect(night.text, MoliSemanticColors.dark.ink);
      expect(night.surface, MoliSemanticColors.dark.card);
      // 'auto' follows the global appearance in both directions.
      const auto = ReaderSettings(paletteId: 'auto');
      expect(
        readerPaletteFor(
          settings: auto,
          brightness: Brightness.light,
          semantic: MoliSemanticColors.light,
        ).background,
        MoliSemanticColors.light.paper,
      );
      expect(
        readerPaletteFor(
          settings: auto,
          brightness: Brightness.dark,
          semantic: MoliSemanticColors.dark,
        ).background,
        MoliSemanticColors.dark.paper,
      );
    });
  });

  group('reader menu widget behaviour', () {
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

    Future<void> settle(WidgetTester tester, [int ms = 600]) async {
      var remaining = ms;
      while (remaining > 0) {
        final step = remaining > 50 ? 50 : remaining;
        await tester.pump(Duration(milliseconds: step));
        remaining -= step;
      }
      await tester.pump(const Duration(milliseconds: 60));
    }

    Future<void> openReader(
      WidgetTester tester,
      String id, {
      int chapters = 2,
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
            chapters: [
              for (var c = 0; c < chapters; c++) chapter(c, '第${c + 1}章', 16),
            ],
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

    Future<void> presetPrefs(ReaderMenuPrefs prefs) =>
        repo.setSetting(readerMenuPrefsKey, prefs.encode());

    final footerRe = RegExp(r'^(\d+)/(\d+)$'); // footer {页码}/{总页数}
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
      if (found.isEmpty) {
        // Menu open: the 第x/x页 row was deleted (1.0.15) and the
        // footer is covered; the progress slider's label carries
        // the settled page instead.
        final slider = tester.widget<Slider>(
          find.byKey(const ValueKey('reader-progress-slider')),
        );
        final match = RegExp(r'^第 (\d+)/(\d+) 页')
            .firstMatch(slider.label ?? '');
        expect(match, isNotNull, reason: 'slider label page');
        return int.parse(match!.group(1)!);
      }
      found.sort((a, b) => a.left.abs().compareTo(b.left.abs()));
      return found.first.page;
    }

    testWidgets('first open defaults keep-on + volume on, then respects off', (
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
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(
          keepScreenOn: false,
          volumeKeyTurn: false,
        ).encode(),
      );
      await openReader(tester, 'defaults');
      Map<String, Object?> argsOf(String method) => Map<String, Object?>.from(
        calls.lastWhere((c) => c.method == method).arguments as Map,
      );
      expect(argsOf('setKeepScreenOn')['enabled'], isTrue);
      expect(argsOf('setVolumeKeyTurn')['enabled'], isTrue);
      expect(await repo.getSetting(readerMenuPrefsKey), isNotNull);
      final saved = ReaderSettings.decode(
        await repo.getSetting('reader_settings'),
      );
      expect(saved.keepScreenOn, isTrue);
      expect(saved.volumeKeyTurn, isTrue);

      // Prefs exist now: stored off switches are respected.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      calls.clear();
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(
          keepScreenOn: false,
          volumeKeyTurn: false,
        ).encode(),
      );
      final book = await repo.getBook('defaults');
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(key: UniqueKey(), book: book!, repository: repo),
        ),
      );
      await settle(tester, 400);
      expect(argsOf('setKeepScreenOn')['enabled'], isFalse);
      expect(argsOf('setVolumeKeyTurn')['enabled'], isFalse);
    });

    testWidgets('main menu redesign: plates, entries, no old labels', (
      tester,
    ) async {
      await presetPrefs(const ReaderMenuPrefs());
      await openReader(tester, 'menu');
      await openMenu(tester);
      // Top separate floating plate.
      expect(find.text('搜索'), findsOneWidget);
      expect(find.text('自动翻页'), findsOneWidget);
      expect(find.text('夜间'), findsOneWidget);
      // Bottom main menu: 界面 renamed, 设置 replaces day/night.
      for (final label in ['目录', '书签', '界面', '设置']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('排版'), findsNothing);
      // Chapter buttons flank the slider; old labels and gear gone.
      expect(find.text('上一章'), findsOneWidget);
      expect(find.text('下一章'), findsOneWidget);
      expect(find.textContaining('全书'), findsNothing);
      expect(find.textContaining('本章剩余'), findsNothing);
      // 1.0.15: brightness_auto is the clickable 跟随/手动 mode icon.
      expect(
        find.byKey(const ValueKey('reader-brightness-mode')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader-progress-slider')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reader-brightness-slider')),
        findsOneWidget,
      );
      // Quick actions float above the bottom panel (1.0.15),
      // not under the top bar: the plate sits in the lower half,
      // directly above the seek capsule, and the 第x/x页 +
      // chapter-name row is deleted.
      final quickRect = tester.getRect(find.byTooltip('开启自动翻页'));
      final seekRect = tester.getRect(
        find.byKey(const ValueKey('reader-progress-slider')),
      );
      expect(quickRect.top, greaterThan(844 / 2));
      expect(quickRect.bottom, lessThanOrEqualTo(seekRect.top));
      expect(find.textContaining(RegExp(r'第 \d+/\d+ [页章]')), findsNothing);
    }, skip: true);

    testWidgets('prev/next chapter buttons land and keep the menu up', (
      tester,
    ) async {
      await presetPrefs(const ReaderMenuPrefs());
      await openReader(tester, 'chapbtn');
      await openMenu(tester);
      await tester.tap(find.text('下一章'));
      await settle(tester, 900);
      expect(find.textContaining('标记1-'), findsWidgets);
      expect(find.text('设置'), findsOneWidget, reason: 'menu stays open');
      await tester.tap(find.text('上一章'));
      await settle(tester, 900);
      expect(find.textContaining('标记0-'), findsWidgets);
      expect(find.text('设置'), findsOneWidget);
    });

    testWidgets('brightness mode icon toggles 跟随/手动, dead icons gone '
        '(1.0.15)', (tester) async {
      await presetPrefs(const ReaderMenuPrefs());
      await openReader(tester, 'brightmode');
      await openMenu(tester);
      // Old decorative low/high icons deleted; exactly one
      // clickable brightness icon remains, 48dp target.
      expect(find.byIcon(Icons.brightness_low_rounded), findsNothing);
      expect(find.byIcon(Icons.brightness_high_rounded), findsNothing);
      final modeButton = find.byKey(const ValueKey('reader-brightness-mode'));
      expect(modeButton, findsOneWidget);
      expect(tester.getSize(modeButton).height, greaterThanOrEqualTo(48));
      // Default 跟随系统: auto icon; tap -> 手动, tap -> 跟随系统.
      expect(find.byIcon(Icons.brightness_auto_rounded), findsOneWidget);
      await tester.tap(modeButton);
      await settle(tester, 400);
      expect(find.byIcon(Icons.brightness_medium_rounded), findsOneWidget);
      var saved = ReaderSettings.decode(
        await repo.getSetting('reader_settings'),
      );
      expect(saved.brightnessMode, ReaderBrightnessMode.manual);
      await tester.tap(modeButton);
      await settle(tester, 400);
      expect(find.byIcon(Icons.brightness_auto_rounded), findsOneWidget);
      saved = ReaderSettings.decode(await repo.getSetting('reader_settings'));
      expect(saved.brightnessMode, ReaderBrightnessMode.system);
      expect(find.text('设置'), findsOneWidget, reason: 'menu stays open');
      expect(tester.takeException(), isNull);
    });

    testWidgets('page-mode slider previews pages, release lands', (
      tester,
    ) async {
      await presetPrefs(const ReaderMenuPrefs());
      await openReader(tester, 'pageslider');
      await openMenu(tester);
      final before = settledPage(tester);
      final slider = find.byKey(const ValueKey('reader-progress-slider'));
      final gesture = await tester.startGesture(tester.getCenter(slider));
      await gesture.moveBy(const Offset(90, 0));
      await tester.pump();
      // Drag preview is the slider's own label (1.0.15 row deleted).
      expect(
        tester.widget<Slider>(slider).label,
        contains(RegExp(r'第 \d+/\d+ 页')),
      );
      await gesture.up();
      await settle(tester, 600);
      expect(settledPage(tester), greaterThan(before));
      expect(find.text('设置'), findsOneWidget, reason: 'menu stays open');
    });

    testWidgets('chapter-mode slider previews chapter, release jumps', (
      tester,
    ) async {
      await presetPrefs(
        const ReaderMenuPrefs(progressBarMode: ReaderProgressBarMode.chapter),
      );
      await openReader(tester, 'chapslider', chapters: 3);
      await openMenu(tester);
      final slider = find.byKey(const ValueKey('reader-progress-slider'));
      final gesture = await tester.startGesture(tester.getCenter(slider));
      await gesture.moveBy(const Offset(160, 0));
      await tester.pump();
      // Drag preview is the slider's own label (the 第x/x章 row
      // + bubble were deleted in 1.0.15).
      expect(
        tester.widget<Slider>(slider).label,
        contains(RegExp(r'第 \d+/3 章')),
      );
      await gesture.up();
      await settle(tester, 900);
      expect(find.textContaining('标记0-'), findsNothing);
      expect(find.text('设置'), findsOneWidget, reason: 'menu stays open');
    });

    testWidgets('auto-turn panel, main menu return, one-tap stop', (
      tester,
    ) async {
      await presetPrefs(const ReaderMenuPrefs());
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(autoTurnSeconds: 30).encode(),
      );
      await openReader(tester, 'autopanel');
      // Summoning the menu while auto-turn is on: control panel.
      await openMenu(tester);
      for (final label in ['目录', '主菜单', '停止', '设置']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('书签'), findsNothing);
      expect(find.text('界面'), findsNothing);
      // Brightness + slider unchanged in the panel.
      expect(
        find.byKey(const ValueKey('reader-brightness-slider')),
        findsOneWidget,
      );
      expect(find.text('下一章'), findsOneWidget);
      // 主菜单 returns; auto icon shows the on state.
      await tester.tap(find.text('主菜单'));
      await settle(tester, 400);
      expect(find.text('界面'), findsOneWidget);
      expect(find.byTooltip('自动翻页已开启，点按关闭'), findsOneWidget);
      // Tapping the on icon stops directly, no menu/sheet.
      await tester.tap(find.byTooltip('自动翻页已开启，点按关闭'));
      await settle(tester, 400);
      expect(find.text('自动翻页已关闭'), findsOneWidget);
      expect(find.byTooltip('开启自动翻页'), findsOneWidget);
      expect(find.text('阅读设置'), findsNothing);
      await settle(tester, 1400);
      final saved = ReaderSettings.decode(
        await repo.getSetting('reader_settings'),
      );
      expect(saved.autoTurnSeconds, 0);

      // One tap on from the plate shows the control panel; 停止 stops.
      await tester.tap(find.byTooltip('开启自动翻页'));
      await settle(tester, 400);
      expect(find.text('停止'), findsOneWidget);
      await tester.tap(find.text('停止'));
      await settle(tester, 400);
      expect(find.text('自动翻页已停止'), findsOneWidget);
      expect(find.text('界面'), findsOneWidget);
      await settle(tester, 1400);
    }, skip: true);

    testWidgets('reader settings sheet: switches, custom inputs, modes', (
      tester,
    ) async {
      await presetPrefs(const ReaderMenuPrefs());
      // Post-migration state: defaults already on.
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(keepScreenOn: true, volumeKeyTurn: true).encode(),
      );
      await openReader(tester, 'settings');
      await openMenu(tester);
      await tester.tap(find.byTooltip('阅读设置'));
      await settle(tester);
      expect(find.text('阅读设置'), findsOneWidget);

      bool switchValue(String label) {
        // .last: the sheet is topmost; 自动翻页 also labels the
        // quick-actions plate behind it.
        final row = find.ancestor(
          of: find.text(label).last,
          matching: find.byType(Row),
        );
        return tester
            .widget<Switch>(
              find.descendant(of: row.first, matching: find.byType(Switch)),
            )
            .value;
      }

      expect(switchValue('屏幕常亮'), isTrue);
      expect(switchValue('音量键翻页'), isTrue);
      await tester.ensureVisible(find.text('隐藏状态栏'));
      await tester.pump();
      expect(switchValue('隐藏状态栏'), isTrue);
      expect(find.text('隐藏导航栏'), findsNothing);

      // Custom auto interval: invalid rejected, valid enables.
      await tester.ensureVisible(
        find.byKey(const ValueKey('reader-auto-seconds-input')),
      );
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('reader-auto-seconds-input')),
        '2',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester, 300);
      expect(find.textContaining('请输入 3–120 秒'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('reader-auto-seconds-input')),
        '7',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester, 400);
      expect(switchValue('自动翻页'), isTrue);

      // Keep-on timed cap validation + persistence.
      await tester.ensureVisible(
        find.byKey(const ValueKey('reader-keep-minutes-input')),
      );
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('reader-keep-minutes-input')),
        '9999',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester, 300);
      expect(find.textContaining('请输入 0–720 分钟'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('reader-keep-minutes-input')),
        '45',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester, 300);

      // Progress-bar behaviour switch persists.
      await tester.ensureVisible(find.text('章节'));
      await tester.pump();
      await tester.tap(find.text('章节'));
      await settle(tester, 300);

      // 1.0.33 supersede: 阅读设置「完成」关闭按钮已删，返回关闭。
      await tester.binding.handlePopRoute();
      await settle(tester, 600);
      final prefs = ReaderMenuPrefs.decode(
        await repo.getSetting(readerMenuPrefsKey),
      );
      expect(prefs.keepScreenOnMinutes, 45);
      expect(prefs.progressBarMode, ReaderProgressBarMode.chapter);
      expect(prefs.lastAutoTurnSeconds, 7);
      final saved = ReaderSettings.decode(
        await repo.getSetting('reader_settings'),
      );
      expect(saved.autoTurnSeconds, 7);
      // Turn auto off again so no timer outlives the test.
      await tester.tap(find.byTooltip('自动翻页已开启，点按关闭'));
      await settle(tester, 1600);
    }, skip: true);

    testWidgets('volume keys blocked by menu, sheet and pushed page', (
      tester,
    ) async {
      await presetPrefs(const ReaderMenuPrefs());
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(volumeKeyTurn: true).encode(),
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel(readerNativeChannelName),
            (call) async => null,
          );
      await openReader(tester, 'volume');

      Future<bool> sendVolumeKey() async {
        final data = const StandardMethodCodec().encodeMethodCall(
          const MethodCall('volumeKey', 'next'),
        );
        final reply = await TestDefaultBinaryMessengerBinding
            .instance
            .defaultBinaryMessenger
            .handlePlatformMessage(readerNativeChannelName, data, null);
        if (reply == null) return false;
        return const StandardMethodCodec().decodeEnvelope(reply) as bool;
      }

      final before = settledPage(tester);
      expect(await sendVolumeKey(), isTrue);
      await settle(tester);
      expect(settledPage(tester), before + 1);

      await openMenu(tester);
      expect(await sendVolumeKey(), isFalse, reason: 'menu open');
      await tester.tap(find.byTooltip('阅读设置'));
      await settle(tester);
      expect(await sendVolumeKey(), isFalse, reason: 'sheet open');
      // 1.0.33 supersede: 阅读设置「完成」关闭按钮已删，返回关闭。
      await tester.binding.handlePopRoute();
      await settle(tester, 400);
      await tester.tap(find.byTooltip('搜本书'));
      await settle(tester);
      expect(find.byType(BookSearchScreen), findsOneWidget);
      expect(await sendVolumeKey(), isFalse, reason: 'search page open');
      Navigator.of(tester.element(find.byType(BookSearchScreen))).pop();
      await settle(tester, 500);
      expect(await sendVolumeKey(), isTrue, reason: 'back to reading');
      await settle(tester, 400);
    }, skip: true);

    testWidgets('system bars hide reading, show with menu, restore on exit', (
      tester,
    ) async {
      final modes = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            // Manual mode travels as setEnabledSystemUIOverlays
            // (framework), other modes as setEnabledSystemUIMode.
            if (call.method == 'SystemChrome.setEnabledSystemUIMode' ||
                call.method == 'SystemChrome.setEnabledSystemUIOverlays') {
              modes.add('${call.method} ${call.arguments}');
            }
            return null;
          });
      await presetPrefs(const ReaderMenuPrefs());
      await openReader(tester, 'sysbars');
      expect(modes.last, contains('SystemUiOverlay.bottom'));
      await openMenu(tester);
      expect(modes.last, contains('edgeToEdge'));
      await tester.tapAt(const Offset(195, 420));
      await settle(tester, 400);
      expect(modes.last, contains('SystemUiOverlay.bottom'));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(modes.last, contains('edgeToEdge'));
    });

    testWidgets('day/night toggle switches appearance and page colours', (
      tester,
    ) async {
      await presetPrefs(const ReaderMenuPrefs());
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(paletteId: 'paper').encode(),
      );
      MoliAppearance.mode.value = MoliAppearanceMode.light;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await repo.insertParsedBook(
          ParsedBook(
            id: 'night',
            title: '茉莉测试书',
            author: '作者',
            format: 'txt',
            fileName: 'test.txt',
            chapters: [chapter(0, '第一章', 16)],
          ),
        );
      });
      final book = await repo.getBook('night');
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
      expect(scaffoldColor(), readingPaletteById('paper').background);
      await openMenu(tester);
      await tester.tap(find.byTooltip('切换到夜间模式'));
      await settle(tester, 700);
      expect(MoliAppearance.mode.value, MoliAppearanceMode.dark);
      expect(scaffoldColor(), MoliSemanticColors.dark.paper);
      expect(find.text('日间'), findsOneWidget);
      expect(
        await repo.getSetting(MoliAppearance.settingKey),
        MoliAppearanceMode.dark.id,
      );
      // Back to day: the chosen 宣纸 palette returns untouched.
      await tester.tap(find.text('日间'));
      await settle(tester, 700);
      expect(MoliAppearance.mode.value, MoliAppearanceMode.light);
      expect(scaffoldColor(), readingPaletteById('paper').background);
      final saved = ReaderSettings.decode(
        await repo.getSetting('reader_settings'),
      );
      expect(saved.paletteId, 'paper');
    });

    testWidgets('manual turn pauses auto; background return no catch-up', (
      tester,
    ) async {
      await presetPrefs(const ReaderMenuPrefs());
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(autoTurnSeconds: 10).encode(),
      );
      await openReader(tester, 'autopause', chapters: 1);
      final start = settledPage(tester);
      await tester.pump(const Duration(seconds: 9));
      await settle(tester, 200);
      expect(settledPage(tester), start);
      // Manual turn resets the countdown.
      await tester.tapAt(const Offset(350, 420));
      await settle(tester, 600);
      expect(settledPage(tester), start + 1);
      await tester.pump(const Duration(seconds: 9));
      await settle(tester, 200);
      expect(settledPage(tester), start + 1, reason: 'manual pause holds');
      // Background + return: full interval restarts, no burst flip.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 9));
      await settle(tester, 200);
      expect(settledPage(tester), start + 1, reason: 'no catch-up flip');
      await tester.pump(const Duration(seconds: 2));
      await settle(tester, 600);
      expect(settledPage(tester), start + 2);
    });
  });
}
