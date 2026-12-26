import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/source_explore_screen.dart';

List<SourceCategory> _maleCategories() => const <SourceCategory>[
  SourceCategory(
    title: '频道',
    type: 'select',
    chars: <String>['男频', '女频'],
    defaultValue: '男频',
    action: 'setChannel()',
  ),
  SourceCategory(title: '玄幻', url: '/male?page={{page}}&key={{key}}'),
  SourceCategory(title: '都市', url: '/city?page={{page}}'),
];

List<SourceCategory> _femaleCategories() => const <SourceCategory>[
  SourceCategory(
    title: '频道',
    type: 'select',
    chars: <String>['男频', '女频'],
    defaultValue: '女频',
    action: 'setChannel()',
  ),
  SourceCategory(title: '女频热榜', url: '/female?page={{page}}&key={{key}}'),
];

class _StateFake implements SourceExploreDataSource {
  List<SourceCategory> categories = _maleCategories();
  int categoryLoads = 0;
  bool failCategories = false;
  bool failNextBooks = false;
  bool failNextMore = false;
  bool failSelectAfterMutation = false;
  final List<String> requests = <String>[];
  final List<String> selections = <String>[];

  @override
  Future<List<SourceCategory>> loadCategories() async {
    categoryLoads++;
    if (failCategories) {
      throw SourceRuleException('分类刷新失败');
    }
    return categories;
  }

  @override
  Future<List<SourceCategory>> selectChannel(
    SourceCategory channel,
    String value, {
    Map<String, String> selectedValues = const <String, String>{},
  }) async {
    selections.add('${channel.title}=$value');
    if (failSelectAfterMutation) {
      failSelectAfterMutation = false;
      // A JS action may already have changed engine state before it throws.
      categories = _femaleCategories();
      throw SourceRuleException('切换频道失败');
    }
    categories = value == '女频' ? _femaleCategories() : _maleCategories();
    return categories;
  }

  @override
  Future<List<SourceBookItem>> loadBooks(
    SourceCategory category,
    int page, {
    String key = '',
  }) async {
    requests.add('${category.title}#$page#$key');
    if (page == 1 && failNextBooks) {
      failNextBooks = false;
      throw SourceRuleException('新频道列表失败');
    }
    if (page > 1 && failNextMore) {
      failNextMore = false;
      throw SourceRuleException('加载更多失败');
    }
    return <SourceBookItem>[
      SourceBookItem(
        sourceUrl: 'https://example.test/source',
        title: '${category.title}-$page${key.isEmpty ? '' : '-$key'}',
        bookUrl: 'https://example.test/book/${category.title}/$page/$key',
      ),
    ];
  }
}

BookSource _source(String name) => BookSource(<String, dynamic>{
  'bookSourceName': name,
  'bookSourceUrl': 'https://$name.example.test/source',
  'enabled': true,
  'exploreUrl': '{"title":"玄幻","url":"/list?page={{page}}"}',
  'ruleExplore': <String, dynamic>{
    'bookList': r'$.data.list',
    'name': r'$.title',
    'bookUrl': r'$.url',
  },
});

Widget _hosted(SourceExploreScreen screen) =>
    MaterialApp(theme: MoliTheme.light(), home: screen);

Future<void> _openChannelAndPick(
  WidgetTester tester, {
  required String value,
}) async {
  await tester.tap(find.byKey(const ValueKey('source-explore-category-bar')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('source-explore-select-频道')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey('source-explore-option-频道-$value')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('failed refresh keeps categories, selection and loaded books', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = _StateFake();
    await tester.pumpWidget(
      _hosted(SourceExploreScreen(source: _source('a'), dataSource: fake)),
    );
    await tester.pumpAndSettle();
    expect(find.text('玄幻-1'), findsOneWidget);
    expect(find.text('男频 · 玄幻'), findsOneWidget);

    fake.failCategories = true;
    final indicator = tester.state<RefreshIndicatorState>(
      find.byType(RefreshIndicator),
    );
    final refresh = indicator.show();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(seconds: 1));
    await refresh;
    await tester.pumpAndSettle();

    expect(find.text('分类刷新失败'), findsOneWidget);
    expect(find.text('男频 · 玄幻'), findsOneWidget);
    expect(find.text('玄幻-1'), findsOneWidget);
    expect(find.byKey(const ValueKey('source-explore-retry')), findsOneWidget);
    expect(fake.categoryLoads, 2);
    expect(fake.requests, <String>['玄幻#1#']);

    fake.failCategories = false;
    await tester.tap(find.byKey(const ValueKey('source-explore-retry')));
    await tester.pumpAndSettle();
    expect(find.text('分类刷新失败'), findsNothing);
    expect(find.text('男频 · 玄幻'), findsOneWidget);
    expect(find.text('玄幻-1'), findsOneWidget);
    expect(fake.categoryLoads, 3);
    expect(fake.requests, <String>['玄幻#1#', '玄幻#1#']);
  });

  testWidgets('channel action failure rolls back selection and keeps books', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = _StateFake();
    await tester.pumpWidget(
      _hosted(SourceExploreScreen(source: _source('a'), dataSource: fake)),
    );
    await tester.pumpAndSettle();
    expect(find.text('男频 · 玄幻'), findsOneWidget);
    expect(find.text('玄幻-1'), findsOneWidget);

    fake.failSelectAfterMutation = true;
    await _openChannelAndPick(tester, value: '女频');

    expect(fake.selections, <String>['频道=女频']);
    // The fake's engine already says 女频; the UI must show its last
    // successfully loaded channel instead of mixing it with male books.
    expect(fake.categories.first.defaultValue, '女频');
    expect(find.text('男频 · 玄幻'), findsOneWidget);
    expect(find.text('切换频道失败'), findsOneWidget);
    expect(find.text('玄幻-1'), findsOneWidget);
    expect(find.text('女频热榜-1'), findsNothing);
    expect(fake.requests, <String>['玄幻#1#']);
  });

  testWidgets('new channel list failure restores old tag, picker and books', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = _StateFake();
    await tester.pumpWidget(
      _hosted(SourceExploreScreen(source: _source('a'), dataSource: fake)),
    );
    await tester.pumpAndSettle();
    expect(find.text('男频 · 玄幻'), findsOneWidget);
    expect(find.text('玄幻-1'), findsOneWidget);

    fake.failNextBooks = true;
    await _openChannelAndPick(tester, value: '女频');
    expect(fake.selections, <String>['频道=女频']);
    expect(fake.requests, <String>['玄幻#1#', '女频热榜#1#']);
    expect(find.text('男频 · 玄幻'), findsOneWidget);
    expect(find.text('玄幻-1'), findsOneWidget);
    expect(find.text('新频道列表失败'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('source-explore-more-retry')),
      findsOneWidget,
    );

    // The same choice can be retried after the transient list failure.
    await tester.tap(find.byKey(const ValueKey('source-explore-select-频道')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('source-explore-option-频道-女频')));
    await tester.pumpAndSettle();
    expect(fake.selections, <String>['频道=女频', '频道=女频']);
    expect(fake.requests.last, '女频热榜#1#');
    expect(find.text('女频热榜-1', skipOffstage: false), findsOneWidget);
    expect(find.text('女频 · 女频热榜', skipOffstage: false), findsOneWidget);
    expect(find.text('新频道列表失败', skipOffstage: false), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('source-explore-category-done')),
    );
    await tester.pumpAndSettle();
    expect(find.text('女频 · 女频热榜'), findsOneWidget);
    expect(find.text('玄幻-1'), findsNothing);
  });

  testWidgets(
    'load-more failure keeps current books and retry fetches next page',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fake = _StateFake();
      await tester.pumpWidget(
        _hosted(SourceExploreScreen(source: _source('a'), dataSource: fake)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('source-explore-more')));
      await tester.pumpAndSettle();
      expect(find.text('玄幻-1'), findsOneWidget);
      expect(find.text('玄幻-2'), findsOneWidget);

      fake.failNextMore = true;
      await tester.tap(find.byKey(const ValueKey('source-explore-more')));
      await tester.pumpAndSettle();
      expect(fake.requests, <String>['玄幻#1#', '玄幻#2#', '玄幻#3#']);
      expect(find.text('加载更多失败'), findsOneWidget);
      expect(find.text('玄幻-1'), findsOneWidget);
      expect(find.text('玄幻-2'), findsOneWidget);
      expect(find.text('玄幻-3'), findsNothing);

      fake.failNextMore = false;
      await tester.tap(find.byKey(const ValueKey('source-explore-more-retry')));
      await tester.pumpAndSettle();
      expect(fake.requests, <String>['玄幻#1#', '玄幻#2#', '玄幻#3#', '玄幻#3#']);
      expect(find.text('加载更多失败'), findsNothing);
      expect(find.text('玄幻-1'), findsOneWidget);
      expect(find.text('玄幻-2'), findsOneWidget);
      expect(find.text('玄幻-3'), findsOneWidget);
    },
  );

  testWidgets(
    'changing source without a new state clears keyword and reloads',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fake = _StateFake();
      final a = _source('a');
      final b = _source('b');
      var current = a;
      late StateSetter hostSetState;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: StatefulBuilder(
            builder: (context, setState) {
              hostSetState = setState;
              return SourceExploreScreen(
                source: current,
                dataSource: fake,
                switcherSources: <BookSource>[a, b],
                onSourceSelected: (picked) {
                  setState(() => current = picked);
                },
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('玄幻-1'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('source-explore-key')),
        '斗破',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(fake.requests.last, '玄幻#1#斗破');
      expect(find.text('玄幻-1-斗破'), findsOneWidget);

      hostSetState(() => current = b);
      await tester.pumpAndSettle();
      expect(fake.requests.last, '玄幻#1#');
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('source-explore-key')))
            .controller!
            .text,
        isEmpty,
      );
      expect(find.text('玄幻-1-斗破'), findsNothing);
      expect(find.text('玄幻-1'), findsOneWidget);
      expect(find.text('男频 · 玄幻'), findsOneWidget);
    },
  );
}
