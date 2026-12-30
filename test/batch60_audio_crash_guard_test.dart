// Batch60: 音频播放闪退防护——WAKE_LOCK 权限与原生服务异常兜底。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('音频服务防闪退：权限齐全且关键调用有兜底', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    // MediaPlayer.setWakeMode 缺 WAKE_LOCK 会抛 SecurityException，
    // 且原调用在 try 之外，直接闪退。
    expect(manifest, contains('android.permission.WAKE_LOCK'));
    expect(manifest, contains('FOREGROUND_SERVICE_MEDIA_PLAYBACK'));
    expect(manifest, contains('android:foregroundServiceType="mediaPlayback"'));

    final service = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'AudioPlaybackService.kt',
    ).readAsStringSync();
    expect(service, contains('try { mp.setWakeMode'));
    expect(
      service,
      contains('ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK'),
    );
    // onStartCommand / 通知 / 会话更新均不得把异常抛到进程。
    expect(service, contains('后台播放服务启动失败'));
    expect(service, contains('manager?.notify'));
  });
}
