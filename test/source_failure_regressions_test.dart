import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/source_explore_screen.dart';

String? _quickJsSkip() {
  final js = LegadoJs(
    jsLib: '',
    sourceKey: 'probe',
    readVariable: () => '',
    writeVariable: (_) {},
  );
  try {
    return js.eval('1+1') == 2 ? null : 'QuickJS eval probe failed';
  } catch (e) {
    return 'QuickJS native bridge unavailable here: $e';
  } finally {
    js.dispose();
  }
}

class _Fake implements SourceExploreDataSource {
  final List<String> requests = <String>[];

  @override
  Future<List<SourceCategory>> loadCategories() async => const <SourceCategory>[
    SourceCategory(title: '关键词', type: 'text'),
    SourceCategory(title: '搜索', type: 'button', action: 'search()'),
    SourceCategory(
      title: '频道',
      type: 'select',
      chars: <String>['男频', '女频'],
      defaultValue: '男频',
      action: 'setChannel()',
    ),
    SourceCategory(
      title: '板块',
      type: 'select',
      chars: <String>['风格', '榜单'],
      defaultValue: '风格',
      action: 'setGroup()',
    ),
    SourceCategory(
      title: '排序',
      type: 'select',
      chars: <String>['默认', '热门'],
      defaultValue: '默认',
      action: 'setSort()',
    ),
    SourceCategory(title: '玄幻', url: '/list?page={{page}}'),
  ];

  @override
  Future<List<SourceCategory>> selectChannel(
    SourceCategory channel,
    String value, {
    Map<String, String> selectedValues = const <String, String>{},
  }) async => loadCategories();

  @override
  Future<List<SourceBookItem>> loadBooks(
    SourceCategory category,
    int page, {
    String key = '',
  }) async {
    requests.add(category.title);
    return <SourceBookItem>[
      SourceBookItem(
        sourceUrl: 'https://example.test',
        title: '${category.title}-书',
        bookUrl: 'https://example.test/book/1',
      ),
    ];
  }
}

void main() {
  test(r'single-brace JSONPath template {$.u} in bookUrl/chapterUrl', () {
    final source = BookSource(<String, dynamic>{
      'bookSourceName': '半夏',
      'bookSourceUrl': 'https://example.test',
      'ruleExplore': <String, dynamic>{
        'bookList': r'$.list',
        'name': r'$.info.name',
        'bookUrl': r'https://example.test{$.u}',
      },
      'ruleToc': <String, dynamic>{
        'chapterList': r'$.list',
        'chapterName': r'$.info.name',
        'chapterUrl': r'https://example.test{$.info.u}?p={{page}}',
      },
    });
    final engine = LegadoEngine(source);
    final item = <String, dynamic>{
      'u': '/book/42',
      'info': <String, dynamic>{'name': '书名', 'u': '/chapter/7'},
    };
    expect(
      engine.evalString(r'https://example.test{$.u}', result: item),
      'https://example.test/book/42',
    );
    expect(
      engine.evalString(r'https://example.test{$.info.u}', result: item),
      'https://example.test/chapter/7',
    );
    // Double-brace form still works and is not double-substituted.
    expect(
      engine.evalString(r'https://example.test{{$.u}}', result: item),
      'https://example.test/book/42',
    );
  });

  test(r'bookList $.body||$.body.books unwraps list in both shapes', () {
    final source = BookSource(<String, dynamic>{
      'bookSourceName': '得间小说',
      'bookSourceUrl': 'https://example.test',
    });
    final engine = LegadoEngine(source);
    final asList = engine.evalList(
      r'$.body||$.body.books',
      result: '{"body":[{"name":"甲"}]}',
    );
    expect(asList.length, 1);
    expect((asList.single as Map)['name'], '甲');
    final asMap = engine.evalList(
      r'$.body||$.body.books',
      result: '{"body":{"books":[{"name":"乙"}]}}',
    );
    expect(asMap.length, 1);
    expect((asMap.single as Map)['name'], '乙');
  });

  testWidgets('text/button entries are not picked as active category', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = _Fake();
    final source = BookSource(<String, dynamic>{
      'bookSourceName': '塔读小说',
      'bookSourceUrl': 'https://example.test',
      'exploreUrl': '[{"title":"玄幻","url":"/list?page={{page}}"}]',
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: SourceExploreScreen(source: source, dataSource: fake),
      ),
    );
    await tester.pumpAndSettle();
    expect(fake.requests, <String>['玄幻']);
    expect(find.text('玄幻-书'), findsOneWidget);
  });

  test('StrResponse body/body() and code/statusCode/headers dual forms', () {
    final js = LegadoJs(
      jsLib: '',
      sourceKey: 'binding-test',
      readVariable: () => '',
      writeVariable: (_) {},
    );
    try {
      final response = JsAjaxResponse(
        url: 'https://e.test/hot/',
        statusCode: 403,
        body: '<script>__cn_v=(123).toString(36)</script>',
        headers: const <String, String>{'Content-Type': 'text/html'},
        reasonPhrase: 'Forbidden',
      );
      final result = js.eval(
        '''
        (function () {
          var b = String(result.body() || '');
          return [b.indexOf('__cn_v') >= 0, String(result.body) === b,
            result.code(), result.statusCode(), result.statusCode,
            result.headers().get('content-type'),
            result.header('Content-Type'), result.message(),
            result.url()].join('|');
        })()
        ''',
        bindings: <String, dynamic>{'result': js.bindResponse(response)},
      );
      expect(
        result,
        'true|true|403|403|403|text/html|text/html|Forbidden|https://e.test/hot/',
      );
    } finally {
      js.dispose();
    }
  }, skip: _quickJsSkip());
}
