// batch220: 扩展+ moli://shelf 写入宝藏接口解析。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';

void main() {
  test('moli://shelf 解析 Item，其它 host 不认', () {
    final data = Uri.encodeComponent(
      jsonEncode({'id': 'x1', 'title': '测试剧', 'type': 'video'}),
    );
    final shelf = plusBridgeShelf(Uri.parse('moli://shelf?data=$data'));
    expect(shelf?.item.id, 'x1');
    expect(shelf?.item.title, '测试剧');
    expect(shelf?.remove, isFalse);
    // batch223：action=remove 移除宝藏。
    final remove = plusBridgeShelf(
      Uri.parse('moli://shelf?action=remove&data=$data'),
    );
    expect(remove?.item.id, 'x1');
    expect(remove?.remove, isTrue);
    expect(plusBridgeShelf(Uri.parse('moli://item?data=$data')), isNull);
    expect(plusBridgeShelf(Uri.parse('moli://shelf')), isNull);
    expect(plusBridgeShelf(Uri.parse('moli://shelf?data=bad')), isNull);
  });
}
