import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../core/reader_settings.dart';
import '../../data/browse_history.dart';
import '../../data/library_repository.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_buttons.dart';
import '../extensions/extension_cover_image.dart';
import '../extensions/extension_detail_cards.dart';
import '../extensions/extension_html_area.dart';
import '../extensions/extension_open_url.dart';
import '../extensions/extension_screens.dart' show ExtensionPlusPage;
import '../extensions/extension_store.dart';
import '../reader/contents_sheet.dart';
import '../reader/comic_reader_screen.dart';
import '../reader/reader_screen.dart';
import '../reader/change_source.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_loading.dart';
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

/// 书架详情与扩展详情共用的右上多功能菜单：同一抽屉形态
/// （[MoliMenuSheet]）、同一项序——开始/继续阅读、刷新详情与
/// 目录（仅扩展书）、复制链接（仅扩展书）、编辑书籍、置顶/
/// 取消置顶、加入/移除书架。返回动作字符串
/// `read|refresh|copy|edit|pin|shelf`，抽屉关闭后由调用方
/// 执行，编辑抽屉/删除确认不与本抽屉叠层。
///
/// 扩展详情未入架时没有可编辑/置顶的书架行，传
/// [showEdit]/[showPin] 为 false 隐藏对应项；[onShelf] 决定
/// 末项是加入还是移除，[pinned] 决定置顶项文案，
/// [readIsContinue] 决定首项是开始还是继续阅读。
Future<String?> showUnifiedBookMoreMenu(
  BuildContext context, {
  required String title,
  required bool isExtension,
  required bool onShelf,
  bool pinned = false,
  bool readIsContinue = false,
  bool showEdit = true,
  bool showPin = true,
  List<MoliMenuItem> extraItems = const [],
}) {
  return showMoliSheet<String>(
    context: context,
    builder: (ctx) => MoliMenuSheet(
      title: title,
      items: [
        MoliMenuItem(
          key: const ValueKey('book-more-read'),
          icon: Icons.chrome_reader_mode_outlined,
          label: readIsContinue ? '继续阅读' : '开始阅读',
          onTap: () => Navigator.pop(ctx, 'read'),
        ),
        if (isExtension)
          MoliMenuItem(
            key: const ValueKey('book-more-refresh'),
            icon: Icons.refresh_rounded,
            label: '刷新详情与目录',
            onTap: () => Navigator.pop(ctx, 'refresh'),
          ),
        if (isExtension)
          MoliMenuItem(
            key: const ValueKey('book-more-copy'),
            icon: Icons.link_rounded,
            label: '复制链接',
            onTap: () => Navigator.pop(ctx, 'copy'),
          ),
        if (showEdit)
          MoliMenuItem(
            key: const ValueKey('book-more-edit'),
            icon: Icons.edit_outlined,
            label: '编辑书籍',
            onTap: () => Navigator.pop(ctx, 'edit'),
          ),
        if (showPin)
          MoliMenuItem(
            key: const ValueKey('book-more-pin'),
            icon: pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
            label: pinned ? '取消置顶' : '置顶',
            onTap: () => Navigator.pop(ctx, 'pin'),
          ),
        ...extraItems,
        MoliMenuItem(
          key: const ValueKey('book-more-shelf'),
          icon: onShelf
              ? Icons.bookmark_remove_outlined
              : Icons.bookmark_add_outlined,
          label: onShelf ? '移除书架' : '加入书架',
          onTap: () => Navigator.pop(ctx, 'shelf'),
        ),
      ],
    ),
  );
}

/// 编辑书名/作者/封面抽屉（书架详情与扩展详情共用）：保存成功
/// 返回 true，取消返回 false/null。需要已入架的 [item]——
/// 扩展详情未入架时先入架拿到书架行再调。
Future<bool?> showEditBookSheet(BuildContext context, BookShelfItem item) {
  return showMoliSheet<bool>(
    context: context,
    builder: (_) => _EditBookSheet(item: item),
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

  // ---- 扩展书元数据（与扩展详情同源同形态）----
  // ext_book:<bookId> setting 里的 extensionId/item/chapters，
  // 入架/刷新时由 ExtensionStore.addToShelf 落盘。本地书恒空。
  // Provider<ExtensionStore> 取不到（测试/降级环境）时 store 为
  // null：元信息照常展示，按钮/刷新/复制降级提示，不崩。
  ExtensionStore? _extStore;
  ExtensionItem? _extItem;
  int? _extChapterCount;
  InstalledExtension? _extInstalled;
  List<ExtensionButton> _extButtons = const [];

  /// 目录后台刷新广播监听（batch140）：刷新落库后原位重载
  /// 章数/最新章/简介，不退出重进。
  ExtensionStore? _tocStore;
  final _prewarmToken = ExtensionPrewarmToken();

  void _onTocUpdated() {
    final update = _tocStore?.tocUpdates.value;
    if (!mounted || update == null || update.bookId != widget.bookId) {
      return;
    }
    unawaited(() async {
      try {
        await context.read<LibraryController>().reload();
      } catch (_) {}
      if (!mounted) return;
      await _loadExtensionMeta();
      await _loadStats();
    }());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // batch142: cached detail paints first; stats/meta loads
      // (and their rebuilds) wait for the entrance to settle.
      await waitForRouteTransition(context);
      if (!mounted) return;
      final browsed = _itemOf(context.read<LibraryController>());
      if (browsed != null) {
        unawaited(
          BrowseHistoryStore(context.read<LibraryController>().repository)
              .recordBook(browsed.book),
        );
      }
      unawaited(_loadStats());
      unawaited(_loadExtensionMeta());
    });
  }

  @override
  void dispose() {
    _prewarmToken.cancel();
    _tocStore?.tocUpdates.removeListener(_onTocUpdated);
    super.dispose();
  }

  /// 加载扩展书元数据与已安装扩展。任何一步失败都降级为
  /// 「只有书架行信息」，页面照常可用。
  Future<void> _loadExtensionMeta() async {
    final controller = context.read<LibraryController>();
    final item = _itemOf(controller);
    if (item == null || item.book.format != 'extension') return;
    ExtensionStore? store;
    try {
      store = Provider.of<ExtensionStore>(context, listen: false);
    } catch (_) {
      store = null;
    }
    String? extId;
    ExtensionItem? extItem;
    int? chapterCount;
    try {
      // 小 item 键优先：ext_book 大 meta 含全部章节，整包解码
      // 是详情打开掉帧之一。extId 从 bookId 前缀解析
      // （ext:<extensionId>:<itemId>，extensionId 不含冒号）。
      final parts = widget.bookId.split(':');
      if (parts.length >= 3 && parts.first == 'ext') extId = parts[1];
      final rawItem = await controller.repository.getSetting(
        'ext_item:${widget.bookId}',
      );
      if (rawItem != null && rawItem.isNotEmpty) {
        extItem = ExtensionItem.tryFromJson(jsonDecode(rawItem));
        chapterCount = await controller.repository.chapterCount(widget.bookId);
      } else {
        // 旧数据无小键：解码大 meta 一次。
        final raw = await controller.repository.getSetting(
          'ext_book:${widget.bookId}',
        );
        if (raw != null && raw.isNotEmpty) {
          final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
          extId = meta['extensionId'] as String? ?? extId;
          extItem = ExtensionItem.tryFromJson(meta['item']);
          final chapters = meta['chapters'];
          if (chapters is List) {
            chapterCount = chapters
                .where((c) => c is Map && c['isVolume'] != true)
                .length;
          }
        }
      }
    } catch (_) {
      // 元数据损坏/缺失：降级展示书架行信息。
    }
    InstalledExtension? installed;
    if (store != null && extId != null) {
      try {
        for (final e in await store.list()) {
          if (e.config.id == extId) {
            installed = e;
            break;
          }
        }
      } catch (_) {
        installed = null;
      }
    }
    var buttons = const <ExtensionButton>[];
    if (store != null && installed != null) {
      try {
        final runtime = store.runtimeFor(installed);
        await runtime.ensureLoaded();
        buttons = runtime.buttons
            .where((b) => b.place == 'detail.actions')
            .toList();
      } catch (_) {
        buttons = const [];
      }
    }
    if (!mounted) return;
    setState(() {
      _extStore = store;
      _extItem = extItem;
      _extChapterCount = chapterCount;
      _extInstalled = installed;
      _extButtons = buttons;
    });
    // 宝藏详情后台自动刷新目录（batch140）：缓存先行显示、
    // 打开不等网络，新章落库后经广播原位更新；失败保留
    // 旧目录不报错。冷却/去重在 ExtensionStore 内。
    if (store != null && installed != null && extItem != null) {
      if (!identical(_tocStore, store)) {
        _tocStore?.tocUpdates.removeListener(_onTocUpdated);
        _tocStore = store;
        store.tocUpdates.addListener(_onTocUpdated);
      }
      unawaited(store.refreshBookTocInBackground(widget.bookId));
      // 详情四容器预热（batch268）：后台解析扩展并取进度章
      // 内容进会话内存，点开始阅读直接命中；退出取消。
      final prewarmStore = store;
      final prewarmExt = installed;
      final prewarmItem = extItem;
      unawaited(() async {
        try {
          final metas = await controller.repository.getChapterMetas(
            widget.bookId,
          );
          if (metas.isEmpty) return;
          await prewarmStore.prewarmDetailChapter(
            prewarmExt,
            prewarmItem,
            [
              for (final m in metas)
                ExtensionChapter(
                  id: m.locator ?? '${m.index}',
                  title: m.title,
                  isVolume: m.isVolume,
                ),
            ],
            token: _prewarmToken,
          );
        } catch (_) {}
      }());
    }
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
    final saved = await showEditBookSheet(context, item);
    if (saved == true && mounted) {
      showMoliSnackBar(context, '已更新书籍信息');
      await _loadStats();
    }
  }

  Future<void> _delete(BookShelfItem item) async {
    if (_busy) return;
    final controller = context.read<LibraryController>();
    // 扩展书移除书架与扩展详情同一逻辑：移除+删缓存+删阅读
    // 进度与书籍档案，再进从头开始。扩展已卸载/元数据缺失时
    // 同样走此确认与清理，不降级本地删除。本地书仍走删除确认。
    if (item.book.format == 'extension') {
      final confirmed = await showMoliDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('移除书架？'),
          content: Text('《${item.book.title}》将从书架移除，缓存、阅读进度、书签与划线一并删除，再进从头开始。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('移除'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      if (_extStore != null && _extInstalled != null && _extItem != null) {
        await _extStore!.removeFromShelf(
          _extInstalled!.config.id,
          _extItem!.id,
        );
        controller.forgetRemovedBook(item.book.id);
        await controller.reload();
      } else {
        // 扩展/元数据不可用：controller.deleteBook 最终同走
        // repository.deleteBook，进度与档案清理结果一致。
        await controller.deleteBook(item.book.id);
      }
      if (mounted) Navigator.of(context).pop(true);
      return;
    }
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

  /// 刷新扩展书详情与目录：getDetail + getChapters 后走
  /// addToShelf 更新元数据/目录（已缓存正文按 locator 保留），
  /// 再重载书架行、统计与本页扩展元数据。目录为空时不落盘，
  /// 避免把已有目录刷没。
  Future<void> _refreshExtensionBook(BookShelfItem item) async {
    if (_busy) return;
    final store = _extStore;
    final ext = _extInstalled;
    final extItem = _extItem;
    if (store == null || ext == null || extItem == null) {
      showMoliSnackBar(context, '扩展信息不可用，无法刷新');
      return;
    }
    final controller = context.read<LibraryController>();
    setState(() => _busy = true);
    try {
      final detail = await store.getDetail(ext, extItem);
      final chapters = await store.getChapters(ext, detail);
      if (chapters.isEmpty) {
        if (mounted) showMoliSnackBar(context, '目录为空，已保留原目录');
        return;
      }
      await store.addToShelf(ext, detail, chapters);
      await controller.reload();
      await _loadExtensionMeta();
      await _loadStats();
      if (mounted) showMoliSnackBar(context, '已刷新详情与目录');
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '刷新失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 复制扩展书链接：item.extra.url 优先，否则 item.id（与
  /// 扩展详情右上菜单同一取法）。
  Future<void> _copyExtLink() async {
    final extItem = _extItem;
    if (extItem == null) {
      showMoliSnackBar(context, '暂无可复制的链接');
      return;
    }
    final link = '${extItem.extra['url'] ?? extItem.id}';
    await Clipboard.setData(ClipboardData(text: link));
    if (mounted) showMoliSnackBar(context, '链接已复制');
  }

  /// 扩展 detail.actions 按钮：emit button.tap，处理返回的
  /// toast / openUrl / copyText（与扩展详情同一契约）。
  Future<void> _tapExtButton(BookShelfItem item, ExtensionButton button) async {
    final store = _extStore;
    final ext = _extInstalled;
    final extItem = _extItem;
    if (store == null || ext == null || extItem == null || _busy) return;
    try {
      final result = await store.runtimeFor(ext).emit('button.tap', {
        'buttonId': button.id,
        'item': extItem.toJson(),
      });
      if (!mounted) return;
      if (result is Map) {
        final copied = await applyExtensionCopyAction(result);
        if (!mounted) return;
        final openUrl = extensionOpenUrlRequestOf(result);
        if (openUrl != null) {
          await openExtensionUrl(
            context,
            openUrl,
            baseUrl: extensionBaseUrlOf(ext.config),
            cookieProvider: (uri) =>
                store.runtimeFor(ext).cookieHeaderForUrl(uri.toString()),
            cookieSink: store.runtimeFor(ext).syncBrowserCookies,
          );
          if (!mounted) return;
        } else if (result['toast'] != null) {
          showMoliSnackBar(context, '${result['toast']}');
        } else if (copied != null) {
          showMoliSnackBar(context, '已复制');
        }
      }
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '操作失败：$e');
    }
  }

  /// 换源（详情页）：书架键上方圆钮入口，抽屉选来源，
  /// 成功后原位换成新来源详情（进度/书签已迁移）。
  Future<void> _openChangeSource(BookShelfItem item) async {
    if (_busy) return;
    if (item.book.format != 'extension' ||
        parseExtensionBookId(item.book.id) == null) {
      showMoliSnackBar(context, '本地书籍不能换源');
      return;
    }
    ExtensionStore store;
    try {
      store = _extStore ?? Provider.of<ExtensionStore>(context, listen: false);
    } catch (_) {
      store = ExtensionStore(context.read<LibraryController>().repository);
    }
    final controller = context.read<LibraryController>();
    final result = await showChangeSourceSheet(
      context,
      store: store,
      repository: controller.repository,
      book: item.book,
      currentChapterIndex: item.progress?.chapterIndex ?? 0,
      currentChapterTitle: _stats?.currentChapterTitle ?? '',
      type: _extInstalled?.config.type ?? 'book',
    );
    if (result == null || !mounted) return;
    await controller.reload();
    if (!mounted) return;
    // batch223：换到扩展+且它有自有页，进它自己的详情页；
    // 没设计页面才落软件默认详情（与其它入口一致）。
    final candidate = result.candidate;
    final plus =
        ExtensionStore.isPlus(candidate.extension) &&
        ExtensionStore.hasPlusPage(candidate.extension);
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      MoliPageRoute<void>(
        builder: (_) => plus
            ? ExtensionPlusPage(
                store: store,
                extension: candidate.extension,
                detailItem: candidate.item,
              )
            : BookDetailScreen(
                bookId: result.bookId,
                onRead: widget.onRead,
                onReadChapter: widget.onReadChapter,
              ),
      ),
    );
  }

  /// Top-right 功能收纳键：与扩展详情共用 [showUnifiedBookMoreMenu]
  /// （同一抽屉、同一项序）。抽屉返回动作字符串、关闭后才
  /// 执行，编辑抽屉/删除确认不与菜单叠层。本页已在书架，
  /// 末项恒为移除书架（走现有 [_delete] 二次确认）。
  Future<void> _showActions(BookShelfItem item) async {
    if (_busy) return;
    final controller = context.read<LibraryController>();
    final moreButtons = (_extStore != null && _extInstalled != null)
        ? await _extStore!.buttonsFor(_extInstalled!, 'detail.more')
        : const <ExtensionButton>[];
    if (!mounted) return;
    final action = await showUnifiedBookMoreMenu(
      context,
      title: item.book.title,
      isExtension: item.book.format == 'extension',
      onShelf: true,
      pinned: controller.isPinned(item.book.id),
      readIsContinue: !item.isUnread,
      extraItems: [
        for (final b in moreButtons)
          MoliMenuItem(
            key: ValueKey('ext-button-detail.more-${b.id}'),
            icon: Icons.extension_outlined,
            label: b.icon == null || b.icon!.isEmpty
                ? b.label
                : '${b.icon} ${b.label}',
            onTap: () => Navigator.pop(context, 'ext:${b.id}'),
          ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'read':
        await _readItem(item);
      case 'refresh':
        await _refreshExtensionBook(item);
      case 'copy':
        await _copyExtLink();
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
      case 'shelf':
        await _delete(item);
      default:
        if (action.startsWith('ext:') &&
            _extStore != null &&
            _extInstalled != null) {
          final b = moreButtons
              .where((x) => x.id == action.substring(4))
              .firstOrNull;
          if (b != null) {
            await tapExtensionButton(
              context,
              store: _extStore!,
              extension: _extInstalled!,
              button: b,
              item: _extItem,
            );
          }
        }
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
    _openingToc = true;
    // 先开抽屉后加载：目录骨架占位，内容到了原位替换；
    // 不再等 metas 读完才出抽屉（点哪进哪）。
    try {
      await showMoliSheet<void>(
        context: context,
        builder: (_) => MoliPendingLoaderSheet(
          title: item.book.title,
          load: () async {
            final metas = await controller.repository.getChapterMetas(
              item.book.id,
            );
            if (metas.isEmpty) throw StateError('这本书暂无目录');
            String titleAt(int index) {
              if (index < 0 || index >= metas.length) return item.book.title;
              final title = metas[index].title.trim();
              return title.isEmpty ? item.book.title : title;
            }

            final readerSettings = ReaderSettings.decode(
              await controller.repository.getSetting('reader_settings'),
            );
            return ContentsSheet(
              initialTab: initialTab,
              tocDescending: readerSettings.tocDescending,
              onTocOrderChanged: (descending) {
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
            );
          },
        ),
      );
    } finally {
      _openingToc = false;
    }
  }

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
    // 先导航后加载：立即进容器占位，类型解析在页内完成。
    await Navigator.of(context).push<void>(
      MoliPageRoute<void>(
        builder: (_) => ReaderContainer(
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
    // 元信息行、底栏目录/阅读+圆形书架键完全一致；扩展书的
    // 元信息/来源/简介/按钮/sections 与扩展详情同源同拼法，
    // 本地书保持原有信息、拼法同形态。编辑书籍在右上多功能
    // 菜单、书签在目录抽屉页签，详情正文不再重复两行入口。
    final isExtension = book.format == 'extension';
    final extItem = isExtension ? _extItem : null;
    final String? authorLine;
    final List<String> metaItems;
    final String sourceLine;
    if (isExtension) {
      // 与 ExtensionDetailPage 完全一致的拼法：作者（书架行
      // 优先，用户编辑过的不被元数据盖回）；蓝色标签只留
      // 共 N 章，最新章节/字数/评分不进蓝色标签
      // （batch262）。元数据未加载/缺失时用书架行字段同
      // 形态兜底。
      final author = book.author.isNotEmpty ? book.author : extItem?.author;
      final chapterCount = _extChapterCount ?? stats?.chapterCount;
      authorLine = (author != null && author.isNotEmpty) ? author : null;
      metaItems = [
        if (chapterCount != null && chapterCount > 0) '共 $chapterCount 章',
      ];
      // 来源：已安装扩展名优先；扩展已卸载/取不到时用入架时
      // 写进 fileName 的「扩展名 · 书名」前段，再不行兜底。
      final extName = _extInstalled?.config.name;
      final fileHead = book.fileName.split(' · ').first.trim();
      sourceLine =
          '来源：${(extName != null && extName.isNotEmpty)
              ? extName
              : (fileHead.isNotEmpty && fileHead != book.title)
              ? fileHead
              : '扩展书籍'}';
    } else {
      authorLine = book.author.isNotEmpty ? book.author : null;
      final isOnlineMedia =
          (book.sourcePath?.startsWith('http://') ?? false) ||
          (book.sourcePath?.startsWith('https://') ?? false);
      final mediaLabel = switch (book.format) {
        'audio' => isOnlineMedia ? '在线音频' : '本地音频',
        'video' => isOnlineMedia ? '在线视频' : '本地视频',
        'comic' => '本地漫画',
        _ => '本地藏书',
      };
      metaItems = [
        '$mediaLabel · ${book.fileName.split('.').last.toUpperCase()}',
        if (book.totalWords > 0) formatWordCount(book.totalWords),
        if (stats != null) '共 ${stats.chapterCount} 章',
        status,
      ];
      sourceLine = isOnlineMedia ? '来源：在线链接' : '来源：本地书架';
    }
    return MoliBookDetailScaffold(
      cover: BookCover(
        title: book.title,
        author: book.author,
        // 扩展书与扩展详情同一封面种子（item.id），两入口
        // 生成封面颜色一致；本地书仍用 book.id。
        seed: isExtension ? (extItem?.id ?? book.id) : book.id,
        imageBytes: controller.coverFor(item),
        borderRadius: BorderRadius.circular(10),
      ),
      title: book.title,
      author: authorLine,
      tags: isExtension
          ? <String>{
              if (extItem?.kind != null && extItem!.kind!.isNotEmpty)
                extItem.kind!,
              ...?extItem?.tags,
            }.toList()
          : const [],
      metaItems: metaItems,
      sourceLine: sourceLine,
      intro: isExtension
          ? ((extItem?.intro != null && extItem!.intro!.isNotEmpty)
                ? extItem.intro
                : null)
          : caption,
      busy: _busy,
      onShelf: true,
      shelfKey: const ValueKey('detail-shelf-circle'),
      onShelfTap: () => _delete(item),
      changeSourceKey: const ValueKey('detail-change-source-circle'),
      onChangeSource: () => _openChangeSource(item),
      tocKey: const ValueKey('detail-toc-button'),
      onToc: () => _openToc(item),
      readKey: const ValueKey('detail-read-button'),
      readLabel: (book.format == 'audio' || book.format == 'video')
          ? (item.isUnread ? '开始播放' : '继续播放')
          : (item.isUnread ? '开始阅读' : '继续阅读'),
      onRead: () => _readItem(item),
      moreKey: const ValueKey('detail-more-button'),
      onMore: () => _showActions(item),
      children: [
        if (isExtension) ...[
          // 扩展书正文顺序与扩展详情对齐：intro（骨架区）→
          // detail.actions 按钮 → sections。
          if (_extButtons.isNotEmpty) ...[
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final b in _extButtons)
                  OutlinedButton(
                    onPressed: _busy ? null : () => _tapExtButton(item, b),
                    child: Text(b.label),
                  ),
              ],
            ),
          ],
          // 自定义卡片（batch249）：与扩展详情同渲染同动作
          // （button.tap / openUrl），排在按钮之后、sections 之前。
          if (extItem != null && extItem.cards.isNotEmpty)
            ExtensionDetailCards(
              cards: extItem.cards,
              imageDecrypt: extItem.coverDecrypt,
              onAction: (action) => handleExtensionDetailCardAction(
                context,
                store: _extStore,
                extension: _extInstalled,
                item: extItem,
                action: action,
              ),
            ),
          if (extItem != null &&
              extItem.htmlBlocks.isNotEmpty &&
              _extStore != null &&
              _extInstalled != null)
            ExtensionHtmlAreas(
              blocks: extItem.htmlBlocks,
              store: _extStore!,
              extension: _extInstalled!,
              place: 'detail',
              item: extItem,
            ),
          for (final section in extItem?.sections ?? const <ExtensionSection>[])
            MoliBookDetailSection(
              title: section.title,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final entry in section.items)
                    _ExtSectionRow(entry: entry),
                ],
              ),
            ),
        ],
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
    this.author,
    this.tags = const [],
    required this.metaItems,
    this.sourceLine,
    this.intro,
    required this.children,
    required this.busy,
    required this.onShelf,
    required this.shelfKey,
    required this.onShelfTap,
    this.changeSourceKey,
    this.onChangeSource,
    required this.tocKey,
    required this.onToc,
    required this.readKey,
    required this.readLabel,
    required this.onRead,
    required this.moreKey,
    required this.onMore,
    this.moreTooltip = '书籍功能',
  });

  /// 封面（骨架统一裁成 124×170、圆角 12、悬浮阴影）。
  final Widget cover;
  final String title;

  /// 作者（书名下居中一行；空则不显示）。
  final String? author;

  /// 分类/标签胶囊（作者下居中一行/换行；空则不显示不占位）。
  final List<String> tags;

  /// 章数等信息胶囊（居中换行）。
  final List<String> metaItems;

  /// 灰色来源行（如「来源：某扩展」「来源：本地书架」），居中。
  final String? sourceLine;

  /// 简介（靠左排版、首段首行缩进两字；本地书为阅读
  /// 提示语）。空则不显示。
  final String? intro;

  /// 头部以下的正文分区（简介/按钮/分区等）。
  final List<Widget> children;

  final bool busy;

  /// 圆形书架键状态：已在书架（主色实心）/ 未加入（描边）。
  final bool onShelf;
  final Key shelfKey;
  final VoidCallback onShelfTap;

  /// 换源圆钮（书架键正上方同尺寸圆钮）；null 不显示。
  final Key? changeSourceKey;
  final VoidCallback? onChangeSource;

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
          icon: Icons.more_vert_rounded,
          tooltip: moreTooltip,
          onPressed: busy ? null : onMore,
        ),
      ],
      // 底栏：圆形书架键（阅读胶囊上方右侧）+ 目录胶囊 + 阅读胶囊。
      // busy 只禁用点击、不改透明度：旧 Opacity 0.55 跳变是
      // 点目录/开始阅读时组件闪一下的根因。
      bottomBar: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (onChangeSource != null) ...[
            Semantics(
              button: true,
              label: '换源',
              child: Tooltip(
                message: '换源',
                child: Material(
                  color: scheme.surface,
                  shape: CircleBorder(
                    side: BorderSide(color: scheme.outlineVariant),
                  ),
                  elevation: 6,
                  shadowColor: scheme.shadow.withValues(alpha: 0.25),
                  child: InkWell(
                    key: changeSourceKey,
                    customBorder: const CircleBorder(),
                    onTap: busy ? null : onChangeSource,
                    child: SizedBox(
                      width: 54,
                      height: 54,
                      child: Icon(
                        Icons.swap_horiz_rounded,
                        size: 27,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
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
                  width: 54,
                  height: 54,
                  // 展开的书本 + 右下小徽标：未加入为蓝色加号、
                  // 已加入为白色对勾，状态一眼可辨。
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Icon(
                        onShelf
                            ? Icons.auto_stories_rounded
                            : Icons.auto_stories_outlined,
                        size: 27,
                        color: onShelf ? scheme.onPrimary : scheme.onSurface,
                      ),
                      Positioned(
                        right: 9,
                        bottom: 9,
                        child: Container(
                          key: ValueKey(
                            onShelf
                                ? 'detail-shelf-badge-check'
                                : 'detail-shelf-badge-add',
                          ),
                          width: 17,
                          height: 17,
                          decoration: BoxDecoration(
                            color: onShelf ? scheme.onPrimary : scheme.primary,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: onShelf ? scheme.primary : scheme.surface,
                              width: 1.6,
                            ),
                          ),
                          child: Icon(
                            onShelf ? Icons.check_rounded : Icons.add_rounded,
                            size: 11,
                            color: onShelf ? scheme.primary : scheme.onPrimary,
                          ),
                        ),
                      ),
                    ],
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
            // 头部居中排版：大封面居中（悬浮阴影）→ 书名 →
            // 作者 → 信息胶囊（分类/章数）→ 来源居中；简介
            // 靠左、首段首行缩进两字（batch262）。
            Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const SizedBox(height: 4),
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: MoliShadow.floating(
                      Theme.of(context).brightness,
                    ),
                  ),
                  child: SizedBox(
                    key: const ValueKey('detail-cover'),
                    width: 124,
                    height: 170,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: cover,
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  title,
                  key: const ValueKey('detail-title'),
                  textAlign: TextAlign.center,
                  style: MoliType.serif(
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
                if (author != null && author!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    author!,
                    key: const ValueKey('detail-author'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      color: MoliSemanticColors.of(context).secondary,
                    ),
                  ),
                ],
                if (tags.any((e) => e.trim().isNotEmpty)) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    key: const ValueKey('detail-tags'),
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final tag in tags)
                        if (tag.trim().isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: MoliSemanticColors.of(context).card,
                              border: Border.all(
                                color: MoliSemanticColors.of(context).hairline,
                              ),
                              borderRadius: MoliRadius.pillBorder,
                            ),
                            child: Text(
                              tag.trim(),
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: MoliSemanticColors.of(context).secondary,
                              ),
                            ),
                          ),
                    ],
                  ),
                ],
                if (metaItems.any((e) => e.isNotEmpty)) ...[
                  const SizedBox(height: 14),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final item in metaItems)
                        if (item.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: MoliSemanticColors.of(context).accentSoft,
                              borderRadius: MoliRadius.pillBorder,
                            ),
                            child: Text(
                              item,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: MoliSemanticColors.of(context).accent,
                              ),
                            ),
                          ),
                    ],
                  ),
                ],
                if (sourceLine != null && sourceLine!.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    sourceLine!,
                    key: const ValueKey('detail-source'),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: scheme.outline),
                  ),
                ],
                if (intro != null && intro!.trim().isNotEmpty) ...[
                  const SizedBox(height: 18),
                  // 简介靠左占满行宽，首段首行缩进两字
                  // （两个全角空格）；后续段落保持扩展原文。
                  SizedBox(
                    width: double.infinity,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        '　　${intro!.trimLeft()}',
                        key: const ValueKey('detail-intro'),
                        textAlign: TextAlign.left,
                        style: const TextStyle(fontSize: 14.5, height: 1.7),
                      ),
                    ),
                  ),
                ],
              ],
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
    // 禁用只拦点击、不改配色：入架/刷新等 busy 期间底栏
    // 目录/继续阅读保持原样，不闪灰（状态原位更新）。
    final background = filled ? scheme.primary : semantic.card;
    final foreground = filled ? scheme.onPrimary : scheme.onSurface;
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
          textAlign: TextAlign.center,
          style: MoliType.serif(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        child,
      ],
    );
  }
}

/// 扩展 sections 条目行：与扩展详情 ExtensionItemTile 同形态
/// （卡片 + 44×60 封面 + 书名 + 作者·类型·最新副行）。书架
/// 详情只展示不跳转——跳扩展详情需 extension_screens，反向
/// 导入会成环；入架元数据的 item 亦可能不带 sections
/// （ExtensionItem.toJson 未序列化 sections），有才显示。
class _ExtSectionRow extends StatelessWidget {
  const _ExtSectionRow({required this.entry});

  final ExtensionItem entry;

  @override
  Widget build(BuildContext context) {
    final subtitle = [
      if (entry.author != null) entry.author!,
      if (entry.kind != null) entry.kind!,
      if (entry.latest != null) entry.latest!,
    ].join(' · ');
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: SizedBox(
          width: 44,
          height: 60,
          child: ExtensionCoverImage(
            url: entry.cover,
            decrypt: entry.coverDecrypt,
            cacheWidth: 132,
            cacheHeight: 180,
            fallback: BookCover(
              title: entry.title,
              author: entry.author ?? '',
              seed: entry.id,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
        title: Text(entry.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: subtitle.isEmpty
            ? null
            : Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      ),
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
            maxLines: null,
            minLines: 1,
            scrollPhysics: const NeverScrollableScrollPhysics(),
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
