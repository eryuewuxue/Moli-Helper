import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/reader/playback_arbiter.dart';

void main() {
  test('仲裁：新播暂停旧播双向', () async {
    var audioPaused = 0;
    var videoPaused = 0;
    PlaybackArbiter.registerAudioPause(() async => audioPaused++);
    PlaybackArbiter.registerVideoPause(() async => videoPaused++);
    await PlaybackArbiter.pauseAudio();
    await PlaybackArbiter.pauseVideo();
    expect(audioPaused, 1);
    expect(videoPaused, 1);
  });

  test('接线：音视频开播前暂停对方，原生共享焦点', () {
    final audio = File(
      'lib/features/reader/audio_player_screen.dart',
    ).readAsStringSync();
    final video = File(
      'lib/features/reader/video_player_screen.dart',
    ).readAsStringSync();
    final focus = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'MediaAudioFocus.kt',
    ).readAsStringSync();
    final videoKt = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'VideoPlayerView.kt',
    ).readAsStringSync();
    expect(audio, contains('PlaybackArbiter.pauseVideo()'));
    expect(audio, contains('registerAudioPause'));
    expect(video, contains('_pauseOthersForVideo'));
    expect(video, contains('registerVideoPause(_pauseForAudio)'));
    expect(focus, contains('previousLoss?.invoke()'));
    expect(videoKt, contains('MediaAudioFocus.request(context, "video")'));
  });
}
