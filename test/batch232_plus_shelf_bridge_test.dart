import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/browser/embedded_web_page.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';

void main() {
  const itemJson = {'id': 'a1', 'title': '甲', 'type': 'video'};

  test('正规写法 shelf query/add/remove/toggle 解析', () {
    for (final op in ['query', 'add', 'remove', 'toggle']) {
      final r = plusShelfBridgeRequest({
        'action': 'shelf',
        'op': op,
        'item': itemJson,
      });
      expect(r!.op, op);
      expect(r.item!.id, 'a1');
      expect(r.itemId, 'a1');
    }
    // query/remove 只给 itemId；item 缺省用详情条目。
    final byId = plusShelfBridgeRequest({
      'action': 'shelf',
      'op': 'query',
      'itemId': 'x9',
    });
    expect(byId!.item, isNull);
    expect(byId.itemId, 'x9');
    const detail = ExtensionItem(id: 'd1', title: '详情');
    final byDetail = plusShelfBridgeRequest({
      'action': 'shelf',
      'op': 'toggle',
    }, detailItem: detail);
    expect(byDetail!.item!.id, 'd1');
    // 非宝藏请求不拦截（筛选/搜索/加载更多照旧）。
    expect(plusShelfBridgeRequest({'action': 'next'}), isNull);
    expect(plusShelfBridgeRequest({'action': 'search'}), isNull);
  });

  test('旧 postMessage(fn/args/reqId) 归一与解析', () {
    final parsed = embeddedPlusBridgeRequest(
      '{"fn":"isOnShelf","args":[{"id":"a1","title":"甲"}],"reqId":7}',
    );
    expect(parsed!.id, '7');
    expect(parsed.reqId, 7);
    expect(parsed.request['action'], 'isOnShelf');
    final r = plusShelfBridgeRequest(parsed.request);
    expect(r!.op, 'query');
    expect(r.itemId, 'a1');

    final add = embeddedPlusBridgeRequest(
      '{"fn":"addToShelf","args":["a1"],"reqId":"r2"}',
    );
    expect(plusShelfBridgeRequest(add!.request)!.op, 'add');
    expect(plusShelfBridgeRequest(add.request)!.itemId, 'a1');

    final remove = plusShelfBridgeRequest({
      'fn': 'removeFromShelf',
      'args': [
        {'itemId': 'a1'},
      ],
    });
    expect(remove!.op, 'remove');
    expect(remove.itemId, 'a1');

    final toggle = plusShelfBridgeRequest({
      'fn': 'shelf',
      'args': ['toggle', itemJson],
    });
    expect(toggle!.op, 'toggle');
    expect(toggle.item!.id, 'a1');
  });

  test('注入脚本旧写法回调派发，宝藏处理回状态接线', () {
    final html = embeddedPlusBridgeHtml(
      '<html><head></head><body></body></html>',
    );
    expect(html, contains('__moliPlusCallback'));
    expect(html, contains('MessageEvent("message"'));
    expect(html, contains('payload.reqId'));
    final screens = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(screens, contains('plusShelfBridgeRequest('));
    expect(screens, contains("'onShelf': on"));
    expect(screens, contains("'changed': true"));
    // 旧 moli://shelf 保留。
    expect(screens, contains('plusBridgeShelf(uri)'));
    final rules = File('docs/茉莉规则.md').readAsStringSync();
    expect(rules, contains('op: "query"'));
    expect(rules, contains('fn: "isOnShelf"'));
  });
}
