import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/source_http.dart';

/// Null when QuickJS can actually evaluate here; otherwise the
/// skip reason. Probing beats platform checks: the cloud VM has
/// no libquickjs_c_bridge_plugin.so, devices/Windows do.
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

/// Real-sample regression: 愛下電子書 (https://ixdzs.tw) rule shapes
/// against an HTML fixture matching that site's structure,
/// including the ruleToc chapterList via JS java.ajax POST and the
/// loginCheckJs __cn_v cookie verification flow. The JS-dependent
/// tests skip where the QuickJS native bridge is unavailable
/// (cloud CI); they run on device/Windows.
const listHtml = '''
<html><body>
<ul class="u-list">
  <li class="burl">
    <div class="l-img"><img src="/cover/1.jpg"></div>
    <div class="bname"><a href="/read/101/">劍來</a></div>
    <div class="bauthor"><a href="/author/1">烽火戲諸侯</a></div>
  </li>
  <li class="burl">
    <div class="l-img"><img src="/cover/2.jpg"></div>
    <div class="bname"><a href="/read/102/">雪中悍刀行</a></div>
    <div class="bauthor"><a href="/author/1">烽火戲諸侯</a></div>
  </li>
</ul>
</body></html>''';

const infoHtml = '''
<html><body>
<h1>劍來</h1>
<div class="n-img"><img src="/cover/big1.jpg"></div>
<div class="bauthor">烽火戲諸侯</div>
<div class="bauthor">玄幻</div>
<div id="intro">大千世界，無奇不有。</div>
</body></html>''';

const contentHtml = '''
<html><body>
<div class="page-content"><section><p>少年提劍。</p><p>走出泥瓶巷。</p></section></div>
</body></html>''';

void main() {
  late HttpServer server;
  late int port;
  late SourceNetworkGuard originalGuard;
  const host = 'ixdzs.fixture.test';

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = server.port;
    originalGuard = SourceHttp.networkGuard;
    SourceHttp.cookieJar.clear();
    SourceHttp.networkGuard = SourceNetworkGuard(
      resolver: (h) async => <InternetAddress>[
        InternetAddress('93.184.216.34'),
      ],
      connector: (address, p) async =>
          Socket.startConnect(InternetAddress.loopbackIPv4, p),
    );
    server.listen((request) async {
      request.response.headers.contentType = ContentType.html;
      final path = request.uri.path;
      if (path == '/novel/html/') {
        // ruleToc chapterList POSTs bid=<id> here via java.ajax.
        final body = await utf8.decoder.bind(request).join();
        request.response.write(
          body.contains('bid=101')
              ? '<a href="/read/101/1.html">第一章</a>'
                    '<a href="/read/101/2.html">第二章</a>'
              : '<html><body>bad bid</body></html>',
        );
      } else if (path == '/read/202/') {
        // __cn_v verification: check page until the cookie the
        // loginCheckJs computes from the toString(36) seed arrives.
        final cookie = request.headers.value('cookie') ?? '';
        request.response.write(
          cookie.contains('__cn_v=')
              ? infoHtml
              : '<html><body><script>var __cn_v=(46656).toString(36)'
                    '+"_"+(1296).toString(36);</script></body></html>',
        );
      } else {
        request.response.write(switch (path) {
          '/search' || '/sort/1' => listHtml,
          '/read/101/' => infoHtml,
          '/read/101/1.html' => contentHtml,
          _ => '<html><body></body></html>',
        });
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    SourceHttp.cookieJar.clear();
    SourceHttp.networkGuard = originalGuard;
    await server.close(force: true);
  });

  LegadoEngine engine() => LegadoEngine(
    BookSource(<String, dynamic>{
      'bookSourceUrl': 'http://$host:$port',
      'bookSourceName': '愛下電子書',
      'searchUrl': '/search?q={{key}}',
      'exploreUrl': jsonEncode([
        {'title': '玄幻', 'url': '/sort/1'},
        {'title': '武俠', 'url': '/sort/2'},
      ]),
      'loginCheckJs': '/* __cn_v cookie check */',
      'ruleSearch': {
        'bookList': '@css:ul.u-list li.burl',
        'name': 'class.bname@tag.a@text',
        'author': 'class.bauthor@tag.a@text',
        'coverUrl': 'class.l-img@tag.img@src',
        'bookUrl': 'class.bname@tag.a@href',
      },
      'ruleExplore': {
        'bookList': '@css:ul.u-list li.burl',
        'name': 'class.bname@tag.a@text',
        'author': 'class.bauthor@tag.a@text',
        'coverUrl': 'class.l-img@tag.img@src',
        'bookUrl': 'class.bname@tag.a@href',
      },
      'ruleBookInfo': {
        'name': 'tag.h1@text',
        'author': 'class.bauthor.0@text',
        'coverUrl': 'class.n-img@tag.img@src',
        'intro': 'id.intro@text',
      },
      'ruleToc': {
        'chapterList': '<js>java.ajax("POST")</js>',
        'chapterName': 'tag.a@text',
        'chapterUrl': 'tag.a@href',
      },
      'ruleContent': {'content': 'class.page-content@tag.section@html'},
    }),
  );

  test('search parses @css list + Default field rules', () async {
    final e = engine();
    final books = await e.search('劍');
    expect(books.map((b) => b.title), ['劍來', '雪中悍刀行']);
    expect(books.first.author, '烽火戲諸侯');
    expect(books.first.coverUrl, 'http://$host:$port/cover/1.jpg');
    expect(books.first.bookUrl, 'http://$host:$port/read/101/');
    e.dispose();
  });

  test('explore JSON-array categories (no select) + list parse', () async {
    final e = engine();
    final cats = await e.exploreCategories();
    expect(cats.map((c) => c.title), ['玄幻', '武俠']);
    expect(cats.every((c) => c.type != 'select'), isTrue);
    final books = await e.exploreList(cats.first, 1);
    expect(books, hasLength(2));
    expect(books.last.title, '雪中悍刀行');
    e.dispose();
  });

  test('bookInfo + content parse', () async {
    final e = engine();
    final info = await e.bookInfo('http://$host:$port/read/101/');
    expect(info.name, '劍來');
    expect(info.author, '烽火戲諸侯');
    expect(info.coverUrl, 'http://$host:$port/cover/big1.jpg');
    expect(info.intro, '大千世界，無奇不有。');
    final html = await e.chapterContent('http://$host:$port/read/101/1.html');
    expect(html, contains('少年提劍。'));
    e.dispose();
  });

  test('toc via java.ajax POST (sample chapterList rule)', () async {
    final e = LegadoEngine(
      BookSource(<String, dynamic>{
        'bookSourceUrl': 'http://$host:$port',
        'bookSourceName': '愛下電子書',
        'ruleToc': {
          'chapterList':
              '<js>(function(){'
              'var base=String(baseUrl||\'\');'
              'var m=base.match(/\\/read\\/(\\d+)/);'
              'var bid=m?m[1]:\'\';'
              'if(!bid)return [];'
              'var opt=JSON.stringify({method:\'POST\',body:\'bid=\'+bid,'
              'headers:{\'X-Requested-With\':\'XMLHttpRequest\','
              '\'Referer\':base,'
              '\'Content-Type\':\'application/x-www-form-urlencoded\'}});'
              'var h=java.ajax(\'http://$host:$port/novel/html/,\'+opt);'
              'var s=String(h||\'\');'
              'return s.match(/<a[^>]*href="[^"]+"[^>]*>[^<]*<\\/a>/g)||[];'
              '})()</js>',
          'chapterName': 'tag.a@text',
          'chapterUrl': 'tag.a@href',
        },
      }),
    );
    final chapters = await e.chapters(
      SourceBookInfo(
        bookUrl: 'http://$host:$port/read/101/',
        tocUrl: 'http://$host:$port/read/101/',
        name: '劍來',
      ),
    );
    expect(chapters.map((c) => c.title), ['第一章', '第二章']);
    expect(chapters.first.locator, 'http://$host:$port/read/101/1.html');
    e.dispose();
  }, skip: _quickJsSkip());

  test('loginCheckJs __cn_v: check page -> set cookie -> refetch', () async {
    final e = LegadoEngine(
      BookSource(<String, dynamic>{
        'bookSourceUrl': 'http://$host:$port',
        'bookSourceName': '愛下電子書',
        // The sample's loginCheckJs, verbatim in shape.
        'loginCheckJs':
            '(function(){'
            'try{'
            'var b=String(result.body||\'\');'
            'if(b.length<3000 && b.indexOf(\'__cn_v\')>=0 && '
            'b.indexOf(\'.toString(36)\')>=0){'
            'var m=b.match(/\\((\\d+)\\)\\.toString\\(36\\)\\s*\\+\\s*'
            '"_"\\s*\\+\\s*\\((\\d+)\\)\\.toString\\(36\\)/);'
            'if(m){'
            'var v=(parseInt(m[1],10)).toString(36)+\'_\''
            '+(parseInt(m[2],10)).toString(36);'
            'cookie.setCookie(baseUrl,\'__cn_v=\'+v);'
            'result=java.getStrResponse();'
            '}'
            '}'
            '}catch(e){}'
            'return result;'
            '})()',
        'ruleBookInfo': {
          'name': 'tag.h1@text',
          'author': 'class.bauthor.0@text',
          'intro': 'id.intro@text',
        },
      }),
    );
    final info = await e.bookInfo('http://$host:$port/read/202/');
    expect(info.name, '劍來');
    expect(info.intro, '大千世界，無奇不有。');
    // The cookie loginCheckJs set is in the shared jar now.
    expect(
      SourceHttp.cookieJar.headerFor(Uri.parse('http://$host:$port/')),
      contains('__cn_v=1000_100'),
    );
    e.dispose();
  }, skip: _quickJsSkip());
}
