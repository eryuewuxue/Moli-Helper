import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_http.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/system_proxy.dart';

/// batch257：TextDecoder GBK、DOMParser/选择器、调试逐阶段
/// 原始响应。已做项（扩展+ storage/桥接/动态图片、openUrl
/// Cookie 回读）不重复。
void main() {
  tearDown(() {
    ExtensionHttp.resetForTest();
    SystemProxy.resetForTest();
  });

  ExtensionRuntime runtimeFor(String script) {
    final backing = <String, dynamic>{};
    return ExtensionRuntime(
      InstalledExtension(
        config: const ExtensionConfig(
          id: 'com.test.b257',
          name: '测试',
          version: '1.0.0',
          type: 'book',
        ),
        script: script,
      ),
      loadStorage: () async => backing,
      saveStorage: (map) async {
        backing
          ..clear()
          ..addAll(map);
      },
    );
  }

  const header = '''
var config = {id:"com.test.b257",name:"测试",version:"1.0.0",type:"book"};
function search(k,p){return [];}
function getChapters(i){return [];}
function getContent(c,i){return "";}
''';

  test('TextDecoder gbk/gb2312/gb18030 解码与 fatal', () async {
    final bytes = gbk.encode('中文小说《测试》');
    final b64 = base64Encode(bytes);
    final runtime = runtimeFor('''
$header
function probe() {
  var raw = Uint8Array.from(atob("$b64"), function (c) { return c.charCodeAt(0); });
  var out = {
    gbk: new TextDecoder("gbk").decode(raw),
    gb2312: new TextDecoder("gb2312").decode(raw.buffer),
    gb18030: new TextDecoder("gb18030").encoding,
    utf8: new TextDecoder().decode(new TextEncoder().encode("abc"))
  };
  try { new TextDecoder("big5"); out.big5 = "no-throw"; }
  catch (e) { out.big5 = String(e.message || e); }
  try {
    new TextDecoder("gbk", { fatal: true }).decode(new Uint8Array([0xff, 0xfe, 0x41]));
    out.fatal = "no-throw";
  } catch (e) { out.fatal = "threw"; }
  out.malformed = new TextDecoder("gbk").decode(new Uint8Array([0x41, 0xff]));
  return out;
}
''');
    final out = await runtime.call('probe', []) as Map;
    expect(out['gbk'], '中文小说《测试》');
    expect(out['gb2312'], '中文小说《测试》');
    expect(out['gb18030'], 'gbk');
    expect(out['utf8'], 'abc');
    expect(out['big5'], contains('只支持'));
    expect(out['fatal'], 'threw');
    expect(out['malformed'], contains('A'));
    runtime.dispose();
  });

  test('DOMParser 解析与选择器子集', () async {
    final runtime = runtimeFor(r'''
var config = {id:"com.test.b257",name:"测试",version:"1.0.0",type:"book"};
function search(k,p){return [];}
function getChapters(i){return [];}
function getContent(c,i){return "";}
function probe() {
  var html = '<html><head><title>T &amp; X</title></head><body>' +
    '<div id="list" class="wrap main">' +
    '<a class="item hot" href="/book/1" data-id="1">第一<em>章</em></a>' +
    '<a class="item" href="/book/2">第二章</a>' +
    '<span class="item">第三</span>' +
    '<ul><li>一<li>二<li class="on">三</ul>' +
    '<p>段1<p>段2<img src="a.jpg"><input disabled></div>' +
    '<div id="foot">尾</div></body></html>';
  var doc = new DOMParser().parseFromString(html, "text/html");
  return {
    title: doc.title,
    desc: doc.querySelectorAll("#list .item").length,
    child: doc.querySelectorAll("#list > a.item").length,
    href: doc.querySelector("a.hot").getAttribute("href"),
    data: doc.querySelector('a[data-id="1"]').dataset.id,
    text: doc.querySelector('a[data-id="1"]').textContent,
    prefix: doc.querySelectorAll('a[href^="/book/"]').length,
    li: doc.querySelectorAll("li").length,
    nth: doc.querySelector("li:nth-child(2)").textContent,
    odd: doc.querySelectorAll("li:nth-child(odd)").length,
    notA: doc.querySelectorAll(".item:not(a)").length,
    adjacent: doc.querySelector("a + a").textContent,
    sibling: doc.querySelectorAll("a ~ span").length,
    byId: doc.getElementById("foot").textContent,
    p: doc.querySelectorAll("p").length,
    img: doc.body.querySelector("img").src,
    disabled: !!doc.querySelector("input:disabled"),
    closest: doc.querySelector(".hot").closest("#list").id,
    matches: doc.querySelector(".hot").matches("a.item.hot"),
    innerHas: doc.querySelector("#list").innerHTML.indexOf("第一") >= 0,
    docEl: doc.documentElement.tagName,
    frag: new DOMParser().parseFromString('<div class="x">hi</div>', "text/html")
      .body.querySelector(".x").textContent
  };
}
''');
    final out = await runtime.call('probe', []) as Map;
    expect(out['title'], 'T & X');
    expect(out['desc'], 3);
    expect(out['child'], 2);
    expect(out['href'], '/book/1');
    expect(out['data'], '1');
    expect(out['text'], '第一章');
    expect(out['prefix'], 2);
    expect(out['li'], 3);
    expect(out['nth'], '二');
    expect(out['odd'], 2);
    expect(out['notA'], 1);
    expect(out['adjacent'], '第二章');
    expect(out['sibling'], 1);
    expect(out['byId'], '尾');
    expect(out['p'], 2);
    expect(out['img'], 'a.jpg');
    expect(out['disabled'], isTrue);
    expect(out['closest'], 'list');
    expect(out['matches'], isTrue);
    expect(out['innerHas'], isTrue);
    expect(out['docEl'], 'HTML');
    expect(out['frag'], 'hi');
    runtime.dispose();
  });

  test('调试失败步展开原始响应与原始返回，Cookie 脱敏', () async {
    SystemProxy.debugSetInfo(const SystemProxyInfo());
    ExtensionHttp.debugTransport = (request) async {
      return ExtensionHttpResponse(
        status: 200,
        statusText: 'OK',
        headers: const {
          'content-type': ['text/html; charset=gbk'],
          'set-cookie': ['session=secret-value; Path=/'],
          'x-trace': ['abc123'],
        },
        bodyBytes: gbk.encode('<html><body>原始正文标记</body></html>'),
        url: request.url,
        redirected: false,
        engine: 'okhttp',
      );
    };
    // 用 store 全链调试的搜索步验证打印；构造最小 store 较重，
    // 这里直测 runtime 捕获 + store 调试入口存在性由规则断言覆盖。
    final runtime = runtimeFor('''
$header
async function probe() {
  var r = await fetch("https://example.com/list");
  return { status: r.status, body: await r.text() };
}
''');
    runtime.beginRawCapture();
    final out = await runtime.call('probe', []) as Map;
    runtime.endRawCapture();
    expect(out['status'], 200);
    expect(runtime.rawResponses.length, 1);
    final raw = runtime.rawResponses.single;
    expect(raw.method, 'GET');
    expect(raw.url, 'https://example.com/list');
    expect(raw.status, 200);
    expect(raw.bodyExcerpt, contains('原始正文标记'));
    expect(raw.headers['x-trace'], 'abc123');
    expect(raw.headers['set-cookie'], contains('session=…'));
    expect(raw.headers['set-cookie'], isNot(contains('secret-value')));
    // 关闭捕获后不再记录。
    await runtime.call('probe', []);
    expect(runtime.rawResponses.length, 1);
    runtime.dispose();

    // store 全链调试：搜索 fetch 后返回空（空结果判失败），
    // 失败步展开原始响应与原始返回；成功步折叠不刷屏。
    final db = AppDatabase(NativeDatabase.memory());
    final store = ExtensionStore(LibraryRepository(db));
    final ext = await store.importScript('''
var config = {id:"com.test.b257dbg",name:"调试扩展",version:"1.0.0",type:"book",
  categories:[{id:"hot",title:"热门"}]};
async function search(k,p){
  var r = await fetch("https://example.com/list");
  var doc = new DOMParser().parseFromString(await r.text(), "text/html");
  if (!doc.body.textContent.trim()) return [];
  return [];
}
async function explore(c,f,p){ return [{id:"1", title:"热门书"}]; }
async function getDetail(item){ return item; }
async function getChapters(item){ return [{id:"c1", title:"第一章"}]; }
async function getContent(chapter,item){ return "正文。"; }
''');
    final lines = <String>[];
    final result = await store.debugExtension(ext, '我的', onLine: lines.add);
    expect(result.passed, 4); // 搜索空失败，发现+详情+目录+正文通过
    expect(result.total, 5);
    final text = lines.join('\n');
    expect(text, contains('原始响应 GET https://example.com/list → 200'));
    expect(text, contains('原始正文标记'));
    expect(text, contains('x-trace: abc123'));
    expect(text, contains('set-cookie: session=…'));
    expect(text, isNot(contains('secret-value')));
    expect(text, contains('原始返回：'));
    await db.close();
  });

  test('规则两处一致且含 GBK/DOMParser/原始响应', () {
    final a = File('docs/茉莉规则.md').readAsStringSync();
    final b = File(
      '${Platform.environment['HOME']}/workspace/your_files/茉莉规则.md',
    ).readAsStringSync();
    expect(a, b);
    for (final needle in [
      'TextDecoder("gbk")',
      'DOMParser',
      'querySelectorAll',
      '原始返回/HTTP 原始响应默认折叠',
    ]) {
      expect(a, contains(needle), reason: needle);
    }
  });
}
