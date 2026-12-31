// batch116 性能优化第三阶段：QuickJS 后台 isolate 隔离。
// 脚本解析/执行、同步宿主纯计算、响应体解码在后台 worker；
// 主 isolate 只代理 fetch（OkHttp/代理/Cookie）/存储/UI。
// 钉住：不阻塞主线程、host 往返、storage/Cookie 隔离、
// 事件/按钮、超时熔断与 interrupt、活跃上限 LRU + 闲置回收、
// 导入提取不冻 UI、真实形状扩展 mock 网络全链路、截图。
// 截图 412x915，云端字体为方块，以布局为准。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart' as archive_pkg;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/system_proxy.dart';
import 'package:provider/provider.dart';

const _busy = '''
function busy(ms) { var t = Date.now(), s = 0;
  while (Date.now() - t < ms) { s += Math.sqrt(s + 1); } return s; }
''';

void main() {
  late HttpServer server;
  late String base;
  final runtimes = <ExtensionRuntime>[];

  setUp(() async {
    // 同文件有 testWidgets 会装 HttpClient mock（全 400），
    // 本地 mock 服务器测试需恢复真实 HttpClient。
    HttpOverrides.global = null;
    SystemProxy.debugSetInfo(const SystemProxyInfo());
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://${server.address.host}:${server.port}';
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      switch (req.uri.path) {
        case '/echo':
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'cookie': req.headers.value(HttpHeaders.cookieHeader) ?? '',
              'ua': req.headers.value(HttpHeaders.userAgentHeader) ?? '',
              'body': body,
            }),
          );
        case '/setcookie':
          req.response.headers.add(
            HttpHeaders.setCookieHeader,
            'srv=1; Path=/',
          );
          req.response.write('ok');
        case '/search':
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'data': [
                {'book_id': 'b1', 'book_name': '番茄形状之书', 'author': '甲'},
              ],
            }),
          );
        case '/chapters':
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'data': [
                {'item_id': 'c1', 'title': '第1章'},
                {'item_id': 'c2', 'title': '第2章'},
              ],
            }),
          );
        case '/content':
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'data': {'content': '正文内容段落。'},
            }),
          );
        default:
          req.response.statusCode = 404;
          req.response.write('nope');
      }
      await req.response.close();
    });
  });

  tearDown(() async {
    for (final runtime in runtimes) {
      runtime.dispose();
    }
    runtimes.clear();
    await server.close(force: true);
    SystemProxy.resetForTest();
  });

  ExtensionRuntime makeRuntime(
    String id,
    String script, {
    Map<String, String>? backing,
    ExtensionUiHandler? uiHandler,
    int executionTimeoutMs = 300000,
    Duration callTimeout = const Duration(minutes: 10),
  }) {
    final store = backing ?? <String, String>{};
    final runtime = ExtensionRuntime(
      InstalledExtension(
        config: ExtensionConfig(
          id: id,
          name: id,
          version: '1.0.0',
          type: 'book',
        ),
        script: script,
      ),
      loadStorage: () async {
        final raw = store[id];
        if (raw == null || raw.isEmpty) return {};
        return (jsonDecode(raw) as Map).cast<String, dynamic>();
      },
      saveStorage: (map) async => store[id] = jsonEncode(map),
      uiHandler: uiHandler,
      executionTimeoutMs: executionTimeoutMs,
      callTimeout: callTimeout,
    );
    runtimes.add(runtime);
    return runtime;
  }

  String header(String id) =>
      'var config = {id:"$id",name:"$id",version:"1",type:"book"};\n'
      'function search(k,p){return [];}\n'
      'function getChapters(i){return [];}\n'
      'function getContent(c,i){return "";}\n';

  test('后台执行不阻塞：忙循环 call 与顶层解析期间主线程 tick 推进', () async {
    final runtime = makeRuntime('com.test.busy', '''
${header('com.test.busy')}
$_busy
busy(400);
async function probe() { busy(600); return "done"; }
''');
    var ticks = 0;
    final timer = Timer.periodic(
      const Duration(milliseconds: 50),
      (_) => ticks++,
    );
    addTearDown(timer.cancel);
    await runtime.ensureLoaded();
    final loadTicks = ticks;
    expect(loadTicks, greaterThanOrEqualTo(3), reason: '顶层解析不冻主线程');
    ticks = 0;
    final value = await runtime.call('probe', []);
    expect(value, 'done');
    expect(ticks, greaterThanOrEqualTo(5), reason: '忙循环 call 不冻主线程');
  });

  test('fetch/host 往返 + storage/Cookie 按扩展隔离 + 重载种子', () async {
    final backing = <String, String>{};
    String script(String id, String mark) =>
        '''
${header(id)}
async function probe() {
  await moli.http.setCookie("$base/", "mine=$mark");
  await fetch("$base/setcookie");
  var echo = await (await fetch("$base/echo")).json();
  localStorage.setItem("who", "$mark");
  await moli.storage.set("k", "$mark");
  return {
    cookie: echo.cookie, ua: echo.ua,
    ls: localStorage.getItem("who"),
    stored: await moli.storage.get("k"),
    jar: await moli.http.getCookie("$base/"),
    md5: moli.crypto.md5("abc"),
    sha256: moli.crypto.sha256("abc"),
    hmac: await moli.crypto.hmacSha256("key", "msg"),
  };
}
async function readBack() {
  return {
    ls: localStorage.getItem("who"),
    stored: await moli.storage.get("k"),
    jar: await moli.http.getCookie("$base/"),
  };
}
''';
    final a = makeRuntime(
      'com.test.iso.a',
      script('com.test.iso.a', 'aaa'),
      backing: backing,
    );
    final b = makeRuntime(
      'com.test.iso.b',
      script('com.test.iso.b', 'bbb'),
      backing: backing,
    );
    final outA = await a.call('probe', []) as Map;
    final outB = await b.call('probe', []) as Map;
    expect(outA['cookie'], contains('mine=aaa'));
    expect(outA['cookie'], isNot(contains('bbb')));
    expect(outB['cookie'], contains('mine=bbb'));
    expect(outA['cookie'], contains('srv=1'), reason: 'Set-Cookie 收 jar');
    expect(outA['ua'], contains('Mozilla/5.0'));
    expect(outA['ls'], 'aaa');
    expect(outB['ls'], 'bbb');
    expect(outA['stored'], 'aaa');
    expect(outA['md5'], '900150983cd24fb0d6963f7d28e17f72');
    expect(
      outA['sha256'],
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(outA['hmac'], isNotEmpty);
    await a.flushStorage();
    await b.flushStorage();
    // dispose 后新运行时：localStorage 种子/storage/Cookie 仍在。
    a.dispose();
    runtimes.remove(a);
    final a2 = makeRuntime(
      'com.test.iso.a',
      script('com.test.iso.a', 'aaa'),
      backing: backing,
    );
    final back = await a2.call('readBack', []) as Map;
    expect(back['ls'], 'aaa');
    expect(back['stored'], 'aaa');
    expect(back['jar'], contains('mine=aaa'));
  });

  test('事件/按钮/UI 动作/crypto 本地计算/archive', () async {
    final zip = archive_pkg.Archive()
      ..addFile(archive_pkg.ArchiveFile.string('a.html', '<p>zip正文</p>'));
    final zipB64 = base64Encode(archive_pkg.ZipEncoder().encode(zip));
    final uiActions = <String>[];
    final runtime = makeRuntime(
      'com.test.events',
      '''
${header('com.test.events')}
moli.ui.addButton({id:"hi", place:"detail.actions", label:"打招呼"});
moli.event.on("button.tap", async function (ctx) {
  await moli.ui.toast("点了 " + ctx.buttonId);
  return { toast: "ok-" + ctx.buttonId };
});
async function probe() {
  var enc = await moli.crypto.aesEncrypt({
    data: btoa("hello-aes"), key: "0123456789abcdef",
    iv: btoa("0123456789abcdef"), mode: "CBC" });
  var dec = await moli.crypto.aesDecrypt({
    data: enc, key: "0123456789abcdef",
    iv: btoa("0123456789abcdef"), mode: "CBC" });
  return {
    aes: atob(dec),
    zip: await moli.archive.unzipText("$zipB64"),
    digestLen: (await crypto.subtle.digest("SHA-256",
      new TextEncoder().encode("abc"))).byteLength,
    rand: crypto.getRandomValues(new Uint8Array(8)).length,
    uuid: crypto.randomUUID().length,
  };
}
''',
      uiHandler: (action, payload) async {
        uiActions.add('$action:${payload['message']}');
        return true;
      },
    );
    await runtime.ensureLoaded();
    expect(runtime.buttons.single.id, 'hi');
    final result = await runtime.emit('button.tap', {'buttonId': 'hi'});
    expect((result as Map)['toast'], 'ok-hi');
    expect(uiActions, ['ui.toast:点了 hi']);
    final out = await runtime.call('probe', []) as Map;
    expect(out['aes'], 'hello-aes');
    expect(out['zip'], contains('zip正文'));
    expect(out['digestLen'], 32);
    expect(out['rand'], 8);
    expect(out['uuid'], 36);
    expect(
      runtime.logs.map((e) => e.message),
      contains(contains('后台 isolate')),
    );
  });

  test('超时熔断：call 超时销毁 worker 且可重新加载；interrupt 打断死循环', () async {
    final runtime = makeRuntime('com.test.fuse', '''
${header('com.test.fuse')}
function hang() { while (true) {} }
function ok() { return "alive"; }
''', callTimeout: const Duration(milliseconds: 400));
    await expectLater(
      runtime.call('hang', []),
      throwsA(predicate((e) => '$e'.contains('熔断'))),
    );
    expect(runtime.debugWorkerLoaded, isFalse);
    expect(await runtime.call('ok', []), 'alive', reason: '熔断后重新加载可用');

    final interrupting = makeRuntime('com.test.interrupt', '''
${header('com.test.interrupt')}
function hang() { while (true) {} }
function ok() { return "alive"; }
''', executionTimeoutMs: 2500);
    await expectLater(
      interrupting.call('hang', []),
      throwsA(isA<ExtensionException>()),
    );
    expect(
      interrupting.debugWorkerLoaded,
      isTrue,
      reason: 'interrupt 只打断本段 JS，worker 存活',
    );
    expect(await interrupting.call('ok', []), 'alive');
  });

  test('活跃上限 LRU 回收 + 闲置回收（定时器存活不回收）', () async {
    // batch117 上限提至 8；本用例注入 3 验证 LRU 语义本身。
    ExtensionRuntime.maxActiveWorkers = 3;
    addTearDown(() => ExtensionRuntime.maxActiveWorkers = 8);
    final made = <ExtensionRuntime>[];
    for (var i = 0; i < 4; i++) {
      final runtime = makeRuntime(
        'com.test.lru$i',
        '${header('com.test.lru$i')}\nfunction ok(){return $i;}',
      );
      made.add(runtime);
      await runtime.ensureLoaded();
      // 拉开 lastUsed 顺序，保证 LRU 判定确定。
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(
      ExtensionRuntime.debugActiveWorkers,
      lessThanOrEqualTo(ExtensionRuntime.maxActiveWorkers),
    );
    expect(made.first.debugWorkerLoaded, isFalse, reason: '最久未用被回收');
    expect(made.last.debugWorkerLoaded, isTrue);
    expect(await made.first.call('ok', []), 0, reason: '被回收后调用重新加载');
    expect(
      ExtensionRuntime.debugActiveWorkers,
      lessThanOrEqualTo(ExtensionRuntime.maxActiveWorkers),
    );
    for (final runtime in made) {
      runtime.dispose();
      runtimes.remove(runtime);
    }

    final previousIdle = ExtensionRuntime.idleRecycle;
    ExtensionRuntime.idleRecycle = const Duration(milliseconds: 250);
    addTearDown(() => ExtensionRuntime.idleRecycle = previousIdle);
    final idle = makeRuntime(
      'com.test.idle',
      '${header('com.test.idle')}\nfunction ok(){return 1;}',
    );
    await idle.ensureLoaded();
    expect(idle.debugWorkerLoaded, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(idle.debugWorkerLoaded, isFalse, reason: '闲置回收');
    expect(await idle.call('ok', []), 1);

    final polling = makeRuntime(
      'com.test.polling',
      '${header('com.test.polling')}\n'
          'setInterval(function(){}, 1000);\nfunction ok(){return 2;}',
    );
    await polling.ensureLoaded();
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(polling.debugWorkerLoaded, isTrue, reason: 'JS 定时器存活不闲置回收');
  });

  test('导入提取不冻 UI + 禁网络 + 缺函数明确报错', () async {
    var ticks = 0;
    final timer = Timer.periodic(
      const Duration(milliseconds: 50),
      (_) => ticks++,
    );
    addTearDown(timer.cancel);
    final config = await ExtensionRuntime.extractConfig('''
var config = {id:"com.test.import",name:"导入测试",version:"2",type:"book",
  categories:[{id:"hot",title:"热门"}]};
$_busy
busy(400);
function search(k,p){return [];}
function explore(c,f,p){return [];}
function getChapters(i){return [];}
function getContent(c,i){return "";}
''');
    expect(config.name, '导入测试');
    expect(ticks, greaterThanOrEqualTo(3), reason: '提取期间主线程 tick 推进');
    await expectLater(
      ExtensionRuntime.extractConfig('''
var config = {id:"a.b",name:"x",version:"1",type:"book"};
moli.http.get("https://example.com");
function search(k,p){return [];}
function getChapters(i){return [];}
function getContent(c,i){return "";}
'''),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      ExtensionRuntime.extractConfig('var x = 1;'),
      throwsA(isA<FormatException>()),
    );
  });

  test('真实形状扩展（番茄形状）mock 网络全链路', () async {
    final runtime = makeRuntime('com.test.fanqie-shape', '''
var config = {id:"com.test.fanqie-shape",name:"番茄形状",version:"1",
  type:"book", categories:[{id:"hot",title:"热门"}]};
async function search(keyword, page) {
  var sign = moli.crypto.md5(keyword + page);
  localStorage.setItem("sign", sign);
  var res = await fetch("$base/search?q=" + encodeURIComponent(keyword));
  var json = await res.json();
  return json.data.map(function (b) {
    return { id: b.book_id, title: b.book_name, author: b.author };
  });
}
async function explore(c, f, p) { return search("", p); }
async function getDetail(item) {
  return { id: item.id, title: item.title, intro: "简介" };
}
async function getChapters(item) {
  var json = await (await fetch("$base/chapters")).json();
  return json.data.map(function (c) {
    return { id: c.item_id, title: c.title };
  });
}
async function getContent(chapter, item) {
  var json = await (await fetch("$base/content")).json();
  return json.data.content + localStorage.getItem("sign").slice(0, 4);
}
''');
    final found = await runtime.call('search', ['测试', 1]) as List;
    expect((found.single as Map)['title'], '番茄形状之书');
    final chapters = await runtime.call('getChapters', [
      {'id': 'b1'},
    ]) as List;
    expect(chapters.length, 2);
    final content = await runtime.call('getContent', [
      {'id': 'c1'},
      {'id': 'b1'},
    ]);
    expect(content, startsWith('正文内容段落。'));
  });

  testWidgets('扩展首页加载态→列表渲染截图（后台 worker 供数）', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript('''
var config = { id: "com.demo.isolate", name: "后台隔离示例", version: "1",
  type: "book", categories: [{ id: "hot", title: "热门" }] };
$_busy
async function search(k, p) { busy(300);
  return [{ id: "1", title: "后台之书", author: "甲" }]; }
async function explore(c, f, p) { return search("", p); }
async function getDetail(i) { return { id: i.id, title: i.title }; }
async function getChapters(i) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(c, i) { return "正文。"; }
''');
    });
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: const RepaintBoundary(
          key: ValueKey('shot116'),
          child: MaterialApp(home: SizedBox.shrink()),
        ),
      ),
    );
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: RepaintBoundary(
          key: const ValueKey('shot116'),
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: ExtensionHomePage(extension: ext),
          ),
        ),
      ),
    );
    for (var i = 0; i < 24; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      if (find.text('后台之书').evaluate().isNotEmpty) break;
    }
    expect(find.text('后台之书'), findsWidgets);
    expect(tester.takeException(), isNull);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot116')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch116-quickjs-isolate.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
