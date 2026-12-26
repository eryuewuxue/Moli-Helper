// 1.0.16 reader heat + chunked pagination (C group):
// background timer cancellation, route/palette blur holds,
// brightness-slider isolation + channel throttling, info-clock
// notifier isolation, SVG pre-raster cache, statistics single
// transaction, and chunked
// pagination identical to the synchronous path page-for-page.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/moli_date.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

String _pageSignature(List<ReaderPage> pages) => [
  for (final page in pages)
    [
      page.chapterTitle,
      page.chapterTitleHeight.toStringAsFixed(4),
      page.volumeTitle,
      for (final f in page.fragments)
        '${f.blockIndex}:${f.type.name}:${f.start}-${f.end}:'
            '${f.leadingGap.toStringAsFixed(4)}/'
            '${f.trailingGap.toStringAsFixed(4)}/'
            '${f.height.toStringAsFixed(4)}/'
            '${f.boxTop}/${f.boxBottom}/'
            '${f.tableRowStart}-${f.tableRowEnd}/'
            '${f.sliceOffset.toStringAsFixed(4)}/'
            '${f.sliceContentHeight.toStringAsFixed(4)}',
    ].join(','),
].join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('chunked pagination == synchronous, page for page', () {
    final corpora = <String, List<ContentBlock>>{
      'plain paragraphs': [
        for (var i = 0; i < 30; i++)
          ContentBlock.paragraph(
            '第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
            '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
            '又忍不住再读一遍，心里想着明天要去的地方和要见的人。',
          ),
      ],
      'one huge paragraph': [ContentBlock.paragraph('字' * 30000)],
      'short dialogue': [
        for (var i = 0; i < 120; i++)
          ContentBlock.paragraph(i.isEven ? '“走吧。”' : '“嗯。”她点头。'),
      ],
      'mixed rich blocks': [
        const ContentBlock.heading('第一章 风从海上来', level: 2),
        ContentBlock.paragraph('开头一段。' * 40),
        ContentBlock.quote('有些路，要一个人慢慢走。\n有些话，要等很多年。' * 6),
        const ContentBlock.divider(),
        ContentBlock.listItem(
          '第一项内容，写得长一些来占行。' * 3,
          kind: ListKind.unordered,
          marker: '•',
        ),
        ContentBlock.listItem(
          '第二项。' * 20,
          kind: ListKind.ordered,
          marker: '2.',
        ),
        ContentBlock.table([
          TableRowData([
            TableCellData(text: '名字'),
            TableCellData(text: '说明'),
          ], header: true),
          for (var i = 0; i < 24; i++)
            TableRowData([
              TableCellData(text: '行$i'),
              TableCellData(text: '这一格的文字比较长，需要折行显示。' * 2),
            ]),
        ]),
        const ContentBlock.image(7, text: '插图'),
        ContentBlock.paragraph('尾声：潮水退去以后，沙滩上留下细细的纹路。' * 30),
      ],
      'empty': const [],
      'volume only': const [],
    };
    final styleSets = <String, ReaderSettings>{
      'default': const ReaderSettings(),
      'large type': const ReaderSettings(fontSize: 26, lineHeight: 1.9),
      'tight': const ReaderSettings(
        fontSize: 15,
        lineHeight: 1.4,
        paragraphSpacing: 0.2,
      ),
    };

    for (final corpus in corpora.entries) {
      for (final styleSet in styleSets.entries) {
        test('${corpus.key} / ${styleSet.key}', () async {
          final styles = ReaderStyles(
            settings: styleSet.value,
            palette: readingPalettes.first,
          );
          final volumeTitle = corpus.key == 'volume only' ? '第一卷' : null;
          final sync = paginateBlocks(
            blocks: corpus.value,
            styles: styles,
            maxWidth: 320,
            maxHeight: 520,
            chapterTitle: '第一章',
            volumeTitle: volumeTitle,
          );
          var yields = 0;
          final chunked = await paginateBlocksChunked(
            blocks: corpus.value,
            styles: styles,
            maxWidth: 320,
            maxHeight: 520,
            chapterTitle: '第一章',
            volumeTitle: volumeTitle,
            // Zero budget: yield at every slice boundary, the
            // most fragmented execution possible.
            budget: Duration.zero,
            onYield: () => yields++,
          );
          expect(chunked, isNotNull);
          expect(_pageSignature(chunked!), _pageSignature(sync));
          if (corpus.value.length > 3) {
            expect(
              yields,
              greaterThan(0),
              reason: 'chunked path must actually slice',
            );
          }
        });
      }
    }

    test('cancellation returns null and stops work', () async {
      final styles = ReaderStyles(
        settings: const ReaderSettings(),
        palette: readingPalettes.first,
      );
      var checks = 0;
      final result = await paginateBlocksChunked(
        blocks: [ContentBlock.paragraph('字' * 60000)],
        styles: styles,
        maxWidth: 320,
        maxHeight: 520,
        budget: Duration.zero,
        isCancelled: () => ++checks > 3,
      );
      expect(result, isNull);
    });
  });

  group('statistics single transaction (repository)', () {
    late AppDatabase db;
    late LibraryRepository repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() => db.close());

    test('incrementSettings adds day + total atomically', () async {
      await repo.setSetting('day', '100');
      await repo.incrementSettings({'day': 30, 'total': 30});
      expect(await repo.getSetting('day'), '130');
      expect(await repo.getSetting('total'), '30');
      await repo.incrementSettings({'day': 5, 'total': 5});
      expect(await repo.getSetting('day'), '135');
      expect(await repo.getSetting('total'), '35');
      // Garbage stored value counts as 0, as before.
      await repo.setSetting('day', 'oops');
      await repo.incrementSettings({'day': 7});
      expect(await repo.getSetting('day'), '7');
    });

    test('cross-midnight segment books seconds to both days', () {
      // 23:59:30 -> 00:01:00 next day: 30s to the old day,
      // 60s to the new day, nothing lost at the cut.
      final allocation = statsFlushAllocation([
        (
          start: DateTime(2026, 12, 23, 23, 59, 30),
          end: DateTime(2026, 12, 24, 0, 1, 0),
        ),
      ], const {});
      expect(allocation.secondsByDay, {
        'stats_today_seconds_2026-12-23': 30,
        'stats_today_seconds_2026-12-24': 60,
      });
      expect(allocation.remainderMicros, isEmpty);
    });

    test('cross-midnight sub-second remainders carry per day', () {
      // 23:59:59.6 -> 00:00:00.6: 0.4s old day + 0.6s new day,
      // neither reaches a whole second yet; both carry over.
      final first = statsFlushAllocation([
        (
          start: DateTime(2026, 12, 23, 23, 59, 59, 600),
          end: DateTime(2026, 12, 24, 0, 0, 0, 600),
        ),
      ], const {});
      expect(first.secondsByDay, isEmpty);
      expect(first.remainderMicros, {
        'stats_today_seconds_2026-12-23': 400000,
        'stats_today_seconds_2026-12-24': 600000,
      });
      // Next flush adds 0.7s on the new day: 0.6+0.7 books 1s
      // there; the old day's 0.4s still waits for its own day.
      final second = statsFlushAllocation([
        (
          start: DateTime(2026, 12, 24, 0, 0, 10),
          end: DateTime(2026, 12, 24, 0, 0, 10, 700),
        ),
      ], first.remainderMicros);
      expect(second.secondsByDay, {'stats_today_seconds_2026-12-24': 1});
      expect(second.remainderMicros, {
        'stats_today_seconds_2026-12-23': 400000,
        'stats_today_seconds_2026-12-24': 300000,
      });
    });

    test('same-day and multi-day segments split exactly', () {
      final sameDay = statsMicrosByDay(
        DateTime(2026, 12, 23, 10),
        DateTime(2026, 12, 23, 10, 2),
      );
      expect(sameDay, {'stats_today_seconds_2026-12-23': 120000000});
      final multiDay = statsFlushAllocation([
        (start: DateTime(2026, 12, 23, 23), end: DateTime(2026, 12, 25, 1)),
      ], const {});
      expect(multiDay.secondsByDay, {
        'stats_today_seconds_2026-12-23': 3600,
        'stats_today_seconds_2026-12-24': 86400,
        'stats_today_seconds_2026-12-25': 3600,
      });
      // Degenerate segments book nothing.
      expect(
        statsMicrosByDay(DateTime(2026, 12, 23), DateTime(2026, 12, 23)),
        isEmpty,
      );
    });

    test('claimOnceCounter claims exactly once', () async {
      expect(
        await repo.claimOnceCounter(guardKey: 'g1', countKey: 'finished'),
        isTrue,
      );
      expect(await repo.getSetting('g1'), '1');
      expect(await repo.getSetting('finished'), '1');
      expect(
        await repo.claimOnceCounter(guardKey: 'g1', countKey: 'finished'),
        isFalse,
      );
      expect(await repo.getSetting('finished'), '1');
      expect(
        await repo.claimOnceCounter(guardKey: 'g2', countKey: 'finished'),
        isTrue,
      );
      expect(await repo.getSetting('finished'), '2');
    });
  });

  group('source guards', () {
    final reader = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    final pagination = File('lib/features/reader/pagination.dart')
        .readAsStringSync();

    test('justificationInfo deleted with stretch (1.0.32 grid)', () {
      expect(pagination, isNot(contains('justificationInfo')));
      expect(pagination, isNot(contains('lineStretch')));
      expect(reader, isNot(contains('lineStretch')));
    });

    test('page cache token uses target palette id, not ARGB', () {
      final tokenStart = reader.indexOf('final token = (');
      final token = reader.substring(tokenStart, tokenStart + 1400);
      expect(token, contains('palette.id'));
      // Reader palette switches paint the endpoint immediately, so the cache
      // key is (palette identity + ink), not a transient animation epoch.
      expect(token, isNot(contains('_paletteCacheEpoch')));
      expect(token, contains('palette.brightness'));
      expect(token, isNot(contains('toARGB32')));
    });

    test('info clock writes a notifier, never setState', () {
      final start = reader.indexOf('Future<void> _refreshInfoClock()');
      final body = reader.substring(start, start + 1200);
      expect(body, contains('_infoClock.value ='));
      expect(body, isNot(contains('setState')));
    });

    test('route + secondary animation drive the blur hold', () {
      expect(reader, contains('route?.secondaryAnimation'));
      expect(reader, contains('_routeAnimating'));
      expect(reader, contains('_detachRouteAnimations();'));
    });

    test('background cancels auto/stats/info timers', () {
      final start = reader.indexOf('void didChangeAppLifecycleState');
      final body = reader.substring(start, start + 2600);
      expect(body, contains('_autoTurnTimer?.cancel()'));
      expect(body, contains('_statsTimer?.cancel()'));
      expect(body, contains('_infoClockTimer?.cancel()'));
      expect(body, contains('_armStatsTimer()'));
      expect(body, contains('_syncInfoClock(refreshNow: true)'));
    });

    test('stats day key still the shared format', () {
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

    Future<Book> insertBook(
      WidgetTester tester,
      String id,
      List<ParsedChapter> chapters,
    ) async {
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
          ),
        );
      });
      return (await repo.getBook(id))!;
    }

    Future<void> openReader(
      WidgetTester tester,
      String id,
      List<ParsedChapter> chapters,
    ) async {
      final book = await insertBook(tester, id, chapters);
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(key: UniqueKey(), book: book, repository: repo),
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

    final footerRe = RegExp(r'^(\d+)/(\d+)$');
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
      found.sort((a, b) => a.left.abs().compareTo(b.left.abs()));
      return (found.first.page, found.first.count);
    }

    testWidgets(
      'background: auto-turn timer cancelled, resumes a full interval',
      (tester) async {
        await repo.setSetting(
          'reader_settings',
          const ReaderSettings(autoTurnSeconds: 5).encode(),
        );
        await openReader(tester, 'bg', [chapter(0, '第一章', 40)]);
        final start = settledFooter(tester).$1;

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        // Way past several auto-turn intervals + stats flushes.
        await tester.pump(const Duration(seconds: 32));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await settle(tester, 400);
        expect(
          settledFooter(tester).$1,
          start,
          reason: 'no catch-up flips while backgrounded',
        );

        // Re-armed on resume: one full interval turns one page.
        await tester.pump(const Duration(seconds: 5));
        await settle(tester, 400);
        expect(settledFooter(tester).$1, start + 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'route transition suspends edge blur, quiet resume restores it',
      (tester) async {
        final book = await insertBook(tester, 'route', [chapter(0, '第一章', 16)]);
        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            home: const Scaffold(body: Center(child: Text('书架'))),
          ),
        );
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => ReaderScreen(book: book, repository: repo),
          ),
        );
        // Mid route transition: no backdrop blur layers at all.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.byType(ReaderScreen), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ReaderScreen),
            matching: find.byType(BackdropFilter),
          ),
          findsNothing,
          reason: 'blur held during route transition',
        );
        // 1.0.17: pure reading stays blur-free after settling;
        // blur appears only with the menu.
        await settle(tester, 1200);
        expect(
          find.descendant(
            of: find.byType(ReaderScreen),
            matching: find.byType(BackdropFilter),
          ),
          findsNothing,
          reason: 'pure reading has no edge blur',
        );
        await tester.tapAt(const Offset(195, 420));
        await settle(tester, 600);
        expect(
          find.descendant(
            of: find.byType(ReaderScreen),
            matching: find.byType(BackdropFilter),
          ),
          findsWidgets,
          reason: 'menu up restores edge blur',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('brightness drag: throttled pushes, no keep/volume re-sends', (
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
      await openReader(tester, 'bright', [chapter(0, '第一章', 16)]);
      await tester.tapAt(const Offset(195, 420));
      await settle(tester);
      final slider = find.byKey(const ValueKey('reader-brightness-slider'));
      expect(slider, findsOneWidget);
      calls.clear();

      final gesture = await tester.startGesture(tester.getCenter(slider));
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(const Offset(-6, 0));
        await tester.pump();
      }
      int count(String method) => calls.where((c) => c.method == method).length;
      expect(
        count('setKeepScreenOn'),
        0,
        reason: 'keep-on only pushed when the switch changes',
      );
      expect(
        count('setVolumeKeyTurn'),
        0,
        reason: 'volume-key only pushed when the switch changes',
      );
      expect(
        count('setBrightness'),
        lessThanOrEqualTo(2),
        reason: 'drag pushes throttled, not one per tick',
      );
      // Slider itself tracks the finger via the notifier.
      expect(tester.widget<Slider>(slider).value, lessThan(0.5));

      await gesture.up();
      await settle(tester, 800);
      final saved = ReaderSettings.decode(
        await repo.getSetting('reader_settings'),
      );
      expect(saved.brightnessMode, ReaderBrightnessMode.manual);
      expect(saved.brightnessValue, lessThan(0.5));
      expect(count('setKeepScreenOn'), 0);
      expect(count('setVolumeKeyTurn'), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'day/night toggle keeps blur active with instant palette switch',
      (tester) async {
        await openReader(tester, 'night', [chapter(0, '第一章', 16)]);
        await settle(tester, 600);
        expect(find.byType(BackdropFilter), findsNothing);
        await tester.tapAt(const Offset(195, 420));
        await settle(tester);
        expect(find.byType(BackdropFilter), findsWidgets);
        final nightButton = find.byIcon(Icons.dark_mode_outlined);
        expect(nightButton, findsOneWidget);
        await tester.tap(nightButton);
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          find.byType(BackdropFilter),
          findsWidgets,
          reason:
              'palette switches to its endpoint directly; menus stay blurred',
        );
        await settle(tester, 1000);
        expect(find.byType(BackdropFilter), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('SVG raster cache: repeat builds reuse one raster', (
      tester,
    ) async {
      ReaderCachedSvgPicture.debugClearCaches();
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" '
          'viewBox="0 0 100 100">'
          '<rect width="100" height="100" fill="#1565E8"/>'
          '<circle cx="50" cy="50" r="30" fill="#FFFFFF"/></svg>';
      Widget host(double size) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: size,
              height: size,
              child: const ReaderCachedSvgPicture(
                svgText: svg,
                fit: BoxFit.cover,
                placeholder: ColoredBox(color: Color(0xFFEEEEEE)),
                error: Text('err'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpWidget(host(200));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      expect(ReaderCachedSvgPicture.debugRasterCacheEntries, 1);

      // Same content, same size bucket: no new raster.
      await tester.pumpWidget(host(210));
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      expect(ReaderCachedSvgPicture.debugRasterCacheEntries, 1);

      // Different size bucket: one more raster, still bounded.
      await tester.pumpWidget(host(390));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      expect(ReaderCachedSvgPicture.debugRasterCacheEntries, 2);
      expect(tester.takeException(), isNull);
    });
  });
}
