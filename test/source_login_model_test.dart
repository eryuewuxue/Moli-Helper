import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/source_login_model.dart';

BookSource _source(Map<String, dynamic> raw) => BookSource({
  'bookSourceName': '登录测试',
  'bookSourceUrl': 'https://example.test',
  ...raw,
});

void main() {
  test('login values use RowUi.name, while id/key only identifies the row', () {
    final panel = parseSourceLoginPanel(
      _source({
        'loginUi': jsonEncode([
          {
            'name': 'account',
            'type': 'text',
            'id': 'render-1',
            'default': 'ann',
          },
          {'name': 'password', 'type': 'password', 'key': 'render-2'},
          {'name': 'tokencode', 'type': 'code'},
        ]),
      }),
    );
    expect(panel.fields.map((r) => r.name), [
      'account',
      'password',
      'tokencode',
    ]);
    expect(panel.fields.map((r) => r.id), [
      'render-1',
      'render-2',
      'tokencode',
    ]);
    expect(panel.fields[0].initialValue, 'ann');
    expect(panel.fields[1].obscure, isTrue);
    expect(panel.fields[2].isCode, isTrue);
  });

  test(
    'select uses chars labels/values, default, unknown fallback, widths',
    () {
      final panel = parseSourceLoginPanel(
        _source({
          'loginUi': jsonEncode([
            {
              'name': 'carrier',
              'type': 'select',
              'chars': ['移动', '联通'],
              'default': '联通',
              'style': {'layout_flexBasisPercent': 50},
            },
            {'name': 'nickname', 'type': 'future-type'},
          ]),
        }),
      );
      expect(panel.fields[0].options.map((o) => o.value), ['移动', '联通']);
      expect(panel.fields[0].options.map((o) => o.label), ['移动', '联通']);
      expect(panel.fields[0].initialValue, '联通');
      expect(panel.fields[0].widthFraction, 0.5);
      expect(panel.fields[1].isInput, isTrue);
      expect(panel.fields[1].inputType, 'future-type');
    },
  );

  test('a button without action is not promoted to the submit button', () {
    final panel = parseSourceLoginPanel(
      _source({
        'loginUi': jsonEncode([
          {'name': 'account', 'type': 'text'},
          {'name': '说明按钮', 'type': 'button'},
          {'name': '登录', 'type': 'button', 'action': 'login()'},
        ]),
      }),
    );
    expect(panel.submitLabel, '登录');
    expect(panel.buttons.map((b) => b.action), ['', 'login()']);
  });

  test('chars is a list for select/toggle, null-safe and viewName labels', () {
    final panel = parseSourceLoginPanel(
      _source({
        'loginUi': jsonEncode([
          {
            'name': 'carrier',
            'type': 'select',
            'viewName': '运营商',
            'chars': ['移动', null, '联通'],
          },
          {
            'name': 'line',
            'type': 'toggle',
            'viewName': '线路',
            'chars': ['自动', null, '备用', 'IPv6'],
            'default': '备用',
            'children': [
              {'name': 'fakeChild', 'type': 'text'},
            ],
          },
        ]),
      }),
    );
    expect(panel.rows, hasLength(2));
    final select = panel.rows[0];
    expect(select.label, '运营商');
    expect(select.options.map((o) => o.value), ['移动', '联通']);
    expect(select.options.map((o) => o.label), ['移动', '联通']);
    expect(select.initialValue, '移动');
    expect(select.chars, ['移动', null, '联通']);
    final toggle = panel.rows[1];
    expect(toggle.isToggle, isTrue);
    expect(toggle.label, '线路');
    expect(toggle.charValues, ['自动', '备用', 'IPv6']);
    expect(toggle.initialValue, '备用');
    expect(panel.fields.map((r) => r.name), ['carrier', 'line']);
    expect(panel.fields.where((r) => r.name == 'fakeChild'), isEmpty);
  });

  test('saved login value wins over default, then first chars entry', () {
    expect(
      resolveSourceLoginValue(
        values: const ['自动', '备用'],
        saved: '备用',
        defaultValue: '自动',
      ),
      '备用',
    );
    expect(
      resolveSourceLoginValue(
        values: const ['自动', '备用'],
        saved: null,
        defaultValue: '备用',
      ),
      '备用',
    );
    expect(
      resolveSourceLoginValue(
        values: const ['自动', '备用'],
        saved: 'stale-value',
        defaultValue: 'missing-default',
      ),
      '自动',
    );
  });

  test('toggle cycles through chars and wraps to the first entry', () {
    const values = ['自动', '备用', 'IPv6'];
    expect(nextSourceLoginValue(values: values, current: '自动'), '备用');
    expect(nextSourceLoginValue(values: values, current: 'IPv6'), '自动');
    expect(nextSourceLoginValue(values: values, current: 'stale-value'), '自动');
    expect(nextSourceLoginValue(values: const [], current: 'x'), 'x');
  });

  test('non-JSON loginUi is retained as a dynamic expression', () {
    final panel = parseSourceLoginPanel(
      _source({'loginUi': 'JSON.stringify([{name:"token",type:"text"}])'}),
    );
    expect(panel.isDynamic, isTrue);
    final evaluated = parseSourceLoginPanelValue(
      jsonEncode([
        {'name': 'token', 'type': 'text'},
      ]),
    );
    expect(evaluated.fields.single.name, 'token');
  });

  test('loginUiConfig still wins when loginUi is dynamic', () {
    final panel = parseSourceLoginPanel(
      _source({
        'loginUiConfig': jsonEncode([
          {'name': 'legacy', 'type': 'text'},
        ]),
        'loginUi': 'dynamic()',
      }),
    );
    expect(panel.isDynamic, isFalse);
    expect(panel.fields.single.name, 'legacy');
  });
}
