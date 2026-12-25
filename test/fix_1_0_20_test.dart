// 1.0.20: header/footer battery icon horizontal (Material
// battery_* glyphs are vertical; rotate 90° CW, cap right, fill
// left-to-right). Pixel assertion: painted glyph bbox wide > tall.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// Locates the SDK MaterialIcons font from the running Flutter test, not a
/// hard-coded Linux checkout path. File name casing differs between SDKs.
String? _materialIconsFontPath() {
  final roots = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?) root,
  ];
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    roots.add(dir.path);
    if (dir.parent.path == dir.path) break;
    dir = dir.parent;
  }
  for (final root in roots) {
    final fontDir = Directory(
      p.join(root, 'bin', 'cache', 'artifacts', 'material_fonts'),
    );
    if (!fontDir.existsSync()) continue;
    for (final entity in fontDir.listSync()) {
      if (entity is File &&
          p.basename(entity.path).toLowerCase() ==
              'materialicons-regular.otf') {
        return entity.path;
      }
    }
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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

  testWidgets('电量图标横版：像素宽>高，电极右，与百分比对齐', (tester) async {
    // Widget tests don't load the MaterialIcons font (glyphs paint
    // as square tofu); load the SDK font so pixels are real.
    final fontPath = _materialIconsFontPath();
    expect(
      fontPath,
      isNotNull,
      reason: 'MaterialIcons font must exist in the running Flutter SDK',
    );
    final loader = FontLoader('MaterialIcons')
      ..addFont(
        Future.value(ByteData.view(File(fontPath!).readAsBytesSync().buffer)),
      );
    await loader.load();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(readerNativeChannelName),
          (call) async => call.method == 'batteryPercent' ? 80 : null,
        );
    await tester.runAsync(() async {
      await repo.setSetting('reader_settings', const ReaderSettings().encode());
      await repo.insertParsedBook(
        ParsedBook(
          id: 'battery1020',
          title: '茉莉测试书',
          author: '作者',
          format: 'txt',
          fileName: 'test.txt',
          chapters: [
            ParsedChapter(
              title: '第一章 甲',
              blocks: [
                for (var i = 0; i < 40; i++)
                  ContentBlock.paragraph(
                    '标记$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                    '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。',
                  ),
              ],
            ),
          ],
        ),
      );
    });
    final book = await repo.getBook('battery1020');
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: boundaryKey,
          child: ReaderScreen(book: book!, repository: repo),
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byIcon(Icons.battery_6_bar), findsWidgets);
    expect(find.text('80%'), findsWidgets);

    // Rotated 90° clockwise (cap top -> right).
    final rotated = find.ancestor(
      of: find.byIcon(Icons.battery_6_bar).first,
      matching: find.byType(RotatedBox),
    );
    expect(rotated, findsOneWidget);
    expect(tester.widget<RotatedBox>(rotated).quarterTurns, 1);

    // Layout box wide > tall and vertically aligned with percent.
    final box = find.ancestor(of: rotated, matching: find.byType(SizedBox));
    final boxRect = tester.getRect(box.first);
    expect(boxRect.width, greaterThan(boxRect.height));
    final percentRect = tester.getRect(find.text('80%').first);
    expect((boxRect.center.dy - percentRect.center.dy).abs(), lessThan(3));

    // Pixel assertion: painted glyph bbox inside the icon box.
    final boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    late ui.Image image;
    await tester.runAsync(() async {
      image = await boundary.toImage(pixelRatio: 2);
    });
    final data = await tester.runAsync(
      () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
    );
    final bytes = data!.buffer.asUint8List();
    final w = image.width;
    // Background sample: top-left corner of the icon box.
    int px(int x, int y) {
      final o = (y * w + x) * 4;
      return (bytes[o] << 16) | (bytes[o + 1] << 8) | bytes[o + 2];
    }

    final x0 = (boxRect.left * 2).floor();
    final x1 = (boxRect.right * 2).ceil();
    final y0 = (boxRect.top * 2).floor();
    final y1 = (boxRect.bottom * 2).ceil();
    final bg = px(x0, y0);
    var minX = x1, maxX = x0, minY = y1, maxY = y0, painted = 0;
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        final c = px(x, y);
        final dr = ((c >> 16) & 0xff) - ((bg >> 16) & 0xff);
        final dg = ((c >> 8) & 0xff) - ((bg >> 8) & 0xff);
        final dbv = (c & 0xff) - (bg & 0xff);
        if (dr * dr + dg * dg + dbv * dbv > 900) {
          painted++;
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    expect(painted, greaterThan(0), reason: 'battery glyph painted');
    expect(
      maxX - minX,
      greaterThan(maxY - minY),
      reason: 'glyph bbox ${maxX - minX}x${maxY - minY} must be wide>tall',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('上下滚动真连续：任意偏移停留无吸附，跨页连续', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(pageTurnMode: PageTurnMode.vertical).encode(),
      );
      await repo.insertParsedBook(
        ParsedBook(
          id: 'vertical1020',
          title: '茉莉测试书',
          author: '作者',
          format: 'txt',
          fileName: 'test.txt',
          chapters: [
            ParsedChapter(
              title: '第一章 甲',
              blocks: [
                for (var i = 0; i < 80; i++)
                  ContentBlock.paragraph(
                    '标记$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                    '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页'
                    '读完，又忍不住再读一遍，心里想着明天要去的地方。',
                  ),
              ],
            ),
          ],
        ),
      );
    });
    final book = await repo.getBook('vertical1020');
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderScreen(book: book!, repository: repo),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final pageView = tester.widget<PageView>(
      find.byKey(const ValueKey('reader-pages')),
    );
    expect(pageView.pageSnapping, isFalse);
    expect(pageView.scrollDirection, Axis.vertical);
    final position = tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('reader-pages')),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    // Slow drag up 300px, release with ~no velocity: must rest at
    // an arbitrary offset, NOT snap to a page boundary.
    final gesture = await tester.startGesture(const Offset(195, 600));
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final pixels = position.pixels;
    final viewport = position.viewportDimension;
    expect(pixels, greaterThan(100));
    final frac = (pixels / viewport) % 1;
    expect(
      frac,
      inInclusiveRange(0.05, 0.95),
      reason:
          'rest offset $pixels must not snap to page multiple '
          'of $viewport',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入进度胶囊在底部与完成提示同位', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: const LibraryScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    controller.debugOnImportProgress(
      const ImportProgress(
        name: '大书.epub',
        index: 1,
        total: 2,
        phase: ImportProgressPhase.started,
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    final capsule = find.byKey(const ValueKey('import-progress'));
    expect(capsule, findsOneWidget);
    final rect = tester.getRect(capsule);
    // Bottom relay spot (96dp inset like the SnackBar), never top.
    expect(rect.top, greaterThan(844 / 2));
    expect(844 - rect.bottom, inInclusiveRange(90, 102));
    controller.debugClearImportProgress();
    controller.notifyListeners(); // real finally path notifies too
    await tester.pump();
    expect(capsule, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('EPUB封面整图contain不裁切', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
    );
    await tester.runAsync(() async {
      await repo.setSetting('reader_settings', const ReaderSettings().encode());
      await repo.insertParsedBook(
        ParsedBook(
          id: 'cover1020',
          title: '封面书',
          author: '作者',
          format: 'epub',
          fileName: 'cover.epub',
          assets: [ParsedAsset(bytes: png, mimeType: 'image/png')],
          chapters: [
            ParsedChapter(
              title: '封面',
              blocks: const [ContentBlock.image(0, imageRole: 'background')],
            ),
            ParsedChapter(
              title: '第一章 甲',
              blocks: [ContentBlock.paragraph('正文开始。' * 50)],
            ),
          ],
        ),
      );
    });
    final book = await repo.getBook('cover1020');
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderScreen(book: book!, repository: repo),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final images = find.byType(Image);
    expect(images, findsWidgets);
    expect(tester.widget<Image>(images.first).fit, BoxFit.contain);
    expect(tester.takeException(), isNull);
  });

  test('扉页大字号缩放有绝对上限不溢出', () {
    const settings = ReaderSettings();
    final styles = ReaderStyles(
      settings: settings,
      palette: readingPalettes.first,
    );
    // Nested % font-sizes on title pages stack heading base x
    // block scale x inline scale; all capped at 2.6em.
    final heading = ContentBlock.heading('起点文集', level: 1, fontScale: 4.0);
    expect(
      styles.styleFor(heading).fontSize,
      lessThanOrEqualTo(settings.fontSize * 2.6),
    );
    final para = ContentBlock.paragraph(
      '作者名',
      fontScale: 4.0,
      spans: const [
        InlineSpanData(start: 0, end: 3, style: InlineStyle(fontScale: 4.0)),
      ],
    );
    final built = styles.buildInlineSpan(
      text: para.text,
      start: 0,
      end: para.text.length,
      spans: para.spans,
      baseStyle: styles.styleFor(para),
      effectiveBackground: 0xFFFFFFFF,
    );
    void checkSpans(InlineSpan span) {
      if (span is TextSpan) {
        final size = span.style?.fontSize;
        if (size != null) {
          expect(size, lessThanOrEqualTo(settings.fontSize * 2.6));
        }
        span.children?.forEach(checkSpans);
      }
    }

    checkSpans(built.span);
  });
}
