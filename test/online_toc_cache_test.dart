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

/// Persistent online TOC cache: the preview reader and detail 目录 must not
/// refetch bookInfo + the full chapter list every time the same book opens.
void main() {
  const host = 'toccache.test';
  late HttpServer server;
  late int port;
  late SourceNetworkGuard originalGuard;
  final requests = <String>[];
  late AppDatabase db;
  late LibraryRepository repo;

  String base() => 'http://$host:$port';

  BookSource source() => BookSource({
    'bookSourceName': '目录缓存测试源',
    'bookSourceUrl': base(),
    'bookSourceType': 0,
    'enabled': true,
    'ruleBookInfo': {
      'name': 'tag.h1@text',
      'author': 'class.author@text',
      'tocUrl': 'class.toc@href',
    },
    'ruleToc': {
      'chapterList': 'class.chapter',
      'chapterName': 'tag.a@text',
      'chapterUrl': 'tag.a@href',
    },
    'ruleContent': {'content': 'id.content@html'},
  });

  setUp(() async {
    requests.clear();
    SourceHttp.cookieJar.clear();
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = server.port;
    originalGuard = SourceHttp.networkGuard;
    SourceHttp.networkGuard = SourceNetworkGuard(
      resolver: (h) async => <InternetAddress>[
        InternetAddress('93.184.216.34'),
      ],
      connector: (address, targetPort) async =>
          Socket.startConnect(InternetAddress.loopbackIPv4, targetPort),
    );
    server.listen((request) async {
      final path = request.uri.path;
      final query = request.uri.query;
      requests.add('${request.method} $path${query.isEmpty ? '' : '?$query'}');
      request.response.headers.contentType = ContentType.html;
      if (path == '/book/1' || path == '/book/2') {
        final n = path.endsWith('1') ? '1' : '2';
        request.response.write(
          '<html><body><h1>缓存之书$n</h1>'
          '<span class="author">缓存作者</span>'
          '<a class="toc" href="/toc/$n">目录</a></body></html>',
        );
      } else if (path == '/toc/1' || path == '/toc/2') {
        final n = path.endsWith('1') ? '1' : '2';
        request.response.write(
          '<ul>'
          '<li class="chapter"><a href="/read/$n/1">第一章</a></li>'
          '<li class="chapter"><a href="/read/$n/2">第二章</a></li>'
          '</ul>',
        );
      } else {
        request.response.write('<html><body></body></html>');
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    SourceHttp.networkGuard = originalGuard;
    await server.close(force: true);
    await db.close();
  });

  test('source toc is cached persistently and reused by later opens', () async {
    final src = source();
    final service = SourceService(repo);
    final bookUrl = '${base()}/book/1';

    final info = await service.bookInfo(src, bookUrl);
    expect(info.name, '缓存之书1');
    expect(info.tocUrl, '${base()}/toc/1');
    final toc = await service.chapters(src, info);
    expect(toc.map((c) => c.title).toList(), ['第一章', '第二章']);
    expect(requests, ['GET /book/1', 'GET /toc/1']);

    final cached = await service.cachedChapters(src, info.bookUrl);
    expect(cached, isNotNull);
    expect(cached!.map((c) => c.locator).toList(), toc.map((c) => c.locator));

    final stored = await repo.getSetting(
      SourceService.tocCacheKey(src.bookSourceUrl, info.bookUrl),
    );
    expect(stored, isNotNull);
    expect(jsonDecode(stored!), hasLength(2));

    // A fresh service instance has an empty memory cache; the chapter list
    // still comes from the persisted setting without touching the network.
    final fresh = SourceService(repo);
    final reused = await fresh.chaptersWithCache(src, info.bookUrl, info: info);
    expect(reused.map((c) => c.title).toList(), ['第一章', '第二章']);
    expect(requests, ['GET /book/1', 'GET /toc/1']);

    // Explicit refresh bypasses the cache and rewrites it.
    await fresh.chaptersWithCache(
      src,
      info.bookUrl,
      info: info,
      forceRefresh: true,
    );
    expect(requests, ['GET /book/1', 'GET /toc/1', 'GET /toc/1']);
  });

  test(
    'chaptersWithCache fetches info+toc once and caches under bookUrl',
    () async {
      final src = source();
      final service = SourceService(repo);
      final bookUrl = '${base()}/book/2';

      final toc = await service.chaptersWithCache(src, bookUrl);
      expect(toc.map((c) => c.title).toList(), ['第一章', '第二章']);
      expect(requests, ['GET /book/2', 'GET /toc/2']);
      expect(
        await repo.getSetting(
          SourceService.tocCacheKey(src.bookSourceUrl, bookUrl),
        ),
        isNotNull,
      );

      final again = await SourceService(repo).chaptersWithCache(src, bookUrl);
      expect(again, hasLength(2));
      expect(requests, ['GET /book/2', 'GET /toc/2']);
    },
  );

  test('adding to shelf seeds the preview TOC cache', () async {
    final src = source();
    final service = SourceService(repo);
    final bookUrl = '${base()}/book/1';
    final id = await service.addToShelf(
      src,
      SourceBookItem(
        sourceUrl: src.bookSourceUrl,
        bookUrl: bookUrl,
        title: '缓存之书1',
        author: '缓存作者',
      ),
    );
    expect(id, isNotEmpty);
    expect(requests, ['GET /book/1', 'GET /toc/1']);

    final cached = await SourceService(repo).cachedChapters(src, bookUrl);
    expect(cached, isNotNull);
    expect(cached!.map((c) => c.title).toList(), ['第一章', '第二章']);
    expect(requests, ['GET /book/1', 'GET /toc/1']);

    final stored = await repo.getSetting(
      SourceService.tocCacheKey(src.bookSourceUrl, bookUrl),
    );
    expect(stored, isNotNull);
  });
}
