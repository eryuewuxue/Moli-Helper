// Batch86: 详情/播放器转场期不做重活、横屏返回先竖屏、
// 长按倍速松手消失。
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
  test('转场期不做重活：详情与播放器等转场完成再加载', () {
    final detail = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(detail, contains('await waitForRouteTransition(context)'));
    final video = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(video, contains('await waitForRouteTransition(context)'));
    // 横屏返回先竖屏 + 长按松手原始指针兜底。
    expect(video, contains('canPop: !_landscape'));
    expect(
      video,
      contains('_setBoost(false);\n        _handleTapUp(event.position);'),
    );
    expect(video, contains('onLongPressCancel: () => _setBoost(false)'));
  });

  testWidgets('横屏点返回先竖屏不退出；长按倍速松手消失', (tester) async {
    tester.view.physicalSize = const Size(915 * 2, 412 * 2);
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
      id: 'video86',
      title: '红果短剧',
      author: '',
      format: 'extension',
      fileName: 'video86',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot86'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            initialLandscape: true,
            debugContent: parseVideoContent({
              'url': 'https://cdn.x.com/ep1.mp4',
              'width': 1280,
              'height': 720,
              'duration': 120,
            }),
            debugMetas: const [
              ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
              ChapterMeta(index: 1, title: '第2集', wordCount: 0, locator: 'ep2'),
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
    expect(find.text('横屏'), findsOneWidget);
    // 底部无弹幕键（更多功能里有）。
    expect(find.text('弹幕'), findsNothing);
    // 上滑切下一集。
    await tester.dragFrom(const Offset(200, 220), const Offset(0, -160));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('第2集'), findsWidgets);
    // 下滑回上一集。
    await tester.dragFrom(const Offset(200, 120), const Offset(0, 160));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('第1集'), findsWidgets);

    // 长按画面：提示出现；松手立即消失。
    // 避开中央播放键区，长按画面空白处。
    final gesture = await tester.startGesture(const Offset(200, 100));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('2.0× 快进中'), findsOneWidget);
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('2.0× 快进中'), findsNothing);

    // 横屏点返回：变竖屏，页面还在。
    await tester.tap(find.byTooltip('返回'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('竖屏'), findsOneWidget);
    expect(find.byType(VideoPlayerScreen), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot86')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch86-video-back-portrait.png').writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
