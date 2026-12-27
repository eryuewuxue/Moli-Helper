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
import '../../widgets/moli_floating_page.dart';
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
    final caption = item.isFinished
        ? '已读至最后一页，随时可以重温。'
        : item.isUnread
        ? '尚未翻开。从第一页开始，慢慢读。'
        : stats?.currentChapterTitle == null
        ? '从上次停下的地方继续。'
        : '读到 · ${stats!.currentChapterTitle}';

    // 与扩展详情同一共享骨架（MoliBookDetailScaffold）：封面+书名+
    // 元信息行、底栏目录/阅读+圆形书架键完全一致；本地特有的
    // 阅读进度/统计/书签/编辑/档案以扩展页的分区形态注入。
    return MoliBookDetailScaffold(
      cover: BookCover(
        title: book.title,
        author: book.author,
        seed: book.id,
        imageBytes: controller.coverFor(item),
        borderRadius: BorderRadius.circular(10),
      ),
      title: book.title,
      metaLines: [
        [
          book.author,
          book.format == 'extension'
              ? '扩展书籍'
              : '本地藏书 · ${book.format.toUpperCase()}',
          formatWordCount(book.totalWords),
        ].join(' · '),
        [if (stats != null) '共 ${stats.chapterCount} 章', status].join(' · '),
      ],
      sourceLine: '来源：本地书架',
      busy: _busy,
      onShelf: true,
      shelfKey: const ValueKey('detail-shelf-circle'),
      onShelfTap: () => _delete(item),
      tocKey: const ValueKey('detail-toc-button'),
      onToc: () => _openToc(item),
      readKey: const ValueKey('detail-read-button'),
      readLabel: item.isUnread ? '开始阅读' : '继续阅读',
      onRead: () => _readItem(item),
      moreKey: const ValueKey('detail-more-button'),
      moreTooltip: '书籍功能',
      onMore: () => _showActions(item),
      children: [
        const SizedBox(height: 16),
        Text(caption, style: const TextStyle(height: 1.6)),
        const SizedBox(height: 20),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('detail-bookmarks-link'),
              onPressed: _busy ? null : () => _openToc(item, initialTab: 1),
              icon: const Icon(Icons.bookmark_border_rounded, size: 18),
              label: const Text('查看书签'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('detail-edit-link'),
              onPressed: _busy ? null : _edit,
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('编辑书籍'),
            ),
          ],
        ),
        MoliBookDetailSection(
          title: '阅读进度',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: item.isUnread ? 0 : item.fraction,
                  minHeight: 4,
                  backgroundColor: scheme.outlineVariant.withValues(
                    alpha: 0.55,
                  ),
                  valueColor: AlwaysStoppedAnimation(scheme.primary),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                [
                  '进度 ${item.isUnread ? '未读' : '$percent%'}',
                  '章节 ${stats != null ? '${stats.chapterCount} 章' : '…'}',
                  '划线 ${stats != null ? '${stats.highlightCount} 条' : '…'}',
                  '笔记 ${stats != null ? '${stats.noteCount} 条' : '…'}',
                  '书签 ${stats != null ? '${stats.bookmarkCount} 个' : '…'}',
                ].join(' · '),
                style: const TextStyle(height: 1.6),
              ),
            ],
          ),
        ),
        MoliBookDetailSection(
          title: '书籍档案',
          child: _DetailColophon(book: book),
        ),
      ],
    );
  }
}

/// 共享书籍详情骨架：书架详情（[BookDetailScreen]）与扩展详情
/// （ExtensionDetailPage）共用同一组件、同一形态——悬浮标题
/// 「详情」+ 右上多功能圆钮、左封面（96×132）右书名/元信息行/
/// 来源行、底栏圆形书架键 + 目录胶囊 + 主色阅读胶囊。两页只
/// 注入各自数据、动作与正文分区，不再各画一套。
class MoliBookDetailScaffold extends StatelessWidget {
  const MoliBookDetailScaffold({
    super.key,
    required this.cover,
    required this.title,
    required this.metaLines,
    this.sourceLine,
    required this.children,
    required this.busy,
    required this.onShelf,
    required this.shelfKey,
    required this.onShelfTap,
    required this.tocKey,
    required this.onToc,
    required this.readKey,
    required this.readLabel,
    required this.onRead,
    required this.moreKey,
    required this.onMore,
    this.moreTooltip = '更多功能',
  });

  /// 封面（骨架统一裁成 96×132、圆角 10）。
  final Widget cover;
  final String title;

  /// 书名下的元信息行（作者/类型/字数、最新章节/进度等）。
  final List<String> metaLines;

  /// 灰色来源行（如「来源：某扩展」「来源：本地书架」）。
  final String? sourceLine;

  /// 头部以下的正文分区（简介/按钮/分区/进度/档案等）。
  final List<Widget> children;

  final bool busy;

  /// 圆形书架键状态：已在书架（主色实心）/ 未加入（描边）。
  final bool onShelf;
  final Key shelfKey;
  final VoidCallback onShelfTap;

  final Key tocKey;
  final VoidCallback onToc;
  final Key readKey;
  final String readLabel;
  final VoidCallback onRead;
  final Key moreKey;
  final VoidCallback onMore;
  final String moreTooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MoliFloatingScaffold(
      title: '详情',
      trailing: [
        MoliFloatingButton(
          key: moreKey,
          icon: Icons.more_horiz_rounded,
          tooltip: moreTooltip,
          onPressed: busy ? null : onMore,
        ),
      ],
      // 底栏：圆形书架键（阅读胶囊上方右侧）+ 目录胶囊 + 阅读胶囊。
      bottomBar: Opacity(
        opacity: busy ? 0.55 : 1,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Semantics(
              button: true,
              label: onShelf ? '已在书架，点击移除' : '加入书架',
              child: Material(
                color: onShelf ? scheme.primary : scheme.surface,
                shape: CircleBorder(
                  side: BorderSide(
                    color: onShelf ? scheme.primary : scheme.outlineVariant,
                  ),
                ),
                elevation: 6,
                shadowColor: scheme.shadow.withValues(alpha: 0.25),
                child: InkWell(
                  key: shelfKey,
                  customBorder: const CircleBorder(),
                  onTap: busy ? null : onShelfTap,
                  child: SizedBox(
                    width: 52,
                    height: 52,
                    child: Icon(
                      onShelf
                          ? Icons.bookmark_rounded
                          : Icons.bookmark_add_outlined,
                      size: 24,
                      color: onShelf ? scheme.onPrimary : scheme.onSurface,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                // 目录胶囊限宽、阅读胶囊占余宽；标签 Flexible 省略，
                // 320dp 大字号不溢出（MoliFloatingButton 内 Row
                // 非 Flexible，大字号会撑爆底栏）。
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 150),
                  child: _DetailBottomCapsule(
                    key: tocKey,
                    icon: Icons.list_rounded,
                    label: '目录',
                    onPressed: busy ? null : onToc,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _DetailBottomCapsule(
                    key: readKey,
                    icon: Icons.chrome_reader_mode_outlined,
                    label: readLabel,
                    filled: true,
                    onPressed: busy ? null : onRead,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      // SingleChildScrollView 全构建：详情正文量级小（目录已走
      // 阅读器抽屉、无平铺章节），大字号下入口不因懒构建缺失。
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          16,
          MoliFloatingScaffold.topPadding(context),
          16,
          MoliFloatingScaffold.bottomPadding(context, hasBar: true) + 30,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 头部：常规尺寸左封面右书名/元信息（扩展详情原样）；
            // 窄屏或大字号时上下堆叠，两页同此规则，避免元信息
            // 被挤成多行。
            LayoutBuilder(
              builder: (context, constraints) {
                final scale = MediaQuery.textScalerOf(context).scale(1);
                final stacked = constraints.maxWidth < 330 || scale >= 1.4;
                final coverBox = SizedBox(
                  width: 96,
                  height: 132,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: cover,
                  ),
                );
                final words = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: MoliType.serif(
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    for (final line in metaLines)
                      if (line.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(line),
                      ],
                    if (sourceLine != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        sourceLine!,
                        style: TextStyle(color: scheme.outline),
                      ),
                    ],
                  ],
                );
                if (stacked) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [coverBox, const SizedBox(height: 16), words],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    coverBox,
                    const SizedBox(width: 16),
                    Expanded(child: words),
                  ],
                );
              },
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// 底栏胶囊（目录/阅读）：与 MoliFloatingButton 同一悬浮外观
/// （卡面/主色、发丝边、悬浮阴影、48 高），标签可省略收缩。
class _DetailBottomCapsule extends StatelessWidget {
  const _DetailBottomCapsule({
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
      child: Tooltip(
        message: label,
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
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, size: 21, color: foreground),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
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
      ),
    );
  }
}

/// 详情正文分区（两页共用）：serif 16 分区标题 + 内容，
/// 与扩展详情的 sections 同一形态。
class MoliBookDetailSection extends StatelessWidget {
  const MoliBookDetailSection({
    super.key,
    required this.title,
    required this.child,
  });

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 24),
        Text(
          title,
          style: MoliType.serif(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        child,
      ],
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
