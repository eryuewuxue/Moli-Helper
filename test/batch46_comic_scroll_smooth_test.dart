// Batch46: 条漫滚动丝滑——Bouncing 物理低拖动阈值 +
// dragStartBehavior.down 立即跟手、预构建/图层收敛。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/widgets/moli_refresh_indicator.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<Uint8List> _panelPng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const size = Size(800, 1200);
  canvas.drawRect(
    Offset.zero & size,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(size.width, size.height),
        [const Color(0xFF8FB8E8), const Color(0xFF33587F)],
      ),
  );
  canvas.drawCircle(
    const Offset(400, 480),
    200,
    Paint()..color = Colors.white.withValues(alpha: 0.85),
  );
  final image = await recorder.endRecording().toImage(800, 1200);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

Future<void> _pumpComic(WidgetTester tester, {bool hold = false}) async {
  tester.view.physicalSize = const Size(412 * 2, 915 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final repo = LibraryRepository(db);
  addTearDown(db.close);
  late Book book;
  late Uint8List png;
  await tester.runAsync(() async {
    await repo.setSetting(ComicReaderScreen.modeSettingKey, 'scroll');
    await repo.insertParsedBook(
      ParsedBook(
        id: 'comic-scroll-gesture',
        title: '星尘旅人',
        author: '画师甲',
        format: 'extension',
        fileName: 'comic',
        chapters: [
          ParsedChapter(title: '第1话', blocks: const [], locator: 'ch0'),
          ParsedChapter(title: '第2话', blocks: const [], locator: 'ch1'),
        ],
      ),
    );
    book = (await repo.getBook('comic-scroll-gesture'))!;
    png = await _panelPng();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, child) =>
          RepaintBoundary(key: const ValueKey('shot'), child: child),
      home: ComicReaderScreen(
        book: book,
        repository: repo,
        debugImages: const [
          ComicImage(url: 'https://example.com/p1.jpg'),
          ComicImage(url: 'https://example.com/p2.jpg'),
          ComicImage(url: 'https://example.com/p3.jpg'),
          ComicImage(url: 'https://example.com/p4.jpg'),
          ComicImage(url: 'https://example.com/p5.jpg'),
        ],
        debugImageBytes: png,
        debugHoldImages: hold,
      ),
    ),
  );
  for (var i = 0; i < 15; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pump(const Duration(milliseconds: 150));
    if (find.byKey(const ValueKey('comic-scroll-view')).evaluate().isNotEmpty &&
        (hold || find.byType(Image).evaluate().isNotEmpty)) {
      break;
    }
  }
}

double _scrollPixels(WidgetTester tester) {
  final state = tester.state<ScrollableState>(find.byType(Scrollable).first);
  return state.position.pixels;
}

double _maxTransformScale(WidgetTester tester) {
  var maxScale = 1.0;
  for (final element in find.byType(Transform).evaluate()) {
    final widget = element.widget as Transform;
    final scale = widget.transform.getMaxScaleOnAxis();
    if (scale > maxScale) maxScale = scale;
  }
  return maxScale;
}

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 300)),
  );
}

void main() {
  testWidgets('条漫物理低阈值且小步拖动立即跟手', (tester) async {
    await _pumpComic(tester);
    final list = tester.widget<ListView>(
      find.byKey(const ValueKey('comic-scroll-view')),
    );
    // 安卓默认 Clamping 阈值 18dp 起步发滞；Bouncing 3.5dp。
    expect(list.physics, isA<BouncingScrollPhysics>());
    expect(list.physics!.dragStartDistanceMotionThreshold, 3.5);
    expect(list.physics!.minFlingVelocity, 40);
    expect(list.dragStartBehavior, DragStartBehavior.down);
    final before = _scrollPixels(tester);
    // 小步慢拖：每步 -6px 共 5 步（总 30px）。旧物理
    // 前 18px 内容不动、越过 slop 再跳；新物理应近乎
    // 1:1 跟随（位移接近手指行程）。
    final gesture = await tester.startGesture(const Offset(206, 700));
    for (var i = 0; i < 5; i++) {
      await gesture.moveBy(const Offset(0, -6));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final moved = _scrollPixels(tester) - before;
    expect(moved, greaterThan(18), reason: '小步拖动应立即跟手 moved=$moved');
    await _shot(tester, 'batch46-comic-scroll-smooth.png');
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 400));
    await _teardown(tester);
  });

  testWidgets('条漫轻甩有惯性不戛然而止', (tester) async {
    await _pumpComic(tester);
    final before = _scrollPixels(tester);
    await tester.fling(
      find.byKey(const ValueKey('comic-scroll-view')),
      const Offset(0, -300),
      800,
    );
    await tester.pump(const Duration(milliseconds: 100));
    final mid = _scrollPixels(tester);
    await tester.pump(const Duration(milliseconds: 600));
    final after = _scrollPixels(tester);
    expect(mid, greaterThan(before));
    expect(after, greaterThan(mid), reason: '松手后应继续惯性滚动');
    await _teardown(tester);
  });

  testWidgets('条漫慢滑小步累积跟手不滑不动', (tester) async {
    await _pumpComic(tester);
    final before = _scrollPixels(tester);
    // 慢滑：每步只移 2px、间隔 50ms，共 20 步 40px。
    // 旧识别器链（缩放/长按/点按抢竞技场）慢滑易被
    // 长按或缩放吞掉，要多滑两下才动。
    final gesture = await tester.startGesture(const Offset(206, 700));
    for (var i = 0; i < 20; i++) {
      await gesture.moveBy(const Offset(0, -2));
      await tester.pump(const Duration(milliseconds: 50));
    }
    final moved = _scrollPixels(tester) - before;
    expect(moved, greaterThan(24), reason: '慢滑应跟手 moved=$moved');
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
    await _teardown(tester);
  });

  testWidgets('条漫斜滑跟手', (tester) async {
    await _pumpComic(tester);
    final before = _scrollPixels(tester);
    final gesture = await tester.startGesture(const Offset(150, 700));
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(8, -12));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(_scrollPixels(tester), greaterThan(before + 60));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));
    await _teardown(tester);
  });

  testWidgets('下拉刷新与页面加载同一套光圈', (tester) async {
    var refreshed = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: MoliRefreshIndicator(
            onRefresh: () async {
              refreshed++;
              await Future<void>.delayed(const Duration(milliseconds: 200));
            },
            child: ListView(
              children: [
                for (var i = 0; i < 30; i++)
                  SizedBox(height: 60, child: Text('行 $i')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.fling(find.byType(ListView), const Offset(0, 400), 1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final spinner = find.byKey(const ValueKey('moli-pull-refresh-spinner'));
    expect(spinner, findsOneWidget);
    final widget = tester.widget<MoliPageSpinner>(spinner);
    expect(widget, isA<MoliPageSpinner>());
    final size = tester.getSize(spinner);
    expect(size.width, moliPageSpinnerSize);
    expect(size.height, moliPageSpinnerSize);
    await tester.pump(const Duration(milliseconds: 500));
    expect(refreshed, 1);
    await tester.pump(const Duration(milliseconds: 300));
    expect(spinner, findsNothing, reason: '刷新完光圈消失不残留');
  });
}
