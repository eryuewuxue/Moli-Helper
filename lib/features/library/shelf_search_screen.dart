import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_aggregate.dart';
import '../extensions/extension_screens.dart';
import '../reader/reader_screen.dart';
import 'library_controller.dart';
import 'search_history.dart';

/// 首页搜索：本地书架即时匹配 + 提交后跨扩展聚合搜索
/// （谁快谁先出、最佳匹配合并列表），两段同页显示。
class ShelfSearchScreen extends StatefulWidget {
  const ShelfSearchScreen({super.key});

  @override
  State<ShelfSearchScreen> createState() => _ShelfSearchScreenState();
}

class _ShelfSearchScreenState extends State<ShelfSearchScreen> {
  final _queryController = TextEditingController();
  final _focusNode = FocusNode();
  final _scrollController = ScrollController();
  String _query = '';
  List<AggregateEntry> _extEntries = const [];
  final List<String> _extErrors = [];
  bool _extSearching = false;
  int _extPending = 0;
  String _extKey = '';
  int _extPage = 1;
  bool _extHasMore = false;
  AggregateMerger? _merger;
  int _runId = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _queryController.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _submit(String raw) {
    final term = raw.trim();
    if (term.isEmpty) return;
    SearchHistoryStore.instance.add(term);
    setState(() => _query = term);
    _searchExtensions(reset: true);
  }

  Future<void> _searchExtensions({required bool reset}) async {
    if (reset) {
      _extKey = _query;
      _extPage = 1;
      _merger = AggregateMerger(_extKey);
      _extErrors.clear();
      _extEntries = const [];
    }
    if (_extKey.isEmpty) return;
    final run = ++_runId;
    final before = _merger!.length;
    setState(() {
      _extSearching = true;
      _extHasMore = true;
    });
    await extensionStoreOf(context).aggregateSearch(
      _extKey,
      _extPage,
      merger: _merger,
      onUpdate: (entries, pending) {
        if (!mounted || run != _runId) return;
        setState(() {
          _extEntries = entries;
          _extPending = pending;
        });
      },
      onError: (name, error) {
        if (!mounted || run != _runId) return;
        setState(() => _extErrors.add('$name：$error'));
      },
    );
    if (!mounted || run != _runId) return;
    setState(() {
      _extSearching = false;
      _extPending = 0;
      _extHasMore = _merger!.length > before;
    });
  }

  bool _onScrollNotification(ScrollNotification n) {
    if (_extSearching || !_extHasMore || _extEntries.isEmpty) return false;
    if (n.metrics.pixels >= n.metrics.maxScrollExtent - 320) {
      _extPage++;
      _searchExtensions(reset: false);
    }
    return false;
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

  Widget _results(BuildContext context, LibraryController controller) {
    final scheme = Theme.of(context).colorScheme;
    final q = _query.toLowerCase();
    final shelfMatches = controller.allItems
        .where(
          (item) =>
              item.book.title.toLowerCase().contains(q) ||
              item.book.author.toLowerCase().contains(q),
        )
        .toList();
    final searchedExtensions = _extKey == _query && _extKey.isNotEmpty;
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: ListView(
        key: const ValueKey('shelf-search-results'),
        padding: const EdgeInsets.only(top: 14, bottom: 32),
        children: [
          _sectionHeader('书架', '${shelfMatches.length} 本'),
          if (shelfMatches.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                '书架里没有「$_query」',
                style: MoliType.sans(
                  fontSize: 14,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            )
          else
            for (final item in shelfMatches) _shelfTile(item, controller),
          const SizedBox(height: 12),
          _sectionHeader(
            '扩展',
            _extSearching
                ? '聚合搜索中…还剩 $_extPending 个'
                : '${_extEntries.length} 本',
          ),
          if (!searchedExtensions)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: FilledButton.tonal(
                onPressed: () => _submit(_query),
                child: Text('在扩展中聚合搜索「$_query」'),
              ),
            )
          else if (_extSearching && _extEntries.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_extEntries.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                '扩展里没有找到「$_query」',
                style: MoliType.sans(
                  fontSize: 14,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            )
          else
            for (final entry in _extEntries)
              AggregateEntryTile(
                entry: entry,
                onTapSource: (source) => Navigator.of(context).push(
                  MoliPageRoute<void>(
                    builder: (_) => ExtensionDetailPage(
                      extension: source.extension,
                      item: source.item,
                    ),
                  ),
                ),
              ),
          if (searchedExtensions && _extEntries.isNotEmpty)
            AutoLoadFooter(loading: _extSearching, hasMore: _extHasMore),
          for (final e in _extErrors)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                e,
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
            ),
        ],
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
                      onChanged: (value) =>
                          setState(() => _query = value.trim()),
                      decoration: InputDecoration(
                        hintText: '搜索书名或作者',
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: _query.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清除',
                                onPressed: () {
                                  _queryController.clear();
                                  setState(() => _query = '');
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
