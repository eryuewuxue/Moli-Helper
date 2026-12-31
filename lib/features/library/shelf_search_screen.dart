import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/moli_loading.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_aggregate.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_screens.dart';
import '../extensions/extension_store.dart' show ExtensionStore;
import '../reader/comic_reader_screen.dart';
import 'library_controller.dart';
import 'search_history.dart';

/// 搜索范围（可多选）：书架与各个已启用扩展任意组合勾选。
/// extensionIds 为 null 表示全部已启用扩展（默认，与书架一起即「全部」）。
class _SearchScope {
  const _SearchScope({this.shelf = true, this.extensionIds});

  /// 搜索范围持久化键（app_settings）。extensionIds 为 null 与空集
  /// 语义不同：null 是「全部已启用扩展」（新装扩展自动纳入），
  /// 空集是「不搜扩展」，编码时必须原样保留。
  static const settingKey = 'shelf_search_scope_v1';

  final bool shelf;
  final Set<String>? extensionIds;

  String encode() => jsonEncode({
    'shelf': shelf,
    'extensionIds': extensionIds == null
        ? null
        : (extensionIds!.toList()..sort()),
  });

  /// 解码持久化范围；损坏、类型不对或空选一律返回 null，
  /// 调用方回退默认「全部」，不让坏数据堵死搜索。
  /// 已停用/已删除扩展的 id 原样保留：重新启用/装回同 id 时
  /// 选择自动恢复，聚合搜索本身只会调已启用扩展。
  static _SearchScope? tryDecode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final shelf = decoded['shelf'];
      if (shelf is! bool || !decoded.containsKey('extensionIds')) {
        return null;
      }
      final rawIds = decoded['extensionIds'];
      final Set<String>? ids;
      if (rawIds == null) {
        ids = null;
      } else if (rawIds is List) {
        ids = {
          for (final id in rawIds)
            if (id is String && id.isNotEmpty) id,
        };
        if (ids.length != rawIds.length) return null;
      } else {
        return null;
      }
      final scope = _SearchScope(shelf: shelf, extensionIds: ids);
      return scope.isEmpty ? null : scope;
    } catch (_) {
      return null;
    }
  }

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

  /// 持久化范围的首次加载；打开范围抽屉前等它完成，
  /// 避免抽屉先按默认「全部」渲染、加载完又跳变。
  Future<void>? _scopeLoad;

  /// 用户已在本页确认过新范围后，迟到的首次加载不得再覆盖它。
  bool _scopeApplied = false;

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

  /// 结果分类筛选（出结果时显示）：all/book/comic/audio/video。
  /// 只过滤已出的结果，不重新搜索；流式出结果与翻页时保持。
  String _resultType = 'all';

  /// 书架扩展书的容器类型缓存（format=extension 时异步查，
  /// 本地文件按格式同步判）。查到前只出现在「全部」。
  final Map<String, String> _shelfTypeById = {};
  final Set<String> _shelfTypeLoading = {};

  /// 历史多选删除态：长按进入（该条默认选中），点选切换。
  bool _historySelecting = false;
  final Set<String> _selectedHistory = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // batch142: keyboard rise and scope load wait for the
      // entrance to settle -- raising the keyboard mid-transition
      // ran two full-screen animations against each other.
      await waitForRouteTransition(context);
      if (!mounted) return;
      _focusNode.requestFocus();
      _scopeLoad = _loadScopeAndExtensions();
    });
  }

  @override
  void dispose() {
    _queryController.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// 进页面恢复上次的搜索范围，并加载已启用扩展供胶囊命名。
  /// 范围读取失败/数据损坏时保持默认「全部」，不打扰搜索。
  Future<void> _loadScopeAndExtensions() async {
    final repository = context.read<LibraryController>().repository;
    final store = extensionStoreOf(context);
    _SearchScope? restored;
    var extensions = const <InstalledExtension>[];
    try {
      restored = _SearchScope.tryDecode(
        await repository.getSetting(_SearchScope.settingKey),
      );
    } catch (_) {
      // 读不到就用默认全部。
    }
    try {
      extensions = (await store.list())
          .where(
            (e) =>
                e.enabled &&
                (e.config.type == 'book' ||
                    e.config.type == 'comic' ||
                    e.config.type == 'audio' ||
                    e.config.type == 'video' ||
                    e.config.type == 'aggregate'),
          )
          .toList();
    } catch (_) {
      // 范围抽屉打开时还会再读并报错，这里不打扰。
    }
    if (!mounted) return;
    final scopeChanged =
        !_scopeApplied && restored != null && !restored.sameAs(_scope);
    setState(() {
      _knownExtensions = extensions;
      if (!_scopeApplied && restored != null) _scope = restored;
    });
    // 加载完成前用户已按默认范围提交搜索：按恢复的范围重搜，
    // 不让默认范围的结果冒充记住的选择。
    if (scopeChanged && _query.isNotEmpty) {
      _runId++;
      setState(() {
        _extEntries = const [];
        _extErrors.clear();
        _extKey = '';
        _extPage = 1;
        _extSearching = false;
        _extPending = 0;
        _extHasMore = false;
        _merger = null;
      });
      if (_scope.hasExtensions) {
        unawaited(_searchExtensions(reset: true));
      }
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
      _resultType = 'all';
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
    // 等持久化范围恢复完，抽屉勾选才与上次选择一致。
    await (_scopeLoad ??= _loadScopeAndExtensions());
    if (!mounted) return;
    var extensions = const <InstalledExtension>[];
    try {
      extensions = (await extensionStoreOf(context).list())
          .where(
            (e) =>
                e.enabled &&
                (e.config.type == 'book' ||
                    e.config.type == 'comic' ||
                    e.config.type == 'audio' ||
                    e.config.type == 'video' ||
                    e.config.type == 'aggregate'),
          )
          .toList();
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
    _scopeApplied = true;
    // 确认即落盘，下次进搜索页恢复同一选择；写失败不阻断本次搜索。
    unawaited(
      context
          .read<LibraryController>()
          .repository
          .setSetting(_SearchScope.settingKey, next.encode())
          .catchError((_) {}),
    );
    _runId++; // 作废在途搜索的回调，避免旧范围结果串进来。
    setState(() {
      _scope = next;
      _resultType = 'all';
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

  Future<void> _open(BookShelfItem item, LibraryController controller) async {
    SearchHistoryStore.instance.add(_queryController.text);
    await Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) =>
            ReaderContainer(book: item.book, repository: controller.repository),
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

  static const _resultTypes = <(String, String)>[
    ('all', '全部'),
    ('book', '小说'),
    ('comic', '漫画'),
    ('audio', '音频'),
    ('video', '视频'),
  ];

  /// 聚合条目的类型集合：同名同作者不同类型会合并成一条，
  /// 任一来源属于该分类即算该分类（来源 chips 点开仍是各自容器）。
  /// 聚合扩展未定型条目（aggregate）只出现在「全部」。
  Set<String> _entryTypes(AggregateEntry entry) => {
    for (final source in entry.sources)
      if (normalizeExtensionContentType(
            ExtensionStore.effectiveBookType(source.extension, source.item),
          )
          case final type?)
        type,
  };

  bool _entryMatchesType(AggregateEntry entry, String type) =>
      type == 'all' || _entryTypes(entry).contains(type);

  /// 书架条目类型：本地文件按格式判，扩展书查缓存（未查到为 null，
  /// 只出现在「全部」，查到后自动归类）。
  String? _shelfItemType(BookShelfItem item) {
    final format = item.book.format.toLowerCase();
    if (format == 'extension') return _shelfTypeById[item.book.id];
    return switch (format) {
      'txt' || 'epub' || 'markdown' || 'md' || 'mobi' || 'azw3' => 'book',
      'cbz' || 'zip' || 'jpg' || 'jpeg' || 'png' || 'webp' => 'comic',
      'mp3' ||
      'm4a' ||
      'm4b' ||
      'aac' ||
      'ogg' ||
      'opus' ||
      'flac' ||
      'wav' => 'audio',
      'mp4' ||
      'm4v' ||
      'webm' ||
      'mkv' ||
      'mov' ||
      'ts' ||
      '3gp' ||
      'm3u8' => 'video',
      _ => null,
    };
  }

  bool _shelfMatchesType(BookShelfItem item, String type) =>
      type == 'all' || _shelfItemType(item) == type;

  /// 书架命中里的扩展书异步补类型（每本只查一次）。
  void _ensureShelfTypes(List<BookShelfItem> matches) {
    final missing = [
      for (final item in matches)
        if (item.book.format == 'extension' &&
            !_shelfTypeById.containsKey(item.book.id) &&
            !_shelfTypeLoading.contains(item.book.id))
          item.book.id,
    ];
    if (missing.isEmpty) return;
    _shelfTypeLoading.addAll(missing);
    final store = extensionStoreOf(context);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      var changed = false;
      for (final id in missing) {
        try {
          final type = normalizeExtensionContentType(await store.bookType(id));
          if (type != null) {
            _shelfTypeById[id] = type;
            changed = true;
          }
        } catch (_) {
          // 查不到就只留在「全部」，不打扰搜索。
        } finally {
          _shelfTypeLoading.remove(id);
        }
      }
      if (changed && mounted) setState(() {});
    });
  }

  /// 结果分类行：全部/小说/漫画/音频/视频，带已出结果计数。
  /// 五等分一排全显，不横滑藏分类。
  Widget _resultTypeRow(Map<String, int> counts) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        for (final (index, (type, label)) in _resultTypes.indexed) ...[
          if (index > 0) const SizedBox(width: 8),
          Expanded(
            child: Material(
              color: _resultType == type
                  ? scheme.primary
                  : scheme.surfaceContainerHighest.withValues(alpha: 0.66),
              borderRadius: BorderRadius.circular(999),
              child: InkWell(
                key: ValueKey('shelf-search-type-$type'),
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(() => _resultType = type),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 8,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '$label ${counts[type] ?? 0}',
                      maxLines: 1,
                      style: MoliType.sans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: _resultType == type
                            ? scheme.onPrimary
                            : scheme.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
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
    if (_scope.shelf) _ensureShelfTypes(shelfMatches);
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
    // 分类计数与过滤：书架 + 扩展已出结果一起算，流式出结果时实时变。
    final counts = <String, int>{
      for (final (type, _) in _resultTypes)
        type:
            (showShelf
                ? shelfMatches
                      .where((item) => _shelfMatchesType(item, type))
                      .length
                : 0) +
            (showExtensions && searchedExtensions
                ? _extEntries
                      .where((entry) => _entryMatchesType(entry, type))
                      .length
                : 0),
    };
    final filteredShelf = [
      for (final item in shelfMatches)
        if (_shelfMatchesType(item, _resultType)) item,
    ];
    final filteredEntries = [
      for (final entry in _extEntries)
        if (_entryMatchesType(entry, _resultType)) entry,
    ];
    final hasAnyResult =
        (showShelf && shelfMatches.isNotEmpty) ||
        (showExtensions && searchedExtensions && _extEntries.isNotEmpty);
    final typeLabel = _resultTypes
        .where((t) => t.$1 == _resultType)
        .map((t) => t.$2)
        .first;
    // 分类过滤后某段为空就整段不显（全部时保持原样，含空提示）。
    final shelfVisible =
        showShelf && (_resultType == 'all' || filteredShelf.isNotEmpty);
    final extVisible =
        showExtensions &&
        (_resultType == 'all' ||
            filteredEntries.isNotEmpty ||
            _extSearching ||
            !searchedExtensions ||
            _extEntries.isNotEmpty);
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: ListView(
        key: const ValueKey('shelf-search-results'),
        padding: EdgeInsets.only(
          top: 14,
          bottom: MoliFloatingScaffold.bottomPadding(context),
        ),
        children: [
          if (hasAnyResult) ...[
            _resultTypeRow(counts),
            const SizedBox(height: 14),
          ],
          if (_resultType != 'all' &&
              hasAnyResult &&
              !shelfVisible &&
              !extVisible &&
              !_extSearching)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                '「$typeLabel」分类下没有「$_query」',
                style: MoliType.sans(
                  fontSize: 14,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          if (shelfVisible) ...[
            _sectionHeader('书架', '${filteredShelf.length} 本'),
            if (filteredShelf.isEmpty)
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
              for (final item in filteredShelf) _shelfTile(item, controller),
          ],
          if (shelfVisible && extVisible) const SizedBox(height: 12),
          if (extVisible) ...[
            _sectionHeader(
              single ? singleName! : '扩展',
              _extSearching
                  ? single
                        ? '搜索中…'
                        : '聚合搜索中…还剩 $_extPending 个'
                  : '${filteredEntries.length} 本',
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
              const SizedBox(
                height: 420,
                child: MoliSkeletonList(rows: 4, padding: EdgeInsets.zero),
              )
            else if (filteredEntries.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text(
                  _resultType != 'all' && _extEntries.isNotEmpty
                      ? '「$typeLabel」分类下扩展里没有「$_query」'
                      : single
                      ? '「$singleName」里没有找到「$_query」'
                      : '扩展里没有找到「$_query」',
                  style: MoliType.sans(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final entry in filteredEntries)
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
            // 分类过滤后列表太短滑不到底时，给手动加载下一页入口，
            // 否则该分类结果在后续页永远出不来。
            if (searchedExtensions &&
                _resultType != 'all' &&
                filteredEntries.isEmpty &&
                _extHasMore &&
                !_extSearching)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: FilledButton.tonal(
                  key: const ValueKey('shelf-search-type-load-more'),
                  onPressed: () {
                    _extPage++;
                    _searchExtensions(reset: false);
                  },
                  child: const Text('加载更多结果'),
                ),
              ),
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
    // 悬浮头：返回圆钮 + 搜索胶囊 + 范围胶囊，不占布局流，
    // 历史/结果从其下滚过（上下模糊带由脚手架提供）。
    return MoliFloatingScaffold(
      title: '搜索',
      center: MoliFloatingCapsule(
        padding: const EdgeInsets.symmetric(horizontal: 6),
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
            filled: false,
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
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 12),
          ),
        ),
      ),
      trailing: [_scopeButton(context)],
      body: Padding(
        padding: EdgeInsets.fromLTRB(
          18,
          MoliFloatingScaffold.topPadding(context),
          18,
          0,
        ),
        child: _query.isEmpty
            ? _history(context)
            : _results(context, controller),
      ),
    );
  }
}

/// 搜索范围抽屉：大标题 + 多选勾选（全部/书架/各扩展任意组合），
/// 点「确定」生效。至少选一项，空选不能确定。「全部」是开关：
/// 未全选时点它全选，已全选时点它全不选（再逐个勾想要的）。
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

  /// 「全部」开关：已全选点它全不选，未全选点它全选。
  void _toggleAll() {
    setState(() {
      if (_allSelected) {
        _shelf = false;
        _extIds = {};
      } else {
        _shelf = true;
        _extIds = {for (final e in widget.extensions) e.config.id};
      }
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
                    onTap: _toggleAll,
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
