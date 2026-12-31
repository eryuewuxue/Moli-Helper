// Batch94: 视频退出/切后台/重回页面重新加载修复 +
// 上下滑切集与横竖屏视觉优化。
// 根因：①inactive 也标后台、resumed 无条件重新 setVideoURI；
// ②嗅探真地址只活内存不落章节缓存，重进每章重新嗅探；
// ③字幕/弹幕每进必向扩展现取；④初始化等转场+串行查库；
// ⑤切集海报→黑屏→画面硬切、拖动控件钉死、转屏硬跳。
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

Future<void> _shot(WidgetTester tester, String key, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final png = data!.buffer.asUint8List();
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(png);
    expect(png.length, greaterThan(1000));
  });
}

void main() {
  test('回前台续播判定：prepared 且地址没变不重载，死了才重载', () {
    // 还活着：seek+resume 同位置续播，绝不全量重载。
    expect(
      videoResumeNeedsReload(
        prepared: true,
        error: false,
        durationMs: 120000,
        nativeUrl: 'https://cdn.x.com/ep1.mp4',
        expectedUrl: 'https://cdn.x.com/ep1.mp4',
      ),
      isFalse,
    );
    // 旧原生不回 currentUrl 也不误判重载。
    expect(
      videoResumeNeedsReload(
        prepared: true,
        error: false,
        durationMs: 120000,
        nativeUrl: null,
        expectedUrl: 'https://cdn.x.com/ep1.mp4',
      ),
      isFalse,
    );
    // 播放器已死/报错/时长归零/地址对不上：才重载。
    for (final args in [
      (false, false, 120000, 'https://cdn.x.com/ep1.mp4'),
      (true, true, 120000, 'https://cdn.x.com/ep1.mp4'),
      (true, false, 0, 'https://cdn.x.com/ep1.mp4'),
      (true, false, 120000, 'https://cdn.x.com/other.mp4'),
    ]) {
      expect(
        videoResumeNeedsReload(
          prepared: args.$1,
          error: args.$2,
          durationMs: args.$3,
          nativeUrl: args.$4,
          expectedUrl: 'https://cdn.x.com/ep1.mp4',
        ),
        isTrue,
      );
    }
  });

  test('嗅探地址落缓存有效期 6 小时；复制内容不丢兜底/画质', () {
    expect(
      videoSniffedCacheExpiryMs(1000) - 1000,
      const Duration(hours: 6).inMilliseconds,
    );
    const from = VideoContent(
      webviewUrl: 'https://site.x.com/play/1',
      fallbackHtml: '<html>player</html>',
      qualities: [
        (
          label: '高清',
          url: 'https://cdn.x.com/hd.mp4',
          decryptScheme: null,
          decryptKey: null,
          decryptKid: null,
        ),
      ],
      danmakuUrl: 'https://cdn.x.com/dm.xml',
    );
    final merged = videoContentWith(
      from,
      url: 'https://cdn.x.com/ep1.mp4',
      expiresAt: 999,
    );
    expect(merged.url, 'https://cdn.x.com/ep1.mp4');
    expect(merged.fallbackHtml, '<html>player</html>');
    expect(merged.qualities, isNotEmpty);
    expect(merged.danmakuUrl, 'https://cdn.x.com/dm.xml');
    expect(merged.webviewUrl, 'https://site.x.com/play/1');
    expect(merged.needsWebViewSniff, isFalse);
    // 落缓存往返：重进命中真地址不再嗅探。
    final restored = VideoContent.fromCacheJson(merged.toCacheJson());
    expect(restored?.url, 'https://cdn.x.com/ep1.mp4');
    expect(restored?.needsWebViewSniff, isFalse);
  });

  test('控件淡出判定：拖动/转屏淡出，静止按显隐', () {
    expect(
      videoChromeOpacity(
        controlsVisible: true,
        pageDragging: false,
        rotating: false,
      ),
      1,
    );
    expect(
      videoChromeOpacity(
        controlsVisible: true,
        pageDragging: true,
        rotating: false,
      ),
      0,
    );
    expect(
      videoChromeOpacity(
        controlsVisible: true,
        pageDragging: false,
        rotating: true,
      ),
      0,
    );
    expect(
      videoChromeOpacity(
        controlsVisible: false,
        pageDragging: false,
        rotating: false,
      ),
      0,
    );
  });

  test('生命周期/缓存/视觉源码断言', () {
    final dart = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    // inactive 只落盘不标后台；没真切后台 resumed 直接返回。
    expect(dart, contains('if (!_backgrounded) return;'));
    expect(
      dart,
      contains(
        'state == AppLifecycleState.paused ||\n        state == AppLifecycleState.hidden',
      ),
    );
    // 回前台先查原生状态，活着 seek+resume 不重载。
    expect(dart, contains('videoResumeNeedsReload('));
    expect(dart, contains("snap?['prepared']"));
    expect(dart, contains("snap?['currentUrl']"));
    // 交接世代防快速切回竞态。
    expect(dart, contains('_bgGen'));
    // 嗅探/字幕/弹幕落章节缓存 + 负缓存。
    expect(dart, contains('_persistChapterCache'));
    expect(dart, contains("'video:\${jsonEncode(content.toCacheJson())}'"));
    expect(dart, contains('video_aux_none:'));
    expect(dart, contains("widget.book.format != 'extension'"));
    // 取址与转场并行、查库并行。
    expect(dart, contains('_entranceDone'));
    expect(dart, contains('final metasFuture ='));
    expect(dart, contains('final progressFuture ='));
    // 光圈延时亮（缓存命中不闪圈），不再 url 为空立即亮。
    expect(dart, contains('_loading && _loadingSpinnerDelayed'));
    expect(
      dart,
      isNot(
        contains('_content?.url == null && widget.debugContent == null) ||'),
      ),
    );
    // 同地址只播一次。
    expect(dart, contains('_alreadyPlayed'));
    // 海报交叉淡入 + 拖动/转屏控件淡出；画面盒不动画
    // 一次落位（batch122 防 Surface 拉伸变形）。
    expect(dart, contains("ValueKey('video-poster-overlay')"));
    expect(dart, contains('_posterOverlay()'));
    expect(dart, contains('videoChromeOpacity('));
    expect(dart, isNot(contains('AnimatedContainer(')));
    expect(dart, contains('AnimatedPositioned('));
    expect(dart, contains('didChangeMetrics'));
    // 原生 snapshot 回报 prepared/currentUrl。
    final kt = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'VideoPlayerView.kt',
    ).readAsStringSync();
    expect(kt, contains('"prepared" to prepared'));
    expect(kt, contains('"currentUrl" to currentUrl'));
    expect(kt, contains('currentUrl = url'));
  });

  testWidgets('竖屏播放页 + 上滑邻集海报跟手、拖动控件淡出', (tester) async {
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
      id: 'video94',
      title: '红果短剧',
      author: '',
      format: 'extension',
      fileName: 'video94',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot94'),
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
    expect(find.byKey(const ValueKey('video-surface')), findsOneWidget);
    await _shot(tester, 'shot94', 'batch94-video-portrait.png');

    // 上滑一半不松手：邻集海报跟指滑入，控件淡出不钉死。
    final gesture = await tester.startGesture(const Offset(206, 600));
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 260));
    expect(find.byKey(const ValueKey('video-neighbor-1')), findsOneWidget);
    final controls = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('video-controls')),
    );
    expect(controls.opacity, 0);
    await _shot(tester, 'shot94', 'batch94-video-swipe-poster.png');
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('横屏播放页画面 contain 铺满', (tester) async {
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
      id: 'video94land',
      title: '影片',
      author: '',
      format: 'extension',
      fileName: 'video94land',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot94land'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            initialLandscape: true,
            debugContent: parseVideoContent({
              'url': 'https://cdn.x.com/movie.mp4',
              'width': 1920,
              'height': 1080,
              'duration': 3600,
            }),
            debugMetas: const [
              ChapterMeta(index: 0, title: '正片', wordCount: 0, locator: 'm1'),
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
    await _shot(tester, 'shot94land', 'batch94-video-landscape.png');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
