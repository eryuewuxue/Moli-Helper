import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_login_model.dart';
import 'package:moli_reader/features/sources/source_service.dart';

/// 次元姬-style API book source: JS library with `source.get/put`,
/// `java.connect(url,{headers})`, `java.androidId`, `java.getHeaderMap`,
/// `java.getStrResponse`, `java.startBrowserAwait`, `cookie.getKey`,
/// `Packages.java.util.HashMap`, statement-form dynamic `loginUi`, `data:`
/// chapter locators whose response is hex-encoded by the JSON `type` option,
/// `toc.isVolume` rows without a chapter URL, and a loginCheckJs that
/// re-authenticates on HTTP 403.
void main() {
  const fixtureHost = 'fixture.test';
  const token = 'test-token';

  late HttpServer server;
  late int port;
  late SourceNetworkGuard originalGuard;
  final requests = <String>[];

  String base() => 'http://$fixtureHost:$port';

  void jsonResponse(HttpRequest request, Object body, {int status = 200}) {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
  }

  setUp(() async {
    requests.clear();
    SourceHttp.cookieJar.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = server.port;
    originalGuard = SourceHttp.networkGuard;
    SourceHttp.networkGuard = SourceNetworkGuard(
      resolver: (host) async => <InternetAddress>[
        InternetAddress('93.184.216.34'),
      ],
      connector: (address, targetPort) async =>
          Socket.startConnect(InternetAddress.loopbackIPv4, targetPort),
    );
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      final auth = request.headers.value('authorization') ?? '';
      requests.add('${request.method} ${request.uri} auth=$auth body=$body');
      final path = request.uri.path;
      if (path != '/explore/init' &&
          path != '/console/login' &&
          path != '/plain/chap' &&
          auth != 'Bearer $token') {
        jsonResponse(request, <String, dynamic>{
          'code': -1,
          'msg': '未登录',
        }, status: 403);
      } else if (path == '/explore/init') {
        jsonResponse(request, <String, dynamic>{
          'code': 0,
          'msg': 'success',
          'data': <Map<String, dynamic>>[
            <String, dynamic>{
              'title': '新书',
              'url': '/novel/list?type=novel&page=1',
              'style': <String, dynamic>{
                'layout_flexGrow': 1,
                'layout_flexBasisPercent': 0.25,
              },
            },
            <String, dynamic>{
              'title': '分类',
              'url': '/novel/list?type=novel&page=2',
            },
          ],
        });
      } else if (path == '/novel/info') {
        jsonResponse(request, <String, dynamic>{
          'code': 0,
          'msg': 'success',
          'data': <String, dynamic>{
            'bid': 123,
            'name': '测试书',
            'author': '作者',
            'desc': '简介',
            'cover': '',
            'status': '连载',
            'category': '玄幻',
            'lastChapter': '第二章',
            'charCount': '1234',
            'type': 'novel',
          },
        });
      } else if (path == '/novel/search') {
        jsonResponse(request, <String, dynamic>{
          'code': 0,
          'msg': 'success',
          'data': <Map<String, dynamic>>[
            <String, dynamic>{
              'bid': 123,
              'name': '测试书',
              'author': '作者',
              'type': 'novel',
              'desc': '简介',
              'cover': '',
              'lastChapter': '第二章',
              'charCount': '1234',
            },
          ],
        });
      } else if (path == '/novel/catalog') {
        jsonResponse(request, <String, dynamic>{
          'code': 0,
          'msg': 'success',
          'data': <Map<String, dynamic>>[
            <String, dynamic>{
              'volumeName': '第一卷',
              'chapters': <Map<String, dynamic>>[
                <String, dynamic>{
                  'cid': 1001,
                  'chapName': '第一章',
                  'charCount': 100,
                  'displayTime': 1700000000000,
                  'isVip': false,
                  'isBuy': false,
                },
                <String, dynamic>{
                  'cid': 1002,
                  'chapName': '第二章',
                  'charCount': 200,
                  'displayTime': 1700000000000,
                  'isVip': true,
                  'isBuy': false,
                },
              ],
            },
          ],
        });
      } else if (path == '/novel/cache') {
        jsonResponse(request, <String, dynamic>{
          'code': 0,
          'msg': 'success',
          'data': <Object>[],
        });
      } else if (path == '/novel/chap') {
        jsonResponse(request, <String, dynamic>{
          'code': 0,
          'msg': 'success',
          'data': <String, dynamic>{'content': '这是第一章的正文内容。\n第二段内容。'},
        });
      } else if (path == '/plain/chap') {
        jsonResponse(request, <String, dynamic>{
          'code': 0,
          'msg': 'success',
          'data': <String, dynamic>{
            'content': '第一段纯文本正文。\r\n第二段纯文本正文。\n<br>第三段纯文本正文。',
          },
        });
      } else {
        jsonResponse(request, <String, dynamic>{
          'code': 0,
          'msg': 'success',
          'data': <Object>[],
        });
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    SourceHttp.networkGuard = originalGuard;
    SourceHttp.cookieJar.clear();
    await server.close(force: true);
  });

  Map<String, dynamic> sourceJson() => <String, dynamic>{
    'bookSourceUrl': base(),
    'bookSourceName': '次元姬测试源',
    'enabled': true,
    'enabledCookieJar': true,
    'enabledExplore': true,
    'jsLib':
        r'''
var DEFAULT_API = 'http://fixture.test'
var COOKIE_TOKEN_KEY = 'CYJapiToken'
function bookSourceOf(self) {
  return (self && self.source) || (typeof source !== 'undefined' ? source : null)
}
function javaOf(self) {
  return (self && self.java) || (typeof java !== 'undefined' ? java : null)
}
function getApiBase() {
  var bs = bookSourceOf(this)
  try {
    var h = String((bs && bs.get('apiHost')) || '').trim()
    if (h) return h.replace(/\/$/, '')
  } catch (e) { }
  try {
    var info = JSON.parse(String((bs && bs.getLoginInfo()) || '{}'))
    var fromLogin = String(info['API地址'] || info['apiHost'] || '').trim()
    if (fromLogin) return fromLogin.replace(/\/$/, '')
  } catch (e2) { }
  return DEFAULT_API
}
var api = DEFAULT_API
function refreshApi() {
  api = getApiBase.call(this)
  return api
}
function getJwt() {
  try {
    var bs = bookSourceOf(this)
    return String((bs && bs.getVariable()) || '').trim()
  } catch (e) {
    return ''
  }
}
function getApiUrl(path, data) {
  refreshApi.call(this)
  var token = getJwt.call(this)
  data = data || {}
  var qs = Object.entries(data)
    .filter(function (kv) { return kv[1] !== undefined && kv[1] !== null && kv[1] !== '' })
    .map(function (v) { return encodeURIComponent(v[0]) + '=' + encodeURIComponent(String(v[1])) })
    .join('&')
  var option = {
    method: 'GET',
    webView: false,
    headers: {
      Authorization: 'Bearer ' + token,
    },
  }
  return api + path + (qs ? ('?' + qs) : '') + ',' + JSON.stringify(option)
}
function headerGet(headers, name) {
  if (!headers) return ''
  var want = String(name || '').toLowerCase()
  try {
    var a = headers.get(name)
    if (a) return String(a)
  } catch (e0) { }
  try {
    var keys = Object.keys(headers)
    for (var i = 0; i < keys.length; i++) {
      if (String(keys[i]).toLowerCase() === want) return String(headers[keys[i]] || '')
    }
  } catch (e2) { }
  return ''
}
function requestApi(path, data) {
  var url = getApiUrl.call(this, path, data || {})
  var javaObj = javaOf(this)
  if (!javaObj) return null
  var resp = javaObj.connect(url)
  var httpCode = 0
  try { httpCode = Number(resp.code()) } catch (eC) { }
  var raw = String(resp.body() || '')
  if (httpCode === 401 || httpCode === 403) {
    javaObj.log('请求 ' + path + ' HTTP ' + httpCode)
    return null
  }
  var res = {}
  try { res = JSON.parse(raw) } catch (eP) {
    javaObj.log('请求 ' + path + ' 非 JSON：' + raw.slice(0, 200))
    return null
  }
  if (res.data !== undefined) return res.data
  return res
}
function deviceId() {
  var javaObj = javaOf(this)
  if (!javaObj) return ''
  try {
    return String(javaObj.androidId() || '').trim()
  } catch (e1) {
    return ''
  }
}
function isAuthFailResponse(resp) {
  if (!resp) return false
  var code = 0
  try { code = Number(resp.code()) } catch (e) { }
  if (code === 401 || code === 403) return true
  var body = ''
  try { body = String(resp.body() || '') } catch (e2) { }
  if (!body) return false
  if (/无效token|token\s*过期|未登录|unauthorized/i.test(body)) return true
  return false
}
function openConsole(path, awaitCookie) {
  refreshApi.call(this)
  var javaObj = javaOf(this)
  var bs = bookSourceOf(this)
  if (!javaObj || !bs) return
  var url = api + '/console' + path
  if (awaitCookie) {
    javaObj.startBrowserAwait(url, '次元姬登录')
    var token = ''
    try {
      token = String(cookie.getKey(api, COOKIE_TOKEN_KEY) || '').trim()
    } catch (e0) { }
    if (!token) {
      javaObj.longToast('\n未检测到登录 Cookie（' + COOKIE_TOKEN_KEY + '）')
      return
    }
    bs.setVariable(token)
    javaObj.longToast('\n✅登录同步成功，JWT 已写入源变量')
  } else {
    javaObj.startBrowser(url, '次元姬控制台')
  }
}
function handleAuthFailInLoginCheck(resp) {
  var javaObj = javaOf(this)
  var bs = bookSourceOf(this)
  if (!javaObj || !bs) return resp
  if (String(bs.get('_authChecking') || '') === '1') return resp
  var now = Date.now()
  var last = Number(bs.get('_authReloginAt') || 0)
  if (last && now - last < 45000) {
    try { javaObj.toast('登录已过期，请重新登录同步') } catch (eT) { }
    return resp
  }
  try { bs.put('_authReloginAt', String(now)) } catch (eP) { }
  try { bs.setVariable('') } catch (e0) { }
  try {
    javaObj.longToast('\n登录已过期或无效，即将打开登录页')
  } catch (e1) { }
  try { bs.put('_authChecking', '1') } catch (eC) { }
  try {
    var id = deviceId.call(this)
    var q = id ? ('?id=' + encodeURIComponent(id)) : ''
    openConsole.call(this, '/login' + q, true)
    var token = getJwt.call(this)
    if (!token) return resp
    try {
      javaObj.getHeaderMap().put('Authorization', 'Bearer ' + token)
    } catch (eH) { }
    try {
      if (javaObj.getStrResponse) return javaObj.getStrResponse()
    } catch (eR) { }
    return resp
  } finally {
    try { bs.put('_authChecking', '0') } catch (eF) { }
  }
}
'''
            .replaceAll('http://fixture.test', base()),
    'exploreUrl': r'''
@js:
var full = { layout_flexGrow: 1, layout_flexBasisPercent: 1 }
var map = new Packages.java.util.HashMap()
map.put('seed', java.androidId() + ':' + java.md5Encode('moli'))
var exploreType = String(source.get('exploreType') || source.get('type') || 'all')
try { source.put('type', exploreType) } catch (e) { }
var data = requestApi.call(this, '/explore/init', {
  type: exploreType,
  gender: String(source.get('gender') || '1'),
}) || []
var out = []
out.push({
  title: '发现类型',
  type: 'select',
  chars: ['全部', '小说', '漫画'],
  default: '全部',
  action: "applyExploreTypeFromMap(String(infoMap.get().get('发现类型')||''))",
  style: full,
})
for (var i = 0; i < data.length; i++) {
  var item = data[i]
  if (item && item.title != null) {
    out.push({ title: item.title, url: item.url, style: item.style || {} })
  }
}
JSON.stringify(out)
''',
    'ruleExplore': <String, dynamic>{
      'bookList': r'$.data.books[*]',
      'name': 'name',
      'author': 'author',
    },
    'ruleSearch': <String, dynamic>{
      'bookList': r'$.data[*]',
      'name': 'name',
      'author': 'author',
      'bookUrl': '@js:\nvar t = java.getString(\'type\') || \'novel\'\nvar bid = java.getString(\'bid\')\ngetApiUrl(\'/\' + t + \'/info\', { bid: bid })',
    },
    'searchUrl':
        '@js:\ngetApiUrl(\'/novel/search\', { keyword: key, page: page })',
    'ruleBookInfo': <String, dynamic>{
      'init': r'''@js:
var d = result
try { if (typeof d === 'string') d = JSON.parse(d) } catch (e) { d = {} }
try {
  if (d && d.data != null && d.code != null && d.bid == null) d = d.data
} catch (eWrap) { }
var bid = String((d && d.bid) || '')
if (!bid) {
  var m = String(baseUrl || '').match(/[?&]bid=(\d+)/)
  if (m) bid = m[1]
}
if (d && typeof d === 'object') {
  if (!d.bid && bid) d.bid = bid
  d.type = d.type || 'novel'
}
try { if (bid) source.put('tempBookId', String(bid)) } catch (e3) { }
JSON.stringify(d || {})
''',
      'name': '@js:\nvar d = result; if (typeof d === \'string\') d = JSON.parse(d); d.name || ""',
      'author': '@js:\nvar d = result; if (typeof d === \'string\') d = JSON.parse(d); d.author || ""',
      'tocUrl': r'''@js:
var d = result
try { if (typeof d === 'string') d = JSON.parse(d) } catch (e) { d = {} }
var bid = String((d && d.bid) || '')
var t = String((d && d.type) || 'novel')
'data:;base64,' + java.base64Encode(String(bid)) + ',{"type":"' + t + '","bid":"' + bid + '"}'
''',
    },
    'ruleToc': <String, dynamic>{
      'chapterList': r'''@js:
var bid = ''
try { bid = String(java.hexDecodeToString(result) || '').trim() } catch (e0) { bid = '' }
if (!/^\d+$/.test(bid)) {
  var raw = String(result == null ? '' : result).trim()
  if (/^\d+$/.test(raw)) bid = raw
}
var meta = {}
try {
  meta = JSON.parse(baseUrl.slice(baseUrl.indexOf('{')))
} catch (e2) { meta = {} }
var type = String(meta.type || 'novel')
try {
  var metaBid = String(meta.bid || '').trim()
  if (/^\d+$/.test(metaBid)) bid = metaBid
} catch (e3) { }
var catalog = requestApi.call(this, '/novel/catalog', { bid: bid }) || []
var chaps = []
for (var vi = 0; vi < catalog.length; vi++) {
  var volume = catalog[vi]
  chaps.push({
    name: volume.volumeName,
    voltype: true,
  })
  var chapters = volume.chapters || []
  for (var chi = 0; chi < chapters.length; chi++) {
    var chapRow = chapters[chi]
    var url = 'data:;base64,' + java.base64Encode(String(chapRow.cid)) + ',{"type":"' + type + '","bid":"' + bid + '"}'
    chaps.push({
      id: chapRow.cid,
      name: (chapRow.isVip ? ' 🔑 ' : '') + chapRow.chapName,
      url: url,
      info: String(chapRow.charCount || 0) + '字',
      isVip: chapRow.isVip,
      isBuy: chapRow.isBuy,
    })
  }
}
chaps
''',
      'chapterName': 'name',
      'chapterUrl': 'url',
      'isVolume': 'voltype',
      'updateTime': 'info',
    },
    'ruleContent': <String, dynamic>{
      'content': r'''@js:
var cid = java.hexDecodeToString(result)
var meta = JSON.parse(baseUrl.slice(baseUrl.indexOf('{')))
var type = meta.type || 'novel'
var bid = meta.bid
var data = requestApi.call(this, '/novel/chap', { bid: bid, cid: cid })
if (!data || data.content == null) {
  ''
} else {
  String(data.content)
}
''',
    },
    'loginCheckJs': '; (function (a) { if (typeof isAuthFailResponse === \'function\' && isAuthFailResponse(a)) return handleAuthFailInLoginCheck(a); return a; })(result)',
    'loginUrl': r'''
function syncLogin() {
  var id = deviceId.call(this)
  var q = id ? ('?id=' + encodeURIComponent(id)) : ''
  openConsole.call(this, '/login' + q, true)
}
function syncRegister() {
  syncLogin.call(this)
}
''',
    'loginUi': r'''
@js:
var fullStyle = { layout_flexGrow: 1, layout_flexBasisPercent: 1 }
function hdr(title) {
  return { name: '✿ ' + title + ' ✿', type: 'button', action: "java.toast('" + title + "')", style: fullStyle }
}
function jwtEmoji() {
  try {
    return String(source.getVariable() || '').trim() ? '✅' : '❌'
  } catch (e) {
    return '❌'
  }
}
var apiDefault = ''
try { apiDefault = String(source.get('apiHost') || '') } catch (e0) { }
if (!apiDefault) {
  try {
    var info = JSON.parse(String(source.getLoginInfo() || '{}'))
    apiDefault = String(info['API地址'] || '')
  } catch (e1) { }
}
var main = [
  hdr('账号'),
  { name: '登录同步 ' + jwtEmoji(), type: 'button', action: 'syncLogin()', style: fullStyle },
  { name: '发现类型', type: 'select', chars: ['全部', '小说', '漫画'], default: '全部', action: "applyExploreTypeFromMap(String((result.get&&result.get('发现类型'))||''))" },
  { name: 'API地址', type: 'text', default: apiDefault, style: fullStyle },
]
result = JSON.stringify(main)
''',
  };

  BookSource source() => BookSource(sourceJson());

  LegadoEngine engineFor(
    BookSource source, {
    required Map<String, String> kv,
    required List<String> variables,
    JsBrowserHandler? browserHandler,
  }) {
    return LegadoEngine(
      source,
      readVariable: () => variables.isEmpty ? '' : variables.first,
      writeVariable: (v) {
        variables
          ..clear()
          ..add(v);
      },
      readSourceValue: (k) => kv[k] ?? '',
      writeSourceValue: (k, v) => kv[k] = v,
      androidId: () => 'testdeviceid1234',
      browserHandler: browserHandler,
      inlineChapterImages: false,
    );
  }

  test('explore, search, TOC volumes, data: chapters and content', () async {
    final kv = <String, String>{};
    final variables = <String>[token];
    final engine = engineFor(source(), kv: kv, variables: variables);
    addTearDown(engine.dispose);

    final categories = await engine.exploreCategories();
    expect(categories.map((c) => c.title), <String>['发现类型', '新书', '分类']);
    expect(categories[0].type, 'select');
    expect(categories[1].url, '/novel/list?type=novel&page=1');
    expect(kv['type'], 'all');

    final items = await engine.search('测试');
    expect(items, hasLength(1));
    expect(items.first.title, '测试书');
    expect(items.first.bookUrl, contains('Authorization'));
    expect(items.first.bookUrl, contains('Bearer $token'));

    final info = await engine.bookInfo(items.first.bookUrl);
    expect(info.name, '测试书');
    expect(info.author, '作者');
    expect(info.tocUrl, 'data:;base64,MTIz,{"type":"novel","bid":"123"}');

    final chapters = await engine.chapters(info);
    expect(chapters.map((c) => c.title).toList(), <String>[
      '第一卷',
      '第一章',
      '🔑 第二章',
    ]);
    expect(chapters.map((c) => c.isVolume).toList(), <bool>[
      true,
      false,
      false,
    ]);
    // A volume heading has no chapter link; the readable rows keep their
    // data: locator with the JSON metadata options.
    expect(chapters[0].locator, isEmpty);
    expect(
      chapters[1].locator,
      'data:;base64,MTAwMQ==,{"type":"novel","bid":"123"}',
    );
    expect(
      chapters[2].locator,
      'data:;base64,MTAwMg==,{"type":"novel","bid":"123"}',
    );

    final content = await engine.chapterContent(chapters[1].locator);
    expect(content, contains('这是第一章的正文内容。'));
    expect(content, contains('第二段内容。'));

    for (final line in requests) {
      expect(line, contains('auth=Bearer $token'), reason: line);
    }
    expect(
      requests.any((line) => line.contains('GET /novel/chap?bid=123&cid=1001')),
      isTrue,
    );
  });

  test(
    'dynamic loginUi statement script evaluates to renderable rows',
    () async {
      final kv = <String, String>{};
      final variables = <String>[token];
      final engine = engineFor(source(), kv: kv, variables: variables);
      addTearDown(engine.dispose);

      final raw = await engine.evaluate(
        source().loginUi,
        extra: <String, dynamic>{'loginInfo': <String, String>{}},
      );
      expect(raw, isA<String>());
      final panel = parseSourceLoginPanelValue(raw);
      expect(panel.rows.map((r) => r.name).toList(), <String>[
        '✿ 账号 ✿',
        '登录同步 ✅',
        '发现类型',
        'API地址',
      ]);
      final sync = panel.rows[1];
      expect(sync.isButton, isTrue);
      expect(sync.action, 'syncLogin()');
      final select = panel.rows[2];
      expect(select.kind, SourceLoginRowKind.select);
      expect(select.charValues, <String>['全部', '小说', '漫画']);
    },
  );

  test(
    'login sync action stores the cookie token into the source variable',
    () async {
      final kv = <String, String>{};
      final variables = <String>[];
      final browserUrls = <String>[];
      final engine = engineFor(
        source(),
        kv: kv,
        variables: variables,
        browserHandler: (request) async {
          browserUrls.add(request.url);
          SourceHttp.cookieJar.storeFromJs(
            Uri.parse(base()),
            'CYJapiToken=$token',
          );
          return JsBrowserResult(url: request.url);
        },
      );
      addTearDown(engine.dispose);

      final toasts = await engine.runLoginAction(
        'syncLogin()',
        throwOnError: true,
      );
      expect(browserUrls, <String>[
        '${base()}/console/login?id=testdeviceid1234',
      ]);
      expect(variables, <String>[token]);
      expect(toasts.join('\n'), contains('登录同步成功'));
    },
  );

  test('HTTP 403 loginCheck opens the login browser and retries with the new token', () async {
    final kv = <String, String>{};
    final variables = <String>[];
    final browserUrls = <String>[];
    final engine = engineFor(
      source(),
      kv: kv,
      variables: variables,
      browserHandler: (request) async {
        browserUrls.add(request.url);
        SourceHttp.cookieJar.storeFromJs(
          Uri.parse(base()),
          'CYJapiToken=$token',
        );
        return JsBrowserResult(url: request.url);
      },
    );
    addTearDown(engine.dispose);

    // No token yet: the first API call gets 403, loginCheckJs opens the
    // login page, stores the token and re-issues the request with the
    // Authorization header instead of failing the book detail load.
    final info = await engine.bookInfo('${base()}/novel/info?bid=123');
    expect(info.name, '测试书');
    expect(info.author, '作者');
    expect(browserUrls, <String>[
      '${base()}/console/login?id=testdeviceid1234',
    ]);
    expect(variables, <String>[token]);
    // Three requests: the initial 403, SourceHttp's one-shot 403
    // recovery retry (okhttp UA, for WAF challenge sites), then the
    // loginCheckJs re-issue carrying the new token.
    expect(requests, hasLength(3));
    expect(requests[0], contains('auth= body='));
    expect(requests[1], contains('auth= body='));
    expect(requests[2], contains('auth=Bearer $token'));
  });

  test('plain-text online chapter splits newline paragraphs', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final service = SourceService(repo);
    final plainSource = BookSource(<String, dynamic>{
      'bookSourceUrl': base(),
      'bookSourceName': '纯文本分段测试源',
      'enabled': true,
      'ruleContent': <String, dynamic>{'content': r'$.data.content'},
    });
    final content = await service.loadChapterPreview(
      plainSource,
      bookUrl: '${base()}/plain',
      locator: '${base()}/plain/chap',
    );
    final texts = content.blocks
        .where((b) => b.type == BlockType.paragraph)
        .map((b) => b.text.trim())
        .where((t) => t.isNotEmpty)
        .toList();
    expect(texts, <String>['第一段纯文本正文。', '第二段纯文本正文。', '第三段纯文本正文。']);
    expect(content.assets, isEmpty);
  });

  test('java.reLoginView/reUiView/upLoginData flags survive one eval', () {
    var saved = '{}';
    final js = LegadoJs(
      jsLib: '',
      sourceKey: 'callback-source',
      readVariable: () => '',
      writeVariable: (_) {},
      readLoginInfo: () => saved,
      writeLoginInfo: (value) => saved = value,
    );
    addTearDown(js.dispose);

    js.eval('java.reLoginView(true)');
    expect(js.reLoginViewRequested, isTrue);
    expect(js.reLoginViewDelta, isTrue);
    expect(js.upLoginDataRequested, isFalse);

    // A subsequent eval clears the previous action's flags.
    js.eval("java.reUiView()");
    expect(js.reLoginViewRequested, isTrue);
    expect(js.reLoginViewDelta, isFalse);

    js.eval(
      "var m = new Packages.java.util.HashMap(); "
      "m.put('API地址', 'https://api.example'); java.upLoginData(m)",
    );
    expect(js.upLoginDataRequested, isTrue);
    expect(js.reLoginViewRequested, isFalse);
    expect(saved, contains('https://api.example'));

    js.refreshExploreRequested = false;
    js.eval('java.refreshExplore()');
    expect(js.refreshExploreRequested, isTrue);
    expect(js.reLoginViewRequested, isTrue);
    expect(js.reLoginViewDelta, isFalse);

    js.eval('1 + 1');
    expect(js.reLoginViewRequested, isFalse);
    expect(js.upLoginDataRequested, isFalse);
    expect(js.reLoginViewDelta, isFalse);
  });

  test(
    '403 without a usable login result still surfaces the HTTP status',
    () async {
      final kv = <String, String>{};
      final variables = <String>[];
      final engine = engineFor(
        source(),
        kv: kv,
        variables: variables,
        browserHandler: (request) async => JsBrowserResult(url: request.url),
      );
      addTearDown(engine.dispose);

      await expectLater(
        engine.bookInfo('${base()}/novel/info?bid=123'),
        throwsA(
          isA<SourceHttpException>().having(
            (e) => e.message,
            'message',
            contains('403'),
          ),
        ),
      );
    },
  );
}
