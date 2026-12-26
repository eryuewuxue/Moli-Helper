import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js_bridge.dart';

void main() {
  group('Legado Max protocol batch 2', () {
    test('ruleContent.webJs loads chapter page through WebView', () async {
      JsWebViewRequest? seen;
      final engine = LegadoEngine(
        BookSource(<String, dynamic>{
          'bookSourceUrl': 'https://fixture.test',
          'bookSourceName': 'webJs 正文源',
          'ruleContent': <String, dynamic>{
            'content': r'$.text',
            'webJs': 'document.body.innerText',
          },
        }),
        webViewHandler: (request) async {
          seen = request;
          return JsWebViewResult(url: request.url, body: '{"text":"第一章正文"}');
        },
      );
      final text = await engine.chapterContent(
        'https://fixture.test/chapter/1',
        chapterTitle: '第一章',
      );
      expect(text, contains('第一章正文'));
      expect(seen?.url, 'https://fixture.test/chapter/1');
      expect(seen?.js, 'document.body.innerText');
      engine.dispose();
    });

    test('locator webJs option wins over ruleContent.webJs', () async {
      JsWebViewRequest? seen;
      final engine = LegadoEngine(
        BookSource(<String, dynamic>{
          'bookSourceUrl': 'https://fixture.test',
          'bookSourceName': 'webJs 优先源',
          'ruleContent': <String, dynamic>{
            'content': r'$.text',
            'webJs': 'ruleScript()',
          },
        }),
        webViewHandler: (request) async {
          seen = request;
          return JsWebViewResult(url: request.url, body: '{"text":"正文"}');
        },
      );
      await engine.chapterContent(
        'https://fixture.test/chapter/1,'
        '{"webView":true,"webJs":"locatorScript()"}',
      );
      expect(seen?.js, 'locatorScript()');
      engine.dispose();
    });
  });
}
