import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/explore_url_parser.dart';
import 'package:moli_reader/features/sources/source_store.dart';

Map<String, dynamic> _source({
  required String name,
  String? customOrder,
  bool? enabledExplore,
  String exploreUrl = 'https://example.test/explore?page={{page}}',
}) => <String, dynamic>{
  'bookSourceName': name,
  'bookSourceUrl': 'https://$name.example.test/source',
  'enabled': true,
  'enabledExplore': ?enabledExplore,
  'customOrder': ?customOrder,
  'exploreUrl': exploreUrl,
  'ruleExplore': jsonEncode(<String, dynamic>{
    'bookList': r'$.data.books',
    'name': r'$.title',
    'author': r'$.writer',
    'bookUrl': r'$.url',
    'coverUrl': r'$.cover',
    'intro': r'$.summary',
    'kind': r'$.category',
    'lastChapter': r'$.latest',
    'wordCount': r'$.length',
  }),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BookSource discovery fields', () {
    test('enabledExplore defaults true only when a rule exists', () {
      expect(BookSource(_source(name: 'a')).enabledExplore, isTrue);
      expect(
        BookSource(_source(name: 'a', enabledExplore: true)).enabledExplore,
        isTrue,
      );
      expect(
        BookSource(_source(name: 'a', enabledExplore: false)).enabledExplore,
        isFalse,
      );
      expect(
        BookSource(_source(name: 'a', exploreUrl: '  ')).enabledExplore,
        isFalse,
      );
    });

    test('ruleExplore string JSON exposes every discovery field', () {
      final source = BookSource(_source(name: 'a'));
      expect(source.ruleMap('explore')['bookList'], r'$.data.books');
      for (final field in <String>[
        'bookList',
        'name',
        'author',
        'bookUrl',
        'coverUrl',
        'intro',
        'kind',
        'lastChapter',
        'wordCount',
      ]) {
        expect(source.rule('explore', field), isNotEmpty, reason: field);
      }
      // Decoding is read-only: export must keep the original string shape.
      expect(source.raw['ruleExplore'], isA<String>());
      expect(source.toJson()['ruleExplore'], isA<String>());
    });

    test('malformed or non-object rule JSON is treated as absent', () {
      for (final bad in <dynamic>['{broken', '[]', 'null', '', 42]) {
        final source = BookSource(<String, dynamic>{
          'bookSourceName': 'bad',
          'bookSourceUrl': 'https://bad.example.test',
          'ruleExplore': bad,
        });
        expect(source.ruleMap('explore'), isEmpty, reason: '$bad');
        expect(source.rule('explore', 'bookList'), '', reason: '$bad');
      }
    });

    test('numeric and numeric-string customOrder are readable', () {
      expect(BookSource(<String, dynamic>{}).customOrder, 0);
      expect(BookSource(<String, dynamic>{'customOrder': 12}).customOrder, 12);
      expect(BookSource(<String, dynamic>{'customOrder': '7'}).customOrder, 7);
      expect(
        BookSource(<String, dynamic>{'customOrder': 'oops'}).customOrder,
        0,
      );
    });
  });

  group('explore URL pure parser', () {
    test('decodes JSON string with select, default, action and styles', () {
      final kinds = parseExploreUrlText(
        jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'title': '频道',
            'type': 'select',
            'chars': <String>['男频', '女频'],
            'default': '男频',
            'action': 'setGender()',
            'style': <String, dynamic>{
              'layout_flexGrow': 2,
              'layout_flexBasisPercent': '0.35',
              'layout_wrapBefore': 'true',
            },
          },
          <String, dynamic>{
            'title': '玄幻',
            'url': '/list?page={{page}}',
            'viewName': '书籍列表',
          },
        ]),
      );
      expect(kinds.map((k) => k.title), <String>['频道', '玄幻']);
      final channel = kinds.first;
      expect(channel.type, 'select');
      expect(channel.isSelect, isTrue);
      expect(channel.chars, <String>['男频', '女频']);
      expect(channel.defaultValue, '男频');
      expect(channel.action, 'setGender()');
      expect(channel.flexGrow, 2.0);
      expect(channel.flexBasisPercent, 0.35);
      expect(channel.wrapBefore, isTrue);
      expect(kinds.last.type, 'url');
      expect(kinds.last.url, '/list?page={{page}}');
      expect(kinds.last.action, '');
      expect(kinds.last.viewName, '书籍列表');
    });

    test('accepts an already decoded list and comma/newline chars', () {
      final kinds = parseExploreUrlValue(<dynamic>[
        <String, dynamic>{
          'title': '筛选',
          'type': 'select',
          'chars': '连载，完结,连载\n有声',
        },
      ]);
      expect(kinds.single.chars, <String>['连载', '完结', '有声']);
      expect(kinds.single.isSelect, isTrue);
    });

    test('plain text supports newline and && with title::url', () {
      final kinds = parseExploreUrlText(
        ' 热门::/rank?page={{page}} && 分类::/categories \n\n'
        '连载::/serial&&只有标题\r\n最后一个::/last',
      );
      expect(kinds.map((k) => k.title), <String>[
        '热门',
        '分类',
        '连载',
        '只有标题',
        '最后一个',
      ]);
      expect(kinds.map((k) => k.url), <String>[
        '/rank?page={{page}}',
        '/categories',
        '/serial',
        '',
        '/last',
      ]);
      expect(kinds.every((k) => k.type == 'url' && !k.isSelect), isTrue);
    });

    test('malformed JSON fails closed rather than becoming a fake kind', () {
      expect(
        () => parseExploreUrlText('[{"title":"broken"'),
        throwsFormatException,
      );
      expect(parseExploreUrlText('   \n&&  '), isEmpty);
    });
  });

  group('persisted discovery ordering', () {
    late AppDatabase db;
    late LibraryRepository repo;
    final store = BookSourceStore.instance;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
      await store.bind(repo);
    });

    tearDown(() async {
      await db.close();
    });

    test('explicit customOrder sorts discover sources ascending', () async {
      await store.importText(
        jsonEncode(<Map<String, dynamic>>[
          _source(name: 'a', customOrder: '30'),
          _source(name: 'b', customOrder: '5'),
          _source(name: 'c', customOrder: '20'),
          _source(name: 'd', enabledExplore: false, customOrder: '1'),
        ]),
      );
      expect(store.all.map((s) => s.bookSourceName), <String>[
        'd',
        'b',
        'c',
        'a',
      ]);
      expect(store.exploreSources.map((s) => s.bookSourceName), <String>[
        'b',
        'c',
        'a',
      ]);
      await store.bind(repo);
      expect(store.exploreSources.map((s) => s.bookSourceName), <String>[
        'b',
        'c',
        'a',
      ]);
    });

    test('legacy imports with no customOrder keep their array order', () async {
      await store.importText(
        jsonEncode(<Map<String, dynamic>>[
          _source(name: 'a'),
          _source(name: 'b'),
          _source(name: 'c'),
        ]),
      );
      expect(store.exploreSources.map((s) => s.bookSourceName), <String>[
        'a',
        'b',
        'c',
      ]);
    });

    test('moveUp/moveDown/moveTop/moveBottom persist customOrder', () async {
      await store.importText(
        jsonEncode(<Map<String, dynamic>>[
          _source(name: 'a', customOrder: '0'),
          _source(name: 'b', customOrder: '1'),
          _source(name: 'c', customOrder: '2'),
        ]),
      );
      String names() =>
          store.exploreSources.map((s) => s.bookSourceName).join();

      // b at index 1 moves one slot up; c moves one slot down.
      expect(await store.moveUp(store.all[1]), isTrue);
      expect(names(), 'bac');
      await store.bind(repo);
      expect(names(), 'bac');
      expect(store.all.map((s) => s.customOrder), <int>[0, 1, 2]);

      expect(await store.moveDown(store.all[1]), isTrue);
      expect(names(), 'bca');
      expect(await store.moveTop(store.all.last), isTrue);
      expect(names(), 'abc');
      expect(await store.moveBottom(store.all.first), isTrue);
      expect(names(), 'bca');
      expect(store.all.map((s) => s.customOrder), <int>[0, 1, 2]);
      await store.bind(repo);
      expect(names(), 'bca');
      final exported = jsonDecode(store.exportJson()) as List;
      expect(exported.map((e) => (e as Map)['customOrder']), <dynamic>[
        0,
        1,
        2,
      ]);
      // Moving the boundary further is a stable no-op.
      expect(await store.moveUp(store.all.first), isTrue);
      expect(await store.moveDown(store.all.last), isTrue);
      expect(names(), 'bca');
      expect(await store.moveUp(BookSource(_source(name: 'absent'))), isFalse);
    });
  });
}
