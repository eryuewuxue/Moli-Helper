// batch235: 书签/划线/笔记分享改图片（分页不截断、无 txt 路径），
// 书签页与划线/笔记页设计功能对齐（卡片行/分组/筛选/顶栏多选/
// 底部多选胶囊/分享图片/删除）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/highlights_screen.dart';
import 'package:moli_reader/widgets/export_text.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shootBoundary(
  WidgetTester tester,
  Finder boundaryFinder,
  String name, {
  double pixelRatio = 2,
}) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(boundaryFinder);
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: pixelRatio);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

Future<void> _loadFonts() async {
  // Test hosts render CJK as tofu; load real faces under the app's
  // family names so the screenshots are readable. Absent: skip.
  Future<void> load(String family, String path) async {
    final file = File(path);
    if (!file.existsSync()) return;
    final loader = FontLoader(family);
    loader.addFont(file.readAsBytes().then((b) => ByteData.sublistView(b)));
    await loader.load();
  }

  await load('Noto Serif SC', 'assets/fonts/NotoSerifSC-VF.ttf');
  await load(
    'Noto Sans CJK SC',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
  );
  // Default (null-family) text resolves to Roboto in tests.
  await load('Roboto', '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc');
  await load(
    'MaterialIcons',
    '/home/hatch/workspace/tools/flutter/bin/cache/artifacts/'
        'material_fonts/MaterialIcons-Regular.otf',
  );
}

void main() {
  setUpAll(_loadFonts);
  group('分享图分页：内容完整不截断', () {
    test('超长单条切多页，拼接还原原文，出处只在末段', () {
      final paragraph = '茉莉在窗边读书，雨声很轻，旧书页里夹着一朵干花。' * 12;
      final text = List.filled(14, paragraph).join('\n\n');
      final pages = paginateShareItems([
        ShareItem(text: text, source: '《茉莉与旧书页》· 第一章', bookTitle: '茉莉与旧书页'),
      ]);
      expect(pages.length, greaterThan(1));
      final segments = [for (final page in pages) ...page];
      expect(segments.map((s) => s.text).join(), text);
      expect(segments.first.continued, isFalse);
      expect(segments.skip(1).every((s) => s.continued), isTrue);
      expect(segments.last.source, contains('第一章'));
      expect(
        segments.take(segments.length - 1).every((s) => s.source.isEmpty),
        isTrue,
      );
    });

    test('多条顺序保留，每页行数不超预算（含出处行）', () {
      final items = [
        for (var i = 0; i < 30; i++)
          ShareItem(text: '第$i条摘录，${'字' * 120}', source: '出处$i'),
      ];
      final pages = paginateShareItems(items);
      expect(pages.length, greaterThan(1));
      final flat = [for (final page in pages) ...page];
      expect(flat.map((e) => e.text), items.map((e) => e.text));
      for (final page in pages) {
        final lines = page.fold<int>(
          0,
          (sum, item) => sum + shareCardEstimatedLines(item.text) + 2,
        );
        expect(lines, lessThanOrEqualTo(shareCardMaxLinesPerPage));
      }
    });

    test('无 txt 分享路径：源码与原生只剩图片分享', () {
      for (final path in [
        'lib/widgets/export_text.dart',
        'lib/features/library/bookmarks_list.dart',
        'lib/features/library/highlights_screen.dart',
        'lib/features/reader/contents_sheet.dart',
        'android/app/src/main/kotlin/com/moli/reader/moli_reader/MainActivity.kt',
      ]) {
        final source = File(path).readAsStringSync();
        expect(source, isNot(contains('shareText')), reason: path);
        expect(source, isNot(contains('buildStyledShareText')), reason: path);
      }
      final mainActivity = File(
        'android/app/src/main/kotlin/com/moli/reader/moli_reader/MainActivity.kt',
      ).readAsStringSync();
      expect(mainActivity, contains('"shareImages"'));
      expect(mainActivity, contains('ACTION_SEND_MULTIPLE'));
      expect(mainActivity, contains('FileProvider.getUriForFile'));
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, contains('androidx.core.content.FileProvider'));
      expect(manifest, contains(r'${applicationId}.fileprovider'));
      final paths = File('android/app/src/main/res/xml/file_paths.xml')
          .readAsStringSync();
      expect(paths, contains('<cache-path'));
      expect(paths, contains('share_cards/'));
    });
  });

  group('分享预览：分享图片走系统分享', () {
    final calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.moli.reader/share'),
            (call) async {
              calls.add(call);
              return true;
            },
          );
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.moli.reader/share'),
            null,
          );
    });

    testWidgets('长内容多页 PNG 一次分享，样张截图', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final longText = List.filled(
        22,
        '茉莉在窗边读书，雨声很轻，旧书页里夹着一朵干花，她把这一页折了一个小角。',
      ).join('\n\n');
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showSharePreview(
                  context,
                  title: '分享划线',
                  items: [
                    ShareItem(
                      text: longText,
                      source: '《茉莉与旧书页》· 第一章 雨夜',
                      bookTitle: '茉莉与旧书页',
                      author: '沈知白',
                      coverSeed: 'b1',
                    ),
                    const ShareItem(
                      text: '愿君莫离。\n笔记：这一句要记住。',
                      source: '《茉莉与旧书页》· 第二章',
                      bookTitle: '茉莉与旧书页',
                      author: '沈知白',
                      coverSeed: 'b1',
                    ),
                  ],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('分享图片'), findsOneWidget);
      expect(find.text('存图'), findsOneWidget);
      expect(find.text('复制'), findsNothing);
      expect(find.textContaining('张图'), findsOneWidget);

      // 样张：实际分享出去的第一张卡片图。
      await _shootBoundary(
        tester,
        find
            .ancestor(
              of: find.byKey(const ValueKey('share-card-0')),
              matching: find.byType(RepaintBoundary),
            )
            .first,
        'batch235-share-image.png',
        pixelRatio: 3,
      );

      await tester.tap(find.text('分享图片'));
      // PNG rasterisation completes on the real engine; alternate
      // real-async waits with fake-zone pumps until it lands.
      for (var i = 0; i < 20 && calls.isEmpty; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
      }
      await tester.pump();
      expect(calls, hasLength(1));
      expect(calls.single.method, 'shareImages');
      final images = (calls.single.arguments as Map)['images'] as List<Object?>;
      expect(images.length, greaterThan(1));
      for (final image in images) {
        final bytes = image as Uint8List;
        // PNG magic.
        expect(bytes.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
      }
    });
  });

  group('书签页与划线/笔记页对齐', () {
    late AppDatabase db;
    late LibraryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() async => db.close());

    Future<void> seed() async {
      for (final (id, title) in [('b1', '茉莉与旧书页'), ('b2', '山外山')]) {
        await db
            .into(db.books)
            .insert(
              BooksCompanion.insert(
                id: id,
                title: title,
                author: const Value('沈知白'),
                format: 'txt',
                fileName: '$id.txt',
                addedAt: 1000,
              ),
            );
      }
      await repo.addBookmark(
        bookId: 'b1',
        chapterIndex: 0,
        blockIndex: 0,
        charOffset: 0,
        chapterTitle: '第一章 雨夜',
        excerpt: '茉莉在窗边读书，雨声很轻，旧书页里夹着一朵干花。',
      );
      await repo.addBookmark(
        bookId: 'b1',
        chapterIndex: 1,
        blockIndex: 2,
        charOffset: 0,
        chapterTitle: '第二章 归人',
        excerpt: '她把这一页折了一个小角，像给日子留一扇小窗。',
      );
      await repo.addBookmark(
        bookId: 'b2',
        chapterIndex: 0,
        blockIndex: 0,
        charOffset: 0,
        chapterTitle: '第一章 登山',
        excerpt: '山外有山，云外有云，脚步却只在当下。',
      );
      await repo.addHighlight(
        bookId: 'b1',
        chapterIndex: 0,
        blockIndex: 0,
        startOffset: 0,
        endOffset: 2,
        excerpt: '划线摘录',
        colorArgb: 0xFFFFF59D,
      );
    }

    Future<void> pumpCollection(WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, child) =>
              RepaintBoundary(key: const ValueKey('shot'), child: child!),
          home: HighlightsScreen(repository: repo),
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.tap(find.widgetWithText(ChoiceChip, '书签'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
    }

    testWidgets('标题计数/筛选/卡片分组/多选胶囊/分享图片/删除同款，截图', (tester) async {
      await seed();
      await pumpCollection(tester);

      // 与划线页同款：标题带计数、书籍筛选 chips、卡片行、书名分组头。
      expect(find.text('书签 · 3 枚'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '全部书籍'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '茉莉与旧书页'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '山外山'), findsOneWidget);
      expect(find.text('《茉莉与旧书页》'), findsOneWidget);
      expect(find.text('《山外山》'), findsOneWidget);
      expect(find.byType(Card), findsNWidgets(3));
      expect(find.byTooltip('多选'), findsOneWidget);
      expect(find.textContaining('点按跳回原文'), findsNWidgets(3));

      await _shootBoundary(
        tester,
        find.byKey(const ValueKey('shot')),
        'batch235-bookmarks-page.png',
      );

      // 顶栏多选钮 → 底部多选胶囊（全选/反选/分享/删除/取消）。
      await tester.tap(find.byTooltip('多选'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('已选 0 枚'), findsOneWidget);
      expect(find.text('全选'), findsOneWidget);
      expect(find.text('反选'), findsOneWidget);
      expect(find.byTooltip('分享所选'), findsOneWidget);
      expect(find.byTooltip('删除所选'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);

      await tester.tap(find.text('全选'));
      await tester.pump();
      expect(find.text('已选 3 枚'), findsOneWidget);

      // 分享所选 → 图片分享预览（无复制/txt）。
      await tester.tap(find.byTooltip('分享所选'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('分享书签'), findsOneWidget);
      expect(find.text('分享图片'), findsOneWidget);
      expect(find.text('复制'), findsNothing);
      Navigator.of(tester.element(find.text('分享书签'))).pop();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));

      // 取消退出多选；长按进入多选（同划线页）。
      await tester.tap(find.text('取消'));
      await tester.pump();
      expect(find.textContaining('已选'), findsNothing);
      await tester.longPress(find.textContaining('山外有山'));
      await tester.pump();
      expect(find.text('已选 1 枚'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pump();

      // 单条删除保留（卡片尾部删除钮）。
      await tester.tap(find.byTooltip('删除书签：第一章 登山'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('已删除书签'), findsOneWidget);
      expect(find.text('书签 · 2 枚'), findsOneWidget);
      expect(await repo.listAllBookmarks(), hasLength(2));
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('书籍筛选只显该书书签', (tester) async {
      await seed();
      await pumpCollection(tester);
      await tester.tap(find.widgetWithText(ChoiceChip, '山外山'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('书签 · 1 枚'), findsOneWidget);
      expect(find.byType(Card), findsOneWidget);
      expect(find.textContaining('山外有山'), findsOneWidget);
      expect(find.textContaining('茉莉在窗边'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
