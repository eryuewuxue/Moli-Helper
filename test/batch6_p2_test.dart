import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_import_link.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/legado_js_files.dart';
import 'package:moli_reader/features/sources/replace_rule.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_rate_limit.dart';

String? _quickJsSkip() {
  final js = LegadoJs(
    jsLib: '',
    sourceKey: 'probe6',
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
  group('concurrentRate parse', () {
    test('interval and window forms', () {
      expect(
        ConcurrentRate.parse('1000'),
        const ConcurrentRate(maxRequests: 1, windowMs: 1000),
      );
      expect(
        ConcurrentRate.parse('20/60000'),
        const ConcurrentRate(maxRequests: 20, windowMs: 60000),
      );
      expect(
        ConcurrentRate.parse(500),
        const ConcurrentRate(maxRequests: 1, windowMs: 500),
      );
    });

    test('malformed means unlimited, absurd values clamp', () {
      expect(ConcurrentRate.parse(null), isNull);
      expect(ConcurrentRate.parse(''), isNull);
      expect(ConcurrentRate.parse('abc'), isNull);
      expect(ConcurrentRate.parse('0'), isNull);
      expect(ConcurrentRate.parse('-5'), isNull);
      expect(ConcurrentRate.parse('3/0'), isNull);
      expect(
        ConcurrentRate.parse('99999999')!.windowMs,
        ConcurrentRate.maxWindowMs,
      );
    });
  });

  group('SourceRateLimiter', () {
    test('interval form spaces request starts', () async {
      var now = 0;
      final waits = <int>[];
      final limiter = SourceRateLimiter(
        nowMs: () => now,
        delay: (d) async {
          waits.add(d.inMilliseconds);
          now += d.inMilliseconds;
        },
      );
      final rate = ConcurrentRate.parse('1000');
      await limiter.acquire(rate);
      await limiter.acquire(rate);
      now += 400;
      await limiter.acquire(rate);
      expect(waits, <int>[1000, 600]);
    });

    test('window form allows burst then waits for oldest slot', () async {
      var now = 0;
      final waits = <int>[];
      final limiter = SourceRateLimiter(
        nowMs: () => now,
        delay: (d) async {
          waits.add(d.inMilliseconds);
          now += d.inMilliseconds;
        },
      );
      final rate = ConcurrentRate.parse('2/5000');
      await limiter.acquire(rate);
      now += 1000;
      await limiter.acquire(rate);
      await limiter.acquire(rate);
      expect(waits, <int>[4000]);
    });

    test('null rate never waits', () async {
      final limiter = SourceRateLimiter(
        delay: (_) async => fail('must not delay'),
      );
      await limiter.acquire(null);
    });
  });

  group('book source P2 fields', () {
    test('customButton shapes', () {
      BookSource src(Object? v) => BookSource(<String, dynamic>{
        'bookSourceUrl': 'https://example.com',
        'customButton': v,
      });
      expect(src('签到').customButtons.single.title, '签到');
      expect(
        src('[{"title":"签到","action":"doSign()"},"抽奖"]').customButtons
            .map((b) => b.title),
        <String>['签到', '抽奖'],
      );
      expect(
        src(<dynamic>[
          <String, dynamic>{'name': '任务', 'action': 'x()'},
        ]).customButtons.single.action,
        'x()',
      );
      expect(src(null).customButtons, isEmpty);
      expect(src('').customButtons, isEmpty);
    });

    test('eventListener / concurrentRate / coverDecodeJs locations', () {
      final source = BookSource(<String, dynamic>{
        'bookSourceUrl': 'https://example.com',
        'concurrentRate': '5/10000',
        'eventListener': 'java.toast(event)',
        'ruleBookInfo': <String, dynamic>{'coverDecodeJs': 'result'},
      });
      expect(source.rateLimit!.maxRequests, 5);
      expect(source.hasEventListener, isTrue);
      expect(source.coverDecodeJs, 'result');
      final top = BookSource(<String, dynamic>{
        'bookSourceUrl': 'https://example.com',
        'coverDecodeJs': 'top',
      });
      expect(top.coverDecodeJs, 'top');
    });
  });

  group('LegadoJsFileStore isolation', () {
    late Directory root;
    late LegadoJsFileStore store;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('moli_js_files_');
      store = LegadoJsFileStore(
        sourceKey: 'https://example.com',
        rootProvider: () => root.path,
      );
    });
    tearDown(() async {
      if (root.existsSync()) await root.delete(recursive: true);
    });

    test('write/read/delete round trip inside isolation dir', () {
      final rel = store.writeText('sub/a.txt', '你好');
      expect(rel, 'sub/a.txt');
      expect(store.readText('sub/a.txt'), '你好');
      expect(store.exists('sub/a.txt'), isTrue);
      expect(store.delete('sub/a.txt'), isTrue);
      expect(store.readText('sub/a.txt'), '');
    });

    test('traversal and absolute paths are rejected', () {
      for (final bad in <String>[
        '../evil.txt',
        'a/../../evil.txt',
        '/etc/passwd',
        r'C:\evil.txt',
        '',
      ]) {
        expect(
          () => store.writeText(bad, 'x'),
          throwsA(isA<LegadoJsFileException>()),
          reason: bad,
        );
      }
    });

    test('symlink escape is rejected', () {
      final outside = Directory('${root.path}/outside')..createSync();
      Link('${store.directory.path}/link').createSync(outside.path);
      expect(
        () => store.writeText('link/evil.txt', 'x'),
        throwsA(isA<LegadoJsFileException>()),
      );
    });

    test('zip entry text, unzip, txt-in-folder', () {
      final archive = Archive()
        ..addFile(ArchiveFile.string('dir/hello.txt', 'zip你好'))
        ..addFile(ArchiveFile.string('b.txt', '第二'));
      final zipBytes = ZipEncoder().encode(archive);
      expect(
        LegadoJsFileStore.zipEntryText(zipBytes, 'dir/hello.txt'),
        'zip你好',
      );
      store.writeBytes('pack.zip', zipBytes);
      final folder = store.unzip('pack.zip');
      expect(store.readText('$folder/dir/hello.txt'), 'zip你好');
      final joined = store.txtInFolder(folder);
      expect(joined, contains('zip你好'));
      expect(joined, contains('第二'));
      expect(store.exists(folder), isFalse);
    });

    test('zip traversal entry is rejected', () {
      final archive = Archive()
        ..addFile(ArchiveFile.string('../evil.txt', 'x'));
      final zipBytes = ZipEncoder().encode(archive);
      expect(
        () => LegadoJsFileStore.decodeZipEntries(zipBytes),
        throwsA(isA<LegadoJsFileException>()),
      );
    });

    test('download file name is md5 + safe extension', () {
      final name = LegadoJsFileStore.downloadFileName(
        'https://example.com/a/b.JS?x=1',
      );
      expect(name, endsWith('.js'));
      expect(name.length, 35);
      expect(
        LegadoJsFileStore.downloadFileName('https://example.com/noext'),
        hasLength(32),
      );
    });
  });

  group('legado deep link parse', () {
    test('bookSource / replaceRule / auto / yuedu forms', () {
      final a = parseLegadoImportLink(
        'legado://import/bookSource?src=https%3A%2F%2Fexample.com%2Fs.json',
      );
      expect(a!.type, LegadoImportType.bookSource);
      expect(a.srcUrl, 'https://example.com/s.json');

      final b = parseLegadoImportLink(
        'legado://import/replaceRule?src=https://example.com/r.json',
      );
      expect(b!.type, LegadoImportType.replaceRule);

      final c = parseLegadoImportLink(
        'yuedu://booksource/importonline?src=https://example.com/s.json',
      );
      expect(c!.type, LegadoImportType.bookSource);
    });

    test('unencoded src keeps its own query string', () {
      final link = parseLegadoImportLink(
        'legado://import/bookSource?src=https://example.com/s.json?a=1&b=2',
      );
      expect(link!.srcUrl, 'https://example.com/s.json?a=1&b=2');
    });

    test('unsupported types parse but are not importable', () {
      final link = parseLegadoImportLink(
        'legado://import/rssSource?src=https://example.com/r.json',
      );
      expect(link!.isSupported, isFalse);
      expect(link.rawType, 'rssSource');
    });

    test('non-legado and non-http src are rejected', () {
      expect(parseLegadoImportLink('https://example.com'), isNull);
      expect(
        parseLegadoImportLink('legado://import/bookSource?src=file:///etc/x'),
        isNull,
      );
      expect(parseLegadoImportLink('legado://import/bookSource'), isNull);
    });

    test('auto sniffing', () {
      expect(
        sniffLegadoPayload('[{"bookSourceUrl":"https://x"}]'),
        LegadoImportType.bookSource,
      );
      expect(
        sniffLegadoPayload('[{"pattern":"广告"}]'),
        LegadoImportType.replaceRule,
      );
      expect(sniffLegadoPayload('[]'), LegadoImportType.unsupported);
    });
  });

  group('replace rule legado import', () {
    test('scoped rules import disabled, global enabled', () async {
      final store = ReplaceRuleStore.instance;
      store.debugSetRules(const <ReplaceRule>[]);
      final count = await store.importLegadoRules(
        jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'name': '去广告',
            'pattern': '广告',
            'replacement': '',
            'isRegex': false,
            'isEnabled': true,
          },
          <String, dynamic>{
            'name': '某书专用',
            'pattern': 'x',
            'scope': '某书',
            'isEnabled': true,
          },
        ]),
      );
      expect(count, 2);
      expect(store.rules.first.enabled, isTrue);
      expect(store.rules.last.enabled, isFalse);
      expect(store.rules.last.bookTitle, '某书');
      store.debugSetRules(const <ReplaceRule>[]);
    });
  });

  group('engine P2 fields (local server)', () {
    late HttpServer server;
    late int port;
    late SourceNetworkGuard originalGuard;
    final requestTimes = <int>[];

    setUp(() async {
      requestTimes.clear();
      SourceRateLimiters.resetAll();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server.port;
      originalGuard = SourceHttp.networkGuard;
      SourceHttp.networkGuard = SourceNetworkGuard(
        resolver: (host) async => <InternetAddress>[
          InternetAddress('93.184.216.34'),
        ],
        connector: (address, p) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, p),
      );
      server.listen((request) async {
        requestTimes.add(DateTime.now().millisecondsSinceEpoch);
        final path = request.uri.path;
        request.response.headers.contentType = ContentType.json;
        final Object body;
        if (path == '/book/1') {
          body = <String, dynamic>{
            'name': '测试书',
            'author': '甲',
            'tocUrl': '/toc/1',
            'downloads': <String>[
              '/dl/a.txt',
              'https://cdn.example.com/b.epub',
            ],
            'rename': false,
          };
        } else if (path == '/toc/1' || path == '/toc/real') {
          body = <String, dynamic>{
            'chapters': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': '11',
                'title': '第一章',
                'vip': true,
                'pay': false,
              },
              <String, dynamic>{
                'id': '12',
                'title': '第二章',
                'vip': true,
                'pay': true,
              },
            ],
          };
        } else {
          body = <String, dynamic>{};
        }
        request.response.write(jsonEncode(body));
        await request.response.close();
      });
    });

    tearDown(() async {
      SourceHttp.networkGuard = originalGuard;
      SourceRateLimiters.resetAll();
      await server.close(force: true);
    });

    Map<String, dynamic> sourceJson({String? concurrentRate}) =>
        <String, dynamic>{
          'bookSourceUrl': 'http://fixture.test:$port',
          'bookSourceName': 'P2源',
          if (concurrentRate != null) 'concurrentRate': concurrentRate,
          'ruleBookInfo': <String, dynamic>{
            'name': r'$.name',
            'author': r'$.author',
            'tocUrl': r'$.tocUrl',
            'downloadUrls': r'$.downloads[*]',
            'canReName': r'$.rename',
          },
          'ruleToc': <String, dynamic>{
            'chapterList': r'$.chapters[*]',
            'chapterName': r'$.title',
            'chapterUrl': r'/read/{{\$.id}}',
            'isVip': r'$.vip',
            'isPay': r'$.pay',
          },
        };

    test('downloadUrls resolved, canReName false, isVip/isPay', () async {
      final engine = LegadoEngine(BookSource(sourceJson()));
      final info = await engine.bookInfo('http://fixture.test:$port/book/1');
      expect(info.downloadUrls, <String>[
        'http://fixture.test:$port/dl/a.txt',
        'https://cdn.example.com/b.epub',
      ]);
      expect(info.canReName, isFalse);
      final chapters = await engine.chapters(info);
      expect(chapters.map((c) => (c.isVip, c.isPay)), <(bool, bool)>[
        (true, false),
        (true, true),
      ]);
      engine.dispose();
    });

    test('concurrentRate spaces real requests', () async {
      final engine = LegadoEngine(
        BookSource(sourceJson(concurrentRate: '300')),
      );
      await engine.bookInfo('http://fixture.test:$port/book/1');
      await engine.bookInfo('http://fixture.test:$port/book/1');
      expect(requestTimes, hasLength(2));
      expect(requestTimes[1] - requestTimes[0], greaterThanOrEqualTo(280));
      engine.dispose();
    });
  });

  group('JS P2 bindings', () {
    test('file APIs, importScript, event helpers', () async {
      final root = await Directory.systemTemp.createTemp('moli_js6_');
      addTearDown(() => root.delete(recursive: true));
      final js = LegadoJs(
        jsLib: '',
        sourceKey: 'https://example.com',
        readVariable: () => '',
        writeVariable: (_) {},
        cacheDirectoryProvider: () => root.path,
        concurrentRate: '1000',
      );
      addTearDown(js.dispose);
      expect(
        js.eval("java.writeFile('a/b.txt','你好'); java.readTxtFile('a/b.txt')"),
        '你好',
      );
      expect(js.eval("java.getFile('a/b.txt')"), 'a/b.txt');
      expect(
        () => js.eval("java.readTxtFile('../secret')"),
        throwsA(isA<LegadoJsException>()),
      );
      expect(
        js.eval(
          "java.writeFile('lib.js','function moliSix(){return 6;}');"
          "java.importScript('lib.js'); moliSix()",
        ),
        6,
      );
      expect(js.eval('java.getWebViewUA().indexOf("Mozilla")'), 0);
      expect(js.eval("typeof java.getResponse"), 'function');
      expect(js.eval('java.getResponse()'), isNull);
      expect(js.eval('source.getConcurrentRate()'), '1000');
      js.eval("source.setConcurrentRate('2/5000')");
      expect(js.concurrentRate, '2/5000');
      expect(js.eval('typeof source.getHeaderMap'), 'function');
      expect(js.eval('typeof java.un7zFile'), 'function');
      expect(
        () => js.eval("java.un7zFile('x.7z')"),
        throwsA(isA<LegadoJsException>()),
      );
    });

    test('coverDecodeJs byte transform + eventListener', () async {
      final engine = LegadoEngine(
        BookSource(<String, dynamic>{
          'bookSourceUrl': 'https://example.com',
          'eventListener':
              'function eventListener(event, book) {'
              ' java.toast(event + ":" + book.name);'
              ' if (event === "clickCustomButton") java.reGetBook(); }',
          'ruleBookInfo': <String, dynamic>{
            'coverDecodeJs':
                'var out=[]; for (var i=0;i<result.length;i++)'
                ' out.push(result[i] ^ 0xFF); out;',
          },
        }),
      );
      addTearDown(engine.dispose);
      final decoded = await engine.decodeCoverBytes(
        Uint8List.fromList(<int>[0, 255, 0x89]),
        coverUrl: 'https://example.com/c.jpg',
      );
      expect(decoded, <int>[255, 0, 0x76]);
      final result = await engine.runSourceEvent(
        'clickCustomButton',
        book: <String, dynamic>{'name': '测试书'},
        buttonTitle: '签到',
      );
      expect(result.toasts, <String>['clickCustomButton:测试书']);
      expect(result.reGetBook, isTrue);
    });

    test('preUpdateJs rewrites tocUrl via book mutation', () async {
      final tocJson = Uri.encodeComponent(
        jsonEncode(<String, dynamic>{
          'chapters': <Map<String, dynamic>>[
            <String, dynamic>{'title': '第一章', 'url': '/read/1'},
          ],
        }),
      );
      final engine = LegadoEngine(
        BookSource(<String, dynamic>{
          'bookSourceUrl': 'https://example.com',
          'ruleToc': <String, dynamic>{
            'preUpdateJs': "book.tocUrl = 'data:application/json,$tocJson';",
            'chapterList': r'$.chapters[*]',
            'chapterName': r'$.title',
            'chapterUrl': r'$.url',
          },
        }),
      );
      addTearDown(engine.dispose);
      final chapters = await engine.chapters(
        const SourceBookInfo(
          bookUrl: 'https://example.com/book/1',
          tocUrl: 'https://example.com/toc/stale',
          name: '测试书',
        ),
      );
      expect(chapters.single.title, '第一章');
    });
  }, skip: _quickJsSkip());
}
