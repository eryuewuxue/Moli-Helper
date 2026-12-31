// batch147：阅读 JSON 书源内置自动转 JS 扩展。
// 单源 HTML 规则全链（搜索/发现/详情/目录/正文）、发现与
// 登录面板按原源布局（权重/行/按钮）、JSONPath+JS 规则、
// 多源数组转聚合、非阅读 JSON 不误转、导入页截图。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/legado_convert.dart';

void main() {
  HttpOverrides.global = null;
  late HttpServer server;
  late String base;
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://${server.address.host}:${server.port}';
    server.listen((req) async {
      final path = req.uri.path;
      final body = switch (path) {
        '/search' =>
          '<ul class="books"><li><a class="n" href="/book/1">测试书</a>'
              '<span class="a">作者甲</span><img class="c" src="/c.jpg">'
              '<span class="l">第2章</span></li></ul>',
        '/cat/1' =>
          '<ul class="books"><li><a class="n" href="/book/1">分类书</a>'
              '<span class="a">作者乙</span></li></ul>',
        '/book/1' =>
          '<h1>测试书</h1><p class="intro">简介文</p>'
              '<a class="toc" href="/toc/1">目录</a>',
        '/toc/1' =>
          '<ul class="toc"><li><a href="/ch/1">第1章</a></li>'
              '<li><a href="/ch/2">第2章</a></li></ul>',
        '/ch/1' => '<div class="content"><p>正文一</p><p>正文二</p></div>',
        '/api' => jsonEncode({
          'data': [
            {'id': 9, 'title': 'API书', 'author': '作者丙'},
          ],
        }),
        _ => 'nf',
      };
      req.response.headers.contentType = path == '/api'
          ? ContentType.json
          : ContentType.html;
      req.response.write(body);
      await req.response.close();
    });
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
  });

  tearDown(() async {
    await server.close(force: true);
    await db.close();
  });

  Map<String, dynamic> htmlSource() => {
    'bookSourceName': '测试源',
    'bookSourceUrl': base,
    'bookSourceType': 0,
    'searchUrl': '/search?key={{key}}&page={{page}}',
    'exploreUrl': '玄幻::/cat/1?page={{page}}\n都市::/cat/2?page={{page}}',
    'loginUi': jsonEncode([
      {
        'name': '账号',
        'type': 'text',
        'style': {'layout_flexBasisPercent': 0.5},
      },
      {
        'name': '密码',
        'type': 'password',
        'style': {'layout_flexBasisPercent': 0.5},
      },
      {
        'name': '登录',
        'type': 'button',
        'action': "source.putLoginInfo('token', java.md5Encode(result['账号']));",
        'style': {'layout_flexBasisPercent': 1},
      },
    ]),
    'ruleSearch': {
      'bookList': 'class.books@tag.li',
      'name': 'class.n@text',
      'author': 'class.a@text',
      'coverUrl': 'class.c@src',
      'lastChapter': 'class.l@text',
      'bookUrl': 'class.n@href',
    },
    'ruleExplore': {
      'bookList': 'class.books@tag.li',
      'name': 'class.n@text',
      'author': 'class.a@text',
      'bookUrl': 'class.n@href',
    },
    'ruleBookInfo': {
      'name': 'tag.h1@text',
      'intro': 'class.intro@text',
      'tocUrl': 'class.toc@href',
    },
    'ruleToc': {
      'chapterList': 'class.toc@tag.li',
      'chapterName': 'tag.a@text',
      'chapterUrl': 'tag.a@href',
    },
    'ruleContent': {'content': 'class.content@html'},
  };

  test('单源 JSON 自动转换：发现/登录原样布局 + 全链', () async {
    final ext = await store.importScript(jsonEncode([htmlSource()]));
    expect(ext.config.name, '测试源');
    expect(ext.config.type, 'book');
    // 发现分类原样：标题与顺序
    expect(ext.config.categories.map((c) => c.title), ['玄幻', '都市']);
    // 登录面板原样：字段/类型/权重/同行
    final fields = (ext.config.login?['fields'] as List).cast<Map>();
    expect(fields.map((f) => f['title']), ['账号', '密码', '登录']);
    expect(fields[1]['type'], 'password');
    expect(fields[0]['weight'], 0.5);
    expect(fields[0]['row'], fields[1]['row']);
    expect(fields[2]['row'], isNot(fields[0]['row']));

    final found = await store.search(ext, '测', 1);
    expect(found.single.title, '测试书');
    expect(found.single.author, '作者甲');
    expect(found.single.cover, '$base/c.jpg');
    expect(found.single.latest, '第2章');

    final explored = await store.explore(
      ext,
      ext.config.categories.first.id,
      const {},
      1,
    );
    expect(explored.single.title, '分类书');

    final detail = await store.getDetail(ext, found.single);
    expect(detail.intro, '简介文');
    final chapters = await store.getChapters(ext, detail);
    expect(chapters.map((c) => c.title), ['第1章', '第2章']);
    final content = await store.getContent(ext, chapters.first, detail);
    expect(content, contains('正文一'));
  });

  test('JSONPath + 模板规则源', () async {
    final ext = await store.importScript(
      jsonEncode({
        'bookSourceName': 'API源',
        'bookSourceUrl': base,
        'searchUrl': '/api?q={{key}}',
        'ruleSearch': {
          'bookList': r'$.data[*]',
          'name': r'$.title',
          'author': r'$.author',
          'bookUrl': r'/book/{{$.id}}',
        },
      }),
    );
    final found = await store.search(ext, 'x', 1);
    expect(found.single.title, 'API书');
    expect(found.single.id, '$base/book/9');
  });

  test('多源数组转聚合，非阅读 JSON 不误转', () async {
    final ext = await store.importScript(
      jsonEncode([
        htmlSource(),
        {...htmlSource(), 'bookSourceName': '乙源'},
      ]),
    );
    expect(ext.config.type, 'aggregate');
    expect(ext.config.sources.map((s) => s.name), ['测试源', '乙源']);
    // 聚合分类带子源归属
    expect(ext.config.categories.first.sourceId, isNotNull);
    expect(tryConvertLegadoJson('{"a":1}'), isNull);
    expect(tryConvertLegadoJson('var config = {};'), isNull);
  });
}
