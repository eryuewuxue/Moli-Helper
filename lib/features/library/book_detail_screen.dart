import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../core/moli_date.dart';
import '../../core/reader_settings.dart';
import '../../data/library_repository.dart';
import '../reader/contents_sheet.dart';
import '../reader/reader_screen.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_action_row.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import 'library_controller.dart';
import '../../widgets/moli_page_route.dart';

/// Human word count for the detail page: exact under 1万， one
/// decimal of 万 above that, 未知 when the import recorded none.
String formatWordCount(int words) {
  if (words <= 0) return '字数未知';
  if (words < 10000) return '$words 字';
  final wan = words / 10000;
  final text = wan >= 100
      ? wan.round().toString()
      : wan.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
  return '约 $text 万字';
}

/// Delete confirmation for the detail page's 功能收纳键 (1.0.10).
/// The copy names everything that is cascade-deleted
/// — progress, bookmarks, highlights and notes — with live counts
/// when known, so nobody removes years of excerpts by surprise.
Future<bool> confirmDeleteBook(
  BuildContext context,
  BookShelfItem item, {
  BookDetailStats? stats,
}) async {
  final counts = <String>[
    if (stats != null && stats.highlightCount > 0)
      '${stats.highlightCount} 条划线${stats.noteCount > 0 ? '（含 ${stats.noteCount} 条笔记）' : ''}',
    if (stats != null && stats.bookmarkCount > 0) '${stats.bookmarkCount} 个书签',
  ];
  return showMoliConfirmDialog(
    context,
    title: '移除这本书？',
    content:
        '《${item.book.title}》会从本地书架移除，同时清除它的阅读进度、'
        '书签、划线与笔记${counts.isEmpty ? '' : '（含 ${counts.join('、')}）'}。'
        '这个操作无法撤销。',
    cancelLabel: '先留着',
    confirmLabel: '移除',
  );
}

/// Book detail page (1.0.9, reworked 1.0.10): cover, metadata and
/// reading stats. Reached by long-pressing a book on the shelf —
/// a plain tap opens the reader directly. Every book action that
/// used to live in the shelf long-press drawer （开始/继续阅读、
/// 编辑书名/作者/封面、置顶、移除） is collected behind the
/// top-right 功能收纳键 here; the page body only shows book
/// information plus the primary read button.
///
/// Pops with `true` when the book was deleted so the shelf can
/// announce it; edits flow back through [LibraryController].
class BookDetailScreen extends StatefulWidget {
  const BookDetailScreen({
    super.key,
    required this.bookId,
    required this.onRead,
    this.onReadChapter,
  });

  final String bookId;

  /// Opens the reader for the (freshest) shelf item. The caller
  /// uses a plain push, so back from the reader returns here;
  /// this page must NOT pop itself first.
  final ValueChanged<BookShelfItem> onRead;

  /// Opens the reader at a chapter picked from this page's 目录.
  /// Optional: when the caller does not wire it, this page opens
  /// [ReaderScreen] itself with `initialChapter`, mirroring the
  /// shelf's reader entry (rebind-source hook included, shelf
  /// reloaded on return).
  final void Function(
    BookShelfItem item,
    int chapterIndex, {
    int? block,
    int? offset,
  })?
  onReadChapter;

  @override
  State<BookDetailScreen> createState() => _BookDetailScreenState();
}

class _BookDetailScreenState extends State<BookDetailScreen> {
  BookDetailStats? _stats;
  bool _busy = false;

  /// True while the 目录 chapter metas load, so a double tap (or a
  /// tap on 阅读 mid-load) cannot stack a sheet over the reader.
  bool _openingToc = false;

  /// 滚动中关边缘模糊带 blur（只留 tint 渐变），与
  /// MoliFloatingScaffold 同一门控，避免滚动逐帧 backdrop 重模糊。
  final _scrolling = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _scrolling.dispose();
    super.dispose();
  }

  bool _onScrollNotification(ScrollNotification n) {
    if (n is ScrollUpdateNotification && n.metrics.axis == Axis.vertical) {
      if (!_scrolling.value) _scrolling.value = true;
    } else if (n is ScrollEndNotification) {
      if (_scrolling.value) _scrolling.value = false;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadStats());
    });
  }

  Future<void> _loadStats() async {
    final controller = context.read<LibraryController>();
    final bookId = _itemOf(controller)?.book.id;
    if (!mounted || bookId == null) return;
    try {
      final stats = await controller.repository.bookDetailStats(bookId);
      if (mounted &&
          _itemOf(context.read<LibraryController>())?.book.id == bookId) {
        setState(() => _stats = stats);
      }
    } catch (_) {
      // Stats are informative only; the page works without them.
    }
  }

  BookShelfItem? _itemOf(LibraryController controller) =>
      controller.allItems.where((e) => e.book.id == widget.bookId).firstOrNull;

  Future<void> _readItem(BookShelfItem item) async {
    widget.onRead(item);
  }

  Future<void> _edit() async {
    final controller = context.read<LibraryController>();
    final item = _itemOf(controller);
    if (item == null || _busy) return;
    final saved = await showMoliSheet<bool>(
      context: context,
      builder: (_) => _EditBookSheet(item: item),
    );
    if (saved == true && mounted) {
      showMoliSnackBar(context, '已更新书籍信息');
      await _loadStats();
    }
  }

  Future<void> _delete(BookShelfItem item) async {
    if (_busy) return;
    final controller = context.read<LibraryController>();
    final confirmed = await confirmDeleteBook(context, item, stats: _stats);
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      await controller.deleteBook(item.book.id);
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        showMoliSnackBar(context, '移除失败，书籍仍在书架上，请重试。');
      }
      return;
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  /// Top-right 功能收纳键 (1.0.10): the former shelf long-press
  /// drawer, moved whole into the detail page — read, edit
  /// title/author/cover, pin/unpin, remove. （书籍详情 itself is
  /// this page, so it is the one drawer entry not repeated.)
  /// The sheet returns an action string and the work runs after
  /// it closes, so the edit sheet / delete dialog never stack on
  /// top of this sheet. Entrance/exit is the framework modal
  /// sheet transition via [showMoliSheet], same as every drawer.
  Future<void> _showActions(BookShelfItem item) async {
    if (_busy) return;
    final controller = context.read<LibraryController>();
    final action = await showMoliSheet<String>(
      context: context,
      builder: (_) => _BookActionsSheet(
        item: item,
        pinned: controller.isPinned(item.book.id),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'read':
        await _readItem(item);
      case 'edit':
        await _edit();
      case 'pin':
        controller.togglePin(item.book.id);
        if (mounted) {
          showMoliSnackBar(
            context,
            controller.isPinned(item.book.id)
                ? '已置顶《${item.book.title}》'
                : '已取消置顶',
          );
        }
      case 'delete':
        await _delete(item);
    }
  }

  /// 目录 (1.0.16): the same chapter metas the reader's contents
  /// sheet reads (`LibraryRepository.getChapterMetas`), shown in
  /// the shared [showMoliSheet] drawer — the reader's own
  /// `_ChaptersSheet` is private to reader_screen.dart, so the
  /// list below mirrors its 卷/章 layering and current-chapter
  /// highlight instead of forking the data path. Picking a
  /// chapter opens the reader positioned at it.
  Future<void> _openToc(BookShelfItem item, {int initialTab = 0}) async {
    if (_busy || _openingToc) return;
    final controller = context.read<LibraryController>();
    // Internal guard only, no setState: toggling it rebuilt the
    // page and disabled-styled the capsules for one frame —
    // the 目录 tap flash (1.0.17 device report).
    _openingToc = true;
    final List<ChapterMeta> metas;
    try {
      metas = await controller.repository.getChapterMetas(item.book.id);
    } catch (_) {
      _openingToc = false;
      if (mounted) {
        showMoliSnackBar(context, '目录读取失败，请重试。');
      }
      return;
    }
    _openingToc = false;
    if (!mounted) return;
    // The user may have left (or opened the reader) while the
    // metas loaded; never stack the sheet over another page.
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (metas.isEmpty) {
      showMoliSnackBar(context, '这本书暂无目录');
      return;
    }
    // 1.0.17: the reader's own ContentsSheet verbatim
    // (目录|书签|划线|笔记) — same component, style and
    // features as inside the reader; picks open the reader at
    // the chapter / bookmark / highlight anchor.
    String titleAt(int index) {
      if (index < 0 || index >= metas.length) return item.book.title;
      final title = metas[index].title.trim();
      return title.isEmpty ? item.book.title : title;
    }

    final readerSettings = ReaderSettings.decode(
      await controller.repository.getSetting('reader_settings'),
    );
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    await showMoliSheet<void>(
      context: context,
      builder: (_) => ContentsSheet(
        initialTab: initialTab,
        tocDescending: readerSettings.tocDescending,
        onTocOrderChanged: (descending) {
          // Persist through the same reader_settings JSON the
          // reader uses (1.0.33), re-reading first so a toggle
          // here never reverts typography changed meanwhile.
          () async {
            final current = ReaderSettings.decode(
              await controller.repository.getSetting('reader_settings'),
            );
            await controller.repository.setSetting(
              'reader_settings',
              current.copyWith(tocDescending: descending).encode(),
            );
          }();
        },
        metas: metas,
        // Unread books highlight nothing: chapter 0 is not yet
        // "current" just because it is first.
        currentIndex: item.progress?.chapterIndex ?? -1,
        repository: controller.repository,
        book: item.book,
        chapterTitleAt: titleAt,
        onSelectChapter: (chapter) {
          if (mounted) _openReaderAtChapter(item, chapter);
        },
        onSelectBookmark: (b) {
          if (mounted) {
            _openReaderAtChapter(
              item,
              b.chapterIndex,
              block: b.blockIndex,
              offset: b.charOffset,
            );
          }
        },
        onSelectHighlight: (h) {
          if (mounted) {
            _openReaderAtChapter(
              item,
              h.chapterIndex,
              block: h.blockIndex,
              offset: h.startOffset,
            );
          }
        },
      ),
    );
  }

  /// Chapter pick from 目录: hand it to the caller's reader entry
  /// when wired, else open the reader here exactly like the
  /// shelf does from this page — plain push (one framework
  /// transition, back returns to this detail page), `initialChapter`
  /// positioning, rebind-source hook, and a shelf reload once
  /// the reader closes so progress is fresh. The controller is
  /// captured before this page is covered.
  Future<void> _openReaderAtChapter(
    BookShelfItem item,
    int chapter, {
    int? block,
    int? offset,
  }) async {
    final onReadChapter = widget.onReadChapter;
    if (onReadChapter != null) {
      onReadChapter(item, chapter, block: block, offset: offset);
      return;
    }
    final controller = context.read<LibraryController>();
    hideMoliSnackBar(context);
    await Navigator.of(context).push<void>(
      MoliPageRoute<void>(
        builder: (_) => ReaderScreen(
          book: item.book,
          repository: controller.repository,
          initialChapter: chapter,
          initialBlock: block,
          initialOffset: offset,
          onReselectSource: () => controller.rebindBookSource(item.book.id),
        ),
      ),
    );
    try {
      await controller.reload();
    } catch (_) {
      // Shelf refresh is best-effort once the reader has closed.
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<LibraryController>();
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final item = _itemOf(controller);
    if (item == null) {
      // Deleted elsewhere while open: leave quietly.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      });
      return Scaffold(backgroundColor: scheme.surface);
    }
    final book = item.book;
    final stats = _stats;
    final percent = (item.fraction * 100).round();
    final status = item.isFinished
        ? '已读完'
        : item.isUnread
        ? '还未开始'
        : '已读 $percent%';

    final insets = MediaQuery.paddingOf(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: _onScrollNotification,
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                22,
                insets.top + 70,
                22,
                // Clearance for the floating capsule row.
                insets.bottom + 166,
              ),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        RepaintBoundary(
                          child: _DetailHero(
                            title: book.title,
                            author: book.author,
                            overline: book.format == 'extension'
                                ? '扩展书籍'
                                : '本地藏书 · ${book.format.toUpperCase()}',
                            coverSeed: book.id,
                            coverBytes: controller.coverFor(item),
                          ),
                        ),
                        const SizedBox(height: 26),
                        Divider(
                          height: 1,
                          thickness: 0.8,
                          color: semantic.hairline,
                        ),
                        const SizedBox(height: 18),
                        RepaintBoundary(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _ReadingProgress(
                                item: item,
                                status: status,
                                chapterTitle: stats?.currentChapterTitle,
                              ),
                              const SizedBox(height: 22),
                              _StatsStrip(
                                tiles: [
                                  ('字数', formatWordCount(book.totalWords)),
                                  (
                                    '章节',
                                    stats != null
                                        ? '${stats.chapterCount} 章'
                                        : '…',
                                  ),
                                  ('进度', item.isUnread ? '未读' : '$percent%'),
                                  (
                                    '划线',
                                    stats == null
                                        ? '…'
                                        : '${stats.highlightCount} 条',
                                  ),
                                  (
                                    '笔记',
                                    stats == null
                                        ? '…'
                                        : '${stats.noteCount} 条',
                                  ),
                                  (
                                    '书签',
                                    stats == null
                                        ? '…'
                                        : '${stats.bookmarkCount} 个',
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 18),
                        _DetailTextLink(
                          key: const ValueKey('detail-bookmarks-link'),
                          icon: Icons.bookmark_border_rounded,
                          label: '查看书签',
                          onTap: _busy
                              ? null
                              : () => _openToc(item, initialTab: 1),
                        ),
                        Divider(
                          height: 1,
                          thickness: 0.8,
                          color: semantic.hairline,
                        ),
                        _DetailTextLink(
                          key: const ValueKey('detail-edit-link'),
                          icon: Icons.edit_outlined,
                          label: '编辑书籍',
                          onTap: _busy ? null : _edit,
                        ),
                        const SizedBox(height: 20),
                        Divider(
                          height: 1,
                          thickness: 0.8,
                          color: semantic.hairline,
                        ),
                        const SizedBox(height: 18),
                        _DetailColophon(book: book),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 上下边缘模糊带（与「我的」页/MoliFloatingScaffold 同高：
          // top insets.top+150 / bottom insets.bottom+110），内容从
          // 悬浮标题与底胶囊下滚过时渐隐；滚动中关 blur 只留 tint。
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
          // Floating capsules: 目录 + 阅读， the local book row.
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Semantics(
                          button: true,
                          label: '已在书架，点击移除',
                          child: Material(
                            color: scheme.primary,
                            shape: const CircleBorder(),
                            elevation: 6,
                            shadowColor: scheme.shadow.withValues(alpha: 0.25),
                            child: InkWell(
                              key: const ValueKey('detail-shelf-circle'),
                              customBorder: const CircleBorder(),
                              onTap: _busy ? null : () => _delete(item),
                              child: SizedBox(
                                width: 52,
                                height: 52,
                                child: Icon(
                                  Icons.bookmark_rounded,
                                  size: 24,
                                  color: scheme.onPrimary,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            _buildTocCapsule(item),
                            const SizedBox(width: 12),
                            Expanded(child: _buildReadCapsule(item)),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Row(
                  children: [
                    MoliFloatingButton(
                      icon: Icons.arrow_back_rounded,
                      tooltip: '返回书架',
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    // 标题 hug 药丸居中：两侧 48 圆钮等宽，药丸在
                    // 中间 Expanded 内居中，恒在屏幕中心轴上。
                    Expanded(
                      child: Center(
                        child: MoliFloatingCapsule(
                          hugWidth: true,
                          alignment: Alignment.center,
                          child: ExcludeSemantics(
                            child: Text(
                              '书籍详情',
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
                      ),
                    ),
                    MoliFloatingButton(
                      icon: Icons.more_horiz_rounded,
                      tooltip: '书籍功能',
                      onPressed: _busy ? null : () => _showActions(item),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTocCapsule(BookShelfItem item) {
    return ConstrainedBox(
      // Bounds the capsule so its label can ellipsise instead of
      // overflowing on a narrow screen at large font scales.
      constraints: const BoxConstraints(maxWidth: 180),
      child: _DetailCapsuleButton(
        key: const ValueKey('detail-toc-button'),
        icon: Icons.list_rounded,
        label: '目录',
        onPressed: _busy ? null : () => _openToc(item),
      ),
    );
  }

  Widget _buildReadCapsule(BookShelfItem item) {
    return _DetailCapsuleButton(
      key: const ValueKey('detail-read-button'),
      icon: Icons.chrome_reader_mode_outlined,
      label: item.isUnread ? '开始阅读' : '继续阅读',
      filled: true,
      onPressed: _busy ? null : () => _readItem(item),
    );
  }
}

/// One standalone floating capsule for the detail page's bottom
/// row (1.0.16): solid fill, own [MoliShadow.floating] shadow,
/// hairline border on the neutral 目录 capsule, primary fill on
/// 阅读. The label is [Flexible] with ellipsis so a 320dp screen
/// at large font scales shrinks text instead of overflowing;
/// the touch target stays 52 tall (>= 48dp) either way.
class _DetailCapsuleButton extends StatelessWidget {
  const _DetailCapsuleButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.filled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final enabled = onPressed != null;
    final background = filled
        ? (enabled ? scheme.primary : scheme.surfaceContainerHighest)
        : semantic.card;
    final foreground = filled
        ? (enabled
              ? scheme.onPrimary
              : scheme.onSurface.withValues(alpha: 0.38))
        : (enabled
              ? scheme.onSurface
              : scheme.onSurface.withValues(alpha: 0.38));
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: MoliRadius.pillBorder,
          boxShadow: MoliShadow.floating(Theme.of(context).brightness),
        ),
        child: Material(
          color: background,
          shape: RoundedRectangleBorder(
            borderRadius: MoliRadius.pillBorder,
            side: BorderSide(
              color: filled ? background : semantic.hairline,
              width: 0.8,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: MoliSpace.touchTarget,
                minHeight: 52,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, size: 20, color: foreground),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: MoliType.sans(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: foreground,
                          height: 1.1,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Editorial masthead for the detail page (1.1.0): a large
/// clothbound cover beside an overline / serif title / author
/// stack. The cover sits above the words at narrow widths or
/// large text scales (320dp @ 2x) so neither column is squeezed.
class _DetailHero extends StatelessWidget {
  const _DetailHero({
    required this.title,
    required this.author,
    required this.overline,
    required this.coverSeed,
    required this.coverBytes,
  });

  final String title;
  final String author;
  final String overline;
  final String coverSeed;
  final Uint8List? coverBytes;

  Widget _cover(BuildContext context, double width, double height) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        boxShadow: MoliShadow.floating(Theme.of(context).brightness),
      ),
      child: SizedBox(
        width: width,
        height: height,
        child: BookCover(
          title: title,
          author: author,
          seed: coverSeed,
          imageBytes: coverBytes,
          borderRadius: BorderRadius.circular(10),
        ),
      ),
    );
  }

  Widget _words(BuildContext context, {required bool centered}) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final align = centered ? TextAlign.center : TextAlign.start;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Text(
          overline,
          textAlign: align,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: MoliType.sans(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            letterSpacing: 2,
            height: 1.4,
            color: semantic.accent,
          ),
        ),
        const SizedBox(height: 12),
        Semantics(
          header: true,
          child: Text(
            title,
            textAlign: align,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: MoliType.serif(
              fontSize: 21,
              fontWeight: FontWeight.w700,
              height: 1.32,
              color: scheme.onSurface,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          author,
          textAlign: align,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: MoliType.sans(
            fontSize: 13.5,
            height: 1.5,
            letterSpacing: 0.3,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        Container(
          width: 28,
          height: 2,
          decoration: BoxDecoration(
            color: semantic.accent,
            borderRadius: BorderRadius.circular(1),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(1);
        final stacked = constraints.maxWidth < 330 || scale >= 1.4;
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: _cover(context, 96, 132)),
              const SizedBox(height: 24),
              _words(context, centered: true),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _cover(context, 96, 132),
            const SizedBox(width: 16),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: _words(context, centered: false),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Reading-progress band: overline label, a serif status on the
/// right, the same thin progress track as before, then one quiet
/// line about where the reader stopped (1.1.0).
class _ReadingProgress extends StatelessWidget {
  const _ReadingProgress({
    required this.item,
    required this.status,
    required this.chapterTitle,
  });

  final BookShelfItem item;
  final String status;
  final String? chapterTitle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final finished = item.isFinished;
    final unread = item.isUnread;
    final reading = item.isReading;
    final fraction = item.fraction;
    final caption = finished
        ? '已读至最后一页，随时可以重温。'
        : unread
        ? '尚未翻开。从第一页开始，慢慢读。'
        : chapterTitle == null
        ? '从上次停下的地方继续。'
        : '读到 · $chapterTitle';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                '阅读进度',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: MoliType.sans(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.6,
                  height: 1.3,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              status,
              style: MoliType.sans(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: reading ? scheme.primary : scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: unread ? 0 : fraction,
            minHeight: 4,
            backgroundColor: scheme.outlineVariant.withValues(alpha: 0.55),
            valueColor: AlwaysStoppedAnimation(scheme.primary),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          caption,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: MoliType.serif(
            fontSize: 13.5,
            height: 1.6,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// Six numbers as an open editorial grid: hairlines instead of
/// tiles, serif figures over small tracked labels. Still 3 columns
/// on a phone and 2 at very large text scales (same count as the
/// old card grid, no boxes).
class _StatsStrip extends StatelessWidget {
  const _StatsStrip({required this.tiles});

  final List<(String, String)> tiles;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final columns = scale > 1.6 ? 2 : 3;
    final rows = <List<(String, String)>>[];
    for (var i = 0; i < tiles.length; i += columns) {
      final end = i + columns < tiles.length ? i + columns : tiles.length;
      rows.add(tiles.sublist(i, end));
    }
    // Fixed row height instead of IntrinsicHeight: intrinsic passes
    // re-layout every cell while the page scrolls or the sync notice
    // rebuilds. 74dp covers the 14/14 padding plus two text lines at
    // scale 1.0 and grows with the text scale.
    final rowHeight = 30.0 + 44.0 * scale;
    return Column(
      children: [
        for (var r = 0; r < rows.length; r++) ...[
          if (r > 0)
            Divider(height: 1, thickness: 0.8, color: semantic.hairline),
          SizedBox(
            height: rowHeight,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var c = 0; c < columns; c++) ...[
                  if (c > 0)
                    VerticalDivider(
                      width: 1,
                      thickness: 0.8,
                      color: semantic.hairline,
                    ),
                  Expanded(
                    child: c < rows[r].length
                        ? _StatCell(
                            label: rows[r][c].$1,
                            value: rows[r][c].$2,
                            firstInRow: c == 0,
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _StatCell extends StatelessWidget {
  const _StatCell({
    required this.label,
    required this.value,
    required this.firstInRow,
  });

  final String label;
  final String value;
  final bool firstInRow;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(firstInRow ? 0 : 14, 14, 8, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: MoliType.serif(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              height: 1.25,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: MoliType.sans(
              fontSize: 11.5,
              letterSpacing: 0.8,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// Open text action row for the detail page (1.1.0): a hairline
/// separates the entries, no boxed cards. Whole row is the tap
/// target (minimum 48dp) and carries a button semantic label.
class _DetailTextLink extends StatelessWidget {
  const _DetailTextLink({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final enabled = onTap != null;
    final foreground = enabled
        ? scheme.onSurface
        : scheme.onSurface.withValues(alpha: 0.38);
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: InkWell(
        borderRadius: MoliRadius.smallBorder,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: MoliSpace.touchTarget),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 18,
                  color: enabled ? semantic.accent : foreground,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: MoliType.sans(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: foreground,
                    ),
                  ),
                ),
                Icon(
                  Icons.arrow_forward_rounded,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Colophon-style book file facts (1.1.0). The local model has no
/// blurb/description field, so the page closes with real archive
/// facts rather than invented prose: file name, added date, and
/// the original path when the book references one.
class _DetailColophon extends StatelessWidget {
  const _DetailColophon({required this.book});

  final Book book;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final labelStyle = MoliType.sans(
      fontSize: 11.5,
      fontWeight: FontWeight.w600,
      letterSpacing: 1.2,
      height: 1.7,
      color: scheme.onSurfaceVariant,
    );
    final valueStyle = MoliType.sans(
      fontSize: 12,
      height: 1.7,
      color: scheme.onSurfaceVariant,
    );
    final items = <(String, String)>[
      ('文件', book.fileName),
      ('导入', moliDateLabelMs(book.addedAt)),
      if (book.sourcePath != null && book.sourcePath!.isNotEmpty)
        ('来源', book.sourcePath!),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '书籍档案',
          style: MoliType.overline.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        for (final (label, value) in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: '$label　', style: labelStyle),
                  TextSpan(text: value, style: valueStyle),
                ],
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }
}

/// Edit title / author / cover. Cover changes are staged locally
/// (picked bytes previewed, or "restore generated") and only
/// applied on save, so cancelling leaves the book untouched.
class _EditBookSheet extends StatefulWidget {
  const _EditBookSheet({required this.item});

  final BookShelfItem item;

  @override
  State<_EditBookSheet> createState() => _EditBookSheetState();
}

class _EditBookSheetState extends State<_EditBookSheet> {
  late final _titleController = TextEditingController(
    text: widget.item.book.title,
  );
  late final _authorController = TextEditingController(
    text: widget.item.book.author,
  );
  Uint8List? _pickedCover;
  String? _pickedMime;
  bool _clearCover = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _titleController.dispose();
    _authorController.dispose();
    super.dispose();
  }

  Future<void> _pickCover() async {
    final controller = context.read<LibraryController>();
    try {
      final picked = await controller.pickCoverImage();
      if (picked == null || !mounted) return;
      setState(() {
        _pickedCover = picked.bytes;
        _pickedMime = picked.mimeType;
        _clearCover = false;
        _error = null;
      });
    } on CoverPickException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = '无法读取所选图片，请换一张试试。');
    }
  }

  Future<void> _save() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '书名不能为空。');
      return;
    }
    final controller = context.read<LibraryController>();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await controller.updateBookMetadata(
        widget.item.book.id,
        title: title,
        author: _authorController.text,
      );
      if (_pickedCover != null) {
        await controller.updateBookCover(
          widget.item.book.id,
          bytes: _pickedCover!,
          mimeType: _pickedMime ?? 'image/jpeg',
        );
      } else if (_clearCover) {
        await controller.clearBookCover(widget.item.book.id);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存失败，请重试。';
        });
      }
      return;
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<LibraryController>();
    final scheme = Theme.of(context).colorScheme;
    final book = widget.item.book;
    final previewBytes = _clearCover
        ? null
        : (_pickedCover ?? controller.coverFor(widget.item));
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '编辑书籍信息',
            style: MoliType.serif(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 80,
                height: 120,
                child: BookCover(
                  title: _titleController.text.trim().isEmpty
                      ? book.title
                      : _titleController.text.trim(),
                  author: _authorController.text.trim(),
                  seed: book.id,
                  imageBytes: previewBytes,
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _saving ? null : _pickCover,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 48),
                      ),
                      icon: const Icon(Icons.image_outlined, size: 18),
                      label: const Text('更换封面'),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: _saving
                          ? null
                          : () => setState(() {
                              _pickedCover = null;
                              _pickedMime = null;
                              _clearCover = true;
                            }),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 48),
                      ),
                      child: const Text('恢复默认封面'),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _titleController,
            enabled: !_saving,
            maxLines: 2,
            minLines: 1,
            textInputAction: TextInputAction.next,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: '书名',
              hintText: '输入书名',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _authorController,
            enabled: !_saving,
            maxLines: 1,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _save(),
            decoration: const InputDecoration(
              labelText: '作者',
              hintText: '输入作者（留空为佚名）',
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: MoliType.sans(fontSize: 13, color: scheme.error),
            ),
          ],
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: TextButton(
                  onPressed: _saving
                      ? null
                      : () => Navigator.of(context).pop(false),
                  style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
                  child: const Text('取消'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: _saving ? null : _save,
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                  child: Text(_saving ? '保存中…' : '保存'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The collected book actions behind the detail page's top-right
/// 功能收纳键 (1.0.10) — every entry of the former shelf
/// long-press drawer except 书籍详情 (this page itself). Pops with
/// the chosen action string; see [_BookDetailScreenState].
class _BookActionsSheet extends StatelessWidget {
  const _BookActionsSheet({required this.item, required this.pinned});

  final BookShelfItem item;
  final bool pinned;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final book = item.book;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        MoliSpace.xl,
        MoliSpace.lg,
        MoliSpace.xl,
        MoliSpace.xl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            book.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: MoliType.serif(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
              height: 1.35,
            ),
          ),
          const SizedBox(height: MoliSpace.xs),
          Text(
            book.author,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: MoliType.sans(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: MoliSpace.lg),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop('read'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, MoliSpace.touchTarget),
            ),
            icon: const Icon(Icons.chrome_reader_mode_outlined, size: 20),
            label: Text(item.isUnread ? '开始阅读' : '继续阅读'),
          ),
          const SizedBox(height: MoliSpace.sm),
          MoliActionRow(
            icon: Icons.edit_outlined,
            title: '编辑书名 / 作者 / 封面',
            onTap: () => Navigator.of(context).pop('edit'),
          ),
          MoliActionRow(
            icon: pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
            title: pinned ? '取消置顶' : '置顶到书架前面',
            onTap: () => Navigator.of(context).pop('pin'),
          ),
          MoliActionRow(
            icon: Icons.delete_outline_rounded,
            title: '移除这本书',
            destructive: true,
            onTap: () => Navigator.of(context).pop('delete'),
          ),
        ],
      ),
    );
  }
}
