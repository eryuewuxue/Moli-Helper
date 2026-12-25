import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/source_manage_screen.dart';
import 'package:moli_reader/features/sources/source_store.dart';

/// 1.1.0 书源: import de-duplication, enable toggles, variables, export and the
/// settings / management entry points.
Map<String, dynamic> _source({
  String name = '测试书源',
  String url = 'https://example.com/source',
  bool enabled = true,
  bool explore = true,
}) => {
  'bookSourceName': name,
  'bookSourceUrl': url,
  'bookSourceType': 0,
  'enabled': enabled,
  'enabledExplore': explore,
  'searchUrl': '/search?q={{key}}&page={{page}}',
  'exploreUrl': explore ? '/explore?page={{page}}' : '',
  'ruleSearch': {'bookList': '\$.list', 'name': '\$.name'},
  'ruleExplore': {'bookList': '\$.list', 'name': '\$.name'},
  'ruleBookInfo': {'name': '\$.name'},
  'ruleToc': {'chapterList': '\$.list'},
  'ruleContent': {'content': '\$.content'},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    await BookSourceStore.instance.bind(repo);
  });

  tearDown(() async {
    await db.close();
  });

  test('BookSource.parseJson accepts single, list and wrapped exports', () {
    expect(BookSource.parseJson(jsonEncode(_source())).single.bookSourceName, '测试书源');
    expect(
      BookSource.parseJson(jsonEncode([_source(), _source(name: '另一个', url: 'https://two.example.com')])).length,
      2,
    );
    final wrapped = BookSource.parseJson(
      jsonEncode({
        'sources': [_source()],
      }),
    );
    expect(wrapped.single.bookSourceName, '测试书源');
  });

  test('BookSource.parseJson rejects empty and malformed input with a message', () {
    expect(() => BookSource.parseJson('  '), throwsFormatException);
    expect(() => BookSource.parseJson('not json'), throwsFormatException);
    expect(() => BookSource.parseJson('{"foo": 1}'), throwsFormatException);
    expect(
      () => BookSource.parseJson(jsonEncode([{'bookSourceName': 'x'}])),
      throwsFormatException,
    );
  });

  test('keys strip the ## comment and the raw JSON round-trips intact', () {
    final s = BookSource(_source(url: 'https://example.com/source##二改自测试'));
    expect(s.bookSourceUrl, 'https://example.com/source');
    expect(s.comment, '二改自测试');
    expect(s.key, 'https://example.com/source');
    expect(s.raw['bookSourceUrl'], 'https://example.com/source##二改自测试');
    expect(s.hasSearch, isTrue);
    expect(s.enabledExplore, isTrue);
    expect(BookSource(_source(explore: false)).enabledExplore, isFalse);
    expect(BookSource(_source()).rule('search', 'name'), '\$.name');
    expect(BookSource(_source()).ruleMap('search')['bookList'], '\$.list');
    expect(BookSource(_source()).header, isEmpty);
  });

  test('BookSourceStore imports, updates by URL, persists toggles and variables', () async {
    final store = BookSourceStore.instance;
    expect(store.isEmpty, isTrue);

    final first = await store.importText(jsonEncode(_source()));
    expect(first.added, 1);
    expect(first.updated, 0);
    expect(first.summary, '已导入 1 个书源');
    expect(store.all.single.bookSourceName, '测试书源');
    expect(store.searchableSources.length, 1);
    expect(store.exploreSources.length, 1);

    // Importing the same URL again replaces the definition instead of duplicating.
    final again = await store.importText(jsonEncode(_source(name: '更新后的书源')));
    expect(again.added, 0);
    expect(again.updated, 1);
    expect(again.summary, '已更新 1 个书源');
    expect(store.all.length, 1);
    expect(store.all.single.bookSourceName, '更新后的书源');

    final exported = jsonDecode(store.exportJson()) as List;
    expect(exported.single['bookSourceName'], '更新后的书源');
    expect(exported.single['bookSourceUrl'], 'https://example.com/source');
    expect(store.exportJson(only: const []), '[]');

    await store.setEnabled(store.all.single, false);
    expect(store.searchableSources, isEmpty);
    expect(store.exploreSources, isEmpty);
    expect(store.all.single.enabled, isFalse);

    await store.setExploreEnabled(store.all.single, false);
    await store.setVariable('https://example.com/source', '{"gender":"2"}');
    expect(store.variable('https://example.com/source'), '{"gender":"2"}');

    // Reload from storage: the disable + variable survive an app restart.
    await store.bind(repo);
    expect(store.all.single.enabled, isFalse);
    expect(store.all.single.enabledExplore, isFalse);
    expect(store.variable('https://example.com/source'), '{"gender":"2"}');

    await store.remove(store.all.single);
    expect(store.isEmpty, isTrue);
    await store.bind(repo);
    expect(store.isEmpty, isTrue);
    expect(store.variable('https://example.com/source'), isNull);
  });

  test('corrupt stored JSON does not break loading', () async {
    await repo.setSetting(BookSourceStore.sourcesKey, 'not-json');
    await repo.setSetting(BookSourceStore.variablesKey, '[1,2]');
    await BookSourceStore.instance.bind(repo);
    expect(BookSourceStore.instance.isEmpty, isTrue);
  });

  testWidgets('settings exposes the book source group and opens management', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        darkTheme: MoliTheme.dark(),
        home: Scaffold(body: SettingsScreen(repository: repo)),
      ),
    );
    await tester.pump();

    final scrollable = find.descendant(
      of: find.byType(SettingsScreen),
      matching: find.byType(Scrollable),
    ).first;
    await tester.dragUntilVisible(
      find.byKey(const ValueKey('settings-source-manage')),
      scrollable,
      const Offset(0, -160),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('settings-source-manage')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-source-explore')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-source-network')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-source-local')), findsOneWidget);
    expect(find.text('书源管理'), findsOneWidget);
    expect(find.text('书源发现'), findsOneWidget);
    expect(find.text('网络导入'), findsOneWidget);
    expect(find.text('本地导入'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('settings-source-manage')));
    await tester.pumpAndSettle();
    expect(find.byType(BookSourceManageScreen), findsOneWidget);
    expect(find.text('还没有书源'), findsOneWidget);
  });

  testWidgets('source management toggles, deletes and shows explore entry', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await BookSourceStore.instance.importText(jsonEncode(_source()));
    await tester.pumpWidget(
      MaterialApp(theme: MoliTheme.light(), home: const BookSourceManageScreen()),
    );
    await tester.pump();

    const key = 'https://example.com/source';
    expect(find.text('测试书源'), findsOneWidget);
    expect(find.text(key), findsOneWidget);
    expect(find.text('共 1 个书源 · 开启后可用于书架搜索与发现'), findsOneWidget);
    expect(find.byKey(const ValueKey('source-explore-entry-$key')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('source-enable-$key')));
    await tester.pump();
    expect(BookSourceStore.instance.all.single.enabled, isFalse);
    expect(find.text('已停用'), findsOneWidget);
    expect(find.byKey(const ValueKey('source-explore-entry-$key')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('source-delete-$key')));
    await tester.pumpAndSettle();
    expect(find.text('删除书源'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(BookSourceStore.instance.isEmpty, isTrue);
    expect(find.text('还没有书源'), findsOneWidget);
  });
}
