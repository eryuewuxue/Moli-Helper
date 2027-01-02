// Batch259: 音频已播放但图标不切暂停。
// 根因：稳定播放锁存只认位置推进，位置冻结/直播恒 0 时
// 按钮一直转圈；锁存翻转只同步局部 notifier，迷你条只听
// 控制器整页通知，稳定后仍停在转圈。原生缓冲中暂停只在
// isPlaying 时真停，缓冲结束可能出声但状态仍 paused。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/features/reader/audio_player_screen.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';

const _channel = MethodChannel('com.moli.reader/audio');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void mockSnapshot({required String state, required int positionMs}) {
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'snapshot') {
        return {
          'state': state,
          'positionMs': positionMs,
          'durationMs': 372000,
          'bufferedPercent': 50.0,
          'pendingChapterDelta': 0,
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  }

  test('位置冻结时连续 playing 轮询也收圈变暂停图标状态', () async {
    mockSnapshot(state: 'playing', positionMs: 0);
    final controller = AudioPlayerController.testing();
    addTearDown(controller.dispose);
    controller.state = 'preparing';
    await controller.debugPoll();
    expect(controller.state, 'playing');
    await controller.debugPoll();
    expect(controller.buttonSpinning, isFalse);
    expect(controller.playbackNotifier.value, (
      state: 'playing',
      spinning: false,
    ));
  });

  testWidgets('迷你条稳定播放后转圈切暂停图标', (tester) async {
    mockSnapshot(state: 'playing', positionMs: 1000);
    final controller = AudioPlayerController.testing();
    addTearDown(controller.dispose);
    controller.book = const Book(
      id: 'audio259',
      title: '星尘电台',
      author: '主播甲',
      format: 'audio',
      fileName: 'audio259',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    controller.state = 'playing';
    controller.notifyListeners();
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(children: [AudioMiniPlayer(controller: controller)]),
      ),
    );
    await tester.pump();
    expect(find.byType(MoliSpinner), findsOneWidget);
    await tester.runAsync(() => controller.debugPoll());
    await tester.pump();
    expect(controller.buttonSpinning, isFalse);
    expect(find.byType(MoliSpinner), findsNothing);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
  });

  test('原生缓冲中暂停也真停播放器', () {
    final kotlin = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'AudioPlaybackService.kt',
    ).readAsStringSync();
    expect(kotlin, isNot(contains('if (player?.isPlaying == true)')));
    expect(kotlin, contains('if (prepared) player?.pause()'));
  });
}
