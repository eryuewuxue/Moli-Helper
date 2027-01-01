// Batch114 性能优化第一阶段定向测试：
// 1) 弹幕每帧不整层重建（painter 身份不变、帧计数直驱）、
//    轨道分配时间窗缓存、TextPainter 有界 LRU、暂停停 ticker；
// 2) 音频轮询只刷局部叶节点（进度/时间/字幕），结构监听不触发、
//    值未变零通知；
// 3) 阅读器无永久帧回调/静态共享时钟；
// 4) 漫画图片缓存提升后退出恢复、嵌套引用计数。
// 另生成音频页+弹幕视觉截图（云端字体为方块，以布局为准）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/audio_player_screen.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/features/reader/danmaku_overlay.dart';
import 'package:moli_reader/features/reader/player_settings.dart';

DanmakuItem _item(int ms, String text, {String mode = 'scroll'}) => DanmakuItem(
  time: Duration(milliseconds: ms),
  text: text,
  mode: mode,
);

void main() {
  group('batch114 弹幕轨道缓存', () {
    test('时间窗内复用同一分配，越窗/参数变化才重算', () {
      final items = [
        for (var i = 0; i < 30; i++) _item(i * 400, '弹幕$i'),
        _item(2000, '顶部', mode: 'top'),
      ]..sort((a, b) => a.time.compareTo(b.time));
      var widthCalls = 0;
      double widthOf(DanmakuItem item) {
        widthCalls++;
        return 60;
      }

      final cache = DanmakuPlacementCache();
      List<DanmakuPlacement> at(
        int posMs, {
        double screenWidth = 412,
        int maxLanes = 6,
        double fontSize = 16,
        double opacity = 0.85,
        List<DanmakuItem>? list,
      }) => cache.placementsFor(
        items: list ?? items,
        posMs: posMs,
        screenWidth: screenWidth,
        maxLanes: maxLanes,
        fontSize: fontSize,
        opacity: opacity,
        widthOf: widthOf,
      );

      final first = at(3000);
      expect(cache.computeCount, 1);
      final callsAfterFirst = widthCalls;
      // 窗口内逐帧调用：同一列表实例、零重算、零测宽。
      for (final pos in [3016, 3200, 3600, 3999]) {
        expect(identical(at(pos), first), isTrue, reason: 'pos=$pos 应命中缓存');
      }
      expect(cache.computeCount, 1);
      expect(widthCalls, callsAfterFirst);

      // 越过时间窗重算。
      at(3000 + danmakuLaneCacheHorizonMs);
      expect(cache.computeCount, 2);
      // seek 回退重算。
      at(1000);
      expect(cache.computeCount, 3);
      // 区域/字号/不透明度/items 身份变化各重算一次。
      at(1000, screenWidth: 800);
      expect(cache.computeCount, 4);
      at(1000, screenWidth: 800, maxLanes: 3);
      expect(cache.computeCount, 5);
      at(1000, screenWidth: 800, maxLanes: 3, fontSize: 20);
      expect(cache.computeCount, 6);
      at(1000, screenWidth: 800, maxLanes: 3, fontSize: 20, opacity: 0.5);
      expect(cache.computeCount, 7);
      at(
        1000,
        screenWidth: 800,
        maxLanes: 3,
        fontSize: 20,
        opacity: 0.5,
        list: List.of(items),
      );
      expect(cache.computeCount, 8);
    });

    test('缓存分配与逐帧分配语义一致（同速/间隔/丢弃不变）', () {
      final items = [
        for (var i = 0; i < 20; i++) _item(1000, '爆发$i'),
        _item(1500, '顶部甲', mode: 'top'),
        _item(1600, '底部甲', mode: 'bottom'),
        _item(9000, '后来'),
      ];
      final cache = DanmakuPlacementCache();
      final cached = cache.placementsFor(
        items: items,
        posMs: 2000,
        screenWidth: 412,
        maxLanes: 4,
        fontSize: 16,
        opacity: 0.85,
        widthOf: (_) => 80,
      );
      final direct = allocateDanmakuLanes(
        items: items,
        posMs: 2000,
        screenWidth: 412,
        maxLanes: 4,
        widthOf: (_) => 80,
      );
      // 缓存预分配含窗口内未来条目；已出现条目的轨道/入场
      // 时刻必须与逐帧分配逐条一致。
      final cachedVisible = cached
          .where((p) => p.item.time.inMilliseconds <= 2000)
          .toList();
      expect(cachedVisible.length, direct.length);
      for (var i = 0; i < direct.length; i++) {
        expect(cachedVisible[i].item.text, direct[i].item.text);
        expect(cachedVisible[i].lane, direct[i].lane);
        expect(cachedVisible[i].startMs, direct[i].startMs);
      }
    });
  });

  group('batch114 弹幕 TextPainter LRU', () {
    test('有界 256、只淘汰最久未用、命中刷新', () {
      final cache = DanmakuTextCache();
      expect(cache.capacity, 256);
      for (var i = 0; i < 300; i++) {
        cache.painterFor(_item(0, '文本$i'), 16, 0.85);
      }
      expect(cache.length, 256);
      // 最旧的 44 条被逐条淘汰（不是整表 clear）。
      expect(cache.contains(_item(0, '文本0'), 16, 0.85), isFalse);
      expect(cache.contains(_item(0, '文本43'), 16, 0.85), isFalse);
      expect(cache.contains(_item(0, '文本44'), 16, 0.85), isTrue);
      expect(cache.contains(_item(0, '文本299'), 16, 0.85), isTrue);
      // 命中刷新：摸一下当前最旧的 44，再加一条，
      // 被淘汰的应是 45 而不是 44。
      cache.painterFor(_item(0, '文本44'), 16, 0.85);
      cache.painterFor(_item(0, '新文本'), 16, 0.85);
      expect(cache.length, 256);
      expect(cache.contains(_item(0, '文本44'), 16, 0.85), isTrue);
      expect(cache.contains(_item(0, '文本45'), 16, 0.85), isFalse);
      // 字号/不透明度不同是不同条目。
      expect(cache.contains(_item(0, '文本44'), 20, 0.85), isFalse);
      expect(cache.contains(_item(0, '文本44'), 16, 0.5), isFalse);
    });
  });

  testWidgets('batch114 弹幕播放每帧只重绘不重建，暂停停 ticker', (tester) async {
    final items = [
      _item(0, '第一条弹幕'),
      _item(500, '第二条弹幕'),
      _item(1000, '顶部弹幕', mode: 'top'),
    ];
    Widget host({required bool playing, required Duration position}) =>
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 412,
              height: 200,
              child: DanmakuOverlay(
                items: items,
                position: position,
                playing: playing,
                speed: 1,
                opacity: 0.85,
                fontSize: 16,
              ),
            ),
          ),
        );
    await tester.pumpWidget(
      host(playing: true, position: const Duration(seconds: 2)),
    );
    await tester.pump();
    DanmakuPainter painter() =>
        tester
                .widget<CustomPaint>(
                  find.descendant(
                    of: find.byType(DanmakuOverlay),
                    matching: find.byType(CustomPaint),
                  ),
                )
                .painter!
            as DanmakuPainter;
    final firstPainter = painter();
    final firstFrame = firstPainter.frameListenable.value;
    // 逐帧推进：painter 实例不变（widget 层未重建），
    // 帧计数推进、推算位置前进（repaint 直驱）。
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(identical(painter(), firstPainter), isTrue);
    expect(firstPainter.frameListenable.value, greaterThan(firstFrame));
    expect(firstPainter.positionOf(), greaterThan(const Duration(seconds: 2)));
    // 暂停：ticker 停止，帧计数与位置冻结。
    await tester.pumpWidget(
      host(playing: false, position: const Duration(seconds: 3)),
    );
    await tester.pump();
    final pausedPainter = painter();
    final pausedFrame = pausedPainter.frameListenable.value;
    expect(pausedPainter.position, const Duration(seconds: 3));
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(pausedPainter.frameListenable.value, pausedFrame);
    expect(pausedPainter.positionOf(), const Duration(seconds: 3));
    // 暂停拖进度：位置快照更新触发重绘。
    await tester.pumpWidget(
      host(playing: false, position: const Duration(seconds: 5)),
    );
    await tester.pump();
    expect(painter().position, const Duration(seconds: 5));
    expect(painter().positionOf(), const Duration(seconds: 5));
  });

  group('batch114 音频局部刷新 notifier', () {
    test('位置同步只刷局部，值未变零通知，结构监听不触发', () {
      final controller = AudioPlayerController.testing();
      addTearDown(controller.dispose);
      var structural = 0;
      var progress = 0;
      var subtitle = 0;
      controller.addListener(() => structural++);
      controller.progressNotifier.addListener(() => progress++);
      controller.subtitleNotifier.addListener(() => subtitle++);
      controller.subtitleLines = const [
        AudioLyricLine(time: Duration(seconds: 1), text: '第一句'),
        AudioLyricLine(time: Duration(seconds: 5), text: '第二句'),
      ];
      controller.duration = const Duration(minutes: 6);
      controller.position = const Duration(seconds: 2);
      controller.debugSyncLocalNotifiers();
      expect(progress, 1);
      expect(subtitle, 1);
      expect(structural, 0);
      expect(controller.subtitleNotifier.value, 0);
      // 同值再同步：零通知（暂停轮询）。
      controller.debugSyncLocalNotifiers();
      expect(progress, 1);
      expect(subtitle, 1);
      // 位置小步推进未跨字幕行：只刷进度。
      controller.position = const Duration(milliseconds: 2500);
      controller.debugSyncLocalNotifiers();
      expect(progress, 2);
      expect(subtitle, 1);
      expect(structural, 0);
      // 跨字幕行：字幕 notifier 推进。
      controller.position = const Duration(seconds: 6);
      controller.debugSyncLocalNotifiers();
      expect(progress, 3);
      expect(subtitle, 2);
      expect(controller.subtitleNotifier.value, 1);
      expect(structural, 0);
      // 结构性变化仍走整页通知，且同步局部快照。
      controller.state = 'playing';
      controller.notifyListeners();
      expect(structural, 1);
      expect(controller.playbackNotifier.value.state, 'playing');
    });
  });

  group('batch114 阅读器帧回调', () {
    test('无永久帧回调与静态共享时钟，手势时钟为单调 Stopwatch', () {
      final source = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(source.contains('addPersistentFrameCallback'), isFalse);
      expect(source.contains('_sharedFrameClock'), isFalse);
      expect(source.contains('_frameClockArmed'), isFalse);
      // currentFrameTimeStamp 帧外为 null，手势回调不可用，
      // 等价实现是 _tapClock Stopwatch。
      expect(source.contains('currentFrameTimeStamp'), isTrue); // 注释说明
      expect(
        source.contains('Duration get _gestureClock => _tapClock.elapsed;'),
        isTrue,
      );
      expect(source.contains('final Stopwatch _tapClock'), isTrue);
    });
  });

  group('batch114 漫画图片缓存恢复', () {
    setUp(() {
      // batch180：用户图片缓存上限优先，本组验提升逻辑先放宽上限。
      playerSettingsCache.value = const PlayerSettings(imageCacheMaxMb: 500);
    });
    tearDown(() {
      playerSettingsCache.value = const PlayerSettings();
      while (ComicImageCacheBoost.depth > 0) {
        ComicImageCacheBoost.release();
      }
    });

    test('进入提升 192MiB、退出恢复进入前值、嵌套计数、重复释放安全', () {
      final cache = ImageCache()..maximumSizeBytes = 128 << 20;
      ComicImageCacheBoost.acquire(cache);
      expect(cache.maximumSizeBytes, 192 << 20);
      // 嵌套进入不覆盖进入前值。
      ComicImageCacheBoost.acquire(cache);
      expect(ComicImageCacheBoost.depth, 2);
      ComicImageCacheBoost.release();
      expect(cache.maximumSizeBytes, 192 << 20, reason: '内层退出仍保持提升');
      ComicImageCacheBoost.release();
      expect(cache.maximumSizeBytes, 128 << 20, reason: '最外层退出恢复');
      // 重复释放无操作。
      ComicImageCacheBoost.release();
      expect(cache.maximumSizeBytes, 128 << 20);
      expect(ComicImageCacheBoost.depth, 0);
    });

    test('进入前值非 128 时原样恢复；已高于 192 不降', () {
      final small = ImageCache()..maximumSizeBytes = 64 << 20;
      ComicImageCacheBoost.acquire(small);
      expect(small.maximumSizeBytes, 192 << 20);
      ComicImageCacheBoost.release();
      expect(small.maximumSizeBytes, 64 << 20);

      final large = ImageCache()..maximumSizeBytes = 256 << 20;
      ComicImageCacheBoost.acquire(large);
      expect(large.maximumSizeBytes, 256 << 20);
      ComicImageCacheBoost.release();
      expect(large.maximumSizeBytes, 256 << 20);
    });

    test('main 默认 50MiB，漫画页 init/dispose 配对', () {
      final main = File('lib/main.dart').readAsStringSync();
      expect(main.contains('imageCache.maximumSizeBytes = 50 << 20'), isTrue);
      final comic = File('lib/features/reader/comic_reader_screen.dart')
          .readAsStringSync();
      expect(comic.contains('ComicImageCacheBoost.acquire();'), isTrue);
      expect(comic.contains('ComicImageCacheBoost.release();'), isTrue);
    });
  });

  testWidgets('batch114 音频页轮询局部刷新 + 视觉截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'audio114',
      title: '星尘电台',
      author: '主播甲',
      format: 'audio',
      fileName: 'audio114',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.runAsync(() async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'audio114',
              title: '星尘电台',
              author: const Value('主播甲'),
              format: 'audio',
              fileName: 'audio114',
              addedAt: 0,
              sourcePath: const Value(''),
              sourceBytes: const Value(0),
            ),
          );
    });
    final controller = AudioPlayerController.testing();
    var structural = 0;
    controller.addListener(() => structural++);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot114'),
          child: Stack(
            children: [
              AudioPlayerScreen(
                book: book,
                repository: repo,
                controller: controller,
                initialOffsetMs: 3000,
                debugContent: parseAudioContent({
                  'url': 'https://x.com/ep1.mp3',
                  'duration': 372,
                  'subtitle':
                      '[00:00.50]上一句字幕\n[00:02.00]星尘亮起的地方\n[00:08.00]下一句字幕',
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
              // 弹幕层同屏静态展示（暂停态，位置 3s）。
              Positioned(
                top: 150,
                left: 0,
                right: 0,
                height: 180,
                child: DanmakuOverlay(
                  items: [
                    _item(0, '前方高能'),
                    _item(600, '这段绝了'),
                    _item(1200, '星尘电台yyds'),
                    _item(2500, '顶部弹幕', mode: 'top'),
                  ],
                  position: const Duration(seconds: 3),
                  playing: false,
                  speed: 1,
                  opacity: 0.85,
                  fontSize: 16,
                ),
              ),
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
    expect(find.byKey(const ValueKey('audio-cover')), findsOneWidget);
    expect(find.text('00:03'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('audio-current-subtitle')),
      findsOneWidget,
    );
    // 底部五项齐全（目录/定时/换源/夜间/倍速）。
    for (final name in ['目录', '定时', '换源', '夜间', '倍速']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }

    // 视觉截图：音频页 + 弹幕层（云端字体方块，布局为准）。
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot114')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File(
        '/home/hatch/workspace/your_files/screenshots/'
        'batch114-audio-danmaku-local-refresh.png',
      );
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 模拟一轮轮询位置推进到 9s：只刷进度/时间/字幕叶，
    // 结构监听不触发，封面/底部胶囊 widget 实例不变。
    final coverBefore = tester.widget(
      find.byKey(const ValueKey('audio-cover')),
    );
    final capsuleBefore = tester.widget(
      find.byKey(const ValueKey('audio-function-capsule')),
    );
    final structuralBefore = structural;
    controller.position = const Duration(seconds: 9);
    controller.debugSyncLocalNotifiers();
    await tester.pump();
    expect(structural, structuralBefore, reason: '轮询不整页 notify');
    expect(find.text('00:09'), findsOneWidget);
    expect(find.text('下一句字幕'), findsWidgets);
    expect(
      identical(
        tester.widget(find.byKey(const ValueKey('audio-cover'))),
        coverBefore,
      ),
      isTrue,
      reason: '封面未重建',
    );
    expect(
      identical(
        tester.widget(find.byKey(const ValueKey('audio-function-capsule'))),
        capsuleBefore,
      ),
      isTrue,
      reason: '底部胶囊未重建',
    );
    // 播放按钮叶节点：状态变化只刷按钮图标。
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    controller.state = 'playing';
    controller.debugSyncLocalNotifiers();
    await tester.pump();
    expect(find.byIcon(Icons.pause), findsOneWidget);
    expect(structural, structuralBefore);
  });
}
