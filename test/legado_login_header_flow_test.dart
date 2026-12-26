import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_service.dart';
import 'package:moli_reader/features/sources/source_store.dart';

/// Login-state request headers, dynamic header rules, default UA and the
/// TOC isVolume rule against a real loopback HTTP fixture.
void main() {
  late HttpServer server;
  late int port;
  late SourceNetworkGuard originalGuard;
  const fixtureHost = 'fixture.test';
  final seen = <Map<String, String?>>[];

  String? header(HttpRequest request, String name) =>
      request.headers.value(name);

  void record(HttpRequest request) {
    seen.add(<String, String?>{
      'path': request.uri.path,
      'x-src': header(request, 'x-src'),
      'x-dyn': header(request, 'x-dyn'),
      'x-login': header(request, 'x-login'),
      'authorization': header(request, 'authorization'),
      'user-agent': header(request, 'user-agent'),
    });
  }

  Map<String, dynamic> baseSource() => <String, dynamic>{
    'bookSourceUrl': 'http://$fixtureHost:$port',
    'bookSourceName': '登录头测试源',
    'enabled': true,
    'header': <String, String>{'X-Src': 'moli'},
    'searchUrl': '/search?q={{key}}',
    'ruleSearch': <String, dynamic>{
      'bookList': r'$.items[*]',
      'name': r'$.name',
      'author': r'$.author',
      'bookUrl': r'$.url',
    },
    'ruleBookInfo': <String, dynamic>{
      'name': r'$.title',
      'author': r'$.author',
      'tocUrl': r'$.tocUrl',
    },
    'ruleToc': <String, dynamic>{
      'chapterList': r'$.items[*]',
      'chapterName': r'$.title',
      'chapterUrl': r'$.url',
      'updateTime': r'$.updated',
      'isVolume': r'$.volume',
    },
    'ruleContent': <String, dynamic>{'content': r'$.content'},
  };

  void json(HttpRequest request, Object body) {
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
  }

  setUp(() async {
    seen.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = server.port;
    originalGuard = SourceHttp.networkGuard;
    SourceHttp.cookieJar.clear();
    SourceHttp.networkGuard = SourceNetworkGuard(
      resolver: (host) async => <InternetAddress>[
        InternetAddress('93.184.216.34'),
      ],
      connector: (address, targetPort) async {
        if (address.address != '93.184.216.34') {
          throw StateError('unexpected connector target: $address');
        }
        return Socket.startConnect(InternetAddress.loopbackIPv4, targetPort);
      },
    );
    server.listen((request) async {
      record(request);
      final path = request.uri.path;
      if (path == '/search' || path == '/api') {
        json(request, <String, dynamic>{
          'items': <Map<String, String>>[
            <String, String>{'name': '列表书', 'author': '作者', 'url': '/detail/1'},
          ],
        });
      } else if (path == '/detail/1') {
        json(request, <String, dynamic>{
          'title': '列表书',
          'author': '作者',
          'tocUrl': '/toc/1',
        });
      } else if (path == '/detail/multi') {
        json(request, <String, dynamic>{
          'title': '多页目录书',
          'author': '作者',
          'tocUrl': '/toc/multi',
        });
      } else if (path == '/toc/multi') {
        json(request, <String, dynamic>{
          'items': <Map<String, String>>[
            <String, String>{'title': '第1章', 'url': '/read/m1'},
          ],
          'next': <String>['/toc/p2', '/toc/p3', '/toc/multi'],
        });
      } else if (path == '/toc/p2') {
        json(request, <String, dynamic>{
          'items': <Map<String, String>>[
            <String, String>{'title': '第2章', 'url': '/read/m2'},
          ],
          'next': <String>['/toc/p2next'],
        });
      } else if (path == '/toc/p3') {
        json(request, <String, dynamic>{
          'items': <Map<String, String>>[
            <String, String>{'title': '第3章', 'url': '/read/m3'},
          ],
        });
      } else if (path == '/toc/1') {
        json(request, <String, dynamic>{
          'items': <Map<String, dynamic>>[
            <String, dynamic>{
              'title': '第一卷 风起',
              'url': '/read/v',
              'volume': true,
            },
            <String, dynamic>{
              'title': '第一章',
              'url': '/read/1',
              'volume': false,
            },
            <String, dynamic>{'title': '特卷', 'url': '/read/2', 'volume': '1'},
            <String, dynamic>{'title': '第二章', 'url': '/read/3'},
          ],
        });
      } else {
        json(request, <String, dynamic>{'items': <Object>[]});
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    SourceHttp.cookieJar.clear();
    SourceHttp.networkGuard = originalGuard;
    await server.close(force: true);
  });

  test(
    'source.putLoginHeader persists and is auto-sent on later page requests',
    () async {
      String? stored = '';
      final first = LegadoEngine(
        BookSource(
          baseSource()..['searchUrl'] = "@js:source.putLoginHeader(JSON.stringify({'Authorization':'Bearer t1','X-Login':'yes'})); '/search?q=' + key",
        ),
        readLoginHeader: () => stored,
        writeLoginHeader: (value) => stored = value,
      );
      final items = await first.search('alpha');
      expect(items.single.title, '列表书');
      expect(seen.single['authorization'], 'Bearer t1');
      expect(seen.single['x-login'], 'yes');
      expect(seen.single['x-src'], 'moli');
      expect(seen.single['user-agent'], startsWith('Mozilla/5.0'));
      expect(jsonDecode(stored!), <String, dynamic>{
        'Authorization': 'Bearer t1',
        'X-Login': 'yes',
      });
      expect(
        first.evaluate('@js:source.getLoginHeader()'),
        contains('Bearer t1'),
      );
      expect(
        first.evaluate('@js:source.getLoginHeaderMap().Authorization'),
        'Bearer t1',
      );
      expect(
        first.evaluate(r'''@js:source.getLoginHeaderMap().get('X-Login')'''),
        'yes',
      );
      first.dispose();

      // A fresh engine (as after an app restart) still sends the saved header.
      seen.clear();
      final second = LegadoEngine(
        BookSource(baseSource()),
        readLoginHeader: () => stored,
        writeLoginHeader: (value) => stored = value,
      );
      await second.search('beta');
      expect(seen.single['authorization'], 'Bearer t1');
      expect(seen.single['x-login'], 'yes');
      expect(
        second.evaluate(
          '@js:source.removeLoginHeader(); source.getLoginHeader() === null',
        ),
        true,
      );
      expect(stored, '');
      second.dispose();
    },
  );

  test(
    'login header saved inside JS replay feeds java.ajax requests too',
    () async {
      String? stored = '';
      final e = LegadoEngine(
        BookSource(
          baseSource()..['searchUrl'] = "@js:source.putLoginHeader(JSON.stringify({'Authorization':'Bearer replay'})); var body = java.ajax('/api'); '/search?q=' + key + '&len=' + body.length",
        ),
        readLoginHeader: () => stored,
        writeLoginHeader: (value) => stored = value,
      );
      final items = await e.search('x');
      expect(items.single.title, '列表书');
      expect(seen.map((r) => r['path']).toList(), ['/api', '/search']);
      expect(seen.every((r) => r['authorization'] == 'Bearer replay'), isTrue);
      expect(
        seen.every((r) => (r['user-agent'] ?? '').startsWith('Mozilla/5.0')),
        isTrue,
      );
      e.dispose();
    },
  );

  test('dynamic @js/<js> source header applies to page requests and overrides UA', () async {
    final jsEngine = LegadoEngine(
      BookSource(
        baseSource()
          ..['header'] =
              '@js:JSON.stringify({"X-Dyn":"dyn-js","User-Agent":"DynUA/1.0"})',
      ),
    );
    await jsEngine.search('a');
    expect(seen.single['x-dyn'], 'dyn-js');
    expect(seen.single['user-agent'], 'DynUA/1.0');
    expect(seen.single['x-src'], isNull);
    jsEngine.dispose();

    seen.clear();
    final tagEngine = LegadoEngine(
      BookSource(
        baseSource()
          ..['header'] =
              '<js>JSON.stringify({"X-Dyn":"dyn-tag","X-Src":"tag-src"})</js>',
      ),
    );
    await tagEngine.search('a');
    expect(seen.single['x-dyn'], 'dyn-tag');
    expect(seen.single['x-src'], 'tag-src');
    expect(seen.single['user-agent'], startsWith('Mozilla/5.0'));
    tagEngine.dispose();

    // A broken header script falls back to the default UA instead of
    // failing the whole search.
    seen.clear();
    final broken = LegadoEngine(
      BookSource(
        baseSource()
          ..['header'] = "@js:(function(){ throw new Error('bad header'); })()",
      ),
    );
    await broken.search('a');
    expect(seen.single['path'], '/search');
    expect(seen.single['x-dyn'], isNull);
    expect(seen.single['user-agent'], startsWith('Mozilla/5.0'));
    broken.dispose();
  });

  test(
    'BookSourceStore persists login headers across reload and remove',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = LibraryRepository(db);
      await BookSourceStore.instance.bind(repo);
      try {
        const url = 'https://stored.example.com';
        final store = BookSourceStore.instance;
        await store.setLoginHeader(url, '{"Cookie":"sid=1"}');
        expect(store.loginHeader(url), '{"Cookie":"sid=1"}');

        // Reload from storage as after an app restart.
        await store.bind(repo);
        expect(store.loginHeader(url), '{"Cookie":"sid=1"}');

        await store.setLoginHeader(url, '');
        expect(store.loginHeader(url), isNull);

        await store.setLoginHeader(url, '{"X":"1"}');
        await store.remove(
          BookSource(<String, dynamic>{
            'bookSourceUrl': url,
            'bookSourceName': '待删除',
          }),
        );
        expect(store.loginHeader(url), isNull);
      } finally {
        await db.close();
      }
    },
  );

  test(
    'several nextTocUrl links on the first page are each read once',
    () async {
      final s = baseSource()
        ..['ruleToc'] = <String, dynamic>{
          'chapterList': r'$.items[*]',
          'chapterName': r'$.title',
          'chapterUrl': r'$.url',
          'nextTocUrl': r'$.next[*]',
        };
      final e = LegadoEngine(BookSource(s));
      final info = await e.bookInfo('http://$fixtureHost:$port/detail/multi');
      seen.clear();
      final toc = await e.chapters(info);
      expect(toc.map((c) => c.title).toList(), ['第1章', '第2章', '第3章']);
      final paths = seen.map((r) => r['path']).toList();
      expect(paths, ['/toc/multi', '/toc/p2', '/toc/p3']);
      expect(paths, isNot(contains('/toc/p2next')));
      e.dispose();
    },
  );

  test('toc isVolume rule marks volume rows and survives addToShelf', () async {
    final engine = LegadoEngine(BookSource(baseSource()));
    final info = await engine.bookInfo('http://$fixtureHost:$port/detail/1');
    final toc = await engine.chapters(info);
    expect(toc.map((c) => c.title).toList(), ['第一卷 风起', '第一章', '特卷', '第二章']);
    expect(toc.map((c) => c.isVolume).toList(), [true, false, true, false]);
    engine.dispose();

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    await BookSourceStore.instance.bind(repo);
    try {
      final service = SourceService(repo);
      final source = BookSource(baseSource());
      final id = await service.addToShelf(
        source,
        SourceBookItem(
          sourceUrl: source.bookSourceUrl,
          title: '列表书',
          author: '作者',
          bookUrl: 'http://$fixtureHost:$port/detail/1',
        ),
      );
      final rows =
          (await (db.select(
              db.chapters,
            )..where((c) => c.bookId.equals(id))).get())
            ..sort((a, b) => a.idx.compareTo(b.idx));
      expect(rows.map((r) => r.kind).toList(), [
        'volume',
        'chapter',
        'volume',
        'chapter',
      ]);
    } finally {
      await db.close();
    }
  });
}
