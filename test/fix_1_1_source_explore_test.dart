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
    String value, {
    Map<String, String> selectedValues = const <String, String>{},
  }) async {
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
        return List<SourceBookItem>.generate(20, (i) => _item('玄幻书$i'));
      }
      if (page == 2) return <SourceBookItem>[_item('玄幻书20')];
      return <SourceBookItem>[];
    }
    return <SourceBookItem>[_item('${category.title}书1')];
  }
}

class _RankingFake implements SourceExploreDataSource {
  @override
  Future<List<SourceCategory>> loadCategories() async => const <SourceCategory>[
    SourceCategory(
      title: '频道',
      type: 'select',
      chars: <String>['男频', '女频'],
      defaultValue: '女频',
    ),
    SourceCategory(
      title: '板块',
      type: 'select',
      chars: <String>['标签', '分类', '榜单'],
      defaultValue: '榜单',
    ),
    SourceCategory(title: '小说榜单', url: '/r1'),
    SourceCategory(title: '玄幻', url: '/c1'),
  ];

  @override
  Future<List<SourceCategory>> selectChannel(
    SourceCategory channel,
    String value, {
    Map<String, String> selectedValues = const <String, String>{},
  }) => loadCategories();

  @override
  Future<List<SourceBookItem>> loadBooks(
    SourceCategory category,
    int page,
  ) async {
    if (category.title == '玄幻') return const <SourceBookItem>[];
    return List<SourceBookItem>.generate(6, (i) => _item('榜单书$i'));
  }
}

/// Three select levels like a real 男频/女频 source:
/// 频道 -> 板块 -> 排序, where 排序 options/default depend on
/// 板块 and the book-list url bakes in every level's value.
class _ThreeLevelFake implements SourceExploreDataSource {
  String channel = '男频';
  String board = '榜单';
  String sort = '热门';
  final List<Map<String, String>> infoMaps = <Map<String, String>>[];
  final List<String> bookUrls = <String>[];

  List<String> get _sortOptions =>
      board == '榜单' ? <String>['热门', '最新'] : <String>['全部', '完结'];

  List<SourceCategory> _kinds() => <SourceCategory>[
    SourceCategory(
      title: '频道',
      type: 'select',
      chars: const <String>['男频', '女频'],
      defaultValue: channel,
    ),
    SourceCategory(
      title: '板块',
      type: 'select',
      chars: const <String>['标签', '分类', '榜单'],
      defaultValue: board,
    ),
    SourceCategory(
      title: '排序',
      type: 'select',
      chars: _sortOptions,
      // Source-driven default: first option of the current
      // 板块, so switching 板块 resets 排序.
      defaultValue: _sortOptions.first,
    ),
    SourceCategory(
      title: board == '榜单' ? '小说榜单' : '玄幻分类',
      url: '/list?channel=$channel&board=$board&sort=$sort',
    ),
  ];

  @override
  Future<List<SourceCategory>> loadCategories() async => _kinds();

  @override
  Future<List<SourceCategory>> selectChannel(
    SourceCategory channelKind,
    String value, {
    Map<String, String> selectedValues = const <String, String>{},
  }) async {
    infoMaps.add(Map<String, String>.of(selectedValues));
    switch (channelKind.title) {
      case '频道':
        channel = value;
      case '板块':
        board = value;
        sort = _sortOptions.first;
      case '排序':
        sort = value;
    }
    return _kinds();
  }

  @override
  Future<List<SourceBookItem>> loadBooks(
    SourceCategory category,
    int page,
  ) async {
    bookUrls.add(category.url);
    return <SourceBookItem>[_item('三层书')];
  }
}

final BookSource _source = BookSource(<String, dynamic>{
  'bookSourceName': '测试书源',
  'bookSourceUrl': 'https://example.com/source',
  'enabled': true,
  'enabledExplore': true,
  'exploreUrl': '@js:[]',
});

final BookSource _loginSource = BookSource(<String, dynamic>{
  'bookSourceName': '登录书源',
  'bookSourceUrl': 'https://example.com/login-source',
  'enabled': true,
  'enabledExplore': true,
  'exploreUrl': '@js:[]',
  'loginUrl': 'https://example.com/login',
  'searchUrl': 'https://example.com/search?q={{key}}',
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

  testWidgets('ranking category shows books, empty shows switch', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(source: _source, dataSource: _RankingFake()),
      ),
    );
    await tester.pumpAndSettle();
    // Merged channel/board row + subcategory row, no rank badges.
    expect(
      find.byKey(const ValueKey('source-explore-channel-板块-榜单')),
      findsOneWidget,
    );
    expect(find.text('1'), findsNothing);
    expect(find.text('3'), findsNothing);
    expect(find.text('榜单书0'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('source-explore-cat-1')));
    await tester.pumpAndSettle();
    expect(find.text('这个分类暂时没有书'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('source-explore-empty-switch')),
      findsOneWidget,
    );
  });

  testWidgets('header: back left, login left of search right', (tester) async {
    var backs = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(
          source: _loginSource,
          dataSource: _FakeExploreDataSource(),
          embedded: true,
          onBack: () => backs++,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final back = find.byKey(const ValueKey('source-explore-back'));
    final login = find.byKey(const ValueKey('source-explore-login'));
    final search = find.byKey(const ValueKey('source-explore-search'));
    expect(back, findsOneWidget);
    expect(login, findsOneWidget);
    expect(search, findsOneWidget);
    // Back top-left, login immediately left of search top-right,
    // all on one row.
    expect(tester.getCenter(back).dx, lessThan(tester.getCenter(login).dx));
    expect(tester.getCenter(login).dx, lessThan(tester.getCenter(search).dx));
    expect(tester.getCenter(back).dy, tester.getCenter(search).dy);
    expect(tester.getCenter(login).dy, tester.getCenter(search).dy);
    final searchXWithLogin = tester.getCenter(search).dx;

    await tester.tap(back);
    expect(backs, 1);

    // Switcher is one long pill; several sources switch inside it.
    BookSource named(String name) => BookSource(<String, dynamic>{
      'bookSourceName': name,
      'bookSourceUrl': 'https://example.com/$name',
      'enabled': true,
      'enabledExplore': true,
      'exploreUrl': '@js:[]',
    });
    BookSource? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(
          source: _loginSource,
          dataSource: _FakeExploreDataSource(),
          embedded: true,
          onBack: () {},
          switcherSources: <BookSource>[
            _loginSource,
            named('七猫小说'),
            named('番茄小说'),
          ],
          onSourceSelected: (s) => picked = s,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pill = find.byKey(const ValueKey('source-explore-switcher'));
    expect(pill, findsOneWidget);
    // Long pill, centred on screen.
    expect(tester.getSize(pill).width, greaterThan(120));
    expect(
      tester.getCenter(pill).dx,
      closeTo(
        tester.view.physicalSize.width / tester.view.devicePixelRatio / 2,
        1,
      ),
    );
    expect(find.text('七猫小说'), findsOneWidget);
    await tester.tap(find.text('七猫小说'));
    expect(picked?.bookSourceName, '七猫小说');

    // No-login source: login hidden, placeholder keeps the
    // search button (and switcher) exactly where it was.
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(
          source: _source,
          dataSource: _FakeExploreDataSource(),
          embedded: true,
          onBack: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('source-explore-login')), findsNothing);
    expect(
      tester.getCenter(find.byKey(const ValueKey('source-explore-search'))).dx,
      searchXWithLogin,
    );
  });

  testWidgets('three select levels follow source hierarchy', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = _ThreeLevelFake();
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(source: _source, dataSource: fake),
      ),
    );
    await tester.pumpAndSettle();

    // Switcher pill stretched long and screen-centred at 412dp.
    final switcher = find.byKey(const ValueKey('source-explore-switcher'));
    expect(tester.getSize(switcher).width, greaterThan(170));
    expect(tester.getCenter(switcher).dx, closeTo(206, 1));

    Finder pill(String title, String value) =>
        find.byKey(ValueKey('source-explore-channel-$title-$value'));
    // First two levels share the merged top row; the third
    // level is its own small-pill row below, categories last.
    expect(
      tester.getCenter(pill('频道', '男频')).dy,
      tester.getCenter(pill('板块', '榜单')).dy,
    );
    expect(
      tester.getCenter(pill('排序', '热门')).dy,
      greaterThan(tester.getCenter(pill('板块', '榜单')).dy),
    );
    expect(
      tester.getCenter(find.byKey(const ValueKey('source-explore-cat-0'))).dy,
      greaterThan(tester.getCenter(pill('排序', '热门')).dy),
    );
    expect(fake.bookUrls.last, '/list?channel=男频&board=榜单&sort=热门');

    // Parent change: action receives every level's value.
    await tester.tap(pill('频道', '女频'));
    await tester.pumpAndSettle();
    expect(fake.infoMaps.last, <String, String>{
      '频道': '女频',
      '板块': '榜单',
      '排序': '热门',
    });
    expect(fake.bookUrls.last, '/list?channel=女频&board=榜单&sort=热门');

    // 板块 change resets dependent 排序 options + default.
    await tester.tap(pill('板块', '分类'));
    await tester.pumpAndSettle();
    expect(pill('排序', '热门'), findsNothing);
    expect(pill('排序', '全部'), findsOneWidget);
    expect(pill('排序', '完结'), findsOneWidget);
    expect(fake.bookUrls.last, '/list?channel=女频&board=分类&sort=全部');

    await tester.tap(pill('排序', '完结'));
    await tester.pumpAndSettle();
    expect(fake.infoMaps.last['排序'], '完结');
    expect(fake.bookUrls.last, '/list?channel=女频&board=分类&sort=完结');

    // Unchanged defaults keep the user's deeper picks.
    await tester.tap(pill('频道', '男频'));
    await tester.pumpAndSettle();
    expect(fake.bookUrls.last, '/list?channel=男频&board=分类&sort=完结');
  });
}
