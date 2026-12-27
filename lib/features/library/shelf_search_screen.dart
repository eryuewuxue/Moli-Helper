import 'package:flutter/material.dart';

import '../../widgets/moli_spinner.dart';

import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import '../reader/reader_screen.dart';
import '../sources/aggregate_search.dart';
import '../sources/book_source.dart';
import '../sources/legado_engine.dart';
import '../sources/source_service.dart';
import '../sources/source_store.dart';
import 'book_detail_screen.dart';
import 'library_controller.dart';
import 'search_history.dart';

/// A standalone search page. It searches the local shelf and (by default) all
/// enabled book sources. Every scope is checked on first open; tapping a
/// scope chip toggles it, long-pressing a source chip searches only it.
class ShelfSearchScreen extends StatefulWidget {
  const ShelfSearchScreen({super.key, this.onlySource, this.searchLoader});

  /// When set, this page is the source's own search: scope is fixed to it.
  final BookSource? onlySource;

  /// Optional seam replacing [SourceService.search] (page 1 = first page),
  /// so infinite-scroll paging can be driven without real sources.
  final Future<List<SourceBookItem>> Function(
    BookSource source,
    String keyword,
    int page,
  )?
  searchLoader;

  @override
  State<ShelfSearchScreen> createState() => _ShelfSearchScreenState();
}

class _ShelfSearchScreenState extends State<ShelfSearchScreen> {
  final _queryController = TextEditingController();
  final _focusNode = FocusNode();
  String _query = '';
  String _submittedQuery = '';

  bool _scopeInitialized = false;
  bool _searchShelf = true;
  final Set<String> _selectedSourceKeys = <String>{};
  final Set<String> _seenSourceKeys = <String>{};

  int _generation = 0;
  bool _onlineLoading = false;
  final Map<String, List<SourceBookItem>> _onlineResults =
      <String, List<SourceBookItem>>{};
  final Map<String, String> _onlineErrors = <String, String>{};
  // Per-source pagination for the online results: last loaded page, whether
  // the source can yield more, dedupe keys already shown, and in-flight
  // load-more state (same paging semantics as the 发现页 list).
  final Map<String, int> _onlinePages = <String, int>{};
  final Map<String, bool> _onlineHasMore = <String, bool>{};
  final Map<String, Set<String>> _onlineSeen = <String, Set<String>>{};
  final Set<String> _loadingMoreSources = <String>{};

  /// 各源结果到达顺序（聚合搜索：谁快谁先出，weight 不参与）。
  final List<String> _onlineOrder = <String>[];
  final Map<String, String> _moreErrors = <String, String>{};

  static String _bookKey(SourceBookItem item) =>
      '${item.bookUrl}\n${item.title}\n${item.author}';

  @override
  void initState() {
    super.initState();
    if (widget.onlySource != null) {
      _searchShelf = false;
      _selectedSourceKeys.add(widget.onlySource!.key);
      _seenSourceKeys.add(widget.onlySource!.key);
      _scopeInitialized = true;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _generation++;
    _queryController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  /// Newly imported sources default to selected, matching the initial
  /// "search everything" state of the page.
  void _syncScopeSeen(List<BookSource> sources) {
    if (widget.onlySource != null) return;
    for (final source in sources) {
      if (_seenSourceKeys.add(source.key)) {
        _selectedSourceKeys.add(source.key);
      }
    }
  }

  void _submit(String raw) {
    final term = raw.trim();
    if (term.isEmpty) return;
    SearchHistoryStore.instance.add(term);
    setState(() {
      _query = term;
      _submittedQuery = term;
    });
    _runOnlineSearch(term);
  }

  void _clearOnline() {
    _generation++;
    _onlineLoading = false;
    _onlineResults.clear();
    _onlineErrors.clear();
    _resetOnlinePaging();
  }

  void _resetOnlinePaging() {
    _onlineOrder.clear();
    _onlinePages.clear();
    _onlineHasMore.clear();
    _onlineSeen.clear();
    _loadingMoreSources.clear();
    _moreErrors.clear();
  }

  String _friendlyError(Object error) {
    if (error.toString().startsWith('TimeoutException')) {
      return '搜索超时（聚合等待超过 60 秒，该书源响应太慢）';
    }
    final message = error.toString();
    for (final prefix in const [
      'SourceHttpException: ',
      'SourceRuleException: ',
      'LegadoJsException: ',
      'FormatException: ',
    ]) {
      if (message.startsWith(prefix)) {
        return message.substring(prefix.length).trim();
      }
    }
    return '搜索失败，请稍后重试';
  }

  Future<void> _runOnlineSearch(String term) async {
    final library = context.read<LibraryController>();
    final single = widget.onlySource;
    final sources = single != null
        ? <BookSource>[single]
        : BookSourceStore.instance.searchableSources
              .where((s) => _selectedSourceKeys.contains(s.key))
              .toList(growable: false);
    final generation = ++_generation;
    if (sources.isEmpty) {
      setState(() {
        _onlineLoading = false;
        _onlineResults.clear();
        _onlineErrors.clear();
        _resetOnlinePaging();
      });
      return;
    }
    setState(() {
      _onlineLoading = true;
      _onlineResults.clear();
      _onlineErrors.clear();
      _resetOnlinePaging();
    });
    final service = SourceService.instanceFor(library.repository);
    // 聚合搜索：并发上限 + 单源等待上限，结果按到达顺序流式
    // 进入合并列表（谁快谁先出，weight 不参与排序/去重）。
    await runAggregateSearch(
      sources: sources,
      load: (source) {
        final loader = widget.searchLoader;
        return loader != null
            ? loader(source, term, 1)
            : service.search(source, term, page: 1);
      },
      onOutcome: (outcome) {
        if (!mounted || generation != _generation) return;
        setState(() {
          _onlineOrder.add(outcome.source.key);
          if (outcome.ok) {
            _onlineResults[outcome.source.key] = outcome.items;
            _onlineSeen[outcome.source.key] = <String>{
              for (final item in outcome.items) _bookKey(item),
            };
            _onlinePages[outcome.source.key] = 1;
            // Legado keeps paging until a page comes back empty or
            // repeats: page sizes vary per source, so a non-empty
            // page means "maybe more".
            _onlineHasMore[outcome.source.key] = outcome.items.isNotEmpty;
          } else {
            _onlineErrors[outcome.source.key] = _friendlyError(outcome.error!);
          }
        });
      },
    );
    if (!mounted || generation != _generation) return;
    setState(() => _onlineLoading = false);
  }

  void _onResultsScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return;
    if (notification.metrics.maxScrollExtent <= 0) return;
    if (notification.metrics.pixels >=
        notification.metrics.maxScrollExtent - 280) {
      _loadMoreOnline();
    }
  }

  /// Loads the next result page for every selected source that still has
  /// more, appending fresh items (deduped) to that source's visible list.
  Future<void> _loadMoreOnline({String? onlySourceKey}) async {
    if (_onlineLoading) return;
    final term = _submittedQuery;
    if (term.isEmpty || _query != term) return;
    final single = widget.onlySource;
    final sources = single != null
        ? <BookSource>[single]
        : BookSourceStore.instance.searchableSources
              .where((s) => _selectedSourceKeys.contains(s.key))
              .toList(growable: false);
    final candidates = sources
        .where(
          (s) =>
              (onlySourceKey == null || s.key == onlySourceKey) &&
              (_onlineHasMore[s.key] ?? false) &&
              !_loadingMoreSources.contains(s.key),
        )
        .toList(growable: false);
    if (candidates.isEmpty) return;
    final generation = _generation;
    final library = context.read<LibraryController>();
    final service = SourceService.instanceFor(library.repository);
    setState(() {
      for (final source in candidates) {
        _loadingMoreSources.add(source.key);
        _moreErrors.remove(source.key);
      }
    });
    final outcomes = await runAggregateSearch(
      sources: candidates,
      load: (source) {
        final nextPage = (_onlinePages[source.key] ?? 1) + 1;
        final loader = widget.searchLoader;
        return loader != null
            ? loader(source, term, nextPage)
            : service.search(source, term, page: nextPage);
      },
    );
    if (!mounted || generation != _generation) return;
    setState(() {
      for (final outcome in outcomes) {
        final source = outcome.source;
        _loadingMoreSources.remove(source.key);
        if (!outcome.ok) {
          _moreErrors[source.key] = _friendlyError(outcome.error!);
          continue;
        }
        final nextPage = (_onlinePages[source.key] ?? 1) + 1;
        final seen = _onlineSeen.putIfAbsent(source.key, () => <String>{});
        final fresh = <SourceBookItem>[];
        for (final item in outcome.items) {
          if (!seen.add(_bookKey(item))) continue;
          // 跨源同书由合并列表去重（保留先到源），这里保留原始
          // 条目以便统计来源数。
          fresh.add(item);
        }
        _onlineResults[source.key] = <SourceBookItem>[
          ...?_onlineResults[source.key],
          ...fresh,
        ];
        _onlinePages[source.key] = nextPage;
        _onlineHasMore[source.key] = fresh.isNotEmpty;
        _moreErrors.remove(source.key);
      }
    });
  }

  Future<void> _removeHistoryTerm(BuildContext context, String term) async {
    showMoliSnackBar(context, '已删除「$term」');
    await SearchHistoryStore.instance.remove(term);
  }

  void _open(BookShelfItem item, LibraryController controller) {
    SearchHistoryStore.instance.add(_queryController.text);
    Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) =>
            ReaderScreen(book: item.book, repository: controller.repository),
      ),
    );
  }

  void _openSourceBook(
    BookSource source,
    SourceBookItem item,
    LibraryController controller,
  ) {
    Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => BookDetailScreen.online(source: source, item: item),
      ),
    );
  }

  Widget _history(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: SearchHistoryStore.instance,
      builder: (context, _) {
        final terms = SearchHistoryStore.instance.terms;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '历史搜索',
                  style: MoliType.sans(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const Spacer(),
                if (terms.isNotEmpty)
                  TextButton(
                    key: const ValueKey('shelf-search-clear-all'),
                    onPressed: () => SearchHistoryStore.instance.clear(),
                    child: const Text('清空全部'),
                  ),
              ],
            ),
            if (terms.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(
                  '还没有搜索记录',
                  style: MoliType.sans(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final term in terms)
                    InkWell(
                      key: ValueKey('shelf-search-history-$term'),
                      borderRadius: BorderRadius.circular(999),
                      onTap: () {
                        _queryController.text = term;
                        _queryController.selection = TextSelection.collapsed(
                          offset: term.length,
                        );
                        _submit(term);
                      },
                      onLongPress: () => _removeHistoryTerm(context, term),
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 230),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest.withValues(
                            alpha: 0.72,
                          ),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          term,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: MoliType.sans(
                            fontSize: 13.5,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _scopeChip({
    required String keyName,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
    String? tooltip,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final accent = MoliSemanticColors.of(context).accent;
    final chip = FilterChip(
      key: ValueKey(keyName),
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      selected: selected,
      onSelected: (_) => onTap(),
      showCheckmark: true,
      checkmarkColor: accent,
      selectedColor: MoliSemanticColors.of(context).accentSoft,
      labelStyle: MoliType.sans(
        fontSize: 13,
        color: selected ? accent : scheme.onSurfaceVariant,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    Widget child = onLongPress == null
        ? chip
        : GestureDetector(onLongPress: onLongPress, child: chip);
    if (tooltip != null) child = Tooltip(message: tooltip, child: child);
    return Padding(padding: const EdgeInsets.only(right: 8), child: child);
  }

  String _scopeSummary(List<BookSource> sources) {
    final single = widget.onlySource;
    if (single != null) {
      return single.bookSourceName.trim().isEmpty
          ? '当前书源'
          : single.bookSourceName.trim();
    }
    final selected = sources
        .where((source) => _selectedSourceKeys.contains(source.key))
        .toList(growable: false);
    if (selected.length == sources.length &&
        _searchShelf &&
        (sources.isNotEmpty || _searchShelf)) {
      return sources.isEmpty && !_searchShelf ? '选择范围' : '全部范围';
    }
    if (!_searchShelf && selected.isEmpty) return '选择范围';
    if (!_searchShelf && selected.length == 1) {
      final name = selected.single.bookSourceName.trim();
      return name.isEmpty ? '当前书源' : name;
    }
    final count = selected.length + (_searchShelf ? 1 : 0);
    return count == 1
        ? (_searchShelf ? '书架' : selected.single.bookSourceName)
        : '$count 个范围';
  }

  Widget _scopeButton(List<BookSource> sources) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final label = _scopeSummary(sources);
    return Material(
      color: semantic.accentSoft,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('shelf-search-scope-button'),
        onTap: () => _openScopeSheet(sources),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, maxWidth: 116),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.tune_rounded, size: 17, color: semantic.accent),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: MoliType.sans(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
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

  Future<void> _openScopeSheet(List<BookSource> sources) async {
    final scheme = Theme.of(context).colorScheme;
    await showMoliSheet<void>(
      context: context,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            void change(VoidCallback update) {
              if (!mounted) return;
              setState(update);
              setSheetState(() {});
            }

            final allSelected =
                _searchShelf &&
                sources.every((s) => _selectedSourceKeys.contains(s.key));
            return SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '搜索范围',
                      style: MoliType.serif(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      widget.onlySource != null
                          ? '这本书源内的单独搜索。'
                          : '选择要搜索的书架或书源，可多选。',
                      style: MoliType.sans(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (widget.onlySource == null)
                          _scopeChip(
                            keyName: 'shelf-search-scope-all',
                            label: '全选',
                            selected: allSelected,
                            tooltip: '书架 + 全部书源',
                            onTap: () => change(() {
                              _searchShelf = true;
                              _selectedSourceKeys.addAll(
                                sources.map((s) => s.key),
                              );
                            }),
                          ),
                        if (widget.onlySource == null)
                          _scopeChip(
                            keyName: 'shelf-search-scope-shelf',
                            label: '书架',
                            selected: _searchShelf,
                            tooltip: '搜索本机书架',
                            onTap: () =>
                                change(() => _searchShelf = !_searchShelf),
                          ),
                        for (final source
                            in widget.onlySource != null
                                ? <BookSource>[widget.onlySource!]
                                : sources)
                          _scopeChip(
                            keyName: 'shelf-search-scope-source-${source.key}',
                            label: source.bookSourceName.isEmpty
                                ? '未命名书源'
                                : source.bookSourceName,
                            selected: _selectedSourceKeys.contains(source.key),
                            tooltip: widget.onlySource != null
                                ? '当前书源'
                                : '点击切换；长按仅搜这个书源',
                            onTap: widget.onlySource != null
                                ? () {}
                                : () => change(() {
                                    if (_selectedSourceKeys.contains(
                                      source.key,
                                    )) {
                                      _selectedSourceKeys.remove(source.key);
                                    } else {
                                      _selectedSourceKeys.add(source.key);
                                    }
                                  }),
                            onLongPress: widget.onlySource != null
                                ? null
                                : () => change(() {
                                    _searchShelf = false;
                                    _selectedSourceKeys
                                      ..clear()
                                      ..add(source.key);
                                  }),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _sectionHeader(String title, String trailing) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 10),
      child: Row(
        children: [
          Text(
            title,
            style: MoliType.serif(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            trailing,
            style: MoliType.sans(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _shelfTile(BookShelfItem item, LibraryController controller) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: scheme.surfaceContainerLow.withValues(alpha: 0.88),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => _open(item, controller),
          child: Padding(
            padding: const EdgeInsets.all(11),
            child: Row(
              children: [
                SizedBox(
                  width: 42,
                  height: 58,
                  child: BookCover(
                    title: item.book.title,
                    author: item.book.author,
                    seed: item.book.id,
                    imageBytes: controller.coverFor(item),
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.book.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: MoliType.serif(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        '${item.book.author} · ${(item.fraction * 100).round()}%',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: MoliType.sans(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _sourceCover(SourceBookItem item) {
    final scheme = Theme.of(context).colorScheme;
    if (item.coverUrl.trim().isEmpty) {
      return _coverFallback(scheme);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Image.network(
        item.coverUrl,
        width: 42,
        height: 58,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _coverFallback(scheme),
      ),
    );
  }

  Widget _coverFallback(ColorScheme scheme) {
    return Container(
      width: 42,
      height: 58,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Icon(
        Icons.menu_book_rounded,
        size: 20,
        color: scheme.onSurfaceVariant,
      ),
    );
  }

  Widget _sourceTile(
    BookSource source,
    SourceBookItem item,
    LibraryController controller, {
    int sourceCount = 1,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final meta = [
      if (item.author.trim().isNotEmpty) item.author.trim(),
      if (item.kind.trim().isNotEmpty) item.kind.trim(),
      if (item.wordCount.trim().isNotEmpty) item.wordCount.trim(),
      source.bookSourceName.isEmpty ? '书源' : source.bookSourceName,
      if (sourceCount > 1) '$sourceCount 个来源',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: scheme.surfaceContainerLow.withValues(alpha: 0.88),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => _openSourceBook(source, item, controller),
          child: Padding(
            padding: const EdgeInsets.all(11),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _sourceCover(item),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: MoliType.serif(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      if (meta.isNotEmpty) ...[
                        const SizedBox(height: 4),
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
                      if (item.intro.trim().isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          item.intro.trim(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: MoliType.sans(
                            fontSize: 12.5,
                            height: 1.45,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 合并列表尾部：任一源还有下一页就给一个「加载更多」
  /// （滚动到底也会自动加载）；单源加载失败逐个写明并可重试。
  Widget _mergedMoreFooter(List<BookSource> sources) {
    final scheme = Theme.of(context).colorScheme;
    final children = <Widget>[];
    for (final source in sources) {
      final error = _moreErrors[source.key];
      if (error == null) continue;
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              Text(
                '${source.bookSourceName.isEmpty ? '书源' : source.bookSourceName}：$error',
                textAlign: TextAlign.center,
                style: MoliType.sans(fontSize: 12.5, color: scheme.error),
              ),
              TextButton(
                key: ValueKey('shelf-search-more-retry-${source.key}'),
                onPressed: () => _loadMoreOnline(onlySourceKey: source.key),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (_loadingMoreSources.isNotEmpty) {
      children.add(
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 14),
          child: Center(
            child: SizedBox(
              width: 16,
              height: 16,
              child: MoliSpinner(strokeWidth: 2),
            ),
          ),
        ),
      );
    } else if (sources.any((s) => _onlineHasMore[s.key] ?? false)) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Center(
            child: TextButton(
              key: const ValueKey('shelf-search-more-all'),
              onPressed: () => _loadMoreOnline(),
              child: const Text('加载更多'),
            ),
          ),
        ),
      );
    }
    if (children.isEmpty) return const SizedBox.shrink();
    return Column(children: children);
  }

  Widget _results(BuildContext context, LibraryController controller) {
    final scheme = Theme.of(context).colorScheme;
    final q = _query.toLowerCase();
    final single = widget.onlySource;
    final sources = single != null
        ? <BookSource>[single]
        : BookSourceStore.instance.searchableSources
              .where((s) => _selectedSourceKeys.contains(s.key))
              .toList(growable: false);
    final sourceByKey = <String, BookSource>{for (final s in sources) s.key: s};
    // 单一合并列表：按到达顺序喂入合并器，匹配度分档排序、
    // 同档先到靠前、同书去重保留先到源并计来源数。
    final merged = mergeAggregateResults(<AggregateSourceOutcome>[
      for (final key in _onlineOrder)
        if (sourceByKey[key] != null && _onlineResults[key] != null)
          AggregateSourceOutcome(
            source: sourceByKey[key]!,
            items: _onlineResults[key]!,
          ),
    ], _submittedQuery);
    final shelfMatches = _searchShelf
        ? controller.allItems
              .where(
                (item) =>
                    item.book.title.toLowerCase().contains(q) ||
                    item.book.author.toLowerCase().contains(q),
              )
              .toList()
        : <BookShelfItem>[];
    final onlineShown = sources.isNotEmpty && _submittedQuery == _query;
    final onlineCount = onlineShown ? merged.length : 0;
    final hasAny = shelfMatches.isNotEmpty || onlineCount > 0;
    if (!hasAny && !_onlineLoading && !onlineShown) {
      return Padding(
        padding: const EdgeInsets.only(top: 64),
        child: Center(
          child: Text(
            '没有找到「$_query」',
            style: MoliType.sans(fontSize: 15, color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    final children = <Widget>[];
    if (shelfMatches.isNotEmpty) {
      children.add(_sectionHeader('书架', '${shelfMatches.length} 本'));
      for (final item in shelfMatches) {
        children.add(_shelfTile(item, controller));
      }
    }
    if (onlineShown) {
      if (_onlineLoading) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Row(
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: MoliSpinner(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Text(
                  '正在搜索书源…',
                  style: MoliType.sans(
                    fontSize: 13,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        );
      }
      if (merged.isNotEmpty) {
        children.add(_sectionHeader('在线', '${merged.length} 本 · 最佳匹配'));
        for (final entry in merged) {
          children.add(
            _sourceTile(
              entry.source,
              entry.item,
              controller,
              sourceCount: entry.sourceCount,
            ),
          );
        }
      }
      // 失败源逐个写明原因（错误码/超时时长），不静默。
      for (final key in _onlineOrder) {
        final error = _onlineErrors[key];
        final source = sourceByKey[key];
        if (error == null || source == null) continue;
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 8),
            child: Text(
              '${source.bookSourceName.isEmpty ? '书源' : source.bookSourceName}：$error',
              style: MoliType.sans(fontSize: 13, color: scheme.error),
            ),
          ),
        );
      }
      if (!_onlineLoading && merged.isNotEmpty) {
        children.add(_mergedMoreFooter(sources));
      }
    }
    if (children.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 64),
        child: Center(
          child: Text(
            '没有找到「$_query」',
            style: MoliType.sans(fontSize: 15, color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        _onResultsScroll(notification);
        return false;
      },
      child: ListView(
        key: const ValueKey('shelf-search-results'),
        padding: const EdgeInsets.only(top: 14, bottom: 32),
        children: children,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<LibraryController>();
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconButton(
                    tooltip: '返回',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _queryController,
                      focusNode: _focusNode,
                      textInputAction: TextInputAction.search,
                      onSubmitted: _submit,
                      onChanged: (value) {
                        final q = value.trim();
                        setState(() => _query = q);
                        if (q.isEmpty) {
                          _clearOnline();
                          setState(() => _submittedQuery = '');
                        }
                      },
                      decoration: InputDecoration(
                        hintText: '搜索书名或作者',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _query.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清除',
                                onPressed: () {
                                  _queryController.clear();
                                  _clearOnline();
                                  setState(() {
                                    _query = '';
                                    _submittedQuery = '';
                                  });
                                },
                                icon: const Icon(Icons.close_rounded),
                              ),
                        filled: true,
                        fillColor: scheme.surfaceContainerHighest.withValues(
                          alpha: 0.66,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ListenableBuilder(
                    listenable: BookSourceStore.instance,
                    builder: (context, _) {
                      final sources = widget.onlySource != null
                          ? <BookSource>[widget.onlySource!]
                          : BookSourceStore.instance.searchableSources;
                      if (!_scopeInitialized && sources.isNotEmpty) {
                        _scopeInitialized = true;
                      }
                      _syncScopeSeen(sources);
                      return _scopeButton(sources);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Expanded(
                child: _query.isEmpty
                    ? _history(context)
                    : _results(context, controller),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
