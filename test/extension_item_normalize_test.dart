import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';

void main() {
  group('ExtensionItem.tryFromJson', () {
    test('数字 id 转字符串，extra 原样保留供详情/目录回传', () {
      final item = ExtensionItem.tryFromJson({
        'id': 12345,
        'title': '我的1979',
        'extra': {
          'bid': '12345',
          'data_info': {'bookId': 12345},
        },
      });
      expect(item, isNotNull);
      expect(item!.id, '12345');
      final json = item.toJson();
      expect(json['id'], '12345');
      expect((json['extra'] as Map)['bid'], '12345');
      expect(((json['extra'] as Map)['data_info'] as Map)['bookId'], 12345);
    });

    test('id 是对象时丢弃，不拼垃圾 id', () {
      final item = ExtensionItem.tryFromJson({
        'id': {'bookId': 12345},
        'title': '我的1979',
      });
      expect(item, isNull);
    });

    test('title 是对象时丢弃', () {
      final item = ExtensionItem.tryFromJson({
        'id': '1',
        'title': {'name': '我的1979'},
      });
      expect(item, isNull);
    });

    test('extra 不是对象时按契约丢弃为 {}', () {
      final item = ExtensionItem.tryFromJson({
        'id': '1',
        'title': '书',
        'extra': 12345,
      });
      expect(item!.extra, isEmpty);
    });
  });

  group('ExtensionChapter.tryFromJson', () {
    test('章节 id 是对象时丢弃', () {
      final chapter = ExtensionChapter.tryFromJson({
        'id': {'cid': 1},
        'title': '第一章',
      });
      expect(chapter, isNull);
    });
  });
}
