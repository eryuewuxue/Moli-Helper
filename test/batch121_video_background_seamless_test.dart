// Batch121: 视频退后台/回页面丝滑衔接——同一 MediaPlayer
// 不暂停、不另起音频播放器交接、回前台不 seek 不重载；
// 后台只挂前台服务/岛，Surface 摘挂不碰播放时钟。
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
const _ktDir = 'android/app/src/main/kotlin/com/moli/reader/moli_reader';

void main() {
  test('同播放器后台：Dart 不交接不暂停不 seek', () {
    final dart = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(dart, contains('_attachBackgroundSession'));
    expect(dart, contains("'attachVideo'"));
    expect(dart, contains("'detachVideo'"));
    expect(dart, isNot(contains('_handoffToBackground')));
    // 回前台同播放器分支不得 seek（旧交接漂移修正已删）。
    final resume = dart.substring(
      dart.indexOf('Future<void> _resumeFromBackground'),
      dart.indexOf('void initState()'),
    );
    expect(resume, isNot(contains("'seek'")));
    expect(resume, contains('pausedByExternalControl'));
    // 后台轮询只同步位置落盘，不干预播放。
    expect(dart, contains('同一播放器后台继续播：只同步位置并节流落盘'));
  });

  test('原生 Surface 摘挂不暂停，服务只挂岛不另起播放器', () {
    final view = File('$_ktDir/VideoPlayerView.kt').readAsStringSync();
    expect(view, contains('TextureView')); // batch235
    expect(view, contains('return st !== surfaceTexture')); // 纹理保留不释放
    expect(view, contains('textureView.setSurfaceTexture(keep)')); // 同一纹理装回
    expect(view, isNot(contains('VideoView(')));
    expect(view, contains('pausedByExternalControl'));
    final svc = File('$_ktDir/AudioPlaybackService.kt').readAsStringSync();
    expect(svc, contains('ACTION_ATTACH_EXTERNAL'));
    expect(svc, contains('externalControl?.pause()'));
    expect(svc, contains('externalControl?.resume()'));
    final attach = svc.substring(
      svc.indexOf('private fun attachExternal'),
      svc.indexOf('private fun detachExternal'),
    );
    expect(attach, isNot(contains('MediaPlayer()')));
    expect(attach, isNot(contains('prepareAsync')));
    final main = File('$_ktDir/MainActivity.kt').readAsStringSync();
    expect(main, contains('"attachVideo"'));
    expect(main, contains('"detachVideo"'));
  });

  testWidgets('视频页截图：同播放器后台改造后画面控件正常', (tester) async {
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
      id: 'video121',
      title: '测试短剧',
      author: '',
      format: 'extension',
      fileName: 'video121',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot121'),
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
    expect(find.byKey(const ValueKey('video-surface')), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot121')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch121-video-background-seamless.png')
          .writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
