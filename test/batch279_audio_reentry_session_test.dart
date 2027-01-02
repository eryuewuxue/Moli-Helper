// batch279：不在宝藏时音频退出到详情再点继续播放，
// 扩展详情把进度转明确章节传入，旧 open() 只认
// initialChapter==null 才复用会话，于是重新 prepare、
// 总时长归零、转圈后停在播放三角。同书同集活跃会话
// 直接 attach，不重新加载；视频保留会话同理种子进度。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/audio_player_screen.dart';

const _channel = MethodChannel('com.moli.reader/audio');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('同集明确章节重进不 reprepare，进度时长状态原样', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'ext:demo:audio279',
      title: '不在宝藏的音频',
      author: '主播',
      format: 'extension',
      fileName: 'audio279',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: book.id,
            title: book.title,
            format: book.format,
            fileName: book.fileName,
            addedAt: 0,
          ),
        );

    var playCalls = 0;
    var seekCalls = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'play') playCalls++;
      if (call.method == 'seek') seekCalls++;
      if (call.method == 'snapshot') {
        return {
          'state': 'playing',
          'playing': true,
          'positionMs': 273000, // 04:33
          'durationMs': 508000, // 08:28
          'bufferedPercent': 0.8,
          'pendingChapterDelta': 0,
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    final controller = AudioPlayerController.testing();
    addTearDown(controller.dispose);
    const metas = [
      ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
      ChapterMeta(index: 1, title: '第2集', wordCount: 0, locator: 'ep2'),
    ];
    await controller.open(
      book: book,
      repository: repo,
      debugContent: parseAudioContent({
        'url': 'https://x.com/ep1.mp3',
        'duration': 508,
        'lyrics': '[00:01.00]词',
      }),
      debugMetas: metas,
    );
    await controller.debugPoll();
    expect(playCalls, 1);
    expect(controller.state, 'playing');
    expect(controller.position, const Duration(milliseconds: 273000));
    expect(controller.duration, const Duration(milliseconds: 508000));

    // 退出到详情再点继续播放：明确章节 + 旧进度偏移传入。
    await controller.open(
      book: book,
      repository: repo,
      initialChapter: 0,
      initialOffsetMs: 270000,
      debugMetas: metas,
    );
    expect(playCalls, 1, reason: '同集重进不得重新 prepare');
    expect(seekCalls, 0, reason: '旧进度偏移不得把播放拉回去');
    expect(controller.state, 'playing');
    expect(controller.loading, isFalse);
    expect(controller.position, const Duration(milliseconds: 273000));
    expect(controller.duration, const Duration(milliseconds: 508000));
  });

  test('源码口径：详情继续不传明确章节，视频保留会话种子', () {
    final screens = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    final openAt = screens.indexOf('Future<void> _openReader(');
    final nullBranch = screens.substring(openAt, openAt + 1800);
    expect(nullBranch, contains('ReaderContainer('));
    expect(nullBranch, isNot(contains('progress?.chapterIndex')));

    final video = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(video, contains('_retainedHint'));
    expect(video, contains('_retainedReentry'));
  });
}
