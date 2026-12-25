import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/source_explore_screen.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_store.dart';

SourceBookItem _item(String title) => SourceBookItem(
  sourceUrl: 'https://example.com/source',
  title: title,
  author: '测试作者',
  kind: '玄幻',
  wordCount: '100章',
  lastChapter: '最新章节',
  bookUrl: 'https://example.com/book/$title',
);

class _FakeExploreDataSource implements SourceExploreDataSource {
  bool failCategories = false;
  bool failBooks = false;
  String channel = '男频';
  int categoryCalls = 0;
  final List<String> bookCalls = <String>[];

  @override
  Future<List<SourceCategory>> loadCategories() async {
    categoryCalls++;
    if (failCategories) throw SourceHttpException('网络连接失败');
    return <SourceCategory>[
      const SourceCategory(
        title: '频道',
        type: 'select',
        chars: <String>['男频', '女频'],
        defaultValue: '男频',
      ),
      const SourceCategory(title: '玄幻', url: '/c1'),
      const SourceCategory(title: '都市', url: '/c2'),
    ];
  }

  @override
  Future<List<SourceCategory>> selectChannel(
    SourceCategory channel,
    String value,
  ) async {
    this.channel = value;
    return <SourceCategory>[
      const SourceCategory(
        title: '频道',
        type: 'select',
        chars: <String>['男频', '女频'],
        defaultValue: '男频',
      ),
      SourceCategory(title: value == '女频' ? '言情' : '玄幻', url: '/c1'),
      const SourceCategory(title: '都市', url: '/c2'),
    ];
  }

  @override
  Future<List<SourceBookItem>> loadBooks(
    SourceCategory category,
    int page,
  ) async {
    bookCalls.add('${category.title}#$page');
    if (failBooks) throw SourceHttpException('网络连接失败');
    if (category.title == '玄幻') {
      if (page == 1) {
        return List<SourceBookItem>.generate(
          20,
          (i) => _item('玄幻书$i'),
        );
      }
      if (page == 2) return <SourceBookItem>[_item('玄幻书20')];
      return <SourceBookItem>[];
    }
    return <SourceBookItem>[_item('${category.title}书1')];
  }
}

final BookSource _source = BookSource(<String, dynamic>{
  'bookSourceName': '测试书源',
  'bookSourceUrl': 'https://example.com/source',
  'enabled': true,
  'enabledExplore': true,
  'exploreUrl': '@js:[]',
});

void main() {
  testWidgets('explore loads categories and first category books', (
    tester,
  ) async {
    final fake = _FakeExploreDataSource();
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(source: _source, dataSource: fake),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('source-explore-screen')), findsOneWidget);
    expect(find.text('发现 · 2 个分类'), findsNothing);
    expect(
      find.byKey(const ValueKey('source-explore-switcher')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('source-explore-search')), findsOneWidget);
    expect(find.text('测试书源'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('source-explore-channel-频道-男频')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('source-explore-channel-频道-女频')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('source-explore-cat-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('source-explore-cat-1')), findsOneWidget);
    expect(find.text('玄幻书0'), findsOneWidget);
    expect(fake.bookCalls, <String>['玄幻#1']);
  });

  testWidgets('selecting a channel refetches categories and books', (
    tester,
  ) async {
    final fake = _FakeExploreDataSource();
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(source: _source, dataSource: fake),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('source-explore-channel-频道-女频')),
    );
    await tester.pumpAndSettle();

    expect(fake.channel, '女频');
    expect(fake.bookCalls.last, '言情#1');
    expect(find.text('言情书1'), findsOneWidget);
    expect(find.text('玄幻书0'), findsNothing);
  });

  testWidgets('selecting a category loads that category', (tester) async {
    final fake = _FakeExploreDataSource();
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(source: _source, dataSource: fake),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('source-explore-cat-1')));
    await tester.pumpAndSettle();

    expect(fake.bookCalls.last, '都市#1');
    expect(find.text('都市书1'), findsOneWidget);
  });

  testWidgets('scrolling to the bottom loads the next page', (tester) async {
    final fake = _FakeExploreDataSource();
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(source: _source, dataSource: fake),
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(
      find.byKey(const ValueKey('source-explore-list')),
      const Offset(0, -3000),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    expect(fake.bookCalls.contains('玄幻#2'), isTrue);
  });

  testWidgets('category books error shows retry and recovers', (tester) async {
    final fake = _FakeExploreDataSource()..failBooks = true;
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(source: _source, dataSource: fake),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('网络连接失败'), findsOneWidget);
    expect(find.byKey(const ValueKey('source-explore-retry')), findsOneWidget);

    fake.failBooks = false;
    await tester.tap(find.byKey(const ValueKey('source-explore-retry')));
    await tester.pumpAndSettle();
    expect(find.text('玄幻书0'), findsOneWidget);
  });

  testWidgets('category list error shows retry and recovers', (tester) async {
    final fake = _FakeExploreDataSource()..failCategories = true;
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(source: _source, dataSource: fake),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('网络连接失败'), findsOneWidget);

    fake.failCategories = false;
    await tester.tap(find.byKey(const ValueKey('source-explore-retry')));
    await tester.pumpAndSettle();
    expect(find.text('玄幻'), findsOneWidget);
  });

  testWidgets('openBookSourceExplore hints when there is no explore source', (
    tester,
  ) async {
    expect(BookSourceStore.instance.exploreSources, isEmpty);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => openBookSourceExplore(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    expect(find.textContaining('还没有可用的发现书源'), findsOneWidget);
  });
}
