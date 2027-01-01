// Batch122: 视频横竖屏切换画面不变形——画面盒一次落位
// 不逐帧动画（平台视图 resize 滞后拉伸 Surface）、未知
// 尺寸锁 16:9 不随屏幕翻转比例、原生 Surface 缓冲固定
// 视频比例。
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

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  test('未知尺寸横竖屏都锁 16:9，盒子比例不翻转', () {
    final portrait = videoContainSize(const Size(412, 915), null, null);
    final landscape = videoContainSize(const Size(915, 412), null, null);
    expect(portrait.width / portrait.height, closeTo(16 / 9, 0.001));
    expect(landscape.width / landscape.height, closeTo(16 / 9, 0.001));
    // 竖屏视频 contain 比例恒定。
    final vPortrait = videoContainSize(const Size(412, 915), 720, 1280);
    final vLandscape = videoContainSize(const Size(915, 412), 720, 1280);
    expect(vPortrait.width / vPortrait.height, closeTo(720 / 1280, 0.001));
    expect(vLandscape.width / vLandscape.height, closeTo(720 / 1280, 0.001));
  });

  test('源码断言：画面盒不动画、原生固定缓冲比例', () {
    final dart = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(dart, isNot(contains('AnimatedContainer(')));
    expect(dart, contains('画面盒尺寸一次落位、绝不动画'));
    final kt = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'VideoPlayerView.kt',
    ).readAsStringSync();
    expect(kt, contains('setDefaultBufferSize')); // batch235 TextureView
    expect(kt, contains('applyFixedSurfaceSize(videoWidth, videoHeight)'));
  });

  testWidgets('转屏一帧落位最终尺寸，比例全程不变', (tester) async {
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
      id: 'video122',
      title: '星尘剧场',
      author: '导演甲',
      format: 'extension',
      fileName: 'video122',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot122'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            debugContent: parseVideoContent({
              'url': 'https://x.com/ep1.mp4',
              'duration': 372,
              'width': 1920,
              'height': 1080,
            }),
            debugMetas: const [
              ChapterMeta(
                index: 0,
                title: '第1集 星尘之旅',
                wordCount: 0,
                locator: 'ep1',
              ),
            ],
          ),
        ),
      ),
    );
    await _settle(tester);
    Rect surface() =>
        tester.getRect(find.byKey(const ValueKey('video-surface')));
    // 竖屏：412 宽 16:9。
    expect(surface().width, closeTo(412, 1));
    expect(surface().height, closeTo(231.75, 1));

    // 点横屏 + 系统转屏改窗口尺寸，只泵一帧（不给动画
    // 时间）：旧 AnimatedContainer 此刻还是中间尺寸，
    // 现在必须已是最终尺寸且比例不变。
    await tester.tap(find.text('竖屏'));
    tester.view.physicalSize = const Size(915 * 2, 412 * 2);
    await tester.pump();
    expect(surface().height, closeTo(412, 1));
    expect(surface().width, closeTo(732.4, 1));
    expect(surface().width / surface().height, closeTo(16 / 9, 0.01));
    expect(surface().left, closeTo(915 - surface().right, 1));

    // 转回竖屏同理一帧落位。
    await tester.pump(const Duration(milliseconds: 1000));
    await tester.tap(find.text('横屏'));
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    await tester.pump();
    expect(surface().width, closeTo(412, 1));
    expect(surface().height, closeTo(231.75, 1));

    // 再转横屏截图（控件淡回后）。
    await tester.pump(const Duration(milliseconds: 1000));
    await tester.tap(find.text('竖屏'));
    tester.view.physicalSize = const Size(915 * 2, 412 * 2);
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 1000));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot122')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch122-video-rotation-no-deform.png')
          .writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
