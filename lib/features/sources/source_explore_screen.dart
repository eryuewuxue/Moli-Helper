import 'dart:async';

import 'package:flutter/material.dart';

import '../../widgets/moli_spinner.dart';

import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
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

  Future<List<SourceBookItem>> loadBooks(
    SourceCategory category,
    int page, {
    String key = '',
  });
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
  Future<List<SourceBookItem>> loadBooks(
    SourceCategory category,
    int page, {
    String key = '',
  }) => service.exploreList(source, category, page, key: key);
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

  @override
  State<SourceExploreScreen> createState() => _SourceExploreScreenState();
}

class _SourceExploreScreenState extends State<SourceExploreScreen> {
  late SourceExploreDataSource _data;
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
  bool _moreFailed = false;
  int _page = 1;
  String? _categoriesError;
  String? _booksError;
  int _generation = 0;

  /// Keyword for explore kinds whose url contains {{key}}
  /// (Legado renders a search box on the discover page then).
  final TextEditingController _keyController = TextEditingController();
  String _exploreKey = '';

  /// Source-name pager inside the switcher pill: swiping the
  /// pill left/right slides to the next/previous source.
  /// Virtual pages (index = page % count, starting far from 0)
  /// make the ends wrap around instead of stopping.
  PageController? _switcherPage;
  int _switcherCount = 0;
  bool _suppressSwitcherCallback = false;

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
    if (oldWidget.source.key != widget.source.key) {
      // Source changed without recreating this state (for example a caller
      // that does not key the screen): rebuild the data adapter and discard
      // every selection/keyword from the previous source before loading.
      if (widget.dataSource != null) {
        _data = widget.dataSource!;
      } else {
        final service =
            widget.service ??
            SourceService.instanceFor(
              context.read<LibraryController>().repository,
            );
        _data = _ServiceExploreDataSource(service, widget.source);
      }
      _resetForNewSource();
      _init();
    }
    // A persisted reorder can keep the current source while moving other
    // names around it, or move the current name to another index.
    _scheduleSwitcherPagerSync();
  }

  void _resetForNewSource() {
    _generation++;
    _exploreKey = '';
    _keyController.clear();
    _selectedValues.clear();
    _lastDefaults.clear();
    _categories = const <SourceCategory>[];
    _active = null;
    _books = const <SourceBookItem>[];
    _loadingCategories = true;
    _loadingBooks = false;
    _loadingMore = false;
    _hasMore = false;
    _moreFailed = false;
    _page = 1;
    _categoriesError = null;
    _booksError = null;
  }

  void _scheduleSwitcherPagerSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final sources = _switcherSources();
      final controller = _switcherPage;
      if (controller == null || !controller.hasClients || sources.length < 2) {
        return;
      }
      final index = sources.indexWhere((s) => s.key == widget.source.key);
      if (index < 0) return;
      final page = controller.page?.round() ?? controller.initialPage;
      var delta = (index - page % sources.length) % sources.length;
      if (delta > sources.length / 2) delta -= sources.length;
      if (delta == 0) return;
      _suppressSwitcherCallback = true;
      controller.jumpToPage(page + delta);
      _suppressSwitcherCallback = false;
    });
  }

  @override
  void dispose() {
    _generation++;
    _scroll.dispose();
    _keyController.dispose();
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
      _categories.where((c) => !c.isSelect && !c.isButton).toList();

  SourceCategory? _pickActive(List<SourceCategory> categories) {
    final previous = _active?.title;
    final normals = categories
        .where((c) => !c.isSelect && !c.isButton)
        .toList();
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
    final channels = categories
        .where((c) => c.isSelect && c.chars.isNotEmpty)
        .toList();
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
      _loadingMore = false;
      _moreFailed = false;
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
          _page = 1;
          _loadingBooks = false;
          _loadingMore = false;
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
    final previousSelected = Map<String, String>.of(_selectedValues);
    final previousDefaults = Map<String, String>.of(_lastDefaults);
    final previousCategories = _categories;
    final previousActive = _active;
    final previousBooks = _books;
    final previousPage = _page;
    final previousHasMore = _hasMore;
    final generation = ++_generation;
    setState(() {
      _selectedValues[channel.title] = value;
      _loadingBooks = true;
      _loadingMore = false;
      _moreFailed = false;
      _booksError = null;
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
        setState(() {
          _books = const <SourceBookItem>[];
          _page = 1;
          _hasMore = false;
          _loadingBooks = false;
        });
        return;
      }
      final loaded = await _loadBooks(reset: true);
      if (loaded == false && mounted) {
        // The new channel's list failed: put the previous channel, its
        // selection and its already loaded books back together, leaving the
        // error visible above the retained list.
        setState(() {
          _categories = previousCategories;
          _active = previousActive;
          _selectedValues
            ..clear()
            ..addAll(previousSelected);
          _lastDefaults
            ..clear()
            ..addAll(previousDefaults);
          _books = previousBooks;
          _page = previousPage;
          _hasMore = previousHasMore;
        });
      }
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _categories = previousCategories;
        _active = previousActive;
        _selectedValues
          ..clear()
          ..addAll(previousSelected);
        _lastDefaults
          ..clear()
          ..addAll(previousDefaults);
        _books = previousBooks;
        _page = previousPage;
        _hasMore = previousHasMore;
        _loadingBooks = false;
        _loadingMore = false;
        _booksError = _friendly(error);
      });
    }
  }

  Future<void> _selectCategory(SourceCategory category) async {
    if (_active?.title == category.title) return;
    final previous = _active;
    setState(() => _active = category);
    if (_scroll.hasClients) _scroll.jumpTo(0);
    final loaded = await _loadBooks(reset: true);
    if (loaded == false && mounted && _active?.title == category.title) {
      // Keep the old books paired with their old category on failure.
      setState(() => _active = previous);
    }
  }

  /// Returns true on success, false on a current-generation failure, and
  /// null when a newer request superseded this one.
  Future<bool?> _loadBooks({bool reset = false}) async {
    final category = _active;
    if (category == null) return null;
    final generation = ++_generation;
    if (reset) {
      setState(() {
        _loadingBooks = true;
        _loadingMore = false;
        _moreFailed = false;
        _booksError = null;
      });
    }
    try {
      final list = await _data.loadBooks(category, 1, key: _exploreKey);
      if (!mounted || generation != _generation) return null;
      setState(() {
        _books = list;
        _page = 1;
        // Legado keeps paging until a page comes back empty
        // (or repeats); page sizes vary per source, so no
        // fixed-size heuristic; a non-paged url simply
        // repeats page 1 and dedupe stops paging.
        _hasMore = list.isNotEmpty;
        _loadingBooks = false;
        _loadingMore = false;
        _moreFailed = false;
        _booksError = null;
      });
      return true;
    } catch (error) {
      if (!mounted || generation != _generation) return null;
      setState(() {
        _loadingBooks = false;
        _loadingMore = false;
        _booksError = _friendly(error);
      });
      return false;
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
      _moreFailed = false;
      _booksError = null;
    });
    try {
      final list = await _data.loadBooks(category, nextPage, key: _exploreKey);
      if (!mounted || generation != _generation) return;
      setState(() {
        final seen = _books.map((b) => b.bookUrl).toSet();
        final fresh = list.where((b) => seen.add(b.bookUrl)).toList();
        _books = <SourceBookItem>[..._books, ...fresh];
        _page = nextPage;
        _hasMore = fresh.isNotEmpty;
        _loadingMore = false;
        _moreFailed = false;
        _booksError = null;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loadingMore = false;
        _moreFailed = true;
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
    // No floating blur bands on discover (user decision): the
    // header sits at the normal page top (SafeArea + 8dp),
    // same as pushed pages like highlights / source manage,
    // embedded root and pushed page alike.
    return Scaffold(
      key: const ValueKey('source-explore-screen'),
      backgroundColor: scheme.surface,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _header(),
            if (_loadingCategories)
              Expanded(child: _skeleton())
            else if (_categoriesError != null && _categories.isEmpty)
              Expanded(child: _errorView(_categoriesError!, _init))
            else ...[
              if (_categoriesError != null)
                _categoryErrorBanner(_categoriesError!),
              _categorySummaryBar(),
              if (_active != null && _active!.url.contains('{{key}}'))
                _keySearchBar(),
              Expanded(
                child: RefreshIndicator(onRefresh: _init, child: _booksArea()),
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<BookSource> _switcherSources() {
    final stored =
        widget.switcherSources ?? BookSourceStore.instance.exploreSources;
    if (stored.any((s) => s.key == widget.source.key)) return stored;
    return <BookSource>[widget.source, ...stored];
  }

  Future<void> _openLogin(BookSource source) async {
    final done = await showSourceLoginSheet(context, source);
    // Sigma refreshes discover after login so the new session
    // applies immediately instead of asking for a reselection.
    if (done && mounted) await _init();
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
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Row(
        children: [
          MoliFloatingButton(
            key: const ValueKey('source-explore-back'),
            tooltip: '返回',
            icon: Icons.arrow_back_rounded,
            onPressed: widget.onBack ?? () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 6),
          Expanded(child: _switcherPill(sources, scheme, semantic)),
          const SizedBox(width: 6),
          // Login always shows, like source manage: many
          // sources declare login only in jsLib/loginCheckJs
          // (no loginUrl/loginUi), and gating on supportsLogin
          // hid the button entirely on device. The sheet
          // explains when a flow can't run yet.
          MoliFloatingButton(
            key: const ValueKey('source-explore-login'),
            tooltip: '登录',
            icon: Icons.login_rounded,
            onPressed: () => _openLogin(widget.source),
          ),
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
        _scheduleSwitcherPagerSync();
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

  Widget _keySearchBar() {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 2),
      child: MoliFloatingCapsule(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        // Icon + placeholder centred as one group (not pinned
        // left); typed text is centred too.
        child: Stack(
          alignment: Alignment.center,
          children: [
            TextField(
              key: const ValueKey('source-explore-key'),
              controller: _keyController,
              textAlign: TextAlign.center,
              textInputAction: TextInputAction.search,
              decoration: const InputDecoration(
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
              onSubmitted: (value) {
                _exploreKey = value.trim();
                _loadBooks(reset: true);
              },
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _keyController,
              builder: (context, value, _) {
                if (value.text.isNotEmpty) {
                  return const SizedBox.shrink();
                }
                return IgnorePointer(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.search_rounded,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '在发现中搜索',
                        key: const ValueKey('source-explore-key-hint'),
                        style: MoliType.sans(
                          fontSize: 14,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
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
        onInputChanged: (title, value) {
          setState(() => _selectedValues[title] = value);
        },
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
    if (_books.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [SizedBox(height: 420, child: _emptyView())],
      );
    }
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

  /// A pull-to-refresh may fail after the page already has content. Keep
  /// that content usable and surface the error above it instead of replacing
  /// the whole discovery page with an empty-state error.
  Widget _categoryErrorBanner(String message) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 2),
      child: Material(
        color: scheme.errorContainer.withValues(alpha: 0.55),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: scheme.error.withValues(alpha: 0.22)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
          child: Row(
            children: [
              Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: MoliType.sans(
                    fontSize: 12.5,
                    color: scheme.onErrorContainer,
                  ),
                ),
              ),
              TextButton(
                key: const ValueKey('source-explore-retry'),
                onPressed: _init,
                child: const Text('重试'),
              ),
            ],
          ),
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
            child: MoliSpinner(strokeWidth: 2),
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
              onPressed: _moreFailed ? () => _loadMore(force: true) : _init,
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

/// Moli surface for switcher controls: the same raised card and hairline
/// border as the rest of the app, in both day and night themes.
Color _switcherFill(BuildContext context) =>
    MoliSemanticColors.of(context).card;

/// Grid columns from the category count: three when the options divide
/// evenly by three, two otherwise — the layout logic of the source's
/// category switcher, rendered with Moli's own spacing and tokens.
int _switcherColumns(int count) {
  if (count <= 1) return 1;
  return count % 3 == 0 ? 3 : 2;
}

/// Selector row: label on the left, current value centred, chevron on the
/// right. Tapping expands the option grid below; the visuals are Moli's
/// card + hairline border + accent value, not the reference app's grey bar.
class _DropdownBar extends StatelessWidget {
  const _DropdownBar({
    required this.barKey,
    required this.label,
    required this.value,
    required this.onTap,
    this.valuePadding = 76,
    this.compact = false,
  });

  final Key barKey;
  final String label;
  final String value;
  final VoidCallback onTap;
  final double valuePadding;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return Material(
      color: _switcherFill(context),
      shape: RoundedRectangleBorder(
        borderRadius: MoliRadius.mediumBorder,
        side: BorderSide(color: semantic.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: barKey,
        onTap: onTap,
        child: SizedBox(
          height: MoliSpace.touchTarget,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned(
                left: compact ? MoliSpace.sm : MoliSpace.md + 2,
                top: 0,
                bottom: 0,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: valuePadding - (compact ? 12 : 24),
                  ),
                  child: Center(
                    child: Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: MoliType.sans(
                        fontSize: compact ? 11 : 11.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: compact ? 0 : 0.8,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(valuePadding, 0, 40, 0),
                  child: Center(
                    child: Text(
                      value,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: MoliType.sans(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: semantic.accent,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: MoliSpace.sm + 2,
                child: Icon(
                  Icons.keyboard_arrow_down_rounded,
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

/// Tappable row for a source explore `type: button` entry (runs the
/// entry's `action` script, e.g. 发现设置) or an option-less select.
class _ExploreActionBar extends StatelessWidget {
  const _ExploreActionBar({required this.category, required this.onTap});

  final SourceCategory category;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      key: ValueKey('source-explore-action-${category.title}'),
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, MoliSpace.touchTarget),
        padding: const EdgeInsets.symmetric(horizontal: MoliSpace.md),
      ),
      child: Text(
        category.title,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
      ),
    );
  }
}

/// Vertical up/down pager beside a selector row: steps to the previous or
/// next option (wrapping), styled with Moli's card and hairline tokens.
class _DrawerPager extends StatelessWidget {
  const _DrawerPager({
    required this.prevKey,
    required this.nextKey,
    required this.enabled,
    required this.onPrevious,
    required this.onNext,
  });

  final Key prevKey;
  final Key nextKey;
  final bool enabled;
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final color = enabled
        ? semantic.accent
        : scheme.onSurfaceVariant.withValues(alpha: 0.35);
    return Container(
      width: 32,
      height: 68,
      decoration: BoxDecoration(
        color: _switcherFill(context),
        borderRadius: MoliRadius.smallBorder,
        border: Border.all(color: semantic.hairline),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          InkWell(
            key: prevKey,
            borderRadius: MoliRadius.smallBorder,
            onTap: enabled ? onPrevious : null,
            child: SizedBox(
              width: 28,
              height: 26,
              child: Icon(
                Icons.keyboard_arrow_up_rounded,
                size: 20,
                color: color,
              ),
            ),
          ),
          InkWell(
            key: nextKey,
            borderRadius: MoliRadius.smallBorder,
            onTap: enabled ? onNext : null,
            child: SizedBox(
              width: 28,
              height: 26,
              child: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 20,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum _DrawerKind { text, select, action, category }

_DrawerKind _drawerKind(SourceCategory c) {
  if (c.type == 'text') return _DrawerKind.text;
  if (c.type == 'select' && c.chars.isNotEmpty) return _DrawerKind.select;
  if (c.isButton || c.isSelect) return _DrawerKind.action;
  return _DrawerKind.category;
}

class _FlexEntry {
  const _FlexEntry({
    required this.category,
    required this.width,
    required this.index,
  });

  final SourceCategory category;
  final double width;
  final int index;
}

/// Category-switch drawer keeping the source's layout logic and events.
/// Sources with `style` weights (layout_flexBasisPercent / layout_flexGrow /
/// layout_wrapBefore) are packed in source order with the same flex-wrap
/// rules as Legado's FlexboxLayoutManager; unstyled sources keep the grouped
/// selector/grid/action layout. Visuals always use Moli's own tokens.
class _CategorySwitchDrawer extends StatefulWidget {
  const _CategorySwitchDrawer({
    required this.categories,
    required this.selectedValues,
    required this.activeTitle,
    required this.onSelectChannel,
    required this.onSelectCategory,
    required this.onInputChanged,
  });

  final List<SourceCategory> Function() categories;
  final Map<String, String> Function() selectedValues;
  final String? Function() activeTitle;
  final Future<void> Function(SourceCategory channel, String value)
  onSelectChannel;
  final Future<void> Function(SourceCategory category) onSelectCategory;
  final ValueChanged2<String, String> onInputChanged;

  @override
  State<_CategorySwitchDrawer> createState() => _CategorySwitchDrawerState();
}

typedef ValueChanged2<A, B> = void Function(A first, B second);

class _CategorySwitchDrawerState extends State<_CategorySwitchDrawer> {
  String? _expandedId;
  bool _busy = false;

  Future<void> _apply(
    Future<void> Function() apply, {
    bool collapse = true,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await apply();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (collapse) _expandedId = null;
        });
      }
    }
  }

  void _toggle(String id) {
    if (_busy) return;
    setState(() => _expandedId = _expandedId == id ? null : id);
  }

  static double _basisFraction(SourceCategory c) {
    final basis = c.flexBasisPercent;
    if (basis != null && basis > 0) return basis.clamp(0.1, 1.0);
    switch (_drawerKind(c)) {
      case _DrawerKind.text:
        return 0.6;
      case _DrawerKind.select:
        return 0.4;
      case _DrawerKind.action:
        return (0.14 + c.title.length * 0.02).clamp(0.18, 0.32);
      case _DrawerKind.category:
        return 0.25;
    }
  }

  static List<_FlexEntry> _growRow(List<_FlexEntry> row, double width) {
    const gap = MoliSpace.md;
    final growSum = row.fold<double>(
      0,
      (sum, e) => sum + (e.category.flexGrow ?? 0),
    );
    final basisSum = row.fold<double>(0, (sum, e) => sum + e.width);
    final remaining = width - gap * (row.length - 1) - basisSum;
    if (growSum <= 0 || remaining <= 0) return row;
    return [
      for (final e in row)
        _FlexEntry(
          category: e.category,
          width: e.width + remaining * ((e.category.flexGrow ?? 0) / growSum),
          index: e.index,
        ),
    ];
  }

  static List<List<_FlexEntry>> _packRows(
    List<SourceCategory> categories,
    double width,
  ) {
    const gap = MoliSpace.md;
    var items = <_FlexEntry>[];
    var categoryIndex = 0;
    for (final c in categories) {
      final index = _drawerKind(c) == _DrawerKind.category
          ? categoryIndex++
          : 0;
      items.add(_FlexEntry(category: c, width: 0, index: index));
    }
    final rows = <List<_FlexEntry>>[];
    var row = <_FlexEntry>[];
    var used = 0.0;
    for (final item in items) {
      final basis = _basisFraction(item.category) * width;
      final need = basis + (row.isEmpty ? 0 : gap);
      final wrapBefore = item.category.wrapBefore && row.isNotEmpty;
      if (wrapBefore || (row.isNotEmpty && used + need > width + 1)) {
        rows.add(_growRow(row, width));
        row = <_FlexEntry>[];
        used = 0;
      }
      row.add(
        _FlexEntry(category: item.category, width: basis, index: item.index),
      );
      used += basis + (row.length > 1 ? gap : 0);
    }
    if (row.isNotEmpty) rows.add(_growRow(row, width));
    return rows;
  }

  Widget _buildFlexItem(
    BuildContext context,
    _FlexEntry entry,
    Map<String, String> selectedValues,
  ) {
    final category = entry.category;
    switch (_drawerKind(category)) {
      case _DrawerKind.text:
        return _DrawerTextField(
          fieldKey: ValueKey('source-explore-text-${category.title}'),
          label: category.title,
          value: selectedValues[category.title] ?? '',
          onChanged: (value) => widget.onInputChanged(category.title, value),
        );
      case _DrawerKind.select:
        final options = category.chars;
        final current =
            selectedValues[category.title] ??
            (options.contains(category.defaultValue)
                ? category.defaultValue
                : options.first);
        final idx = options.indexOf(current);
        final id = 'select:${category.title}';
        return Row(
          children: [
            Expanded(
              child: _DropdownBar(
                barKey: ValueKey('source-explore-select-${category.title}'),
                label: category.title,
                value: current,
                valuePadding: 56,
                compact: true,
                onTap: () => _toggle(id),
              ),
            ),
            if (options.length > 1 && entry.width >= 150) ...[
              const SizedBox(width: MoliSpace.xs),
              _DrawerPager(
                prevKey: ValueKey(
                  'source-explore-select-prev-${category.title}',
                ),
                nextKey: ValueKey(
                  'source-explore-select-next-${category.title}',
                ),
                enabled: !_busy,
                onPrevious: () => _apply(
                  () => widget.onSelectChannel(
                    category,
                    options[(idx - 1 + options.length) % options.length],
                  ),
                ),
                onNext: () => _apply(
                  () => widget.onSelectChannel(
                    category,
                    options[(idx + 1) % options.length],
                  ),
                ),
              ),
            ],
          ],
        );
      case _DrawerKind.action:
        return _ExploreActionBar(
          category: category,
          onTap: () => _apply(
            () => widget.onSelectChannel(category, ''),
            collapse: false,
          ),
        );
      case _DrawerKind.category:
        return _TagGridButton(
          optionKey: ValueKey('source-explore-cat-${entry.index}'),
          label: category.title,
          selected: widget.activeTitle() == category.title,
          onTap: () =>
              _apply(() => widget.onSelectCategory(category), collapse: false),
        );
    }
  }

  List<Widget> _groupedChildren(
    BuildContext context,
    List<SourceCategory> categories,
    Map<String, String> selectedValues,
  ) {
    final selects = categories
        .where((c) => c.isSelect && c.chars.isNotEmpty)
        .toList();
    final normals = categories
        .where((c) => !c.isSelect && !c.isButton)
        .toList();
    final actions = categories
        .where((c) => c.isButton || (c.isSelect && c.chars.isEmpty))
        .toList();
    final children = <Widget>[];
    for (final select in selects) {
      final options = select.chars;
      final current =
          selectedValues[select.title] ??
          (options.contains(select.defaultValue)
              ? select.defaultValue
              : options.first);
      final idx = options.indexOf(current);
      final id = 'select:${select.title}';
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: MoliSpace.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _DropdownBar(
                  barKey: ValueKey('source-explore-select-${select.title}'),
                  label: select.title,
                  value: current,
                  onTap: () => _toggle(id),
                ),
              ),
              if (options.length > 1) ...[
                const SizedBox(width: MoliSpace.sm),
                _DrawerPager(
                  prevKey: ValueKey(
                    'source-explore-select-prev-${select.title}',
                  ),
                  nextKey: ValueKey(
                    'source-explore-select-next-${select.title}',
                  ),
                  enabled: !_busy,
                  onPrevious: () => _apply(
                    () => widget.onSelectChannel(
                      select,
                      options[(idx - 1 + options.length) % options.length],
                    ),
                  ),
                  onNext: () => _apply(
                    () => widget.onSelectChannel(
                      select,
                      options[(idx + 1) % options.length],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
      if (_expandedId == id) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(bottom: MoliSpace.md + 2),
            child: _TagGrid(
              options: options,
              selected: current,
              optionKey: (value) =>
                  ValueKey('source-explore-option-${select.title}-$value'),
              onPick: (value) =>
                  _apply(() => widget.onSelectChannel(select, value)),
            ),
          ),
        );
      }
    }
    if (normals.isNotEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 2, bottom: MoliSpace.md),
          child: _TagGrid(
            options: normals.map((c) => c.title).toList(),
            selected: widget.activeTitle(),
            optionKey: (title) => ValueKey(
              'source-explore-cat-${normals.indexWhere((c) => c.title == title)}',
            ),
            onPick: (title) => _apply(
              () => widget.onSelectCategory(
                normals.firstWhere((c) => c.title == title),
              ),
              collapse: false,
            ),
          ),
        ),
      );
    }
    for (final action in actions) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: MoliSpace.sm + 2),
          child: SizedBox(
            width: double.infinity,
            child: _ExploreActionBar(
              category: action,
              onTap: () => _apply(
                () => widget.onSelectChannel(action, ''),
                collapse: false,
              ),
            ),
          ),
        ),
      );
    }
    return children;
  }

  List<Widget> _flexChildren(
    BuildContext context,
    List<SourceCategory> categories,
    Map<String, String> selectedValues,
    double maxWidth,
  ) {
    final rows = _packRows(categories, maxWidth);
    final children = <Widget>[];
    for (final row in rows) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: MoliSpace.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < row.length; i++) ...[
                if (i > 0) const SizedBox(width: MoliSpace.md),
                SizedBox(
                  width: row[i].width,
                  child: _buildFlexItem(context, row[i], selectedValues),
                ),
              ],
            ],
          ),
        ),
      );
      // Expanded select option grids appear directly under the owning row.
      for (final entry in row) {
        final select = entry.category;
        if (_drawerKind(select) != _DrawerKind.select) continue;
        final id = 'select:${select.title}';
        if (_expandedId != id) continue;
        final options = select.chars;
        final current =
            selectedValues[select.title] ??
            (options.contains(select.defaultValue)
                ? select.defaultValue
                : options.first);
        children.add(
          Padding(
            padding: const EdgeInsets.only(bottom: MoliSpace.md + 2),
            child: _TagGrid(
              options: options,
              selected: current,
              optionKey: (value) =>
                  ValueKey('source-explore-option-${select.title}-$value'),
              onPick: (value) =>
                  _apply(() => widget.onSelectChannel(select, value)),
            ),
          ),
        );
      }
    }
    return children;
  }

  @override
  Widget build(BuildContext context) {
    final categories = widget.categories();
    final selectedValues = widget.selectedValues();
    final styled = categories.any(
      (c) => c.flexGrow != null || c.flexBasisPercent != null || c.wrapBefore,
    );
    return _DrawerShell(
      title: '切换分类',
      child: LayoutBuilder(
        builder: (context, constraints) {
          final children = styled
              ? _flexChildren(
                  context,
                  categories,
                  selectedValues,
                  constraints.maxWidth,
                )
              : _groupedChildren(context, categories, selectedValues);
          children.add(const SizedBox(height: MoliSpace.sm + 2));
          children.add(
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('source-explore-category-done'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('完成'),
              ),
            ),
          );
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          );
        },
      ),
    );
  }
}

/// Text input cell for Legado `type: text` explore entries; writes its value
/// to the drawer's infoMap so action buttons can read it.
class _DrawerTextField extends StatefulWidget {
  const _DrawerTextField({
    required this.fieldKey,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final Key fieldKey;
  final String label;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  State<_DrawerTextField> createState() => _DrawerTextFieldState();
}

class _DrawerTextFieldState extends State<_DrawerTextField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.value,
  );

  @override
  void didUpdateWidget(covariant _DrawerTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) {
      _controller.value = TextEditingValue(text: widget.value);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    return Material(
      color: _switcherFill(context),
      shape: RoundedRectangleBorder(
        borderRadius: MoliRadius.mediumBorder,
        side: BorderSide(color: semantic.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        height: MoliSpace.touchTarget,
        child: TextField(
          key: widget.fieldKey,
          controller: _controller,
          maxLines: 1,
          onChanged: widget.onChanged,
          style: MoliType.sans(
            fontSize: 14,
            color: Theme.of(context).colorScheme.onSurface,
          ),
          decoration: InputDecoration(
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: MoliSpace.md,
            ),
            hintText: widget.label,
            hintStyle: MoliType.sans(
              fontSize: 13,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// Drawer content shell for discover selectors: centred serif title
/// over a scrollable body, inside the unified showMoliSheet card.
class _DrawerShell extends StatelessWidget {
  const _DrawerShell({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        MoliSpace.sheetInset,
        0,
        MoliSpace.sheetInset,
        MoliSpace.xl,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            textAlign: TextAlign.center,
            style: MoliType.serif(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: MoliSpace.lg),
          Flexible(child: SingleChildScrollView(child: child)),
        ],
      ),
    );
  }
}

/// Uniform rounded option grid used by the category switch drawer for both
/// select level options and the normal categories. Equal-width columns,
/// centred single-line labels, selected pill in Moli's soft accent.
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
    if (options.isEmpty) return const SizedBox.shrink();
    final columns = _switcherColumns(options.length);
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = MoliSpace.md;
        final width = constraints.maxWidth;
        final itemWidth = columns <= 1
            ? width
            : (width - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final value in options)
              SizedBox(
                width: itemWidth,
                child: _TagGridButton(
                  optionKey: optionKey(value),
                  label: value,
                  selected: value == selected,
                  onTap: () => onPick(value),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _TagGridButton extends StatelessWidget {
  const _TagGridButton({
    required this.optionKey,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Key optionKey;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return Material(
      color: selected ? semantic.accentSoft : _switcherFill(context),
      shape: RoundedRectangleBorder(
        borderRadius: MoliRadius.mediumBorder,
        side: BorderSide(
          color: selected ? semantic.accent : semantic.hairline,
          width: selected ? 1.2 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: optionKey,
        onTap: onTap,
        child: SizedBox(
          height: MoliSpace.touchTarget,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: MoliSpace.sm),
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: MoliType.sans(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? semantic.accent : scheme.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SourceDiscoverRoot extends StatefulWidget {
  const SourceDiscoverRoot({
    super.key,
    this.embedded = true,
    this.initialSourceKey,
    this.onBack,
  });

  final bool embedded;
  final String? initialSourceKey;

  /// Embedded-root back action (shell returns to the shelf
  /// tab); pushed discovery pops its route instead.
  final VoidCallback? onBack;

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
            body: SafeArea(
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
                      left: 12,
                      // Same row as the normal page header.
                      top: 8,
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
