import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/system_proxy.dart';

/// 通用 Web API 层（fetch/Headers/URL/localStorage/console/定时器/
/// crypto 等）+ setCookie host 维度 + fetch 经本地服务器实测。
void main() {
  late HttpServer server;
  late String base;

  setUp(() async {
    // 明确无系统代理，避免通道/环境干扰本地服务器请求。
    SystemProxy.debugSetInfo(const SystemProxyInfo());
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://${server.address.host}:${server.port}';
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      switch (req.uri.path) {
        case '/json':
          req.response.headers.contentType = ContentType.json;
          req.response.headers.set('x-foo', 'bar');
          req.response.write(jsonEncode({'hello': 'world'}));
        case '/echo':
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'method': req.method,
              'body': body,
              'cookie': req.headers.value(HttpHeaders.cookieHeader) ?? '',
              'ua': req.headers.value(HttpHeaders.userAgentHeader) ?? '',
              'contentType': req.headers.contentType?.toString() ?? '',
              'xTest': req.headers.value('x-test') ?? '',
            }),
          );
        case '/redirect':
          req.response.statusCode = 302;
          req.response.headers.set(HttpHeaders.locationHeader, '/json');
        case '/setcookie':
          req.response.headers.add(
            HttpHeaders.setCookieHeader,
            'srv=1; Path=/',
          );
          req.response.write('ok');
        default:
          req.response.statusCode = 404;
          req.response.write('nope');
      }
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    SystemProxy.resetForTest();
  });

  ExtensionRuntime makeRuntime(
    String script, {
    required String Function() readBacking,
    required void Function(String) writeBacking,
    bool allowNetwork = true,
  }) {
    return ExtensionRuntime(
      InstalledExtension(
        config: const ExtensionConfig(
          id: 'com.test.webapi',
          name: 'WebAPI 测试',
          version: '1.0.0',
          type: 'book',
        ),
        script: script,
      ),
      loadStorage: () async {
        final raw = readBacking();
        if (raw.isEmpty) return {};
        return (jsonDecode(raw) as Map).cast<String, dynamic>();
      },
      saveStorage: (map) async => writeBacking(jsonEncode(map)),
      allowNetwork: allowNetwork,
    );
  }

  /// 单实例便捷构造（backing 在闭包里）。
  ExtensionRuntime runtimeFor(String script, {bool allowNetwork = true}) {
    var backing = '';
    return makeRuntime(
      script,
      readBacking: () => backing,
      writeBacking: (v) => backing = v,
      allowNetwork: allowNetwork,
    );
  }

  const header = '''
var config = {id:"com.test.webapi",name:"WebAPI 测试",version:"1.0.0",type:"book"};
function search(k,p){return [];}
function getChapters(i){return [];}
function getContent(c,i){return "";}
''';

  test('fetch 全件：GET/POST/Headers/404/重定向/arrayBuffer', () async {
    final runtime = runtimeFor('''
$header
async function probe() {
  var out = {};
  var res = await fetch("$base/json");
  out.status = res.status;
  out.ok = res.ok;
  out.url = res.url;
  out.foo = res.headers.get("X-Foo");
  out.json = await res.json();
  var res2 = await fetch("$base/json");
  out.text = await res2.text();
  var post = await fetch("$base/echo", {
    method: "POST",
    body: new URLSearchParams({ q: "a b", page: "2" })
  });
  out.post = await post.json();
  var hdrs = new Headers({ "x-test": "yes" });
  hdrs.append("x-test", "more");
  var post2 = await fetch("$base/echo", {
    method: "post", headers: hdrs, body: "raw-body"
  });
  out.post2 = await post2.json();
  var missing = await fetch("$base/missing");
  out.missing = { status: missing.status, ok: missing.ok,
    body: await missing.text() };
  var redir = await fetch("$base/redirect");
  out.redir = { status: redir.status, url: redir.url,
    redirected: redir.redirected, json: await redir.json() };
  var manual = await fetch("$base/redirect", { redirect: "manual" });
  out.manual = { status: manual.status,
    location: manual.headers.get("location") };
  var bytes = new Uint8Array(await (await fetch("$base/json")).arrayBuffer());
  out.byteLen = bytes.length;
  out.firstByte = bytes[0];
  return out;
}
''');
    final out = await runtime.call('probe', []) as Map;
    expect(out['status'], 200);
    expect(out['ok'], isTrue);
    expect(out['url'], '$base/json');
    expect(out['foo'], 'bar');
    expect((out['json'] as Map)['hello'], 'world');
    expect(out['text'], contains('hello'));
    final post = out['post'] as Map;
    expect(post['method'], 'POST');
    expect(post['body'], 'q=a+b&page=2');
    expect(post['contentType'], contains('application/x-www-form-urlencoded'));
    final post2 = out['post2'] as Map;
    expect(post2['body'], 'raw-body');
    expect(post2['xTest'], 'yes, more');
    // 默认 UA 是浏览器 UA，不是 Dart/x.y (dart:io)
    expect(post['ua'], contains('Mozilla/5.0'));
    expect(post['ua'], isNot(contains('Dart/')));
    expect((out['missing'] as Map)['status'], 404);
    expect((out['missing'] as Map)['ok'], isFalse);
    expect((out['missing'] as Map)['body'], 'nope');
    final redir = out['redir'] as Map;
    expect(redir['url'], '$base/json');
    expect(redir['redirected'], isTrue);
    expect((out['manual'] as Map)['status'], 302);
    expect((out['manual'] as Map)['location'], '/json');
    expect(out['byteLen'], greaterThan(0));
    expect(out['firstByte'], 0x7b); // '{'
    // HTTP 日志注明直连与 UA
    final httpLogs = runtime.logs
        .map((e) => e.message)
        .where((m) => m.startsWith('HTTP '))
        .toList();
    expect(httpLogs, isNotEmpty);
    expect(httpLogs.first, contains('直连'));
    expect(httpLogs.first, contains('UA: Mozilla/5.0'));
    runtime.dispose();
  });

  test(
    'Headers/URL/URLSearchParams/TextEncoder/Decoder/atob/btoa/console',
    () async {
      final runtime = runtimeFor('''
$header
function probe() {
  var out = {};
  var h = new Headers([["X-A", "1"], ["x-a", "2"]]);
  h.set("Content-Type", "text/plain");
  out.hGet = h.get("x-a");
  out.hHas = h.has("CONTENT-TYPE");
  h.delete("x-a");
  out.hAfterDelete = h.get("x-a");
  out.hEntries = Array.from(h.entries());
  var u = new URL("https://Example.COM:443/a/b/../c?q=1&q=2&name=%E4%B8%AD#frag");
  out.url = { href: u.href, protocol: u.protocol, host: u.host,
    hostname: u.hostname, port: u.port, pathname: u.pathname,
    search: u.search, hash: u.hash, origin: u.origin,
    q: u.searchParams.get("q"), qAll: u.searchParams.getAll("q"),
    name: u.searchParams.get("name") };
  u.searchParams.set("q", "9");
  u.searchParams.append("x", "a b");
  out.urlAfter = u.href;
  out.relative = new URL("../d?y=1", "https://ex.com/a/b/c").href;
  try { new URL("not a url"); out.invalid = "no-throw"; }
  catch (e) { out.invalid = e.name; }
  var usp = new URLSearchParams("?a=1&b=hello+world&a=2");
  out.usp = { a: usp.get("a"), b: usp.get("b"), has: usp.has("b"),
    size: usp.size, str: usp.toString() };
  usp.delete("a");
  usp.set("b", "x y");
  out.uspAfter = usp.toString();
  var enc = new TextEncoder().encode("中文a");
  out.encBytes = Array.from(enc);
  out.decRoundtrip = new TextDecoder().decode(enc);
  out.decInvalid = new TextDecoder().decode(new Uint8Array([0xff, 0x41]));
  try { new TextDecoder("gbk"); out.decGbk = "no-throw"; }
  catch (e) { out.decGbk = e.name; }
  out.b64 = btoa("hello");
  out.b64Back = atob("aGVsbG8=");
  try { btoa("中文"); out.btoaCn = "no-throw"; }
  catch (e) { out.btoaCn = e.message; }
  try { atob("!!!"); out.atobBad = "no-throw"; }
  catch (e) { out.atobBad = e.message; }
  console.log("hello-console", { a: 1 });
  console.warn("careful");
  console.error(new Error("boom"));
  return out;
}
''');
      final out = await runtime.call('probe', []) as Map;
      expect(out['hGet'], '1, 2');
      expect(out['hHas'], isTrue);
      expect(out['hAfterDelete'], isNull);
      expect(out['hEntries'], [
        ['content-type', 'text/plain'],
      ]);
      final url = out['url'] as Map;
      expect(
        url['href'],
        'https://example.com/a/c?q=1&q=2&name=%E4%B8%AD#frag',
      );
      expect(url['protocol'], 'https:');
      expect(url['host'], 'example.com');
      expect(url['hostname'], 'example.com');
      expect(url['port'], '');
      expect(url['pathname'], '/a/c');
      expect(url['search'], '?q=1&q=2&name=%E4%B8%AD');
      expect(url['hash'], '#frag');
      expect(url['origin'], 'https://example.com');
      expect(url['q'], '1');
      expect(url['qAll'], ['1', '2']);
      expect(url['name'], '中');
      expect(out['urlAfter'], contains('q=9'));
      expect(out['urlAfter'], contains('x=a+b'));
      expect(out['urlAfter'], isNot(contains('q=1')));
      expect(out['relative'], 'https://ex.com/a/d?y=1');
      expect(out['invalid'], 'TypeError');
      final usp = out['usp'] as Map;
      expect(usp['a'], '1');
      expect(usp['b'], 'hello world');
      expect(usp['has'], isTrue);
      expect(usp['size'], 3);
      expect(usp['str'], 'a=1&b=hello+world&a=2');
      expect(out['uspAfter'], 'b=x+y');
      expect(out['encBytes'], [0xe4, 0xb8, 0xad, 0xe6, 0x96, 0x87, 0x61]);
      expect(out['decRoundtrip'], '中文a');
      expect(out['decInvalid'], '�A');
      expect(out['decGbk'], 'RangeError');
      expect(out['b64'], 'aGVsbG8=');
      expect(out['b64Back'], 'hello');
      expect(out['btoaCn'], contains('InvalidCharacterError'));
      expect(out['atobBad'], contains('InvalidCharacterError'));
      final messages = runtime.logs.map((e) => e.message).toList();
      expect(
        messages.any((m) => m.contains('console.log: hello-console {"a":1}')),
        isTrue,
      );
      expect(messages.any((m) => m.contains('console.warn: careful')), isTrue);
      expect(
        messages.any((m) => m.contains('console.error:') && m.contains('boom')),
        isTrue,
      );
      runtime.dispose();
    },
  );

  test('setTimeout/setInterval/clearTimeout（宿主 timer）', () async {
    final runtime = runtimeFor('''
$header
async function probe() {
  var order = [];
  await new Promise(function (res) {
    setTimeout(function (a) { order.push("t" + a); res(); }, 10, 1);
  });
  var n = 0;
  var iv = setInterval(function () { n++; if (n >= 3) clearInterval(iv); }, 5);
  var cancelled = false;
  var id = setTimeout(function () { cancelled = true; }, 5);
  clearTimeout(id);
  await new Promise(function (res) { setTimeout(res, 80); });
  return { order: order, n: n, cancelled: cancelled };
}
''');
    final out = await runtime.call('probe', []) as Map;
    expect(out['order'], ['t1']);
    expect(out['n'], 3);
    expect(out['cancelled'], isFalse);
    runtime.dispose();
  });

  test('crypto.getRandomValues/randomUUID/subtle.digest', () async {
    final runtime = runtimeFor('''
$header
async function probe() {
  var arr = new Uint8Array(16);
  var ret = crypto.getRandomValues(arr);
  var buf = await crypto.subtle.digest("SHA-256",
    new TextEncoder().encode("abc"));
  var hex = Array.from(new Uint8Array(buf)).map(function (b) {
    return b.toString(16).padStart(2, "0");
  }).join("");
  var buf1 = await crypto.subtle.digest({ name: "SHA-1" }, "abc");
  var hex1 = Array.from(new Uint8Array(buf1)).map(function (b) {
    return b.toString(16).padStart(2, "0");
  }).join("");
  var bad = "";
  try { await crypto.subtle.digest("SHA-999", "abc"); }
  catch (e) { bad = e.message; }
  return { same: ret === arr, len: arr.length, hex: hex, hex1: hex1,
    uuid: crypto.randomUUID(), bad: bad };
}
''');
    final out = await runtime.call('probe', []) as Map;
    expect(out['same'], isTrue);
    expect(out['len'], 16);
    expect(
      out['hex'],
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(out['hex1'], 'a9993e364706816aba3e25717850c26c9cd0d89d');
    expect(
      out['uuid'],
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
    expect(out['bad'], contains('不支持算法'));
    runtime.dispose();
  });

  test('localStorage 同步读写 + 跨运行时实例持久化（种子预载）', () async {
    var backing = '';
    final script =
        '''
$header
var bootValue = localStorage.getItem("boot");
function probeSet() {
  localStorage.setItem("boot", "hello");
  localStorage.setItem("n", 42);
  localStorage.setItem("gone", "x");
  localStorage.removeItem("gone");
  return { len: localStorage.length, n: localStorage.getItem("n"),
    gone: localStorage.getItem("gone"), key0: localStorage.key(0) };
}
function probeGet() {
  return { bootAtLoad: bootValue, boot: localStorage.getItem("boot"),
    n: localStorage.getItem("n"), len: localStorage.length };
}
function probeClear() {
  localStorage.clear();
  return localStorage.length;
}
''';
    final first = makeRuntime(
      script,
      readBacking: () => backing,
      writeBacking: (v) => backing = v,
    );
    final setOut = await first.call('probeSet', []) as Map;
    expect(setOut['len'], 2);
    expect(setOut['n'], '42'); // 字符串值
    expect(setOut['gone'], isNull);
    expect(setOut['key0'], 'boot');
    await first.flushStorage();
    expect(backing, contains('__localStorage'));
    expect(backing, contains('hello'));
    first.dispose();

    final second = makeRuntime(
      script,
      readBacking: () => backing,
      writeBacking: (v) => backing = v,
    );
    final getOut = await second.call('probeGet', []) as Map;
    // 顶层 bootValue 在脚本加载时同步读到种子
    expect(getOut['bootAtLoad'], 'hello');
    expect(getOut['boot'], 'hello');
    expect(getOut['n'], '42');
    expect(getOut['len'], 2);
    expect(await second.call('probeClear', []), 0);
    await second.flushStorage();
    second.dispose();

    final third = makeRuntime(
      script,
      readBacking: () => backing,
      writeBacking: (v) => backing = v,
    );
    final cleared = await third.call('probeGet', []) as Map;
    expect(cleared['boot'], isNull);
    expect(cleared['len'], 0);
    third.dispose();
  });

  test('setCookie host 维度：完整 URL 设置、其它路径发出；旧 key 兼容', () async {
    final runtime = runtimeFor('''
$header
async function probe() {
  await moli.http.setCookie("$base/some/path?x=1", "__cn_v=abc123");
  var echo = await (await fetch("$base/echo")).json();
  var got = await moli.http.getCookie("$base/other");
  await fetch("$base/setcookie");
  var echo2 = await (await fetch("$base/echo")).json();
  return { cookie: echo.cookie, got: got, cookie2: echo2.cookie };
}
''');
    final out = await runtime.call('probe', []) as Map;
    expect(out['cookie'], contains('__cn_v=abc123'));
    expect(out['got'], contains('__cn_v=abc123'));
    // 服务端 Set-Cookie 合并进 jar，不冲掉 __cn_v
    expect(out['cookie2'], contains('__cn_v=abc123'));
    expect(out['cookie2'], contains('srv=1'));
    runtime.dispose();

    // 旧版完整 URL key 的 jar 仍能发出
    var backing = jsonEncode({
      '__cookies': {'$base/login': '__cn_v=legacy'},
    });
    final legacy = makeRuntime(
      '''
$header
async function probe() {
  var echo = await (await fetch("$base/echo")).json();
  return echo.cookie;
}
''',
      readBacking: () => backing,
      writeBacking: (v) => backing = v,
    );
    expect(await legacy.call('probe', []), contains('__cn_v=legacy'));
    legacy.dispose();
  });

  test('导入禁网阶段 fetch 同样禁止；moli.http 旧 API 兼容', () async {
    final noNet = runtimeFor('''
$header
async function probe() {
  try { await fetch("$base/json"); return "no-throw"; }
  catch (e) { return e.message; }
}
''', allowNetwork: false);
    expect(await noNet.call('probe', []), contains('禁止网络'));
    noNet.dispose();

    final runtime = runtimeFor('''
$header
async function probe() {
  var res = await moli.http.get("$base/json");
  return { status: res.status, hello: res.json().hello,
    text: res.text(), url: res.url };
}
''');
    final out = await runtime.call('probe', []) as Map;
    expect(out['status'], 200);
    expect(out['hello'], 'world');
    expect(out['url'], '$base/json');
    runtime.dispose();
  });
}
