import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/source_http.dart';

/// Regression: 塔读小说 TOC emptied with
/// `cannot read property 'length' of undefined` because ruleBookInfo.init
/// returns a JSON *string* and the tocUrl @js script does
/// `JSON.parse(String(result))` to extract bookInfo.id. The engine
/// decoded the init JSON into a Map before running field rules, so
/// String(result) was "[object Object]", the id came out empty, and
/// the directory request returned data without chapters. Legado keeps
/// the init output verbatim as the rule content, so a pure @js field
/// rule must see the original string while declarative rules keep
/// working on the decoded value.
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
  test('bookInfo @js tocUrl sees raw init JSON string, declarative '
      'fields see decoded value', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final originalGuard = SourceHttp.networkGuard;
    addTearDown(() => SourceHttp.networkGuard = originalGuard);
    SourceHttp.networkGuard = SourceNetworkGuard(
      resolver: (host) async => <InternetAddress>[
        InternetAddress('93.184.216.34'),
      ],
      connector: (address, port) =>
          Socket.startConnect(InternetAddress.loopbackIPv4, port),
    );
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'code': 100,
          'data': {
            'bookInfo': {'id': 1012374, 'title': '天启神图', 'authors': '太阳无限'},
          },
        }),
      );
      await request.response.close();
    });
    final base = 'http://fixture.test:${server.port}';
    final engine = LegadoEngine(
      BookSource(<String, dynamic>{
        'bookSourceUrl': base,
        'bookSourceName': 'init 结果形态源',
        'ruleBookInfo': <String, dynamic>{
          'init':
              '<js>var res = JSON.parse(result); '
              'JSON.stringify(res.data);</js>',
          'name': 'bookInfo.title',
          'author': 'bookInfo.authors',
          'tocUrl':
              "@js:var d = JSON.parse(String(result || '')); "
              "'$base/book/directory/list?bookId=' + d.bookInfo.id;",
        },
      }),
    );
    final info = await engine.bookInfo('$base/book/info/book?bookId=1012374');
    expect(info.name, '天启神图');
    expect(info.author, '太阳无限');
    expect(info.tocUrl, '$base/book/directory/list?bookId=1012374');
  }, skip: _quickJsSkip());
}
