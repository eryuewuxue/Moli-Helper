import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/legado_rule_parser.dart';
import 'package:moli_reader/features/sources/source_http.dart';

/// HTML (web-page) Legado sources: Default / @css: / @xpath: / regex
/// rules and the && / || / %% connectors, exercised end to end
/// (search -> bookInfo -> toc -> content) against a local fixture site.
const searchHtml = '''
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

const bookHtml = '''
<html><body>
<div id="info">
  <h1>剑来</h1><p class="author">作者：烽火戏诸侯</p>
  <img id="cover" src="/big1.jpg">
  <div class="intro"><p>第一段简介。</p><p>第二段简介。</p></div>
  <a class="toc" href="/toc/1">查看目录</a>
</div>
</body></html>''';

const tocHtml = '''
<html><body>
<ul class="chapters">
  <li><a href="/read/11">第一章 惊蛰</a><span class="time">2026-01-01</span></li>
  <li><a href="/read/12">第二章 压岁钱</a><span class="time">2026-01-02</span></li>
  <li><a href="/read/13">第三章 泥瓶巷</a><span class="time">2026-01-03</span></li>
</ul>
</body></html>''';

const chapterHtml = '''
<html><body>
<div id="content"><p>少年提剑。</p><p>走出泥瓶巷。</p><p>广告勿扰</p></div>
</body></html>''';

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
  LegadoEngine engineFor(Map<String, dynamic> rules) {
    return LegadoEngine(
      BookSource(<String, dynamic>{
        'bookSourceUrl': 'http://fixture.test',
        'bookSourceName': '网页测试源',
        ...rules,
      }),
    );
  }

  group('Default rules', () {
    final engine = engineFor(const {});
    String s(String rule, [dynamic result = searchHtml]) =>
        engine.evalString(rule, result: result);

    test('class/tag/id/text selectors with @text/@href/@src', () {
      expect(s('class.book.0@class.title@text'), '剑来');
      expect(s('class.book.1@class.title@href'), '/book/2');
      expect(s('class.book.0@class.cover@src'), '/c1.jpg');
      expect(s('tag.h1@text', bookHtml), '剑来');
      expect(s('id.info@class.toc@href', bookHtml), '/toc/1');
      expect(s('text.查看目录@href', bookHtml), '/toc/1');
    });

    test('indexes: bracket, negative, range, exclude', () {
      expect(s('class.book[-1]@class.title@text'), '雪中悍刀行');
      expect(
        engine.evalList('class.book[0:1]@class.title@text', result: searchHtml),
        ['剑来', '雪中悍刀行'],
      );
      expect(
        engine.evalList('class.book[0:2]@class.title@text', result: searchHtml),
        ['剑来', '雪中悍刀行'],
      );
      expect(s('class.book[!0]@class.title@text'), '雪中悍刀行');
      expect(s('class.chapters@children.1@tag.a@text', tocHtml), '第二章 压岁钱');
      expect(s('class.chapters@children[-1]@tag.a@href', tocHtml), '/read/13');
    });

    test('value kinds: html/all/ownText/textNodes/attribute', () {
      expect(s('id.content@html', chapterHtml), contains('<p>少年提剑。</p>'));
      expect(s('id.content@all', chapterHtml), contains('id="content"'));
      expect(s('id.content@text', chapterHtml), '少年提剑。 走出泥瓶巷。 广告勿扰');
      expect(s('class.book.0@class.title@data-x'), '');
      const own = '<div class="x">直接文字<span>子文字</span>尾巴</div>';
      expect(s('class.x@ownText', own), '直接文字尾巴');
      expect(s('class.x@textNodes', own), '直接文字\n尾巴');
    });

    test('selector-only rule returns elements for list fields', () {
      final items = engine.evalList('class.book', result: searchHtml);
      expect(items, hasLength(2));
      expect(engine.evalString('class.title@text', result: items.first), '剑来');
      expect(engine.evalString('href', result: items.first), '');
      final link = engine
          .evalList('class.book.0@tag.a', result: searchHtml)
          .single;
      expect(engine.evalString('href', result: link), '/book/1');
      expect(engine.evalString('text', result: link), '剑来');
    });
  });

  group('@css: rules', () {
    final engine = engineFor(const {});
    String s(String rule, [dynamic result = searchHtml]) =>
        engine.evalString(rule, result: result);

    test('selector + value, combinators, attribute selectors', () {
      expect(s('@css:.book .title@text'), '剑来\n雪中悍刀行');
      expect(s('@css:.book > a[href="/book/2"]@text'), '雪中悍刀行');
      expect(s('@css:#info h1@text', bookHtml), '剑来');
      expect(s('@css:img.cover@src'), '/c1.jpg\n/c2.jpg');
    });

    test('Jsoup pseudos :eq/:contains/:has', () {
      expect(s('@css:.book:eq(1) .title@text'), '雪中悍刀行');
      expect(s('@css:.book:contains(江湖) .title@text'), '雪中悍刀行');
      expect(
        engine.evalList('@css:.book:has(img.cover)', result: searchHtml),
        hasLength(2),
      );
    });
  });

  group('@xpath: rules', () {
    final engine = engineFor(const {});
    String s(String rule, [dynamic result = searchHtml]) =>
        engine.evalString(rule, result: result);

    test('descendant, predicates, @attr and text()', () {
      expect(
        s("@xpath://div[@class='book'][1]//a[@class='title']/text()"),
        '剑来',
      );
      expect(s("//a[contains(@href,'/book/2')]/@href"), '/book/2');
      expect(s("//span[@class='kind']/text()"), '玄幻\n武侠');
      expect(s("//div[@id='info']//h1/text()", bookHtml), '剑来');
      expect(s("//li[last()]/a/text()", tocHtml), '第三章 泥瓶巷');
      expect(s("//li[position()=2]/a/@href", tocHtml), '/read/12');
      expect(s("//a[contains(text(),'目录')]/@href", bookHtml), '/toc/1');
    });

    test('union and grouped index', () {
      expect(s('//h1/text()|//a[@class="toc"]/@href', bookHtml), '剑来\n/toc/1');
      expect(s('(//li/a)[2]/text()', tocHtml), '第二章 压岁钱');
      expect(
        engine.evalList('//ul[@class="chapters"]/li', result: tocHtml),
        hasLength(3),
      );
    });
  });

  group('regex and connectors', () {
    final engine = engineFor(const {});
    String s(String rule, [dynamic result = searchHtml]) =>
        engine.evalString(rule, result: result);

    test('evaluateAll legacy regex shape (engine uses regexMatches)', () {
      expect(
        engine.evalList(
          r':href="(/book/\d+)"[^>]*>([^<]+)</a>',
          result: searchHtml,
        ),
        ['/book/1剑来', '/book/2雪中悍刀行'],
      );
      expect(s(r':<h1>([^<]+)</h1>', bookHtml), '剑来');
    });

    test('&& keeps items/newline text, || falls back, %% interleaves', () {
      expect(
        s('class.book.0@class.title@text&&class.book.0@class.author@text'),
        '剑来\n烽火戏诸侯',
      );
      expect(s('class.nope@text||class.book.0@class.title@text'), '剑来');
      expect(
        engine.evalList(
          'class.book@class.title@text%%class.book@class.kind@text',
          result: searchHtml,
        ),
        ['剑来', '玄幻', '雪中悍刀行', '武侠'],
      );
      expect(
        engine.evalList('class.book.0&&class.book.1', result: searchHtml),
        hasLength(2),
      );
    });

    test('## replace suffix and template rule embedding', () {
      expect(s(r'class.book.0@class.author@text##烽火##火火'), '火火戏诸侯');
      expect(s('{{@@class.book.1@class.title@text}}'), '雪中悍刀行');
      expect(s('{{@css:.book:eq(0) .kind@text}}'), '玄幻');
    });

    // QuickJS native library is absent in the cloud test environment
    // (pre-existing); the @js:/<js> chain is verified on device.
    test('@js: chain after selector rule', () {
      expect(s("class.book.0@class.title@text@js:result + '!'"), '剑来!');
      expect(
        s(
          "@css:#content@text<js>result.replace('广告勿扰','').trim()</js>",
          chapterHtml,
        ),
        '少年提剑。\n走出泥瓶巷。',
      );
    }, skip: 'QuickJS native library unavailable in cloud tests');
  });

  group('end to end web source', () {
    late HttpServer server;
    late int port;
    late SourceNetworkGuard originalGuard;
    const fixtureHost = 'fixture.test';

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server.port;
      originalGuard = SourceHttp.networkGuard;
      SourceHttp.cookieJar.clear();
      SourceHttp.networkGuard = SourceNetworkGuard(
        resolver: (host) async => <InternetAddress>[
          InternetAddress('93.184.216.34'),
        ],
        connector: (address, port) async =>
            Socket.startConnect(InternetAddress.loopbackIPv4, port),
      );
      server.listen((request) async {
        final path = request.uri.path;
        request.response.headers.contentType = ContentType.html;
        final body = switch (path) {
          '/search' => searchHtml,
          '/book/1' => bookHtml,
          '/toc/1' => tocHtml,
          '/read/11' => chapterHtml,
          _ => '<html><body></body></html>',
        };
        request.response.write(body);
        await request.response.close();
      });
    });

    tearDown(() async {
      SourceHttp.cookieJar.clear();
      SourceHttp.networkGuard = originalGuard;
      await server.close(force: true);
    });

    test('search -> info -> toc -> content with mixed rule kinds', () async {
      final engine = LegadoEngine(
        BookSource(<String, dynamic>{
          'bookSourceUrl': 'http://$fixtureHost:$port',
          'bookSourceName': '网页源',
          'searchUrl': '/search?q={{key}}',
          'ruleSearch': {
            'bookList': 'class.book',
            'name': 'class.title@text',
            'author': '@css:.author@text',
            'coverUrl': 'class.cover@src',
            'intro': 'class.intro@text',
            'kind': 'class.kind@text',
            'bookUrl': 'class.title@href',
          },
          'ruleBookInfo': {
            'init': 'id.info',
            'name': 'tag.h1@text',
            'author': r'class.author@text##作者：##',
            'coverUrl': '@xpath://img[@id="cover"]/@src',
            'intro': 'class.intro@text',
            'tocUrl': 'class.toc@href',
          },
          'ruleToc': {
            'chapterList': '@xpath://ul[@class="chapters"]/li',
            'chapterName': 'tag.a@text',
            'chapterUrl': 'tag.a@href',
            'updateTime': 'class.time@text',
          },
          'ruleContent': {
            'content': 'id.content@html',
            'replaceRegex': r'##<p>广告勿扰</p>##',
          },
        }),
      );

      final books = await engine.search('剑');
      expect(books, hasLength(2));
      expect(books.first.title, '剑来');
      expect(books.first.author, '烽火戏诸侯');
      expect(books.first.coverUrl, 'http://$fixtureHost:$port/c1.jpg');
      expect(books.first.bookUrl, 'http://$fixtureHost:$port/book/1');

      final info = await engine.bookInfo(books.first.bookUrl);
      expect(info.name, '剑来');
      expect(info.author, '烽火戏诸侯');
      expect(info.coverUrl, 'http://$fixtureHost:$port/big1.jpg');
      expect(info.intro, '第一段简介。 第二段简介。');
      expect(info.tocUrl, 'http://$fixtureHost:$port/toc/1');

      final chapters = await engine.chapters(info);
      expect(chapters.map((c) => c.title), ['第一章 惊蛰', '第二章 压岁钱', '第三章 泥瓶巷']);
      expect(chapters.first.updateTime, '2026-01-01');
      expect(chapters.first.locator, 'http://$fixtureHost:$port/read/11');

      final html = await engine.chapterContent(chapters.first.locator);
      expect(html, contains('少年提剑。'));
      expect(html, isNot(contains('广告勿扰')));
      engine.dispose();
    });

    test('regex bookList items feed regex field rules', () async {
      final engine = LegadoEngine(
        BookSource(<String, dynamic>{
          'bookSourceUrl': 'http://$fixtureHost:$port',
          'bookSourceName': '正则源',
          'searchUrl': '/search?q={{key}}',
          'ruleSearch': {
            'bookList': r':<div class="book">(.*?)</div>',
            'name': r':class="title"[^>]*>([^<]+)</a>',
            'bookUrl': r':href="([^"]+)"',
          },
        }),
      );
      final books = await engine.search('剑');
      expect(books.map((b) => b.title), ['剑来', '雪中悍刀行']);
      expect(books.last.bookUrl, 'http://$fixtureHost:$port/book/2');
      engine.dispose();
    });
  });

  group('rule protocol compatibility', () {
    const listHtml =
        '<ul><li>A</li><li>B</li><li>C</li><li>D</li><li>E</li></ul>';

    test('mode detection follows Legado precedence and defaults to Jsoup', () {
      expect(
        LegadoRuleParser.detectRuleMode('/html/body/h1/text()'),
        LegadoRuleMode.xpath,
      );
      expect(
        LegadoRuleParser.detectRuleMode('//h1/text()'),
        LegadoRuleMode.xpath,
      );
      expect(
        LegadoRuleParser.detectRuleMode('@xpath://h1'),
        LegadoRuleMode.xpath,
      );
      expect(
        LegadoRuleParser.detectRuleMode('@css:.book > a@href'),
        LegadoRuleMode.jsoup,
      );
      expect(
        LegadoRuleParser.detectRuleMode('div.book > a@href'),
        LegadoRuleMode.jsoup,
      );
      expect(LegadoRuleParser.detectRuleMode('h1'), LegadoRuleMode.jsoup);
      expect(LegadoRuleParser.detectRuleMode(r':(\d+)'), LegadoRuleMode.regex);
      expect(
        LegadoRuleParser.detectRuleMode(r'$.store.book[*].title'),
        LegadoRuleMode.jsonPath,
      );
      expect(
        LegadoRuleParser.detectRuleMode(
          'store.book[0]',
          content: '{"store":{}}',
        ),
        LegadoRuleMode.jsonPath,
      );
    });

    test('closed ranges, lists, steps, negative steps and exclusion', () {
      expect(LegadoRuleParser.evaluateAll('li[0:2]@text', listHtml), [
        'A',
        'B',
        'C',
      ]);
      expect(LegadoRuleParser.evaluateAll('li[1,4]@text', listHtml), [
        'B',
        'E',
      ]);
      expect(LegadoRuleParser.evaluateAll('li[0:4:2]@text', listHtml), [
        'A',
        'C',
        'E',
      ]);
      expect(LegadoRuleParser.evaluateAll('li[!0:1]@text', listHtml), [
        'C',
        'D',
        'E',
      ]);
      expect(LegadoRuleParser.evaluateAll('li[-1:0]@text', listHtml), [
        'E',
        'D',
        'C',
        'B',
        'A',
      ]);
      // Kotlin's negative interval step is stepX + len, not Python's step.
      expect(LegadoRuleParser.evaluateAll('li[-1:0:-1]@text', listHtml), [
        'E',
        'A',
      ]);
      expect(
        LegadoRuleParser.evaluateAll(
          'class.book[0:1]@class.title@text',
          searchHtml,
        ),
        ['剑来', '雪中悍刀行'],
      );
    });

    test('Jsoup-compatible text, outer HTML and attribute values', () {
      const article =
          '<div id="article"><p>Hello <b>world</b>!</p><script>bad()</script><style>.x{}</style></div>';
      expect(LegadoRuleParser.evaluateAll('id.article@text', article), [
        'Hello world!',
      ]);
      expect(LegadoRuleParser.evaluateAll('id.article@html', article), [
        '<div id="article"><p>Hello <b>world</b>!</p></div>',
      ]);

      const own =
          '<div id="x"><div class="x">直接文字<span>子文字</span>尾巴</div></div>';
      expect(LegadoRuleParser.evaluateAll('class.x@ownText', own), ['直接文字尾巴']);
      expect(LegadoRuleParser.evaluateAll('class.x@text', own), ['直接文字子文字尾巴']);
      expect(LegadoRuleParser.evaluateAll('class.x@textNodes', own), [
        '直接文字',
        '尾巴',
      ]);
      expect(LegadoRuleParser.evaluateAll('class.x@html', own), [
        '<div class="x">直接文字<span>子文字</span>尾巴</div>',
      ]);

      const links =
          '<div id="links"><a href="/a">A</a><a href="">blank</a><a href="/a">dup</a><a>none</a><a href="/b">B</a></div>';
      expect(LegadoRuleParser.evaluateAll('#links a@href', links), [
        '/a',
        '/b',
      ]);
      expect(LegadoRuleParser.evaluateAll('a@href', links), ['/a', '/b']);
    });

    test('Jsoup index pseudos and case-insensitive contains', () {
      const markup =
          '<div id="x"><p>Hello <b>world</b>!</p><p class="a">a<span> b </span> c</p>'
          '<div class="p"><p>p1</p><p>p2</p><p>p3</p></div>'
          '<div class="c">Alpha</div><div class="c">beta alpha</div></div>';
      expect(
        LegadoRuleParser.evaluateAll('@css:p:contains(b c)@text', markup),
        ['a b c'],
      );
      expect(
        LegadoRuleParser.evaluateAll('@css:div.p > p:eq(1)@text', markup),
        ['p2'],
      );
      expect(
        LegadoRuleParser.evaluateAll('@css:div.p > p:lt(2)@text', markup),
        ['p1', 'p2'],
      );
      expect(
        LegadoRuleParser.evaluateAll('@css:div.p > p:gt(0)@text', markup),
        ['p2', 'p3'],
      );
      expect(
        LegadoRuleParser.evaluateAll('@css:div.c:contains(alpha)@text', markup),
        ['Alpha', 'beta alpha'],
      );
      expect(
        LegadoRuleParser.evaluateAll('@css:div.c:matches(^Alpha)@text', markup),
        ['Alpha'],
      );
    });

    test('regex matches keep the full match and every capture group', () {
      expect(
        LegadoRuleParser.regexMatches(
          r':<h1>([^<]+)</h1>',
          '<h1>剑来</h1><h1>雪中</h1>',
        ),
        [
          ['<h1>剑来</h1>', '剑来'],
          ['<h1>雪中</h1>', '雪中'],
        ],
      );
      expect(LegadoRuleParser.regexMatches(r':(\w+)=(\d+)', 'abc=12 xyz=34'), [
        ['abc=12', 'abc', '12'],
        ['xyz=34', 'xyz', '34'],
      ]);
      // Earlier stages concatenate the FULL matches; only the final stage
      // exposes capture groups.
      expect(
        LegadoRuleParser.regexMatches(r':a=(\d+);&&(\d+)', 'a=12; a=34;'),
        [
          ['12', '12'],
          ['34', '34'],
        ],
      );
    });

    test(r'replacement expands $n and ### applies only the first match', () {
      expect(
        LegadoRuleParser.applyReplacement('abc123', r'##([a-z]+)(\d+)##$2-$1'),
        '123-abc',
      );
      expect(
        LegadoRuleParser.applyReplacement('a1 b2', r'##([a-z])(\d)##$2$1###'),
        '1a',
      );
      expect(
        LegadoRuleParser.applyReplacement('no match', r'##\d+##X'),
        'no match',
      );
      expect(LegadoRuleParser.applyReplacement('a[b', r'##[##X'), 'aXb');
    });

    test('JSONPath wildcard, slices, recursive descent and filters', () {
      final data = jsonDecode(
        '{"store":{"book":['
        '{"title":"A","price":5,"author":"甲"},'
        '{"title":"B","price":9,"author":"乙"},'
        '{"title":"C","price":15,"author":"丙"}]}}',
      );
      expect(LegadoRuleParser.jsonPathAll(data, r'$.store.book[*].title'), [
        'A',
        'B',
        'C',
      ]);
      expect(
        LegadoRuleParser.jsonPathString(data, r'$.store.book[*].title'),
        'A\nB\nC',
      );
      expect(LegadoRuleParser.jsonPathAll(data, r'$.store.book[-1].title'), [
        'C',
      ]);
      expect(LegadoRuleParser.jsonPathAll(data, r'$.store.book[1:3].title'), [
        'B',
        'C',
      ]);
      expect(LegadoRuleParser.jsonPathAll(data, r'$.store.book[-2:].title'), [
        'B',
        'C',
      ]);
      expect(LegadoRuleParser.jsonPathAll(data, r'$..title'), ['A', 'B', 'C']);
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r'$.store.book[?(@.price < 10)].title',
        ),
        ['A', 'B'],
      );
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r'$.store.book[?(@.price > 5 && @.price < 15)].title',
        ),
        ['B'],
      );
      expect(
        LegadoRuleParser.jsonPathAll(
          data,
          r'$.store.book[?(@.title =~ /^[AB]$/)].title',
        ),
        ['A', 'B'],
      );
    });

    test('connector splitting and folding preserve list semantics', () {
      final first = LegadoRuleParser.splitConnectors('a && b || c')!;
      final second = LegadoRuleParser.splitConnectors('a||b&&c')!;
      expect(first.$1, '&&');
      expect(first.$2, ['a', 'b', 'c']);
      expect(second.$1, '||');
      expect(second.$2, ['a', 'b', 'c']);
      expect(LegadoRuleParser.splitConnectors('a[?(@.x == "&&")]'), isNull);
      expect(
        LegadoRuleParser.combineConnectors('||', [null, '', [], ' ']),
        ' ',
      );
      expect(
        LegadoRuleParser.combineConnectors('&&', [
          ['剑来', '雪中'],
          '烽火戏诸侯',
        ]),
        ['剑来', '雪中', '烽火戏诸侯'],
      );
      expect(
        LegadoRuleParser.combineConnectors('%%', [
          ['剑来', '雪中'],
          ['玄幻', '武侠'],
          ['甲'],
        ]),
        ['剑来', '玄幻', '甲', '雪中', '武侠'],
      );
      expect(
        LegadoRuleParser.combineConnectors('%%', [
          [],
          ['甲'],
        ]),
        ['甲'],
      );
    });
  });

  test('connectors inside JS scripts are not rule connectors', () {
    // 连尚读书 chapterList shape: top-level `||` inside <js> used to
    // split the script in evalList and silently yield an empty TOC.
    const chapterList =
        r'''<js>var d=JSON.parse(result).data;var titles=d.titles||[];var items=d.items||[];JSON.stringify(items);</js>$[*]''';
    expect(LegadoRuleParser.splitConnectors(chapterList), isNull);
    // A connector after the script still splits.
    final after = LegadoRuleParser.splitConnectors(
      '$chapterList||\$.fallback',
    )!;
    expect(after.$1, '||');
    expect(after.$2, [chapterList, r'$.fallback']);
    // @js: consumes the rest of the rule.
    expect(
      LegadoRuleParser.splitConnectors(r'@js:var a=result.x||[];a&&a.length'),
      isNull,
    );
    final before = LegadoRuleParser.splitConnectors(
      r'$.items||@js:result.x||[]',
    )!;
    expect(before.$1, '||');
    expect(before.$2, [r'$.items', r'@js:result.x||[]']);
    // && / %% inside a script are likewise opaque.
    expect(
      LegadoRuleParser.splitConnectors(r'<js>var a=x&&y;var b=p%%q;a;</js>'),
      isNull,
    );
  });

  test('evalList runs a <js> chapterList containing top-level ||', () {
    final engine = engineFor(const {});
    final body = jsonEncode({
      'data': {
        'titles': ['name', 'chapter_id'],
        'items': [
          ['第一章', '11'],
          ['第二章', '12'],
        ],
      },
    });
    const rule =
        r'''<js>var d=JSON.parse(result).data;var titles=d.titles||[];var items=d.items||[];var list=[];for(var i=0;i<items.length;i++){var o={};for(var j=0;j<titles.length;j++){o[titles[j]]=items[i][j];}list.push(o);}JSON.stringify(list);</js>$[*]''';
    final list = engine.evalList(rule, result: body);
    expect(list, hasLength(2));
    expect((list.first as Map)['name'], '第一章');
  }, skip: _quickJsSkip());

  test('json rules do not regress', () {
    final engine = engineFor(const {});
    final data = jsonDecode('{"items":[{"name":"甲"},{"name":"乙"}]}');
    expect(engine.evalList(r'$.items[*]', result: data), hasLength(2));
    expect(engine.evalString(r'@json:$.items[1].name', result: data), '乙');
    expect(engine.evalString('未知', result: data), '未知');
  });
}
