// 1.0.31 P0: 切换翻页后点击连翻/跳多页 fail-closed。
// desiredTarget 陈旧（旁路改页未 settled）不得作下一击基准。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/reader/page_turn_intent.dart';

void main() {
  test('版本 1.1.0+110 同步', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: 1.1.0+110'),
    );
    expect(MoliAppInfo.versionLabel, '1.1.0');
    expect(File('README.md').readAsStringSync(), contains('当前版本：1.1.0'));
  });

  test('陈旧 desired 无积压时忽略：一击恰一页不跳多页', () {
    final gate = PageTurnIntentGate();
    // Tap aims at 11, then a bypass change lands on page 5
    // without settled(11): desired stays 11 (stale).
    var r = gate.submit(
      intentId: 1,
      direction: 1,
      settledPage: 10,
      pendingTarget: null,
      totalPages: 100,
    );
    expect(r.target, 11);
    r = gate.submit(
      intentId: 2,
      direction: 1,
      settledPage: 5,
      pendingTarget: null,
      totalPages: 100,
    );
    expect(r.target, 6, reason: '不得跳到陈旧 11+1=12');
  });

  test('有积压/动画中 desired 仍作基准：连击不丢页', () {
    final gate = PageTurnIntentGate();
    var r = gate.submit(
      intentId: 1,
      direction: 1,
      settledPage: 10,
      pendingTarget: null,
      totalPages: 100,
    );
    expect(r.target, 11);
    r = gate.submit(
      intentId: 2,
      direction: 1,
      settledPage: 10,
      pendingTarget: 11,
      totalPages: 100,
    );
    expect(r.target, 12);
    r = gate.submit(
      intentId: 3,
      direction: 1,
      settledPage: 10,
      pendingTarget: null,
      totalPages: 100,
      hasBacklog: true,
    );
    expect(r.target, 13);
  });

  testWidgets('统一包装树：模式切换不 remount PageView 不丢页', (tester) async {
    final controller = PageController(initialPage: 0);
    Widget tree(double pad) => MaterialApp(
      home: Padding(
        padding: EdgeInsets.only(top: pad),
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) {},
          child: PageView.builder(
            key: const ValueKey('reader-pages'),
            controller: controller,
            itemCount: 100,
            itemBuilder: (_, i) => Text('p$i'),
          ),
        ),
      ),
    );
    await tester.pumpWidget(tree(0));
    controller.jumpToPage(50);
    await tester.pump();
    expect(controller.page, 50.0);
    await tester.pumpWidget(tree(80));
    await tester.pump();
    expect(controller.page, 50.0, reason: '包装值变化不得打回 initialPage');
  });

  test('源码：统一包装/像素校验/距离钳制', () {
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src, contains('wrapper is now IDENTICAL in every mode'));
    expect(src, contains('modeSwitchPixelSnap'));
    expect(src, contains('animateDistanceClamp'));
  });

  test('源码：蓝标题药丸/日志复制/缓存v7', () {
    final pag = File('lib/features/reader/pagination.dart').readAsStringSync();
    expect(pag, contains('Absolute box-title pill'));
    expect(pag, isNot(contains('isBoxTitleBar')));
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src, contains('overlayFlowY'));
    expect(src, contains("'layout-v12'"));
    final settings = File('lib/features/library/settings_screen.dart')
        .readAsStringSync();
    expect(settings, contains("title: '复制诊断日志'"));
    expect(settings, contains('MoliDiagRing.export()'));
  });

  test('源码：旁路改页清 desired、submit 传 hasBacklog', () {
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src, contains('hasBacklog:'));
    expect(src, contains('a page applied outside the gate'));
  });
}
