import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_aggregate.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_screens.dart';
import '../reader/reader_screen.dart';
import 'library_controller.dart';
import 'search_history.dart';

/// 搜索范围：全部（书架+扩展聚合，默认）/ 书架（只本地）/
/// 单个已启用扩展（只搜该源）。
enum _ScopeKind { all, shelf, extension }

class _SearchScope {
  const _SearchScope.all() : kind = _ScopeKind.all, extension = null;
  const _SearchScope.shelf() : kind = _ScopeKind.shelf, extension = null;
  const _SearchScope.of(InstalledExtension ext)
    : kind = _ScopeKind.extension,
      extension = ext;

  final _ScopeKind kind;
  final InstalledExtension? extension;

  String get label => switch (kind) {
    _ScopeKind.all => '全部',
    _ScopeKind.shelf => '书架',
    _ScopeKind.extension => extension!.config.name,
  };

  bool sameAs(_SearchScope other) =>
      kind == other.kind && extension?.config.id == other.extension?.config.id;
}

/// 首页搜索：本地书架即时匹配 + 提交后跨扩展聚合搜索
/// （谁快谁先出、最佳匹配合并列表），两段同页显示。
/// 右侧范围按钮可切到只搜书架或只搜单个扩展。
/// 历史搜索长按进入多选删除，普通点击仍直接搜索。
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
  _SearchScope _scope = const _SearchScope.all();
  List<AggregateEntry> _extEntries = const [];
  final List<String> _extErrors = [];
  bool _extSearching = false;
  int _extPending = 0;
  String _extKey = '';
  int _extPage = 1;
  bool _extHasMore = false;
  AggregateMerger? _merger;
  int _runId = 0;

  /// 历史多选删除态：长按进入（该条默认选中），点选切换。
  bool _historySelecting = false;
  final Set<String> _selectedHistory = {};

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

  void _exitHistorySelection() {
    _historySelecting = false;
    _selectedHistory.clear();
  }

  void _submit(String raw) {
    final term = raw.trim();
    if (term.isEmpty) return;
    SearchHistoryStore.instance.add(term);
    setState(() {
      _query = term;
      _exitHistorySelection();
    });
    if (_scope.kind != _ScopeKind.shelf) {
      _searchExtensions(reset: true);
    }
  }

  /// 全部范围走聚合；单扩展范围只调该源 search 并自行合并。
  Future<void> _searchExtensions({required bool reset}) async {
    final scope = _scope;
    if (scope.kind == _ScopeKind.shelf) return;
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
    final store = extensionStoreOf(context);
    setState(() {
      _extSearching = true;
      _extHasMore = true;
      if (scope.kind == _ScopeKind.extension) _extPending = 1;
    });
    if (scope.kind == _ScopeKind.extension) {
      final ext = scope.extension!;
      try {
        final items = await store.search(ext, _extKey, _extPage);
        if (!mounted || run != _runId) return;
        _merger!.addAll(ext, items);
        setState(() {
          _extEntries = _merger!.entries;
          _extPending = 0;
        });
      } catch (e) {
        if (!mounted || run != _runId) return;
        setState(() {
          _extErrors.add('${ext.config.name}：$e');
          _extPending = 0;
        });
      }
    } else {
      await store.aggregateSearch(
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
    }
    if (!mounted || run != _runId) return;
    setState(() {
      _extSearching = false;
      _extPending = 0;
      _extHasMore = _merger!.length > before;
    });
  }

  bool _onScrollNotification(ScrollNotification n) {
    if (_scope.kind == _ScopeKind.shelf) return false;
    if (_extSearching || !_extHasMore || _extEntries.isEmpty) return false;
    if (n.metrics.pixels >= n.metrics.maxScrollExtent - 320) {
      _extPage++;
      _searchExtensions(reset: false);
    }
    return false;
  }

  /// 范围抽屉：全部 / 书架 / 各个已启用书籍扩展。
  Future<void> _pickScope() async {
    var extensions = const <InstalledExtension>[];
    try {
      extensions = (await extensionStoreOf(
        context,
      ).list()).where((e) => e.enabled && e.config.type == 'book').toList();
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '扩展列表读取失败：$e');
    }
    if (!mounted) return;
    final picked = await showMoliSheet<_SearchScope>(
      context: context,
      builder: (ctx) => _ScopeSheet(current: _scope, extensions: extensions),
    );
    if (!mounted || picked == null) return;
    _applyScope(picked);
  }

  void _applyScope(_SearchScope next) {
    if (next.sameAs(_scope)) return;
    _runId++; // 作废在途搜索的回调，避免旧范围结果串进来。
    setState(() {
      _scope = next;
      _extEntries = const [];
      _extErrors.clear();
      _extKey = '';
      _extPage = 1;
      _extSearching = false;
      _extPending = 0;
      _extHasMore = false;
      _merger = null;
    });
    // 已有关键词立即按新范围重搜（书架段随 _query 即时匹配）。
    if (_query.isNotEmpty && next.kind != _ScopeKind.shelf) {
      _searchExtensions(reset: true);
    }
  }

  Future<void> _deleteSelectedHistory() async {
    final selected = _selectedHistory.toList();
    if (selected.isEmpty) return;
    setState(_exitHistorySelection);
    showMoliSnackBar(
      context,
      selected.length == 1
          ? '已删除「${selected.first}」'
          : '已删除 ${selected.length} 条历史',
    );
    await SearchHistoryStore.instance.removeMany(selected);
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
                if (terms.isNotEmpty && !_historySelecting)
                  TextButton(
                    key: const ValueKey('shelf-search-clear-all'),
                    onPressed: () => SearchHistoryStore.instance.clear(),
                    child: const Text('清空全部'),
                  ),
              ],
            ),
            if (_historySelecting) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  TextButton(
                    key: const ValueKey('shelf-search-history-cancel'),
                    onPressed: () => setState(_exitHistorySelection),
                    child: const Text('取消'),
                  ),
                  const Spacer(),
                  FilledButton(
                    key: const ValueKey('shelf-search-history-delete'),
                    style: FilledButton.styleFrom(
                      backgroundColor: scheme.error,
                      foregroundColor: scheme.onError,
                    ),
                    onPressed: _selectedHistory.isEmpty
                        ? null
                        : _deleteSelectedHistory,
                    child: Text('删除所选(${_selectedHistory.length})'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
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
                  for (final term in terms) _historyChip(context, term),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _historyChip(BuildContext context, String term) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _historySelecting && _selectedHistory.contains(term);
    return InkWell(
      key: ValueKey('shelf-search-history-$term'),
      borderRadius: BorderRadius.circular(999),
      onTap: () {
        if (_historySelecting) {
          setState(() {
            if (!_selectedHistory.remove(term)) _selectedHistory.add(term);
          });
          return;
        }
        _queryController.text = term;
        _queryController.selection = TextSelection.collapsed(
          offset: term.length,
        );
        _submit(term);
      },
      onLongPress: () {
        setState(() {
          if (!_historySelecting) {
            _historySelecting = true;
            _selectedHistory
              ..clear()
              ..add(term);
          } else if (!_selectedHistory.remove(term)) {
            _selectedHistory.add(term);
          }
        });
      },
      child: Container(
        constraints: const BoxConstraints(maxWidth: 230),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            width: 1.5,
            color: selected
                ? scheme.primary
                : _historySelecting
                ? scheme.outlineVariant
                : Colors.transparent,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selected) ...[
              Icon(
                Icons.check_rounded,
                key: ValueKey('shelf-search-history-check-$term'),
                size: 15,
                color: scheme.primary,
              ),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                term,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: MoliType.sans(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                  color: selected
                      ? scheme.onPrimaryContainer
                      : scheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String title, String trailing) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 10),
      child: Row(
        children: [
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: MoliType.serif(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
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
    final showShelf = _scope.kind != _ScopeKind.extension;
    final showExtensions = _scope.kind != _ScopeKind.shelf;
    final single = _scope.kind == _ScopeKind.extension;
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: ListView(
        key: const ValueKey('shelf-search-results'),
        padding: const EdgeInsets.only(top: 14, bottom: 32),
        children: [
          if (showShelf) ...[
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
          ],
          if (showShelf && showExtensions) const SizedBox(height: 12),
          if (showExtensions) ...[
            _sectionHeader(
              single ? _scope.label : '扩展',
              _extSearching
                  ? single
                        ? '搜索中…'
                        : '聚合搜索中…还剩 $_extPending 个'
                  : '${_extEntries.length} 本',
            ),
            if (!searchedExtensions)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: FilledButton.tonal(
                  onPressed: () => _submit(_query),
                  child: Text(
                    single
                        ? '在「${_scope.label}」中搜索「$_query」'
                        : '在扩展中聚合搜索「$_query」',
                  ),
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
                  single
                      ? '「${_scope.label}」里没有找到「$_query」'
                      : '扩展里没有找到「$_query」',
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
        ],
      ),
    );
  }

  Widget _scopeButton(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.66),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        key: const ValueKey('shelf-search-scope'),
        borderRadius: BorderRadius.circular(999),
        onTap: _pickScope,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 76),
                child: Text(
                  _scope.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: MoliType.sans(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.expand_more_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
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
                      onChanged: (value) => setState(() {
                        _query = value.trim();
                        if (_query.isNotEmpty) _exitHistorySelection();
                      }),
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
                  const SizedBox(width: 8),
                  _scopeButton(context),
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

/// 搜索范围抽屉：大标题 + 功能项，无小字说明。
class _ScopeSheet extends StatelessWidget {
  const _ScopeSheet({required this.current, required this.extensions});

  final _SearchScope current;
  final List<InstalledExtension> extensions;

  Widget _tile(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required _SearchScope scope,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final selected = scope.sameAs(current);
    return ListTile(
      key: key,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      leading: Icon(
        icon,
        size: 21,
        color: selected ? scheme.primary : scheme.onSurfaceVariant,
      ),
      title: Text(
        scope.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: MoliType.sans(
          fontSize: 15,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected ? scheme.primary : scheme.onSurface,
        ),
      ),
      trailing: selected
          ? Icon(Icons.check_rounded, color: scheme.primary)
          : null,
      onTap: () => Navigator.pop(context, scope),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '搜索范围',
              key: const ValueKey('shelf-search-scope-title'),
              style: MoliType.serif(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 10),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  _tile(
                    context,
                    key: const ValueKey('shelf-search-scope-all'),
                    icon: Icons.all_inclusive_rounded,
                    scope: const _SearchScope.all(),
                  ),
                  _tile(
                    context,
                    key: const ValueKey('shelf-search-scope-shelf'),
                    icon: Icons.library_books_rounded,
                    scope: const _SearchScope.shelf(),
                  ),
                  for (final ext in extensions)
                    _tile(
                      context,
                      key: ValueKey('shelf-search-scope-ext-${ext.config.id}'),
                      icon: Icons.extension_rounded,
                      scope: _SearchScope.of(ext),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
