import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/browser/embedded_web_page.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';

void main() {
  test('MoliPlusBridge 注入 Promise 包装且不重复', () {
    final html = embeddedPlusBridgeHtml(
      '<html><head><title>t</title></head><body><div id="list"></div></body></html>',
    );
    expect(html, contains('window.MoliBridge=window.MoliPlusBridge=bridge'));
    expect(html, contains('request:request'));
    expect(
      html.indexOf('__moliPlusResolve'),
      lessThan(html.indexOf('</head>')),
    );
    expect(embeddedPlusBridgeHtml(html), html);
    expect(
      embeddedPlusBridgeHtml('<div id="list"></div>'),
      contains('request'),
    );
  });

  test('MoliPlusBridge 请求校验', () {
    final ok = embeddedPlusBridgeRequest(
      '{"id":"m1","action":"search","keyword":"词","values":{"tab":"a"},"page":2}',
    );
    expect(ok!.id, 'm1');
    expect(ok.request['action'], 'search');
    expect(ok.request['page'], 2);
    expect(embeddedPlusBridgeRequest('{"id":"m1"}'), isNull);
    expect(embeddedPlusBridgeRequest('bad'), isNull);
    expect(
      embeddedPlusBridgeRequest('{"id":"m1","action":"next","values":[]}'),
      isNull,
    );
  });

  test('局部候选状态：next 涨页、搜索回一页、失败不提交语义', () {
    final next = plusPartialCandidate(
      action: 'next',
      keyword: '',
      requestValues: null,
      requestPage: null,
      currentPage: 3,
      currentValues: {'tab': 'movie'},
    );
    expect(next.page, 4);
    expect(next.values['tab'], 'movie');
    final search = plusPartialCandidate(
      action: 'search',
      keyword: '新词',
      requestValues: {'sort': 'hot'},
      requestPage: null,
      currentPage: 5,
      currentValues: {'tab': 'movie', 'keyword': '旧词'},
    );
    expect(search.page, 1);
    expect(search.values['keyword'], '新词');
    expect(search.values['sort'], 'hot');
  });

  test('局部片段解析与插入脚本、片段图片', () {
    final append = plusPartialFragment({
      'appendHtml': '<div><img src="https://e.com/a.jpg"></div>',
    });
    expect(append!.target, '#list');
    expect(append.appendHtml, contains('img'));
    final replace = plusPartialFragment({
      'replaceHtml': '<p>x</p>',
      'target': '#grid',
    });
    expect(replace!.replaceHtml, '<p>x</p>');
    expect(plusPartialFragment({'data': {}}), isNull);
    final script = embeddedPlusFragmentScript(
      appendHtml: '<p>"x"</p>',
      target: '#list',
    );
    expect(script, contains('insertAdjacentHTML'));
    expect(script, contains('querySelector("#list")'));
    expect(embeddedFragmentImageUrls(append.appendHtml!), [
      'https://e.com/a.jpg',
    ]);
  });

  test('桥只开给扩展+自有网页，旧 moli://action 保留', () {
    final embedded = File('lib/features/browser/embedded_web_page.dart')
        .readAsStringSync();
    expect(
      embedded,
      contains("addJavaScriptChannel(\n          'MoliPlusBridge'"),
    );
    expect(embedded, contains('onPlusBridgeRequest != null'));
    final screens = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(screens, contains('onPlusBridgeRequest: _onPlusBridgeRequest'));
    expect(screens, contains("plusBridgeAction(uri)"));
    expect(screens, contains("'partial': true"));
    // 段评抽屉/按钮网页不传桥。
    final reader = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    final buttons = File('lib/features/extensions/extension_buttons.dart')
        .readAsStringSync();
    expect(reader, isNot(contains('onPlusBridgeRequest')));
    expect(buttons, isNot(contains('onPlusBridgeRequest')));
  });
}
