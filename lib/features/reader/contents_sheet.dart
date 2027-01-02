import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../widgets/moli_spinner.dart';

import '../../core/app_theme.dart';
import '../../core/highlight_colors.dart';
import '../../core/volume_title.dart';
import '../../data/library_repository.dart';
import '../../widgets/export_text.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_selection_bar.dart';
import '../../widgets/moli_snackbar.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../extensions/extension_buttons.dart';
import '../extensions/extension_html_area.dart';
import '../extensions/extension_store.dart';
import '../library/bookmarks_list.dart';
import '../library/user_error.dart';

/// The one contents sheet (1.0.17; four pages since 1.0.22):
/// 目录 | 书签 | 划线 | 笔记 in a [PageView], shared verbatim by the reader
/// (opened from its menu) and the book detail page (opened from
/// its 目录 capsule) — one component, one style, one feature
/// set, so the two entries can never drift apart again (the
/// detail page's 1.0.16 mirror list is deleted). Picking a
/// chapter / bookmark / highlight pops the sheet first, then
/// reports through the matching callback; the reader jumps in
/// place, the detail page opens the reader at that anchor.
class ContentsSheet extends StatefulWidget {
  const ContentsSheet({
    super.key,
    required this.metas,
    required this.currentIndex,
    required this.repository,
    required this.book,
    required this.chapterTitleAt,
    required this.onSelectChapter,
    required this.onSelectBookmark,
    required this.onSelectHighlight,
    this.tocDescending = false,
    this.onTocOrderChanged,
    this.initialTab = 0,
  }) : assert(initialTab >= 0 && initialTab <= 3);

  final List<ChapterMeta> metas;

  /// Chapter to highlight / land on, or -1 when unread.
  final int currentIndex;
  final LibraryRepository repository;
  final Book book;
  final String Function(int chapterIndex) chapterTitleAt;
  final ValueChanged<int> onSelectChapter;
  final ValueChanged<Bookmark> onSelectBookmark;
  final ValueChanged<Highlight> onSelectHighlight;

  /// 目录 order (1.0.33): false 正序 / true 倒序， persisted by
  /// the caller through [onTocOrderChanged].
  final bool tocDescending;
  final ValueChanged<bool>? onTocOrderChanged;

  /// Page to open on (1.1.0): 0 目录, 1 书签, 2 划线, 3 笔记.
  /// Defaults to 目录 so existing callers are unchanged.
  final int initialTab;

  @override
  State<ContentsSheet> createState() => _ContentsSheetState();
}

class _ContentsSheetState extends State<ContentsSheet> {
  late final PageController _pageController = PageController(
    initialPage: widget.initialTab,
  );
  late int _tab = widget.initialTab;
  bool _tocScrubbing = false;
  late bool _tocDescending = widget.tocDescending;

  /// 目录行（batch245）：刷新按钮重拉后原位换上，不关抽屉。
  late List<ChapterMeta> _metas = widget.metas;
  bool _refreshingToc = false;

  @override
  void didUpdateWidget(covariant ContentsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.metas, widget.metas)) _metas = widget.metas;
  }

  int get _currentIndex =>
      widget.currentIndex >= 0 && widget.currentIndex < _metas.length
      ? widget.currentIndex
      : -1;

  String _titleAt(int index) {
    if (index >= 0 && index < _metas.length) {
      final title = _metas[index].title.trim();
      if (title.isNotEmpty) return title;
    }
    return widget.chapterTitleAt(index);
  }

  /// 固定刷新按钮（batch245）：扩展书强制重拉详情与目录
  /// （绕过 60 秒冷却）落库后原位更新抽屉；本地书重读
  /// 已落盘目录。失败/目录为空保留原目录并明说。
  Future<void> _refreshToc() async {
    if (_refreshingToc) return;
    setState(() => _refreshingToc = true);
    try {
      var ok = true;
      if (widget.book.format == 'extension') {
        ok = await ExtensionStore(widget.repository)
            .refreshBookTocInBackground(widget.book.id, force: true);
      }
      final metas = await widget.repository.getChapterMetas(widget.book.id);
      if (!mounted) return;
      if (metas.isNotEmpty) setState(() => _metas = metas);
      showMoliSnackBar(context, ok ? '目录已刷新' : '刷新失败，已保留原目录');
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '刷新失败，已保留原目录：$e');
    } finally {
      if (mounted) setState(() => _refreshingToc = false);
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: math.min(
        680,
        MediaQuery.sizeOf(context).height * MoliDrawerSpec.maxHeightFactor,
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Row(
              children: [
                Expanded(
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
                              (0, '目录'),
                              (1, '书签'),
                              (2, '划线'),
                              (3, '笔记'),
                            ]) ...[
                              ChoiceChip(
                                label: Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                labelPadding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                visualDensity: VisualDensity.compact,
                                selected: _tab == index,
                                onSelected: (_) {
                                  setState(() => _tab = index);
                                  _pageController.animateToPage(
                                    index,
                                    duration: Durations.medium1,
                                    curve: Easing.emphasizedDecelerate,
                                  );
                                },
                              ),
                              const SizedBox(width: 8),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                // No ✕ close button (1.0.33): handle drag-down,
                // scrim tap and system back close the drawer.
              ],
            ),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          if (_tab == 0 && widget.book.format == 'extension')
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ExtensionButtonChips(
                    store: ExtensionStore(widget.repository),
                    place: 'chapters.toolbar',
                    bookId: widget.book.id,
                    chapterId: _currentIndex >= 0
                        ? _metas[_currentIndex].locator
                        : null,
                  ),
                  // 目录 HTML 自定义区域（batch252）：getChapters
                  // 返回 {chapters, htmlBlocks} 时在目录顶部渲染。
                  FutureBuilder(
                    future: ExtensionStore(widget.repository)
                        .extensionContextForBook(widget.book.id),
                    builder: (context, snapshot) {
                      final ctx = snapshot.data;
                      if (ctx == null) return const SizedBox.shrink();
                      return ExtensionHtmlAreas(
                        blocks: ExtensionStore.htmlBlocksFor(
                          ctx.ext.config.id,
                          'toc:${ctx.item.id}',
                        ),
                        store: ExtensionStore(widget.repository),
                        extension: ctx.ext,
                        place: 'chapters',
                        item: ctx.item,
                        chapter: ctx.chapter,
                      );
                    },
                  ),
                ],
              ),
            ),
          Expanded(
            child: PageView(
              controller: _pageController,
              // While the TOC scrollbar is being scrubbed the
              // four-page sheet must not slide sideways
              // (1.0.6 ②: no page-flip feel, frame fixed).
              physics: _tocScrubbing
                  ? const NeverScrollableScrollPhysics()
                  : null,
              onPageChanged: (index) => setState(() => _tab = index),
              children: [
                RepaintBoundary(
                  child: TocChaptersView(
                    metas: _metas,
                    currentIndex: _currentIndex,
                    onRefresh: _refreshToc,
                    refreshing: _refreshingToc,
                    descending: _tocDescending,
                    onToggleOrder: () {
                      setState(() => _tocDescending = !_tocDescending);
                      widget.onTocOrderChanged?.call(_tocDescending);
                    },
                    fallbackTitle: widget.book.title,
                    onScrubbingChanged: (scrubbing) =>
                        setState(() => _tocScrubbing = scrubbing),
                    onSelect: (index) {
                      Navigator.of(context).pop();
                      widget.onSelectChapter(index);
                    },
                  ),
                ),
                RepaintBoundary(
                  child: BookmarksList(
                    repository: widget.repository,
                    bookId: widget.book.id,
                    onTap: (b) {
                      Navigator.of(context).pop();
                      widget.onSelectBookmark(b);
                    },
                  ),
                ),
                // 划线 = highlights without a note; 笔记 = highlights
                // carrying one (1.0.23: disjoint pages — the 1.0.22
                // subset split put noted highlights on both pages,
                // which read as 分不开 on device). Each page keeps
                // its own multi-select/share state.
                for (final notesOnly in const [false, true])
                  RepaintBoundary(
                    child: _ReaderHighlightsPage(
                      repository: widget.repository,
                      book: widget.book,
                      chapterTitleAt: _titleAt,
                      notesOnly: notesOnly,
                      onTap: (h) {
                        Navigator.of(context).pop();
                        widget.onSelectHighlight(h);
                      },
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The 目录 page of [ContentsSheet] and the book detail page's 目录
/// drawer: heading (共 N 章 · 共 M 卷), 刷新 + 正序/倒序 toggle, volume rows
/// badged 卷, current-chapter highlight, fast drag bar and 回到当前章.
/// One widget so the detail page's 目录 and the reader's 目录 always
/// list the same rows, order and counts.
///
/// Scrolling uses a fixed item extent so the initial offset lands
/// exactly on the current chapter and scrolling stays predictable under the
/// finger — no estimate-and-correct jumps while the sheet opens.
class TocChaptersView extends StatefulWidget {
  const TocChaptersView({
    super.key,
    required this.metas,
    required this.currentIndex,
    required this.fallbackTitle,
    required this.onSelect,
    this.onScrubbingChanged,
    this.descending = false,
    this.onToggleOrder,
    this.onRefresh,
    this.refreshing = false,
  });

  final List<ChapterMeta> metas;
  final int currentIndex;
  final bool descending;
  final VoidCallback? onToggleOrder;

  /// 固定刷新按钮（batch245）：正倒序左边恒有，点它重拉
  /// 目录；[refreshing] 时转圈且不可重复点。
  final Future<void> Function()? onRefresh;
  final bool refreshing;
  final String fallbackTitle;
  final ValueChanged<int> onSelect;
  final ValueChanged<bool>? onScrubbingChanged;

  static const double itemExtent = 75;

  /// 有目录小字时的行高（batch244）：标题两行 + 小字一行。
  static const double subtitleItemExtent = 88;

  @override
  State<TocChaptersView> createState() => _TocChaptersViewState();
}

class _TocChaptersViewState extends State<TocChaptersView> {
  late final ScrollController _controller;

  /// Precomputed once (1.0.6 ②): the old itemBuilder ran
  /// metas.any(...) per item — O(n^2) on a 1107-chapter book, paid
  /// again on every scrub frame.
  late List<bool> _isVolume;
  late bool _hasVolumes;
  late int _chapterCount;
  late int _volumeCount;
  bool _scrubbing = false;

  /// Whether the current chapter row is outside the list's
  /// visible range (1.0.17): the 回到当前章 button only shows
  /// then — while the row is on screen it would be a no-op tab
  /// floating over the list. Recomputed on every scroll tick
  /// from the fixed item extent; the button is an overlay, so
  /// showing/hiding never shifts layout.
  bool _currentOffScreen = false;

  /// Display row of a chapter index under the current order
  /// (1.0.33): 倒序 mirrors the list, chapter identity and
  /// selection stay attached to the real index.
  int _rowOf(int chapterIndex) =>
      widget.descending ? widget.metas.length - 1 - chapterIndex : chapterIndex;

  int _chapterOf(int row) =>
      widget.descending ? widget.metas.length - 1 - row : row;

  /// 任一章有小字整表统一行高（固定 extent 定位/拖动才准）；
  /// 无小字保持原 75，本地书目录观感不变。
  double get _itemExtent =>
      widget.metas.any(
        (m) => m.subtitle != null && m.subtitle!.trim().isNotEmpty,
      )
      ? TocChaptersView.subtitleItemExtent
      : TocChaptersView.itemExtent;

  double _offsetForCurrent() =>
      math.max(0.0, _rowOf(widget.currentIndex) * _itemExtent - 150);

  void _updateCurrentVisibility() {
    if (!_controller.hasClients || widget.currentIndex < 0) return;
    final position = _controller.position;
    // List padding top is 12; rows are fixed-extent.
    final itemTop = 12 + _rowOf(widget.currentIndex) * _itemExtent;
    final itemBottom = itemTop + _itemExtent;
    final viewTop = position.pixels;
    final viewBottom = viewTop + position.viewportDimension;
    final offScreen = itemBottom <= viewTop || itemTop >= viewBottom;
    if (offScreen != _currentOffScreen && mounted) {
      setState(() => _currentOffScreen = offScreen);
    }
  }

  @override
  void initState() {
    super.initState();
    _recomputeCounts();
    final initial = widget.currentIndex < 0 ? 0.0 : _offsetForCurrent();
    _controller = ScrollController(initialScrollOffset: initial);
    _controller.addListener(_updateCurrentVisibility);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateCurrentVisibility();
    });
  }

  void _recomputeCounts() {
    _isVolume = [
      for (final m in widget.metas) m.isVolume || isVolumeTitle(m.title),
    ];
    _volumeCount = _isVolume.where((v) => v).length;
    _chapterCount = widget.metas.length - _volumeCount;
    _hasVolumes = _volumeCount > 0;
  }

  @override
  void didUpdateWidget(covariant TocChaptersView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Lazy TOC: later pages append in the background; counts and
    // volume flags must follow the growing list.
    if (!identical(oldWidget.metas, widget.metas)) {
      _recomputeCounts();
    }
    if (oldWidget.descending != widget.descending && widget.currentIndex >= 0) {
      // Keep the current chapter in view across the flip.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_controller.hasClients) return;
        _controller.jumpTo(
          _offsetForCurrent().clamp(0.0, _controller.position.maxScrollExtent),
        );
        _updateCurrentVisibility();
      });
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_updateCurrentVisibility);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Fill the PageView page: a fixed height overflowed the sheet
    // column at large font scales / short screens (1.0.5).
    return Column(
      children: [
        // Fixed frame: the heading never moves while the list scrubs.
        SheetHeading(
          key: const ValueKey('toc-heading'),
          overline:
              '共 $_chapterCount 章'
              '${_hasVolumes ? ' · 共 $_volumeCount 卷' : ''}',
          title: '目录',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('toc-refresh'),
                onPressed: widget.refreshing || widget.onRefresh == null
                    ? null
                    : () => widget.onRefresh!(),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                icon: widget.refreshing
                    ? const MoliSpinner(size: 15, strokeWidth: 2)
                    : const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('刷新'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const ValueKey('toc-order-toggle'),
                onPressed: widget.onToggleOrder,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                icon: const Icon(Icons.swap_vert_rounded, size: 17),
                label: Text(widget.descending ? '倒序' : '正序'),
              ),
            ],
          ),
        ),
        Divider(color: scheme.outlineVariant),
        Expanded(
          child: RepaintBoundary(
            child: Stack(
              children: [
                Positioned.fill(
                  child: ListView.builder(
                    key: const ValueKey('toc-list'),
                    controller: _controller,
                    primary: false,
                    itemExtent: _itemExtent,
                    // Generous cache so scrub frames build from cache
                    // instead of laying out cold items (1.0.6 ②).
                    scrollCacheExtent: const ScrollCacheExtent.pixels(1500),
                    physics: _scrubbing
                        ? const NeverScrollableScrollPhysics()
                        : null,
                    padding: const EdgeInsets.fromLTRB(14, 12, 54, 24),
                    itemCount: widget.metas.length,
                    itemBuilder: (context, row) {
                      final index = _chapterOf(row);
                      final meta = widget.metas[index];
                      final selected = index == widget.currentIndex;
                      final hasVolumes = _hasVolumes;
                      final isVolume = _isVolume[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Material(
                          color: selected
                              ? scheme.surfaceContainerLow
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(16),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => widget.onSelect(index),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  if (isVolume)
                                    Container(
                                      margin: const EdgeInsets.only(right: 12),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        border: Border.all(
                                          color: scheme.outlineVariant,
                                        ),
                                        borderRadius: BorderRadius.circular(99),
                                      ),
                                      child: Text(
                                        '卷',
                                        style: MoliType.sans(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    )
                                  else
                                    Container(
                                      width: 5,
                                      height: 5,
                                      margin: EdgeInsets.only(
                                        right: 12,
                                        left: hasVolumes ? 18 : 0,
                                      ),
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: selected
                                            ? scheme.onSurface
                                            : scheme.onSurfaceVariant
                                                  .withValues(alpha: 0.4),
                                      ),
                                    ),
                                  Expanded(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          meta.title.trim().isEmpty
                                              ? widget.fallbackTitle
                                              : meta.title.replaceAll(
                                                  '\n',
                                                  ' · ',
                                                ),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: MoliType.serif(
                                            fontSize: isVolume ? 16.5 : 15.5,
                                            fontWeight: isVolume || selected
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            color: scheme.onSurface,
                                            height: 1.5,
                                          ),
                                        ),
                                        if (meta.subtitle != null &&
                                            meta.subtitle!
                                                .trim()
                                                .isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            meta.subtitle!.trim(),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: MoliType.sans(
                                              fontSize: 11.5,
                                              color: scheme.onSurfaceVariant,
                                              height: 1.3,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (meta.isVip || meta.isPay) ...[
                                    const SizedBox(width: 8),
                                    Text(
                                      meta.isPay ? '已购' : 'VIP',
                                      style: MoliType.sans(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                  if (selected) ...[
                                    const SizedBox(width: 8),
                                    Icon(
                                      Icons.menu_book_rounded,
                                      size: 16,
                                      color: scheme.onSurface,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                // Single fast scroller with a 48dp touch gutter;
                // the built-in interactive Scrollbar was removed so the
                // two no longer fight over the same drag.
                Positioned(
                  left: 14,
                  bottom: 14,
                  child: AnimatedOpacity(
                    opacity: _currentOffScreen ? 1 : 0,
                    duration: Durations.medium1,
                    child: IgnorePointer(
                      ignoring: !_currentOffScreen,
                      child: FilledButton.tonalIcon(
                        onPressed: () {
                          final target = _offsetForCurrent();
                          _controller.animateTo(
                            target.clamp(
                              0.0,
                              _controller.position.maxScrollExtent,
                            ),
                            duration: Durations.medium1,
                            curve: Easing.emphasizedDecelerate,
                          );
                        },
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                        ),
                        icon: const Icon(Icons.my_location_rounded, size: 17),
                        label: const Text('回到当前章'),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: 48,
                  child: _SheetDragBar(
                    key: const ValueKey('toc-dragbar'),
                    controller: _controller,
                    color: scheme.onSurface.withValues(alpha: 0.72),
                    trackColor: scheme.onSurface.withValues(alpha: 0.08),
                    onScrubbingChanged: (scrubbing) {
                      if (_scrubbing != scrubbing) {
                        setState(() => _scrubbing = scrubbing);
                      }
                      widget.onScrubbingChanged?.call(scrubbing);
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// A robust, always-draggable fast scroller for bottom-sheet lists.
/// The touch target is the full right-hand gutter; pressing anywhere on the
/// track seeks immediately and dragging moves the thumb with the finger.
class _SheetDragBar extends StatefulWidget {
  const _SheetDragBar({
    super.key,
    required this.controller,
    required this.color,
    required this.trackColor,
    this.onScrubbingChanged,
  });

  final ScrollController controller;
  final Color color;
  final Color trackColor;
  final ValueChanged<bool>? onScrubbingChanged;

  @override
  State<_SheetDragBar> createState() => _SheetDragBarState();
}

class _SheetDragBarState extends State<_SheetDragBar> {
  bool _active = false;
  double _thumbHeight = 44;

  /// Smooth capped scrub (1.0.6 ②): the pointer sets a target offset;
  /// a frame loop moves the list towards it with a per-frame cap, so
  /// a fast drag glides instead of teleporting (the old absolute
  /// jumpTo made the whole sheet feel like it was flipping pages and
  /// items overlapped while cold-building). The cap is exposed for
  /// the regression test's per-frame sampling.
  static double maxStepFor(double viewportDimension) =>
      math.max(420.0, viewportDimension * 2.5);

  double? _targetOffset;
  bool _scrubLoopRunning = false;

  void _setScrubbing(bool scrubbing) {
    widget.onScrubbingChanged?.call(scrubbing);
  }

  void _seek(double localY, double height) {
    final controller = widget.controller;
    if (!controller.hasClients) return;
    final position = controller.position;
    final max = position.maxScrollExtent;
    if (max <= 0) return;
    const inset = 10.0;
    final travel = math.max(1.0, height - inset * 2 - _thumbHeight);
    final fraction = ((localY - inset - _thumbHeight / 2) / travel).clamp(
      0.0,
      1.0,
    );
    _targetOffset = (max * fraction).clamp(0.0, max);
    _runScrubLoop();
  }

  void _runScrubLoop() {
    if (_scrubLoopRunning) return;
    _scrubLoopRunning = true;
    _setScrubbing(true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrubStep());
  }

  void _scrubStep() {
    if (!mounted) {
      _scrubLoopRunning = false;
      return;
    }
    final controller = widget.controller;
    final target = _targetOffset;
    if (!controller.hasClients || target == null) {
      _scrubLoopRunning = false;
      if (!_active) _setScrubbing(false);
      return;
    }
    final position = controller.position;
    final current = position.pixels;
    final diff = target - current;
    if (diff.abs() <= 0.5) {
      controller.jumpTo(target.clamp(0.0, position.maxScrollExtent));
      _scrubLoopRunning = false;
      _targetOffset = null;
      if (!_active) _setScrubbing(false);
      return;
    }
    final cap = maxStepFor(position.viewportDimension);
    // Exponential approach with a hard per-frame cap: fast at first,
    // gentle on arrival, never a teleport.
    final step = (diff * 0.38).clamp(-cap, cap);
    controller.jumpTo((current + step).clamp(0.0, position.maxScrollExtent));
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrubStep());
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight;
        return AnimatedBuilder(
          animation: widget.controller,
          builder: (context, _) {
            var fraction = 0.0;
            var enabled = false;
            if (widget.controller.hasClients) {
              final pos = widget.controller.position;
              final max = pos.maxScrollExtent;
              final viewport = pos.viewportDimension;
              final total = max + viewport;
              _thumbHeight = math.max(
                44.0,
                math.min(
                  height * 0.42,
                  (height - 20.0) * (total <= 0 ? 1.0 : viewport / total),
                ),
              );
              enabled = max > 0.5;
              fraction = enabled ? (pos.pixels / max).clamp(0.0, 1.0) : 0.0;
            }
            final travel = math.max(0.0, height - 20.0 - _thumbHeight);
            final top = 10.0 + fraction * travel;
            // Raw pointer events drive the seek (they always reach
            // the handler), wrapped in a framework vertical-drag
            // recognizer that only claims the gesture in the arena,
            // so scrubbing the TOC never scrolls the chapter list
            // or slides the three-page PageView sideways. (In
            // 1.0.11 this also opposed the popup sheet's own drag
            // recognizer; since 1.0.16 the drawer is a page route
            // with no sheet drag to oppose.)
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragStart: (_) {},
              onVerticalDragUpdate: (_) {},
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (event) {
                  if (!enabled) return;
                  setState(() => _active = true);
                  _seek(event.localPosition.dy, height);
                },
                onPointerMove: (event) {
                  if (!enabled || !_active) return;
                  _seek(event.localPosition.dy, height);
                },
                onPointerUp: (_) {
                  if (_active) setState(() => _active = false);
                  if (!_scrubLoopRunning) _setScrubbing(false);
                },
                onPointerCancel: (_) {
                  if (_active) setState(() => _active = false);
                  if (!_scrubLoopRunning) _setScrubbing(false);
                },
                child: Stack(
                  children: [
                    Positioned(
                      right: 8,
                      top: 10,
                      bottom: 10,
                      width: 3,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: widget.trackColor,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                    if (enabled)
                      Positioned(
                        right: 4,
                        top: top,
                        width: 10,
                        height: _thumbHeight,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: widget.color.withValues(
                              alpha: _active ? 1.0 : 0.76,
                            ),
                            borderRadius: BorderRadius.circular(6),
                          ),
                        ),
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
}

/// 划线 / 笔记 page inside the reader's four-page contents sheet
/// (1.0.22, disjoint since 1.0.23): current book only, tap jumps
/// to the passage, multi-select share. [notesOnly] keeps only
/// highlights that carry a note; otherwise only highlights
/// without one are listed — a highlight lives on exactly one
/// of the two pages.
class _ReaderHighlightsPage extends StatefulWidget {
  const _ReaderHighlightsPage({
    required this.repository,
    required this.book,
    required this.chapterTitleAt,
    required this.onTap,
    this.notesOnly = false,
  });

  final LibraryRepository repository;
  final Book book;
  final String Function(int chapterIndex) chapterTitleAt;
  final ValueChanged<Highlight> onTap;
  final bool notesOnly;

  @override
  State<_ReaderHighlightsPage> createState() => _ReaderHighlightsPageState();
}

class _ReaderHighlightsPageState extends State<_ReaderHighlightsPage> {
  List<Highlight> _items = const [];
  bool _loading = true;
  String? _loadError;
  final Set<int> _selected = {};
  bool _selectMode = false;
  bool get _selecting => _selectMode || _selected.isNotEmpty;

  @override
  void initState() {
    super.initState();
    // batch142: load after the sheet transition settles.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await waitForRouteTransition(context);
      if (mounted) unawaited(_load());
    });
  }

  Future<void> _load() async {
    try {
      // Per-book query: loading the whole library's highlights to
      // filter in Dart wasted memory/IO on large libraries.
      final all = await widget.repository.listHighlights(widget.book.id);
      if (!mounted) return;
      setState(() {
        // Disjoint split (1.0.23): noted highlights belong to
        // 笔记 only, plain ones to 划线 only.
        _items = all
            .where(
              (h) =>
                  (h.note != null && h.note!.trim().isNotEmpty) ==
                  widget.notesOnly,
            )
            .toList(growable: false);
        _loading = false;
        _loadError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = userFacingErrorMessage(error, '划线读取失败，你的数据仍保存在本机，可重试。');
      });
    }
  }

  Future<void> _shareChosen() async {
    final chosen = _items.where((h) => _selected.contains(h.id)).toList();
    if (chosen.isEmpty) return;
    final coverId = widget.book.coverAssetId;
    Map<int, Uint8List> covers;
    try {
      covers = coverId == null
          ? const <int, Uint8List>{}
          : await widget.repository.getAssetBytesForIds([coverId]);
    } catch (_) {
      covers = const <int, Uint8List>{};
    }
    if (!mounted) return;
    String textOf(Highlight h) => h.note != null && h.note!.trim().isNotEmpty
        ? '${h.excerpt}\n笔记：${h.note!.trim()}'
        : h.excerpt;
    await showSharePreview(
      context,
      title: widget.notesOnly ? '分享笔记' : '分享划线',
      items: [
        for (final h in chosen)
          ShareItem(
            text: textOf(h),
            source:
                '《${widget.book.title}》· ${widget.chapterTitleAt(h.chapterIndex)}',
            bookTitle: widget.book.title,
            author: widget.book.author,
            coverBytes: covers[coverId],
            coverSeed: widget.book.id,
          ),
      ],
    );
  }

  /// Batch delete, same as the bookmarks page in this sheet and
  /// the collection highlights page (batch235 parity).
  Future<void> _deleteChosen() async {
    final chosen = _items.where((h) => _selected.contains(h.id)).toList();
    if (chosen.isEmpty) return;
    final unit = widget.notesOnly ? '笔记' : '划线';
    final ok = await showMoliConfirmDialog(
      context,
      title: '删除$unit',
      content: '确定删除选中的 ${chosen.length} 条$unit吗？',
    );
    if (ok != true || !mounted) return;
    try {
      for (final h in chosen) {
        await widget.repository.deleteHighlight(h.id);
      }
    } catch (error) {
      if (!mounted) return;
      showMoliSnackBar(context, userFacingErrorMessage(error, '删除失败，请重试。'));
      await _load();
      return;
    }
    if (!mounted) return;
    setState(() {
      _selected.clear();
      _selectMode = false;
    });
    await _load();
    if (!mounted) return;
    showMoliSnackBar(context, '已删除 ${chosen.length} 条$unit');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_loading) {
      return const Center(child: MoliSpinner(strokeWidth: 2));
    }
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _loadError!,
                textAlign: TextAlign.center,
                style: MoliType.sans(
                  fontSize: 13,
                  height: 1.7,
                  color: scheme.onSurfaceVariant,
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
        child: Text(
          widget.notesOnly
              ? '还没有笔记\n长按正文划线后就能写笔记。'
              : '还没有划线\n长按正文就能划线；写了笔记的在「笔记」页。',
          textAlign: TextAlign.center,
          style: MoliType.sans(
            fontSize: 13,
            height: 1.7,
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                if (!_selecting) ...[
                  Text(
                    '${_items.length} 条',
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
                  unit: '条',
                  onSelectAll: () => setState(() {
                    _selected
                      ..clear()
                      ..addAll(_items.map((h) => h.id));
                  }),
                  onInvert: () => setState(() {
                    final inverted = invertSelectionIds(
                      _items.map((h) => h.id).toSet(),
                      _selected,
                    );
                    _selected
                      ..clear()
                      ..addAll(inverted);
                  }),
                  onShare: _shareChosen,
                  onDelete: _deleteChosen,
                  onCancel: () => setState(() {
                    _selected.clear();
                    _selectMode = false;
                  }),
                  onStartSelect: () => setState(() => _selectMode = true),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
            itemCount: _items.length,
            separatorBuilder: (_, _) => Divider(color: scheme.outlineVariant),
            itemBuilder: (context, index) {
              final h = _items[index];
              return InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => _selecting
                    ? setState(() {
                        _selectMode = true;
                        if (!_selected.remove(h.id)) _selected.add(h.id);
                      })
                    : widget.onTap(h),
                onLongPress: () => setState(() {
                  _selectMode = true;
                  _selected.add(h.id);
                }),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_selecting)
                        Checkbox(
                          value: _selected.contains(h.id),
                          onChanged: (_) => setState(() {
                            if (!_selected.remove(h.id)) {
                              _selected.add(h.id);
                            }
                          }),
                        ),
                      Container(
                        width: 5,
                        height: 44,
                        decoration: BoxDecoration(
                          color: Color(underlineArgbFor(h.colorArgb)),
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              h.excerpt,
                              style: MoliType.serif(
                                fontSize: 15,
                                height: 1.6,
                                color: scheme.onSurface,
                              ),
                            ),
                            if (h.note != null &&
                                h.note!.trim().isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                h.note!.trim(),
                                style: MoliType.sans(
                                  fontSize: 13,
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
              );
            },
          ),
        ),
      ],
    );
  }
}
