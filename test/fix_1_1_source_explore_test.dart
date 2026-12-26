import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/source_explore_screen.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_store.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';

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
    int page, {
    String key = '',
  }) async {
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
    int page, {
    String key = '',
  }) async {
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
    int page, {
    String key = '',
  }) async {
    bookUrls.add(category.url);
    return <SourceBookItem>[_item('三层书')];
  }
}

class _FlatFake implements SourceExploreDataSource {
  @override
  Future<List<SourceCategory>> loadCategories() async => const <SourceCategory>[
    SourceCategory(title: '玄幻', url: '/c1'),
    SourceCategory(title: '都市', url: '/c2'),
    SourceCategory(title: '历史', url: '/c3'),
    SourceCategory(title: '科幻', url: '/c4'),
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
    int page, {
    String key = '',
  }) async => <SourceBookItem>[_item('${category.title}书1')];
}

class _WeightedFake implements SourceExploreDataSource {
  @override
  Future<List<SourceCategory>> loadCategories() async => const <SourceCategory>[
    SourceCategory(
      title: '频道',
      type: 'select',
      chars: <String>['男频', '女频'],
      defaultValue: '男频',
      flexBasisPercent: 1.0,
    ),
    SourceCategory(
      title: '板块',
      type: 'select',
      chars: <String>['标签', '榜单'],
      defaultValue: '榜单',
    ),
    SourceCategory(
      title: '排序',
      type: 'select',
      chars: <String>['热门', '最新'],
      defaultValue: '热门',
    ),
    SourceCategory(title: '玄幻', url: '/c1', wrapBefore: true),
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
    int page, {
    String key = '',
  }) async => <SourceBookItem>[_item('权重书')];
}

/// Mirrors the style weights of a real 塔读-style `exploreUrl` so the drawer's
/// generic flex packing can be verified without any domain-specific branch.
class _TaduFlexFake implements SourceExploreDataSource {
  final selectedValues = <String, String>{};

  static const _flex = <SourceCategory>[
    SourceCategory(
      title: '关键词',
      type: 'text',
      flexGrow: 1,
      flexBasisPercent: 0.6,
    ),
    SourceCategory(
      title: '搜索',
      type: 'button',
      action: 'java.searchBook(infoMap["关键词"])',
      flexGrow: 1,
      flexBasisPercent: -1,
    ),
    SourceCategory(
      title: '登录',
      type: 'button',
      flexGrow: 1,
      flexBasisPercent: 0.4,
    ),
    SourceCategory(
      title: '刷新',
      type: 'button',
      flexGrow: 1,
      flexBasisPercent: 0.4,
    ),
    SourceCategory(
      title: '重置',
      type: 'button',
      flexGrow: 1,
      flexBasisPercent: 1,
    ),
    SourceCategory(
      title: '性别',
      type: 'select',
      chars: ['男频', '女频'],
      defaultValue: '男频',
      flexGrow: 1,
      flexBasisPercent: 0.4,
    ),
    SourceCategory(
      title: '分组',
      type: 'select',
      chars: ['风格', '分类'],
      defaultValue: '风格',
      flexGrow: 1,
      flexBasisPercent: 0.4,
    ),
    SourceCategory(
      title: '职场官场',
      url: '/c1',
      flexGrow: 1,
      flexBasisPercent: 0.25,
    ),
    SourceCategory(
      title: '现实奋斗',
      url: '/c2',
      flexGrow: 1,
      flexBasisPercent: 0.25,
    ),
    SourceCategory(
      title: '都市重生',
      url: '/c3',
      flexGrow: 1,
      flexBasisPercent: 0.25,
    ),
    SourceCategory(
      title: '抗战',
      url: '/c4',
      flexGrow: 1,
      flexBasisPercent: 0.25,
    ),
    SourceCategory(
      title: '另起一行',
      url: '/c5',
      flexGrow: 1,
      flexBasisPercent: 0.25,
      wrapBefore: true,
    ),
  ];

  @override
  Future<List<SourceCategory>> loadCategories() async => _flex;

  @override
  Future<List<SourceCategory>> selectChannel(
    SourceCategory channel,
    String value, {
    Map<String, String> selectedValues = const <String, String>{},
  }) async {
    this.selectedValues.addAll(selectedValues);
    return _flex;
  }

  @override
  Future<List<SourceBookItem>> loadBooks(
    SourceCategory category,
    int page, {
    String key = '',
  }) async => <SourceBookItem>[_item('塔读书')];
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

Future<void> _openCategoryDrawer(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('source-explore-category-bar')));
  await tester.pumpAndSettle();
}

Future<void> _closeCategoryDrawer(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('source-explore-category-done')));
  await tester.pumpAndSettle();
}

/// Picks a select level inside the category drawer, then
/// closes it with 完成.
Future<void> _pickSelect(
  WidgetTester tester,
  String title,
  String value,
) async {
  await _openCategoryDrawer(tester);
  await tester.tap(find.byKey(ValueKey('source-explore-select-$title')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(ValueKey('source-explore-option-$title-$value')));
  await tester.pumpAndSettle();
  await _closeCategoryDrawer(tester);
}

Future<void> _pickCategory(WidgetTester tester, int index) async {
  await _openCategoryDrawer(tester);
  await tester.tap(find.byKey(ValueKey('source-explore-cat-$index')));
  await tester.pumpAndSettle();
  await _closeCategoryDrawer(tester);
}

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
    // One floating bar under the pill shows the current path;
    // selector bars live in the drawer, not on the page.
    expect(
      find.byKey(const ValueKey('source-explore-category-bar')),
      findsOneWidget,
    );
    expect(find.text('切换分类'), findsOneWidget);
    expect(find.text('男频 · 玄幻'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('source-explore-select-频道')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('source-explore-cat-bar')), findsNothing);
    expect(find.byKey(const ValueKey('source-explore-cat-0')), findsNothing);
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

    await _pickSelect(tester, '频道', '女频');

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

    await _pickCategory(tester, 1);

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
    expect(find.text('男频 · 玄幻'), findsOneWidget);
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
    // Single summary bar, no selector rows, no rank badges.
    expect(find.text('女频 · 榜单 · 小说榜单'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('source-explore-select-板块')),
      findsNothing,
    );
    expect(find.text('1'), findsNothing);
    expect(find.text('3'), findsNothing);
    expect(find.text('榜单书0'), findsOneWidget);

    await _pickCategory(tester, 1);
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

    // Switcher is one long pill; tapping it opens a drawer.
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
    // Long pill filling between back and login (no mirror
    // spacer): at the default 800dp test width it is wide.
    expect(tester.getSize(pill).width, greaterThan(400));
    // Tapping the long pill opens the source drawer; the
    // current source is highlighted there.
    expect(find.text('七猫小说'), findsNothing);
    await tester.tap(pill);
    await tester.pumpAndSettle();
    expect(find.text('选择书源'), findsOneWidget);
    expect(find.text('七猫小说'), findsOneWidget);
    await tester.tap(find.text('七猫小说'));
    await tester.pumpAndSettle();
    expect(picked?.bookSourceName, '七猫小说');

    // Source without loginUrl/loginUi: login button still
    // shows (login may live in jsLib/loginCheckJs; source
    // manage always shows it too), search unmoved.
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
    expect(find.byKey(const ValueKey('source-explore-login')), findsOneWidget);
    expect(
      tester.getCenter(find.byKey(const ValueKey('source-explore-search'))).dx,
      searchXWithLogin,
    );
  });

  testWidgets('swiping source pill switches source and wraps', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    BookSource named(String name) => BookSource(<String, dynamic>{
      'bookSourceName': name,
      'bookSourceUrl': 'https://example.com/$name',
      'enabled': true,
      'enabledExplore': true,
      'exploreUrl': '@js:[]',
    });
    final sources = <BookSource>[named('甲源'), named('乙源'), named('丙源')];
    var current = sources.first;
    final picks = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => SourceExploreScreen(
            source: current,
            dataSource: _FakeExploreDataSource(),
            embedded: true,
            onBack: () {},
            switcherSources: sources,
            onSourceSelected: (s) {
              picks.add(s.bookSourceName);
              setState(() => current = s);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pill = find.byKey(const ValueKey('source-explore-switcher'));
    expect(find.text('甲源'), findsOneWidget);

    // Mid-swipe both names slide together (finger-following).
    final gesture = await tester.startGesture(tester.getCenter(pill));
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(-80, 0));
    await tester.pump();
    // Past half the pill width, so release settles on 乙源.
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump();
    expect(find.text('甲源'), findsOneWidget);
    // The incoming name is built and sliding in; the viewport
    // still marks it offstage until it settles.
    expect(find.text('乙源', skipOffstage: false), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(picks, <String>['乙源']);
    expect(current.bookSourceName, '乙源');

    // Swipe left again: next source.
    await tester.fling(pill, const Offset(-160, 0), 900);
    await tester.pumpAndSettle();
    expect(current.bookSourceName, '丙源');

    // Swipe left at the last source wraps to the first.
    await tester.fling(pill, const Offset(-160, 0), 900);
    await tester.pumpAndSettle();
    expect(current.bookSourceName, '甲源');

    // Swipe right at the first source wraps to the last,
    // then right again goes to the previous one.
    await tester.fling(pill, const Offset(160, 0), 900);
    await tester.pumpAndSettle();
    expect(current.bookSourceName, '丙源');
    await tester.fling(pill, const Offset(160, 0), 900);
    await tester.pumpAndSettle();
    expect(current.bookSourceName, '乙源');
    expect(picks, <String>['乙源', '丙源', '甲源', '丙源', '乙源']);

    // A plain tap still opens the drawer (no swipe conflict).
    await tester.tap(pill);
    await tester.pumpAndSettle();
    expect(find.text('选择书源'), findsOneWidget);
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

    // Switcher pill fills back..login at 412dp (~226dp).
    final switcher = find.byKey(const ValueKey('source-explore-switcher'));
    expect(tester.getSize(switcher).width, greaterThan(220));
    // No blur bands; header at normal page top (SafeArea+8,
    // 48dp row -> centre y 32 in the test view).
    expect(find.byType(EdgeBlurBand), findsNothing);
    expect(tester.getCenter(switcher).dy, closeTo(32, 1));

    Finder bar(String title) =>
        find.byKey(ValueKey('source-explore-select-$title'));
    // Page: only the summary floating bar, no selector rows.
    expect(find.text('男频 · 榜单 · 热门 · 小说榜单'), findsOneWidget);
    expect(bar('频道'), findsNothing);
    expect(fake.bookUrls.last, '/list?channel=男频&board=榜单&sort=热门');
    // Drawer: each select level is its own full-width bar in source
    // order, then the normal category grid and the 完成 button.
    await _openCategoryDrawer(tester);
    expect(
      tester.getCenter(bar('板块')).dy,
      greaterThan(tester.getCenter(bar('频道')).dy),
    );
    expect(
      tester.getCenter(bar('排序')).dy,
      greaterThan(tester.getCenter(bar('板块')).dy),
    );
    expect(
      tester.getCenter(find.byKey(const ValueKey('source-explore-cat-0'))).dy,
      greaterThan(tester.getCenter(bar('排序')).dy),
    );
    expect(
      find.byKey(const ValueKey('source-explore-category-done')),
      findsOneWidget,
    );
    await _closeCategoryDrawer(tester);

    // Parent change via drawer: action receives every level.
    await _pickSelect(tester, '频道', '女频');
    expect(fake.infoMaps.last, <String, String>{
      '频道': '女频',
      '板块': '榜单',
      '排序': '热门',
    });
    expect(fake.bookUrls.last, '/list?channel=女频&board=榜单&sort=热门');

    // 板块 change resets dependent 排序 options + default.
    await _pickSelect(tester, '板块', '分类');
    expect(find.text('女频 · 分类 · 全部 · 玄幻分类'), findsOneWidget);
    expect(fake.bookUrls.last, '/list?channel=女频&board=分类&sort=全部');
    // Drawer now offers the reset options, not the old ones.
    await _openCategoryDrawer(tester);
    await tester.tap(bar('排序'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('source-explore-option-排序-热门')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('source-explore-option-排序-完结')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('source-explore-option-排序-完结')));
    await tester.pumpAndSettle();
    await _closeCategoryDrawer(tester);
    expect(fake.infoMaps.last['排序'], '完结');
    expect(fake.bookUrls.last, '/list?channel=女频&board=分类&sort=完结');

    // Unchanged defaults keep the user's deeper picks.
    await _pickSelect(tester, '频道', '男频');
    expect(fake.bookUrls.last, '/list?channel=男频&board=分类&sort=完结');
  });

  testWidgets('category drawer follows reference switcher layout', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(source: _source, dataSource: _WeightedFake()),
      ),
    );
    await tester.pumpAndSettle();
    Finder bar(String title) =>
        find.byKey(ValueKey('source-explore-select-$title'));
    await _openCategoryDrawer(tester);
    // Source-driven flex layout: 频道 (basis 1.0) takes a full row;
    // 板块 and 排序 (default 0.4) share the next row with a pager.
    expect(
      tester.getCenter(bar('板块')).dy,
      greaterThan(tester.getCenter(bar('频道')).dy),
    );
    expect(
      tester.getCenter(bar('排序')).dy,
      closeTo(tester.getCenter(bar('板块')).dy, 0.5),
    );
    final barWidth = tester.getSize(bar('频道')).width;
    expect(barWidth, greaterThan(300));
    expect(tester.getSize(bar('板块')).width, greaterThan(100));
    expect(
      tester.getSize(bar('排序')).width,
      closeTo(tester.getSize(bar('板块')).width, 0.5),
    );
    expect(
      find.byKey(const ValueKey('source-explore-select-next-频道')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('source-explore-cat-bar')), findsNothing);
    final normal = find.byKey(const ValueKey('source-explore-cat-0'));
    expect(
      tester.getCenter(normal).dy,
      greaterThan(tester.getCenter(bar('排序')).dy),
    );
    // Side margins on the drawer content; 完成 closes it.
    expect(tester.getTopLeft(bar('频道')).dx, greaterThan(10));
    expect(412 - tester.getBottomRight(bar('频道')).dx, greaterThan(10));
    final done = find.byKey(const ValueKey('source-explore-category-done'));
    expect(done, findsOneWidget);
    await tester.tap(done);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('source-explore-category-done')),
      findsNothing,
    );
  });

  testWidgets('no-select source drawer is flat tag grid', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(source: _source, dataSource: _FlatFake()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('玄幻'), findsOneWidget);
    await _openCategoryDrawer(tester);
    // Flat grid directly: no filter bars; 完成 closes the drawer.
    expect(find.byKey(const ValueKey('source-explore-cat-bar')), findsNothing);
    expect(
      find.byKey(const ValueKey('source-explore-category-done')),
      findsOneWidget,
    );
    for (var i = 0; i < 4; i++) {
      expect(find.byKey(ValueKey('source-explore-cat-$i')), findsOneWidget);
    }
    // Selected category uses Moli's soft-accent card, not a solid accent fill.
    final selectedTag = find
        .ancestor(
          of: find.byKey(const ValueKey('source-explore-cat-0')),
          matching: find.byType(Material),
        )
        .first;
    expect(tester.widget<Material>(selectedTag).color, MoliColors.accentSoft);
    // Tap a tag: the list refreshes; 完成 closes the drawer.
    await tester.tap(find.byKey(const ValueKey('source-explore-cat-1')));
    await tester.pumpAndSettle();
    expect(find.text('都市书1'), findsOneWidget);
    await _closeCategoryDrawer(tester);
    expect(find.byKey(const ValueKey('source-explore-cat-1')), findsNothing);
    expect(find.text('都市书1'), findsOneWidget);
  });

  testWidgets('styled explore drawer packs flex rows and text input', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = _TaduFlexFake();
    await tester.pumpWidget(
      MaterialApp(
        home: SourceExploreScreen(source: _source, dataSource: fake),
      ),
    );
    await tester.pumpAndSettle();
    await _openCategoryDrawer(tester);

    Finder findTitle(String title) =>
        find.byKey(ValueKey('source-explore-action-$title'));
    Finder findCat(int index) =>
        find.byKey(ValueKey('source-explore-cat-$index'));
    Finder findSelect(String title) =>
        find.byKey(ValueKey('source-explore-select-$title'));
    double centerY(Finder finder) => tester.getCenter(finder).dy;

    // 0.6 text + auto-width search button share row 1.
    expect(
      centerY(find.byKey(const ValueKey('source-explore-text-关键词'))),
      closeTo(centerY(findTitle('搜索')), 1),
    );
    // Two 0.4 buttons share row 2; full-width 重置 sits on row 3.
    expect(centerY(findTitle('登录')), closeTo(centerY(findTitle('刷新')), 1));
    expect(centerY(findTitle('重置')), greaterThan(centerY(findTitle('登录'))));
    // Two 0.4 selects share a row.
    expect(centerY(findSelect('性别')), closeTo(centerY(findSelect('分组')), 1));
    // 0.25 categories pack 3 per row (gap pushes the 4th to the next row).
    expect(centerY(findCat(0)), closeTo(centerY(findCat(2)), 1));
    expect(centerY(findCat(3)), greaterThan(centerY(findCat(2))));
    // wrapBefore forces a fresh row even though there is room.
    expect(centerY(findCat(4)), greaterThan(centerY(findCat(3))));
    // Moli visual tokens, not Legado grey. The first real category is
    // active on load (text/button controls are not categories), so it
    // carries the selected soft-accent fill.
    final tag = find
        .ancestor(of: findCat(0), matching: find.byType(Material))
        .first;
    expect(tester.widget<Material>(tag).color, MoliColors.accentSoft);

    // Typed text feeds the infoMap passed to the source's actions.
    await tester.enterText(
      find.byKey(const ValueKey('source-explore-text-关键词')),
      '斗破',
    );
    await tester.pumpAndSettle();
    await tester.tap(findTitle('搜索'));
    await tester.pumpAndSettle();
    expect(fake.selectedValues['关键词'], '斗破');
  });
}
