import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_js.dart';

BookSource _lianshang() => BookSource.parseJson(
      File('test/fixtures/legado_lianshang.json').readAsStringSync(),
    ).first;

bool _hasQuickJsBridge() {
  if (!Platform.isWindows) return true;
  try {
    DynamicLibrary.open('quickjs_c_bridge.dll');
    return true;
  } catch (_) {
    return false;
  }
}

final String? _quickJsSkip = _hasQuickJsBridge()
    ? null
    : '需要 Windows quickjs_c_bridge.dll（在 PATH 中提供，例如 D:\\FlClash）';

String _stripAtJs(String rule) =>
    rule.replaceFirst(RegExp(r'^\s*@js:\s*'), '').trim();

void main() {
  test('md5 / base64 / xxtea round-trip through Java shim', () {
    final s = _lianshang();
    final js = LegadoJs(
      jsLib: s.jsLib,
      sourceKey: s.key,
      readVariable: () => '',
      writeVariable: (_) {},
    );
    try {
      expect(js.eval("md5('abc')"), '900150983cd24fb0d6963f7d28e17f72');
      expect(js.eval("atob(btoa('hello'))"), 'hello');
      expect(
        js.eval("(function(){var e=api_encrypt('hello');return api_decrypt(e);})()"),
        'hello',
      );
      final dec = js.eval("did_to_decimal('527d45844a364e66be3df22383bec4a0')");
      expect('${dec}', isNotEmpty);
      expect(RegExp(r'^[0-9]+$').hasMatch('${dec}'), isTrue);
    } finally {
      js.dispose();
    }
  }, skip: _quickJsSkip);

  test('exploreUrl evaluates to categories and select action round-trips', () {
    final s = _lianshang();
    var variable = '';
    final js = LegadoJs(
      jsLib: s.jsLib,
      sourceKey: s.key,
      readVariable: () => variable,
      writeVariable: (v) => variable = v,
    );
    try {
      final raw = jsonDecode(js.eval(_stripAtJs(s.exploreUrl)) as String) as List;
      expect(raw.length, greaterThan(20));
      final first = raw.first as Map<String, dynamic>;
      expect(first['title'], '频道');
      expect(first['type'], 'select');
      expect(first['chars'], ['男频', '女频']);
      // Switch the channel to 女频 via the source's own action.
      js.refreshExploreRequested = false;
      js.eval(first['action'] as String, bindings: {
        'infoMap': <String, String>{'频道': '女频'},
      });
      expect(js.refreshExploreRequested, isTrue);
      expect(jsonDecode(variable), {'gender': '2'});
      final raw2 = jsonDecode(js.eval(_stripAtJs(s.exploreUrl)) as String) as List;
      expect((raw2[1] as Map)['title'], '甜宠');
      // The category URL is a mustache template using page.
      expect((raw2[1] as Map)['url'], contains('{{(page-1)*20}}'));
      // Back to 男频.
      js.eval(first['action'] as String, bindings: {
        'infoMap': <String, String>{'频道': '男频'},
      });
      expect(jsonDecode(variable), {'gender': '1'});
    } finally {
      js.dispose();
    }
  }, skip: _quickJsSkip);

  test('searchUrl honours key and page parameters', () {
    final s = _lianshang();
    final js = LegadoJs(
      jsLib: s.jsLib,
      sourceKey: s.key,
      readVariable: () => '',
      writeVariable: (_) {},
    );
    try {
      final url = js.eval(_stripAtJs(s.searchUrl), bindings: {
        'key': '斗破 苍穹',
        'page': 2,
      });
      expect(url, contains('/v3/search/list?word=%E6%96%97%E7%A0%B4%20%E8%8B%8D%E7%A9%B9'));
      expect(url, contains('offset=20'));
      expect(url, contains('limit=20'));
    } finally {
      js.dispose();
    }
  }, skip: _quickJsSkip);
}
