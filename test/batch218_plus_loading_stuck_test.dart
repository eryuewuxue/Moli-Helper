// batch218：扩展+页面已加载但加载圈一直转——
// onPageFinished 等挂死子资源不回调时，进度/超时兜底收圈。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/browser/embedded_web_page.dart';

void main() {
  test('进度到 80 先收圈，未到不收', () {
    expect(embeddedProgressHidesSpinner(0), isFalse);
    expect(embeddedProgressHidesSpinner(79), isFalse);
    expect(embeddedProgressHidesSpinner(80), isTrue);
    expect(embeddedProgressHidesSpinner(100), isTrue);
  });

  test('就绪兜底延时为 4 秒宽松上限', () {
    expect(embeddedReadyFallbackDelay, const Duration(seconds: 4));
  });

  test('加载圈收起不只靠 onPageFinished，兜底放行换图与下拉', () {
    final src = File('lib/features/browser/embedded_web_page.dart')
        .readAsStringSync();
    expect(src, contains('onProgress:'));
    expect(src, contains('_armReadyFallback(_pageGen)'));
    expect(src, contains('void _markPageReady(int gen)'));
    // 兜底与 finished 同出口：收圈+换图+注入下拉脚本。
    final mark = src.substring(src.indexOf('void _markPageReady'));
    expect(mark, contains('_loading = false'));
    expect(mark, contains('_applyImageReplacements()'));
    expect(mark, contains('embeddedPullRefreshScript'));
    // Cookie 预置挂死不挡打开。
    expect(src, contains('timeout(const Duration(seconds: 3))'));
  });

  test('下拉刷新有防挂死上限，超时保留旧页收圈', () {
    final src = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(src, contains('pageFuture.timeout(const Duration(seconds: 60))'));
  });
}
