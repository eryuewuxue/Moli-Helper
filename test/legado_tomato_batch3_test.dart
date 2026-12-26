import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/explore_url_parser.dart';
import 'package:moli_reader/features/sources/legado_rule_parser.dart';
import 'package:moli_reader/features/sources/source_debug.dart';
import 'package:moli_reader/features/sources/source_http.dart';

LegadoEngine _engine() => LegadoEngine(
  BookSource(<String, dynamic>{
    'bookSourceUrl': 'http://fixture.test',
    'bookSourceName': '番茄批次3测试源',
  }),
);

/// Null when QuickJS can actually evaluate here; otherwise the skip
/// reason (the cloud VM has no QuickJS native bridge).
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

void main() {
  group('JSONPath predicate ==/!= string/number comparison', () {
    // 番茄 chapter rows: chapter_type arrives as a JSON number while
    // the source predicate quotes it (and vice versa in other rows).
    final data = jsonDecode(
      '{"data":{"item_data_list":['
      '{"chapter_type":0,"title":"甲"},'
      '{"chapter_type":1,"title":"乙"},'
      '{"chapter_type":"0","title":"丙"},'
      '{"chapter_type":"2","title":"丁"}]}}',
    );

    test("== '0' matches numeric 0 and string \"0\"", () {
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r"$.data.item_data_list[?(@.chapter_type == '0')].title",
        ),
        ['甲', '丙'],
      );
      expect(
        _engine().evalList(
          r"$.data.item_data_list[?(@.chapter_type == '0')].title",
          result: data,
        ),
        ['甲', '丙'],
      );
    });

    test('== 0 matches string "0" and numeric 0', () {
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r'$.data.item_data_list[?(@.chapter_type == 0)].title',
        ),
        ['甲', '丙'],
      );
    });

    test("!= '0' and != 0 exclude both spellings of zero", () {
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r"$.data.item_data_list[?(@.chapter_type != '0')].title",
        ),
        ['乙', '丁'],
      );
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r'$.data.item_data_list[?(@.chapter_type != 0)].title',
        ),
        ['乙', '丁'],
      );
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r"$.data.item_data_list[?(@.chapter_type != '1')].title",
        ),
        ['甲', '丙', '丁'],
      );
    });

    test('plain string equality still works; non-numeric never equals', () {
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r"$.data.item_data_list[?(@.title == '乙')].chapter_type",
        ),
        [1],
      );
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r"$.data.item_data_list[?(@.title == 0)].title",
        ),
        isEmpty,
      );
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r"$.data.item_data_list[?(@.chapter_type == 'x')].title",
        ),
        isEmpty,
      );
    });
  });

  group('@put unquoted key/value form', () {
    final data = jsonDecode(
      '{"book_info":{"book_id":"7123","book_name":"番茄书"}}',
    );

    test('@put:{bid:\$.book_info.book_id} stores and @get reads it', () {
      final engine = _engine();
      expect(
        engine.evalString(
          r'@put:{bid:$.book_info.book_id}$.book_info.book_name',
          result: data,
        ),
        '番茄书',
      );
      expect(engine.evalString('@get:bid'), '7123');
      expect(engine.evalString(r'@get:{bid}'), '7123');
    });

    test('several unquoted pairs, mixed quoting', () {
      final engine = _engine();
      engine.evalString(
        r'''@put:{bid:$.book_info.book_id,'name':"$.book_info.book_name"}''',
        result: data,
      );
      expect(engine.evalString('@get:bid'), '7123');
      expect(engine.evalString('@get:name'), '番茄书');
    });

    test('unquoted value may contain colons and @ selectors', () {
      final engine = _engine();
      const html =
          '<div class="book"><a class="title" href="/book/1">剑来</a></div>';
      expect(
        engine.evalString(
          r'@put:{t:class.book.0@class.title@text}@get:t',
          result: html,
        ),
        '剑来',
      );
      // Strict-JSON form keeps working alongside the unquoted form.
      expect(
        engine.evalString(
          r'@put:{"bid":"$.book_info.book_id"}@get:bid',
          result: data,
        ),
        '7123',
      );
    });
  });

  group('java.get/put rule variables vs HTTP GET', () {
    test('non-URL hit returns the variable; URL/miss falls to HTTP', () {
      final js = LegadoJs(
        jsLib: '',
        sourceKey: 's',
        readVariable: () => '',
        writeVariable: (_) {},
      );
      addTearDown(js.dispose);
      expect(js.putRuleVariable('bid', '7123'), '7123');
      expect(js.ruleVariableForJavaGet('bid'), '7123');
      // Miss: HTTP path (relative URL without separators still fetches).
      expect(js.ruleVariableForJavaGet('missing'), isNull);
      // URL-shaped arguments fetch even when a like-named variable
      // exists.
      js.putRuleVariable('https://e.test/bid', 'nope');
      expect(js.ruleVariableForJavaGet('https://e.test/bid'), isNull);
      expect(js.ruleVariableForJavaGet('/api/book'), isNull);
      expect(js.ruleVariableForJavaGet('api/book?id=1'), isNull);
      expect(LegadoJs.isJavaGetUrl('bid'), isFalse);
      expect(LegadoJs.isJavaGetUrl('https://e.test/x'), isTrue);
    });

    test('engine @put/@get and java.put/get share one table', () {
      final engine = _engine();
      final data = jsonDecode('{"book_info":{"book_id":"7123"}}');
      engine.evalString(r'@put:{bid:$.book_info.book_id}', result: data);
      expect(engine.js.ruleVariableForJavaGet('bid'), '7123');
      engine.js.putRuleVariable('fromJs', '值');
      expect(engine.evalString('@get:fromJs'), '值');
    });

    test('JS java.put/java.get round-trip; miss goes to HTTP', () {
      final js = LegadoJs(
        jsLib: '',
        sourceKey: 's',
        readVariable: () => '',
        writeVariable: (_) {},
      );
      addTearDown(js.dispose);
      expect(js.eval("java.put('bid', '7123'); java.get('bid')"), '7123');
      expect(js.ruleVariables['bid'], '7123');
      // No ajax cache wired: a miss (or URL) reaching the HTTP path
      // throws the unsupported-ajax error instead of returning ''.
      expect(
        () => js.eval("java.get('missing')"),
        throwsA(isA<LegadoJsException>()),
      );
      expect(
        () => js.eval("java.get('https://e.test/bid')"),
        throwsA(isA<LegadoJsException>()),
      );
    }, skip: _quickJsSkip());
  });

  group('番茄 explore/search shape (device-empty regression)', () {
    test('bare field rules read JS bookList object items', () {
      final engine = _engine();
      final item = <String, dynamic>{
        'book_name': '凡骨',
        'author': '壹更大师',
        'fq_url': 'https://h/p?x=1,{"method":"GET","headers":{"A":"b"}}',
        'thumb_url': 'https://i/c.jpg',
        'book_type': 0,
      };
      expect(engine.evalString('book_name', result: item), '凡骨');
      expect(engine.evalString('author', result: item), '壹更大师');
      expect(
        engine.evalString('fq_url', result: item),
        'https://h/p?x=1,{"method":"GET","headers":{"A":"b"}}',
      );
    });

    test('exploreUrl JSON: select first, url=null heading, @js category', () {
      const value =
          '[{"title":"频道","type":"select","chars":["男频","女频"],'
          '"default":"男频","action":"x",'
          '"style":{"layout_flexGrow":1,"layout_flexBasisPercent":0.4}},'
          '{"title":"男频分类","url":null,'
          '"style":{"layout_flexGrow":1,"layout_flexBasisPercent":1}},'
          '{"title":"都市","url":"@js:fqCategoryUrl(1, 1, page)",'
          '"style":{"layout_flexGrow":1,"layout_flexBasisPercent":0.4}}]';
      final kinds = parseExploreUrlValue(value);
      expect(kinds.length, 3);
      expect(kinds[0].type, 'select');
      expect(kinds[1].url, isEmpty);
      expect(kinds[2].url, '@js:fqCategoryUrl(1, 1, page)');
      final categories = [
        for (final k in kinds)
          SourceCategory(
            title: k.title,
            url: k.url,
            type: k.type,
            chars: k.chars,
            defaultValue: k.defaultValue,
            action: k.action,
          ),
      ];
      // Only the @js category is tappable; select/heading never load.
      expect(categories.where((c) => c.isCategory).single.title, '都市');
    });

    test('empty bookList logs response code/message for diagnosis', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final originalGuard = SourceHttp.networkGuard;
      addTearDown(() => SourceHttp.networkGuard = originalGuard);
      SourceHttp.networkGuard = SourceNetworkGuard(
        resolver: (host) async => <InternetAddress>[
          InternetAddress('93.184.216.34'),
        ],
        connector: (address, port) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, port),
      );
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          '{"code":1101,"message":"signature invalid","data":{}}',
        );
        await request.response.close();
      });
      final engine = LegadoEngine(
        BookSource(<String, dynamic>{
          'bookSourceUrl': 'http://fixture.test:${server.port}',
          'bookSourceName': '番茄空列表诊断源',
          'searchUrl':
              '/search?q={{key}},'
              '{"headers":{"X-Khronos":"1798307700","X-Medusa":"abc"}}',
          'ruleSearch': <String, dynamic>{
            'bookList': r'$.data.book_info',
            'name': 'book_name',
            'bookUrl': 'fq_url',
          },
        }),
      );
      expect(await engine.search('斗破'), isEmpty);
      expect(
        SourceDebugLog.instance
            .entriesFor(engine.source.key)
            .any(
              (e) =>
                  e.message.contains('列表为空') &&
                  e.message.contains('code=1101') &&
                  e.message.contains('signature invalid') &&
                  e.message.contains('HTTP 200') &&
                  e.message.contains('响应 ') &&
                  e.message.contains('X-Medusa') &&
                  e.message.contains('X-Khronos 时差'),
            ),
        isTrue,
      );
    });
  });
}
