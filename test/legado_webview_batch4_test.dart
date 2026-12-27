import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/legado_js_bridge.dart';
import 'package:moli_reader/features/sources/legado_url_spec.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_network_guard.dart';
import 'package:moli_reader/features/sources/source_webview.dart';

/// Batch 4: Legado URL options webView/retry/proxy/js and the
/// java.webView / java.webViewGetSource replay bridge.
///
/// QuickJS and the platform WebView are unavailable on the cloud VM,
/// so JS-evaluating cases skip there and the WebView load itself is
/// exercised through an injected handler; the real overlay load,
/// cookie sync and in-page script need a device check.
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
  TestWidgetsFlutterBinding.ensureInitialized();
  final quickJsSkip = _quickJsSkip();

  group('URL option parsing', () {
    test('webView/retry/proxy/js/webJs/delay parse from url,{options}', () {
      final spec = parseLegadoUrlSpec(
        'https://example.com/list,{"webView":true,"webJs":"document.body.innerText",'
        '"webViewDelayTime":1500,"retry":2,"proxy":"http://proxy.example.com:8080",'
        '"js":"result.replace(\'a\',\'b\')"}',
        baseUrl: 'https://example.com/',
      );
      expect(spec.url, 'https://example.com/list');
      expect(spec.webView, isTrue);
      expect(spec.webJs, 'document.body.innerText');
      expect(spec.webViewDelayMs, 1500);
      expect(spec.retry, 2);
      expect(spec.proxy, 'http://proxy.example.com:8080');
      expect(spec.js, "result.replace('a','b')");
    });

    test('keys are case-insensitive and values are clamped', () {
      final spec = parseLegadoUrlSpec(
        '/list,{"webview":"true","WEBJS":"x","webviewdelaytime":999999,'
        '"retry":99}',
        baseUrl: 'https://example.com/',
      );
      expect(spec.webView, isTrue);
      expect(spec.webJs, 'x');
      expect(spec.webViewDelayMs, legadoMaxWebViewDelayMs);
      expect(spec.retry, legadoMaxRetry);

      final off = parseLegadoUrlSpec(
        '/list,{"webView":false,"retry":-1,"proxy":"  ","js":""}',
        baseUrl: 'https://example.com/',
      );
      expect(off.webView, isFalse);
      expect(off.retry, 0);
      expect(off.proxy, isNull);
      expect(off.js, isNull);
    });

    test('java.ajax options object carries the same fields', () {
      final req = parseJsAjaxRequest(
        kind: 'ajax',
        urlArg: 'https://example.com/list',
        optionsArg: <String, dynamic>{
          'webView': true,
          'retry': '3',
          'proxy': 'proxy.example.com:3128',
          'js': 'result',
          'webViewDelayTime': 500,
        },
        resolveUrl: (u) => u,
      );
      expect(req.webView, isTrue);
      expect(req.retry, 3);
      expect(req.proxy, 'proxy.example.com:3128');
      expect(req.js, 'result');
      expect(req.webViewDelayMs, 500);
    });
  });

  group('source proxy validation (anti-SSRF)', () {
    test('accepts public http proxies, bare or with scheme', () {
      expect(
        parseSourceProxy('http://proxy.example.com:8080'),
        const SourceProxySpec(host: 'proxy.example.com', port: 8080),
      );
      expect(
        parseSourceProxy('93.184.216.34:3128'),
        const SourceProxySpec(host: '93.184.216.34', port: 3128),
      );
      expect(
        parseSourceProxy('http://[2606:2800:220:1:248:1893:25c8:1946]:8080')
            .port,
        8080,
      );
    });

    test('rejects local/private/reserved endpoints', () {
      for (final bad in <String>[
        'http://127.0.0.1:7890',
        'http://10.0.0.1:8080',
        'http://192.168.1.1:8080',
        'http://172.16.0.5:8080',
        'http://169.254.169.254:80',
        'http://[::1]:8080',
        'http://localhost:7890',
        'http://router.local:8080',
        'http://intranet:8080',
        'http://198.18.0.1:8080',
      ]) {
        expect(() => parseSourceProxy(bad), throwsFormatException, reason: bad);
      }
    });

    test('rejects socks, credentials, paths and missing ports', () {
      for (final bad in <String>[
        'socks5://proxy.example.com:1080',
        'https://proxy.example.com:8443',
        'http://user:pass@proxy.example.com:8080',
        'http://proxy.example.com:8080/path',
        'http://proxy.example.com',
        'proxy.example.com:0',
        'proxy.example.com:70000',
        '',
      ]) {
        expect(() => parseSourceProxy(bad), throwsFormatException, reason: bad);
      }
    });

    test('connectSourceProxy re-validates DNS answers', () async {
      var connectorCalls = 0;
      SourceNetworkGuard guardWith(List<String> answers) => SourceNetworkGuard(
        resolver: (_) async => answers.map(InternetAddress.new).toList(),
        connector: (address, port) async {
          connectorCalls++;
          throw StateError('reached connector ${address.address}:$port');
        },
      );
      const proxy = SourceProxySpec(host: 'proxy.example.com', port: 8080);

      // Private answer: blocked before any socket.
      await expectLater(
        guardWith(['192.168.1.10']).connectSourceProxy(proxy),
        throwsA(isA<SourceNetworkBlocked>()),
      );
      // Mixed public+private (rebinding shape): blocked too.
      await expectLater(
        guardWith(['93.184.216.34', '10.0.0.1']).connectSourceProxy(proxy),
        throwsA(isA<SourceNetworkBlocked>()),
      );
      expect(connectorCalls, 0);

      // Public answer reaches the connector with the validated IP.
      await expectLater(
        guardWith(['93.184.216.34']).connectSourceProxy(proxy),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('93.184.216.34:8080'),
          ),
        ),
      );
      expect(connectorCalls, 1);
    });
  });

  group('WebView target validation', () {
    test('isAllowedWebViewUrl floor check', () {
      expect(
        SourceNetworkGuard.isAllowedWebViewUrl(
          Uri.parse('https://example.com/a'),
        ),
        isTrue,
      );
      for (final bad in <String>[
        'file:///etc/passwd',
        'intent://scan',
        'https://127.0.0.1/admin',
        'http://192.168.1.1/',
        'https://localhost:8080/',
        'https://nas.local/',
        'https://intranet/',
      ]) {
        expect(
          SourceNetworkGuard.isAllowedWebViewUrl(Uri.parse(bad)),
          isFalse,
          reason: bad,
        );
      }
    });

    test('validateWebViewTarget checks DNS answers', () async {
      SourceNetworkGuard guardWith(List<String> answers) => SourceNetworkGuard(
        resolver: (_) async => answers.map(InternetAddress.new).toList(),
      );
      final uri = Uri.parse('https://example.com/');
      await guardWith(['93.184.216.34']).validateWebViewTarget(uri);
      // TUN Fake-IP answer for a hostname is accepted.
      await guardWith(['198.18.0.23']).validateWebViewTarget(uri);
      await expectLater(
        guardWith(['10.0.0.8']).validateWebViewTarget(uri),
        throwsA(isA<SourceNetworkBlocked>()),
      );
      await expectLater(
        guardWith(['93.184.216.34', '127.0.0.1']).validateWebViewTarget(uri),
        throwsA(isA<SourceNetworkBlocked>()),
      );
    });

    test('pure helpers: timeout clamp, js result decode, regex match', () {
      expect(clampSourceWebViewTimeoutMs(null), 120000);
      expect(clampSourceWebViewTimeoutMs(999999), 300000);
      expect(clampSourceWebViewTimeoutMs(1000), 5000);
      expect(clampSourceWebViewTimeoutMs(10000, delayMs: 20000), 25000);

      expect(decodeWebViewJsResult('"abc\\n"'), 'abc\n');
      expect(decodeWebViewJsResult('plain'), 'plain');
      expect(decodeWebViewJsResult('null'), '');
      expect(decodeWebViewJsResult(null), '');
      expect(decodeWebViewJsResult(42), '42');

      expect(webViewSourceMatches('<html>ok</html>', 'ok'), isTrue);
      expect(webViewSourceMatches('<html></html>', 'ok'), isFalse);
      expect(webViewSourceMatches('x', '['), isTrue); // invalid: don't hang
      expect(webViewUrlMatches('https://e.com/v.mp4', r'\.mp4'), isTrue);
      expect(webViewUrlMatches('https://e.com/', null), isFalse);
    });
  });

  group('retry policy', () {
    test('retries retryable errors with doubling backoff', () async {
      var attempts = 0;
      final delays = <Duration>[];
      final result = await runWithSourceRetry<String>(
        (_) async {
          attempts++;
          if (attempts < 3) throw SourceHttpException('boom');
          return 'ok';
        },
        retry: 2,
        sleep: (d) async => delays.add(d),
      );
      expect(result, 'ok');
      expect(attempts, 3);
      expect(delays, const [
        Duration(milliseconds: 400),
        Duration(milliseconds: 800),
      ]);
    });

    test('non-retryable errors and exhausted retries stop', () async {
      var attempts = 0;
      await expectLater(
        runWithSourceRetry<String>(
          (_) async {
            attempts++;
            throw SourceHttpException('blocked', retryable: false);
          },
          retry: 5,
          sleep: (_) async {},
        ),
        throwsA(isA<SourceHttpException>()),
      );
      expect(attempts, 1);

      attempts = 0;
      await expectLater(
        runWithSourceRetry<String>(
          (_) async {
            attempts++;
            throw JsWebViewException('timeout');
          },
          retry: 1,
          sleep: (_) async {},
        ),
        throwsA(isA<JsWebViewException>()),
      );
      expect(attempts, 2);
    });

    test('retryable results (503) retry, last result wins', () async {
      final statuses = <int>[503, 503, 200];
      var attempts = 0;
      final result = await runWithSourceRetry<int>(
        (_) async => statuses[attempts++],
        retry: 5,
        isRetryableResult: (s) => s == 503,
        sleep: (_) async {},
      );
      expect(result, 200);
      expect(attempts, 3);

      attempts = 0;
      final exhausted = await runWithSourceRetry<int>(
        (_) async {
          attempts++;
          return 503;
        },
        retry: 1,
        isRetryableResult: (s) => s == 503,
        sleep: (_) async {},
      );
      expect(exhausted, 503);
      expect(attempts, 2);
    });

    test('deadline stops further attempts', () async {
      var attempts = 0;
      await expectLater(
        runWithSourceRetry<String>(
          (_) async {
            attempts++;
            throw SourceHttpException('boom');
          },
          retry: 5,
          deadline: DateTime.now().add(const Duration(milliseconds: 10)),
          sleep: (_) async {},
        ),
        throwsA(isA<SourceHttpException>()),
      );
      expect(attempts, 1);
    });
  });

  group('webView replay bridge', () {
    test('handler result is cached for the replay pass', () async {
      final cache = JsWebViewCache();
      const request = JsWebViewRequest(url: 'https://example.com/list');
      var loads = 0;
      var passes = 0;
      final body = await runWithAjaxReplay<String>(
        () async {
          passes++;
          return cache.lookup(request);
        },
        cache: JsAjaxCache(),
        fetcher: (_) async => throw StateError('no ajax expected'),
        webViewCache: cache,
        webViewHandler: (req) async {
          loads++;
          return JsWebViewResult(url: req.url, body: '<html>ok</html>');
        },
      );
      expect(body, contains('<html>ok</html>'));
      expect(loads, 1);
      expect(passes, 2);
    });

    test('handler failure replays as a fetch exception', () async {
      final cache = JsWebViewCache();
      const request = JsWebViewRequest(url: 'https://example.com/list');
      await expectLater(
        runWithAjaxReplay<String>(
          () async => cache.lookup(request),
          cache: JsAjaxCache(),
          fetcher: (_) async => throw StateError('no ajax expected'),
          webViewCache: cache,
          webViewHandler: (_) async =>
              throw JsWebViewException('书源网页加载超时', retryable: false),
        ),
        throwsA(
          isA<JsAjaxFetchException>().having(
            (e) => e.message,
            'message',
            contains('超时'),
          ),
        ),
      );
    });
  });

  group('engine fetch channel (local fixture)', () {
    late HttpServer server;
    late HttpServer proxyServer;
    late int port;
    late int proxyPort;
    late SourceNetworkGuard originalGuard;
    late HttpOverrides? originalOverrides;
    final hits = <String, int>{};
    final proxyHits = <String>[];

    Map<String, dynamic> sourceWith(String searchUrl) => <String, dynamic>{
      'bookSourceUrl': 'http://fixture.test:$port',
      'bookSourceName': '批次4测试源',
      'bookSourceType': 0,
      'enabled': true,
      'searchUrl': searchUrl,
      'ruleSearch': <String, dynamic>{
        'bookList': r'$.items[*]',
        'name': r'$.name',
        'bookUrl': '/book/{{\$.id}}',
      },
    };

    setUp(() async {
      hits.clear();
      proxyHits.clear();
      originalOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server.port;
      proxyServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      proxyPort = proxyServer.port;
      originalGuard = SourceHttp.networkGuard;
      SourceHttp.cookieJar.clear();
      SourceHttp.networkGuard = SourceNetworkGuard(
        resolver: (_) async => <InternetAddress>[
          InternetAddress('93.184.216.34'),
        ],
        connector: (address, connectPort) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, connectPort),
      );
      server.listen((request) async {
        final path = request.uri.path;
        hits[path] = (hits[path] ?? 0) + 1;
        final response = request.response;
        if (path == '/flaky' && hits[path]! < 3) {
          response.statusCode = 503;
          response.write('busy');
        } else {
          response.headers.contentType = ContentType.json;
          response.write('{"items":[{"name":"测试书","id":7}]}');
        }
        await response.close();
      });
      proxyServer.listen((request) async {
        proxyHits.add(request.uri.toString());
        final response = request.response;
        response.headers.contentType = ContentType.json;
        response.write('{"items":[{"name":"代理书","id":9}]}');
        await response.close();
      });
    });

    tearDown(() async {
      SourceHttp.networkGuard = originalGuard;
      HttpOverrides.global = originalOverrides;
      await server.close(force: true);
      await proxyServer.close(force: true);
    });

    test('webView option loads through the injected handler', () async {
      JsWebViewRequest? seen;
      final engine = LegadoEngine(
        BookSource(
          sourceWith(
            '/list,{"webView":true,"webJs":"document.body.innerText",'
            '"webViewDelayTime":800,"headers":{"X-Test":"1"}}',
          ),
        ),
        webViewHandler: (request) async {
          seen = request;
          return JsWebViewResult(
            url: request.url,
            body: '{"items":[{"name":"网页书","id":3}]}',
          );
        },
      );
      final books = await engine.search('测试');
      expect(books.single.title, '网页书');
      expect(seen?.url, 'http://fixture.test:$port/list');
      expect(seen?.js, 'document.body.innerText');
      expect(seen?.delayMs, 800);
      expect(seen?.headers['X-Test'], '1');
      expect(hits, isEmpty); // no direct HTTP fetch happened
      engine.dispose();
    });

    test('webView load failure honours retry, cancel does not', () async {
      var loads = 0;
      final engine = LegadoEngine(
        BookSource(sourceWith('/list,{"webView":true,"retry":1}')),
        webViewHandler: (request) async {
          loads++;
          if (loads == 1) throw JsWebViewException('书源网页加载超时');
          return JsWebViewResult(
            url: request.url,
            body: '{"items":[{"name":"重试书","id":4}]}',
          );
        },
      );
      final books = await engine.search('测试');
      expect(books.single.title, '重试书');
      expect(loads, 2);
      engine.dispose();

      var cancels = 0;
      final cancelling = LegadoEngine(
        BookSource(sourceWith('/list,{"webView":true,"retry":3}')),
        webViewHandler: (_) async {
          cancels++;
          throw JsWebViewException('用户取消了书源网页加载', retryable: false);
        },
      );
      await expectLater(
        cancelling.search('测试'),
        throwsA(isA<JsWebViewException>()),
      );
      expect(cancels, 1);
      cancelling.dispose();
    });

    test('retry option re-issues on 503 until success', () async {
      final engine = LegadoEngine(BookSource(sourceWith('/flaky,{"retry":2}')));
      final books = await engine.search('测试');
      expect(books.single.title, '测试书');
      expect(hits['/flaky'], 3);
      engine.dispose();
    });

    test('without retry a 503 surfaces immediately', () async {
      final engine = LegadoEngine(BookSource(sourceWith('/flaky')));
      await expectLater(
        engine.search('测试'),
        throwsA(isA<SourceHttpException>()),
      );
      expect(hits['/flaky'], 1);
      engine.dispose();
    });

    test('proxy option routes through the source proxy', () async {
      final engine = LegadoEngine(
        BookSource(
          sourceWith('/list,{"proxy":"http://proxy.test:$proxyPort"}'),
        ),
      );
      final books = await engine.search('测试');
      expect(books.single.title, '代理书');
      expect(proxyHits.single, contains('fixture.test'));
      expect(hits, isEmpty);
      engine.dispose();
    });

    test('private source proxy is rejected before any request', () async {
      final engine = LegadoEngine(
        BookSource(sourceWith('/list,{"proxy":"http://127.0.0.1:7890"}')),
      );
      await expectLater(
        engine.search('测试'),
        throwsA(
          isA<SourceRuleException>().having(
            (e) => e.message,
            'message',
            contains('安全'),
          ),
        ),
      );
      expect(hits, isEmpty);
      expect(proxyHits, isEmpty);
      engine.dispose();
    });

    test('webView + proxy together is a clear error', () async {
      final engine = LegadoEngine(
        BookSource(
          sourceWith(
            '/list,{"webView":true,"proxy":"http://proxy.test:$proxyPort"}',
          ),
        ),
        webViewHandler: (_) async => throw StateError('handler must not run'),
      );
      await expectLater(
        engine.search('测试'),
        throwsA(isA<SourceRuleException>()),
      );
      engine.dispose();
    });

    test('js option rewrites the URL before the request', () async {
      final engine = LegadoEngine(
        BookSource(
          sourceWith(r"""/old,{"js":"result.replace('/old','/search')"}"""),
        ),
      );
      final books = await engine.search('测试');
      expect(books.single.title, '测试书');
      expect(hits['/search'], 1);
      expect(hits['/old'], isNull);
      engine.dispose();
    }, skip: quickJsSkip);

    test('java.webView / webViewGetSource go through the handler', () async {
      final seen = <JsWebViewRequest>[];
      final engine = LegadoEngine(
        BookSource(
          sourceWith("@js:java.webView(null,'https://example.com/x',null)"),
        ),
        webViewHandler: (request) async {
          seen.add(request);
          return JsWebViewResult(url: request.url, body: '/search');
        },
      );
      final books = await engine.search('测试');
      expect(books.single.title, '测试书');
      expect(seen.single.url, 'https://example.com/x');
      engine.dispose();

      final engine2 = LegadoEngine(
        BookSource(
          sourceWith(
            "@js:String(java.webViewGetSource(null,"
            "'https://example.com/y',null,'items',null,0).body)",
          ),
        ),
        webViewHandler: (request) async {
          seen.add(request);
          return JsWebViewResult(url: request.url, body: '/search');
        },
      );
      final books2 = await engine2.search('测试');
      expect(books2.single.title, '测试书');
      expect(seen.last.sourceRegex, 'items');
      engine2.dispose();
    }, skip: quickJsSkip);
  });
}
