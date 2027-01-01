// batch221：扩展+无软件下拉刷新（扩展自己做）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('扩展+下拉刷新注入/指示代码已删', () {
    final web = File('lib/features/browser/embedded_web_page.dart')
        .readAsStringSync();
    expect(web, isNot(contains('MoliPullRefresh')));
    expect(web, isNot(contains('embeddedPullRefreshScript')));
    expect(web, isNot(contains('onPullRefresh')));
    final screens = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(screens, isNot(contains('_pullRefresh')));
    expect(screens, isNot(contains('extension-plus-refreshing')));
    final rules = File('docs/茉莉规则.md').readAsStringSync();
    expect(rules, contains('无软件下拉刷新'));
  });
}
