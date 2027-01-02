import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/browser/embedded_web_page.dart';
import 'package:moli_reader/features/extensions/extension_cover_image.dart';
import 'package:moli_reader/features/extensions/extension_http.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/system_proxy.dart';

/// batch253：外部建议补齐——默认分类、扩展+动态图片、
/// 桥接增强、网页持久存储、fetch cookies/redirect、
/// console 回传、规则澄清。已做项（Cookie 回读/目录小字）
/// 不重复测。
void main() {
  tearDown(() {
    ExtensionHttp.resetForTest();
    SystemProxy.resetForTest();
  });

  ExtensionConfig configOf(Map<String, dynamic> extra) =>
      ExtensionConfig.fromJson({
        'id': 'com.test.b253',
        'name': '测试',
        'type': 'book',
        ...extra,
      });

  test('默认分类：config.defaultCategory > default:true > 第一个', () {
    final config = configOf({
      'defaultCategory': 'mine',
      'categories': [
        {'id': 'shelf', 'title': '我的书架'},
        {'id': 'mine', 'title': '我的'},
        {'id': 'hot', 'title': '热门', 'default': true},
      ],
    });
    final leaves = [for (final c in config.categories) ...c.leaves];
    expect(
      pickDefaultCategoryLeaf(leaves, config.defaultCategory)?.category.id,
      'mine',
    );
    // 未写 config 时 default:true 胜过第一个（书架不再被误选）。
    expect(pickDefaultCategoryLeaf(leaves, null)?.category.id, 'hot');
    // 都没写回退第一个；按标题也能选。
    expect(pickDefaultCategoryLeaf(leaves, '我的书架')?.category.id, 'shelf');
    final plain = configOf({
      'categories': [
        {'id': 'a', 'title': 'A'},
        {'id': 'b', 'title': 'B'},
      ],
    });
    expect(
      pickDefaultCategoryLeaf([
        for (final c in plain.categories) ...c.leaves,
      ], null)?.category.id,
      'a',
    );
    // 分组 default:true -> 其第一个叶子。
    final grouped = configOf({
      'categories': [
        {'id': 'x', 'title': 'X'},
        {
          'id': 'g',
          'title': '分组',
          'default': true,
          'children': [
            {'id': 'g1', 'title': '子一'},
            {'id': 'g2', 'title': '子二'},
          ],
        },
      ],
    });
    expect(
      pickDefaultCategoryLeaf([
        for (final c in grouped.categories) ...c.leaves,
      ], null)?.category.id,
      'g1',
    );
  });

  test('桥接脚本：timeout/abort/ready/on/storage/resolveImage', () {
    final js = embeddedPlusBridgeScript();
    for (final needle in [
      'TimeoutError',
      'AbortError',
      'ready:Promise.resolve',
      'on:function',
      'off:function',
      'storage:{',
      'resolveImage:function',
      'resolveImages:function',
      '__moliDispatchEvent',
      'swallowed',
    ]) {
      expect(js, contains(needle), reason: needle);
    }
    final html = embeddedPlusBridgeHtml('<html><head></head><body></body>');
    expect(html, contains('__moliPlusResolve'));
    // 已注入不重复。
    expect(embeddedPlusBridgeHtml(html), html);
    // storage/resolve 请求字段透传校验。
    final parsed = embeddedPlusBridgeRequest(
      jsonEncode({
        'id': 'm1',
        'action': 'storage.set',
        'key': 'k',
        'value': {'a': 1},
        'urls': ['https://x/1.jpg'],
      }),
    );
    expect(parsed?.request['key'], 'k');
    expect((parsed?.request['value'] as Map)['a'], 1);
    expect(parsed?.request['urls'], ['https://x/1.jpg']);
    expect(
      embeddedBridgeEventScript('shelfChange', {'onShelf': true}),
      contains('shelfChange'),
    );
  });

  test('console 回传与动态图片观察脚本/解析', () {
    final js = embeddedConsoleObserverScript(console: true, images: true);
    for (final needle in [
      'MoliConsole',
      'unhandledrejection',
      'MutationObserver',
      'MoliImageObserver',
      'attributeFilter:["src"]',
    ]) {
      expect(js, contains(needle), reason: needle);
    }
    expect(
      embeddedConsoleMessage('{"level":"error","message":"boom"}')?.message,
      'boom',
    );
    expect(embeddedConsoleMessage('{"level":"nope","message":"x"}'), isNull);
    expect(
      embeddedDynamicImageUrls(
        '{"urls":["https://x/1.jpg","https://x/1.jpg","data:image/png;base64,AA","ftp://x/2"]}',
      ),
      ['https://x/1.jpg'],
    );
    expect(
      extensionImageDataUri([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
      startsWith('data:image/png;base64,'),
    );
  });

  ExtensionRuntime runtimeFor(String script, Map<String, dynamic> backing) {
    return ExtensionRuntime(
      InstalledExtension(
        config: const ExtensionConfig(
          id: 'com.test.b253',
          name: '测试',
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
var config = {id:"com.test.b253",name:"测试",version:"1.0.0",type:"book"};
function search(k,p){return [];}
function getChapters(i){return [];}
function getContent(c,i){return "";}
''';

  test('网页持久存储与 moli.storage 同一份；console 进日志', () async {
    final backing = <String, dynamic>{};
    final runtime = runtimeFor(header, backing);
    await runtime.storageSet('detail:1', {'scroll': 42});
    expect((await runtime.storageGet('detail:1') as Map)['scroll'], 42);
    expect(await runtime.storageGet('missing', 'def'), 'def');
    await runtime.storageRemove('detail:1');
    expect(await runtime.storageGet('detail:1'), isNull);
    runtime.addWebLog('error', '网页 boom');
    expect(
      runtime.logs.any((e) => e.message.contains('[网页 console.error]')),
      isTrue,
    );
    runtime.dispose();
  });

  test('fetch cookies:false 不带 jar 不收 Set-Cookie；字符串合并；manual', () async {
    SystemProxy.debugSetInfo(const SystemProxyInfo());
    final seen = <ExtensionHttpRequest>[];
    ExtensionHttp.debugTransport = (request) async {
      seen.add(request);
      return ExtensionHttpResponse(
        status: 302,
        statusText: 'Found',
        headers: const {
          'location': ['https://example.com/next'],
          'set-cookie': ['srv=9; Path=/'],
        },
        bodyBytes: utf8.encode('abc'),
        url: request.url,
        redirected: false,
        engine: 'okhttp',
      );
    };
    final backing = <String, dynamic>{
      '__cookies': {'example.com': 'jar=1'},
    };
    final runtime = runtimeFor('''
$header
async function probe() {
  var r1 = await fetch("https://example.com/a", { cookies: false, redirect: "manual" });
  var buf = await r1.arrayBuffer();
  var r2 = await fetch("https://example.com/b", { cookies: "extra=2" });
  var r3 = await fetch(new Request("https://example.com/c", { cookies: false }));
  return { s1: r1.status, loc: r1.headers.get("location"), bytes: buf.byteLength, s2: r2.status, s3: r3.status };
}
''', backing);
    final out = await runtime.call('probe', []) as Map;
    expect(out['s1'], 302);
    expect(out['loc'], 'https://example.com/next');
    expect(out['bytes'], 3);
    expect(seen.length, 3);
    // cookies:false：无 Cookie 头、不跟随重定向。
    expect(seen[0].headers.containsKey('Cookie'), isFalse);
    expect(seen[0].followRedirects, isFalse);
    // cookies 字符串：jar + 显式串合并。
    expect(seen[1].headers['Cookie'], contains('jar=1'));
    expect(seen[1].headers['Cookie'], contains('extra=2'));
    // Request 自带 cookies:false 同样生效。
    expect(seen[2].headers.containsKey('Cookie'), isFalse);
    // 只有带 jar 的请求收 Set-Cookie 入 jar。
    final jar = (backing['__cookies'] as Map)['example.com'] as String;
    expect(jar, contains('jar=1'));
    expect(jar, contains('srv=9'));
    runtime.dispose();
  });

  test('规则两处一致且含澄清项', () {
    final a = File('docs/茉莉规则.md').readAsStringSync();
    final b = File(
      '${Platform.environment['HOME']}/workspace/your_files/茉莉规则.md',
    ).readAsStringSync();
    expect(a, b);
    for (final needle in [
      'defaultCategory',
      'MutationObserver',
      'MoliBridge.ready',
      'shelfChange',
      'MoliBridge.storage',
      'cookies:false',
      'arrayBuffer()',
      'await moli.http.getCookie',
      'partial 仅桥接局部请求带',
      'discoverSearch',
      '调试日志',
      '覆盖更新保留',
      'shelf.remove ctx',
    ]) {
      expect(a, contains(needle), reason: needle);
    }
  });
}
