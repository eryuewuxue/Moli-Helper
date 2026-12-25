import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import '../library/library_controller.dart';
import 'book_source.dart';
import 'legado_engine.dart';
import 'legado_js.dart';
import 'source_book_detail_screen.dart';
import 'source_http.dart';
import 'source_service.dart';
import 'source_store.dart';

/// Discovery data seam (1.1.0). Production reads through [SourceService];
/// widget tests can inject a deterministic fake without a repository.
abstract class SourceExploreDataSource {
  Future<List<SourceCategory>> loadCategories();

  Future<List<SourceCategory>> selectChannel(
    SourceCategory channel,
    String value,
  );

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
    String value,
  ) =>
      service.selectCategory(source, channel, value);

  @override
  Future<List<SourceBookItem>> loadBooks(
    SourceCategory category,
    int page,
  ) =>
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
  });

  final BookSource source;
  final SourceService? service;
  final SourceExploreDataSource? dataSource;

  @override
  State<SourceExploreScreen> createState() => _SourceExploreScreenState();
}

class _SourceExploreScreenState extends State<SourceExploreScreen> {
  static const int _pageSize = 20;

  late final SourceExploreDataSource _data;
  final ScrollController _scroll = ScrollController();
  final Map<String, String> _selectedValues = <String, String>{};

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
  void dispose() {
    _generation++;
    _scroll.dispose();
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

  List<SourceCategory> get _channelCategories =>
      _categories.where((c) => c.isSelect).toList();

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

  void _syncSelectedValues(List<SourceCategory> categories) {
    final channels = categories.where((c) => c.isSelect).toList();
    final keep = <String>{};
    for (final channel in channels) {
      if (channel.chars.isEmpty) continue;
      keep.add(channel.title);
      final current = _selectedValues[channel.title];
      if (current != null && channel.chars.contains(current)) continue;
      _selectedValues[channel.title] = channel.chars.contains(
        channel.defaultValue,
      )
          ? channel.defaultValue
          : channel.chars.first;
    }
    _selectedValues.removeWhere((key, _) => !keep.contains(key));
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
      final categories = await _data.selectChannel(channel, value);
      if (!mounted || generation != _generation) return;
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
            SourceBookDetailScreen(source: widget.source, item: item),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      key: const ValueKey('source-explore-screen'),
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            _header(),
            if (_loadingCategories)
              const Expanded(
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_categoriesError != null)
              Expanded(child: _errorView(_categoriesError!, _init))
            else ...[
              if (_channelCategories.isNotEmpty) _channelBar(),
              if (_normalCategories.isNotEmpty) _categoryBar(),
              Divider(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.4),
              ),
              Expanded(child: _booksArea()),
            ],
          ],
        ),
      ),
    );
  }

  Widget _header() {
    final scheme = Theme.of(context).colorScheme;
    final count = _normalCategories.length;
    return Padding(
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
                  widget.source.bookSourceName.isEmpty
                      ? '书源发现'
                      : widget.source.bookSourceName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: MoliType.sans(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant,
                    letterSpacing: 0.5,
                  ),
                ),
                if (count > 0)
                  Text(
                    '发现 · $count 个分类',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: MoliType.serif(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            key: const ValueKey('source-explore-refresh'),
            tooltip: '刷新',
            onPressed: _loadingCategories ? null : _init,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
    );
  }

  Widget _channelBar() {
    final scheme = Theme.of(context).colorScheme;
    final channels = _channelCategories;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < channels.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  channels[i].title,
                  style: MoliType.sans(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                for (final value in channels[i].chars)
                  ChoiceChip(
                    key: ValueKey(
                      'source-explore-channel-${channels[i].title}-$value',
                    ),
                    label: Text(value),
                    selected: _selectedValues[channels[i].title] == value,
                    onSelected: (_) => _selectChannel(channels[i], value),
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _categoryBar() {
    final categories = _normalCategories;
    return SizedBox(
      height: 48,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        itemCount: categories.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final category = categories[index];
          return Center(
            child: ChoiceChip(
              key: ValueKey('source-explore-cat-$index'),
              label: Text(category.title),
              selected: _active?.title == category.title,
              onSelected: (_) => _selectCategory(category),
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
            ),
          );
        },
      ),
    );
  }

  Widget _booksArea() {
    final scheme = Theme.of(context).colorScheme;
    if (_loadingBooks) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_booksError != null && _books.isEmpty) {
      return _errorView(_booksError!, () => _loadBooks(reset: true));
    }
    if (_books.isEmpty) {
      return Center(
        child: Text(
          _active == null ? '这个书源没有可浏览的分类' : '这个分类暂时没有书',
          style: MoliType.sans(
            fontSize: 14,
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return ListView.separated(
      key: const ValueKey('source-explore-list'),
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 32),
      itemCount: _books.length + 1,
      separatorBuilder: (_, _) => Divider(
        height: 1,
        color: scheme.outlineVariant.withValues(alpha: 0.35),
      ),
      itemBuilder: (context, index) {
        if (index == _books.length) return _footer();
        return _bookTile(index, _books[index]);
      },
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
              style: MoliType.sans(
                fontSize: 12.5,
                color: scheme.error,
              ),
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
          style: MoliType.sans(
            fontSize: 12,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _cover(String url) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      width: 56,
      height: 78,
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
              width: 56,
              height: 78,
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

  Widget _bookTile(int index, SourceBookItem item) {
    final scheme = Theme.of(context).colorScheme;
    final meta = _meta(item);
    return InkWell(
      key: ValueKey('source-explore-book-$index'),
      onTap: () => _openBook(item),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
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
                      fontSize: 17,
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
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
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

/// Opens discovery: no explore source -> hint; one -> straight in; many -> pick.
Future<void> openBookSourceExplore(BuildContext context) async {
  final sources = BookSourceStore.instance.exploreSources;
  if (sources.isEmpty) {
    showMoliSnackBar(
      context,
      '还没有可用的发现书源，请先在书源管理中导入并启用',
      isError: true,
    );
    return;
  }
  await Navigator.of(context).push(
    MoliPageRoute<void>(
      builder: (_) => sources.length == 1
          ? SourceExploreScreen(source: sources.first)
          : const SourceExplorePickerScreen(),
    ),
  );
}