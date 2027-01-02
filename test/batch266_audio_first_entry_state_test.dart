// Batch266: 音频首次点进偶发已出声但按钮显示暂停态。
// 根因：首次播放前台服务尚未创建/未处理 play intent 时，
// snapshot 回 idle/0，Dart 把 preparing 误判服务丢失切成
// paused（播放三角），且 _serviceLost 不清除，后续点按钮
// 还会误走重载。服务已运行的后续进入 snapshot 直接报
// preparing/playing，所以偶发、像首次点进才有。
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
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('首次进入原生未起回 idle 不切暂停，随后 playing 收圈', () async {
    var nativeState = 'idle';
    var positionMs = 0;
    var playCalls = 0;
    var resumeCalls = 0;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'play':
          playCalls++;
          return null;
        case 'resume':
          resumeCalls++;
          return null;
        case 'snapshot':
          return {
            'state': nativeState,
            'positionMs': positionMs,
            'durationMs': 372000,
            'bufferedPercent': 50.0,
            'pendingChapterDelta': 0,
          };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final controller = AudioPlayerController.testing();
    addTearDown(controller.dispose);
    controller.book = const Book(
      id: 'audio266',
      title: '星尘电台',
      author: '主播甲',
      format: 'audio',
      fileName: 'audio266',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    controller.repository = LibraryRepository(db);
    controller.metas = const [
      ChapterMeta(index: 0, title: '第1集', wordCount: 0),
    ];

    await controller.loadChapter(
      0,
      debugContent: AudioContent(url: 'https://x.com/ep1.mp3', format: 'mp3'),
    );
    expect(playCalls, 1);
    expect(controller.state, 'preparing');
    expect(controller.buttonSpinning, isTrue);

    // 服务尚未处理 play：snapshot idle/0 不是服务丢失，
    // 保持 preparing 转圈，不闪暂停态播放三角。
    await controller.debugPoll();
    expect(controller.state, 'preparing');
    expect(controller.buttonSpinning, isTrue);
    expect(controller.playbackNotifier.value.state, 'preparing');

    // 原生起来并出声：切 playing 并收圈显示暂停图标。
    nativeState = 'playing';
    positionMs = 1200;
    await controller.debugPoll();
    expect(controller.state, 'playing');
    expect(controller.buttonSpinning, isFalse);
    expect(controller.playbackNotifier.value, (
      state: 'playing',
      spinning: false,
    ));

    // 服务丢失标记不得残留：恢复走原生 resume，不重载本章。
    await controller.resume();
    expect(resumeCalls, 1);
    expect(playCalls, 1);
  });

  test('原生 play 待处理期间 snapshot 报 preparing 不报 idle', () {
    final kotlin = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'AudioPlaybackService.kt',
    ).readAsStringSync();
    expect(kotlin, contains('playPending'));
    expect(kotlin, contains('ACTION_PLAY -> playPending = true'));
  });
}
