import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/source_cookie_jar.dart';
import 'package:moli_reader/features/sources/source_explore_screen.dart';
import 'package:moli_reader/features/sources/source_login_sheet.dart';

BookSource _panelSource() => BookSource({
  'bookSourceName': '示例源',
  'bookSourceUrl': 'https://example.com',
  'loginUrl': 'function dl() {} function zc() {}',
  'loginUi': jsonEncode([
    {'name': '帐号', 'type': 'text'},
    {'name': '密码', 'type': 'password'},
    {'name': '登录', 'type': 'button', 'action': 'dl()'},
    {
      'name': '注册',
      'type': 'button',
      'action': 'zc()',
      'style': {'layout_flexBasisPercent': 0.5},
    },
    {
      'name': '说明',
      'type': 'button',
      'action': 'help()',
      'style': {'layout_flexBasisPercent': 1.0},
    },
  ]),
});

class _KeyData implements SourceExploreDataSource {
  final List<String> calls = [];

  @override
  Future<List<SourceCategory>> loadCategories() async => const [
    SourceCategory(title: '🔍搜索', url: 'https://e.com/s?q={{key}}&p={{page}}'),
    SourceCategory(title: '玄幻', url: 'https://e.com/c?page={{page}}'),
  ];

  @override
  Future<List<SourceCategory>> selectChannel(
    SourceCategory category,
    String value, {
    Map<String, String> selectedValues = const {},
  }) => loadCategories();

  @override
  Future<List<SourceBookItem>> loadBooks(
    SourceCategory category,
    int page, {
    String key = '',
  }) async {
    calls.add('${category.title}#$page#$key');
    if (page > 1) return const [];
    return [
      SourceBookItem(
        sourceUrl: 'https://e.com',
        title: '书$page',
        author: '作者',
        coverUrl: '',
        intro: '',
        kind: '',
        lastChapter: '',
        wordCount: '',
        bookUrl: 'https://e.com/b$page',
      ),
    ];
  }
}

void main() {
  test('loginUi rows keep order, button actions and style weights', () {
    final panel = parseSourceLoginPanel(_panelSource());
    expect(panel.fields.map((f) => f.id), ['帐号', '密码']);
    expect(panel.buttons.map((b) => b.action), ['dl()', 'zc()', 'help()']);
    expect(panel.buttons.first.widthFraction, 0.5);
    expect(panel.buttons.last.widthFraction, 1.0);
    expect(panel.fields.first.widthFraction, 1.0);
    expect(_panelSource().loginUrlIsScript, isTrue);
    expect(_panelSource().loginUrlIsWebPage, isFalse);
  });

  test('web loginUrl and enabledCookieJar detection', () {
    final web = BookSource({
      'bookSourceName': '网页源',
      'bookSourceUrl': 'https://example.com',
      'loginUrl': 'https://example.com/login',
      'enabledCookieJar': false,
    });
    expect(web.loginUrlIsWebPage, isTrue);
    expect(web.enabledCookieJar, isFalse);
  });

  test('cookie jar serializes and restores across restarts', () {
    final jar = SourceCookieJar();
    final uri = Uri.parse('https://example.com/login');
    jar.store(uri, ['sid=abc; Path=/; Max-Age=3600']);
    expect(jar.headerFor(uri), contains('sid=abc'));
    final restored = SourceCookieJar()..restore(jar.serialize());
    expect(restored.headerFor(uri), contains('sid=abc'));
    restored.removeFor(uri);
    expect(restored.headerFor(uri), isEmpty);
  });

  testWidgets('login button action runs with saved form values', (
    tester,
  ) async {
    String? ranAction;
    Map<String, String>? ranInfo;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: SourceLoginSheet(
            source: _panelSource(),
            actionRunner: (action, info) async {
              ranAction = action;
              ranInfo = info;
              return ['登录成功'];
            },
          ),
        ),
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('source-login-field-帐号')),
      'user1',
    );
    await tester.tap(find.byKey(const ValueKey('source-login-button-登录')));
    await tester.pumpAndSettle();
    expect(ranAction, 'dl()');
    expect(ranInfo?['帐号'], 'user1');
    expect(find.text('登录成功'), findsOneWidget);
  });

  testWidgets('discover {{key}} kind shows search box and passes key', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final data = _KeyData();
    final source = BookSource({
      'bookSourceName': '示例源',
      'bookSourceUrl': 'https://e.com',
      'exploreUrl': 'x',
      'enabledExplore': true,
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: SourceExploreScreen(source: source, dataSource: data),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('source-explore-key')), findsOneWidget);
    // Placeholder icon+text centred as one group in the bar.
    final hint = find.byKey(const ValueKey('source-explore-key-hint'));
    expect(hint, findsOneWidget);
    final hintCenter = tester.getCenter(hint);
    final barCenter = tester.getCenter(
      find.byKey(const ValueKey('source-explore-key')),
    );
    // Hint text sits right of the icon, so the group centre is
    // a few dp left of the text centre; both near bar centre.
    expect((hintCenter.dx - barCenter.dx).abs(), lessThan(20));
    expect(hintCenter.dx, greaterThan(150));
    await tester.enterText(
      find.byKey(const ValueKey('source-explore-key')),
      '斗破',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(data.calls.last, contains('#斗破'));
  });
}
