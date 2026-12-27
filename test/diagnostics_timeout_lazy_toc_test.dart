import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/aggregate_search.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js_host.dart';
import 'package:moli_reader/features/sources/source_check.dart';
import 'package:moli_reader/features/sources/source_debug.dart';
import 'package:moli_reader/features/sources/source_http.dart';

void _guardToLoopback() {
  final originalGuard = SourceHttp.networkGuard;
  addTearDown(() => SourceHttp.networkGuard = originalGuard);
  SourceHttp.networkGuard = SourceNetworkGuard(
    resolver: (host) async => <InternetAddress>[
      InternetAddress('93.184.216.34'),
    ],
    connector: (address, port) =>
        Socket.startConnect(InternetAddress.loopbackIPv4, port),
  );
}

void main() {
  group('超时默认值（慢源给足时间）', () {
    test('引擎/HTTP/JS/聚合/校验均为分钟级宽松上限', () {
      expect(LegadoEngine.defaultRequestTimeout, const Duration(seconds: 300));
      expect(
        LegadoEngine.defaultOperationTimeout,
        const Duration(seconds: 600),
      );
      expect(LegadoEngine.maxOperationTimeout, const Duration(seconds: 1800));
      expect(LegadoJsBudget.defaultOperationMs, 300000);
      expect(LegadoJsBudget.maxOperationMs, 600000);
      expect(
        const AggregateSearchPolicy().perSourceTimeout,
        const Duration(seconds: 60),
      );
      expect(
        SourceChecker(_FakeProbe()).stepTimeout,
        const Duration(seconds: 300),
      );
    });
  });

  group('一键校验搜索换词重试', () {
    test('默认词为空自动换备用词并写日志', () async {
      SourceDebugLog.instance.clear();
      final probe = _FakeProbe(emptyKeywords: {'斗破苍穹'});
      final source = BookSource(<String, dynamic>{
        'bookSourceName': '塔读类测试源',
        'bookSourceUrl': 'https://tadu.example.com',
        'searchUrl': 'https://tadu.example.com/s?k={{key}}',
        'exploreUrl': '分类::https://tadu.example.com/list',
      });
      final report = await SourceChecker(probe).run(source);
      expect(probe.searched, ['斗破苍穹', '斗破']);
      final search = report.firstWhere((r) => r.step == SourceCheckStep.search);
      expect(search.status, SourceCheckStatus.pass);
      expect(search.detail, contains('备用词「斗破」'));
      expect(
        SourceDebugLog.instance
            .entriesFor(source.key)
            .any((e) => e.message.contains('换备用词「斗破」重试')),
        isTrue,
      );
    });

    test('源定义 checkKeyWord 优先', () async {
      final probe = _FakeProbe();
      final source = BookSource(<String, dynamic>{
        'bookSourceName': '自定义校验词源',
        'bookSourceUrl': 'https://custom.example.com',
        'searchUrl': 'https://custom.example.com/s?k={{key}}',
        'ruleSearch': <String, dynamic>{'checkKeyWord': '凡人修仙传'},
      });
      await SourceChecker(probe).run(source);
      expect(probe.searched.first, '凡人修仙传');
    });
  });

  group('目录懒加载：首批先出 + 字段按需', () {
    test('分页逐页回调、chapterUrl 首次访问才求值并缓存', () async {
      _guardToLoopback();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path == '/toc2') {
          request.response.write(
            '{"list":[{"name":"第三章","url":"/c3"}],"next":""}',
          );
        } else {
          request.response.write(
            '{"list":[{"name":"第一章","url":"/c1"},'
            '{"name":"第二章","url":"/c2"}],'
            '"next":"http://fixture.test:${server.port}/toc2"}',
          );
        }
        await request.response.close();
      });
      final engine = LegadoEngine(
        BookSource(<String, dynamic>{
          'bookSourceUrl': 'http://fixture.test:${server.port}',
          'bookSourceName': '懒目录测试源',
          'ruleToc': <String, dynamic>{
            'chapterList': r'$.list',
            'chapterName': 'name',
            'chapterUrl': 'url',
            'nextTocUrl': 'next',
          },
        }),
      );
      final partials = <(int, bool)>[];
      final toc = await engine.chapters(
        SourceBookInfo(
          bookUrl: 'http://fixture.test:${server.port}/book',
          tocUrl: 'http://fixture.test:${server.port}/toc',
          name: '测试书',
          author: '作者',
        ),
        onPartial: (partial, complete) =>
            partials.add((partial.length, complete)),
      );
      // 第一页 2 章先出（未完成），第二页补齐 3 章，最后 complete。
      expect(partials, [(2, false), (3, false), (3, true)]);
      expect(toc.map((c) => c.title), ['第一章', '第二章', '第三章']);
      // 声明式 chapterUrl 未访问前不求值。
      expect(toc.first.locatorResolved, isFalse);
      expect(toc.first.locator, contains('/c1'));
      expect(toc.first.locatorResolved, isTrue);
      expect(toc.first.locator, contains('/c1'));
    });

    test('目录为空日志带命中数与响应 code', () async {
      _guardToLoopback();
      SourceDebugLog.instance.clear();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"code":40301,"message":"toc denied"}');
        await request.response.close();
      });
      final engine = LegadoEngine(
        BookSource(<String, dynamic>{
          'bookSourceUrl': 'http://fixture.test:${server.port}',
          'bookSourceName': '空目录诊断源',
          'ruleToc': <String, dynamic>{
            'chapterList': r'$.list',
            'chapterName': 'name',
            'chapterUrl': 'url',
          },
        }),
      );
      final toc = await engine.chapters(
        SourceBookInfo(
          bookUrl: 'http://fixture.test:${server.port}/book',
          tocUrl: 'http://fixture.test:${server.port}/toc',
          name: '测试书',
          author: '作者',
        ),
      );
      expect(toc, isEmpty);
      expect(
        SourceDebugLog.instance
            .entriesFor(engine.source.key)
            .any(
              (e) =>
                  e.level == SourceDebugLevel.error &&
                  e.message.contains('目录为空') &&
                  e.message.contains('code=40301') &&
                  e.message.contains('toc denied'),
            ),
        isTrue,
      );
    });

    test('正文为空抛错带诊断、HTTP 非 200 有日志', () async {
      _guardToLoopback();
      SourceDebugLog.instance.clear();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.statusCode = 403;
        request.response.write('{"code":403,"message":"blocked by waf"}');
        await request.response.close();
      });
      final engine = LegadoEngine(
        BookSource(<String, dynamic>{
          'bookSourceUrl': 'http://fixture.test:${server.port}',
          'bookSourceName': '正文诊断源',
          'ruleContent': <String, dynamic>{'content': r'$.content'},
        }),
      );
      await expectLater(
        engine.chapterContent(
          'http://fixture.test:${server.port}/c1',
          bookName: '测试书',
          chapterTitle: '第一章',
        ),
        throwsA(
          predicate<Object>(
            (e) =>
                e.toString().contains('HTTP 403') &&
                e.toString().contains('blocked by waf'),
          ),
        ),
      );
      expect(
        SourceDebugLog.instance
            .entriesFor(engine.source.key)
            .any(
              (e) =>
                  e.level == SourceDebugLevel.error &&
                  e.message.contains('HTTP 403'),
            ),
        isTrue,
      );
    });
  });
}

class _FakeProbe implements SourceCheckProbe {
  _FakeProbe({this.emptyKeywords = const <String>{}});

  final Set<String> emptyKeywords;
  final List<String> searched = <String>[];

  @override
  Future<List<SourceBookItem>> search(BookSource source, String keyword) async {
    searched.add(keyword);
    if (emptyKeywords.contains(keyword)) return const <SourceBookItem>[];
    return <SourceBookItem>[
      SourceBookItem(
        sourceUrl: source.bookSourceUrl,
        title: '斗破苍穹',
        author: '天蚕土豆',
        bookUrl: '${source.bookSourceUrl}/book/1',
      ),
    ];
  }

  @override
  Future<List<SourceCategory>> exploreCategories(BookSource source) async =>
      const <SourceCategory>[];

  @override
  Future<List<SourceBookItem>> exploreList(
    BookSource source,
    SourceCategory category,
  ) async => const <SourceBookItem>[];

  @override
  Future<SourceBookInfo> bookInfo(BookSource source, String bookUrl) async =>
      SourceBookInfo(
        bookUrl: bookUrl,
        tocUrl: '$bookUrl/toc',
        name: '斗破苍穹',
        author: '天蚕土豆',
      );

  @override
  Future<List<SourceChapterItem>> chapters(
    BookSource source,
    SourceBookInfo info,
  ) async => <SourceChapterItem>[
    SourceChapterItem(title: '第一章', locator: '${info.bookUrl}/c1'),
  ];

  @override
  Future<String> chapterText(
    BookSource source, {
    required String bookUrl,
    required String locator,
    String? bookName,
    String? chapterTitle,
  }) async => '正文内容';
}
