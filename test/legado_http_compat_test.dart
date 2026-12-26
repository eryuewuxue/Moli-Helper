import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/legado_js_bridge.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_network_guard.dart';

bool _hasQuickJsBridge() {
  if (!Platform.isWindows) return true;
  try {
    DynamicLibrary.open('quickjs_c_bridge.dll').close();
    return true;
  } catch (_) {
    return false;
  }
}

final Object? _quickJsSkip = _hasQuickJsBridge()
    ? null
    : 'quickjs_c_bridge.dll 不在 PATH（例如 D:\\FlClash）';

LegadoJs _js(JsAjaxCache cache) => LegadoJs(
  jsLib: '',
  sourceKey: 'http-compat-test',
  readVariable: () => '',
  writeVariable: (_) {},
  ajaxCache: cache,
  resolveAjaxUrl: (url) => url,
);

JsAjaxResponse _response(
  JsAjaxRequest request, {
  String body = 'BODY',
  int status = 200,
  Map<String, List<String>> headerValues = const {},
}) => JsAjaxResponse(
  url: request.url,
  statusCode: status,
  body: body,
  headers: <String, String>{
    for (final entry in headerValues.entries)
      if (entry.value.isNotEmpty) entry.key: entry.value.last,
  },
  headerValues: headerValues,
  reasonPhrase: status == 200 ? 'OK' : 'Failed',
  elapsedMilliseconds: 7,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SourceHttp compatibility', () {
    test('GBK headers/form/query, meta charset, raw hex and headers', () async {
      // flutter_test installs a mock HttpClient that returns HTTP 400; this
      // fixture talks to a real loopback server to exercise the wire codec.
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://fixture.test:${server.port}';
      final seen = <Map<String, dynamic>>[];
      server.listen((req) async {
        final rawBody = await req.fold<List<int>>(
          <int>[],
          (all, bytes) => all..addAll(bytes),
        );
        seen.add(<String, dynamic>{
          'uri': req.uri.toString(),
          'method': req.method,
          'body': latin1.decode(rawBody),
          'headers': <String, String>{
            for (final name in <String>[
              'content-type',
              'x-test',
              'accept-language',
            ])
              if (req.headers.value(name) != null)
                name: req.headers.value(name)!,
          },
        });
        final res = req.response;
        if (req.uri.path == '/gbk') {
          res.headers.set(
            HttpHeaders.contentTypeHeader,
            'text/html; charset=gbk',
          );
          res.add(gbk.encode('<html>中文响应</html>'));
        } else if (req.uri.path == '/meta') {
          res.headers.set(HttpHeaders.contentTypeHeader, 'text/html');
          res.add(
            gbk.encode(
              '<html><head><meta charset="gbk"></head><body>中文元标签</body></html>',
            ),
          );
        } else if (req.uri.path == '/raw') {
          res.headers.set(
            HttpHeaders.contentTypeHeader,
            'text/html; charset=gbk',
          );
          res.add(<int>[0x00, 0xff, 0x80, 0x41]);
        } else if (req.uri.path == '/cookies') {
          res.headers.add(HttpHeaders.setCookieHeader, 'a=1; Path=/');
          res.headers.add(HttpHeaders.setCookieHeader, 'b=2; Path=/');
          res.headers.set(HttpHeaders.contentTypeHeader, 'text/plain');
          res.write('cookies-ok');
        } else {
          res.headers.set(HttpHeaders.contentTypeHeader, 'text/plain');
          res.write('${req.method}:${req.uri}');
        }
        await res.close();
      });
      SourceHttp.networkGuard = SourceNetworkGuard(
        resolver: (host) async => <InternetAddress>[
          InternetAddress('93.184.216.34'),
        ],
        connector: (address, port) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, port),
      );
      try {
        final gbkText = await SourceHttp.request(base + '/gbk');
        expect(gbkText.body, '<html>中文响应</html>');
        expect(gbkText.contentType, 'text/html; charset=gbk');

        // A request-side charset must not override response-side decoding.
        final meta = await SourceHttp.request(
          base + '/meta',
          charset: 'latin1',
        );
        expect(meta.body, contains('中文元标签'));

        final raw = await SourceHttp.request(base + '/raw', responseType: '1');
        expect(raw.body, '00ff8041');
        expect(raw.hexBody, '00ff8041');
        expect(raw.bytes, <int>[0, 255, 128, 65]);
        expect(raw.contentType, 'text/html; charset=gbk');

        final form = await SourceHttp.request(
          base + '/post',
          method: 'POST',
          body: SourceHttp.encodeForm('a=中文 空格&b=北京', 'gbk'),
          charset: 'gbk',
          headers: <String, String>{'X-Test': 'form'},
        );
        expect(form.body, startsWith('POST:/post'));
        expect(seen.last['body'], 'a=%D6%D0%CE%C4+%BF%D5%B8%F1&b=%B1%B1%BE%A9');
        expect(
          seen.last['headers']['content-type'],
          'application/x-www-form-urlencoded',
        );
        expect(seen.last['headers']['x-test'], 'form');
        expect(seen.last['headers']['accept-language'], isNotNull);

        final query = await SourceHttp.request(
          SourceHttp.encodeUrlQuery(base + '/get?q=中文 空格&x=1', 'gbk'),
          charset: 'gbk',
        );
        expect(seen.last['uri'], '/get?q=%D6%D0%CE%C4%20%BF%D5%B8%F1&x=1');
        expect(query.body, startsWith('GET:/get'));

        final head = await SourceHttp.request(base + '/head', method: 'HEAD');
        expect(head.statusCode, 200);
        expect(head.body, isEmpty);
        expect(seen.last['method'], 'HEAD');

        final cookies = await SourceHttp.request(base + '/cookies');
        expect(cookies.headers['set-cookie'], contains('b=2'));
        expect(cookies.headerValues['set-cookie'], hasLength(2));

        await expectLater(
          SourceHttp.request('http://127.0.0.1:${server.port}/gbk'),
          throwsA(isA<SourceHttpException>()),
        );
      } finally {
        await server.close(force: true);
        SourceHttp.networkGuard = SourceNetworkGuard();
        HttpOverrides.global = previousOverrides;
      }
    });
  });

  group('Legado JS HTTP bridge', () {
    test(
      'ajax failure returns error text; connect returns StrResponse',
      () async {
        final cache = JsAjaxCache();
        final js = _js(cache);
        try {
          final ajaxError = await runWithAjaxReplay(
            () async => js.eval("java.ajax('https://e.test/fail')"),
            cache: cache,
            fetcher: (request) async => throw SourceHttpException('boom'),
          );
          expect(ajaxError, 'boom');

          final connect = await runWithAjaxReplay(
            () async => js.eval('''
            (function () {
              var r = java.connect('https://e.test/connect-fail');
              return [r.isSuccessful(), r.code(), r.code, r.message(), r.body,
                r.raw().successful, r.raw().message].join('|');
            })()
          '''),
            cache: cache,
            fetcher: (request) async => throw SourceHttpException('boom'),
          );
          expect(connect, 'true|200|200|OK|boom|true|OK');
        } finally {
          js.dispose();
        }
      },
    );

    test('ajax/connect numeric timeout and JSON string options', () async {
      final cache = JsAjaxCache();
      final js = _js(cache);
      final requests = <JsAjaxRequest>[];
      try {
        Future<JsAjaxResponse> fetch(JsAjaxRequest request) async {
          requests.add(request);
          return _response(request, body: 'OK-RAW');
        }

        final timeout = await runWithAjaxReplay(
          () async => js.eval("java.ajax('https://e.test/timeout', 5432)"),
          cache: cache,
          fetcher: fetch,
        );
        expect(timeout, 'OK-RAW');
        expect(requests.single.timeoutMs, 5432);
        expect(requests.single.method, 'GET');
        expect(requests.single.responseType, isNull);

        final options = await runWithAjaxReplay(
          () async => js.eval('''
            java.ajax('https://e.test/options', '{"method":"POST","body":"a=中文 空格","charset":"gbk","headers":{"X-Test":"yes"}}', 4100)
          '''),
          cache: cache,
          fetcher: fetch,
        );
        expect(options, 'OK-RAW');
        expect(requests.last.method, 'POST');
        expect(requests.last.timeoutMs, 4100);
        expect(requests.last.charset, 'gbk');
        expect(requests.last.body, 'a=%D6%D0%CE%C4+%BF%D5%B8%F1');
        expect(requests.last.headers['X-Test'], 'yes');
        expect(
          requests.last.headers['Content-Type'],
          'application/x-www-form-urlencoded',
        );
      } finally {
        js.dispose();
      }
    });

    test('get/post/head use Jsoup response API and default timeouts', () async {
      final cache = JsAjaxCache();
      final js = _js(cache);
      final requests = <JsAjaxRequest>[];
      try {
        Future<JsAjaxResponse> fetch(JsAjaxRequest request) async {
          requests.add(request);
          return _response(
            request,
            body: request.method == 'HEAD' ? '' : '${request.method}-BODY',
            headerValues: <String, List<String>>{
              'Content-Type': <String>['text/plain; charset=utf-8'],
              'Set-Cookie': <String>['a=1; Path=/', 'b=2; Path=/'],
            },
          );
        }

        final get = await runWithAjaxReplay(
          () async => js.eval('''
            (function () {
              var r = java.get('https://e.test/get', {'X-Test': 'g'}, 2222);
              return [r.statusCode(), r.statusMessage(), r.body(), r.header('Content-Type'),
                r.headers().get('Content-Type'), r.headers()['Content-Type'],
                r.charset(), r.cookie('a'), r.cookies().get('b'), r.url(), r.method(),
                r.hasHeader('X-Test'), r.bodyAsBytes().length].join('|');
            })()
          '''),
          cache: cache,
          fetcher: fetch,
        );
        expect(
          get,
          '200|OK|GET-BODY|text/plain; charset=utf-8|text/plain; charset=utf-8|'
          'text/plain; charset=utf-8|utf-8|1|2|https://e.test/get|GET|false|8',
        );
        expect(requests.last.kind, 'get');
        expect(requests.last.method, 'GET');
        expect(requests.last.timeoutMs, 2222);
        expect(requests.last.headers['X-Test'], 'g');

        final post = await runWithAjaxReplay(
          () async => js.eval('''
            (function () {
              var r = java.post('https://e.test/post', 'a=中文 空格&b=x', {charset: 'gbk', headers: {'X-Post': 'p'}});
              return r.statusCode() + '|' + r.body();
            })()
          '''),
          cache: cache,
          fetcher: fetch,
        );
        expect(post, '200|POST-BODY');
        expect(requests.last.kind, 'post');
        expect(requests.last.method, 'POST');
        expect(requests.last.timeoutMs, 30000);
        expect(requests.last.charset, 'gbk');
        expect(requests.last.body, 'a=%D6%D0%CE%C4+%BF%D5%B8%F1&b=x');
        expect(requests.last.headers['X-Post'], 'p');
        expect(
          requests.last.headers['Content-Type'],
          'application/x-www-form-urlencoded',
        );

        final head = await runWithAjaxReplay(
          () async => js.eval('''
            (function () {
              var r = java.head('https://e.test/head');
              return [r.statusCode(), r.body(), r.method(), r.cookie('a')].join('|');
            })()
          '''),
          cache: cache,
          fetcher: fetch,
        );
        expect(head, '200||HEAD|1');
        expect(requests.last.kind, 'head');
        expect(requests.last.method, 'HEAD');
        expect(requests.last.timeoutMs, 30000);
      } finally {
        js.dispose();
      }
    });

    test('get failure throws into JS, unlike ajax/connect', () async {
      final cache = JsAjaxCache();
      final js = _js(cache);
      try {
        await expectLater(
          runWithAjaxReplay(
            () async => js.eval("java.get('https://e.test/get-fail')"),
            cache: cache,
            fetcher: (request) async => throw SourceHttpException('boom'),
          ),
          throwsA(
            isA<LegadoJsException>().having(
              (error) => error.message,
              'message',
              contains('boom'),
            ),
          ),
        );
      } finally {
        js.dispose();
      }
    });

    test('bindResponse supports both StrResponse methods and old fields', () async {
      final js = LegadoJs(
        jsLib: '',
        sourceKey: 'binding-test',
        readVariable: () => '',
        writeVariable: (_) {},
      );
      try {
        final response = JsAjaxResponse(
          url: 'https://e.test/me',
          statusCode: 200,
          body: '{"ok":true}',
          headers: const <String, String>{
            'Content-Type': 'application/json',
            'X-Test': 'yes',
          },
          reasonPhrase: 'OK',
          elapsedMilliseconds: 12,
        );
        final result = js.eval(
          '''
          (function () {
            var before = [result.isSuccessful(), result.code(), result.message(),
              result.headers().get('X-Test'), result.headers().get('content-type'), result.body,
              result.statusCode, result.headers['x-test']].join('|');
            result.body = '{"ok":false}';
            return before + '::' + String(result.body);
          })()
        ''',
          bindings: <String, dynamic>{'result': js.bindResponse(response)},
        );
        expect(
          result,
          'true|200|OK|yes|application/json|{"ok":true}|200|yes::{"ok":false}',
        );
      } finally {
        js.dispose();
      }
    }, skip: _quickJsSkip);
  });
}
