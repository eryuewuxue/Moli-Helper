import 'dart:async' show unawaited;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';

import '../../widgets/moli_loading.dart';

import '../../core/app_theme.dart';
import '../../core/moli_date.dart';
import '../../data/library_repository.dart';
import '../../widgets/export_text.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_selection_bar.dart';
import '../../widgets/moli_snackbar.dart';
import 'user_error.dart';

/// A horizontally scrollable row that centres its children when
/// they fit — and falls back to a left-aligned scroll when they
/// do not (1.1.0). Shared by the 划线 / 笔记 / 书签 collection
/// headers so the title, count and selection controls sit on the
/// screen's centre axis instead of hugging the left edge.
class CollectionCenteredRow extends StatelessWidget {
  const CollectionCenteredRow({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: constraints.maxWidth),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: children,
          ),
        ),
      ),
    );
  }
}

/// External multi-select handle for [BookmarksList] (batch235): the
/// collection page drives bookmarks exactly like highlights/notes —
/// header 多选 button, title count, book-filter chips and the bottom
/// selection capsule live in the host, the list owns the data and
/// the share/delete actions. Without a controller (reader 目录
/// drawer) the list keeps its in-flow header row, like the reader
/// highlights page.
class BookmarksListController extends ChangeNotifier {
  _BookmarksListState? _state;

  bool get selecting => _state?._selecting ?? false;
  int get selectedCount => _state?._selected.length ?? 0;

  /// Bookmarks visible under the current book filter.
  int get totalCount => _state?._items.length ?? 0;

  /// Books that have bookmarks, in first-appearance order (filter
  /// chips, same as the highlights page).
  List<String> get bookIds => _state?._bookIds ?? const [];

  void startSelect() => _state?._startSelect();
  void clearSelection() => _state?._clearSelection();
  void selectAll() => _state?._selectAll();
  void invertSelection() => _state?._invertSelection();
  void shareChosen() => unawaited(_state?._shareChosen() ?? Future.value());
  void deleteChosen() => unawaited(_state?._deleteChosen() ?? Future.value());

  void _attach(_BookmarksListState state) => _state = state;
  void _detach(_BookmarksListState state) {
    if (_state == state) _state = null;
  }

  void _publish() => notifyListeners();
}

/// Shared bookmark list (reader 目录抽屉 + 划线/笔记/书签合集页）:
/// one data source and one component so both places behave alike,
/// and (batch235) the same card design and multi-select/share/
/// delete behaviour as the highlights/notes pages. Long-press or
/// the 多选 button enters multi-select; tap jumps via [onTap].
class BookmarksList extends StatefulWidget {
  const BookmarksList({
    super.key,
    required this.repository,
    this.bookId,
    required this.onTap,
    this.controller,
    this.listTopPadding = 4,
    this.listBottomPadding = 24,
  });

  final LibraryRepository repository;

  /// Null = all books (collection), otherwise only this book
  /// (reader, or the collection page's book filter). Filtering is
  /// in-memory over the full list, like highlights, so the filter
  /// chips keep every book that has bookmarks.
  final String? bookId;
  final ValueChanged<Bookmark> onTap;

  /// When set, selection controls live in the host (collection
  /// page) and no header row is rendered here.
  final BookmarksListController? controller;

  /// List top padding; the floating host passes enough to clear
  /// its header/tab/filter layers.
  final double listTopPadding;

  /// List bottom padding; the floating host passes enough to clear
  /// its bottom blur band / selection capsule.
  final double listBottomPadding;

  @override
  State<BookmarksList> createState() => _BookmarksListState();
}

class _BookmarksListState extends State<BookmarksList> {
  List<Bookmark> _all = const [];
  Map<String, Book> _books = const {};
  bool _loading = true;
  String? _loadError;
  final Set<int> _selected = {};
  bool get _selecting => _selected.isNotEmpty || _selectMode;
  bool _selectMode = false;

  List<Bookmark> get _items => widget.bookId == null
      ? _all
      : _all.where((b) => b.bookId == widget.bookId).toList();

  List<String> get _bookIds =>
      <String>{for (final b in _all) b.bookId}.toList();

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
    // batch142: load after the sheet/page transition settles.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await waitForRouteTransition(context);
      if (mounted) _load();
    });
  }

  @override
  void didUpdateWidget(BookmarksList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
    if (oldWidget.bookId != widget.bookId) {
      // Book filter changed (collection chips): selection belongs
      // to the old visible set, like switching highlight tabs.
      _selected.clear();
      _selectMode = false;
      // Deferred: publishing synchronously here would setState the
      // host during its build (didUpdateWidget runs in build phase).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.controller?._publish();
      });
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      await _loadInner();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = userFacingErrorMessage(error, '书签读取失败，你的数据仍保存在本机，可重试。');
      });
    }
  }

  Future<void> _loadInner() async {
    final items = await widget.repository.listAllBookmarks();
    final shelf = await widget.repository.listShelf();
    if (!mounted) return;
    setState(() {
      _loadError = null;
      _all = items;
      _books = {for (final i in shelf) i.book.id: i.book};
      _loading = false;
      // Drop selections whose bookmarks no longer exist.
      final ids = {for (final b in _all) b.id};
      _selected.removeWhere((id) => !ids.contains(id));
    });
    widget.controller?._publish();
  }

  void _mutate(VoidCallback change) {
    setState(change);
    widget.controller?._publish();
  }

  void _toggle(Bookmark b) {
    _mutate(() {
      _selectMode = true;
      if (!_selected.remove(b.id)) _selected.add(b.id);
    });
  }

  void _startSelect() => _mutate(() => _selectMode = true);

  /// Leaves multi-select and drops the picked ids (1.1.0): used by
  /// 取消, the system back gesture and a finished batch delete.
  void _clearSelection() {
    if (!_selecting) return;
    _mutate(() {
      _selected.clear();
      _selectMode = false;
    });
  }

  void _selectAll() => _mutate(() {
    _selected
      ..clear()
      ..addAll(_items.map((b) => b.id));
  });

  void _invertSelection() => _mutate(() {
    final inverted = invertSelectionIds(
      _items.map((b) => b.id).toSet(),
      _selected,
    );
    _selected
      ..clear()
      ..addAll(inverted);
  });

  List<Bookmark> get _chosen =>
      _items.where((b) => _selected.contains(b.id)).toList();

  Future<void> _shareChosen() async {
    final chosen = _chosen;
    if (chosen.isEmpty) return;
    // Cover bytes for the styled share card (generated typographic
    // cover when a book has no artwork). Images only (batch235).
    final coverIds = <int>{
      for (final b in chosen)
        if (_books[b.bookId]?.coverAssetId != null)
          _books[b.bookId]!.coverAssetId!,
    };
    final Map<int, Uint8List> covers;
    try {
      covers = await widget.repository.getAssetBytesForIds(coverIds);
    } catch (error) {
      if (mounted) {
        showMoliSnackBar(context, userFacingErrorMessage(error, '分享准备失败，请重试。'));
      }
      return;
    }
    if (!mounted) return;
    await showSharePreview(
      context,
      title: '分享书签',
      items: [
        for (final b in chosen)
          ShareItem(
            text: b.excerpt,
            source:
                '《${_books[b.bookId]?.title ?? ''}》· ${b.chapterTitle} · ${moliDateLabelMs(b.createdAt)}',
            bookTitle: _books[b.bookId]?.title ?? '',
            author: _books[b.bookId]?.author ?? '',
            coverBytes: covers[_books[b.bookId]?.coverAssetId],
            coverSeed: b.bookId,
          ),
      ],
    );
  }

  Future<void> _deleteChosen() async {
    final chosen = _chosen;
    if (chosen.isEmpty) return;
    final ok = await showMoliConfirmDialog(
      context,
      title: '删除书签',
      content: '确定删除选中的 ${chosen.length} 枚书签吗？',
    );
    if (ok != true || !mounted) return;
    try {
      for (final b in chosen) {
        await widget.repository.deleteBookmark(b.id);
      }
    } catch (error) {
      if (!mounted) return;
      showMoliSnackBar(context, userFacingErrorMessage(error, '删除失败，请重试。'));
      await _load();
      return;
    }
    if (!mounted) return;
    _clearSelection();
    await _load();
    if (!mounted) return;
    showMoliSnackBar(context, '已删除 ${chosen.length} 枚书签');
  }

  Future<void> _deleteOne(Bookmark b) async {
    try {
      await widget.repository.deleteBookmark(b.id);
    } catch (error) {
      if (mounted) {
        showMoliSnackBar(context, userFacingErrorMessage(error, '删除书签失败，请重试。'));
      }
      return;
    }
    _selected.remove(b.id);
    await _load();
    if (mounted) showMoliSnackBar(context, '已删除书签');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final external = widget.controller != null;
    final body = _loading
        ? Padding(
            padding: EdgeInsets.only(top: external ? widget.listTopPadding : 0),
            child: const MoliSpinnerSlot(),
          )
        : _loadError != null
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _loadError!,
                      textAlign: TextAlign.center,
                      style: MoliType.sans(
                        fontSize: 14,
                        height: 1.7,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () {
                      setState(() => _loading = true);
                      _load();
                    },
                    child: const Text('再试一次'),
                  ),
                ],
              ),
            ),
          )
        : _items.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ExcludeSemantics(
                    child: Icon(
                      Icons.bookmark_outline_rounded,
                      size: 40,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '还没有书签\n读到心动的一页，点阅读器里的书签按钮把它留下。',
                    textAlign: TextAlign.center,
                    style: MoliType.sans(
                      fontSize: 14,
                      height: 1.7,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          )
        : _list(
            scheme,
            EdgeInsets.fromLTRB(
              16,
              external ? widget.listTopPadding : 4,
              16,
              widget.listBottomPadding,
            ),
          );
    if (external) return body;
    // Reader drawer: in-flow header row, same as the reader
    // highlights page （条数 + 多选/已选 controls).
    return PopScope(
      // System back leaves multi-select first instead of closing
      // the sheet (1.1.0); a plain back still pops at once.
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selecting) _clearSelection();
      },
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  if (!_selecting) ...[
                    Text(
                      '${_items.length} 枚',
                      style: MoliType.sans(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 24),
                  ],
                  MoliSelectionControls(
                    selecting: _selecting,
                    selectedCount: _selected.length,
                    unit: '枚',
                    onSelectAll: _selectAll,
                    onInvert: _invertSelection,
                    onShare: _shareChosen,
                    onDelete: _deleteChosen,
                    onCancel: _clearSelection,
                    onStartSelect: _startSelect,
                  ),
                ],
              ),
            ),
          ),
          Expanded(child: body),
        ],
      ),
    );
  }

  /// Card rows identical in structure to the highlights/notes
  /// pages (batch235): theme Card, accent bar, serif excerpt in
  /// full, meta line, trailing action; book group header when
  /// showing all books.
  Widget _list(ColorScheme scheme, EdgeInsets padding) {
    final items = _items;
    return ListView.builder(
      padding: padding,
      itemCount: items.length,
      itemBuilder: (context, index) {
        final b = items[index];
        final book = _books[b.bookId];
        final selected = _selected.contains(b.id);
        final showHeader =
            widget.bookId == null &&
            (index == 0 || items[index - 1].bookId != b.bookId);
        return RepaintBoundary(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showHeader)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
                  child: Text(
                    '《${book?.title ?? '未知书籍'}》',
                    style: MoliType.serif(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              Semantics(
                button: true,
                checked: _selecting ? selected : null,
                label:
                    '书签：${b.excerpt}，${b.chapterTitle}，'
                    '${moliDateLabelMs(b.createdAt)}'
                    '${_selecting ? '' : '，点按跳回原文'}',
                onTap: () => _selecting ? _toggle(b) : widget.onTap(b),
                child: Card(
                  child: InkWell(
                    borderRadius: MoliRadius.mediumBorder,
                    onTap: () => _selecting ? _toggle(b) : widget.onTap(b),
                    onLongPress: () => _mutate(() {
                      _selectMode = true;
                      _selected.add(b.id);
                    }),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_selecting)
                            ExcludeSemantics(
                              child: Checkbox(
                                value: selected,
                                onChanged: (_) => _toggle(b),
                              ),
                            ),
                          ExcludeSemantics(
                            child: Container(
                              width: 5,
                              height: 44,
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                borderRadius: MoliRadius.pillBorder,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: ExcludeSemantics(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    b.excerpt,
                                    style: MoliType.serif(
                                      fontSize: 15,
                                      height: 1.65,
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    '${b.chapterTitle} · '
                                    '${moliDateLabelMs(b.createdAt)} · 点按跳回原文',
                                    style: MoliType.sans(
                                      fontSize: 11.5,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '删除书签：${b.chapterTitle}',
                            constraints: const BoxConstraints(
                              minWidth: 48,
                              minHeight: 48,
                            ),
                            onPressed: () => _deleteOne(b),
                            icon: const Icon(Icons.delete_outline_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }
}
