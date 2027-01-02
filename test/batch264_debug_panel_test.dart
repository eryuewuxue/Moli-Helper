// batch264：调试输出框右侧快速定位滑动条（同编辑源码）、
// 自动滚动同行分类按钮快速定位、简化全链（搜索/发现列第一页
// 前 20 本名字/作者/分类，详情/目录/正文只测前两本）、成功步
// 原始返回/响应折叠失败步展开、空结果判失败、链接行（发现
// 不带）、检验同口径前两本+失败信息带链接。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_http.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';
import 'package:moli_reader/features/extensions/system_proxy.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _script = '''
var config = { id: "com.test.b264", name: "调试演示书城", version: "1.0.0",
  type: "book", categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) {
  var out = [];
  for (var i = 1; i <= 25; i++) {
    out.push({ id: "s" + i, title: "搜索书" + i, author: "作者" + i,
      category: "都市", extra: { url: "https://example.com/book/" + i } });
  }
  return out;
}
async function explore(c, f, page) {
  return [
    { id: "e1", title: "发现书一", author: "作者甲", kind: "玄幻" },
    { id: "e2", title: "发现书二", author: "作者乙" },
  ];
}
async function getDetail(item) { return { ...item, intro: "简介。" }; }
async function getChapters(item) {
  return [
    { id: "c1", title: "第一章",
      extra: { url: "https://example.com/" + item.id + "/c1" } },
    { id: "c2", title: "第二章" },
  ];
}
async function getContent(chapter, item) {
  return "《" + item.title + "》正文内容。";
}
''';

void main() {
  late AppDatabase db;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = ExtensionStore(LibraryRepository(db));
  });
  tearDown(() async {
    ExtensionHttp.resetForTest();
    SystemProxy.resetForTest();
    await db.close();
  });

  test('全链简化：列前20本名字作者分类，详情目录正文只测前两本', () async {
    final ext = await store.importScript(_script);
    final lines = <String>[];
    final result = await store.debugExtension(ext, '我的', onLine: lines.add);
    expect(result.passed, 8);
    expect(result.total, 8);
    final text = lines.join('\n');
    // 搜索：第一页 25 本，只列前 20 本。
    expect(text, contains('第一页 25 本，列出前 20 本'));
    expect(text, contains('1. 《搜索书1》 作者：作者1 分类：都市'));
    expect(text, contains('20. 《搜索书20》 作者：作者20 分类：都市'));
    expect(text, contains('…其余 5 本未列出'));
    expect(lines.any((l) => l.trimLeft().startsWith('21. 《')), isFalse);
    // 发现：名字/作者/分类，无分类时用发现分类名兜底。
    expect(text, contains('第一页 2 本'));
    expect(text, contains('1. 《发现书一》 作者：作者甲 分类：玄幻'));
    expect(text, contains('2. 《发现书二》 作者：作者乙 分类：热门榜'));
    // 详情/目录/正文只测搜索前两本，第三本与发现书不测。
    expect(text, contains('详情/目录/正文只测前 2 本：《搜索书1》、《搜索书2》'));
    expect(text, contains('详情 getDetail(《搜索书1》)（第1本）'));
    expect(text, contains('详情 getDetail(《搜索书2》)（第2本）'));
    expect(text, isNot(contains('详情 getDetail(《搜索书3》)')));
    expect(text, isNot(contains('详情 getDetail(《发现书一》)')));
    expect(text, contains('目录 getChapters(《搜索书2》)（第2本）'));
    expect(text, contains('《搜索书2》正文内容'));
    expect(text, contains('8/8 步通过'));
    // 链接行：搜索每本、详情、目录首章、正文章节都有链接；
    // 发现区域不带链接。
    expect(text, contains('链接：https://example.com/book/1'));
    expect(text, contains('链接：https://example.com/book/20'));
    expect(text, contains('首章链接：https://example.com/s1/c1'));
    expect(text, contains('章节链接：https://example.com/s2/c1'));
    final discoverSection = text.substring(
      text.indexOf('▶ 发现'),
      text.indexOf('详情/目录/正文只测前'),
    );
    expect(discoverSection, isNot(contains('链接：')));
    // 成功步原始返回/原始响应折叠，不刷屏。
    expect(text, isNot(contains('原始返回：')));
    expect(text, isNot(contains('原始响应')));
  });

  test('空结果判失败展开原始返回，一边空另一边照跑', () async {
    final ext = await store.importScript('''
var config = { id: "com.test.b264empty", name: "空搜索扩展", version: "1.0.0",
  type: "book", categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) { return []; }
async function explore(c, f, page) {
  return [{ id: "e1", title: "发现书", author: "作者甲",
    extra: { url: "https://example.com/e1" } }];
}
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''');
    final lines = <String>[];
    final result = await store.debugExtension(ext, '我的', onLine: lines.add);
    // 搜索空记失败，之后发现+详情+目录+正文 4 步通过。
    expect(result.passed, 4);
    expect(result.total, 5);
    final text = lines.join('\n');
    expect(text, contains('空结果：搜索 0 本'));
    expect(text, contains('原始返回：[]'));
    expect(text, contains('✓ 正文'));
    expect(text, contains('4/5 步通过'));
  });

  test('检验同口径：前两本、空结果失效、失败信息带链接', () async {
    // 第二本正文为空 -> 失效，message 写明步与章节链接。
    final ext = await store.importScript('''
var config = { id: "com.test.b264val", name: "检验扩展", version: "1.0.0",
  type: "book", categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) {
  return [
    { id: "s1", title: "第一本", extra: { url: "https://example.com/b1" } },
    { id: "s2", title: "第二本", extra: { url: "https://example.com/b2" } },
    { id: "s3", title: "第三本" },
  ];
}
async function explore(c, f, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [{ id: "c1", title: "第一章",
    extra: { url: "https://example.com/" + item.id + "/c1" } }];
}
async function getContent(chapter, item) {
  return item.id === "s2" ? "  " : "正文。";
}
''');
    final result = await store.validateExtension(ext);
    expect(result.ok, isFalse);
    // 发现空失效且不带链接；第二本正文空带章节链接；第三本不测。
    expect(result.message, contains('发现无结果'));
    expect(result.message, contains('正文为空（第2本《第二本》）'));
    expect(result.message, contains('章节链接：https://example.com/s2/c1'));
    expect(result.message, isNot(contains('第三本')));

    // 只有发现空、其余全过：message 只有发现失败、无链接。
    final ext2 = await store.importScript('''
var config = { id: "com.test.b264val2", name: "检验扩展二", version: "1.0.0",
  type: "book", categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) {
  return [{ id: "s1", title: "第一本",
    extra: { url: "https://example.com/b1" } }];
}
async function explore(c, f, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''');
    final result2 = await store.validateExtension(ext2);
    expect(result2.ok, isFalse);
    expect(result2.message, '发现无结果');

    // 详情抛错且无 http 链接：显示实际 id 标注，不编造网址。
    final ext3 = await store.importScript('''
var config = { id: "com.test.b264val3", name: "检验扩展三", version: "1.0.0",
  type: "book" };
async function search(key, page) { return [{ id: "only-id", title: "无链接书" }]; }
async function explore(c, f, page) { return []; }
async function getDetail(item) { throw new Error("详情接口 404"); }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''');
    final result3 = await store.validateExtension(ext3);
    expect(result3.ok, isFalse);
    expect(result3.message, contains('详情失败（第1本《无链接书》）'));
    expect(result3.message, contains('链接：id：only-id（无 http 链接）'));
  });

  test('链接扫描：自定义/嵌套字段、封面不误选、相对地址补全', () async {
    final ext = await store.importScript('''
var config = { id: "com.test.b264link", name: "链接扫描扩展",
  version: "1.0.0", type: "book",
  homepage: "https://example.com/home/",
  categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) {
  return [
    { id: "a1", title: "自定义字段书", extra: {
        coverUrl: "https://img.example.com/c1.jpg",
        nested: { myEntryUrl: "https://example.com/custom/1" } } },
    { id: "a2", title: "相对地址书", extra: {
        cover: "https://img.example.com/c2.png",
        detailPath: "/book/2" } },
    { id: "a3", title: "相对路径书", extra: { path: "book/3" } },
    { id: "a4", title: "嵌文案书", extra: {
        intro: "入口 https://example.com/embedded/4。",
        entryUrl: "https://example.com/real/4" } },
  ];
}
async function explore(c, f, page) {
  return [{ id: "e1", title: "发现书", author: "作者甲" }];
}
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [{ id: "c1", title: "第一章", extra: {
    chapterEntryUrl: "https://example.com/" + item.id + "/c1" } }];
}
async function getContent(chapter, item) { return "正文。"; }
''');
    final lines = <String>[];
    final result = await store.debugExtension(ext, '我的', onLine: lines.add);
    expect(result.passed, 8);
    final text = lines.join('\n');
    expect(text, contains('链接：https://example.com/custom/1'));
    expect(text, isNot(contains('img.example.com')));
    expect(text, contains('链接：https://example.com/book/2'));
    expect(text, contains('链接：https://example.com/home/book/3'));
    expect(text, contains('链接：https://example.com/real/4'));
    // 简介里嵌的网址不误扫为书链接。
    expect(text, isNot(contains('embedded/4')));
    expect(text, contains('首章链接：https://example.com/a1/c1'));
    expect(text, contains('章节链接：https://example.com/a2/c1'));
    expect(text, isNot(contains('请求链接')));
  });

  test('只有 id 时补请求链接，发现失败 raw 网址遮蔽其它步不遮', () async {
    SystemProxy.debugSetInfo(const SystemProxyInfo());
    ExtensionHttp.debugTransport = (request) async {
      final url = request.url.toString();
      final body = url.contains('/discover')
          ? '{"link":"https://example.com/discover-book",'
                '"note":"发现原始标记"}'
          : '{"ok":true}';
      return ExtensionHttpResponse(
        status: 200,
        statusText: 'OK',
        headers: const {
          'content-type': ['application/json'],
        },
        bodyBytes: utf8.encode(body),
        url: request.url,
        redirected: false,
        engine: 'okhttp',
      );
    };
    final ext = await store.importScript('''
var config = { id: "com.test.b264req", name: "只有id扩展",
  version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) {
  await (await fetch("https://api.example.com/search?q=" + key)).text();
  return [{ id: 123, title: "只有id书" }];
}
async function explore(c, f, page) {
  await (await fetch("https://api.example.com/discover")).text();
  return [];
}
async function getDetail(item) {
  await (await fetch("https://api.example.com/detail/" + item.id)).text();
  return item;
}
async function getChapters(item) {
  await (await fetch("https://api.example.com/chapters/" + item.id)).text();
  return [{ id: 456, title: "第一章" }];
}
async function getContent(chapter, item) {
  await (await fetch("https://api.example.com/content/" + chapter.id)).text();
  return "正文。";
}
''');
    final lines = <String>[];
    final result = await store.debugExtension(ext, '我的', onLine: lines.add);
    expect(result.passed, 4);
    expect(result.total, 5);
    final text = lines.join('\n');
    expect(text, contains('链接：id：123（无 http 链接）'));
    expect(text, contains('请求链接：https://api.example.com/search?q='));
    expect(text, contains('请求链接：https://api.example.com/detail/123'));
    expect(text, contains('请求链接：https://api.example.com/chapters/123'));
    expect(text, contains('请求链接：https://api.example.com/content/456'));
    final discoverSection = text.substring(
      text.indexOf('▶ 发现'),
      text.indexOf('详情/目录/正文只测前'),
    );
    expect(discoverSection, contains('【发现链接已隐藏】'));
    expect(discoverSection, contains('发现原始标记'));
    expect(discoverSection, isNot(contains('api.example.com')));
    expect(discoverSection, isNot(contains('example.com/discover-book')));
    expect(discoverSection, isNot(contains('请求链接')));
  });

  test('顶层未知字段保留进 extra：extra同名优先、往返不丢不重复、毒值容错', () {
    final cyclic = <String, dynamic>{'name': 'loop'};
    cyclic['self'] = cyclic;
    final item = ExtensionItem.tryFromJson({
      'id': 'b1',
      'title': '顶层字段书',
      'author': '作者',
      'cover': 'https://img.example.com/c.jpg',
      'customUrl': 'https://example.com/top/1',
      'nested': {'deepUrl': 'https://example.com/top/deep'},
      'sameKey': '顶层值',
      'poison': cyclic,
      'nanValue': double.nan,
      'objectValue': Object(),
      'extra': {'sameKey': 'extra值', 'url': 'https://example.com/extra/1'},
    })!;
    expect(item.extra['customUrl'], 'https://example.com/top/1');
    expect(
      (item.extra['nested'] as Map)['deepUrl'],
      'https://example.com/top/deep',
    );
    // extra 同名优先于顶层同名。
    expect(item.extra['sameKey'], 'extra值');
    // 已知字段不重复塞进 extra。
    for (final k in ['id', 'title', 'author', 'cover']) {
      expect(item.extra.containsKey(k), isFalse, reason: k);
    }
    // 毒值容错：循环断为 null、NaN/对象转字符串，可正常序列化。
    expect((item.extra['poison'] as Map)['self'], isNull);
    expect(item.extra['nanValue'], 'NaN');
    expect(item.extra['objectValue'], isA<String>());
    final round = ExtensionItem.decode(item.encode());
    expect(round.extra['customUrl'], 'https://example.com/top/1');
    expect(round.extra['sameKey'], 'extra值');
    expect(round.title, '顶层字段书');
    // 二次往返不增不减。
    expect(ExtensionItem.decode(round.encode()).extra, round.extra);

    final chapter = ExtensionChapter.tryFromJson({
      'id': 'c1',
      'title': '第一章',
      'wordCount': 100,
      'chapterUrl': 'https://example.com/top/c1',
      'sameKey': '顶层值',
      'extra': {'sameKey': 'extra值'},
    })!;
    expect(chapter.extra['chapterUrl'], 'https://example.com/top/c1');
    expect(chapter.extra['sameKey'], 'extra值');
    expect(chapter.extra.containsKey('wordCount'), isFalse);
    final chapterRound = ExtensionChapter.tryFromJson(chapter.toJson())!;
    expect(chapterRound.extra, chapter.extra);
  });

  test('顶层链接字段全链显示、简介误扫排除、深处大 extra 链接扫到', () async {
    final ext = await store.importScript('''
var config = { id: "com.test.b264top", name: "顶层链接扩展",
  version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) {
  var deep = { targetUrl: "https://example.com/deep/bottom" };
  for (var i = 0; i < 8; i++) deep = { level: deep };
  var big = {};
  for (var j = 0; j < 300; j++) big["filler" + j] = "x" + j;
  big.deep = deep;
  return [
    { id: "t1", title: "顶层链接书",
      customUrl: "https://example.com/top/t1", extra: big },
    { id: "t2", title: "只有简介链接书",
      intro: "官网 https://example.com/intro-only 看这里",
      extra: { intro: "入口 https://example.com/intro-only" } },
  ];
}
async function explore(c, f, page) {
  return [{ id: "e1", title: "发现书", author: "作者甲" }];
}
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [{ id: "c1", title: "第一章",
    chapterUrl: "https://example.com/top/" + item.id + "/c1" }];
}
async function getContent(chapter, item) { return "正文。"; }
''');
    final lines = <String>[];
    final result = await store.debugExtension(ext, '我的', onLine: lines.add);
    expect(result.passed, 8);
    final text = lines.join('\n');
    // 搜索/详情显示顶层 customUrl，目录/正文显示章节顶层 chapterUrl。
    expect(text, contains('链接：https://example.com/top/t1'));
    expect(text, contains('首章链接：https://example.com/top/t1/c1'));
    expect(text, contains('章节链接：https://example.com/top/t2/c1'));
    // 简介里嵌的网址不误扫：第二本显示 id 标注并补请求链接行。
    expect(text, isNot(contains('intro-only')));
    expect(text, contains('链接：id：t2（无 http 链接）'));
    expect(text, contains('请求链接：无（本步未捕获 HTTP 请求）'));
    // 深度 >5、节点 >200 的 extra 深处链接：把顶层链接拿掉后
    // 仍应扫到——这里用检验失败信息间接验证不够，直接查模型+
    // 调试第二轮不便，改为断言 extra 深处值完整保留未被截断。
    final searched = await store.search(ext, '我的', 1);
    var node = searched.first.extra['deep'];
    for (var i = 0; i < 8; i++) {
      node = (node as Map)['level'];
    }
    expect((node as Map)['targetUrl'], 'https://example.com/deep/bottom');
    expect(searched.first.extra.length, greaterThan(300));
  });

  test('深处链接无顶层链接时被扫到（深度与节点无上限）', () async {
    final ext = await store.importScript('''
var config = { id: "com.test.b264deep", name: "深处链接扩展",
  version: "1.0.0", type: "book" };
async function search(key, page) {
  var deep = { targetUrl: "https://example.com/deep/only" };
  for (var i = 0; i < 10; i++) deep = { level: deep };
  var big = {};
  for (var j = 0; j < 400; j++) big["filler" + j] = j;
  big.deep = deep;
  return [{ id: "d1", title: "深处链接书", extra: big }];
}
async function explore(c, f, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''');
    final lines = <String>[];
    await store.debugExtension(ext, '我的', onLine: lines.add);
    expect(lines.join('\n'), contains('链接：https://example.com/deep/only'));
  });

  test('发现遮蔽不挑域名：非常见后缀/IP/协议相对全遮，版本小数文件名不误遮', () async {
    SystemProxy.debugSetInfo(const SystemProxyInfo());
    ExtensionHttp.debugTransport = (request) async {
      final body =
          'a example.museum/book/1 b host.technology:8080/x '
          'c inner.internal/api d foo.barzz/path '
          'e //cdn.examplezz.net/a f www.example.museum/b '
          'g 192.168.1.5:8080/c h 10.0.0.1/d '
          'i https://example.museum/e j example.com\\\\/book/2 '
          'version 1.2.3 price 3.14 file.txt chapter1.html end';
      return ExtensionHttpResponse(
        status: 200,
        statusText: 'OK',
        headers: const {
          'content-type': ['text/plain'],
        },
        bodyBytes: utf8.encode(body),
        url: request.url,
        redirected: false,
        engine: 'okhttp',
      );
    };
    final ext = await store.importScript('''
var config = { id: "com.test.b264mask", name: "发现遮蔽扩展",
  version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) {
  return [{ id: "s1", title: "搜索书",
    extra: { url: "https://example.com/s1" } }];
}
async function explore(c, f, page) {
  await (await fetch("https://api.example.museum/discover")).text();
  return [];
}
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''');
    final lines = <String>[];
    await store.debugExtension(ext, '我的', onLine: lines.add);
    final text = lines.join('\n');
    final discoverSection = text.substring(
      text.indexOf('▶ 发现'),
      text.indexOf('详情/目录/正文只测前'),
    );
    for (final leaked in [
      'example.museum',
      'host.technology',
      'inner.internal',
      'foo.barzz',
      'cdn.examplezz.net',
      '192.168.1.5',
      '10.0.0.1',
      'example.com',
    ]) {
      expect(discoverSection, isNot(contains(leaked)), reason: leaked);
    }
    expect(discoverSection, contains('【发现链接已隐藏】'));
    // 不误遮：版本号、小数、无路径文件名原样保留。
    expect(discoverSection, contains('version 1.2.3'));
    expect(discoverSection, contains('price 3.14'));
    expect(discoverSection, contains('file.txt'));
    expect(discoverSection, contains('chapter1.html'));
    // 搜索步链接不遮。
    expect(text, contains('链接：https://example.com/s1'));
  });

  testWidgets('调试页滑动条 + 分类按钮定位 + 截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot'), child: navigator),
        home: ExtensionDebugPage(extension: ext, store: store),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // 分类按钮在自动滚动开关右边同一行，未跑时置灰。
    final switchRect = tester.getRect(
      find.byKey(const ValueKey('extension-terminal-autoscroll')),
    );
    for (final id in ['search', 'explore', 'detail', 'chapters', 'content']) {
      final button = find.byKey(ValueKey('extension-terminal-jump-$id'));
      expect(button, findsOneWidget, reason: id);
      final rect = tester.getRect(button);
      expect(rect.left, greaterThan(switchRect.right - 1), reason: id);
      expect(
        (rect.center.dy - switchRect.center.dy).abs(),
        lessThan(12),
        reason: '$id 与自动滚动同一行',
      );
      expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
    }

    await tester.tap(find.byKey(const ValueKey('extension-terminal-run')));
    // JS 在后台 isolate，步进须给真实时间投递消息；以开始按钮
    // 恢复可点（调试跑完）为完成信号，底部行懒构建未必已建。
    for (var i = 0; i < 400; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final runButton = tester.widget<FilledButton>(
        find.byKey(const ValueKey('extension-terminal-run')),
      );
      if (i > 4 && runButton.onPressed != null) break;
    }
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));

    final panelList = find.byKey(
      const ValueKey('extension-terminal-panel-text'),
    );
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: panelList, matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(200));
    // 自动滚动默认开，跑完停在真实底部（batch265 底部留一屏
    // 空白供末尾区域贴顶，真实底部 = 最大滚动量 - 面板高）；
    // 滑动条已出现。
    final panelHeight = tester
        .getRect(find.byKey(const ValueKey('extension-terminal-panel')))
        .height;
    final effectiveMax = scrollable.position.maxScrollExtent - panelHeight;
    expect(
      scrollable.position.pixels,
      closeTo(effectiveMax, 2),
      reason:
          'pixels=${scrollable.position.pixels} '
          'effectiveMax=$effectiveMax '
          'max=${scrollable.position.maxScrollExtent}',
    );
    expect(find.textContaining('8/8 步通过'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extension-debug-fast-scroll')),
      findsOneWidget,
    );

    // 点「搜索」定位到搜索区域（近顶部），自动滚动随之关。
    await tester.tap(
      find.byKey(const ValueKey('extension-terminal-jump-search')),
    );
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, lessThan(120));
    expect(find.textContaining('▶ 搜索'), findsOneWidget);
    expect(
      tester
          .widget<Switch>(
            find.byKey(const ValueKey('extension-terminal-autoscroll')),
          )
          .value,
      isFalse,
    );

    // 搜索区截图：分类按钮行 + 列表链接行 + 右侧滑动条同框，
    // 成功步无原始返回刷屏。
    tester.binding.focusManager.primaryFocus?.unfocus();
    await tester.pump(const Duration(milliseconds: 300));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch264-debug-panel.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 拖右侧滑动条到近底部，面板跟手到位并显示行号气泡。
    final bar = tester.getRect(
      find.byKey(const ValueKey('extension-debug-fast-scroll')),
    );
    final gesture = await tester.startGesture(
      Offset(bar.center.dx, bar.top + 20),
    );
    await gesture.moveTo(Offset(bar.center.dx, bar.bottom - 20));
    await tester.pump();
    expect(scrollable.position.pixels, greaterThan(effectiveMax * 0.85));
    expect(
      find.byKey(const ValueKey('extension-debug-scroll-bubble')),
      findsOneWidget,
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));

    // 点「正文」定位到正文区域。
    await tester.tap(
      find.byKey(const ValueKey('extension-terminal-jump-content')),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('▶ 正文'), findsWidgets);
  });
}
