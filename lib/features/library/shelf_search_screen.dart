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

/// 搜索范围（可多选）：书架与各个已启用扩展任意组合勾选。
/// extensionIds 为 null 表示全部已启用扩展（默认，与书架一起即「全部」）。
class _SearchScope {
  const _SearchScope({this.shelf = true, this.extensionIds});

  final bool shelf;
  final Set<String>? extensionIds;

  bool get hasExtensions => extensionIds == null || extensionIds!.isNotEmpty;

  bool get isEmpty => !shelf && !hasExtensions;

  /// 胶囊命名：全选=全部，单个=该项名，多个=多个扩展。
  String labelWith(List<InstalledExtension> known) {
    final ids = extensionIds;
    final allExt =
        ids == null ||
        (known.isNotEmpty && known.every((e) => ids.contains(e.config.id)));
    if (shelf && allExt) return '全部';
    final count = (shelf ? 1 : 0) + (ids?.length ?? known.length);
    if (count == 1) {
      if (shelf) return '书架';
      final id = ids!.first;
      return known
              .where((e) => e.config.id == id)
              .map((e) => e.config.name)
              .firstOrNull ??
          '扩展';
    }
    return '多个扩展';
  }

  /// 段标题用：只选单个扩展时显示扩展名，否则「扩展」。
  String? get singleExtensionId =>
      !shelf && extensionIds != null && extensionIds!.length == 1
      ? extensionIds!.first
      : null;

  bool sameAs(_SearchScope other) {
    if (shelf != other.shelf) return false;
    final a = extensionIds;
    final b = other.extensionIds;
    if (a == null || b == null) return a == null && b == null;
    return a.length == b.length && a.containsAll(b);
  }
}

/// 首页搜索：本地书架即时匹配 + 提交后跨扩展聚合搜索
/// （谁快谁先出、最佳匹配合并列表），两段同页显示。
/// 右侧范围按钮多选书架/各扩展任意组合。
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
  _SearchScope _scope = const _SearchScope();

  /// 已启用书籍扩展（范围胶囊命名与抽屉共用，进页面先加载）。
  List<InstalledExtension> _knownExtensions = const [];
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
      _loadKnownExtensions();
    });
  }

  @override
  void dispose() {
    _queryController.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadKnownExtensions() async {
    try {
      final list = (await extensionStoreOf(
        context,
      ).list()).where((e) => e.enabled && e.config.type == 'book').toList();
      if (mounted) setState(() => _knownExtensions = list);
    } catch (_) {
      // 范围抽屉打开时还会再读并报错，这里不打扰。
    }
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
    if (_scope.hasExtensions) {
      _searchExtensions(reset: true);
    }
  }

  /// 按范围勾选的扩展聚合搜索（单个扩展也走聚合合并，来源 chips 一致）。
  Future<void> _searchExtensions({required bool reset}) async {
    final scope = _scope;
    if (!scope.hasExtensions) return;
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
    });
    await store.aggregateSearch(
      _extKey,
      _extPage,
      merger: _merger,
      onlyExtensionIds: scope.extensionIds,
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
    if (!_scope.hasExtensions) return false;
    if (_extSearching || !_extHasMore || _extEntries.isEmpty) return false;
    if (n.metrics.pixels >= n.metrics.maxScrollExtent - 320) {
      _extPage++;
      _searchExtensions(reset: false);
    }
    return false;
  }

  /// 范围抽屉：全部 / 书架 / 各个已启用书籍扩展，可多选组合。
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
    setState(() => _knownExtensions = extensions);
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
    if (_query.isNotEmpty && next.hasExtensions) {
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
                      backgroundColor: scheme.primary,
                      foregroundColor: scheme.onPrimary,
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
    final showShelf = _scope.shelf;
    final showExtensions = _scope.hasExtensions;
    final singleId = _scope.singleExtensionId;
    final single = singleId != null;
    final singleName = single
        ? _knownExtensions
                  .where((e) => e.config.id == singleId)
                  .map((e) => e.config.name)
                  .firstOrNull ??
              '扩展'
        : null;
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
              single ? singleName! : '扩展',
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
                    single ? '在「$singleName」中搜索「$_query」' : '在扩展中聚合搜索「$_query」',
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
                  single ? '「$singleName」里没有找到「$_query」' : '扩展里没有找到「$_query」',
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
                  _scope.labelWith(_knownExtensions),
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

/// 搜索范围抽屉：大标题 + 多选勾选（全部/书架/各扩展任意组合），
/// 点「确定」生效。至少选一项，空选不能确定。
class _ScopeSheet extends StatefulWidget {
  const _ScopeSheet({required this.current, required this.extensions});

  final _SearchScope current;
  final List<InstalledExtension> extensions;

  @override
  State<_ScopeSheet> createState() => _ScopeSheetState();
}

class _ScopeSheetState extends State<_ScopeSheet> {
  late bool _shelf;
  late Set<String> _extIds;

  @override
  void initState() {
    super.initState();
    _shelf = widget.current.shelf;
    _extIds = widget.current.extensionIds == null
        ? {for (final e in widget.extensions) e.config.id}
        : Set.of(widget.current.extensionIds!);
  }

  bool get _allSelected =>
      _shelf && widget.extensions.every((e) => _extIds.contains(e.config.id));

  bool get _empty => !_shelf && _extIds.isEmpty;

  void _selectAll() {
    setState(() {
      _shelf = true;
      _extIds = {for (final e in widget.extensions) e.config.id};
    });
  }

  Widget _tile({
    required Key key,
    required IconData icon,
    required String label,
    required bool checked,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      key: key,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      leading: Icon(
        icon,
        size: 21,
        color: checked ? scheme.primary : scheme.onSurfaceVariant,
      ),
      title: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: MoliType.sans(
          fontSize: 15,
          fontWeight: checked ? FontWeight.w700 : FontWeight.w500,
          color: checked ? scheme.primary : scheme.onSurface,
        ),
      ),
      trailing: Checkbox(value: checked, onChanged: (_) => onTap()),
      onTap: onTap,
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
                    key: const ValueKey('shelf-search-scope-all'),
                    icon: Icons.all_inclusive_rounded,
                    label: '全部',
                    checked: _allSelected,
                    onTap: _selectAll,
                  ),
                  _tile(
                    key: const ValueKey('shelf-search-scope-shelf'),
                    icon: Icons.library_books_rounded,
                    label: '书架',
                    checked: _shelf,
                    onTap: () => setState(() => _shelf = !_shelf),
                  ),
                  for (final ext in widget.extensions)
                    _tile(
                      key: ValueKey('shelf-search-scope-ext-${ext.config.id}'),
                      icon: Icons.extension_rounded,
                      label: ext.config.name,
                      checked: _extIds.contains(ext.config.id),
                      onTap: () => setState(() {
                        if (!_extIds.remove(ext.config.id)) {
                          _extIds.add(ext.config.id);
                        }
                      }),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            FilledButton(
              key: const ValueKey('shelf-search-scope-confirm'),
              onPressed: _empty
                  ? null
                  : () => Navigator.pop(
                      context,
                      _SearchScope(
                        shelf: _shelf,
                        // 全选扩展时存 null（全部），新装扩展自动纳入。
                        extensionIds:
                            widget.extensions.every(
                              (e) => _extIds.contains(e.config.id),
                            )
                            ? null
                            : Set.of(_extIds),
                      ),
                    ),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
  }
}
