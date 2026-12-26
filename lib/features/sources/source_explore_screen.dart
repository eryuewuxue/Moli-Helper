import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../library/book_detail_screen.dart';
import '../library/library_controller.dart';
import '../library/shelf_search_screen.dart';
import 'book_source.dart';
import 'legado_engine.dart';
import 'legado_js.dart';
import 'source_http.dart';
import 'source_login_sheet.dart';
import 'source_service.dart';
import 'source_store.dart';

/// Discovery data seam (1.1.0). Production reads through [SourceService];
/// widget tests can inject a deterministic fake without a repository.
abstract class SourceExploreDataSource {
  Future<List<SourceCategory>> loadCategories();

  Future<List<SourceCategory>> selectChannel(
    SourceCategory channel,
    String value, {
    Map<String, String> selectedValues = const <String, String>{},
  });

  Future<List<SourceBookItem>> loadBooks(SourceCategory category, int page);
}

class _ServiceExploreDataSource implements SourceExploreDataSource {
  _ServiceExploreDataSource(this.service, this.source);

  final SourceService service;
  final BookSource source;

  @override
  Future<List<SourceCategory>> loadCategories() =>
      service.exploreCategories(source);

  @override
  Future<List<SourceCategory>> selectChannel(
    SourceCategory channel,
    String value, {
    Map<String, String> selectedValues = const <String, String>{},
  }) => service.selectCategory(
    source,
    channel,
    value,
    selectedValues: selectedValues,
  );

  @override
  Future<List<SourceBookItem>> loadBooks(SourceCategory category, int page) =>
      service.exploreList(source, category, page);
}

/// Source discovery: channel selects + category rail + paged book list.
/// One page per source; tapping a book opens its online detail sheet.
class SourceExploreScreen extends StatefulWidget {
  const SourceExploreScreen({
    super.key,
    required this.source,
    this.service,
    this.dataSource,
    this.embedded = false,
    this.switcherSources,
    this.onSourceSelected,
    this.onBack,
    this.bottomInset = 32,
    this.blurEnabled = false,
  });

  final BookSource source;
  final SourceService? service;
  final SourceExploreDataSource? dataSource;
  final bool embedded;
  final List<BookSource>? switcherSources;
  final ValueChanged<BookSource>? onSourceSelected;

  /// Top-left back action. Pushed discovery pops the route;
  /// the embedded discover root has no route to pop, so the
  /// shell passes a callback that returns to the shelf tab.
  final VoidCallback? onBack;
  final double bottomInset;

  /// Shell's half of the root-page blur contract (embedded
  /// discover root only): false while another root is showing,
  /// the root fade is running, or a pushed route is
  /// transitioning — same gate as the stats/settings roots.
  final bool blurEnabled;

  @override
  State<SourceExploreScreen> createState() => _SourceExploreScreenState();
}

class _SourceExploreScreenState extends State<SourceExploreScreen> {
  static const int _pageSize = 20;

  late final SourceExploreDataSource _data;
  final ScrollController _scroll = ScrollController();
  final Map<String, String> _selectedValues = <String, String>{};

  /// Last `default` seen per select title. When a refresh
  /// returns a different default, the source is signalling a
  /// dependent-level reset and the new default wins; an
  /// unchanged default keeps the user's own pick (some sources
  /// always return their static initial default).
  final Map<String, String> _lastDefaults = <String, String>{};

  List<SourceCategory> _categories = const <SourceCategory>[];
  SourceCategory? _active;
  List<SourceBookItem> _books = const <SourceBookItem>[];
  bool _loadingCategories = true;
  bool _loadingBooks = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  int _page = 1;
  String? _categoriesError;
  String? _booksError;
  int _generation = 0;

  /// Scroll/blur suspension, same pattern as the shelf, stats
  /// and settings roots: bands drop backdrop passes while the
  /// book list moves, fade back [_blurReturnDelay] after it
  /// settles. A notifier, so scroll rebuilds only the bands.
  final _scrolling = ValueNotifier<bool>(false);
  Timer? _blurReturnTimer;

  /// Source-name pager inside the switcher pill: swiping the
  /// pill left/right slides to the next/previous source.
  /// Virtual pages (index = page % count, starting far from 0)
  /// make the ends wrap around instead of stopping.
  PageController? _switcherPage;
  int _switcherCount = 0;
  bool _suppressSwitcherCallback = false;
  static const _blurReturnDelay = Duration(milliseconds: 140);

  bool _onScrollNotification(ScrollNotification notification) {
    // Only the vertical book list suspends the bands; the
    // horizontal source/category rails must not flicker them.
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification is ScrollStartNotification) {
      _blurReturnTimer?.cancel();
      _scrolling.value = true;
    } else if (notification is ScrollEndNotification) {
      _blurReturnTimer?.cancel();
      _blurReturnTimer = Timer(_blurReturnDelay, () {
        if (mounted) _scrolling.value = false;
      });
    }
    return false; // observe only; never consume the notification
  }

  @override
  void initState() {
    super.initState();
    final injected = widget.dataSource;
    if (injected != null) {
      _data = injected;
    } else {
      final service =
          widget.service ??
          SourceService.instanceFor(
            context.read<LibraryController>().repository,
          );
      _data = _ServiceExploreDataSource(service, widget.source);
    }
    _scroll.addListener(_onScroll);
    _init();
  }

  @override
  void didUpdateWidget(SourceExploreScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Source changed without recreating this state (drawer
    // pick in a same-key harness): jump the name pager to the
    // nearest virtual page for the new source, silently.
    if (oldWidget.source.key != widget.source.key) {
      final controller = _switcherPage;
      if (controller != null && controller.hasClients) {
        final sources = _switcherSources();
        final index = sources.indexWhere((s) => s.key == widget.source.key);
        if (index >= 0 && sources.length > 1) {
          final current = controller.page?.round() ?? 0;
          var delta = (index - current % sources.length) % sources.length;
          if (delta > sources.length / 2) delta -= sources.length;
          if (delta != 0) {
            _suppressSwitcherCallback = true;
            controller.jumpToPage(current + delta);
            _suppressSwitcherCallback = false;
          }
        }
      }
    }
  }

  @override
  void dispose() {
    _generation++;
    _blurReturnTimer?.cancel();
    _scrolling.dispose();
    _scroll.dispose();
    _switcherPage?.dispose();
    super.dispose();
  }

  String _friendly(Object error) {
    if (error is SourceHttpException) return error.message;
    if (error is SourceRuleException) return error.message;
    if (error is LegadoJsException) return error.message;
    final message = error.toString();
    for (final prefix in const <String>[
      'SourceHttpException: ',
      'SourceRuleException: ',
      'LegadoJsException: ',
      'FormatException: ',
    ]) {
      if (message.startsWith(prefix)) {
        return message.substring(prefix.length).trim();
      }
    }
    return '加载失败，请检查网络后重试';
  }

  List<SourceCategory> get _normalCategories =>
      _categories.where((c) => !c.isSelect).toList();

  SourceCategory? _pickActive(List<SourceCategory> categories) {
    final previous = _active?.title;
    final normals = categories.where((c) => !c.isSelect).toList();
    if (previous != null) {
      for (final c in normals) {
        if (c.title == previous) return c;
      }
    }
    return normals.isEmpty ? null : normals.first;
  }

  /// Reconciles local selection with a fresh exploreKinds list,
  /// in source order: a level whose options no longer contain
  /// the pick (parent changed) or whose source `default`
  /// changed (dependent reset) falls back to the source
  /// default, else the first option. Levels the source dropped
  /// are forgotten.
  void _syncSelectedValues(List<SourceCategory> categories) {
    final channels = categories.where((c) => c.isSelect).toList();
    final keep = <String>{};
    for (final channel in channels) {
      if (channel.chars.isEmpty) continue;
      keep.add(channel.title);
      final current = _selectedValues[channel.title];
      final defaultChanged =
          _lastDefaults.containsKey(channel.title) &&
          _lastDefaults[channel.title] != channel.defaultValue;
      _lastDefaults[channel.title] = channel.defaultValue;
      if (current != null &&
          channel.chars.contains(current) &&
          !defaultChanged) {
        continue;
      }
      _selectedValues[channel.title] =
          channel.chars.contains(channel.defaultValue)
          ? channel.defaultValue
          : channel.chars.first;
    }
    _selectedValues.removeWhere((key, _) => !keep.contains(key));
    _lastDefaults.removeWhere((key, _) => !keep.contains(key));
  }

  Future<void> _init() async {
    final generation = ++_generation;
    setState(() {
      _loadingCategories = true;
      _categoriesError = null;
      _booksError = null;
    });
    try {
      final categories = await _data.loadCategories();
      if (!mounted || generation != _generation) return;
      _syncSelectedValues(categories);
      final next = _pickActive(categories);
      setState(() {
        _categories = categories;
        _active = next;
        _loadingCategories = false;
      });
      if (next == null) {
        setState(() {
          _books = const <SourceBookItem>[];
          _loadingBooks = false;
          _hasMore = false;
        });
        return;
      }
      await _loadBooks(reset: true);
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadingCategories = false;
        _categoriesError = _friendly(error);
      });
    }
  }

  Future<void> _selectChannel(SourceCategory channel, String value) async {
    if (_selectedValues[channel.title] == value) return;
    final generation = ++_generation;
    setState(() {
      _selectedValues[channel.title] = value;
      _loadingBooks = true;
      _booksError = null;
      _books = const <SourceBookItem>[];
      _page = 1;
      _hasMore = false;
    });
    try {
      final categories = await _data.selectChannel(
        channel,
        value,
        selectedValues: Map<String, String>.of(_selectedValues),
      );
      if (!mounted || generation != _generation) return;
      // Dependent levels may have new options/defaults after
      // the parent change; reconcile before picking the
      // active category so pills and ranking state agree.
      _syncSelectedValues(categories);
      final next = _pickActive(categories);
      setState(() {
        _categories = categories;
        _active = next;
      });
      if (next == null) {
        setState(() => _loadingBooks = false);
        return;
      }
      await _loadBooks(reset: true);
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadingBooks = false;
        _booksError = _friendly(error);
      });
    }
  }

  Future<void> _selectCategory(SourceCategory category) async {
    if (_active?.title == category.title) return;
    setState(() => _active = category);
    if (_scroll.hasClients) _scroll.jumpTo(0);
    await _loadBooks(reset: true);
  }

  Future<void> _loadBooks({bool reset = false}) async {
    final category = _active;
    if (category == null) return;
    final generation = ++_generation;
    if (reset) {
      setState(() {
        _loadingBooks = true;
        _loadingMore = false;
        _booksError = null;
        _books = const <SourceBookItem>[];
        _page = 1;
        _hasMore = false;
      });
    }
    try {
      final list = await _data.loadBooks(category, 1);
      if (!mounted || generation != _generation) return;
      setState(() {
        _books = list;
        _page = 1;
        _hasMore = list.length >= _pageSize;
        _loadingBooks = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadingBooks = false;
        _loadingMore = false;
        _booksError = _friendly(error);
      });
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.maxScrollExtent <= 0) return;
    if (position.pixels >= position.maxScrollExtent - 240) {
      _loadMore();
    }
  }

  Future<void> _loadMore({bool force = false}) async {
    if (_loadingBooks || _loadingMore || !_hasMore) return;
    if (!force && _booksError != null) return;
    final category = _active;
    if (category == null) return;
    final generation = ++_generation;
    final nextPage = _page + 1;
    setState(() {
      _loadingMore = true;
      _booksError = null;
    });
    try {
      final list = await _data.loadBooks(category, nextPage);
      if (!mounted || generation != _generation) return;
      setState(() {
        _books = <SourceBookItem>[..._books, ...list];
        _page = nextPage;
        _hasMore = list.length >= _pageSize;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadingMore = false;
        _booksError = _friendly(error);
      });
    }
  }

  void _openBook(SourceBookItem item) {
    Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) =>
            BookDetailScreen.online(source: widget.source, item: item),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final insets = MediaQuery.paddingOf(context);
    final content = Column(
      children: [
        // Embedded as the discover root, the source switcher
        // row sits where the other roots' titles sit
        // (insets.top+74 content padding + top:4 in _header),
        // under a top blur band of the shelf's exact height.
        if (widget.embedded) SizedBox(height: insets.top + 74),
        _header(),
        if (_loadingCategories)
          Expanded(child: _skeleton())
        else if (_categoriesError != null)
          Expanded(child: _errorView(_categoriesError!, _init))
        else ...[
          _categorySummaryBar(),
          Expanded(child: _booksArea()),
        ],
      ],
    );
    return Scaffold(
      key: const ValueKey('source-explore-screen'),
      backgroundColor: scheme.surface,
      body: widget.embedded
          ? Stack(
              children: [
                NotificationListener<ScrollNotification>(
                  onNotification: _onScrollNotification,
                  child: content,
                ),
                _DiscoverBlurBands(
                  blurEnabled: widget.blurEnabled,
                  scrolling: _scrolling,
                ),
              ],
            )
          : SafeArea(bottom: true, child: content),
    );
  }

  List<BookSource> _switcherSources() {
    final stored =
        widget.switcherSources ?? BookSourceStore.instance.exploreSources;
    if (stored.any((s) => s.key == widget.source.key)) return stored;
    return <BookSource>[widget.source, ...stored];
  }

  void _openLogin(BookSource source) {
    showSourceLoginSheet(context, source);
  }

  void _openSourceSearch(BookSource source) {
    Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => ShelfSearchScreen(onlySource: source),
      ),
    );
  }

  Widget _header() {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final sources = _switcherSources();
    // Highlights-page top bar: back at the top-left, search at
    // the top-right with login immediately to its left, source
    // switcher capsules centred between them. The login slot is
    // always reserved (a same-width spacer when the source has
    // no login) and mirrored on the left, so the switcher stays
    // screen-centred and nothing shifts between sources.
    // Tight 12dp edges + 6dp gaps stretch the switcher pill
    // as long as the side buttons allow (about 178dp on a
    // 412dp screen, up from ~148dp) without squeezing them;
    // the 48dp mirror spacer equals the login button, so the
    // pill stays exactly screen-centred.
    return Padding(
      padding: EdgeInsets.fromLTRB(12, widget.embedded ? 4 : 6, 12, 6),
      child: Row(
        children: [
          MoliFloatingButton(
            key: const ValueKey('source-explore-back'),
            tooltip: '返回',
            icon: Icons.arrow_back_rounded,
            onPressed: widget.onBack ?? () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 6),
          const SizedBox(width: 48, height: 48),
          const SizedBox(width: 6),
          Expanded(child: _switcherPill(sources, scheme, semantic)),
          const SizedBox(width: 6),
          if (widget.source.supportsLogin)
            MoliFloatingButton(
              key: const ValueKey('source-explore-login'),
              tooltip: '登录',
              icon: Icons.login_rounded,
              onPressed: () => _openLogin(widget.source),
            )
          else
            const SizedBox(width: 48, height: 48),
          const SizedBox(width: 6),
          MoliFloatingButton(
            key: const ValueKey('source-explore-search'),
            tooltip: '搜索此书源',
            icon: Icons.search_rounded,
            onPressed: widget.source.hasSearch
                ? () => _openSourceSearch(widget.source)
                : null,
          ),
        ],
      ),
    );
  }

  /// Source switcher as one long centred pill (like the title
  /// capsule on other pages) showing the current source name.
  /// Tapping it opens a drawer listing every explore source,
  /// the current one highlighted; swiping it left/right slides
  /// the name to the next/previous source (wrapping at the
  /// ends). Tap and horizontal drag don't conflict: the
  /// gesture arena gives a still press to the tap and any
  /// real horizontal movement to the pager.
  Widget _switcherPill(
    List<BookSource> sources,
    ColorScheme scheme,
    MoliSemanticColors semantic,
  ) {
    String labelOf(BookSource source) =>
        source.bookSourceName.isEmpty ? '未命名书源' : source.bookSourceName;
    Widget nameText(String label) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 30),
      child: Center(
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: MoliType.sans(
            fontSize: 14.5,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
      ),
    );
    final Widget nameArea;
    if (sources.length < 2) {
      nameArea = nameText(labelOf(widget.source));
    } else {
      final index = sources.indexWhere((s) => s.key == widget.source.key);
      final current = index < 0 ? 0 : index;
      var controller = _switcherPage;
      if (controller == null) {
        // Start on a virtual page far from both ends so the
        // user can keep swiping either way; page % count is
        // the real source index, so the ends wrap around.
        controller = PageController(
          initialPage: sources.length * 1000 + current,
        );
        _switcherPage = controller;
        _switcherCount = sources.length;
      } else if (_switcherCount != sources.length) {
        _switcherCount = sources.length;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !controller!.hasClients) return;
          final page = controller.page?.round() ?? 0;
          var delta = (current - page % sources.length) % sources.length;
          if (delta > sources.length / 2) delta -= sources.length;
          if (delta != 0) {
            _suppressSwitcherCallback = true;
            controller.jumpToPage(page + delta);
            _suppressSwitcherCallback = false;
          }
        });
      }
      nameArea = PageView.builder(
        controller: controller,
        onPageChanged: (page) {
          if (_suppressSwitcherCallback) return;
          final picked = sources[page % sources.length];
          if (picked.key != widget.source.key) {
            widget.onSourceSelected?.call(picked);
          }
        },
        itemBuilder: (context, page) =>
            nameText(labelOf(sources[page % sources.length])),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: MoliRadius.pillBorder,
        boxShadow: MoliShadow.floating(Theme.of(context).brightness),
      ),
      child: Material(
        key: const ValueKey('source-explore-switcher'),
        color: semantic.card,
        shape: RoundedRectangleBorder(
          borderRadius: MoliRadius.pillBorder,
          side: BorderSide(color: semantic.hairline, width: 0.8),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openSourceDrawer(sources),
          child: SizedBox(
            height: 48,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(child: nameArea),
                Positioned(
                  right: 10,
                  child: IgnorePointer(
                    child: Icon(
                      Icons.expand_more_rounded,
                      size: 20,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openSourceDrawer(List<BookSource> sources) async {
    final picked = await showMoliSheet<BookSource>(
      context: context,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        final semantic = MoliSemanticColors.of(sheetContext);
        return _DrawerShell(
          title: '选择书源',
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: sources.length,
            separatorBuilder: (_, _) =>
                Divider(height: 1, color: semantic.hairline),
            itemBuilder: (context, index) {
              final source = sources[index];
              final selected = source.key == widget.source.key;
              return ListTile(
                key: ValueKey('source-explore-source-${source.key}'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                title: Text(
                  source.bookSourceName.isEmpty
                      ? '未命名书源'
                      : source.bookSourceName,
                  style: MoliType.sans(
                    fontSize: 15,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: selected ? scheme.primary : scheme.onSurface,
                  ),
                ),
                subtitle: Text(
                  source.bookSourceUrl,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: MoliType.sans(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                trailing: selected
                    ? Icon(Icons.check_rounded, color: scheme.primary)
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(source),
              );
            },
          ),
        );
      },
    );
    if (picked != null && picked.key != widget.source.key && mounted) {
      widget.onSourceSelected?.call(picked);
    }
  }

  /// The page's single category floating bar under the source
  /// pill: 切换分类 + the current path summary (every select
  /// level's value in source order, then the active category).
  /// Tapping it opens the drawer where all levels are picked;
  /// the page itself never spreads selector rows.
  Widget _categorySummaryBar() {
    if (_categories.isEmpty) return const SizedBox.shrink();
    final parts = <String>[
      for (final category in _categories)
        if (category.isSelect && category.chars.isNotEmpty)
          _selectedValues[category.title] ?? category.chars.first,
      if (_active != null) _active!.title,
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 2),
      child: _DropdownBar(
        barKey: const ValueKey('source-explore-category-bar'),
        label: '切换分类',
        value: parts.join(' · '),
        valuePadding: 76,
        onTap: _openCategorySwitchDrawer,
      ),
    );
  }

  Future<void> _openCategorySwitchDrawer() async {
    await showMoliSheet<void>(
      context: context,
      builder: (_) => _CategorySwitchDrawer(
        categories: () => _categories,
        selectedValues: () => _selectedValues,
        activeTitle: () => _active?.title,
        onSelectChannel: _selectChannel,
        onSelectCategory: _selectCategory,
      ),
    );
  }

  /// Ranked lists have no flag in the source data model; the
  /// active subcategory title or a selected channel value
  /// containing 榜 (榜单/必读榜/推荐榜…) is the signal.
  bool get _isRanking {
    if ((_active?.title ?? '').contains('榜')) return true;
    return _selectedValues.values.any((v) => v.contains('榜'));
  }

  Widget _skeleton() {
    final semantic = MoliSemanticColors.of(context);
    Widget block(double height, {double? width}) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: semantic.accentSoft.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
      ),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
      physics: const NeverScrollableScrollPhysics(),
      children: [
        for (var i = 0; i < 5; i++) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              block(78, width: 56),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    block(16, width: 150),
                    const SizedBox(height: 10),
                    block(12, width: 90),
                    const SizedBox(height: 8),
                    block(12, width: 120),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
        ],
      ],
    );
  }

  Widget _booksArea() {
    if (_loadingBooks) return _skeleton();
    if (_booksError != null && _books.isEmpty) {
      return _errorView(_booksError!, () => _loadBooks(reset: true));
    }
    if (_books.isEmpty) return _emptyView();
    final ranking = _isRanking;
    return CustomScrollView(
      key: const ValueKey('source-explore-list'),
      controller: _scroll,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
          sliver: ranking
              ? SliverList.separated(
                  itemCount: _books.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) =>
                      _rankTile(index, _books[index]),
                )
              : SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 18,
                    crossAxisSpacing: 14,
                    childAspectRatio: 0.52,
                  ),
                  itemCount: _books.length,
                  itemBuilder: (context, index) =>
                      _gridTile(index, _books[index]),
                ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(18, 0, 18, widget.bottomInset),
          sliver: SliverToBoxAdapter(child: _footer()),
        ),
      ],
    );
  }

  Widget _emptyView() {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final categories = _normalCategories;
    final canSwitch = categories.length > 1 && _active != null;
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(32, 24, 32, 80),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: semantic.accentSoft,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.menu_book_rounded,
                size: 32,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              _active == null ? '这个书源没有可浏览的分类' : '这个分类暂时没有书',
              style: MoliType.sans(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '换个频道、板块或分类看看',
              style: MoliType.sans(
                fontSize: 12.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (canSwitch) ...[
              const SizedBox(height: 18),
              FilledButton(
                key: const ValueKey('source-explore-empty-switch'),
                onPressed: () {
                  final index = categories.indexWhere(
                    (c) => c.title == _active!.title,
                  );
                  _selectCategory(categories[(index + 1) % categories.length]);
                },
                child: const Text('换个分类'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _errorView(String message, VoidCallback onRetry) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_rounded,
              size: 36,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: MoliType.sans(
                fontSize: 14,
                color: scheme.onSurfaceVariant,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 16),
            OutlinedButton(
              key: const ValueKey('source-explore-retry'),
              onPressed: onRetry,
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _footer() {
    final scheme = Theme.of(context).colorScheme;
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_booksError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          children: [
            Text(
              _booksError!,
              textAlign: TextAlign.center,
              style: MoliType.sans(fontSize: 12.5, color: scheme.error),
            ),
            TextButton(
              key: const ValueKey('source-explore-more-retry'),
              onPressed: () => _loadMore(force: true),
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: TextButton(
            key: const ValueKey('source-explore-more'),
            onPressed: () => _loadMore(force: true),
            child: const Text('加载更多'),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Center(
        child: Text(
          '已加载全部 ${_books.length} 本',
          style: MoliType.sans(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _cover(String url, {double width = 56, double height = 78}) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      width: width,
      height: height,
      color: scheme.surfaceContainerHighest,
      child: Icon(
        Icons.menu_book_rounded,
        size: 22,
        color: scheme.onSurfaceVariant,
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: url.trim().isEmpty
          ? fallback
          : Image.network(
              url.trim(),
              width: width,
              height: height,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => fallback,
            ),
    );
  }

  String _meta(SourceBookItem item) {
    return <String>[
      if (item.author.trim().isNotEmpty) item.author.trim(),
      if (item.kind.trim().isNotEmpty) item.kind.trim(),
      if (item.wordCount.trim().isNotEmpty) item.wordCount.trim(),
    ].join(' · ');
  }

  /// Ranking row: cover, title and author/meta.
  Widget _rankTile(int index, SourceBookItem item) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final meta = _meta(item);
    return Material(
      color: semantic.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: semantic.hairline, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('source-explore-book-$index'),
        onTap: () => _openBook(item),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              _cover(item.coverUrl),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title.trim().isEmpty ? '未命名' : item.title.trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: MoliType.serif(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                        height: 1.3,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: MoliType.sans(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (item.lastChapter.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        '最新：${item.lastChapter.trim()}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: MoliType.sans(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Category/tag grid cell: cover on top, title and author
  /// under it, shelf-style.
  Widget _gridTile(int index, SourceBookItem item) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      key: ValueKey('source-explore-book-$index'),
      onTap: () => _openBook(item),
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 3 / 4,
            child: LayoutBuilder(
              builder: (context, constraints) => _cover(
                item.coverUrl,
                width: constraints.maxWidth,
                height: constraints.maxHeight,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            item.title.trim().isEmpty ? '未命名' : item.title.trim(),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: MoliType.serif(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
              height: 1.3,
            ),
          ),
          if (item.author.trim().isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              item.author.trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: MoliType.sans(
                fontSize: 12,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Picks one of the enabled explore sources before entering discovery.
class SourceExplorePickerScreen extends StatelessWidget {
  const SourceExplorePickerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      key: const ValueKey('source-explore-picker'),
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '返回',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '书源发现',
                          style: MoliType.serif(
                            fontSize: 19,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                        Text(
                          '选择一个书源开始浏览',
                          style: MoliType.sans(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: BookSourceStore.instance,
                builder: (context, _) {
                  final sources = BookSourceStore.instance.exploreSources;
                  if (sources.isEmpty) {
                    return Center(
                      child: Text(
                        '还没有可用的发现书源',
                        style: MoliType.sans(
                          fontSize: 14,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    );
                  }
                  return ListView.separated(
                    padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
                    itemCount: sources.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 1,
                      color: scheme.outlineVariant.withValues(alpha: 0.4),
                    ),
                    itemBuilder: (context, index) {
                      final source = sources[index];
                      return ListTile(
                        key: ValueKey('source-explore-pick-$index'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                        title: Text(
                          source.bookSourceName,
                          style: MoliType.sans(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                        subtitle: Text(
                          source.bookSourceUrl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: MoliType.sans(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: Icon(
                          Icons.chevron_right_rounded,
                          color: scheme.onSurfaceVariant,
                        ),
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) => SourceExploreScreen(source: source),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The root Discover tab: source capsules switch one lazily loaded body.

/// Dropdown bar in the reference style: layer name in accent
/// at the left, current value centred, arrow at the right,
/// on a soft rounded block.
class _DropdownBar extends StatelessWidget {
  const _DropdownBar({
    required this.barKey,
    required this.label,
    required this.value,
    required this.onTap,
    this.valuePadding = 52,
  });

  final Key barKey;
  final String label;
  final String value;
  final VoidCallback onTap;

  /// Horizontal inset keeping the centred value clear of the
  /// label (left) and arrow (right).
  final double valuePadding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return Material(
      color: semantic.accentSoft.withValues(alpha: 0.55),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: semantic.hairline, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: barKey,
        onTap: onTap,
        child: SizedBox(
          height: 46,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned(
                left: 12,
                child: Text(
                  label,
                  maxLines: 1,
                  style: MoliType.sans(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: scheme.primary,
                  ),
                ),
              ),
              Positioned.fill(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(valuePadding, 0, 36, 0),
                  child: Center(
                    child: Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: MoliType.sans(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 8,
                child: Icon(
                  Icons.arrow_drop_down_rounded,
                  size: 22,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One selector entry inside the category drawer: a select
/// level, or the normal categories collapsed into one 分类
/// entry. [basis] is the row share (source
/// `layout_flexBasisPercent` when given, else the default
/// half row = two per row); [flex] is the in-row weight
/// (source `layout_flexGrow` when given, else proportional
/// to [basis]).
typedef _SelectorEntry = ({
  String id,
  double basis,
  int flex,
  bool wrapBefore,
  Widget bar,
  Widget grid,
});

_SelectorEntry _selectorEntry({
  required String id,
  required SourceCategory? styleSource,
  required Widget bar,
  required Widget grid,
}) {
  final rawBasis = styleSource?.flexBasisPercent;
  final basis = (rawBasis != null && rawBasis > 0)
      ? rawBasis.clamp(0.1, 1.0)
      : 0.5;
  final rawGrow = styleSource?.flexGrow;
  final flex = (rawGrow != null && rawGrow > 0)
      ? (rawGrow * 100).round().clamp(1, 10000)
      : (basis * 100).round();
  return (
    id: id,
    basis: basis,
    flex: flex,
    wrapBefore: styleSource?.wrapBefore ?? false,
    bar: bar,
    grid: grid,
  );
}

/// Category-switch drawer: every select level (in source
/// hierarchy order) plus the normal categories as dropdown
/// bars packed by source style weight, default two per row.
/// Tapping a bar expands its tag grid inside the drawer;
/// picking a tag applies it (dependent levels refresh from
/// the source) and collapses, staying in the drawer so the
/// whole path can be chosen in one visit.
class _CategorySwitchDrawer extends StatefulWidget {
  const _CategorySwitchDrawer({
    required this.categories,
    required this.selectedValues,
    required this.activeTitle,
    required this.onSelectChannel,
    required this.onSelectCategory,
  });

  final List<SourceCategory> Function() categories;
  final Map<String, String> Function() selectedValues;
  final String? Function() activeTitle;
  final Future<void> Function(SourceCategory channel, String value)
  onSelectChannel;
  final Future<void> Function(SourceCategory category) onSelectCategory;

  @override
  State<_CategorySwitchDrawer> createState() => _CategorySwitchDrawerState();
}

class _CategorySwitchDrawerState extends State<_CategorySwitchDrawer> {
  String? _expandedId;

  void _toggle(String id) =>
      setState(() => _expandedId = _expandedId == id ? null : id);

  Future<void> _pick(Future<void> Function() apply) async {
    await apply();
    if (mounted) setState(() => _expandedId = null);
  }

  @override
  Widget build(BuildContext context) {
    final categories = widget.categories();
    final selectedValues = widget.selectedValues();
    final normals = categories.where((c) => !c.isSelect).toList();
    final entries = <_SelectorEntry>[];
    var categoryEntryAdded = false;
    for (final category in categories) {
      if (category.isSelect) {
        if (category.chars.isEmpty) continue;
        final id = 'select:${category.title}';
        entries.add(
          _selectorEntry(
            id: id,
            styleSource: category,
            bar: _DropdownBar(
              barKey: ValueKey('source-explore-select-${category.title}'),
              label: category.title,
              value: selectedValues[category.title] ?? category.chars.first,
              onTap: () => _toggle(id),
            ),
            grid: _TagGrid(
              options: category.chars,
              selected: selectedValues[category.title],
              optionKey: (value) =>
                  ValueKey('source-explore-option-${category.title}-$value'),
              onPick: (value) =>
                  _pick(() => widget.onSelectChannel(category, value)),
            ),
          ),
        );
      } else if (!categoryEntryAdded) {
        categoryEntryAdded = true;
        const id = 'category';
        entries.add(
          _selectorEntry(
            id: id,
            styleSource: category,
            bar: _DropdownBar(
              barKey: const ValueKey('source-explore-cat-bar'),
              label: '分类',
              value: widget.activeTitle() ?? '',
              onTap: () => _toggle(id),
            ),
            grid: _TagGrid(
              options: normals.map((c) => c.title).toList(),
              selected: widget.activeTitle(),
              optionKey: (title) => ValueKey(
                'source-explore-cat-${normals.indexWhere((c) => c.title == title)}',
              ),
              onPick: (title) => _pick(
                () => widget.onSelectCategory(
                  normals.firstWhere((c) => c.title == title),
                ),
              ),
            ),
          ),
        );
      }
    }
    // Pack rows by basis share; a lone entry takes the full row.
    final rows = <List<_SelectorEntry>>[<_SelectorEntry>[]];
    var rowBasis = 0.0;
    for (final entry in entries) {
      if (rows.last.isNotEmpty &&
          (entry.wrapBefore || rowBasis + entry.basis > 1.001)) {
        rows.add(<_SelectorEntry>[]);
        rowBasis = 0;
      }
      rows.last.add(entry);
      rowBasis += entry.basis;
    }
    return _DrawerShell(
      title: '切换分类',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var r = 0; r < rows.length; r++) ...[
            if (r > 0) const SizedBox(height: 8),
            Row(
              children: [
                for (var i = 0; i < rows[r].length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(flex: rows[r][i].flex, child: rows[r][i].bar),
                ],
                // Keep a part-filled row at its weighted share
                // (e.g. the odd third bar stays half width),
                // unless it is the only entry.
                if (entries.length > 1 &&
                    rows[r].fold<double>(0, (sum, e) => sum + e.basis) < 0.999)
                  Expanded(
                    flex:
                        ((1 -
                                    rows[r].fold<double>(
                                      0,
                                      (sum, e) => sum + e.basis,
                                    )) *
                                100)
                            .round()
                            .clamp(1, 10000),
                    child: const SizedBox.shrink(),
                  ),
              ],
            ),
            // Expanded tag grid sits right under its bar's row.
            for (final entry in rows[r])
              if (entry.id == _expandedId) ...[
                const SizedBox(height: 12),
                entry.grid,
              ],
          ],
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const ValueKey('source-explore-category-done'),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('完成'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Drawer content shell for discover selectors: centred title
/// over a scrollable body, inside the unified showMoliSheet card.
class _DrawerShell extends StatelessWidget {
  const _DrawerShell({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            textAlign: TextAlign.center,
            style: MoliType.serif(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 16),
          Flexible(child: SingleChildScrollView(child: child)),
        ],
      ),
    );
  }
}

/// Three-column tag grid in the reference style: rounded soft
/// blocks, the selected one accent-filled. Tapping a tag picks
/// it (the caller closes the drawer and refreshes).
class _TagGrid extends StatelessWidget {
  const _TagGrid({
    required this.options,
    required this.selected,
    required this.optionKey,
    required this.onPick,
  });

  final List<String> options;
  final String? selected;
  final Key Function(String value) optionKey;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        mainAxisExtent: 52,
      ),
      itemCount: options.length,
      itemBuilder: (context, index) {
        final value = options[index];
        final isSelected = value == selected;
        return Material(
          color: isSelected
              ? scheme.primary
              : semantic.accentSoft.withValues(alpha: 0.55),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: isSelected ? scheme.primary : semantic.hairline,
              width: 0.8,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: optionKey(value),
            onTap: () => onPick(value),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: MoliType.sans(
                    fontSize: 14,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                    color: isSelected ? scheme.onPrimary : scheme.onSurface,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Top/bottom edge blur bands for the embedded discover root,
/// at the shelf's exact heights (top insets+150, bottom
/// insets+110); content melts under both, blur suspends while
/// the book list scrolls. Pushed discovery (embedded: false)
/// never shows them.
class _DiscoverBlurBands extends StatelessWidget {
  const _DiscoverBlurBands({required this.blurEnabled, this.scrolling});

  final bool blurEnabled;
  final ValueNotifier<bool>? scrolling;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final insets = MediaQuery.paddingOf(context);
    Widget band({required bool fromTop, required bool scrollingNow}) {
      return EdgeBlurBand(
        fromTop: fromTop,
        tint: scheme.surface,
        isDark: isDark,
        blurEnabled: !scrollingNow && blurEnabled,
      );
    }

    Widget positioned({required bool fromTop}) {
      final child = scrolling == null
          ? band(fromTop: fromTop, scrollingNow: false)
          : ValueListenableBuilder<bool>(
              valueListenable: scrolling!,
              builder: (context, scrollingNow, _) =>
                  band(fromTop: fromTop, scrollingNow: scrollingNow),
            );
      return Positioned(
        top: fromTop ? 0 : null,
        bottom: fromTop ? null : 0,
        left: 0,
        right: 0,
        height: fromTop ? insets.top + 150 : insets.bottom + 110,
        child: child,
      );
    }

    return Stack(
      children: [positioned(fromTop: true), positioned(fromTop: false)],
    );
  }
}

class SourceDiscoverRoot extends StatefulWidget {
  const SourceDiscoverRoot({
    super.key,
    this.embedded = true,
    this.initialSourceKey,
    this.onBack,
    this.blurEnabled = false,
  });

  final bool embedded;
  final String? initialSourceKey;

  /// Embedded-root back action (shell returns to the shelf
  /// tab); pushed discovery pops its route instead.
  final VoidCallback? onBack;

  /// Root-page blur gate from the shell (tab 1 settled, no
  /// route transition), same contract as stats/settings.
  final bool blurEnabled;

  @override
  State<SourceDiscoverRoot> createState() => _SourceDiscoverRootState();
}

class _SourceDiscoverRootState extends State<SourceDiscoverRoot> {
  String? _selectedKey;

  @override
  void initState() {
    super.initState();
    _selectedKey = widget.initialSourceKey;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: BookSourceStore.instance,
      builder: (context, _) {
        final sources = BookSourceStore.instance.exploreSources;
        if (sources.isEmpty) {
          return Scaffold(
            key: const ValueKey('source-discover-empty'),
            backgroundColor: scheme.surface,
            body: Stack(
              children: [
                SafeArea(
                  bottom: false,
                  child: Stack(
                    children: [
                      if (!widget.embedded)
                        Positioned(
                          left: 6,
                          top: 4,
                          child: IconButton(
                            tooltip: '返回',
                            onPressed: () => Navigator.of(context).pop(),
                            icon: const Icon(Icons.arrow_back_rounded),
                          ),
                        )
                      else if (widget.onBack != null)
                        Positioned(
                          left: 18,
                          // Inside SafeArea: same row as the
                          // embedded header (74 + top:4).
                          top: 74 + 4,
                          child: MoliFloatingButton(
                            key: const ValueKey('source-explore-back'),
                            tooltip: '返回',
                            icon: Icons.arrow_back_rounded,
                            onPressed: widget.onBack,
                          ),
                        ),
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(32, 24, 32, 120),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.travel_explore_rounded,
                                size: 40,
                                color: scheme.onSurfaceVariant,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                '还没有可用的发现书源',
                                style: MoliType.sans(
                                  fontSize: 14,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '在设置 → 书源管理中导入并开启书源的发现',
                                textAlign: TextAlign.center,
                                style: MoliType.sans(
                                  fontSize: 12.5,
                                  height: 1.5,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.embedded)
                  _DiscoverBlurBands(blurEnabled: widget.blurEnabled),
              ],
            ),
          );
        }
        final selected = sources.firstWhere(
          (source) => source.key == _selectedKey,
          orElse: () => sources.first,
        );
        return SourceExploreScreen(
          key: ValueKey('source-discover-body-${selected.key}'),
          source: selected,
          embedded: widget.embedded,
          switcherSources: List<BookSource>.unmodifiable(sources),
          onSourceSelected: (source) {
            if (!mounted) return;
            setState(() => _selectedKey = source.key);
          },
          onBack: widget.onBack,
          bottomInset:
              MediaQuery.paddingOf(context).bottom +
              (widget.embedded ? 112 : 28),
          blurEnabled: widget.blurEnabled,
        );
      },
    );
  }
}

/// Opens discovery as a pushed page: no explore source -> hint; otherwise one
/// unified page whose source capsules can switch between every enabled source.
Future<void> openBookSourceExplore(BuildContext context) async {
  final sources = BookSourceStore.instance.exploreSources;
  if (sources.isEmpty) {
    showMoliSnackBar(context, '还没有可用的发现书源，请先在书源管理中导入并启用', isError: true);
    return;
  }
  await Navigator.of(context).push(
    MoliPageRoute<void>(
      builder: (_) => SourceDiscoverRoot(
        embedded: false,
        initialSourceKey: sources.first.key,
      ),
    ),
  );
}
