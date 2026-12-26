import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_service.dart';

/// Real-sample regression: 书旗App (Ey.书旗App) uses jsLib helpers with
/// `java.encodeURI`, `java.md5Encode`, `java.post/get/connect/ajax`, jsoup
/// `Connection.Response.body()`, `source.get/put`, data-URI carriers
/// (`data:;base64,<b64>,{"type":"sq"}`) for book/toc/chapter locators, a
/// `<js>` bookInfo.init that returns JSON, a `<useweb>` intro template and
/// JS rules that read `book.bookUrl` / `chapter.url`.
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
  const ocean = 'ocean.shuqi.test';
  const tHost = 't.shuqi.test';
  const token = 'eyJhbGciOiJIUzI1NiJ9.abcdefghijklmnopqrstuvwxyz0123456789ABCD';

  late HttpServer server;
  late int port;
  late SourceNetworkGuard originalGuard;
  final requests = <String>[];
  final requestBodies = <String, String>{};
  final requestHeaders = <String, Map<String, String>>{};
  final sourceValues = <String, String>{};
  final variables = <String, String>{};

  Map<String, dynamic> eySourceMap() {
    final raw = File('test/fixtures/legado_shuqi_ey.json').readAsStringSync();
    final map = Map<String, dynamic>.from(
      (jsonDecode(raw) as List).first as Map,
    );
    var lib = map['jsLib'].toString();
    lib = lib
        .replaceAll('https://ocean.shuqireader.com', 'http://$ocean:$port')
        .replaceAll(
          'https://t.shuqi.com/reader/',
          'http://$tHost:$port/reader/',
        )
        .replaceAll('https://t.shuqi.com/', 'http://$tHost:$port/')
        .replaceAll("'c1.shuqireader.com'", "'c1.shuqireader.com:$port'")
        .replaceAll("'c2.shuqireader.com'", "'c2.shuqireader.com:$port'");
    map['jsLib'] = lib;
    return map;
  }

  LegadoEngine newEngine() => LegadoEngine(
    BookSource(eySourceMap()),
    readVariable: () => variables['value'] ?? '',
    writeVariable: (value) => variables['value'] = value,
    readSourceValue: (key) => sourceValues[key] ?? '',
    writeSourceValue: (key, value) => sourceValues[key] = value,
  );

  void json(HttpRequest request, Object body, {int status = 200}) {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
  }

  setUp(() async {
    requests.clear();
    requestBodies.clear();
    requestHeaders.clear();
    sourceValues.clear();
    variables.clear();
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
      final host = (request.headers.host ?? '').toLowerCase().split(':').first;
      final path = request.uri.path;
      requests.add('$host ${request.method} $path');
      requestBodies['$host$path'] = body;
      requestHeaders['$host$path'] = <String, String>{};
      request.headers.forEach((name, values) {
        requestHeaders['$host$path']![name.toLowerCase()] = values.join(',');
      });
      if (path == '/sqan/render/render/search/native_v3') {
        json(request, <String, dynamic>{
          'data': <String, dynamic>{
            'bookList': <Map<String, dynamic>>[
              <String, dynamic>{
                'bookId': 123,
                'bookName': '測試書',
                'authorName': '測試作者',
                'imgUrl': 'http://img.shuqi.test/cover.jpg',
                'wordCount': 12000,
                'serialState': 0,
                'className': '玄幻',
                'latestChapterName': '第三章',
              },
            ],
          },
        });
      } else if (path == '/sqan/sqapi/bff/api/v2/categoryAndTag/detail') {
        json(request, <String, dynamic>{
          'data': <String, dynamic>{
            'bookList': <Map<String, dynamic>>[
              <String, dynamic>{
                'bookId': 456,
                'bookName': '分類書',
                'authorName': '分類作者',
                'className': '都市',
                'serialState': 1,
                'wordCount': 22000,
              },
            ],
          },
        });
      } else if (path == '/sqan/sqapi/bff/api/v1/reader/titlepage') {
        json(request, <String, dynamic>{
          'data': <String, dynamic>{
            'bookInfo': <String, dynamic>{
              'bookId': '123',
              'bookName': '測試書',
              'authorName': '測試作者',
              'coverUrl': 'http://img.shuqi.test/cover.jpg',
              'briefIntro': '這是一段簡介',
              'serialState': 0,
              'secCateName': '玄幻',
              'wordCount': 12000,
              'chapterTotalNum': 3,
            },
          },
        });
      } else if (path == '/webapi/bcspub/openapi/book/chapterlist') {
        json(request, <String, dynamic>{
          'data': <String, dynamic>{
            'chapterNum': 3,
            'chapterList': <Map<String, dynamic>>[
              <String, dynamic>{'chapterId': '101', 'chapterName': '第一章'},
              <String, dynamic>{'chapterId': '102', 'chapterName': '第二章'},
              <String, dynamic>{'chapterId': '103', 'chapterName': '第三章'},
            ],
          },
        });
      } else if (host.startsWith(tHost) && path.startsWith('/reader/')) {
        request.response.headers.contentType = ContentType.html;
        request.response.write(
          '<html><body><script>window.__TOKEN__="$token";</script></body></html>',
        );
      } else if (host.startsWith('c1.shuqireader.com') ||
          host.startsWith('c2.shuqireader.com')) {
        json(request, <Map<String, dynamic>>[
          <String, dynamic>{'content': '第一段<br>第二段'},
        ]);
      } else if (path == '/sqan/sqapi/bff/api/v1/reader/chapterinfo') {
        json(request, <String, dynamic>{
          'data': <String, dynamic>{
            'chapter': <String, dynamic>{'content': ''},
          },
        });
      } else {
        json(request, <String, dynamic>{'error': 'not found'}, status: 404);
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    SourceHttp.cookieJar.clear();
    SourceHttp.networkGuard = originalGuard;
    await server.close(force: true);
  });

  test('java.encodeURI matches Java URLEncoder', () {
    final js = LegadoJs(
      jsLib: '',
      sourceKey: 'probe',
      readVariable: () => '',
      writeVariable: (_) {},
    );
    try {
      expect(
        js.eval("java.encodeURI('a b*~中/A-B_1.2')"),
        'a+b*%7E%E4%B8%AD%2FA-B_1.2',
      );
    } finally {
      js.dispose();
    }
  }, skip: _quickJsSkip());

  test('Ey.书旗App: search -> detail -> toc -> content', () async {
    final engine = newEngine();
    addTearDown(engine.dispose);

    final books = await engine.search('測試', page: 1);
    expect(books, hasLength(1));
    final book = books.single;
    expect(book.title, '測試書');
    expect(book.author, '測試作者');
    expect(book.kind, contains('玄幻'));
    expect(book.bookUrl, startsWith('data:;base64,'));
    final searchBody =
        requestBodies['$ocean'
            '/sqan/render/render/search/native_v3'];
    expect(searchBody, isNotNull, reason: requests.join('\n'));
    expect(searchBody, startsWith('data='));
    expect(requests.where((r) => r.contains('native_v3')), hasLength(1));

    final info = await engine.bookInfo(book.bookUrl);
    expect(info.name, '測試書');
    expect(info.author, '測試作者');
    expect(info.coverUrl, 'http://img.shuqi.test/cover.jpg');
    expect(info.kind, '玄幻 · 连载');
    expect(info.lastChapter, '第三章');
    expect(info.tocUrl, startsWith('data:;base64,'));
    // `<useweb>` intro template renders to readable text for the detail page.
    expect(cleanSourceIntro(info.intro), contains('這是一段簡介'));
    expect(cleanSourceIntro(info.intro), isNot(contains('<style')));

    final chapters = await engine.chapters(info);
    expect(chapters.map((c) => c.title), ['第一章', '第二章', '第三章']);
    expect(
      chapters.every((c) => c.locator.startsWith('data:;base64,')),
      isTrue,
    );

    final content = await engine.chapterContent(
      chapters[1].locator,
      bookUrl: info.bookUrl,
      bookName: info.name,
      chapterTitle: chapters[1].title,
    );
    expect(content, contains('第一段'));
    expect(content, contains('第二段'));

    final categories = await engine.exploreCategories();
    expect(categories.any((c) => c.isSelect && c.title == '频道'), isTrue);
    final cat = categories.firstWhere(
      (c) => !c.isSelect && !c.isButton && c.title == '都市',
    );
    final list = await engine.exploreList(cat, 1);
    expect(list.map((b) => b.title), ['分類書']);
    expect(list.single.author, '分類作者');
  }, skip: _quickJsSkip());

  test('Ey.书旗App: request headers carry the app signature', () async {
    final engine = newEngine();
    addTearDown(engine.dispose);
    await engine.search('x', page: 1);
    final headers =
        requestHeaders['$ocean'
            '/sqan/render/render/search/native_v3']!;
    expect(headers['x-sq-s-key'], '23011413');
    expect(headers['x-sq-sv'], '3.0');
    expect(headers['x-sq-req-platform'], 'an');
    expect(headers['x-sq-req-encrypt'], 'sdk');
    expect(headers['x-sq-api-encrypt'], '1');
    expect(headers['user-agent'], 'okhttp/3.12.13');
    expect(headers['content-type'], 'application/x-www-form-urlencoded');
    expect((headers['x-sq-public'] ?? '').isNotEmpty, isTrue);
  }, skip: _quickJsSkip());
}
