import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/legado_rule_parser.dart';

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
}
