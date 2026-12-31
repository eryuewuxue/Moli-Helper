// Batch120: 音频切集进度条不闪上一集进度。
// 根因：loadChapter 已重置 position/duration，但 500ms 轮询
// 在切集加载期仍拿旧集原生 snapshot 回写，且 buffered 未清零、
// 进度叶节点拖动值跨集保留。修复：切集世代守卫 + 加载期
// 轮询整轮丢弃 + buffered/内容/字幕清零 + 进度叶节点 key 随章。
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/audio_player_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _channel = MethodChannel('com.moli.reader/audio');

void main() {
  testWidgets('切集瞬间进度清零，旧集轮询快照不回写', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'audio120',
      title: '星尘电台',
      author: '主播甲',
      format: 'audio',
      fileName: 'audio120',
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
              id: 'audio120',
              title: '星尘电台',
              author: const Value('主播甲'),
              format: 'audio',
              fileName: 'audio120',
              addedAt: 0,
              sourcePath: const Value(''),
              sourceBytes: const Value(0),
            ),
          );
    });

    // 原生 snapshot 恒返回旧集进度（300/372s、缓冲 90%），
    // 可延迟完成以模拟轮询在途时切集。
    Completer<Map<String, dynamic>>? snapshotGate;
    Completer<Object?>? playGate;
    Map<String, dynamic> oldSnapshot() => {
      'state': 'playing',
      'positionMs': 300000,
      'durationMs': 372000,
      'bufferedPercent': 90.0,
      'pendingChapterDelta': 0,
    };
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'play' && playGate != null) {
        await playGate.future;
        return null;
      }
      if (call.method == 'snapshot') {
        final gate = snapshotGate;
        if (gate != null) return gate.future;
        return oldSnapshot();
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    final controller = AudioPlayerController.testing();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot120'),
          child: AudioPlayerScreen(
            book: book,
            repository: repo,
            controller: controller,
            debugContent: parseAudioContent({
              'url': 'https://x.com/ep1.mp3',
              'duration': 372,
            }),
            debugMetas: const [
              ChapterMeta(
                index: 0,
                title: '第1集 星尘之旅',
                wordCount: 0,
                locator: 'ep1',
              ),
              ChapterMeta(
                index: 1,
                title: '第2集 海边小镇',
                wordCount: 0,
                locator: 'ep2',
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
    // 旧集播到 300/372、缓冲 90%。
    controller.position = const Duration(seconds: 300);
    controller.duration = const Duration(seconds: 372);
    controller.buffered = 0.9;
    controller.debugSyncLocalNotifiers();
    await tester.pump();
    var slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.value, closeTo(300 / 372, 0.001));
    expect(slider.secondaryTrackValue, closeTo(0.9, 0.001));
    expect(find.text('05:00'), findsOneWidget);

    // 切集（play 被闸住保持 loading）：同步段即清零。
    playGate = Completer<Object?>();
    final switching = controller.loadChapter(
      1,
      debugContent: parseAudioContent({
        'url': 'https://x.com/ep2.mp3',
        'duration': 300,
      }),
    );
    expect(controller.loading, isTrue);
    expect(controller.progressNotifier.value.position, Duration.zero);
    expect(controller.progressNotifier.value.duration, Duration.zero);
    expect(controller.progressNotifier.value.buffered, 0);
    await tester.pump();
    slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.value, 0);
    expect(slider.secondaryTrackValue, 0);
    // 左侧已播时间归零（右侧 05:00 若出现是新集总时长）。
    expect(find.text('00:00'), findsOneWidget);

    // 加载期轮询拿到旧集快照：整轮丢弃，不闪回。
    await tester.runAsync(() => controller.debugPoll());
    expect(controller.position, Duration.zero);
    // 时长只可能是清零或新集 300s，绝不回旧集 372s。
    expect(controller.duration, isNot(const Duration(seconds: 372)));
    expect(controller.buffered, 0);

    playGate.complete();
    playGate = null;
    await tester.runAsync(() => switching);
    await tester.pump();
    expect(controller.chapter, 1);
    expect(controller.position, Duration.zero);
    expect(controller.duration, const Duration(seconds: 300));
    slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.value, 0);
    expect(find.text('第2集 海边小镇'), findsOneWidget);
    expect(find.text('00:00'), findsOneWidget);

    // 轮询在途时切集：旧快照晚到也丢弃。
    controller.position = const Duration(seconds: 240);
    controller.duration = const Duration(seconds: 300);
    controller.buffered = 0.8;
    controller.debugSyncLocalNotifiers();
    snapshotGate = Completer<Map<String, dynamic>>();
    final inflight = controller.debugPoll();
    playGate = Completer<Object?>();
    final back = controller.loadChapter(
      0,
      debugContent: parseAudioContent({
        'url': 'https://x.com/ep1.mp3',
        'duration': 372,
      }),
    );
    snapshotGate.complete(oldSnapshot());
    snapshotGate = null;
    playGate.complete();
    playGate = null;
    await tester.runAsync(() async {
      await inflight;
      await back;
    });
    await tester.pump();
    expect(controller.chapter, 0);
    expect(controller.position, Duration.zero);
    expect(controller.duration, const Duration(seconds: 372));
    expect(controller.buffered, 0);
    slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.value, 0);
    expect(slider.secondaryTrackValue, 0);

    // 切回第2集出截图：进度条在起点、时间 0:00。
    await tester.runAsync(
      () => controller.loadChapter(
        1,
        debugContent: parseAudioContent({
          'url': 'https://x.com/ep2.mp3',
          'duration': 300,
        }),
      ),
    );
    await tester.pump();
    expect(find.text('第2集 海边小镇'), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot120')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch120-audio-switch-progress.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
