import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/legado_js_bridge.dart';
import 'package:moli_reader/features/sources/source_cookie_jar.dart';

String _resolve(String url) =>
    url.startsWith('http') ? url : 'https://ixdzs.tw$url';

void main() {
  group('parseJsAjaxRequest', () {
    test('ajax url,{options} splice format (ixdzs toc POST)', () {
      final req = parseJsAjaxRequest(
        kind: 'ajax',
        urlArg:
            'https://ixdzs.tw/novel/html/,'
            '{"method":"POST","body":"bid=101","headers":'
            '{"X-Requested-With":"XMLHttpRequest",'
            '"Content-Type":"application/x-www-form-urlencoded"}}',
        resolveUrl: _resolve,
        baseHeaders: const {'User-Agent': 'MoliTest'},
      );
      expect(req.url, 'https://ixdzs.tw/novel/html/');
      expect(req.method, 'POST');
      expect(req.body, 'bid=101');
      expect(req.headers['X-Requested-With'], 'XMLHttpRequest');
      expect(req.headers['User-Agent'], 'MoliTest');
    });

    test('ajax object options + relative url', () {
      final req = parseJsAjaxRequest(
        kind: 'ajax',
        urlArg: '/api/list',
        optionsArg: <String, dynamic>{
          'method': 'post',
          'body': 'a=1',
          'headers': <String, dynamic>{'Referer': 'https://ixdzs.tw/'},
        },
        resolveUrl: _resolve,
      );
      expect(req.url, 'https://ixdzs.tw/api/list');
      expect(req.method, 'POST');
      expect(req.body, 'a=1');
      expect(req.headers['Referer'], 'https://ixdzs.tw/');
    });

    test('post(url, body) defaults form content type', () {
      final req = parseJsAjaxRequest(
        kind: 'post',
        urlArg: 'https://example.com/login',
        bodyArg: 'u=a&p=b',
        resolveUrl: _resolve,
      );
      expect(req.method, 'POST');
      expect(req.body, 'u=a&p=b');
      expect(req.headers['Content-Type'], 'application/x-www-form-urlencoded');
    });

    test('connect(url, bareHeaderMap) treats map as headers', () {
      final req = parseJsAjaxRequest(
        kind: 'connect',
        urlArg: 'https://example.com/',
        optionsArg: <String, dynamic>{'Referer': 'https://example.com/a'},
        resolveUrl: _resolve,
      );
      expect(req.method, 'GET');
      expect(req.headers['Referer'], 'https://example.com/a');
    });

    test('head + type json', () {
      final head = parseJsAjaxRequest(
        kind: 'head',
        urlArg: 'https://example.com/',
        resolveUrl: _resolve,
      );
      expect(head.method, 'HEAD');
      final json = parseJsAjaxRequest(
        kind: 'ajax',
        urlArg:
            'https://example.com/api,{"method":"POST","type":"json",'
            '"body":"{}"}',
        resolveUrl: _resolve,
      );
      expect(json.headers['Content-Type'], 'application/json');
    });
  });

  group('JsAjaxCache occurrence semantics', () {
    JsAjaxRequest req() =>
        const JsAjaxRequest(url: 'https://example.com/poll', kind: 'ajax');

    test(
      'same spec twice in one run fetches twice, replay hits both',
      () async {
        final cache = JsAjaxCache();
        var fetches = 0;
        Future<List<String>> action() async {
          final bodies = <String>[];
          for (var i = 0; i < 2; i++) {
            bodies.add(cache.lookup(req()).body);
          }
          return bodies;
        }

        final result = await runWithAjaxReplay(
          action,
          cache: cache,
          fetcher: (r) async => JsAjaxResponse(
            url: r.url,
            statusCode: 200,
            body: 'v${++fetches}',
          ),
        );
        expect(result, ['v1', 'v2']);
        expect(fetches, 2);
      },
    );

    test(
      'fetch error is cached and rethrown as JsAjaxFetchException',
      () async {
        final cache = JsAjaxCache();
        var runs = 0;
        Future<String> action() async {
          runs++;
          try {
            return cache.lookup(req()).body;
          } on JsAjaxFetchException catch (e) {
            return 'caught: ${e.message}';
          }
        }

        final result = await runWithAjaxReplay(
          action,
          cache: cache,
          fetcher: (r) async => throw Exception('boom'),
        );
        expect(result, contains('boom'));
        expect(runs, 2);
      },
    );

    test('inner NeedJsAjax from fetcher (loginCheck) resolves first', () async {
      final cache = JsAjaxCache();
      const outer = JsAjaxRequest(url: 'https://example.com/outer');
      const inner = JsAjaxRequest(
        url: 'https://example.com/outer',
        kind: 'refetch',
      );
      var outerFetches = 0;
      Future<String> action() async => cache.lookup(outer).body;

      final result = await runWithAjaxReplay(
        action,
        cache: cache,
        fetcher: (r) async {
          if (r.kind == 'refetch') {
            return const JsAjaxResponse(
              url: 'https://example.com/outer',
              statusCode: 200,
              body: 'real page',
            );
          }
          outerFetches++;
          if (outerFetches == 1) {
            // loginCheckJs inside the fetch needs the refetch.
            cache.lookup(inner);
          }
          return const JsAjaxResponse(
            url: 'https://example.com/outer',
            statusCode: 200,
            body: 'real page',
          );
        },
      );
      expect(result, 'real page');
      expect(outerFetches, 2);
    });

    test('volatile signing fields replay by position', () async {
      final cache = JsAjaxCache();
      var stamps = 0;
      Future<String> action() async {
        stamps++;
        final request = JsAjaxRequest(
          url: 'https://example.com/signed',
          method: 'POST',
          body: 'ts=100$stamps',
          headers: <String, String>{'x-sign': 'sign-$stamps'},
        );
        return cache.lookup(request).body;
      }

      final result = await runWithAjaxReplay(
        action,
        cache: cache,
        fetcher: (r) async =>
            JsAjaxResponse(url: r.url, statusCode: 200, body: 'ok:${r.body}'),
      );
      expect(result, 'ok:ts=1001');
      expect(stamps, 2);
    });

    test('fetch cap throws StateError', () async {
      final cache = JsAjaxCache();
      Future<String> action() async {
        // Every pass needs one more request than the previous one; the
        // transcript keeps growing until the fetch cap stops it.
        for (var i = 0; ; i++) {
          cache.lookup(JsAjaxRequest(url: 'https://example.com/$i'));
        }
      }

      await expectLater(
        runWithAjaxReplay(
          action,
          cache: cache,
          fetcher: (r) async =>
              JsAjaxResponse(url: r.url, statusCode: 200, body: 'x'),
          maxFetches: 3,
        ),
        throwsStateError,
      );
    });
  });

  group('loginCheckReplacement', () {
    const original = JsAjaxResponse(
      url: 'https://ixdzs.tw/read/101/',
      statusCode: 200,
      body: 'check page',
    );

    test('StrResponse map replaces body/url/code', () {
      final r = loginCheckReplacement(<String, dynamic>{
        'body': 'real page',
        'url': 'https://ixdzs.tw/read/101/',
        'code': 200,
        'headers': <String, dynamic>{'x-a': '1'},
      }, original);
      expect(r?.body, 'real page');
      expect(r?.headers['x-a'], '1');
    });

    test('unchanged echo / undefined keeps original', () {
      expect(
        loginCheckReplacement(<String, dynamic>{
          'body': 'check page',
          'url': original.url,
        }, original),
        isNull,
      );
      expect(loginCheckReplacement(null, original), isNull);
      expect(loginCheckReplacement('', original), isNull);
    });

    test('plain string is the new body', () {
      expect(loginCheckReplacement('real', original)?.body, 'real');
    });
  });

  group('cookie jar JS interface', () {
    test('setCookie single pair then getCookie + headerFor', () {
      final jar = SourceCookieJar();
      final uri = Uri.parse('https://ixdzs.tw/read/101/');
      jar.storeFromJs(uri, '__cn_v=abc_123');
      expect(jar.cookieForJs(uri), '__cn_v=abc_123');
      expect(jar.headerFor(uri), '__cn_v=abc_123');
      // Host-only: not sent to a subdomain or another host.
      expect(jar.headerFor(Uri.parse('https://sub.ixdzs.tw/')), isEmpty);
      expect(jar.headerFor(Uri.parse('https://evil.com/')), isEmpty);
    });

    test('setCookie multiple pairs and attributes', () {
      final jar = SourceCookieJar();
      final uri = Uri.parse('https://example.com/a/b');
      jar.storeFromJs(uri, 'a=1; b=2');
      expect(jar.cookieForJs(uri), contains('a=1'));
      expect(jar.cookieForJs(uri), contains('b=2'));
      jar.storeFromJs(uri, 'c=3; Path=/; Max-Age=3600');
      expect(
        jar.headerFor(Uri.parse('https://example.com/other')),
        contains('c=3'),
      );
    });

    test('removeCookie drops host cookies', () {
      final jar = SourceCookieJar();
      final uri = Uri.parse('https://example.com/');
      jar.storeFromJs(uri, 'a=1');
      jar.removeFor(uri);
      expect(jar.cookieForJs(uri), isEmpty);
    });
  });
}
