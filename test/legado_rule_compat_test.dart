import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_rule_parser.dart';

const _searchHtml = '''
<html><body>
<div class="result">
  <div class="book"><a class="title" href="/book/1">剑来</a>
    <span class="author">烽火戏诸侯</span><img class="cover" src="/c1.jpg">
    <p class="intro">大千世界，无奇不有。</p><span class="kind">玄幻</span></div>
  <div class="book"><a class="title" href="/book/2">雪中悍刀行</a>
    <span class="author">烽火戏诸侯</span><img class="cover" src="/c2.jpg">
    <p class="intro">江湖庙堂。</p><span class="kind">武侠</span></div>
</div>
</body></html>''';

const _bookHtml = '''
<html><body>
<div id="info">
  <h1>剑来</h1><p class="author">作者：烽火戏诸侯</p>
  <img id="cover" src="/big1.jpg">
  <div class="intro"><p>第一段简介。</p><p>第二段简介。</p></div>
  <a class="toc" href="/toc/1">查看目录</a>
</div>
</body></html>''';

LegadoEngine _engine([Map<String, dynamic> rules = const {}]) => LegadoEngine(
  BookSource(<String, dynamic>{
    'bookSourceUrl': 'http://fixture.test',
    'bookSourceName': '规则兼容测试源',
    ...rules,
  }),
);

void main() {
  group('rule mode dispatch', () {
    test('a rule starting with / dispatches to XPath, not CSS', () {
      final engine = _engine();
      expect(
        engine.evalString(
          '/html/body//div[@id="info"]/h1/text()',
          result: _bookHtml,
        ),
        '剑来',
      );
      expect(
        engine.evalString(
          '/html/body//div[@class="intro"]/p/text()',
          result: _bookHtml,
        ),
        '第一段简介。\n第二段简介。',
      );
      expect(
        LegadoRuleParser.detectRuleMode('/html/body/h1/text()'),
        LegadoRuleMode.xpath,
      );
      // Negative: a CSS rule not starting with / stays Jsoup and does not
      // accidentally run through XPath.
      expect(
        engine.evalString('@css:.book .title@text', result: _searchHtml),
        '剑来\n雪中悍刀行',
      );
    });

    test('bare CSS selectors and JSONPath auto-detection', () {
      final engine = _engine();
      expect(
        engine.evalString('div.book > a@href', result: _searchHtml),
        '/book/1\n/book/2',
      );
      final data = jsonDecode(
        '{"store":{"book":[{"title":"甲"},{"title":"乙"}]}}',
      );
      expect(engine.evalString(r'$.store.book[1].title', result: data), '乙');
      expect(engine.evalList('store.book[*].title', result: data), ['甲', '乙']);
    });
  });

  group('regex rule protocol', () {
    test(r'$n reverse capture selection and cascaded stages', () {
      final engine = _engine();
      expect(
        engine.evalString(
          r':href="(/book/\d+)"[^>]*>([^<]+)</a>$2',
          result: _searchHtml,
        ),
        '剑来',
      );
      expect(
        engine.evalString(
          r':href="(/book/\d+)"[^>]*>([^<]+)</a>$1',
          result: _searchHtml,
        ),
        '/book/1',
      );
      expect(
        LegadoRuleParser.regexMatches(
          r':<a[^>]+href="([^"]+)"[^>]*>([^<]+)</a>&&href="([^"]+)"',
          '<a href="/x">甲</a><a href="/y">乙</a>',
        ),
        [
          ['href="/x"', '/x'],
          ['href="/y"', '/y'],
        ],
      );
      expect(
        LegadoRuleParser.regexMatches(r':(a=(\d+))&&(zzz)', 'a=12'),
        isEmpty,
      );
    });
  });

  group('replacement rule protocol', () {
    test(
      r'## expands capture groups across every match and ### keeps first',
      () {
        final engine = _engine();
        expect(
          engine.evalString(
            r'class.book@class.title@text##(剑|雪)##[$1]',
            result: _searchHtml,
          ),
          '[剑]来\n[雪]中悍刀行',
        );
        expect(
          engine.evalString(
            r'class.book@class.title@text##(剑|雪)##[$1]###',
            result: _searchHtml,
          ),
          '[剑]',
        );
        expect(
          LegadoRuleParser.applyReplacement('a1 b2', r'##([a-z])(\d)##$2$1'),
          '1a 2b',
        );
        // Two replacement pairs chained with && each run on their own branch.
        expect(
          engine.evalString(
            r'class.book.0@class.title@text##剑##剑客&&class.book.1@class.title@text##雪##风雪',
            result: _searchHtml,
          ),
          '剑客来\n风雪中悍刀行',
        );
      },
    );
  });

  group('rule variables @put/@get', () {
    test('@put values are evaluated as rules and @get reads them later', () {
      final engine = _engine();
      expect(
        engine.evalString(
          r'@put:{"firstTitle":"class.book.0@class.title@text"}class.book.1@class.title@text',
          result: _searchHtml,
        ),
        '雪中悍刀行',
      );
      expect(engine.evalString('@get:firstTitle'), '剑来');
      expect(engine.evalString(r'@get:{firstTitle}'), '剑来');
      expect(
        engine.evalString(
          r'@put:{"href":"class.book.0@class.title@href"}@get:href',
          result: _searchHtml,
        ),
        '/book/1',
      );
      // Missing keys expand to an empty string, not the literal token.
      expect(engine.evalString('@get:missing'), '');
      // Rule variables can feed a follow-up replacement rule.
      expect(
        engine.evalString(r'@get:firstTitle##剑##剑客', result: _searchHtml),
        '剑客来',
      );
    });

    test('@put and @get work across connector branches in order', () {
      final engine = _engine();
      expect(
        engine.evalString(
          r'@put:{"kind":"class.book.0@class.kind@text"}&&class.book.1@class.title@text',
          result: _searchHtml,
        ),
        '雪中悍刀行',
      );
      expect(engine.evalString('@get:kind'), '玄幻');
    });
  });

  group('JSONPath Jayway semantics', () {
    final data = jsonDecode(
      '{"store":{"book":['
      '{"title":"甲","price":5,"isbn":"111"},'
      '{"title":"乙","price":15,"isbn":"222"}]}}',
    );

    test('filters, negative index, wildcard, recursion and union', () {
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r'$.store.book[?(@.price < 10)].title',
        ),
        ['甲'],
      );
      expect(LegadoRuleParser.jsonPathAll(data, r'$..book[-1].title'), ['乙']);
      expect(
        LegadoRuleParser.jsonPathString(data, r'$.store.book[*].title'),
        '甲\n乙',
      );
      expect(LegadoRuleParser.jsonPathAll(data, r'$.store.book[0:2].title'), [
        '甲',
        '乙',
      ]);
      expect(
        LegadoRuleParser.jsonPathAll(data, r"$.store.book[0]['title','price']"),
        ['甲', 5],
      );
      expect(LegadoRuleParser.jsonPathAll(data, r'$..book[?(@.isbn)].title'), [
        '甲',
        '乙',
      ]);
      // Negative: a filter matching nothing yields an empty string, not
      // a stringified predicate or root object.
      expect(
        LegadoRuleParser.jsonPathString(
          data,
          r'$.store.book[?(@.price > 100)].title',
        ),
        '',
      );
    });

    test('object wildcard on a map returns its values joined by newline', () {
      final map = <String, dynamic>{'a': 1, 'b': 2};
      expect(LegadoRuleParser.jsonPathAll(map, r'$[*]'), [1, 2]);
      expect(LegadoRuleParser.jsonPathString(map, r'$[*]'), '1\n2');
      expect(LegadoRuleParser.jsonPathAll(map, r"$['a','b']"), [1, 2]);
    });

    test('engine evalString joins List results with newline', () {
      final engine = _engine();
      expect(engine.evalString(r'$.store.book[*].title', result: data), '甲\n乙');
      expect(
        engine.evalList(r'$.store.book[?(@.price < 10)].title', result: data),
        ['甲'],
      );
    });
  });

  group('Jsoup CSS pseudo classes', () {
    const html =
        '<div id="x"><div class="p"><p>A</p><p>B</p><p>C</p></div>'
        '<div class="c"><span>直接</span>尾巴</div>'
        '<div class="c">其他</div></div>';

    test('eq/lt/gt/first/last index among element siblings', () {
      expect(LegadoRuleParser.evaluateAll('@css:div.p > p:first@text', html), [
        'A',
      ]);
      expect(LegadoRuleParser.evaluateAll('@css:div.p > p:last@text', html), [
        'C',
      ]);
      expect(LegadoRuleParser.evaluateAll('@css:div.p > p:eq(1)@text', html), [
        'B',
      ]);
      expect(LegadoRuleParser.evaluateAll('@css:div.p > p:lt(2)@text', html), [
        'A',
        'B',
      ]);
      expect(LegadoRuleParser.evaluateAll('@css:div.p > p:gt(0)@text', html), [
        'B',
        'C',
      ]);
    });

    test('contains/containsOwn/has distinguish descendant and own text', () {
      expect(
        LegadoRuleParser.evaluateAll('@css:div.c:contains(直接)@text', html),
        ['直接尾巴'],
      );
      expect(
        LegadoRuleParser.evaluateAll('@css:div.c:containsOwn(尾巴)@text', html),
        ['直接尾巴'],
      );
      expect(
        LegadoRuleParser.evaluateAll('@css:div.c:containsOwn(其他)@text', html),
        ['其他'],
      );
      expect(LegadoRuleParser.evaluateAll('@css:div:has(span)@class', html), [
        'c',
      ]);
      // Negative: :has with a missing descendant matches nothing.
      expect(
        LegadoRuleParser.evaluateAll('@css:div.c:has(table)@text', html),
        isEmpty,
      );
    });
  });
}
