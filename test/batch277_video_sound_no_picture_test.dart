// batch277：视频有声无画自愈、后台挂岛不等待封面、
// 回前台状态以原生 snapshot 复查（要点两下根因）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

void main() {
  group('videoNoPictureAction', () {
    VideoNoPictureAction act({
      bool playing = true,
      int positionMs = 5000,
      int videoWidth = 1920,
      bool nativeFirstFrame = false,
      Duration? noPictureFor = const Duration(seconds: 4),
      int rebinds = 0,
    }) => videoNoPictureAction(
      playing: playing,
      positionMs: positionMs,
      videoWidth: videoWidth,
      nativeFirstFrame: nativeFirstFrame,
      noPictureFor: noPictureFor,
      rebinds: rebinds,
    );

    test('有声无画持续3秒重挂Surface', () {
      expect(act(), VideoNoPictureAction.rebindSurface);
      expect(act(rebinds: 1), VideoNoPictureAction.rebindSurface);
    });

    test('重挂两次仍无画强制重播', () {
      expect(act(rebinds: 2), VideoNoPictureAction.reload);
    });

    test('正常情形不介入', () {
      expect(act(nativeFirstFrame: true), VideoNoPictureAction.wait);
      expect(act(playing: false), VideoNoPictureAction.wait);
      expect(act(positionMs: 0), VideoNoPictureAction.wait);
      expect(act(videoWidth: 0), VideoNoPictureAction.wait);
      expect(
        act(noPictureFor: const Duration(seconds: 2)),
        VideoNoPictureAction.wait,
      );
      expect(act(noPictureFor: null), VideoNoPictureAction.wait);
    });
  });

  group('videoResumeVerifyAction', () {
    test('原生真播完成', () {
      expect(
        videoResumeVerifyAction(
          wantPlaying: true,
          nativePlaying: true,
          prepared: true,
          retries: 0,
        ),
        VideoResumeVerifyAction.done,
      );
    });

    test('resume后未真播先重试再重载', () {
      expect(
        videoResumeVerifyAction(
          wantPlaying: true,
          nativePlaying: false,
          prepared: true,
          retries: 0,
        ),
        VideoResumeVerifyAction.retryResume,
      );
      expect(
        videoResumeVerifyAction(
          wantPlaying: true,
          nativePlaying: false,
          prepared: true,
          retries: 1,
        ),
        VideoResumeVerifyAction.reload,
      );
    });

    test('播放器未准备直接重载，用户暂停不恢复', () {
      expect(
        videoResumeVerifyAction(
          wantPlaying: true,
          nativePlaying: false,
          prepared: false,
          retries: 0,
        ),
        VideoResumeVerifyAction.reload,
      );
      expect(
        videoResumeVerifyAction(
          wantPlaying: false,
          nativePlaying: false,
          prepared: true,
          retries: 0,
        ),
        VideoResumeVerifyAction.done,
      );
    });
  });

  test('源码口径：首帧不拿位置冒充、挂岛不等封面、点按先同步', () {
    final dart = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(dart, contains('nativeFirstFrame'));
    expect(dart, isNot(contains("snap['firstFrame'] == true ||")));
    expect(dart, contains('rebindSurface'));
    // attachVideo 在封面下载之前：先挂岛后补封面。
    final attachAt = dart.indexOf("'attachVideo'");
    final coverAt = dart.indexOf('downloadCoverBytes(', attachAt);
    expect(attachAt, greaterThan(0));
    expect(coverAt, greaterThan(attachAt));
    expect(dart, contains("'updateCover'"));
    // toggle 先 snapshot 同步原生真相。
    final toggleAt = dart.indexOf('Future<void> _togglePlay()');
    final syncAt = dart.indexOf("'snapshot'", toggleAt);
    final targetAt = dart.indexOf('final target = !_playing', toggleAt);
    expect(syncAt, greaterThan(toggleAt));
    expect(syncAt, lessThan(targetAt));

    final kotlin = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'VideoPlayerView.kt',
    ).readAsStringSync();
    expect(kotlin, contains('onSurfaceTextureUpdated'));
    expect(kotlin, contains('pauseByFocus'));
    expect(kotlin, contains('bindSurface(it, force = true)'));
  });
}
