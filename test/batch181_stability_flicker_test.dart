// batch181：闪点噪点排查——滚动中漫画图不淡入、预缓存
// 途中滚动即停、宽高比静态缓存封顶、浏览记录封面限解码。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('漫画滚动闪烁与预缓存抢帧守卫在位', () {
    final comic = File('lib/features/reader/comic_reader_screen.dart')
        .readAsStringSync();
    expect(comic, contains('if (wasSync || _motionNotifier.value)'));
    expect(comic, contains('预缓存途中开始滚动立即停'));
    expect(comic, contains('while (_aspectCache.length > 512)'));
    // 向前/向后预缓存按目录章节接设置（batch182）。
    expect(comic, contains('precacheChapterIndices'));
    expect(comic, contains('settings.forwardPrecache'));

    final history = File('lib/features/library/browse_history_screen.dart')
        .readAsStringSync();
    expect(history, contains('cacheWidth: 120'));
    expect(history, contains('gaplessPlayback: true'));
  });
}
