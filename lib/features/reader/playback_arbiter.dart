import 'dart:async';

/// 音视频互斥仲裁（batch241）：新播暂停旧播。
/// 音频控制器与视频页各自注册暂停回调，开播前调用对方的。
/// 原生层另有共享音频焦点兜底（MediaAudioFocus），这里负责
/// Dart 侧状态同步（迷你条/播放图标立即变暂停）。
/// clearCache 播放器失效回调（batch283）：prepare 在清
/// 缓存前跑（音频 stop 存进度释放旧流、视频释放保留
/// 会话），complete 在清缓存后跑（视频页活跃时按新地址
/// 重载当前集）。返回是否命中当前书，只停这本书。
typedef PlaybackInvalidateCallback = Future<bool> Function(String bookId);

class PlaybackArbiter {
  PlaybackArbiter._();

  static Future<void> Function()? _pauseAudio;
  static Future<void> Function()? _pauseVideo;
  static PlaybackInvalidateCallback? _invalidateAudio;
  static PlaybackInvalidateCallback? _prepareInvalidateVideo;
  static PlaybackInvalidateCallback? _completeInvalidateVideo;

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

  static void registerAudioInvalidate(PlaybackInvalidateCallback callback) {
    _invalidateAudio = callback;
  }

  static void registerVideoInvalidate({
    required PlaybackInvalidateCallback prepare,
    required PlaybackInvalidateCallback complete,
  }) {
    _prepareInvalidateVideo = prepare;
    _completeInvalidateVideo = complete;
  }

  /// clearCache 前：停掉正打开这本书的音/视频播放器
  /// （batch283 改法一），旧地址流释放干净，再点继续
  /// 播放走完整加载按新音色/新源取址。另一本书在播
  /// 时回调自行判书 id 不命中，不误停。
  static Future<void> prepareInvalidateBook(String bookId) async {
    try {
      await _invalidateAudio?.call(bookId);
    } catch (_) {}
    try {
      await _prepareInvalidateVideo?.call(bookId);
    } catch (_) {}
  }

  /// clearCache 后：视频页还开着这本书时按新地址重载
  /// 当前集（清前重载会命中旧缓存地址）。
  static Future<void> completeInvalidateBook(String bookId) async {
    try {
      await _completeInvalidateVideo?.call(bookId);
    } catch (_) {}
  }
}
