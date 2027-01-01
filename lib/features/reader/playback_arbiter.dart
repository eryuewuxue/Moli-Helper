import 'dart:async';

/// 音视频互斥仲裁（batch241）：新播暂停旧播。
/// 音频控制器与视频页各自注册暂停回调，开播前调用对方的。
/// 原生层另有共享音频焦点兜底（MediaAudioFocus），这里负责
/// Dart 侧状态同步（迷你条/播放图标立即变暂停）。
class PlaybackArbiter {
  PlaybackArbiter._();

  static Future<void> Function()? _pauseAudio;
  static Future<void> Function()? _pauseVideo;

  static void registerAudioPause(Future<void> Function() callback) {
    _pauseAudio = callback;
  }

  static void registerVideoPause(Future<void> Function() callback) {
    _pauseVideo = callback;
  }

  static void unregisterVideoPause(Future<void> Function() callback) {
    if (_pauseVideo == callback) _pauseVideo = null;
  }

  static Future<void> pauseAudio() async {
    try {
      await _pauseAudio?.call();
    } catch (_) {}
  }

  static Future<void> pauseVideo() async {
    try {
      await _pauseVideo?.call();
    } catch (_) {}
  }
}
