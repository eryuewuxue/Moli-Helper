import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';

void main() {
  test('wordCount 空串/数字字符串不抛错', () {
    final a = ExtensionItem.tryFromJson({
      'id': '1',
      'title': '书',
      'wordCount': '',
      'score': '8.5',
    });
    expect(a, isNotNull);
    expect(a!.wordCount, isNull);
    expect(a.score, 8.5);
    final b = ExtensionItem.tryFromJson({
      'id': '2',
      'title': '书2',
      'wordCount': '123,456字',
    });
    expect(b!.wordCount, 123456);
  });

  test('分类 weight/row 解析', () {
    final c = ExtensionCategory.fromJson({
      'id': 'g',
      'title': '组',
      'children': [
        {'id': 'a', 'title': '甲', 'weight': '0.25'},
        {'id': 'b', 'title': '乙', 'flexBasisPercent': 0.25},
      ],
    });
    expect(c.children[0].weight, 0.25);
    expect(c.children[1].weight, 0.25);
  });
}
