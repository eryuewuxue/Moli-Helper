import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';

import '../../widgets/moli_loading.dart';

import '../../core/app_theme.dart';
import '../../core/highlight_colors.dart';
import '../../core/moli_date.dart';
import '../../data/library_repository.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/export_text.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_selection_bar.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_snackbar.dart';
import 'bookmarks_list.dart';
import 'user_error.dart';
import '../reader/reader_screen.dart';
import '../../widgets/moli_page_route.dart';

/// Plain-text export of highlights, grouped by book. Pure and tested.
String buildHighlightsExport(
  List<Highlight> highlights,
  Map<String, Book> booksById, {
  Map<String, Map<int, String>> chapterTitlesByBook = const {},
}) {
  final buffer = StringBuffer('茉莉阅读 · 划线与笔记\n');
  String? currentBook;
  for (final h in highlights) {
    if (h.bookId != currentBook) {
      currentBook = h.bookId;
      final book = booksById[h.bookId];
      buffer.writeln(
        '\n《${book?.title ?? '未知书籍'}》'
        '${book != null && book.author.isNotEmpty ? ' · ${book.author}' : ''}',
      );
    }
    buffer.writeln('\n${h.excerpt}');
    if (h.note != null && h.note!.trim().isNotEmpty) {
      buffer.writeln('笔记：${h.note!.trim()}');
    }
    // chapterIndex counts volume title pages too, so "第 N 章" derived
    // from it would overcount in books with volumes; prefer the real
    // chapter title and only fall back to the raw position.
    final chapterTitle = chapterTitlesByBook[h.bookId]?[h.chapterIndex]?.trim();
    final where = (chapterTitle != null && chapterTitle.isNotEmpty)
        ? chapterTitle
        : '第 ${h.chapterIndex + 1} 章';
    buffer.writeln('—— $where · ${moliDateLabelMs(h.createdAt)}');
  }
  return buffer.toString();
}

/// All highlights/notes across the library (1.0.3): filter by book,
/// tap to jump back to the exact passage, recolour, edit the note,
/// delete, or export everything as a text file.
///
/// The header (back button, centred title capsule, multi-select
/// button), the tab row and the book-filter chips float above the
/// full-height [PageView]; list content scrolls underneath them
/// and under the top/bottom edge blur bands. While multi-selecting
/// highlights/notes, the selection controls float in a bottom
/// capsule bar instead of crowding the tab row.
class HighlightsScreen extends StatefulWidget {
  const HighlightsScreen({super.key, required this.repository, this.bookId});

  final LibraryRepository repository;

  /// When opened from inside a book, preselect that book's filter.
  final String? bookId;

  @override
  State<HighlightsScreen> createState() => _HighlightsScreenState();
}

class _HighlightsScreenState extends State<HighlightsScreen> {
  List<Highlight> _all = const [];
  Map<String, Book> _books = const {};

  /// bookId -> chapterIndex -> chapter title (volume pages included in
  /// the index, so the title is the only honest label).
  Map<String, Map<int, String>> _chapterTitles = const {};
  String? _filterBookId;
  bool _loading = true;
  String? _loadError;
  final PageController _pageController = PageController();
  int _tab = 0;
  final Set<int> _selected = {};
  bool _selectMode = false;

  /// True while a page list scrolls vertically under the floating
  /// layer: the edge blur bands drop to tint-only (scroll gate,
  /// same as MoliFloatingScaffold).
  final _scrolling = ValueNotifier<bool>(false);

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    if (n is ScrollUpdateNotification) {
      if (!_scrolling.value) _scrolling.value = true;
    } else if (n is ScrollEndNotification) {
      if (_scrolling.value) _scrolling.value = false;
    }
    return false;
  }

  bool get _selecting => _selectMode || _selected.isNotEmpty;

  void _clearSelection() {
    setState(() {
      _selected.clear();
      _selectMode = false;
    });
  }

  @override
  void initState() {
    super.initState();
    _filterBookId = widget.bookId;
    // batch142: enter first (skeleton/spinner), load after the
    // transition -- the query + full list rebuild used to land
    // mid-entrance and steal its frames.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await waitForRouteTransition(context);
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _pageController.dispose();
    _scrolling.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      await _loadInner();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = userFacingErrorMessage(error, '划线与笔记读取失败，你的数据仍保存在本机，可重试。');
      });
    }
  }

  Future<void> _loadInner() async {
    final highlights = await widget.repository.listAllHighlights();
    final shelf = await widget.repository.listShelf();
    final titles = <String, Map<int, String>>{};
    for (final bookId in {for (final h in highlights) h.bookId}) {
      final metas = await widget.repository.getChapterMetas(bookId);
      titles[bookId] = {for (final m in metas) m.index: m.title};
    }
    if (!mounted) return;
    setState(() {
      _loadError = null;
      _all = highlights;
      _books = {for (final item in shelf) item.book.id: item.book};
      _chapterTitles = titles;
      _loading = false;
    });
  }

  String _chapterLabel(Highlight h) {
    final title = _chapterTitles[h.bookId]?[h.chapterIndex]?.trim();
    return (title != null && title.isNotEmpty)
        ? title
        : '第 ${h.chapterIndex + 1} 章';
  }

  // 1.0.23: 设置页与目录一致拆分，且两页互斥 — 划线只显
  // 无笔记的划线，笔记只显带笔记的，书签独立页。1.0.22 的
  // 子集拆分让带笔记的条目两页都出现，真机反馈「分不开」。
  bool get _notesOnly => _tab == 1;

  List<Highlight> _visibleFor(bool notesOnly) => _all
      .where((h) => _filterBookId == null || h.bookId == _filterBookId)
      .where((h) => (h.note != null && h.note!.trim().isNotEmpty) == notesOnly)
      .toList();

  List<Highlight> get _visible => _visibleFor(_notesOnly);

  Future<void> _jumpTo(Highlight h) async {
    final book = _books[h.bookId];
    if (book == null) {
      _toast('这本书已不在书架上');
      return;
    }
    await Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => ReaderScreen(
          book: book,
          repository: widget.repository,
          initialChapter: h.chapterIndex,
          initialBlock: h.blockIndex,
          initialOffset: h.startOffset,
        ),
      ),
    );
    if (mounted) await _load();
  }

  void _toast(String message) => showMoliSnackBar(context, message);

  List<Highlight> get _chosen =>
      _visible.where((h) => _selected.contains(h.id)).toList();

  Future<void> _shareChosen() async {
    final chosen = _chosen;
    if (chosen.isEmpty) return;
    // 1.0.10: cover bytes for the styled share card (generated
    // typographic cover when a book has no artwork).
    final coverIds = <int>{
      for (final h in chosen)
        if (_books[h.bookId]?.coverAssetId != null)
          _books[h.bookId]!.coverAssetId!,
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
      title: _notesOnly ? '分享笔记' : '分享划线',
      items: [
        for (final h in chosen)
          ShareItem(
            text: h.note != null && h.note!.trim().isNotEmpty
                ? '${h.excerpt}\n笔记：${h.note!.trim()}'
                : h.excerpt,
            source: '《${_books[h.bookId]?.title ?? ''}》· ${_chapterLabel(h)}',
            bookTitle: _books[h.bookId]?.title ?? '',
            author: _books[h.bookId]?.author ?? '',
            coverBytes: covers[_books[h.bookId]?.coverAssetId],
            coverSeed: h.bookId,
          ),
      ],
      fullText: buildHighlightsExport(
        chosen,
        _books,
        chapterTitlesByBook: _chapterTitles,
      ),
    );
  }

  Future<void> _deleteChosen() async {
    final chosen = _chosen;
    if (chosen.isEmpty) return;
    final ok = await showMoliConfirmDialog(
      context,
      title: _notesOnly ? '删除笔记' : '删除划线',
      content: '确定删除选中的 ${chosen.length} 条${_notesOnly ? '笔记' : '划线'}吗？',
    );
    if (ok != true || !mounted) return;
    try {
      for (final h in chosen) {
        await widget.repository.deleteHighlight(h.id);
      }
    } catch (error) {
      if (!mounted) return;
      _toast(userFacingErrorMessage(error, '删除失败，请重试。'));
      await _load();
      return;
    }
    if (!mounted) return;
    _clearSelection();
    await _load();
    if (!mounted) return;
    _toast('已删除 ${chosen.length} 条${_notesOnly ? '笔记' : '划线'}');
  }

  Future<void> _editHighlight(Highlight h) async {
    final noteController = TextEditingController(text: h.note ?? '');
    var color = h.colorArgb;
    // Captured live: the controller is owned by the sheet route
    // (ControllerOwner) and disposed with it, so its text must not
    // be read after the sheet closes.
    var noteText = h.note ?? '';
    final action = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) {
        return ControllerOwner(
          controllers: [noteController],
          child: StatefulBuilder(
            builder: (context, setSheetState) {
              final scheme = Theme.of(context).colorScheme;
              // Internal scroll past the drawer cap (MoliDrawerSpec).
              return SingleChildScrollView(
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(22, 6, 22, 18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          h.excerpt,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: MoliType.serif(fontSize: 15, height: 1.6),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            for (final c in highlightColors) ...[
                              Semantics(
                                button: true,
                                selected: color == c.argb,
                                label: '划线颜色 ${c.name}',
                                onTap: () =>
                                    setSheetState(() => color = c.argb),
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: () =>
                                      setSheetState(() => color = c.argb),
                                  child: Container(
                                    width: 48,
                                    height: 48,
                                    alignment: Alignment.center,
                                    child: Container(
                                      width: 34,
                                      height: 34,
                                      decoration: BoxDecoration(
                                        color: c.color,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: color == c.argb
                                              ? scheme.primary
                                              : scheme.outlineVariant,
                                          width: color == c.argb ? 2.4 : 1,
                                        ),
                                      ),
                                      child: color == c.argb
                                          ? const Icon(
                                              Icons.check_rounded,
                                              size: 18,
                                              color: MoliColors.ink,
                                            )
                                          : null,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                            ],
                          ],
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: noteController,
                          onChanged: (value) => noteText = value,
                          minLines: 1,
                          maxLines: null,
                          scrollPhysics: const NeverScrollableScrollPhysics(),
                          decoration: const InputDecoration(
                            labelText: '笔记（可选）',
                            hintText: '写下这一句带给你的想法',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            TextButton.icon(
                              onPressed: () =>
                                  Navigator.of(sheetContext).pop('delete'),
                              icon: const Icon(Icons.delete_outline_rounded),
                              label: const Text('删除划线'),
                              style: TextButton.styleFrom(
                                foregroundColor: scheme.error,
                                minimumSize: const Size(0, 48),
                              ),
                            ),
                            FilledButton(
                              onPressed: () =>
                                  Navigator.of(sheetContext).pop('save'),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(96, 48),
                              ),
                              child: const Text('保存'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    try {
      if (action == 'delete') {
        await widget.repository.deleteHighlight(h.id);
        if (mounted) _toast('划线已删除');
      } else if (action == 'save') {
        await widget.repository.updateHighlight(
          h.id,
          colorArgb: color,
          note: noteText.trim(),
        );
        if (mounted) _toast('已保存');
      }
    } catch (error) {
      if (mounted) {
        _toast(userFacingErrorMessage(error, '保存失败，请重试。'));
      }
    }
    if (mounted) await _load();
  }

  /// One of the two disjoint highlight pages (1.0.23):
  /// [notesOnly] false = 划线 (no note), true = 笔记 (has note).
  /// Selection/share/delete state is shared with the header
  /// controls and cleared whenever the page changes, exactly
  /// like the contents sheet's per-page state from the user's
  /// point of view.
  Widget _highlightPage(
    bool notesOnly, {
    required double topPadding,
    required double bottomPadding,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final visible = _visibleFor(notesOnly);
    return _loading
        ? Padding(
            padding: EdgeInsets.only(top: topPadding),
            child: const MoliSkeletonList(rows: 6),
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
        : visible.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ExcludeSemantics(
                    child: Icon(
                      Icons.format_quote_rounded,
                      size: 40,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    notesOnly
                        ? '还没有笔记\n长按正文划线后就能写笔记。'
                        : '还没有划线\n在阅读时长按正文就能划线；写了笔记的在「笔记」页。',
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
        : ListView.builder(
            padding: EdgeInsets.fromLTRB(16, topPadding, 16, bottomPadding),
            itemCount: visible.length,
            itemBuilder: (context, index) {
              final h = visible[index];
              final book = _books[h.bookId];
              final showHeader =
                  _filterBookId == null &&
                  (index == 0 || visible[index - 1].bookId != h.bookId);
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
                      checked: _selecting ? _selected.contains(h.id) : null,
                      label:
                          '划线：${h.excerpt}'
                          '${h.note != null && h.note!.trim().isNotEmpty ? '，笔记：${h.note!.trim()}' : ''}'
                          '，${_chapterLabel(h)}'
                          '${_selecting ? '' : '，点按跳回原文'}',
                      onTap: () => _selecting
                          ? setState(() {
                              _selectMode = true;
                              if (!_selected.remove(h.id)) {
                                _selected.add(h.id);
                              }
                            })
                          : _jumpTo(h),
                      // Theme card基准 (1.0.14): no
                      // per-card colour/shape override.
                      child: Card(
                        child: InkWell(
                          borderRadius: MoliRadius.mediumBorder,
                          onTap: () => _selecting
                              ? setState(() {
                                  _selectMode = true;
                                  if (!_selected.remove(h.id)) {
                                    _selected.add(h.id);
                                  }
                                })
                              : _jumpTo(h),
                          onLongPress: () => setState(() {
                            _selectMode = true;
                            _selected.add(h.id);
                          }),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (_selecting)
                                  ExcludeSemantics(
                                    child: Checkbox(
                                      value: _selected.contains(h.id),
                                      onChanged: (_) => setState(() {
                                        if (!_selected.remove(h.id)) {
                                          _selected.add(h.id);
                                        }
                                      }),
                                    ),
                                  ),
                                ExcludeSemantics(
                                  child: Container(
                                    width: 5,
                                    height: 44,
                                    decoration: BoxDecoration(
                                      color: Color(
                                        underlineArgbFor(h.colorArgb),
                                      ),
                                      borderRadius: MoliRadius.pillBorder,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: ExcludeSemantics(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          h.excerpt,
                                          style: MoliType.serif(
                                            fontSize: 15,
                                            height: 1.65,
                                            color: scheme.onSurface,
                                          ),
                                        ),
                                        if (h.note != null &&
                                            h.note!.trim().isNotEmpty) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            h.note!.trim(),
                                            style: MoliType.sans(
                                              fontSize: 13,
                                              height: 1.55,
                                              color: scheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                        const SizedBox(height: 6),
                                        Text(
                                          '${_chapterLabel(h)} · 点按跳回原文',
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
                                  tooltip:
                                      '改色 / 笔记 / 删除：${h.excerpt.length > 20 ? '${h.excerpt.substring(0, 20)}…' : h.excerpt}',
                                  constraints: const BoxConstraints(
                                    minWidth: 48,
                                    minHeight: 48,
                                  ),
                                  onPressed: () => _editHighlight(h),
                                  icon: const Icon(Icons.more_horiz_rounded),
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final insets = MediaQuery.paddingOf(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bookIdsWithHighlights = <String>{for (final h in _all) h.bookId}
        .toList();
    final hasFilter = bookIdsWithHighlights.length > 1;
    final showFilter = _tab < 2 && hasFilter;
    // Floating layer geometry: header row (48) + tab chip row +
    // optional filter chip row. Chip rows keep the height the
    // in-flow filter row used (20 + scaled 32) so chips never clip
    // at large font scales. List top padding clears the whole
    // layer plus an 8dp breathing gap; highlight pages reserve the
    // filter row whenever it exists (even on the bookmarks tab) so
    // their padding never jumps while paging.
    final chipRowHeight = 20 + MediaQuery.textScalerOf(context).scale(32);
    final headerTop = insets.top + 8;
    final tabTop = headerTop + 48 + 6;
    final filterTop = tabTop + chipRowHeight + 2;
    final highlightTopPadding =
        (hasFilter ? filterTop + chipRowHeight : tabTop + chipRowHeight) + 8;
    // The bookmarks info capsule sits where the filter row would be.
    final bookmarksInfoTop = tabTop + chipRowHeight + 6;
    final selectingHighlights = _tab < 2 && _selecting;
    final listBottomPadding = MoliFloatingScaffold.bottomPadding(
      context,
      hasBar: selectingHighlights,
    );
    return PopScope(
      // System back leaves multi-select first instead of closing the page
      // (1.1.0); a plain back still pops at once.
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selecting) _clearSelection();
      },
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: Stack(
          children: [
            Positioned.fill(
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: PageView(
                  controller: _pageController,
                  onPageChanged: (index) => setState(() {
                    _tab = index;
                    _selected.clear();
                    _selectMode = false;
                  }),
                  children: [
                    _highlightPage(
                      false,
                      topPadding: highlightTopPadding,
                      bottomPadding: listBottomPadding,
                    ),
                    _highlightPage(
                      true,
                      topPadding: highlightTopPadding,
                      bottomPadding: listBottomPadding,
                    ),
                    BookmarksList(
                      repository: widget.repository,
                      bookId: _filterBookId,
                      floatingInfoTop: bookmarksInfoTop,
                      listBottomPadding: MoliFloatingScaffold.bottomPadding(
                        context,
                      ),
                      onTap: (b) async {
                        final book = _books[b.bookId];
                        if (book == null) {
                          _toast('这本书已不在书架上');
                          return;
                        }
                        await Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) => ReaderScreen(
                              book: book,
                              repository: widget.repository,
                              initialChapter: b.chapterIndex,
                              initialBlock: b.blockIndex,
                              initialOffset: b.charOffset,
                            ),
                          ),
                        );
                        if (mounted) await _load();
                      },
                    ),
                  ],
                ),
              ),
            ),
            // Edge blur bands at the shelf heights (top insets+150,
            // bottom insets+110); blur suspends while a list scrolls.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: insets.top + 150,
              child: IgnorePointer(
                child: ValueListenableBuilder<bool>(
                  valueListenable: _scrolling,
                  builder: (context, scrolling, _) => EdgeBlurBand(
                    fromTop: true,
                    tint: scheme.surface,
                    isDark: isDark,
                    blurEnabled: !scrolling,
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: insets.bottom + 110,
              child: IgnorePointer(
                child: ValueListenableBuilder<bool>(
                  valueListenable: _scrolling,
                  builder: (context, scrolling, _) => EdgeBlurBand(
                    fromTop: false,
                    tint: scheme.surface,
                    isDark: isDark,
                    blurEnabled: !scrolling,
                  ),
                ),
              ),
            ),
            // Floating header row: back button, centred title
            // capsule, multi-select button (same-width spacer on
            // the bookmarks tab, whose selection controls live in
            // BookmarksList, so the title stays centred).
            Positioned(
              top: headerTop,
              left: 14,
              right: 14,
              child: Row(
                children: [
                  MoliFloatingButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: '返回',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: MoliFloatingCapsule(
                      alignment: Alignment.center,
                      child: Text(
                        '${_tab == 2
                            ? '书签'
                            : _notesOnly
                            ? '笔记'
                            : '划线'}${_tab == 2 || _visible.isEmpty ? '' : ' · ${_visible.length} 条'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: MoliType.serif(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (_tab < 2)
                    MoliFloatingButton(
                      icon: Icons.checklist_rounded,
                      tooltip: _selecting ? '退出多选' : '多选',
                      background: _selecting
                          ? MoliSemanticColors.of(context).accentSoft
                          : null,
                      foreground: _selecting ? scheme.primary : null,
                      onPressed: () => _selecting
                          ? _clearSelection()
                          : setState(() => _selectMode = true),
                    )
                  else
                    const SizedBox(width: 48),
                ],
              ),
            ),
            // Floating tab row, centred; chips carry their own card
            // surface from the chip theme.
            Positioned(
              top: tabTop,
              left: 14,
              right: 14,
              height: chipRowHeight,
              child: Center(
                child: LayoutBuilder(
                  builder: (context, constraints) => SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: constraints.maxWidth,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          for (final (index, label) in const [
                            (0, '划线'),
                            (1, '笔记'),
                            (2, '书签'),
                          ]) ...[
                            ChoiceChip(
                              label: Text(label),
                              selected: _tab == index,
                              onSelected: (_) {
                                setState(() {
                                  _tab = index;
                                  _selected.clear();
                                  _selectMode = false;
                                });
                                _pageController.animateToPage(
                                  index,
                                  duration: MoliMotion.normal,
                                  curve: MoliMotion.curve,
                                );
                              },
                            ),
                            if (index < 2) const SizedBox(width: 8),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Floating book-filter chips (highlights/notes only).
            if (showFilter)
              Positioned(
                top: filterTop,
                left: 0,
                right: 0,
                height: chipRowHeight,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  children: [
                    ChoiceChip(
                      label: const Text('全部书籍'),
                      selected: _filterBookId == null,
                      onSelected: (_) => setState(() => _filterBookId = null),
                    ),
                    for (final id in bookIdsWithHighlights) ...[
                      const SizedBox(width: 8),
                      ChoiceChip(
                        label: Text(
                          _books[id]?.title ?? '未知书籍',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        selected: _filterBookId == id,
                        onSelected: (_) => setState(() => _filterBookId = id),
                      ),
                    ],
                  ],
                ),
              ),
            // Multi-select controls float in a bottom capsule bar
            // above the bottom blur band; horizontally scrollable
            // and centred so nothing clips on narrow phones.
            if (selectingHighlights)
              Positioned(
                left: 14,
                right: 14,
                bottom: insets.bottom + 14,
                child: MoliFloatingCapsule(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: CollectionCenteredRow(
                    children: [
                      MoliSelectionControls(
                        selecting: _selecting,
                        selectedCount: _selected.length,
                        unit: '条',
                        onSelectAll: () => setState(() {
                          _selected
                            ..clear()
                            ..addAll(_visible.map((h) => h.id));
                        }),
                        onInvert: () => setState(() {
                          final inverted = invertSelectionIds(
                            _visible.map((h) => h.id).toSet(),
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
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
