import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/source_cookie_jar.dart';
import 'package:moli_reader/features/sources/source_explore_screen.dart';
import 'package:moli_reader/features/sources/source_login_sheet.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

/// Null when QuickJS can actually evaluate here; otherwise the
/// skip reason. The dynamic loginUi test drives real JS
/// (`@js:` panel + upLoginData/reLoginView actions), and the
/// cloud VM has no libquickjs_c_bridge_plugin.so.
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

class _ButtonData extends _KeyData {
  final List<String> selects = [];

  @override
  Future<List<SourceCategory>> loadCategories() async => const [
    SourceCategory(title: '新书', url: 'https://e.com/c?page={{page}}'),
    SourceCategory(title: '✿ 发现设置 ✿', type: 'button', action: 'toast()'),
  ];

  @override
  Future<List<SourceCategory>> selectChannel(
    SourceCategory category,
    String value, {
    Map<String, String> selectedValues = const {},
  }) async {
    selects.add('${category.title}#$value');
    return loadCategories();
  }
}

void main() {
  test('explore and login visuals use Moli tokens, not reference grey', () {
    for (final path in const <String>[
      'lib/features/sources/source_explore_screen.dart',
      'lib/features/sources/source_login_sheet.dart',
    ]) {
      final src = File(path).readAsStringSync();
      expect(src, isNot(contains('0xFFE8EAEE')), reason: path);
      expect(src, isNot(contains('0xFFE7E9ED')), reason: path);
      expect(src, isNot(contains('0xFF2A3446')), reason: path);
      expect(src, contains('MoliSemanticColors'), reason: path);
    }
  });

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
    expect(
      tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('source-login-button-登录')),
      ),
      isA<OutlinedButton>(),
    );
    await tester.tap(find.byKey(const ValueKey('source-login-button-登录')));
    await tester.pumpAndSettle();
    expect(ranAction, 'dl()');
    expect(ranInfo?['帐号'], 'user1');
    expect(find.text('登录成功'), findsOneWidget);
  });

  testWidgets(
    'login row actions follow Legado: input debounce, select and toggle run immediately',
    (tester) async {
      final ran = <String>[];
      final source = BookSource({
        'bookSourceName': '动作源',
        'bookSourceUrl': 'https://actions.example',
        'loginUrl': 'function noop() {}',
        'loginUi': jsonEncode([
          {'name': '接口', 'type': 'text', 'action': 'probeText()'},
          {
            'name': '频道',
            'type': 'select',
            'chars': ['男频', '女频'],
            'action': 'probeSelect()',
          },
          {
            'name': '开关',
            'type': 'toggle',
            'chars': ['关', '开'],
            'action': 'probeToggle()',
          },
        ]),
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: SourceLoginSheet(
              source: source,
              actionRunner: (action, info) async {
                ran.add(action);
                return const <String>[];
              },
            ),
          ),
        ),
      );

      await tester.enterText(
        find.byKey(const ValueKey('source-login-field-接口')),
        'abc',
      );
      await tester.pump(const Duration(milliseconds: 599));
      expect(ran, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pumpAndSettle();
      expect(ran, <String>['probeText()']);

      ran.clear();
      await tester.tap(find.byKey(const ValueKey('source-login-field-频道')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('女频').last);
      await tester.pumpAndSettle();
      expect(ran, <String>['probeSelect()']);

      ran.clear();
      await tester.tap(
        find.byKey(const ValueKey('source-login-toggle-toggle:开关')),
      );
      await tester.pumpAndSettle();
      expect(ran, <String>['probeToggle()']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'dynamic login panel follows java.upLoginData and java.reLoginView',
    (tester) async {
      final skipReason = _quickJsSkip();
      if (skipReason != null) {
        markTestSkipped(skipReason);
        return;
      }
      final db = AppDatabase(NativeDatabase.memory());
      final repo = LibraryRepository(db);
      final controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      addTearDown(() async {
        controller.dispose();
        await db.close();
      });
      final source = BookSource({
        'bookSourceName': '动态登录源',
        'bookSourceUrl': 'https://dynamic-login.example',
        'jsLib':
            'var phase = 1; '
            'function redraw() { phase = 2; java.reLoginView(true); } '
            'function syncApi() { var m = new Packages.java.util.HashMap(); '
            'm.put("API地址", "https://new-api.example"); java.upLoginData(m); }',
        'loginUrl':
            'function redrawLoginUi() { redraw(); } '
            'function syncLoginApi() { syncApi(); }',
        'loginUi':
            "@js: JSON.stringify(["
            "{name: 'API地址', type: 'text'}, "
            "{name: '状态' + phase, type: 'button', action: 'redrawLoginUi()'}, "
            "{name: '同步', type: 'button', action: 'syncLoginApi()'}])",
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: Scaffold(body: SourceLoginSheet(source: source)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('source-login-field-API地址')),
        findsOneWidget,
      );
      expect(find.text('状态1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('source-login-button-同步')));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('source-login-field-API地址')),
      );
      expect(field.controller?.text, 'https://new-api.example');

      await tester.tap(find.byKey(const ValueKey('source-login-button-状态1')));
      await tester.pumpAndSettle();
      expect(find.text('状态2'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('source-login-field-API地址')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('explore type: button entries render in the drawer and run', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final data = _ButtonData();
    final source = BookSource({
      'bookSourceName': '按钮源',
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
    expect(
      find.byKey(const ValueKey('source-explore-action-✿ 发现设置 ✿')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('source-explore-category-bar')));
    await tester.pumpAndSettle();
    final action = find.byKey(const ValueKey('source-explore-action-✿ 发现设置 ✿'));
    expect(action, findsOneWidget);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(data.selects, contains('✿ 发现设置 ✿#'));
    expect(tester.takeException(), isNull);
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
