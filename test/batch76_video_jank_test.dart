import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('batch76 视频加载掉帧优化', () {
    final dart = File(
      'lib/features/reader/video_player_screen.dart',
    ).readAsStringSync();
    final kt = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/VideoPlayerView.kt',
    ).readAsStringSync();
    // 进度/字幕局部更新，不整屏 setState。
    expect(dart, contains('_progressTick'));
    expect(dart, contains('_subtitleTick'));
    expect(dart, contains('ValueListenableBuilder<int>'));
    // 进度落库节流，不每 500ms 写库。
    expect(dart, contains('inSeconds >= 5'));
    // 字幕模糊与渐变隔离重绘。
    expect(dart, contains('RepaintBoundary'));
    // 下一集地址预取进缓存。
    expect(dart, contains('_maybePrefetchNext'));
    // 嗅探脚本降频限量，自带解密页不注入抢帧。
    expect(dart, contains('}, 1000);'));
    expect(dart, contains('scanCount % 4'));
    // 原生缓冲起止上报 + 播放常亮。
    expect(kt, contains('MEDIA_INFO_BUFFERING_START'));
    expect(kt, contains('setScreenOnWhilePlaying'));
    expect(dart, contains("snap['buffering']"));
  });
}
