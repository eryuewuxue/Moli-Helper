// Batch85: contain 最大化不裁切（2.35:1 影片横屏宽铺满）、
// 系统栏 manual 不吞返回、缓冲误报不常转、后台上岛交接。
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
  test('缓冲光圈：位置推进不算缓冲，连续两轮才亮', () {
    expect(
      videoBufferingVisible(
        rawBuffering: true,
        playing: true,
        positionMs: 5000,
        lastPositionMs: 4500,
        consecutivePolls: 9,
      ),
      isFalse,
    );
    expect(
      videoBufferingVisible(
        rawBuffering: true,
        playing: true,
        positionMs: 4500,
        lastPositionMs: 4500,
        consecutivePolls: 1,
      ),
      isFalse,
    );
    expect(
      videoBufferingVisible(
        rawBuffering: true,
        playing: true,
        positionMs: 4500,
        lastPositionMs: 4500,
        consecutivePolls: 2,
      ),
      isTrue,
    );
    expect(
      videoBufferingVisible(
        rawBuffering: false,
        playing: false,
        positionMs: 0,
        lastPositionMs: 0,
        consecutivePolls: 9,
      ),
      isFalse,
    );
  });

  test('原生 contain 占满盒子 + 后台上岛 + manual 系统栏', () {
    final kt = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'VideoPlayerView.kt',
    ).readAsStringSync();
    expect(kt, contains('TextureView')); // batch235
    expect(kt, contains('MATCH_PARENT'));
    expect(kt, isNot(contains('LayoutParams.WRAP_CONTENT')));
    expect(kt, contains('VIDEO_SCALING_MODE_SCALE_TO_FIT'));
    expect(kt, isNot(contains('SCALE_TO_FIT_WITH_CROPPING')));
    // 自有 MediaPlayer 尺寸监听回填 contain 盒子。
    expect(kt, contains('setOnVideoSizeChangedListener'));
    final dart = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    // immersiveSticky 吞第一次返回手势，已弃用。
    expect(dart, isNot(contains('SystemUiMode.immersiveSticky')));
    expect(dart, contains('SystemUiMode.manual'));
    // 后台同播放器挂前台服务上岛（封面字节随行）。
    expect(dart, contains('_attachBackgroundSession'));
    expect(dart, contains("'coverBytes'"));
    expect(dart, contains('com.moli.reader/audio'));
  });

  testWidgets('2.35:1 影片横屏 contain 宽铺满不裁切', (tester) async {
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
      id: 'video85',
      title: '影片',
      author: '导演甲',
      format: 'extension',
      fileName: 'video85',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot85'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            initialLandscape: true,
            debugContent: parseVideoContent({
              'url': 'https://cdn.x.com/film.mp4',
              'width': 2352,
              'height': 1000,
              'duration': 3600,
            }),
            debugMetas: const [
              ChapterMeta(index: 0, title: '正片', wordCount: 0, locator: 'ep1'),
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
    final surface = tester.getRect(find.byKey(const ValueKey('video-surface')));
    // contain 最大化：宽铺满 915，高按比例约 389，上下黑边对称。
    expect(surface.width, closeTo(915, 1));
    expect(surface.height, closeTo(915 * 1000 / 2352, 1));
    expect(surface.top, closeTo(412 - surface.bottom, 1));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot85')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch85-video-contain-max.png').writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
