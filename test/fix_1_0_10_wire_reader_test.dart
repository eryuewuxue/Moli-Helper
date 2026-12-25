import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/backup.dart' show searchBlocks;
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/custom_background.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/features/reader/pagination.dart'
    show chineseSearchVariants;
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

/// 1.0.10 wiring task 2: reader chrome templates + battery channel,
/// background bottom layer, 简繁 book search, brightness follow-system
/// entry in the interface panel.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('简繁 book search', () {
    test('searchBlocks matches either script once, in order', () {
      final hits = searchBlocks(
        const [ContentBlock.paragraph('國與家，头发与夢想，国与家。')],
        '国与家',
        chapterIndex: 0,
        chapterTitle: '第一章',
        variants: chineseSearchVariants('国与家'),
      );
      expect(hits, hasLength(2));
      expect(hits[0].startOffset, 0);
      expect(hits[1].startOffset, 10);
      // Reverse direction: traditional query, simplified text.
      final reverse = searchBlocks(
        const [ContentBlock.paragraph('头发与梦想')],
        '頭髮',
        chapterIndex: 0,
        chapterTitle: '第一章',
        variants: chineseSearchVariants('頭髮'),
      );
      expect(reverse, hasLength(1));
      expect(reverse.single.startOffset, 0);
    });

    test('repository searchInBook crosses scripts', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      await repo.insertParsedBook(
        ParsedBook(
          id: 'wire-search',
          title: '繁体书',
          author: '作者',
          format: 'txt',
          fileName: 'test.txt',
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [ContentBlock.paragraph('她站在國門前，想起頭髮上的雨。')],
            ),
          ],
        ),
      );
      final book = (await repo.getBook('wire-search'))!;
      final simplified = await repo.searchInBook(book, '国门');
      expect(simplified, hasLength(1));
      expect(
        simplified.single.excerpt.substring(
          simplified.single.excerptMatchStart,
          simplified.single.excerptMatchStart + simplified.single.matchLength,
        ),
        '國門',
      );
      expect(await repo.searchInBook(book, '頭髮'), hasLength(1));
    });
  });

  group('reader chrome wiring', () {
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

    Future<void> settle(WidgetTester tester, [int ms = 500]) async {
      var remaining = ms;
      while (remaining > 0) {
        final step = remaining > 50 ? 50 : remaining;
        await tester.pump(Duration(milliseconds: step));
        remaining -= step;
      }
    }

    Future<void> openReader(
      WidgetTester tester, {
      required ReaderSettings settings,
      int? battery,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel(readerNativeChannelName),
            (call) async {
              calls.add(call.method);
              return call.method == 'batteryPercent' ? battery : null;
            },
          );
      await repo.setSetting(
        readerMenuPrefsKey,
        const ReaderMenuPrefs().encode(),
      );
      await repo.setSetting('reader_settings', settings.encode());
      await tester.runAsync(() async {
        await repo.insertParsedBook(
          ParsedBook(
            id: 'wire-reader',
            title: '茉莉测试书',
            author: '作者',
            format: 'txt',
            fileName: 'test.txt',
            chapters: [
              ParsedChapter(
                title: '第一章 风起',
                blocks: [
                  for (var i = 0; i < 16; i++)
                    ContentBlock.paragraph(
                      '第$i段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                      '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。',
                    ),
                ],
              ),
            ],
          ),
        );
      });
      final book = await repo.getBook('wire-reader');
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(book: book!, repository: repo),
        ),
      );
      await tester.pump();
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(calls, contains('batteryPercent'));
    }

    testWidgets('templates render chapter/time/battery/page/book/progress', (
      tester,
    ) async {
      await openReader(tester, settings: const ReaderSettings(), battery: 80);
      // Header left {章节}, right {时间} {电量图标}; footer
      // {页码}/{总页数} · {书名} · {阅读进度}. Adjacent pages in the
      // PageView render their own chrome, hence findsWidgets.
      expect(find.text('第一章 风起'), findsWidgets);
      expect(find.textContaining(RegExp(r'^\d{2}:\d{2}')), findsWidgets);
      expect(find.text('80%'), findsWidgets);
      expect(find.byIcon(Icons.battery_6_bar), findsWidgets);
      expect(find.textContaining(RegExp(r'^1/\d+$')), findsWidgets);
      expect(find.text('茉莉测试书'), findsWidgets);
      expect(find.textContaining(RegExp(r'^\d+%$')), findsWidgets);
      // Background layer rides each whole page (1.0.22 slide is
      // whole-page like cover); adjacent pages render their own.
      expect(find.byType(ReaderBackgroundLayer), findsWidgets);
    });

    testWidgets('unknown battery renders no battery segment', (tester) async {
      await openReader(tester, settings: const ReaderSettings(), battery: null);
      expect(find.textContaining(RegExp(r'^\d{2}:\d{2}$')), findsWidgets);
      expect(find.byIcon(Icons.battery_6_bar), findsNothing);
      expect(find.byIcon(Icons.battery_full), findsNothing);
    });

    testWidgets('custom templates, sizes and colours are honoured', (
      tester,
    ) async {
      await openReader(
        tester,
        settings: const ReaderSettings().copyWith(
          headerLeft: 'H{页码}',
          headerCenter: '',
          headerRight: '{书名}',
          footerLeft: 'F{阅读进度}',
          footerCenter: '',
          footerRight: '{章节}',
          headerFontSize: 14,
          footerFontSize: 13,
          infoTextColorArgb: 0xFFB03A2E,
          headerMarginLeft: 8,
          footerMarginRight: 8,
        ),
        battery: null,
      );
      final header = tester.widget<Text>(find.text('H1').first);
      expect(header.style!.fontSize, 14);
      expect(header.style!.color, const Color(0xFFB03A2E));
      final footer = tester
          .widgetList<Text>(find.byType(Text))
          .firstWhere((t) => (t.data ?? '').startsWith('F'));
      expect(footer.style!.fontSize, 13);
      // Header left margin 8dp from the screen edge.
      expect(tester.getTopLeft(find.text('H1').first).dx, 8);
    });
  });

  testWidgets('interface panel: no brightness entry, page-turn in its place '
      '(1.0.15)', (tester) async {
    tester.view.physicalSize = const Size(400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var current = const ReaderSettings().copyWith(
      brightnessMode: ReaderBrightnessMode.manual,
      brightnessValue: 0.4,
    );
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
    // Panel brightness entry deleted (1.0.15); brightness itself
    // lives on the reader menu slider, settings untouched here.
    expect(find.text('亮度'), findsNothing);
    expect(find.text('跟随系统'), findsNothing);
    expect(find.text('翻页动画'), findsOneWidget);
    expect(find.text('滑动'), findsOneWidget);
    expect(current.brightnessMode, ReaderBrightnessMode.manual);
    expect(current.brightnessValue, 0.4);
  });
}
