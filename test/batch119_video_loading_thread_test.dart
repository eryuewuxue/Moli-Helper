// Batch119: 视频打开一直转圈——取址不被落盘/事件阻塞、
// 字幕弹幕与邻集预取不抢首帧、首帧看门狗自动重播/报错、
// 切集世代守卫、轮询防重叠。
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
  test('首帧看门狗：15 秒内等待、超时重播一次、再超时报错', () {
    VideoFirstFrameAction act({
      int seconds = 0,
      int retries = 0,
      bool seen = false,
      bool error = false,
      bool fallback = false,
      bool bg = false,
    }) => videoFirstFrameAction(
      elapsed: Duration(seconds: seconds),
      retries: retries,
      firstFrameSeen: seen,
      hasError: error,
      fallbackVisible: fallback,
      backgrounded: bg,
    );
    expect(act(seconds: 14), VideoFirstFrameAction.wait);
    expect(act(seconds: 15), VideoFirstFrameAction.retry);
    expect(act(seconds: 30, retries: 1), VideoFirstFrameAction.fail);
    // 已出首帧/已报错/兜底/后台不介入。
    expect(act(seconds: 60, seen: true), VideoFirstFrameAction.wait);
    expect(act(seconds: 60, error: true), VideoFirstFrameAction.wait);
    expect(act(seconds: 60, fallback: true), VideoFirstFrameAction.wait);
    expect(act(seconds: 60, bg: true), VideoFirstFrameAction.wait);
  });

  test('邻集预取门控：首帧前不预取，缓冲或播放有余量才预取', () {
    expect(
      videoPrefetchReady(
        firstFrameSeen: false,
        buffered: 0.9,
        positionSeconds: 60,
      ),
      isFalse,
    );
    expect(
      videoPrefetchReady(
        firstFrameSeen: true,
        buffered: 0.1,
        positionSeconds: 3,
      ),
      isFalse,
    );
    expect(
      videoPrefetchReady(
        firstFrameSeen: true,
        buffered: 0.2,
        positionSeconds: 3,
      ),
      isTrue,
    );
    expect(
      videoPrefetchReady(
        firstFrameSeen: true,
        buffered: 0,
        positionSeconds: 15,
      ),
      isTrue,
    );
  });

  test('加载线程源码断言：不阻塞首帧的串行等待已拆', () {
    final store = File('lib/features/extensions/extension_store.dart')
        .readAsStringSync();
    final video = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    // 取址拿到地址立即返回：落盘与 chapter.open 转后台。
    expect(store, contains('地址到手立即返回播放'));
    expect(store, contains("emitEventLater(ctx.ext, 'chapter.open'"));
    // 字幕/弹幕延后串行、邻集串行且下一集优先。
    expect(video, contains('字幕/弹幕延后 3 秒串行取'));
    expect(video, contains('[forChapter + 1, forChapter - 1]'));
    expect(video, isNot(contains('[forChapter - 1, forChapter + 1]')));
    // 世代守卫、轮询防重叠、play 防挂死、base64 后台解码。
    expect(video, contains('bool stale()'));
    expect(video, contains('_pollInFlight'));
    expect(video, contains('.timeout(const Duration(seconds: 10))'));
    expect(video, contains('compute(base64Decode'));
    expect(video, contains('视频加载超时，可重试或换一集'));
  });

  testWidgets('视频页截图：加载优化后画面与控件正常', (tester) async {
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
      id: 'video119',
      title: '测试短剧',
      author: '',
      format: 'extension',
      fileName: 'video119',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot119'),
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
      find.byKey(const ValueKey('shot119')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch119-video-loading.png').writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
