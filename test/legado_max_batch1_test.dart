import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/legado_js_bridge.dart';
import 'package:moli_reader/features/sources/legado_url_spec.dart';
import 'package:moli_reader/features/sources/source_check.dart';
import 'package:moli_reader/features/sources/source_debug.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_login_model.dart';
import 'package:moli_reader/features/sources/source_service.dart';
import 'package:moli_reader/features/sources/source_store.dart';

/// Legado Max protocol batch 1: bodyJs, ruleToc.formatJs,
/// checkKeyWord, sourceUrls import wrapper, #requestWithoutUA,
/// loginUi options/label rows, md intros, and the
/// callBackJs + boolean eventListener/customButton shapes.

/// Null when QuickJS can actually evaluate here; otherwise the skip
/// reason (the cloud VM has no QuickJS native bridge).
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

/// Runs [body] against a loopback fixture server reachable as
/// `fixture.test` through the guarded HTTP stack.
Future<void> _serve(
  FutureOr<void> Function(HttpRequest request) handler,
  Future<void> Function(int port) body,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final originalGuard = SourceHttp.networkGuard;
  SourceHttp.cookieJar.clear();
  SourceHttp.networkGuard = SourceNetworkGuard(
    resolver: (host) async => <InternetAddress>[
      InternetAddress('93.184.216.34'),
    ],
    connector: (address, port) =>
        Socket.startConnect(InternetAddress.loopbackIPv4, port),
  );
  final subscription = server.listen((request) async {
    try {
      await handler(request);
    } finally {
      await request.response.close();
    }
  });
  try {
    await body(server.port);
  } finally {
    await subscription.cancel();
    await server.close(force: true);
    SourceHttp.networkGuard = originalGuard;
  }
}

void _json(HttpRequest request, Object body, {int status = 200}) {
  request.response.statusCode = status;
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(body));
}

BookSource _searchSource(int port, String searchUrl) =>
    BookSource(<String, dynamic>{
      'bookSourceUrl': 'http://fixture.test:$port',
      'bookSourceName': 'Max批次1源',
      'searchUrl': searchUrl,
      'ruleSearch': <String, dynamic>{
        'bookList': r'$.list[*]',
        'name': r'$.name',
        'bookUrl': r'$.url',
      },
    });

String _searchUrlWithOptions(Map<String, dynamic> options) =>
    '/search?q={{key}},${jsonEncode(options)}';

Future<void> _searchHandler(HttpRequest request) async {
  switch (request.uri.path) {
    case '/search':
      _json(request, <String, dynamic>{
        'list': <Map<String, String>>[
          <String, String>{'name': '原始书名', 'url': '/book/1'},
        ],
      });
    case '/xml':
      // JSON payload, XML content type: bodyJs must not run.
      request.response.headers.contentType = ContentType(
        'application',
        'xml',
        charset: 'utf-8',
      );
      request.response.write(
        jsonEncode(<String, dynamic>{
          'list': <Map<String, String>>[
            <String, String>{'name': '原始书名', 'url': '/book/1'},
          ],
        }),
      );
    case '/name':
      request.response.headers.contentType = ContentType.text;
      request.response.write('来自ajax');
    default:
      request.response.statusCode = 404;
      request.response.write('not found');
  }
}

void main() {
  // No TestWidgetsFlutterBinding: it mocks HttpClient with 400s,
  // and these tests talk to a real loopback fixture server.

  group('bodyJs URL 选项', () {
    test('url_spec 解析大小写不敏感且 encode 往返保留', () {
      for (final key in ['bodyJs', 'bodyjs', 'BODYJS', 'BodyJs']) {
        final spec = parseLegadoUrlSpec(
          '/search,${jsonEncode({key: 'result.trim()'})}',
          baseUrl: 'https://fixture.test',
        );
        expect(spec.bodyJs, 'result.trim()', reason: key);
        expect(spec.encode(), contains(key));
      }
      final plain = parseLegadoUrlSpec(
        '/search',
        baseUrl: 'https://fixture.test',
      );
      expect(plain.bodyJs, isNull);
    });

    test('bridge JS ajax 解析后缀/options 对象，copyWith/cacheKey 区分', () {
      String resolve(String url) => url;
      final fromSuffix = parseJsAjaxRequest(
        kind: 'ajax',
        urlArg: '/x,${jsonEncode({'bodyJs': 'result + "!"'})}',
        resolveUrl: resolve,
      );
      expect(fromSuffix.bodyJs, 'result + "!"');
      final fromOptions = parseJsAjaxRequest(
        kind: 'ajax',
        urlArg: '/x',
        optionsArg: <String, dynamic>{'BodyJs': 'result.toUpperCase()'},
        resolveUrl: resolve,
      );
      expect(fromOptions.bodyJs, 'result.toUpperCase()');

      const request = JsAjaxRequest(url: 'https://fixture.test/x');
      final withBodyJs = request.copyWith(bodyJs: 'result');
      expect(withBodyJs.bodyJs, 'result');
      expect(withBodyJs.cacheKey, isNot(request.cacheKey));
      expect(withBodyJs.copyWith(clearBodyJs: true).bodyJs, isNull);
      expect(
        withBodyJs.copyWith(url: 'https://fixture.test/y').bodyJs,
        'result',
      );
    });

    test('端到端：result/src/baseUrl 绑定，字符串返回值作新 body', () async {
      await _serve(_searchHandler, (port) async {
        final engine = LegadoEngine(
          _searchSource(
            port,
            _searchUrlWithOptions(<String, dynamic>{
              'bodyJs':
                  "src === result && baseUrl.indexOf('/search') >= 0 "
                  "? result.replace('原始', '改后') : result",
            }),
          ),
        );
        final items = await engine.search('原始');
        expect(items.single.title, '改后书名');
      });
    }, skip: _quickJsSkip());

    test('bodyJs 内 java.ajax 走 replay', () async {
      await _serve(_searchHandler, (port) async {
        final engine = LegadoEngine(
          _searchSource(
            port,
            _searchUrlWithOptions(<String, dynamic>{
              'bodyJs': "result.replace('原始', java.ajax('/name'))",
            }),
          ),
        );
        final items = await engine.search('原始');
        expect(items.single.title, '来自ajax书名');
      });
    }, skip: _quickJsSkip());

    test('bodyJs 报错沿用原 body 并记 debug', () async {
      await _serve(_searchHandler, (port) async {
        SourceDebugLog.instance.clear();
        final engine = LegadoEngine(
          _searchSource(
            port,
            _searchUrlWithOptions(<String, dynamic>{
              'bodyJs': "throw new Error('boom')",
            }),
          ),
        );
        final items = await engine.search('原始');
        expect(items.single.title, '原始书名');
        expect(
          SourceDebugLog.instance
              .entriesFor(engine.source.key)
              .any((e) => e.stage == 'bodyJs' && e.message.contains('boom')),
          isTrue,
        );
      });
    }, skip: _quickJsSkip());

    test('XML content-type 时不执行 bodyJs', () async {
      await _serve(_searchHandler, (port) async {
        final engine = LegadoEngine(
          _searchSource(
            port,
            '/xml?q={{key}},${jsonEncode({'bodyJs': "result.replace('原始', '改后')"})}',
          ),
        );
        final items = await engine.search('原始');
        expect(items.single.title, '原始书名');
      });
    }, skip: _quickJsSkip());

    test('js 选项返回字符串形态可覆盖 bodyJs', () async {
      await _serve(_searchHandler, (port) async {
        final engine = LegadoEngine(
          _searchSource(
            port,
            _searchUrlWithOptions(<String, dynamic>{
              'js':
                  "'/search?q=x,' + JSON.stringify({bodyJs: "
                  "\"result.replace('原始', '字符串形态')\"})",
            }),
          ),
        );
        final items = await engine.search('原始');
        expect(items.single.title, '字符串形态书名');
      });
    }, skip: _quickJsSkip());

    test('js 选项返回对象形态可覆盖 bodyJs', () async {
      await _serve(_searchHandler, (port) async {
        final engine = LegadoEngine(
          _searchSource(
            port,
            _searchUrlWithOptions(<String, dynamic>{
              'js': "({bodyJs: \"result.replace('原始', '对象形态')\"})",
            }),
          ),
        );
        final items = await engine.search('原始');
        expect(items.single.title, '对象形态书名');
      });
    }, skip: _quickJsSkip());
  });

  group('ruleToc.formatJs', () {
    BookSource tocSource(int port, String formatJs) =>
        BookSource(<String, dynamic>{
          'bookSourceUrl': 'http://fixture.test:$port',
          'bookSourceName': 'Max目录源',
          'ruleToc': <String, dynamic>{
            'chapterList': r'$.items[*]',
            'chapterName': r'$.title',
            'chapterUrl': r'$.url',
            'formatJs': formatJs,
          },
        });

    Future<void> tocHandler(HttpRequest request) async {
      _json(request, <String, dynamic>{
        'items': <Map<String, String>>[
          <String, String>{'title': '初入江湖', 'url': '/c/1'},
          <String, String>{'title': '风起云涌', 'url': '/c/2'},
        ],
      });
    }

    test('逐章回调 index/gInt/chapter/title/result 替换标题', () async {
      await _serve(tocHandler, (port) async {
        final engine = LegadoEngine(
          tocSource(
            port,
            "index + '/' + gInt + ' ' + result + ' ' + title + ' ' + "
            'chapter.title + chapter.url',
          ),
        );
        final chapters = await engine.chapters(
          SourceBookInfo(
            bookUrl: 'http://fixture.test:$port/book/1',
            tocUrl: 'http://fixture.test:$port/toc',
            name: '测试书',
          ),
        );
        // chapter.url is the absolute locator (Legado BookChapter.url
        // semantics), not the raw relative rule value.
        expect(chapters.map((c) => c.title), [
          '1/1 初入江湖 初入江湖 初入江湖http://fixture.test:$port/c/1',
          '2/2 风起云涌 风起云涌 风起云涌http://fixture.test:$port/c/2',
        ]);
        // Locators are untouched by the title hook.
        expect(chapters.first.locator, contains('/c/1'));
      });
    }, skip: _quickJsSkip());

    test('formatJs 报错沿用原标题并记 debug', () async {
      await _serve(tocHandler, (port) async {
        SourceDebugLog.instance.clear();
        final engine = LegadoEngine(
          tocSource(port, "throw new Error('toc boom')"),
        );
        final chapters = await engine.chapters(
          SourceBookInfo(
            bookUrl: 'http://fixture.test:$port/book/1',
            tocUrl: 'http://fixture.test:$port/toc',
            name: '测试书',
          ),
        );
        expect(chapters.map((c) => c.title), ['初入江湖', '风起云涌']);
        expect(
          SourceDebugLog.instance
              .entriesFor(engine.source.key)
              .any((e) => e.message.contains('ruleToc.formatJs')),
          isTrue,
        );
      });
    }, skip: _quickJsSkip());
  });

  group('ruleSearch.checkKeyWord', () {
    BookSource withKeyword(Object? keyword) => BookSource(<String, dynamic>{
      'bookSourceUrl': 'https://fixture.test',
      'bookSourceName': '校验词源',
      'searchUrl': '/search?q={{key}}',
      'ruleSearch': <String, dynamic>{'checkKeyWord': ?keyword},
    });

    test('合法词原样返回，缺失/非法回退默认', () {
      expect(withKeyword('凡人修仙传').checkKeyWord, '凡人修仙传');
      expect(withKeyword(null).checkKeyWord, '斗破苍穹');
      expect(withKeyword('  ').checkKeyWord, '斗破苍穹');
      expect(withKeyword('https://fixture.test').checkKeyWord, '斗破苍穹');
      expect(withKeyword('HTTP搜索').checkKeyWord, '斗破苍穹');
      expect(withKeyword('a::b').checkKeyWord, '斗破苍穹');
      expect(withKeyword('a++b').checkKeyWord, '斗破苍穹');
      expect(withKeyword('a--b').checkKeyWord, '斗破苍穹');
    });

    test('校验默认用 checkKeyWord，显式关键词不被覆盖', () async {
      final probe = _RecordingProbe();
      final source = withKeyword('凡人修仙传');
      await SourceChecker(probe).run(source);
      expect(probe.keywords, ['凡人修仙传']);
      await SourceChecker(probe).run(source, keyword: '斗破苍穹');
      expect(probe.keywords.last, '凡人修仙传');
      await SourceChecker(probe).run(source, keyword: '用户自选词');
      expect(probe.keywords.last, '用户自选词');
      await SourceChecker(probe).run(withKeyword('a::b'));
      expect(probe.keywords.last, '斗破苍穹');
    });
  });

  group('sourceUrls 导入包装', () {
    test('sourceUrlsOf 提取与 parseJson 明确报错', () {
      expect(
        BookSource.sourceUrlsOf(
          '{"sourceUrls":["https://a.test/s.json","",42," https://b.test/s.json "]}',
        ),
        ['https://a.test/s.json', 'https://b.test/s.json'],
      );
      expect(
        BookSource.sourceUrlsOf('[{"bookSourceUrl":"https://a.test"}]'),
        isNull,
      );
      expect(
        BookSource.sourceUrlsOf(
          '{"bookSourceUrl":"https://a.test","sourceUrls":["https://b.test"]}',
        ),
        isNull,
      );
      expect(
        () => BookSource.parseJson('{"sourceUrls":["https://a.test/s.json"]}'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('sourceUrls'),
          ),
        ),
      );
    });

    test('importText 逐个拉取合并，单个失败不影响其余', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await BookSourceStore.instance.bind(LibraryRepository(db));
      await _serve(
        (request) async {
          if (request.uri.path == '/a.json') {
            _json(request, <Map<String, dynamic>>[
              <String, dynamic>{
                'bookSourceName': '链接源甲',
                'bookSourceUrl': 'https://a.example.com',
              },
            ]);
          } else if (request.uri.path == '/b.json') {
            _json(request, <String, dynamic>{
              'bookSourceName': '链接源乙',
              'bookSourceUrl': 'https://b.example.com',
            });
          } else {
            request.response.statusCode = 500;
            request.response.write('boom');
          }
        },
        (port) async {
          final outcome = await BookSourceStore.instance.importText(
            jsonEncode(<String, dynamic>{
              'sourceUrls': <String>[
                'http://fixture.test:$port/a.json',
                'http://fixture.test:$port/missing.json',
                'ftp://fixture.test/c.json',
                'http://fixture.test:$port/b.json',
              ],
            }),
          );
          expect(outcome.added, 2);
          expect(
            BookSourceStore.instance.all.map((s) => s.bookSourceName),
            containsAll(<String>['链接源甲', '链接源乙']),
          );
        },
      );
    });

    test('全部失败报错且不导入', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await BookSourceStore.instance.bind(LibraryRepository(db));
      await _serve(
        (request) async {
          request.response.statusCode = 500;
          request.response.write('boom');
        },
        (port) async {
          await expectLater(
            BookSourceStore.instance.importText(
              jsonEncode(<String, dynamic>{
                'sourceUrls': <String>[
                  'http://fixture.test:$port/a.json',
                  'file:///etc/passwd',
                ],
              }),
            ),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                contains('全部拉取失败'),
              ),
            ),
          );
          expect(BookSourceStore.instance.isEmpty, isTrue);
        },
      );
    });

    test('最多拉取 20 个链接', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await BookSourceStore.instance.bind(LibraryRepository(db));
      var fetched = 0;
      await _serve(
        (request) async {
          fetched++;
          final i = request.uri.queryParameters['i'] ?? '0';
          _json(request, <String, dynamic>{
            'bookSourceName': '链接源$i',
            'bookSourceUrl': 'https://s$i.example.com',
          });
        },
        (port) async {
          final outcome = await BookSourceStore.instance.importText(
            jsonEncode(<String, dynamic>{
              'sourceUrls': <String>[
                for (var i = 0; i < 25; i++)
                  'http://fixture.test:$port/s.json?i=$i',
              ],
            }),
          );
          expect(fetched, 20);
          expect(outcome.added, 20);
        },
      );
    });
  });

  group('#requestWithoutUA', () {
    test('fetchText 剥后缀且不发 User-Agent，普通请求照常', () async {
      final seen = <String, String?>{};
      await _serve(
        (request) async {
          seen[request.uri.toString()] = request.headers.value(
            HttpHeaders.userAgentHeader,
          );
          request.response.write('{"ok":true}');
        },
        (port) async {
          final plain = await SourceHttp.fetchText(
            'http://fixture.test:$port/doc',
          );
          expect(plain, '{"ok":true}');
          expect(seen['/doc'], contains('Dart'));

          final bare = await SourceHttp.fetchText(
            'http://fixture.test:$port/bare#requestWithoutUA',
          );
          expect(bare, '{"ok":true}');
          expect(seen.containsKey('/bare'), isTrue);
          expect(seen['/bare'], anyOf(isNull, isEmpty));

          await SourceHttp.fetchText(
            'http://fixture.test:$port/q?x=1#requestWithoutUA',
          );
          expect(seen['/q?x=1'], anyOf(isNull, isEmpty));
        },
      );
    });
  });

  group('loginUi options / label 行', () {
    SourceLoginPanel panelOf(List<Map<String, dynamic>> rows) =>
        parseSourceLoginPanel(
          BookSource(<String, dynamic>{
            'bookSourceUrl': 'https://fixture.test',
            'bookSourceName': '登录源',
            'loginUi': jsonEncode(rows),
          }),
        );

    test('select 的 options 优先于 chars（value/label 分离）', () {
      final panel = panelOf([
        <String, dynamic>{
          'name': '线路',
          'type': 'select',
          'chars': ['旧甲', '旧乙'],
          'options': [
            <String, dynamic>{'value': 'v1', 'label': '新甲'},
            <String, dynamic>{'value': 'v2', 'label': '新乙'},
          ],
          'default': 'v2',
        },
      ]);
      final row = panel.rows.single;
      expect(row.isSelect, isTrue);
      expect(row.options.map((o) => o.value), ['v1', 'v2']);
      expect(row.options.map((o) => o.label), ['新甲', '新乙']);
      expect(row.initialValue, 'v2');
    });

    test('toggle 的 options 优先于 chars，charValues 同步', () {
      final panel = panelOf([
        <String, dynamic>{
          'name': '模式',
          'type': 'toggle',
          'chars': ['旧开', '旧关'],
          'options': ['开', '关'],
        },
      ]);
      final row = panel.rows.single;
      expect(row.isToggle, isTrue);
      expect(row.options.map((o) => o.value), ['开', '关']);
      expect(row.charValues, ['开', '关']);
      expect(row.initialValue, '开');
      expect(nextSourceLoginValue(values: row.charValues, current: '开'), '关');
    });

    test('options 的 map 形态与 chars 回退', () {
      final panel = panelOf([
        <String, dynamic>{
          'name': '地区',
          'type': 'select',
          'options': <String, dynamic>{'cn': '国内', 'hk': '香港'},
        },
        <String, dynamic>{
          'name': '运营商',
          'type': 'select',
          'chars': ['移动', '联通'],
        },
      ]);
      expect(panel.rows[0].options.map((o) => o.value), ['cn', 'hk']);
      expect(panel.rows[0].options.map((o) => o.label), ['国内', '香港']);
      expect(panel.rows[1].options.map((o) => o.value), ['移动', '联通']);
    });

    test('label 行标记为静态文本，不是输入框、不进 fields', () {
      final panel = panelOf([
        <String, dynamic>{'name': '请使用手机号登录', 'type': 'label'},
        <String, dynamic>{'name': '账号', 'type': 'text'},
      ]);
      final label = panel.rows.first;
      expect(label.kind, SourceLoginRowKind.label);
      expect(label.isLabel, isTrue);
      expect(label.isInput, isFalse);
      expect(label.isButton, isFalse);
      expect(panel.fields.map((r) => r.name), ['账号']);
      expect(panel.inputs.map((r) => r.name), ['账号']);
    });
  });

  group('<md> 简介降级', () {
    test('标题/加粗/斜体/链接/图片/列表/引用/代码降为纯文本', () {
      const intro =
          '<md>\n'
          '# 凡人修仙传\n'
          '一个**普通**的山村小子，*偶然*步入江湖。\n'
          '详见[官网](https://example.com)与![封面图](https://example.com/c.jpg)。\n'
          '- 第一卷 风起\n'
          '- 第二卷 云涌\n'
          '> 经典语录\n'
          '使用 `筑基丹` 突破。\n'
          '</md>';
      final cleaned = cleanSourceIntro(intro);
      expect(cleaned, contains('凡人修仙传'));
      expect(cleaned, contains('一个普通的山村小子，偶然步入江湖。'));
      expect(cleaned, contains('详见官网与封面图。'));
      expect(cleaned, contains('• 第一卷 风起'));
      expect(cleaned, contains('经典语录'));
      expect(cleaned, contains('使用 筑基丹 突破。'));
      for (final marker in ['<md>', '#', '**', '![', '](', '`', '> ']) {
        expect(cleaned, isNot(contains(marker)), reason: marker);
      }
    });

    test('未闭合 <md> 同样降级，普通简介原样返回', () {
      expect(cleanSourceIntro('<md>## 标题\n正文'), '标题\n正文');
      expect(cleanSourceIntro('普通简介 **不处理**'), '普通简介 **不处理**');
      expect(cleanSourceIntro(''), '');
    });
  });

  group('callBackJs 与 bool 形态', () {
    test('模型层：bool eventListener/customButton 与 callBackJs', () {
      final boolSource = BookSource(<String, dynamic>{
        'bookSourceUrl': 'https://fixture.test',
        'bookSourceName': 'Bool源',
        'eventListener': true,
        'customButton': true,
        'ruleContent': <String, dynamic>{'callBackJs': 'java.toast(event)'},
      });
      expect(boolSource.eventListener, '');
      expect(boolSource.hasEventListener, isFalse);
      expect(boolSource.callBackJs, 'java.toast(event)');
      expect(boolSource.customButtons.single.title, '自定义');
      expect(boolSource.customButtons.single.action, '');

      final offSource = BookSource(<String, dynamic>{
        'bookSourceUrl': 'https://fixture.test',
        'bookSourceName': 'Bool源',
        'eventListener': false,
        'customButton': false,
      });
      expect(offSource.eventListener, '');
      expect(offSource.customButtons, isEmpty);
      expect(offSource.callBackJs, '');

      // Sigma string shapes are unchanged.
      final sigma = BookSource(<String, dynamic>{
        'bookSourceUrl': 'https://fixture.test',
        'bookSourceName': 'Sigma源',
        'eventListener': 'java.toast(event)',
        'customButton': '签到',
      });
      expect(sigma.eventListener, 'java.toast(event)');
      expect(sigma.customButtons.single.title, '签到');
    });

    LegadoEngine eventEngine(Map<String, dynamic> extra) => LegadoEngine(
      BookSource(<String, dynamic>{
        'bookSourceUrl': 'https://fixture.test',
        'bookSourceName': '事件源',
        ...extra,
      }),
    );

    test('bool eventListener 时裸语句 callBackJs 收到全部绑定', () async {
      final engine = eventEngine(<String, dynamic>{
        'eventListener': true,
        'customButton': true,
        'ruleContent': <String, dynamic>{
          'callBackJs':
              "java.toast(event + '|' + result + '|' + book.name + '|' + "
              "chapter.title + '|' + isLongClick + '|' + title)",
        },
      });
      final outcome = await engine.runSourceEvent(
        'clickCustomButton',
        book: const <String, dynamic>{'name': '测试书'},
        chapter: const <String, dynamic>{'title': '第一章'},
        isLongClick: true,
        buttonTitle: '自定义',
      );
      expect(outcome.toasts, [
        'clickCustomButton|clickCustomButton|测试书|第一章|true|第一章',
      ]);
    }, skip: _quickJsSkip());

    test('function callBackJs 定义形态被调用', () async {
      final engine = eventEngine(<String, dynamic>{
        'ruleContent': <String, dynamic>{
          'callBackJs':
              'function callBackJs(event, result, book, chapter, '
              "isLongClick, title) { java.toast('fn:' + event + ':' + title); }",
        },
      });
      final outcome = await engine.runSourceEvent(
        'startRead',
        chapter: const <String, dynamic>{'title': '第二章'},
      );
      expect(outcome.toasts, ['fn:startRead:第二章']);
    }, skip: _quickJsSkip());

    test('eventListener 脚本存在时不跑 callBackJs（Sigma 行为不变）', () async {
      final engine = eventEngine(<String, dynamic>{
        'eventListener': "java.toast('listener:' + event)",
        'ruleContent': <String, dynamic>{
          'callBackJs': "java.toast('callback:' + event)",
        },
      });
      final outcome = await engine.runSourceEvent('addBookShelf');
      expect(outcome.toasts, ['listener:addBookShelf']);
    }, skip: _quickJsSkip());
  });
}

class _RecordingProbe implements SourceCheckProbe {
  final List<String> keywords = <String>[];

  @override
  Future<List<SourceBookItem>> search(BookSource source, String keyword) async {
    keywords.add(keyword);
    return const <SourceBookItem>[
      SourceBookItem(
        sourceUrl: 'https://fixture.test',
        title: '测试书',
        bookUrl: 'https://fixture.test/book/1',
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
      SourceBookInfo(bookUrl: bookUrl, tocUrl: '$bookUrl/toc', name: '测试书');

  @override
  Future<List<SourceChapterItem>> chapters(
    BookSource source,
    SourceBookInfo info,
  ) async => <SourceChapterItem>[
    SourceChapterItem(title: '第一章', locator: 'https://fixture.test/c/1'),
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
