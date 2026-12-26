import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/source_http.dart';

/// Real-source regression for the two sources published at
/// https://sy.vv9v.cn/download/adf33e0d11769f912ba27fe885d3b2af.json
/// (塔读小说 + 得间小说). No domain-specific branch is used in the engine:
/// this only verifies the generic Legado JS crypto / JavaImporter / cache /
/// layout-style compatibility layer against real jsLib and exploreUrl rules.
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
  const host = 'reader.tadu.test';
  late HttpServer server;
  late int port;
  late SourceNetworkGuard originalGuard;
  final ajaxRequests = <String>[];

  String base() => 'http://$host:$port';

  List<BookSource> loadSources() => BookSource.parseJson(
    File('test/fixtures/vv9v_tadu_dejian.json')
        .readAsStringSync()
        .replaceAll('https://reader.tadu.com', base()),
  );

  setUp(() async {
    ajaxRequests.clear();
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
      final body = await utf8.decoder.bind(request).join();
      ajaxRequests.add(
        '${request.method} ${request.uri.path} '
        '${request.headers.value('x-client') ?? ''} '
        '${request.headers.value('cookie') ?? ''} $body',
      );
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'code': 0,
          'data': {'token': 'test-token', 'refreshToken': 'test-refresh'},
        }),
      );
      await request.response.close();
    });
  });

  tearDown(() async {
    SourceHttp.networkGuard = originalGuard;
    await server.close(force: true);
  });

  test('塔读 exploreUrl runs jsLib crypto through generic Legado APIs', () async {
    final tadu = loadSources().first;
    expect(tadu.bookSourceName, '塔读小说');
    final engine = LegadoEngine(tadu, androidId: () => 'test-id');
    final categories = await engine.exploreCategories();

    expect(categories.length, greaterThan(40));
    expect(categories.length, greaterThan(40));
    SourceCategory find(String title) =>
        categories.firstWhere((c) => c.title == title);

    final keyword = find('☃关键词:书名/作者🔖');
    expect(keyword.type, 'text');
    expect(keyword.flexGrow, 1);
    expect(keyword.flexBasisPercent, 0.6);

    final search = find('📤搜索');
    expect(search.type, 'button');
    expect(search.flexBasisPercent, -1);
    expect(search.action, contains('java.searchBook'));

    final gender = find('🚻性别');
    expect(gender.type, 'select');
    expect(gender.chars, ['♂️男频', '♀️女频']);
    expect(gender.action, contains('java.refreshExplore'));

    final status = find('📊 状态');
    expect(status.chars, contains('完结'));
    expect(status.flexBasisPercent, 0.4);

    final style = find('职场官场');
    expect(style.flexGrow, 1);
    expect(style.flexBasisPercent, 0.25);
    expect(style.url, contains('getUrl('));
    // Resolving the category URL runs getUrl() -> register ajax + DES/AES/HMAC.
    await engine.exploreList(style, 1);
    expect(ajaxRequests.length, greaterThanOrEqualTo(2));
    final register = ajaxRequests.firstWhere((r) => r.contains('register'));
    expect(register, contains('tdcn='));
    expect(register, contains('bearer='));
    expect(
      ajaxRequests.firstWhere((r) => r.contains('categoryBooks')),
      contains('tdcn='),
    );
  }, skip: _quickJsSkip());

  test('得间 JavaImporter RSA sign and exploreUrl style layout', () async {
    final dejian = loadSources().last;
    expect(dejian.bookSourceName, '得间小说');
    final js = LegadoJs(
      jsLib: dejian.jsLib,
      sourceKey: dejian.key,
      readVariable: () => '',
      writeVariable: (_) {},
    );
    try {
      expect(
        js.eval("sign('timestamp=123&usr=456')"),
        'm56jF1bJ02jOmzNV5V3/FK9i+zIImACGfbXjpBQFuwaRkbgB/RsnZuHdQ5Nat1z2DCfBpPFs1Oj2wCUAasB/wCSu97LTiIF9Z1VvJ00VhkUO2FTDuUivTsS0Gd9D3t1+47JRrWFh9e8X3zI8KoJXJftMAPupnMzY+mSW6hMN/Ts=',
      );
    } finally {
      js.dispose();
    }

    final categories = await LegadoEngine(dejian).exploreCategories();
    expect(categories.length, greaterThan(5));
    final channel = categories.firstWhere((c) => c.title == '频道');
    expect(channel.type, 'select');
    expect(channel.chars, ['男频', '女频']);
    expect(channel.flexBasisPercent, 1);
    final rank = categories.firstWhere((c) => c.title == '推荐榜');
    expect(rank.flexBasisPercent, 0.4);
    expect(rank.url, contains('sign='));
    expect(rank.url, contains('timestamp='));
  }, skip: _quickJsSkip());
}
