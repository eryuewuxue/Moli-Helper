import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';

void main() {
  test('moli://item 桥解析条目与类型', () {
    final data = Uri.encodeComponent(
      jsonEncode({
        'id': '42',
        'title': '测试漫图',
        'cover': 'https://example.com/c.jpg',
        'type': 'comic',
        'extra': {'model_id': 'manga'},
      }),
    );
    final item = plusBridgeItem(Uri.parse('moli://item?data=$data'));
    expect(item, isNotNull);
    expect(item!.id, '42');
    expect(item.type, 'comic');
    expect(plusBridgeItem(Uri.parse('https://example.com')), isNull);
    expect(plusBridgeItem(Uri.parse('moli://item?data=bad')), isNull);
  });

  test('moli://action 桥解析页签/搜索/下一页', () {
    final search = plusBridgeAction(
      Uri.parse('moli://action?action=search&keyword=%E6%9C%80%E6%96%B0'),
    );
    expect(search!.action, 'search');
    expect(search.keyword, '最新');
    final tab = plusBridgeAction(
      Uri.parse('moli://action?action=discover%3A3'),
    );
    expect(tab!.action, 'discover:3');
    expect(plusBridgeAction(Uri.parse('moli://action')), isNull);
  });

  test('扩展+网页桥已接线，moli:// 不真导航', () {
    final embedded = File('lib/features/browser/embedded_web_page.dart')
        .readAsStringSync();
    expect(embedded, contains("target.scheme == 'moli'"));
    expect(embedded, contains('NavigationDecision.prevent'));
    final screens = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(
      screens,
      contains('EmbeddedWebPage(html: html, onBridge: _onBridge)'),
    );
    expect(screens, contains('_openItem(item)'));
  });
}
