// batch229：切后台重返偶尔闪屏。根因两处：安卓窗口底色是
// 纯白/纯黑，与软件底色（#F4F8FF / #0B1220）不一致，表面
// 重绘前露一帧；主题淡入在恢复首帧后就恢复，晚到的系统
// 日夜翻转会交叉淡入。现窗口底色对齐软件底色，淡入延后
// 600ms 恢复且亮度变化顺延。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('窗口底色对齐软件底色，无纯白纯黑', () {
    String read(String rel) =>
        File('android/app/src/main/res/$rel').readAsStringSync();
    expect(read('values/colors.xml'), contains('#F4F8FF'));
    expect(read('values-night/colors.xml'), contains('#0B1220'));
    for (final rel in [
      'values/styles.xml',
      'values-night/styles.xml',
      'drawable/launch_background.xml',
      'drawable-v21/launch_background.xml',
    ]) {
      final xml = read(rel);
      expect(xml, contains('@color/moli_window_background'), reason: rel);
      expect(xml, isNot(contains('@android:color/white')), reason: rel);
      expect(xml, isNot(contains('?android:colorBackground')), reason: rel);
    }
  });

  test('主题淡入恢复延后且亮度变化顺延', () {
    final app = File('lib/app.dart').readAsStringSync();
    expect(app, contains('Duration(milliseconds: 600)'));
    expect(app, contains('didChangePlatformBrightness'));
    expect(app, contains('_scheduleThemeFadeRestore'));
  });
}
