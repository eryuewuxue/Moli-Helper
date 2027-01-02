// batch317：视频后台上岛四改动核对后补缺口。
// 1 封面异步 batch277/292 已做；守卫补原生意图。
// 2 焦点暂停 batch277 已区分；补 pausedBySystem 回传。
// 3 前台服务失败可见提示。4 resume 未 prepared 重载。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

void main() {
  group('videoBackgroundAttachWanted', () {
    test('本地在播/缓冲挂岛', () {
      expect(
        videoBackgroundAttachWanted(
          playing: true,
          loading: false,
          userPaused: false,
        ),
        isTrue,
      );
      expect(
        videoBackgroundAttachWanted(
          playing: false,
          loading: true,
          userPaused: false,
        ),
        isTrue,
      );
    });

    test('本地暂假但原生意图在播/系统暂停仍挂岛', () {
      expect(
        videoBackgroundAttachWanted(
          playing: false,
          loading: false,
          userPaused: false,
          desiredPlaying: true,
        ),
        isTrue,
      );
      expect(
        videoBackgroundAttachWanted(
          playing: false,
          loading: false,
          userPaused: false,
          pausedBySystem: true,
        ),
        isTrue,
      );
    });

    test('用户主动暂停不挂', () {
      expect(
        videoBackgroundAttachWanted(
          playing: false,
          loading: false,
          userPaused: true,
          desiredPlaying: true,
        ),
        isFalse,
      );
      expect(
        videoBackgroundAttachWanted(
          playing: false,
          loading: false,
          userPaused: false,
        ),
        isFalse,
      );
    });
  });

  group('videoResumeWantPlaying', () {
    test('系统暂停回前台自动续', () {
      expect(
        videoResumeWantPlaying(
          wasPlayingBeforeBg: false,
          pausedBySystem: true,
          pausedByUser: false,
        ),
        isTrue,
      );
      expect(
        videoResumeWantPlaying(
          wasPlayingBeforeBg: false,
          desiredPlaying: true,
          pausedByUser: false,
        ),
        isTrue,
      );
    });

    test('岛上用户暂停不自动续', () {
      expect(
        videoResumeWantPlaying(
          wasPlayingBeforeBg: true,
          pausedBySystem: true,
          pausedByUser: true,
        ),
        isFalse,
      );
    });
  });

  test('源码口径：失败可见、resume重载、意图回传', () {
    final dart = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    // 先挂岛后补封面（既有）+ 失败提示。
    expect(
      dart.indexOf("'attachVideo'"),
      lessThan(
        dart.indexOf('downloadCoverBytes(', dart.indexOf("'attachVideo'")),
      ),
    );
    expect(dart, contains('foregroundFailed'));
    expect(dart, contains('请开启通知权限'));
    expect(dart, contains('_pendingBackgroundNotice'));

    final video = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'VideoPlayerView.kt',
    ).readAsStringSync();
    expect(video, contains('"desiredPlaying" to desiredPlaying'));
    expect(video, contains('"pausedBySystem" to pausedBySystem'));
    expect(video, contains('startPlayer(reloadUrl, reloadHeaders)'));

    final service = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'AudioPlaybackService.kt',
    ).readAsStringSync();
    expect(service, contains('foregroundFailed'));
    expect(service, contains('areNotificationsEnabled'));
    expect(service, contains('pauseByFocus'));
  });
}
