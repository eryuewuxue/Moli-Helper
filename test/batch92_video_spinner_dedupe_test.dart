// Batch92: 视频页加载光圈去重去卡顿——全页唯一光圈组件，
// 加载/切集/缓冲接力不重挂，缓冲变化局部刷新不整屏重建。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final dart = File('lib/features/reader/video_player_screen.dart')
      .readAsStringSync();

  test('全页只有一个 MoliPageSpinner（加载与缓冲共用）', () {
    // batch98：按钮处转圈 + 控件隐藏时独立层兜底，两处
    // 构造互斥（chromeOpacity 门控），同一时刻只有一个。
    expect('MoliPageSpinner('.allMatches(dart).length, 2);
    expect(dart, contains('chromeOpacity > 0'));
    expect(dart, contains('_buttonSpinning'));
    expect(dart, contains("ValueKey('video-spinner')"));
    expect(dart, contains('_spinnerVisible'));
    // 旧双圈接力条件已删。
    expect(dart, isNot(contains('if (_buffering && !_loading')));
  });

  test('缓冲变化只 bump 局部 notifier，不整屏 setState', () {
    expect(dart, contains('if (bufferingChanged) _spinnerTick.value++;'));
    expect(dart, isNot(contains('wasPlaying != _playing || bufferingChanged')));
    expect(dart, contains('valueListenable: _spinnerTick'));
  });

  test('切集保画面延时亮圈、拖动中隐藏落位恢复、文字槽定高', () {
    expect(dart, contains('Duration(milliseconds: 450)'));
    expect(dart, contains('_loadingSpinnerDelayed'));
    expect(dart, contains('!_pageDragging'));
    // 文字槽固定高度，提示显隐不挪光圈中心。
    expect(dart, contains('height: 18'));
  });
}
