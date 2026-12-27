import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/features/sources/aggregate_search.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/manual_proxy.dart';
import 'package:moli_reader/features/sources/replace_rule.dart';
import 'package:moli_reader/features/sources/socks5.dart';
import 'package:moli_reader/features/sources/source_check.dart';
import 'package:moli_reader/features/sources/source_debug.dart';
import 'package:moli_reader/features/sources/source_http.dart';

BookSource _source(
  String name, {
  int weight = 0,
  bool search = true,
  bool explore = true,
}) {
  return BookSource(<String, dynamic>{
    'bookSourceName': name,
    'bookSourceUrl': 'https://$name.example.com',
    if (search) 'searchUrl': 'https://$name.example.com/s?k={{key}}',
    if (explore) 'exploreUrl': '分类::https://$name.example.com/list',
    'weight': weight,
  });
}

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
  group('替换净化 replaceRule', () {
    test('字面/正则/分组/停用/按书/顺序', () {
      const rules = <ReplaceRule>[
        ReplaceRule(id: '1', name: '去广告', pattern: '广告', order: 0),
        ReplaceRule(
          id: '2',
          name: '网址',
          pattern: r'www\.(\S+)\.com',
          replacement: r'[$1]',
          isRegex: true,
          order: 1,
        ),
        ReplaceRule(
          id: '3',
          name: '停用',
          pattern: '正文',
          replacement: 'X',
          enabled: false,
          order: 2,
        ),
        ReplaceRule(
          id: '4',
          name: '按书',
          pattern: '他',
          replacement: '她',
          bookId: 'book-a',
          order: 3,
        ),
      ];
      expect(
        applyReplaceRules('广告正文 www.example.com 他', rules, bookId: 'book-a'),
        '正文 [example] 她',
      );
      expect(applyReplaceRules('广告正文 他', rules, bookId: 'book-b'), '正文 他');
      // 顺序：先 a→b 再 b→c
      const ordered = <ReplaceRule>[
        ReplaceRule(
          id: 'a',
          name: '',
          pattern: 'a',
          replacement: 'b',
          order: 0,
        ),
        ReplaceRule(
          id: 'b',
          name: '',
          pattern: 'b',
          replacement: 'c',
          order: 1,
        ),
      ];
      expect(applyReplaceRules('a', ordered), 'c');
    });

    test('校验与坏正则不打断', () {
      expect(
        const ReplaceRule(id: 'x', name: '', pattern: '').validate(),
        isNotNull,
      );
      expect(
        const ReplaceRule(
          id: 'x',
          name: '',
          pattern: '(',
          isRegex: true,
        ).validate(),
        isNotNull,
      );
      expect(
        const ReplaceRule(
          id: 'x',
          name: '',
          pattern: '(',
          isRegex: true,
        ).applyToText('abc'),
        'abc',
      );
    });

    test('块套用：命中丢 spans，未命中返回原列表', () {
      final blocks = <ContentBlock>[
        const ContentBlock.paragraph('广告正文'),
        const ContentBlock.paragraph('干净'),
      ];
      const rules = <ReplaceRule>[
        ReplaceRule(id: '1', name: '', pattern: '广告'),
      ];
      final out = applyReplaceRulesToBlocks(blocks, rules);
      expect(out.first.text, '正文');
      expect(out.last.text, '干净');
      expect(
        identical(applyReplaceRulesToBlocks(blocks, const []), blocks),
        isTrue,
      );
    });

    test('store 持久化往返', () async {
      final store = ReplaceRuleStore.instance;
      final saved = <String, String>{};
      await store.bind(
        read: (key) async => saved[key],
        write: (key, value) async => saved[key] = value,
      );
      final rule = await store.add(
        const ReplaceRule(
          id: '',
          name: '去水印',
          pattern: '水印',
          bookId: 'book-a',
          bookTitle: '某书',
        ),
      );
      expect(saved[ReplaceRuleStore.settingKey], contains('去水印'));
      await store.reload();
      expect(store.rules.single.id, rule.id);
      expect(store.rulesForBook('book-a').single.name, '去水印');
      await store.setEnabled(rule.id, false);
      expect(store.rules.single.enabled, isFalse);
      await store.remove(rule.id);
      expect(store.rules, isEmpty);
    });
  });

  group('聚合搜索', () {
    test('weight 只解析兼容，不影响顺序', () async {
      final d = BookSource(<String, dynamic>{
        'bookSourceName': 'd',
        'bookSourceUrl': 'https://d.example.com',
        'weight': '7',
      });
      expect(d.weight, 7);
      // 快源先出；weight 高但慢的源不插队。
      final slowHigh = _source('slowHigh', weight: 99);
      final fastLow = _source('fastLow', weight: 0);
      final streamed = <String>[];
      final outcomes = await runAggregateSearch(
        sources: [slowHigh, fastLow],
        load: (source) async {
          await Future<void>.delayed(
            Duration(milliseconds: source == slowHigh ? 120 : 10),
          );
          return const <SourceBookItem>[];
        },
        onOutcome: (o) => streamed.add(o.source.bookSourceName),
      );
      expect(outcomes.map((o) => o.source.bookSourceName), [
        'fastLow',
        'slowHigh',
      ]);
      expect(streamed, ['fastLow', 'slowHigh']);
    });

    test('跨源去重保留先到者；合并列表分档与来源数', () {
      SourceBookItem item(String title, String author, String url) =>
          SourceBookItem(
            sourceUrl: 'https://x.example.com',
            title: title,
            author: author,
            bookUrl: url,
          );
      final first = _source('first', weight: 1);
      final second = _source('second', weight: 10);
      final outcomes = <AggregateSourceOutcome>[
        AggregateSourceOutcome(
          source: first,
          items: [
            item('斗破 苍穹', '天蚕土豆', 'https://f/1'),
            item('斗破苍穹外传', '别人', 'https://f/2'),
          ],
        ),
        AggregateSourceOutcome(
          source: second,
          items: [
            item('斗破苍穹', '天蚕 土豆', 'https://s/1'),
            item('另一本', '斗破苍穹迷', 'https://s/2'),
            item('无关书', '路人', 'https://s/3'),
          ],
        ),
      ];
      final deduped = dedupeAggregateResults(outcomes);
      expect(deduped[first.key]!.length, 2);
      expect(deduped[second.key]!.map((i) => i.title), ['另一本', '无关书']);
      // 单一合并列表：完全一致(合并2来源,保留先到) > 书名包含
      // > 作者匹配 > 其他。
      final merged = mergeAggregateResults(outcomes, '斗破苍穹');
      expect(merged.map((m) => m.item.title), [
        '斗破 苍穹',
        '斗破苍穹外传',
        '另一本',
        '无关书',
      ]);
      expect(merged.first.sourceCount, 2);
      expect(merged.first.source.bookSourceName, 'first');
      expect(merged.map((m) => m.matchTier), [0, 1, 2, 3]);
    });

    test('并发上限与单源超时', () async {
      var inFlight = 0;
      var maxInFlight = 0;
      final sources = [for (var i = 0; i < 8; i++) _source('s$i')];
      final outcomes = await runAggregateSearch(
        sources: sources,
        policy: const AggregateSearchPolicy(
          maxConcurrent: 3,
          perSourceTimeout: Duration(milliseconds: 120),
        ),
        load: (source) async {
          inFlight++;
          maxInFlight = maxInFlight < inFlight ? inFlight : maxInFlight;
          try {
            if (source.bookSourceName == 's7') {
              await Future<void>.delayed(const Duration(seconds: 2));
            } else {
              await Future<void>.delayed(const Duration(milliseconds: 30));
            }
            return const <SourceBookItem>[];
          } finally {
            inFlight--;
          }
        },
      );
      expect(maxInFlight, lessThanOrEqualTo(3));
      expect(outcomes.length, 8);
      final slow = outcomes.firstWhere((o) => o.source.bookSourceName == 's7');
      expect(slow.ok, isFalse);
      expect(slow.error, isA<TimeoutException>());
      expect(outcomes.where((o) => o.ok).length, 7);
    });
  });

  group('手动代理配置', () {
    test('校验', () {
      expect(
        const ManualProxyConfig(
          mode: ManualProxyMode.manual,
          host: '127.0.0.1',
          port: 7890,
        ).validate(),
        isNull,
      );
      expect(
        const ManualProxyConfig(
          mode: ManualProxyMode.manual,
          host: 'http://127.0.0.1',
          port: 7890,
        ).validate(),
        isNotNull,
      );
      expect(
        const ManualProxyConfig(
          mode: ManualProxyMode.manual,
          host: '127.0.0.1',
          port: 70000,
        ).validate(),
        isNotNull,
      );
      expect(
        const ManualProxyConfig(
          mode: ManualProxyMode.manual,
          host: '127.0.0.1',
          port: 7890,
          username: 'u',
        ).validate(),
        contains('SOCKS5'),
      );
      expect(
        const ManualProxyConfig(
          mode: ManualProxyMode.manual,
          type: ManualProxyType.socks5,
          host: '127.0.0.1',
          port: 7890,
          username: 'u',
          password: 'p',
        ).validate(),
        isNull,
      );
    });

    test('bypass 与坏配置回退跟随系统', () {
      const config = ManualProxyConfig(
        mode: ManualProxyMode.manual,
        host: '127.0.0.1',
        port: 7890,
        nonProxyHosts: '*.example.com, localhost',
      );
      expect(config.bypasses(Uri.parse('https://a.example.com/x')), isTrue);
      expect(config.bypasses(Uri.parse('https://other.com/x')), isFalse);
      final bad = ManualProxyConfig.tryParse(
        jsonEncode(<String, dynamic>{
          'mode': 'manual',
          'type': 'http',
          'host': '',
          'port': 0,
        }),
      );
      expect(bad.mode, ManualProxyMode.system);
    });

    test('手动 HTTP 代理端到端（本地假代理）', () async {
      final seen = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final sub = server.listen((request) async {
        seen.add('${request.method} ${request.uri}');
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.text
          ..write('via-manual-proxy');
        await request.response.close();
      });
      addTearDown(() async {
        SourceHttp.setManualProxy(const ManualProxyConfig());
        await sub.cancel();
        await server.close(force: true);
      });
      SourceHttp.setManualProxy(
        ManualProxyConfig(
          mode: ManualProxyMode.manual,
          host: '127.0.0.1',
          port: server.port,
        ),
      );
      expect(SourceHttp.proxyDescription, contains('手动 HTTP 代理'));
      final result = await SourceHttp.request('http://example.com/book');
      expect(result.body, 'via-manual-proxy');
      expect(seen.single, contains('http://example.com/book'));
    });
  });

  group('SOCKS5', () {
    Future<({ServerSocket server, int port})> fakeSocks({
      String? expectUser,
      String? expectPass,
      int reply = 0,
      required int originPort,
    }) async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((client) async {
        final buffer = BytesBuilder(copy: false);
        final waiters = <({int n, Completer<Uint8List> c})>[];
        void pump() {
          while (waiters.isNotEmpty && buffer.length >= waiters.first.n) {
            final all = buffer.takeBytes();
            final w = waiters.removeAt(0);
            w.c.complete(Uint8List.fromList(all.sublist(0, w.n)));
            if (all.length > w.n) buffer.add(all.sublist(w.n));
          }
        }

        final sub = client.listen((chunk) {
          buffer.add(chunk);
          pump();
        });
        Future<Uint8List> read(int n) {
          final c = Completer<Uint8List>();
          waiters.add((n: n, c: c));
          pump();
          return c.future;
        }

        try {
          final greeting = await read(2);
          final methods = await read(greeting[1]);
          final useAuth = expectUser != null;
          client.add(<int>[5, useAuth ? 2 : 0]);
          await client.flush();
          expect(methods, contains(useAuth ? 2 : 0));
          if (useAuth) {
            final head = await read(2);
            final user = utf8.decode(await read(head[1]));
            final passLen = (await read(1))[0];
            final pass = utf8.decode(await read(passLen));
            final ok = user == expectUser && pass == expectPass;
            client.add(<int>[1, ok ? 0 : 1]);
            await client.flush();
            if (!ok) {
              await sub.cancel();
              client.destroy();
              return;
            }
          }
          final request = await read(4);
          final atyp = request[3];
          if (atyp == 3) {
            final len = (await read(1))[0];
            await read(len);
          } else if (atyp == 1) {
            await read(4);
          } else {
            await read(16);
          }
          await read(2);
          client.add(<int>[5, reply, 0, 1, 127, 0, 0, 1, 0, 0]);
          await client.flush();
          if (reply != 0) {
            await sub.cancel();
            client.destroy();
            return;
          }
          final origin = await Socket.connect(
            InternetAddress.loopbackIPv4,
            originPort,
          );
          // 转发剩余与后续字节。
          if (buffer.length > 0) origin.add(buffer.takeBytes());
          sub.onData(origin.add);
          origin.listen(client.add, onDone: client.destroy);
        } catch (_) {
          client.destroy();
        }
      });
      return (server: server, port: server.port);
    }

    Future<({HttpServer server, int port})> origin() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response
          ..statusCode = 200
          ..write('via-socks5');
        await request.response.close();
      });
      return (server: server, port: server.port);
    }

    test('无认证隧道 + SourceHttp 手动 SOCKS5', () async {
      final o = await origin();
      final socks = await fakeSocks(originPort: o.port);
      addTearDown(() async {
        SourceHttp.setManualProxy(const ManualProxyConfig());
        await socks.server.close();
        await o.server.close(force: true);
      });
      SourceHttp.setManualProxy(
        ManualProxyConfig(
          mode: ManualProxyMode.manual,
          type: ManualProxyType.socks5,
          host: '127.0.0.1',
          port: socks.port,
        ),
      );
      expect(SourceHttp.proxyDescription, contains('SOCKS5'));
      final result = await SourceHttp.request('http://example.com/book');
      expect(result.body, 'via-socks5');
    });

    test('账号密码认证与失败', () async {
      final o = await origin();
      final socks = await fakeSocks(
        expectUser: 'u1',
        expectPass: 'p1',
        originPort: o.port,
      );
      addTearDown(() async {
        await socks.server.close();
        await o.server.close(force: true);
      });
      final socket = await socks5Connect(
        proxyHost: '127.0.0.1',
        proxyPort: socks.port,
        targetHost: 'example.com',
        targetPort: 80,
        username: 'u1',
        password: 'p1',
      );
      socket.destroy();
      await expectLater(
        socks5Connect(
          proxyHost: '127.0.0.1',
          proxyPort: socks.port,
          targetHost: 'example.com',
          targetPort: 80,
          username: 'u1',
          password: 'wrong',
        ),
        throwsA(
          isA<Socks5Exception>().having(
            (e) => e.message,
            'message',
            contains('账号或密码不正确'),
          ),
        ),
      );
    });

    test('代理拒绝目标时报中文原因', () async {
      final o = await origin();
      final socks = await fakeSocks(reply: 5, originPort: o.port);
      addTearDown(() async {
        await socks.server.close();
        await o.server.close(force: true);
      });
      await expectLater(
        socks5Connect(
          proxyHost: '127.0.0.1',
          proxyPort: socks.port,
          targetHost: 'example.com',
          targetPort: 80,
        ),
        throwsA(
          isA<Socks5Exception>().having(
            (e) => e.message,
            'message',
            contains('目标拒绝连接'),
          ),
        ),
      );
    });
  });

  group('一键校验', () {
    test('全链路通过', () async {
      final results = await SourceChecker(_FakeProbe()).run(_source('ok'));
      expect(
        results.map((r) => r.status),
        everyElement(SourceCheckStatus.pass),
      );
      expect(results.last.detail, contains('字'));
    });

    test('搜索失败时发现仍跑并供详情', () async {
      final results = await SourceChecker(
        _FakeProbe(searchError: Exception('boom')),
      ).run(_source('half'));
      final byStep = {for (final r in results) r.step: r};
      expect(byStep[SourceCheckStep.search]!.status, SourceCheckStatus.fail);
      expect(byStep[SourceCheckStep.explore]!.status, SourceCheckStatus.pass);
      expect(byStep[SourceCheckStep.detail]!.status, SourceCheckStatus.pass);
      expect(byStep[SourceCheckStep.content]!.status, SourceCheckStatus.pass);
    });

    test('无搜索无发现时下游跳过而非失败', () async {
      final results = await SourceChecker(_FakeProbe())
          .run(_source('none', search: false, explore: false));
      expect(
        results.map((r) => r.status),
        everyElement(SourceCheckStatus.skip),
      );
    });
  });

  group('调试日志', () {
    test('截断/上限/按源过滤', () {
      final log = SourceDebugLog.instance;
      log.clear();
      log.add(
        sourceKey: 'a',
        sourceName: 'A',
        stage: '搜索',
        message: 'x' * 3000,
      );
      log.add(sourceKey: 'b', sourceName: 'B', stage: '搜索', message: 'hi');
      expect(log.entriesFor('a').length, 1);
      expect(log.entries.first.message.length, lessThan(2100));
      log.clear();
      expect(log.entries, isEmpty);
    });

    test('java.log 汇聚到调试日志', () {
      final lines = <String>[];
      final js = LegadoJs(
        jsLib: '',
        sourceKey: 'log-test',
        readVariable: () => '',
        writeVariable: (_) {},
        onDebugLog: lines.add,
      );
      try {
        js.eval("java.log('hello', 42); console.log('world'); 1");
        expect(lines, containsAll(<String>['hello 42', 'world']));
      } finally {
        js.dispose();
      }
    }, skip: _quickJsSkip());
  });
}

class _FakeProbe implements SourceCheckProbe {
  _FakeProbe({this.searchError});

  final Object? searchError;

  SourceBookItem get _item => const SourceBookItem(
    sourceUrl: 'https://ok.example.com',
    title: '斗破苍穹',
    author: '天蚕土豆',
    bookUrl: 'https://ok.example.com/book/1',
  );

  @override
  Future<List<SourceBookItem>> search(BookSource source, String keyword) async {
    if (searchError != null) throw searchError!;
    return [_item];
  }

  @override
  Future<List<SourceCategory>> exploreCategories(BookSource source) async =>
      const <SourceCategory>[
        SourceCategory(title: '玄幻', url: 'https://ok.example.com/list'),
      ];

  @override
  Future<List<SourceBookItem>> exploreList(
    BookSource source,
    SourceCategory category,
  ) async => [_item];

  @override
  Future<SourceBookInfo> bookInfo(BookSource source, String bookUrl) async =>
      const SourceBookInfo(
        bookUrl: 'https://ok.example.com/book/1',
        tocUrl: 'https://ok.example.com/book/1/toc',
        name: '斗破苍穹',
        author: '天蚕土豆',
        lastChapter: '第100章',
      );

  @override
  Future<List<SourceChapterItem>> chapters(
    BookSource source,
    SourceBookInfo info,
  ) async => <SourceChapterItem>[
    SourceChapterItem(title: '第一章', locator: 'https://ok.example.com/book/1/1'),
  ];

  @override
  Future<String> chapterText(
    BookSource source, {
    required String bookUrl,
    required String locator,
    String? bookName,
    String? chapterTitle,
  }) async => '少年站在山巅，望着远方的云海，心中涌起万丈豪情。';
}
