import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/source_http.dart';

/// Exercises the Legado rule engine against a local HTTP server: URL
/// templates, JS rules, explore select actions, book info init, TOC and
/// chapter content (including the hex/base64 fallback used by 连尚读书).
void main() {
  late HttpServer server;
  late int port;
  late SourceNetworkGuard originalGuard;
  final requests = <String>[];
  const fixtureHost = 'fixture.test';

  Map<String, dynamic> baseSource() => <String, dynamic>{
    'bookSourceUrl': 'http://$fixtureHost:$port',
    'bookSourceName': '本地测试源',
    'bookSourceType': 0,
    'enabled': true,
    'enabledExplore': true,
    'header': <String, String>{'X-Src': 'moli'},
    'searchUrl': '/search?q={{key}}&page={{page}}',
    'exploreUrl': r'''@js:(function(){var g=source.getVariable()||'男频';var c=g==='女频'?'言情':'玄幻';return [{title:'频道',type:'select',chars:['男频','女频'],default:g,action:"(function(){source.setVariable(String(infoMap['频道']));java.refreshExplore();})()"},{title:c,url:'/list?g='+encodeURIComponent(g)+'&offset={{(page-1)*20}}'}];})()''',
    'ruleSearch': <String, dynamic>{
      'bookList': r'''<js>JSON.stringify(JSON.parse(result).items)</js>$[*]''',
      'name': r'$.name',
      'author': r'$.author',
      'bookUrl': '/book/{{\$.id}}',
      'intro': r'$.intro',
      'kind': "@js:result.kind || '未知'",
    },
    'ruleExplore': <String, dynamic>{
      'bookList': r'$.items[*]',
      'name': r'$.name',
      'author': r'$.author',
      'bookUrl': '/book/{{\$.id}}',
    },
    'ruleBookInfo': <String, dynamic>{
      'init': r'''<js>JSON.stringify(JSON.parse(result).data)</js>''',
      'name': r'$.name',
      'author': r'$.author',
      'tocUrl': '/toc/{{\$.id}}',
      'wordCount': r'$.wordCount',
    },
    'ruleToc': <String, dynamic>{
      'chapterList': r'$.chapters[*]',
      'chapterName': r'$.title',
      'chapterUrl': '/read/{{\$.id}}',
    },
    'ruleContent': <String, dynamic>{
      'content': r'$.content',
      'replaceRegex': r'##<p>&nbsp;</p>##',
    },
  };

  Map<String, dynamic> hexSource() {
    final m = baseSource();
    (m['ruleToc'] as Map<String, dynamic>)['chapterUrl'] = '/hread/{{\$.id}}';
    m['ruleContent'] = <String, dynamic>{
      'content': r'''<js>function hexToStr(s){var r=''+s;var t='';for(var i=0;i<r.length;i+=2){t+=String.fromCharCode(parseInt(r.substring(i,i+2),16));}return t;}var b=android.util.Base64.decode(hexToStr(result),0);var o=JSON.parse(__moliUtf8Decode(b));if(o.locked) throw new Error('RSA 解密填充无效');o.content;</js>''',
      'replaceRegex': r'##<p>&nbsp;</p>##',
    };
    return m;
  }

  setUp(() async {
    requests.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = server.port;
    originalGuard = SourceHttp.networkGuard;
    SourceHttp.cookieJar.clear();
    // Keep production SSRF validation active: the guard validates this public
    // fixture address, then the injected connector reaches the local server.
    SourceHttp.networkGuard = SourceNetworkGuard(
      resolver: (host) async => <InternetAddress>[
        InternetAddress('93.184.216.34'),
      ],
      connector: (address, port) async {
        if (address.address != '93.184.216.34') {
          throw StateError('unexpected connector target: $address');
        }
        return Socket.startConnect(InternetAddress.loopbackIPv4, port);
      },
    );
    server.listen((request) async {
      final path = request.uri.path;
      requests.add('${request.method} $path?${request.uri.query}');
      String body = '{}';
      request.response.headers.contentType = ContentType.json;
      if (path == '/search') {
        body = jsonEncode({
          'items': [
            {
              'id': '1',
              'name': '搜索书',
              'author': '甲',
              'intro': '简介一',
              'kind': '玄幻',
            },
          ],
        });
      } else if (path == '/list') {
        body = jsonEncode({
          'items': [
            {'id': '2', 'name': '发现书', 'author': '乙'},
          ],
        });
      } else if (path == '/book/1') {
        body = jsonEncode({
          'code': 0,
          'data': {'id': '1', 'name': '搜索书', 'author': '甲', 'wordCount': 12},
        });
      } else if (path == '/toc/1') {
        body = jsonEncode({
          'chapters': [
            {'id': '11', 'title': '第一章'},
            {'id': '12', 'title': '第二章'},
          ],
        });
      } else if (path == '/read/11') {
        body = jsonEncode({'content': '<p>正文一</p><p>&nbsp;</p><p>正文二</p>'});
      } else if (path == '/hread/11') {
        body = base64Encode(
          utf8.encode(jsonEncode({'content': '<p>十六进制正文</p>'})),
        );
      } else if (path == '/hread/12') {
        body = base64Encode(
          utf8.encode(jsonEncode({'locked': true, 'content': '签名'})),
        );
      } else if (path == '/hread/13') {
        body = base64Encode(
          utf8.encode(jsonEncode({'content': '<p>直接可读</p>'})),
        );
      }
      request.response.write(body);
      await request.response.close();
    });
  });

  tearDown(() async {
    SourceHttp.cookieJar.clear();
    SourceHttp.networkGuard = originalGuard;
    await server.close(force: true);
  });

  test('search uses templates and JS bookList + JSONPath fields', () async {
    final engine = LegadoEngine(BookSource(baseSource()));
    final list = await engine.search('sword');
    expect(list, hasLength(1));
    expect(list.single.title, '搜索书');
    expect(list.single.author, '甲');
    expect(list.single.kind, '玄幻');
    expect(list.single.intro, '简介一');
    expect(list.single.bookUrl, 'http://$fixtureHost:$port/book/1');
    expect(requests.last, 'GET /search?q=sword&page=1');
    engine.dispose();
  });

  test(
    'explore select action refreshes categories and page template',
    () async {
      final box = <String, String>{};
      final engine = LegadoEngine(
        BookSource(baseSource()),
        readVariable: () => box['v'] ?? '',
        writeVariable: (v) => box['v'] = v,
      );
      var cats = await engine.exploreCategories();
      expect(cats, hasLength(2));
      expect(cats.first.isSelect, isTrue);
      expect(cats.first.chars, ['男频', '女频']);
      expect(cats.last.title, '玄幻');
      cats = await engine.selectCategory(cats.first, '女频');
      expect(cats.last.title, '言情');
      final books = await engine.exploreList(cats.last, 2);
      expect(books.single.title, '发现书');
      expect(requests.last, contains('/list?g='));
      expect(requests.last, contains('offset=20'));
      engine.dispose();
    },
  );

  test('plain-text exploreUrl parses title::url lines', () async {
    final source = baseSource()
      ..['exploreUrl'] = '玄幻::/list?c=1\n都市::/list?c=2\n坏行没有分隔符';
    final engine = LegadoEngine(BookSource(source));
    final cats = await engine.exploreCategories();
    expect(cats.map((c) => c.title), <String>['玄幻', '都市']);
    expect(cats.every((c) => !c.isSelect), isTrue);
    engine.dispose();
  });

  test('select action infoMap carries every level value', () async {
    final box = <String, String>{};
    final source = baseSource()
      ..['exploreUrl'] =
          r'''@js:[{title:'频道',type:'select',chars:['男频','女频'],default:'男频',action:"source.setVariable(infoMap['频道']+'/'+infoMap['板块'])"},{title:'板块',type:'select',chars:['分类','榜单'],default:'榜单',action:"source.setVariable(infoMap['频道']+'/'+infoMap['板块'])"},{title:'玄幻',url:'/list'}]''';
    final engine = LegadoEngine(
      BookSource(source),
      readVariable: () => box['v'] ?? '',
      writeVariable: (v) => box['v'] = v,
    );
    final cats = await engine.exploreCategories();
    await engine.selectCategory(
      cats.first,
      '女频',
      selectedValues: const <String, String>{'频道': '女频', '板块': '分类'},
    );
    expect(box['v'], '女频/分类');
    engine.dispose();
  });

  test('bookInfo init -> toc -> content with replaceRegex', () async {
    final engine = LegadoEngine(BookSource(baseSource()));
    final info = await engine.bookInfo('http://$fixtureHost:$port/book/1');
    expect(info.name, '搜索书');
    expect(info.tocUrl, 'http://$fixtureHost:$port/toc/1');
    final chapters = await engine.chapters(info);
    expect(chapters.map((c) => c.title), ['第一章', '第二章']);
    expect(chapters.first.locator, 'http://$fixtureHost:$port/read/11');
    final html = await engine.chapterContent(chapters.first.locator);
    expect(html, '<p>正文一</p><p>正文二</p>');
    engine.dispose();
  });

  test('hex response falls back to hex-encoding the base64 body', () async {
    final engine = LegadoEngine(BookSource(hexSource()));
    final html = await engine.chapterContent(
      'http://$fixtureHost:$port/hread/11',
    );
    expect(html, '<p>十六进制正文</p>');
    engine.dispose();
  });

  test(
    'locked chapter turns the RSA padding failure into a readable message',
    () async {
      final engine = LegadoEngine(BookSource(hexSource()));
      await expectLater(
        engine.chapterContent('http://$fixtureHost:$port/hread/12'),
        throwsA(
          isA<SourceRuleException>().having(
            (e) => e.message,
            'message',
            contains('登录或购买'),
          ),
        ),
      );
      engine.dispose();
    },
  );

  test('RSA Cipher.doFinal joins block bytes before decoding UTF-8', () {
    final js = LegadoJs(
      jsLib: '',
      sourceKey: 'rsa-regression',
      readVariable: () => '',
      writeVariable: (_) {},
    );
    try {
      // Deterministic 1024-bit RSA test key. The first ciphertext has PKCS#1
      // v1.5 type-1 padding and ends in the first byte of '叶' (UTF-8 E5 8F B6);
      // the second ciphertext begins with the remaining two bytes. Each chunk
      // must not be decoded separately. The other ciphertext uses type-2
      // padding and the ordinary multi-byte UTF-8 path.
      const spki =
          'MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQC523PX06x5Z9rNUnK8xl2VM5TWhLeCLlEqzevBdj5c25w+r1gMitF90rTlnOhfsGBB3tsNP7sMrglwrjTiz4PU/IkCkGQLX3qOY5ARES0PG04b/s7/GpvIvXlWDVg/faZBm2k6duzIp8VyiCCV86EokHoNIJgyXx27INS3ASqL5wIDAQAB';
      const first =
          'FImqsHuL5r/auShWrr7MNa9LiX0Fpe45Jnz3RF7QxvNKpiFHlNfp+JNioqtzza+a9KPzzKRFKCp3QUF9E3AyO5QKMXV38p7F/BXQSoGEKzKjL7xY2MKNwuMRJjBCJP/ON+kGxuVXH72InE+/qH4xG1pScy73mMZpLbM/MIkw7YY=';
      const second =
          'UJmzmI93Xyhra/x/TxBXNqpAGLNaYzZUDJBqcE+2ZgrXJKJL34ym87TFcAygeIvmp02wreiG/VTi6TGE7cp+qEa50qAopQYhRI6HSyl49e081yWg2lwYQV3BqAQSQklEAmA3iX+Pb/3WZE4aJWDkd61X6qYyPo3aHLjL8XqbDCo=';
      const type2 =
          'a2Xwq2Q41VKHIG7agwI0aC0DIZi3c9JYGTUbalQJF4LjP+l+HFGHt53bFMtJXA6U1WNzzgSGMV+sjVnvMf9DIxf/Et4PmZHRsgjeiZ1gq7zMw1MQAGyLtLUidfb0+at+aNQ8x/ROYYSGJW/G+0Joom2hljrj7jNc+vgO1wPQylk=';
      final expected =
          '${List.filled(115, 'A').join()}叶辰静静伫立，神色苍白如纸。|第二组：夜色的海面泛起微光。';
      final result = js.eval('''
(function () {
  var keyBytes = Packages.android.util.Base64.decode('$spki', 0);
  var key = Packages.java.security.KeyFactory.getInstance('RSA').generatePublic(
      new Packages.java.security.spec.X509EncodedKeySpec(keyBytes));
  var cipher = Packages.javax.crypto.Cipher.getInstance('RSA/ECB/PKCS1Padding');
  cipher.init(Packages.javax.crypto.Cipher.DECRYPT_MODE, key);
  var output = new Packages.java.io.ByteArrayOutputStream();
  output.write(cipher.doFinal(Packages.android.util.Base64.decode('$first', 0)));
  output.write(cipher.doFinal(Packages.android.util.Base64.decode('$second', 0)));
  var joined = String(new java.lang.String(output.toByteArray(), 'UTF-8'));
  var ordinary = String(new java.lang.String(cipher.doFinal(
      Packages.android.util.Base64.decode('$type2', 0)), 'UTF-8'));
  return joined + '|' + ordinary;
})()
''');
      expect(result, expected);
      expect(result, isNot(contains('\uFFFD')));
    } finally {
      js.dispose();
    }
  });

  test('parseUrlSpec accepts Legado url options', () {
    final engine = LegadoEngine(BookSource(baseSource()));
    const raw =
        'http://127.0.0.1:1/read,{"method":"POST","body":"x=1","headers":{"X-Test":"yes"}}';
    final spec = engine.parseUrlSpec(raw);
    expect(spec.url, 'http://127.0.0.1:1/read');
    expect(spec.method, 'POST');
    expect(spec.body, 'x=1');
    expect(spec.headers['X-Test'], 'yes');
    expect(spec.encode(), raw);
    engine.dispose();
  });
}
