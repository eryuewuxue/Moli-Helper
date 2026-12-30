// Batch87: 上下滑画面跟手（竖向 PageView，邻集预加载页）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  test('PageView 跟手 + 邻集预取源码断言', () {
    final video = File(
      'lib/features/reader/video_player_screen.dart',
    ).readAsStringSync();
    expect(video, contains('PageView.builder'));
    expect(video, contains('scrollDirection: Axis.vertical'));
    expect(video, contains('_neighborPoster(index)'));
    expect(video, contains('_scheduleNeighborPrefetch'));
    expect(video, contains('forChapter - 1, forChapter + 1'));
  });

  testWidgets('上滑跟手邻集滑入，落位切集；下滑回上一集', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'video87',
      title: '红果短剧',
      author: '',
      format: 'extension',
      fileName: 'video87',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot87'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            debugContent: parseVideoContent({
              'url': 'https://cdn.x.com/ep1.mp4',
              'width': 720,
              'height': 1280,
              'duration': 120,
            }),
            debugMetas: const [
              ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
              ChapterMeta(index: 1, title: '第2集', wordCount: 0, locator: 'ep2'),
              ChapterMeta(index: 2, title: '第3集', wordCount: 0, locator: 'ep3'),
            ],
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.byKey(const ValueKey('video-page-view')), findsOneWidget);

    // 上滑一半不松手：邻集预加载页跟指滑入画面。
    final gesture = await tester.startGesture(const Offset(206, 600));
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byKey(const ValueKey('video-neighbor-1')), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot87')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File(
        '$_outDir/batch87-video-swipe-follow.png',
      ).writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });
    // 松手落位切第2集。
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('第2集'), findsWidgets);

    // 下滑回第1集。
    await tester.dragFrom(const Offset(206, 300), const Offset(0, 500));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('第1集'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
