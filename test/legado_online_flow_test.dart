import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/source_http.dart';

/// Online flow regressions: final redirect URLs, URL options, TOC/content
/// pagination, illustrations and the loginUi JavaScript bindings.
void main() {
  late HttpServer server;
  late int port;
  late SourceNetworkGuard originalGuard;
  const fixtureHost = 'fixture.test';
  final requests = <String>[];
  final imageHeaders = <String, String?>{};
  final png = <int>[137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 0];

  Map<String, dynamic> source() => <String, dynamic>{
    'bookSourceUrl': 'http://$fixtureHost:$port',
    'bookSourceName': '在线流程测试源',
    'enabled': true,
    'header': <String, String>{'X-Src': 'moli'},
    'searchUrl':
        '/search?q={{key}}&page={{page}},{"headers": {"X-Search": "yes"}}',
    'bookUrlPattern': r'/detail/\d+',
    'exploreUrl': r'''@js:[{title:'发现',url:'/explore'}]''',
    'ruleSearch': <String, dynamic>{
      'bookList': r'$.items[*]',
      'name': r'$.name',
      'author': r'$.author',
      'bookUrl': r'$.url',
    },
    'ruleBookInfo': <String, dynamic>{
      'init': r'''<js>JSON.stringify(JSON.parse(result).data)</js>''',
      'name': r'$.title',
      'author': r'$.author',
      'tocUrl': r'$.tocUrl',
    },
    'ruleExplore': <String, dynamic>{
      'bookList': r'$.items[*]',
      'name': r'$.name',
      'bookUrl': r'$.url',
    },
    'ruleToc': <String, dynamic>{
      'chapterList': r'$.items[*]',
      'chapterName': r'$.title',
      'chapterUrl': r'$.url',
      'updateTime': r'$.updated',
      'nextTocUrl': r'$.next',
    },
    'ruleContent': <String, dynamic>{
      'content': r'$.content',
      'nextContentUrl': r'$.next',
    },
  };

  void json(HttpRequest request, Object body, {int status = 200}) {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
  }

  setUp(() async {
    requests.clear();
    imageHeaders.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = server.port;
    originalGuard = SourceHttp.networkGuard;
    SourceHttp.cookieJar.clear();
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
      final query = request.uri.hasQuery ? '?${request.uri.query}' : '';
      requests.add('${request.method} $path$query');
      if (path == '/search') {
        if (request.headers.value('x-search') != 'yes' ||
            request.headers.value('x-src') != 'moli') {
          json(request, <String, dynamic>{
            'error': 'missing search headers',
          }, status: 400);
        } else {
          json(request, <String, dynamic>{
            'items': <Map<String, String>>[
              <String, String>{
                'name': '列表书',
                'author': '作者',
                'url': '/detail/9',
              },
            ],
          });
        }
      } else if (path == '/go') {
        request.response.statusCode = 302;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          '/detail/1?from=search',
        );
      } else if (path == '/detail/1') {
        json(request, <String, dynamic>{
          'data': <String, String>{
            'title': '直达书',
            'author': '作者一',
            'tocUrl': '../toc/1',
          },
        });
      } else if (path == '/detail/9') {
        json(request, <String, dynamic>{
          'data': <String, String>{'title': '列表详情书'},
        });
      } else if (path == '/explore') {
        request.response.statusCode = 302;
        request.response.headers.set(HttpHeaders.locationHeader, '/discover/');
      } else if (path == '/discover/') {
        json(request, <String, dynamic>{
          'items': <Map<String, String>>[
            <String, String>{'name': '发现书', 'url': 'b/2'},
          ],
        });
      } else if (path == '/start') {
        request.response.statusCode = 302;
        request.response.headers.set(HttpHeaders.locationHeader, '/detail/7');
      } else if (path == '/detail/7') {
        json(request, <String, dynamic>{
          'data': <String, String>{'title': '重定向详情书', 'tocUrl': '../toc/7'},
        });
      } else if (path == '/toc/1' || path == '/toc/7') {
        final second = query == '?page=2';
        json(request, <String, dynamic>{
          'items': <Map<String, String>>[
            <String, String>{
              'title': second ? '第三章' : '第一章',
              'url': second ? '/read/3' : '/read/1',
              'updated': second ? '2026-02-03' : '2026-02-01',
            },
            <String, String>{
              'title': second ? '第四章' : '第二章',
              'url': second ? '/read/4' : '/read/2',
            },
          ],
          // The second page points at itself: following it must stop instead of
          // appending the same two chapters forever.
          'next': '/toc/7?page=2',
        });
      } else if (path == '/read/1') {
        if (query == '?p=2') {
          json(request, <String, dynamic>{
            'content': 'page-two',
            'next': '/read/1',
          });
        } else {
          json(request, <String, dynamic>{
            'content': 'page-one',
            'next': '/read/1?p=2',
          });
        }
      } else if (path == '/pic') {
        json(request, <String, dynamic>{
          'content':
              '<p>有图正文</p><img src="/img/a.png"><img src="/img/missing.png">',
        });
      } else if (path == '/img/a.png') {
        imageHeaders['x-src'] = request.headers.value('x-src');
        imageHeaders['referer'] = request.headers.value('referer');
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add(png);
      } else if (path == '/img/missing.png') {
        json(request, <String, dynamic>{'error': 'gone'}, status: 404);
      } else {
        json(request, <String, dynamic>{'error': 'not found'}, status: 404);
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    SourceHttp.cookieJar.clear();
    SourceHttp.networkGuard = originalGuard;
    await server.close(force: true);
  });

  test(
    'search applies URL options and final redirect/bookUrlPattern URL',
    () async {
      final s = source()
        ..['searchUrl'] =
            '/go?q={{key}}&page={{page}},{"headers": {"X-Search": "yes"}}'
        ..['ruleBookInfo'] = <String, dynamic>{
          'init': r'''<js>JSON.stringify(JSON.parse(result).data)</js>''',
          'name': r'$.title',
          'author': r'$.author',
          'tocUrl': r'$.tocUrl',
        };
      final e = LegadoEngine(BookSource(s));
      final items = await e.search('sword');
      // /go redirects to /detail/1; the detail response must not be fetched again.
      expect(requests, <String>[
        'GET /go?q=sword&page=1',
        'GET /detail/1?from=search',
      ]);
      expect(items, hasLength(1));
      expect(items.single.title, '直达书');
      expect(items.single.author, '作者一');
      expect(
        items.single.bookUrl,
        'http://$fixtureHost:$port/detail/1?from=search',
      );
      e.dispose();
    },
  );

  test('normal search sends per-request and source headers', () async {
    final s = source()..remove('bookUrlPattern');
    final e = LegadoEngine(BookSource(s));
    final items = await e.search('sword', page: 2);
    expect(requests, <String>['GET /search?q=sword&page=2']);
    expect(items.single.title, '列表书');
    expect(items.single.bookUrl, 'http://$fixtureHost:$port/detail/9');
    e.dispose();
  });

  test(
    'bookInfo exposes final redirect URL and resolves relative TOC there',
    () async {
      final e = LegadoEngine(BookSource(source()));
      final info = await e.bookInfo('http://$fixtureHost:$port/start');
      expect(info.name, '重定向详情书');
      expect(info.bookUrl, 'http://$fixtureHost:$port/detail/7');
      expect(info.tocUrl, 'http://$fixtureHost:$port/toc/7');
      e.dispose();
    },
  );

  test(
    'explore resolves relative results against the final redirect URL',
    () async {
      final e = LegadoEngine(BookSource(source()));
      final cats = await e.exploreCategories();
      final books = await e.exploreList(cats.single, 1);
      expect(requests, <String>['GET /explore', 'GET /discover/']);
      expect(books.single.title, '发现书');
      expect(books.single.bookUrl, 'http://$fixtureHost:$port/discover/b/2');
      e.dispose();
    },
  );

  test(
    'TOC follows nextTocUrl across pages, records updateTime and stops cycles',
    () async {
      final e = LegadoEngine(BookSource(source()));
      final info = await e.bookInfo('http://$fixtureHost:$port/start');
      expect(info.tocUrl, 'http://$fixtureHost:$port/toc/7');
      final chapters = await e.chapters(info);
      expect(chapters.map((c) => c.title), <String>[
        '第一章',
        '第二章',
        '第三章',
        '第四章',
      ]);
      expect(chapters.first.updateTime, '2026-02-01');
      expect(chapters[2].updateTime, '2026-02-03');
      expect(chapters.first.locator, 'http://$fixtureHost:$port/read/1');
      expect(requests.where((r) => r == 'GET /toc/7?page=2'), hasLength(1));
      e.dispose();
    },
  );

  test('content follows chain of nextContentUrl and joins before replaceRegex', () async {
    final s = source();
    (s['ruleContent'] as Map<String, dynamic>)['replaceRegex'] =
        '##page-one\npage-two##joined##';
    final e = LegadoEngine(BookSource(s));
    final html = await e.chapterContent('http://$fixtureHost:$port/read/1');
    expect(html, 'joined');
    expect(requests, <String>[
      'GET /read/1',
      'GET /read/1?p=2',
      // Stop when the next URL points back to an already fetched page.
    ]);
    // Check that the second page was reached through the first page's next URL.
    expect(requests, isNot(contains('GET /read/2')));
    e.dispose();
  });

  test(
    'chapter images inline to data URIs, keep failed images and send headers',
    () async {
      final e = LegadoEngine(BookSource(source()));
      final html = await e.chapterContent('http://$fixtureHost:$port/pic');
      expect(html, contains('有图正文'));
      expect(html, contains('src="data:image/png;base64,'));
      expect(html, contains('/img/missing.png'));
      expect(requests, contains('GET /img/a.png'));
      expect(imageHeaders['x-src'], 'moli');
      expect(imageHeaders['referer'], 'http://$fixtureHost:$port/pic');
      e.dispose();
    },
  );

  test(
    'login action gets loginInfo and opt-in bindings and reports toasts',
    () async {
      final s = source()
        ..['loginUrl'] = '''@js:function login() { java.longToast("welcome " + loginInfo["user"]); }
function submit(book) { java.longToast("submit " + book + " " + loginInfo["user"] + " " + baseUrl); }''';
      String? written;
      final e = LegadoEngine(BookSource(s), writeLoginInfo: (v) => written = v);
      final toasts = await e.runLoginAction(
        'submit(book)',
        loginInfo: const <String, String>{'user': 'alice'},
        bindings: const <String, dynamic>{'book': 'B1'},
        throwOnError: true,
      );
      expect(jsonDecode(written!), <String, String>{'user': 'alice'});
      expect(toasts.single, contains('submit B1 alice'));
      expect(toasts.single, contains('http://$fixtureHost:$port'));
      e.dispose();
    },
  );

  test(
    'dynamic loginUi expression can read loginInfo and explicit result',
    () async {
      final e = LegadoEngine(BookSource(source()));
      final value = e.evaluate(
        r'''@js: loginInfo["user"] + ":" + result.title + ":" + extraValue''',
        extra: <String, dynamic>{
          'loginInfo': <String, String>{'user': 'alice'},
          'result': <String, dynamic>{'title': 'Demo'},
          'extraValue': 7,
        },
      );
      expect(value, 'alice:Demo:7');
      e.dispose();
    },
  );

  test('action-less login invokes login(), and missing login throws only when opted in', () async {
    final defined = LegadoEngine(
      BookSource(
        source()
          ..['loginUrl'] = '@js:function login(){ java.longToast("ok"); }',
      ),
    );
    final ok = await defined.runLoginAction('', throwOnError: true);
    expect(ok, <String>['ok']);
    defined.dispose();

    final missing = LegadoEngine(
      BookSource(source()..['loginUrl'] = '@js:var notLogin = function(){};'),
    );
    expect(
      () => missing.runLoginAction('', throwOnError: true),
      throwsA(
        isA<LegadoJsException>().having(
          (e) => e.message,
          'message',
          contains('登录脚本未定义 login() 函数'),
        ),
      ),
    );
    final legacy = await missing.runLoginAction('');
    expect(legacy, isEmpty);
    missing.dispose();
  });

  test('throwOnError reports a button action exception', () async {
    final e = LegadoEngine(
      BookSource(
        source()
          ..['loginUrl'] = 'function fail(){ throw new Error("login boom"); }',
      ),
    );
    expect(
      () => e.runLoginAction('fail()', throwOnError: true),
      throwsA(
        isA<LegadoJsException>().having(
          (e) => e.message,
          'message',
          contains('login boom'),
        ),
      ),
    );
    expect(await e.runLoginAction('fail()'), isEmpty);
    e.dispose();
  });
}
