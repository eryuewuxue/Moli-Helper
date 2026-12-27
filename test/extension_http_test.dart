import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_http.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/system_proxy.dart';

/// 原生 OkHttp 通道协议 + 运行时优先原生/不可用回退 Dart +
/// 403 响应体入诊断日志。真机 OkHttp 本体云端跑不了，通道
/// 协议用注入传输验证，Dart 回退用本地服务器实测。
void main() {
  tearDown(() {
    ExtensionHttp.resetForTest();
    SystemProxy.resetForTest();
  });

  test('通道入参编码：method/headers/body/代理/超时', () {
    final args = ExtensionHttpRequest(
      method: 'POST',
      url: Uri.parse('https://ixdzs.tw/hot/?page=1'),
      headers: const {'User-Agent': 'okhttp/4.12.0', 'Cookie': 'a=1'},
      bodyBytes: utf8.encode('q=斗破'),
      timeoutMs: 12345,
      followRedirects: false,
      proxyHost: '127.0.0.1',
      proxyPort: 7890,
      proxyType: 'http',
    ).toChannelArgs();
    expect(args['method'], 'POST');
    expect(args['url'], 'https://ixdzs.tw/hot/?page=1');
    expect((args['headers'] as Map)['User-Agent'], 'okhttp/4.12.0');
    expect(utf8.decode(base64Decode(args['bodyBase64'] as String)), 'q=斗破');
    expect(args['timeoutMs'], 12345);
    expect(args['followRedirects'], false);
    expect(args['proxyHost'], '127.0.0.1');
    expect(args['proxyPort'], 7890);
    expect(args['proxyType'], 'http');

    final direct = ExtensionHttpRequest(
      method: 'GET',
      url: Uri.parse('https://example.com/'),
    ).toChannelArgs();
    expect(direct.containsKey('proxyHost'), isFalse);
    expect(direct.containsKey('bodyBase64'), isFalse);
  });

  test('通道返回解码：多值头/set-cookie/重定向/引擎', () {
    final response = ExtensionHttpResponse.fromChannel({
      'status': 200,
      'statusText': 'OK',
      'headers': {
        'Content-Type': ['text/html; charset=utf-8'],
        'set-cookie': ['a=1; Path=/', 'b=2; Path=/'],
      },
      'bodyBase64': base64Encode(utf8.encode('正文')),
      'url': 'https://ixdzs.tw/hot/',
      'redirected': true,
      'engine': 'okhttp',
    });
    expect(response.status, 200);
    expect(response.header('content-type'), 'text/html; charset=utf-8');
    expect(response.setCookies, ['a=1; Path=/', 'b=2; Path=/']);
    expect(utf8.decode(response.bodyBytes), '正文');
    expect(response.redirected, isTrue);
    expect(response.engine, 'okhttp');
    expect(
      () => ExtensionHttpResponse.fromChannel({'bodyBase64': ''}),
      throwsA(isA<ExtensionHttpException>()),
    );
  });

  test('ProxyRoute 指令解析为原生代理参数', () {
    expect(proxyFromDirective('PROXY 127.0.0.1:7890'), (
      host: '127.0.0.1',
      port: 7890,
    ));
    expect(proxyFromDirective('DIRECT'), isNull);
    expect(proxyFromDirective('PROXY bad'), isNull);
    expect(proxyFromDirective('PROXY host:99999'), isNull);
  });

  ExtensionRuntime runtimeFor(String script, Map<String, dynamic> backing) {
    return ExtensionRuntime(
      InstalledExtension(
        config: const ExtensionConfig(
          id: 'com.test.http',
          name: 'HTTP 测试',
          version: '1.0.0',
          type: 'book',
        ),
        script: script,
      ),
      loadStorage: () async => backing,
      saveStorage: (map) async {
        final copy = Map<String, dynamic>.of(map);
        backing
          ..clear()
          ..addAll(copy);
      },
    );
  }

  const header = '''
var config = {id:"com.test.http",name:"HTTP 测试",version:"1.0.0",type:"book"};
function search(k,p){return [];}
function getChapters(i){return [];}
function getContent(c,i){return "";}
''';

  test('运行时优先原生通道：UA/cookie 透传、set-cookie 收 jar、日志记引擎', () async {
    SystemProxy.debugSetInfo(
      const SystemProxyInfo(
        host: '127.0.0.1',
        port: 7890,
        source: '系统网络代理',
        type: 'http',
      ),
    );
    ExtensionHttpRequest? seen;
    ExtensionHttp.debugTransport = (request) async {
      seen = request;
      return ExtensionHttpResponse(
        status: 200,
        statusText: 'OK',
        headers: const {
          'content-type': ['text/html; charset=utf-8'],
          'set-cookie': ['srv=9; Path=/'],
        },
        bodyBytes: utf8.encode('<html>ok</html>'),
        url: request.url,
        redirected: false,
        engine: 'okhttp',
      );
    };
    final backing = <String, dynamic>{
      '__cookies': {'ixdzs.tw': '__cn_v=abc'},
    };
    final runtime = runtimeFor('''
$header
async function probe() {
  var res = await fetch("https://ixdzs.tw/hot/?page=1", {
    headers: { "User-Agent": "okhttp/4.12.0" }
  });
  return { status: res.status, body: await res.text() };
}
''', backing);
    final out = await runtime.call('probe', []) as Map;
    expect(out['status'], 200);
    expect(out['body'], '<html>ok</html>');
    expect(seen, isNotNull);
    expect(
      seen!.headers.entries
          .firstWhere((e) => e.key.toLowerCase() == 'user-agent')
          .value,
      'okhttp/4.12.0',
    );
    expect(seen!.headers['Cookie'], '__cn_v=abc');
    expect(seen!.proxyHost, '127.0.0.1');
    expect(seen!.proxyPort, 7890);
    final jar = backing['__cookies'] as Map;
    expect(jar['ixdzs.tw'], contains('__cn_v=abc'));
    expect(jar['ixdzs.tw'], contains('srv=9'));
    expect(
      runtime.logs.any((e) => e.message.contains('okhttp')),
      isTrue,
      reason: '日志应注明传输引擎',
    );
    runtime.dispose();
  });

  test('403 响应体完整入诊断日志', () async {
    SystemProxy.debugSetInfo(const SystemProxyInfo());
    const challenge = '403 Forbidden __cn_v challenge script here';
    ExtensionHttp.debugTransport = (request) async => ExtensionHttpResponse(
      status: 403,
      statusText: 'Forbidden',
      headers: const {
        'content-type': ['text/html'],
      },
      bodyBytes: utf8.encode(challenge),
      url: request.url,
      redirected: false,
      engine: 'okhttp',
    );
    final runtime = runtimeFor('''
$header
async function probe() {
  var res = await fetch("https://ixdzs.tw/hot/?page=1");
  return res.status;
}
''', {});
    expect(await runtime.call('probe', []), 403);
    expect(
      runtime.logs.any(
        (e) => e.message.contains('403 响应体') && e.message.contains(challenge),
      ),
      isTrue,
    );
    runtime.dispose();
  });

  test('原生通道不可用回退 Dart 本地服务器', () async {
    SystemProxy.debugSetInfo(const SystemProxyInfo());
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({'ua': req.headers.value(HttpHeaders.userAgentHeader)}),
      );
      await req.response.close();
    });
    ExtensionHttp.debugTransport = (request) async =>
        throw const ExtensionHttpUnavailable('通道未注册');
    final runtime = runtimeFor('''
$header
async function probe() {
  var res = await fetch("http://${server.address.host}:${server.port}/x");
  return await res.json();
}
''', {});
    final out = await runtime.call('probe', []) as Map;
    expect(out['ua'], ExtensionRuntime.defaultUserAgent);
    expect(runtime.logs.any((e) => e.message.contains('dart')), isTrue);
    runtime.dispose();
  });

  test('原生网络错误不回退、错误原文透传', () async {
    SystemProxy.debugSetInfo(const SystemProxyInfo());
    ExtensionHttp.debugTransport = (request) async =>
        throw const ExtensionHttpException(
          'SocketTimeoutException：timeout',
          code: 'network',
        );
    final runtime = runtimeFor('''
$header
async function probe() {
  var res = await fetch("https://ixdzs.tw/hot/");
  return res.status;
}
''', {});
    await expectLater(
      runtime.call('probe', []),
      throwsA(
        predicate((e) => '$e'.contains('SocketTimeoutException'), '错误应含原生原文'),
      ),
    );
    runtime.dispose();
  });
}
