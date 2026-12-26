import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/source_http.dart';

/// Real-sample regression: 愛下電子書 (legado_ixdzs.json) against a fixture
/// server reproducing its HTML shapes: `@css:` search list, `{{page}}`
/// explore links, detail fields, the `__cn_v` loginCheckJs cookie +
/// `java.getStrResponse()` refetch, the `<js>` toc chapterList that
/// `java.ajax`s a POST form, and `class.page-content@tag.section@html`.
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

const _listHtml = '''
<html><body>
<ul class="u-list">
  <li class="burl">
    <div class="l-img"><img src="/cover/1.jpg"></div>
    <div class="bname"><a href="/read/101/">劍來</a></div>
    <div class="bauthor"><a href="/author/1">烽火戲諸侯</a></div>
    <div class="l-p2">簡介一</div>
    <div class="lz">玄幻</div>
    <div class="l-chapter">最新：第一章</div>
    <div class="size">100萬字</div>
  </li>
  <li class="burl">
    <div class="l-img"><img src="/cover/2.jpg"></div>
    <div class="bname"><a href="/read/102/">雪中悍刀行</a></div>
    <div class="bauthor"><a href="/author/1">烽火戲諸侯</a></div>
    <div class="l-p2">簡介二</div>
    <div class="lz">武俠</div>
    <div class="l-chapter">最新：第九章</div>
    <div class="size">200萬字</div>
  </li>
</ul>
</body></html>''';

const _infoHtml = '''
<html><body>
<div class="n-img"><img src="/cover/big1.jpg"></div>
<h1>劍來</h1>
<div class="bauthor">烽火戲諸侯</div>
<div class="nsort">玄幻</div>
<div class="nsize">100萬字</div>
<p>最新：<a href="/read/202/3.html">第三章</a></p>
<div id="intro">大千世界，無奇不有。</div>
</body></html>''';

const _challengeHtml =
    '<html><body><script>var __cn_v=(46656).toString(36)'
    '+"_"+(1296).toString(36);</script></body></html>';

const _contentHtml = '''
<html><body>
<div class="page-content"><section><p>少年提劍。</p><p>走出泥瓶巷。</p></section></div>
</body></html>''';

void main() {
  const host = 'ixdzs.test';
  late HttpServer server;
  late int port;
  late SourceNetworkGuard originalGuard;
  final requests = <String>[];
  final tocPosts = <String>[];
  var staleCookieMode = false;

  String base() => 'http://$host:$port';

  Map<String, dynamic> izSourceMap() {
    final raw = File('test/fixtures/legado_ixdzs.json').readAsStringSync();
    var text = raw.replaceAll('https://ixdzs.tw', base());
    final map = Map<String, dynamic>.from(
      (jsonDecode(text) as List).first as Map,
    );
    return map;
  }

  setUp(() async {
    requests.clear();
    tocPosts.clear();
    staleCookieMode = false;
    SourceHttp.cookieJar.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = server.port;
    originalGuard = SourceHttp.networkGuard;
    SourceHttp.networkGuard = SourceNetworkGuard(
      resolver: (h) async => <InternetAddress>[
        InternetAddress('93.184.216.34'),
      ],
      connector: (address, targetPort) async =>
          Socket.startConnect(InternetAddress.loopbackIPv4, targetPort),
    );
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      final path = request.uri.path;
      requests.add('${request.method} $path');
      request.response.headers.contentType = ContentType.html;
      if (path == '/novel/html' || path == '/novel/html/') {
        tocPosts.add(body);
        request.response.write(
          body.contains('bid=202')
              ? '<a href="/read/202/1.html">第一章</a>'
                    '<a href="/read/202/2.html">第二章</a>'
                    '<a href="/read/202/3.html">第三章</a>'
              : '<html><body></body></html>',
        );
      } else if (path == '/read/202/') {
        final cookie = request.headers.value('cookie') ?? '';
        if (staleCookieMode && cookie.contains('__cn_v=stale')) {
          request.response.statusCode = 403;
          request.response.write('<html><title>403 Forbidden</title></html>');
        } else {
          request.response.write(
            cookie.contains('__cn_v=') ? _infoHtml : _challengeHtml,
          );
        }
      } else if (path == '/read/202/1.html') {
        request.response.write(_contentHtml);
      } else if (path == '/bsearch' || path.startsWith('/hot')) {
        request.response.write(_listHtml);
      } else {
        request.response.write('<html><body></body></html>');
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    SourceHttp.cookieJar.clear();
    SourceHttp.networkGuard = originalGuard;
    await server.close(force: true);
  });

  test('愛下電子書: search list fields', () async {
    final engine = LegadoEngine(BookSource(izSourceMap()));
    addTearDown(engine.dispose);
    final books = await engine.search('劍來', page: 1);
    expect(books.map((b) => b.title), ['劍來', '雪中悍刀行']);
    expect(books.first.author, '烽火戲諸侯');
    expect(books.first.coverUrl, '${base()}/cover/1.jpg');
    expect(books.first.bookUrl, '${base()}/read/101/');
    expect(books.first.kind, '玄幻');
    expect(books.first.lastChapter, contains('第一章'));
    expect(requests.first, contains('/bsearch'));
  }, skip: _quickJsSkip());

  test('愛下電子書: explore categories + list', () async {
    final engine = LegadoEngine(BookSource(izSourceMap()));
    addTearDown(engine.dispose);
    final cats = await engine.exploreCategories();
    expect(cats.map((c) => c.title), contains('熱門總榜'));
    final hot = cats.firstWhere((c) => c.title == '熱門總榜');
    final list = await engine.exploreList(hot, 1);
    expect(list.map((b) => b.title), ['劍來', '雪中悍刀行']);
  }, skip: _quickJsSkip());

  test(
    '愛下電子書: __cn_v challenge -> cookie refetch -> detail -> toc -> content',
    () async {
      final engine = LegadoEngine(BookSource(izSourceMap()));
      addTearDown(engine.dispose);

      final info = await engine.bookInfo('${base()}/read/202/');
      expect(info.name, '劍來');
      expect(info.author, '烽火戲諸侯');
      expect(info.coverUrl, '${base()}/cover/big1.jpg');
      expect(info.kind, '玄幻');
      expect(info.intro, '大千世界，無奇不有。');
      expect(info.lastChapter, '第三章');
      expect(
        SourceHttp.cookieJar.headerFor(Uri.parse('${base()}/')),
        contains('__cn_v=1000_100'),
      );

      final chapters = await engine.chapters(info);
      expect(chapters.map((c) => c.title).toList(), [
        '第一章',
        '第二章',
        '第三章',
      ], reason: '${requests.join('\n')}\nposts=${tocPosts.join('|')}');
      expect(chapters.first.locator, '${base()}/read/202/1.html');
      expect(tocPosts.single, contains('bid=202'));

      final html = await engine.chapterContent(chapters.first.locator);
      expect(html, contains('少年提劍。'));
      expect(html, contains('走出泥瓶巷。'));
    },
    skip: _quickJsSkip(),
  );

  test(
    'stale __cn_v cookie is dropped and re-challenged automatically',
    () async {
      staleCookieMode = true;
      SourceHttp.cookieJar.store(Uri.parse('${base()}/read/202/'), <String>[
        '__cn_v=stale; Path=/',
      ]);
      final engine = LegadoEngine(BookSource(izSourceMap()));
      addTearDown(engine.dispose);

      final info = await engine.bookInfo('${base()}/read/202/');
      expect(info.name, '劍來');
      expect(
        SourceHttp.cookieJar.headerFor(Uri.parse('${base()}/')),
        contains('__cn_v=1000_100'),
      );
      expect(
        requests.where((r) => r == 'GET /read/202/').length,
        greaterThanOrEqualTo(3),
        reason: 'stale 403 -> cleared retry -> challenge -> cookie refetch',
      );
    },
    skip: _quickJsSkip(),
  );
}
