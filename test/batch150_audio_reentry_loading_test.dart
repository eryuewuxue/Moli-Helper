// Batch150: 音频退出重进一直加载。
// 根因：原生 MediaPlayer prepareAsync 无超时，缓存地址过期/
// 网络停滞时永远 preparing 转圈；退出重进 open() 同书直接
// 返回旧状态不自愈；原生 error 重试不换地址且预算被
// loadChapter 清零无限循环；取址 in-flight 挂死 Future 被
// 每次重进复用。修复：preparing 看门狗强制换地址重试、
// 预算用完明确报错、重进自愈、in-flight 超限重新发起
// （音频/视频同口径）。
import 'dart:async';
import 'dart:convert';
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
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/audio_player_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _channel = MethodChannel('com.moli.reader/audio');

void main() {
  setUp(ExtensionStore.debugClearVideoMemCache);
  tearDown(() {
    AudioPlayerController.preparingTimeout = const Duration(seconds: 15);
    AudioPlayerController.fetchStuckTimeout = const Duration(seconds: 60);
  });

  test('音频/视频挂死 in-flight 取址重进不再复用', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'audio150',
            title: '缓存音频',
            format: 'audio',
            fileName: 'audio150',
            addedAt: 1,
          ),
        );
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'video150',
            title: '缓存视频',
            format: 'video',
            fileName: 'video150',
            addedAt: 1,
          ),
        );
    final audio = AudioContent(url: 'https://x.com/ep1.mp3', format: 'mp3');
    await db
        .into(db.chapters)
        .insert(
          ChaptersCompanion.insert(
            bookId: 'audio150',
            idx: 0,
            title: '第1集',
            blocksJson: 'audio:${jsonEncode(audio.toCacheJson())}',
            locator: const Value('ep1'),
          ),
        );
    final video = VideoContent(url: 'https://x.com/ep1.mp4', format: 'mp4');
    await db
        .into(db.chapters)
        .insert(
          ChaptersCompanion.insert(
            bookId: 'video150',
            idx: 0,
            title: '第1集',
            blocksJson: 'video:${jsonEncode(video.toCacheJson())}',
            locator: const Value('ep1'),
          ),
        );
    // 塞入永不返回且已超限的旧取址：重进必须重新发起，
    // 命中落盘缓存立即返回，不等挂死 Future。
    ExtensionStore.debugSeedStaleAudioInFlight(
      'audio150',
      'ep1',
      Completer<AudioContent>().future,
    );
    ExtensionStore.debugSeedStaleVideoInFlight(
      'video150',
      'ep1',
      Completer<VideoContent>().future,
    );
    final store = ExtensionStore(repo);
    final gotAudio = await store
        .fetchChapterAudio('audio150', 'ep1')
        .timeout(const Duration(seconds: 2));
    expect(gotAudio.url, 'https://x.com/ep1.mp3');
    final gotVideo = await store
        .fetchChapterVideo('video150', 'ep1')
        .timeout(const Duration(seconds: 2));
    expect(gotVideo.url, 'https://x.com/ep1.mp4');
  });

  testWidgets('preparing 停滞换地址重试，预算用完报错停转圈，重进自愈', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    // 看门狗阈值压到 0：每轮轮询即判定停滞。
    AudioPlayerController.preparingTimeout = Duration.zero;
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'audio150w',
      title: '星尘电台',
      author: '主播甲',
      format: 'audio',
      fileName: 'audio150w',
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
              id: 'audio150w',
              title: '星尘电台',
              author: const Value('主播甲'),
              format: 'audio',
              fileName: 'audio150w',
              addedAt: 0,
              sourcePath: const Value(''),
              sourceBytes: const Value(0),
            ),
          );
      final audio = AudioContent(url: 'https://x.com/ep1.mp3', format: 'mp3');
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: 'audio150w',
              idx: 0,
              title: '第1集 星尘之旅',
              blocksJson: 'audio:${jsonEncode(audio.toCacheJson())}',
              locator: const Value('ep1'),
            ),
          );
    });

    var playCalls = 0;
    var nativeState = 'preparing';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'play') playCalls++;
      if (call.method == 'snapshot') {
        return {
          'state': nativeState,
          'positionMs': 0,
          'durationMs': 372000,
          'bufferedPercent': 0.0,
          'pendingChapterDelta': 0,
        };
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
          key: const ValueKey('shot150'),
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
    expect(playCalls, 1);
    expect(controller.state, 'preparing');
    expect(find.byKey(const ValueKey('audio-spinner')), findsOneWidget);

    // 原生永远 preparing：轮询看门狗强制换地址重试 2 次，
    // 第 3 轮预算用完明确报错，不再无限转圈。
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => controller.debugPoll());
      await tester.pump();
    }
    expect(playCalls, 3);
    expect(controller.state, 'error');
    expect(controller.loading, isFalse);
    expect(find.byKey(const ValueKey('audio-spinner')), findsNothing);
    expect(find.textContaining('音频加载超时'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot150')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch150-audio-loading-timeout.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 退出重进（同书 open）：error 状态自动强制重载，
    // 原生恢复后正常播放，不卡在旧错误/转圈。
    nativeState = 'playing';
    await tester.runAsync(() => controller.open(book: book, repository: repo));
    expect(playCalls, 4);
    await tester.runAsync(() => controller.debugPoll());
    await tester.pump();
    expect(controller.state, 'playing');
    expect(find.byKey(const ValueKey('audio-spinner')), findsNothing);
  });
}
