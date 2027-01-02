import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('batch292 inactive 前台窗口预挂岛，不等后台启动前台服务', () {
    final dart = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    final inactive = dart.substring(
      dart.indexOf('AppLifecycleState.inactive'),
      dart.indexOf('AppLifecycleState.paused'),
    );
    expect(inactive, contains('_attachBackgroundSession()'));
    // 下拉通知栏回来撤预挂，不误留岛。
    final resumed = dart.substring(
      dart.indexOf('AppLifecycleState.resumed'),
      dart.indexOf('AppLifecycleState.inactive'),
    );
    expect(resumed, contains('detachVideo'));
    // 挂岛前不 await 封面缩放，inactive 窗口内发出。
    final attach = dart.substring(
      dart.indexOf('Future<void> _attachBackgroundSession'),
      dart.indexOf('Future<void> _resumeFromBackground'),
    );
    expect(attach, isNot(contains('await artworkBytes(_coverBytes)')));
    expect(attach, contains('700 * 1024'));
  });
}
