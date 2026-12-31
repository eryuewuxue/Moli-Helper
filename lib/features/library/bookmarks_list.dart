import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';

import '../../widgets/moli_spinner.dart';

import '../../core/app_theme.dart';
import '../../core/moli_date.dart';
import '../../data/library_repository.dart';
import '../../widgets/export_text.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_selection_bar.dart';
import '../../widgets/moli_snackbar.dart';
import 'user_error.dart';

/// Formatted share text for bookmarks, in list order. Pure + tested.
String buildBookmarksShareText(
  List<Bookmark> bookmarks,
  Map<String, Book> booksById,
) {
  final buffer = StringBuffer('茉莉 · 书签\n');
  for (final b in bookmarks) {
    final book = booksById[b.bookId];
    buffer.writeln('\n《${book?.title ?? '未知书籍'}》· ${b.chapterTitle}');
    buffer.writeln(b.excerpt);
    buffer.writeln('—— ${moliDateLabelMs(b.createdAt)}');
  }
  return buffer.toString();
}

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

/// Shared bookmark list (reader 目录三页 + shelf 笔记划线页, 1.0.4):
/// one data source and one component so both places behave alike.
/// Long-press or the 多选 button enters multi-select for batch
/// share/delete; tap jumps via [onTap].
class BookmarksList extends StatefulWidget {
  const BookmarksList({
    super.key,
    required this.repository,
    this.bookId,
    required this.onTap,
    this.floatingInfoTop,
    this.listBottomPadding = 24,
  });

  final LibraryRepository repository;

  /// Null = all books (shelf), otherwise only this book (reader).
  final String? bookId;
  final ValueChanged<Bookmark> onTap;

  /// When set (划线/笔记/书签合集页), the count/selection row floats
  /// as a capsule at this distance from the screen top and the list
  /// runs full-height underneath it, padded below the capsule.
  /// Null (reader 目录抽屉) keeps the in-flow header row.
  final double? floatingInfoTop;

  /// List bottom padding; the floating host passes enough to clear
  /// its bottom blur band.
  final double listBottomPadding;

  @override
  State<BookmarksList> createState() => _BookmarksListState();
}

class _BookmarksListState extends State<BookmarksList> {
  List<Bookmark> _items = const [];
  Map<String, Book> _books = const {};
  bool _loading = true;
  String? _loadError;
  final Set<int> _selected = {};
  bool get _selecting => _selected.isNotEmpty || _selectMode;
  bool _selectMode = false;

  @override
  void initState() {
    super.initState();
    // batch142: load after the sheet/page transition settles.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await waitForRouteTransition(context);
      if (mounted) _load();
    });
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
    final items = widget.bookId == null
        ? await widget.repository.listAllBookmarks()
        : await widget.repository.listBookmarks(widget.bookId!);
    final shelf = await widget.repository.listShelf();
    if (!mounted) return;
    setState(() {
      _loadError = null;
      _items = items;
      _books = {for (final i in shelf) i.book.id: i.book};
      _loading = false;
    });
  }

  void _toggle(Bookmark b) {
    setState(() {
      _selectMode = true;
      if (!_selected.remove(b.id)) _selected.add(b.id);
    });
  }

  /// Leaves multi-select and drops the picked ids (1.1.0): used by
  /// 取消, the system back gesture and a finished batch delete.
  void _clearSelection() {
    if (!_selecting) return;
    setState(() {
      _selected.clear();
      _selectMode = false;
    });
  }

  List<Bookmark> get _chosen =>
      _items.where((b) => _selected.contains(b.id)).toList();

  Future<void> _shareChosen() async {
    final chosen = _chosen;
    if (chosen.isEmpty) return;
    // 1.0.10: cover bytes for the styled share card (generated
    // typographic cover when a book has no artwork).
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
      fullText: buildBookmarksShareText(chosen, _books),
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_loading) {
      return Center(
        child: Semantics(
          label: '正在加载书签',
          child: ExcludeSemantics(child: MoliSpinner(strokeWidth: 2)),
        ),
      );
    }
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(30),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(
                  _loadError!,
                  textAlign: TextAlign.center,
                  style: MoliType.sans(
                    fontSize: 13.5,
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
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(30),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Icon(
                  Icons.bookmark_outline_rounded,
                  size: 34,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '还没有书签',
                style: MoliType.serif(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                '读到心动的一页，点阅读器里的书签按钮把它留下。',
                textAlign: TextAlign.center,
                style: MoliType.sans(
                  fontSize: 12.5,
                  height: 1.7,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    final infoChildren = <Widget>[
      // Total count only; while selecting the shared
      // controls own the 已选 count (no duplicate).
      if (!_selecting) ...[
        Text(
          '${_items.length} 枚书签',
          style: MoliType.sans(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(width: 24),
      ],
      MoliSelectionControls(
        selecting: _selecting,
        selectedCount: _selected.length,
        unit: '枚',
        onSelectAll: () => setState(() {
          _selected
            ..clear()
            ..addAll(_items.map((b) => b.id));
        }),
        onInvert: () => setState(() {
          final inverted = invertSelectionIds(
            _items.map((b) => b.id).toSet(),
            _selected,
          );
          _selected
            ..clear()
            ..addAll(inverted);
        }),
        onShare: _shareChosen,
        onDelete: _deleteChosen,
        onCancel: _clearSelection,
        onStartSelect: () => setState(() => _selectMode = true),
      ),
    ];
    final floatingTop = widget.floatingInfoTop;
    return PopScope(
      // System back leaves multi-select first instead of closing the
      // page/sheet (1.1.0); a plain back still pops at once.
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selecting) _clearSelection();
      },
      child: floatingTop == null
          ? Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 2, 14, 2),
                  child: CollectionCenteredRow(
                    key: const ValueKey('bookmarks-info-row'),
                    children: infoChildren,
                  ),
                ),
                Expanded(
                  child: _list(
                    scheme,
                    EdgeInsets.fromLTRB(14, 4, 14, widget.listBottomPadding),
                  ),
                ),
              ],
            )
          : Stack(
              children: [
                Positioned.fill(
                  child: _list(
                    scheme,
                    EdgeInsets.fromLTRB(
                      14,
                      // Clear the floating info capsule (48 high).
                      floatingTop + 48 + 8,
                      14,
                      widget.listBottomPadding,
                    ),
                  ),
                ),
                Positioned(
                  top: floatingTop,
                  left: 14,
                  right: 14,
                  height: 48,
                  child: MoliFloatingCapsule(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: CollectionCenteredRow(
                      key: const ValueKey('bookmarks-info-row'),
                      children: infoChildren,
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _list(ColorScheme scheme, EdgeInsets padding) {
    return ListView.separated(
      padding: padding,
      itemCount: _items.length,
      separatorBuilder: (_, _) => Divider(color: scheme.outlineVariant),
      itemBuilder: (context, index) {
        final b = _items[index];
        final selected = _selected.contains(b.id);
        return RepaintBoundary(
          child: Semantics(
            button: true,
            checked: _selecting ? selected : null,
            label:
                '书签：${widget.bookId == null ? '《${_books[b.bookId]?.title ?? ''}》' : ''}'
                '${b.chapterTitle}，${b.excerpt}，${moliDateLabelMs(b.createdAt)}',
            onTap: () => _selecting ? _toggle(b) : widget.onTap(b),
            child: InkWell(
              borderRadius: MoliRadius.smallBorder,
              onTap: () => _selecting ? _toggle(b) : widget.onTap(b),
              onLongPress: () => _toggle(b),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 14, 4, 14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_selecting)
                      ExcludeSemantics(
                        child: Checkbox(
                          value: selected,
                          onChanged: (_) => _toggle(b),
                        ),
                      )
                    else
                      ExcludeSemantics(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Icon(
                            Icons.bookmark_rounded,
                            size: 16,
                            color: scheme.onSurfaceVariant,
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
                              widget.bookId == null
                                  ? '《${_books[b.bookId]?.title ?? ''}》· ${b.chapterTitle}'
                                  : b.chapterTitle,
                              style: MoliType.sans(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              b.excerpt,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: MoliType.serif(
                                fontSize: 15,
                                height: 1.6,
                                color: scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              moliDateLabelMs(b.createdAt),
                              style: MoliType.sans(
                                fontSize: 11,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (!_selecting)
                      IconButton(
                        tooltip: '删除书签：${b.chapterTitle}',
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 19,
                        ),
                        onPressed: () async {
                          try {
                            await widget.repository.deleteBookmark(b.id);
                          } catch (error) {
                            if (context.mounted) {
                              showMoliSnackBar(
                                context,
                                userFacingErrorMessage(error, '删除书签失败，请重试。'),
                              );
                            }
                            return;
                          }
                          await _load();
                          if (context.mounted) {
                            showMoliSnackBar(context, '已删除书签');
                          }
                        },
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
