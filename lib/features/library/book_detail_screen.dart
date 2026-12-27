import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../widgets/moli_spinner.dart';

import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../core/moli_date.dart';
import '../../core/reader_settings.dart';
import '../../data/library_repository.dart';
import '../browser/moli_browser_screen.dart';
import '../reader/contents_sheet.dart';
import '../reader/reader_screen.dart';
import '../sources/book_source.dart';
import '../sources/legado_engine.dart';
import '../sources/source_service.dart';
import '../sources/source_store.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_action_row.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import 'library_controller.dart';
import '../../widgets/moli_page_route.dart';

typedef OnlineBookInfoLoader = Future<SourceBookInfo> Function(
  BookSource source,
  String bookUrl,
);
typedef OnlineBookCoverLoader = Future<Uint8List?> Function(
  BookSource source,
  String coverUrl,
);
typedef OnlineTocLoader = Future<List<SourceChapterItem>> Function(
  BookSource source,
  SourceBookInfo info,
);

/// Keeps source-engine errors readable without leaking implementation class
/// names into the detail page. Unknown exceptions deliberately stay generic.
String sourceDetailErrorMessage(Object error) {
  final message = error.toString().trim();
  for (final prefix in const [
    'SourceHttpException: ',
    'SourceRuleException: ',
    'LegadoJsException: ',
    'FormatException: ',
  ]) {
    if (message.startsWith(prefix)) {
      final readable = message.substring(prefix.length).trim();
      if (readable.isNotEmpty) return readable;
    }
  }
  return '加载失败，请稍后重试';
}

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
  }) : source = null,
       item = null,
       onlineInfoLoader = null,
       onlineCoverLoader = null,
       onlineTocLoader = null,
       onlineAddToShelfLoader = null;

  /// The one detail page for every format. `.online` is used by search and
  /// explore results before a book has reached the shelf: the result snapshot
  /// renders immediately while the full source details load in the background.
  /// Once added, the same page watches the shelf item and all offline actions
  /// (progress, contents, edit, pin, delete) become available.
  const BookDetailScreen.online({
    super.key,
    required this.source,
    required this.item,
    this.onlineInfoLoader,
    this.onlineCoverLoader,
    this.onlineTocLoader,
    this.onlineAddToShelfLoader,
  }) : bookId = null,
       onRead = null,
       onReadChapter = null;

  final String? bookId;

  /// Opens the reader for the (freshest) shelf item, replacing
  /// this page in the route stack (1.0.14): the caller uses
  /// a plain push (1.0.17), so back from the reader returns
  /// here; this page must NOT pop itself first.
  final ValueChanged<BookShelfItem>? onRead;

  /// Opens the reader at a chapter picked from this page's 目录
  /// (1.0.16). Optional: when the caller does not wire it, this
  /// page opens [ReaderScreen] itself with `initialChapter`,
  /// mirroring the shelf's replace-current reader entry
  /// (rebind-source hook included, shelf reloaded on return).
  final void Function(
    BookShelfItem item,
    int chapterIndex, {
    int? block,
    int? offset,
  })?
  onReadChapter;
  final BookSource? source;
  final SourceBookItem? item;

  /// Optional seams keep source loading testable without touching the network
  /// or replacing the real service in production.
  final OnlineBookInfoLoader? onlineInfoLoader;
  final OnlineBookCoverLoader? onlineCoverLoader;
  final OnlineTocLoader? onlineTocLoader;
  final Future<String> Function(BookSource, SourceBookItem)?
  onlineAddToShelfLoader;

  @override
  State<BookDetailScreen> createState() => _BookDetailScreenState();
}

class _BookDetailScreenState extends State<BookDetailScreen> {
  BookDetailStats? _stats;
  bool _busy = false;
  bool _adding = false;
  bool _shelving = false;

  SourceBookInfo? _onlineInfo;
  OnlineBookMeta? _onlineMeta;
  BookSource? _onlineSource;
  // Keep the online preview usable after removing the book from the shelf.
  // The source can be reloaded from memory while the persisted metadata is
  // deleted with the shelf row; retaining the last preview snapshot avoids
  // kicking the reader back to the bookshelf just because "移除书架" was
  // tapped instead of the top-right delete action.
  SourceBookItem? _previewSeed;
  BookSource? _previewSource;
  String? _onlineError;
  bool _onlineLoading = false;
  Uint8List? _remoteCoverBytes;
  int _onlineLoadToken = 0;

  /// True while the 目录 chapter metas load, so a double tap (or a
  /// tap on 阅读 mid-load) cannot stack a sheet over the reader.
  bool _openingToc = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.source != null) {
        unawaited(_loadStats());
        unawaited(_loadRemoteInfo());
      } else {
        unawaited(_loadStats());
        unawaited(_restoreOnlineBook());
      }
    });
  }

  String? get _bookId {
    if (widget.bookId != null) return widget.bookId;
    final source = widget.source ?? _onlineSource ?? _previewSource;
    final seed = widget.item ?? _previewSeed;
    if (source == null || seed == null) return null;
    return onlineBookId(source.bookSourceUrl, seed.bookUrl);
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
      controller.allItems.where((e) => e.book.id == _bookId).firstOrNull;

  /// Existing online shelf books keep their full source metadata beside the
  /// local row. Restore it at once, then refresh from the source in the
  /// background; an offline or broken source never hides the cached details.
  Future<void> _restoreOnlineBook() async {
    final controller = context.read<LibraryController>();
    final item = _itemOf(controller);
    if (item == null || item.book.format != 'online') return;
    final service = SourceService.instanceFor(controller.repository);
    OnlineBookMeta? meta;
    try {
      meta = await service.metaFor(item.book.id);
    } catch (_) {
      // The cached metadata is optional; the shelf row still identifies a source.
    }
    if (!mounted) return;
    if (meta != null) setState(() => _onlineMeta = meta);
    final sourceUrl = meta?.sourceUrl ?? item.book.sourcePath ?? '';
    final source = BookSourceStore.instance.byUrl(sourceUrl);
    if (source == null) return;
    await _loadRemoteInfo(
      source: source,
      bookUrl: meta?.bookUrl ?? item.book.sourcePath ?? '',
    );
  }

  String _firstNonEmpty(Iterable<String?> values, String fallback) {
    for (final value in values) {
      final text = value?.trim() ?? '';
      if (text.isNotEmpty) return text;
    }
    return fallback;
  }

  Future<void> _loadRemoteInfo({BookSource? source, String? bookUrl}) async {
    final effectiveSource = source ?? _onlineSource ?? widget.source;
    final controller = context.read<LibraryController>();
    final item = _itemOf(controller);
    final effectiveUrl = _firstNonEmpty([
      bookUrl,
      widget.item?.bookUrl,
      _onlineMeta?.bookUrl,
      widget.source == null ? item?.book.sourcePath : null,
    ], '');
    if (effectiveSource == null || effectiveUrl.isEmpty) return;
    final token = ++_onlineLoadToken;
    if (mounted) {
      setState(() {
        _onlineSource = effectiveSource;
        _onlineLoading = true;
        _onlineError = null;
      });
    }
    try {
      final service = SourceService.instanceFor(controller.repository);
      final info = widget.onlineInfoLoader != null
          ? await widget.onlineInfoLoader!(effectiveSource, effectiveUrl)
          : await service.bookInfo(effectiveSource, effectiveUrl);
      if (!mounted || token != _onlineLoadToken) return;
      final currentItem = _itemOf(context.read<LibraryController>());
      setState(() {
        _onlineInfo = info;
        _onlineSource = effectiveSource;
        _onlineLoading = false;
      });
      final needsCover =
          currentItem == null ||
          controller.coverFor(currentItem) == null ||
          widget.source != null;
      if (needsCover) {
        unawaited(
          _loadRemoteCover(
            effectiveSource,
            _firstNonEmpty([
              info.coverUrl,
              _onlineMeta?.coverUrl,
              widget.item?.coverUrl,
            ], ''),
            token,
          ),
        );
      }
      if (currentItem != null) unawaited(_loadStats());
    } catch (error) {
      if (!mounted || token != _onlineLoadToken) return;
      setState(() {
        _onlineLoading = false;
        _onlineError = sourceDetailErrorMessage(error);
      });
    }
  }

  Future<void> _loadRemoteCover(
    BookSource source,
    String coverUrl,
    int token,
  ) async {
    if (coverUrl.trim().isEmpty) return;
    Uint8List? bytes;
    try {
      bytes = widget.onlineCoverLoader != null
          ? await widget.onlineCoverLoader!(source, coverUrl)
          : await SourceService.instanceFor(
              context.read<LibraryController>().repository,
            ).fetchCoverBytes(source, coverUrl);
    } catch (_) {
      bytes = null;
    }
    if (!mounted || token != _onlineLoadToken || bytes == null) return;
    setState(() => _remoteCoverBytes = bytes);
  }

  Future<void> _retryOnline() async {
    if (_onlineLoading) return;
    if (widget.source != null) {
      await _loadRemoteInfo();
      return;
    }
    final controller = context.read<LibraryController>();
    final item = _itemOf(controller);
    final meta = _onlineMeta;
    final sourceUrl = meta?.sourceUrl ?? item?.book.sourcePath ?? '';
    final source = _onlineSource ?? BookSourceStore.instance.byUrl(sourceUrl);
    if (source == null) {
      if (mounted) {
        showMoliSnackBar(context, '书源已不存在，请回到来源页重新打开。', isError: true);
      }
      return;
    }
    await _loadRemoteInfo(
      source: source,
      bookUrl: meta?.bookUrl ?? item?.book.sourcePath ?? '',
    );
  }

  Future<void> _readItem(BookShelfItem item) async {
    final onRead = widget.onRead;
    if (onRead != null) {
      onRead(item);
      return;
    }
    await _openReaderDirect(item);
  }

  Future<void> _openReaderDirect(BookShelfItem item) async {
    final controller = context.read<LibraryController>();
    hideMoliSnackBar(context);
    await Navigator.of(context).push<void>(
      MoliPageRoute<void>(
        builder: (_) => ReaderScreen(
          book: item.book,
          repository: controller.repository,
          onReselectSource: () => controller.rebindBookSource(item.book.id),
        ),
      ),
    );
    try {
      await controller.reload();
    } catch (_) {
      // Shelf refresh is best-effort once the reader has closed.
    }
    if (mounted) await _loadStats();
  }

  /// Opens the online preview reader straight from the source. Reading never
  /// adds the book to the shelf; 加入书架 stays an explicit, independent
  /// action. The reader loads the source TOC/chapter itself, so this works
  /// even while the detail page is still fetching its overview.
  Future<void> _openReaderPreview({int? chapterIndex}) async {
    final source = _previewSource ?? _onlineSource ?? widget.source;
    final seed = _previewSeed ?? widget.item;
    if (source == null || seed == null) return;
    final controller = context.read<LibraryController>();
    final sourceNow =
        BookSourceStore.instance.byUrl(source.bookSourceUrl) ?? source;
    final bookUrl = _firstNonEmpty([
      seed.bookUrl,
      _onlineMeta?.bookUrl,
      widget.item?.bookUrl,
      _onlineInfo?.bookUrl,
    ], '');
    if (bookUrl.isEmpty) {
      showMoliSnackBar(context, '缺少原文网址，请返回书源重新打开。', isError: true);
      return;
    }
    final info = _onlineInfo;
    final title = _firstNonEmpty([info?.name, seed.title], '未命名');
    final author = _firstNonEmpty([info?.author, seed.author], '佚名');
    final wordCount = _firstNonEmpty([info?.wordCount, seed.wordCount], '');
    final book = Book(
      id: 'preview_${onlineBookId(sourceNow.bookSourceUrl, bookUrl)}',
      title: title,
      author: author,
      format: 'online',
      fileName: sourceNow.bookSourceName.isEmpty
          ? '在线书源'
          : sourceNow.bookSourceName,
      totalWords: parseChineseCount(wordCount),
      addedAt: DateTime.now().millisecondsSinceEpoch,
      sourcePath: bookUrl,
      sourceBytes: 0,
    );
    hideMoliSnackBar(context);
    await Navigator.of(context).push<void>(
      MoliPageRoute<void>(
        builder: (_) => ReaderScreen(
          book: book,
          repository: controller.repository,
          initialChapter: chapterIndex,
          previewSource: sourceNow,
          previewInfo: info,
          previewBookUrl: bookUrl,
        ),
      ),
    );
    if (mounted) await _loadStats();
  }

  Map<String, dynamic> _eventBookBinding() {
    final seed = widget.item ?? _previewSeed;
    final info = _onlineInfo;
    return <String, dynamic>{
      'name': _firstNonEmpty([info?.name, seed?.title], ''),
      'author': _firstNonEmpty([info?.author, seed?.author], ''),
      'bookUrl': _firstNonEmpty([info?.bookUrl, seed?.bookUrl], ''),
      'tocUrl': info?.tocUrl ?? '',
      'coverUrl': _firstNonEmpty([info?.coverUrl, seed?.coverUrl], ''),
      'intro': _firstNonEmpty([info?.intro, seed?.intro], ''),
      'kind': _firstNonEmpty([info?.kind, seed?.kind], ''),
      'lastChapter': _firstNonEmpty([info?.lastChapter, seed?.lastChapter], ''),
      'wordCount': _firstNonEmpty([info?.wordCount, seed?.wordCount], ''),
    };
  }

  /// Fires a source `eventListener` callback (custom button /
  /// addBookShelf / delBookShelf). Toasts surface as snackbars;
  /// `java.reGetBook()` / `java.refreshTocUrl()` reload the detail.
  /// Event failures never break the underlying user action.
  Future<void> _fireSourceEvent(
    String event, {
    bool isLongClick = false,
    String buttonTitle = '',
    String action = '',
  }) async {
    final source = _previewSource ?? _onlineSource ?? widget.source;
    if (source == null) return;
    if (!source.hasEventListener && action.trim().isEmpty) return;
    try {
      final service = SourceService.instanceFor(
        context.read<LibraryController>().repository,
      );
      final result = await service.runSourceEvent(
        source,
        event,
        book: _eventBookBinding(),
        isLongClick: isLongClick,
        buttonTitle: buttonTitle,
        action: action,
      );
      if (!mounted) return;
      for (final toast in result.toasts) {
        showMoliSnackBar(context, toast);
      }
      if (result.reGetBook || result.refreshToc) {
        await _retryOnline();
      }
    } catch (error) {
      if (mounted &&
          (event == 'clickCustomButton' || event == 'longClickCustomButton')) {
        showMoliSnackBar(
          context,
          sourceDetailErrorMessage(error),
          isError: true,
        );
      }
    }
  }

  Future<void> _ensureOnShelf() async {
    final source = _previewSource ?? _onlineSource ?? widget.source;
    final seed = _previewSeed ?? widget.item;
    if (_adding || _shelving || source == null || seed == null) return;
    final controller = context.read<LibraryController>();
    final addShelf = widget.onlineAddToShelfLoader;
    if (addShelf != null) {
      setState(() {
        _adding = true;
        _onlineError = null;
      });
      try {
        await addShelf(source, seed);
        await controller.reload();
        if (!mounted) return;
        final added = _itemOf(controller);
        setState(() => _adding = false);
        final title =
            added?.book.title ??
            _firstNonEmpty([_onlineInfo?.name, seed.title], '未命名');
        showMoliSnackBar(context, '已加入书架《$title》');
        unawaited(_fireSourceEvent('addBookShelf'));
      } catch (error) {
        if (!mounted) return;
        final message = sourceDetailErrorMessage(error);
        setState(() {
          _adding = false;
          _onlineError = message;
        });
        showMoliSnackBar(context, message, isError: true);
      }
      return;
    }
    // Production path: write the shelf row at once from the loaded snapshot
    // and cached TOC, reload the shelf synchronously, then let the source
    // finish any missing metadata/chapters in the background. The capsule
    // flips to 移除书架 without a waiting state.
    _shelving = true;
    try {
      final service = SourceService.instanceFor(controller.repository);
      final result = await service.addToShelfInstant(
        source,
        seed,
        info: _onlineInfo,
      );
      await controller.reload();
      if (!mounted) return;
      _shelving = false;
      final added = _itemOf(controller);
      setState(() {
        _onlineError = null;
        _stats = null;
      });
      final title =
          added?.book.title ??
          _firstNonEmpty([_onlineInfo?.name, seed.title], '未命名');
      showMoliSnackBar(context, '已加入书架《$title》');
      unawaited(_fireSourceEvent('addBookShelf'));
      unawaited(
        result.completion
            .then((_) async {
              if (!mounted) return;
              final current = _itemOf(context.read<LibraryController>());
              if (current == null || current.book.id != result.id) return;
              final meta = await service.metaFor(result.id);
              if (!mounted) return;
              await context.read<LibraryController>().reload();
              if (!mounted) return;
              if (meta != null) setState(() => _onlineMeta = meta);
              await _loadStats();
            })
            .catchError((Object error) async {
              if (!mounted) return;
              await controller.reload();
              if (!mounted) return;
              final message = sourceDetailErrorMessage(error);
              setState(() => _onlineError = message);
              showMoliSnackBar(context, message, isError: true);
            }),
      );
    } catch (error) {
      _shelving = false;
      if (!mounted) return;
      final message = sourceDetailErrorMessage(error);
      setState(() => _onlineError = message);
      showMoliSnackBar(context, message, isError: true);
    }
  }

  /// 目录 for a network book not on the shelf yet: same left capsule
  /// as local books. Opens the drawer immediately with the reader's own
  /// loading indicator while the source TOC loads (or comes from the
  /// persistent TOC cache), then lists the chapters; picking one opens
  /// the preview reader there without adding the book to the shelf.
  Future<void> _openOnlineToc() async {
    if (_busy || _adding || _openingToc) return;
    final source = _previewSource ?? _onlineSource ?? widget.source;
    final seed = _previewSeed ?? widget.item;
    if (source == null || seed == null) return;
    final controller = context.read<LibraryController>();
    final service = SourceService.instanceFor(controller.repository);
    final bookUrl = _firstNonEmpty([
      seed.bookUrl,
      _onlineMeta?.bookUrl,
      widget.item?.bookUrl,
      _onlineInfo?.bookUrl,
    ], '');
    Future<List<SourceChapterItem>> loadChapters(
      void Function(List<SourceChapterItem> partial, bool complete) onPartial,
    ) async {
      var info = _onlineInfo;
      info ??= widget.onlineInfoLoader != null
          ? await widget.onlineInfoLoader!(source, seed.bookUrl)
          : await service.bookInfo(
              source,
              seed.bookUrl.isEmpty ? bookUrl : seed.bookUrl,
            );
      final resolved = info;
      if (mounted && _onlineInfo == null) {
        setState(() => _onlineInfo = resolved);
      }
      if (widget.onlineTocLoader != null) {
        final toc = await widget.onlineTocLoader!(source, resolved);
        onPartial(toc, true);
        return toc;
      }
      return service.chaptersWithCache(
        source,
        bookUrl.isEmpty ? resolved.bookUrl : bookUrl,
        info: resolved,
        onPartial: onPartial,
      );
    }

    _openingToc = true;
    final fallbackTitle = _firstNonEmpty([
      _onlineInfo?.name,
      seed.title,
      widget.item?.title,
    ], '未命名');
    try {
      final picked = await showMoliSheet<int>(
        context: context,
        builder: (_) => _OnlineTocSheet(
          load: loadChapters,
          repository: controller.repository,
          fallbackTitle: fallbackTitle,
        ),
      );
      if (!mounted || picked == null) return;
      await _openReaderPreview(chapterIndex: picked);
    } finally {
      _openingToc = false;
    }
  }

  Future<void> _edit() async {
    final controller = context.read<LibraryController>();
    final item = _itemOf(controller);
    if (item == null || _busy) return;
    if (_onlineInfo != null && !_onlineInfo!.canReName) {
      showMoliSnackBar(context, '这个书源不允许重命名这本书');
      return;
    }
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

  /// The bottom-row shelf capsule is an independent toggle. Adding must not
  /// navigate away; otherwise the user could never see "移除书架" on the
  /// page they just added from. Removing from the shelf likewise keeps the
  /// current preview open, so the same capsule can add the book back.
  Future<void> _toggleShelf(BookShelfItem? item) async {
    if (_busy || _adding || _shelving) return;
    if (item == null) {
      await _ensureOnShelf();
      return;
    }
    final source = _previewSource ?? _onlineSource ?? widget.source;
    final title = _firstNonEmpty([
      item.book.title,
      _onlineInfo?.name,
      _onlineMeta?.sourceName,
      widget.item?.title,
    ], '未命名');
    _previewSource ??= source;
    _previewSeed ??=
        widget.item ??
        SourceBookItem(
          sourceUrl: source?.bookSourceUrl ?? _onlineMeta?.sourceUrl ?? '',
          bookUrl: _firstNonEmpty([
            _onlineMeta?.bookUrl,
            item.book.sourcePath,
            _onlineInfo?.bookUrl,
            widget.item?.bookUrl,
          ], ''),
          title: title,
          author: _firstNonEmpty([
            item.book.author,
            _onlineInfo?.author,
            widget.item?.author,
          ], ''),
          coverUrl: _firstNonEmpty([
            _onlineMeta?.coverUrl,
            _onlineInfo?.coverUrl,
            widget.item?.coverUrl,
          ], ''),
          intro: _firstNonEmpty([
            _onlineMeta?.intro,
            _onlineInfo?.intro,
            widget.item?.intro,
          ], ''),
          kind: _firstNonEmpty([
            _onlineMeta?.kind,
            _onlineInfo?.kind,
            widget.item?.kind,
          ], ''),
          lastChapter: _firstNonEmpty([
            _onlineMeta?.lastChapter,
            _onlineInfo?.lastChapter,
            widget.item?.lastChapter,
          ], ''),
          wordCount: _firstNonEmpty([
            _onlineMeta?.wordCountText,
            _onlineInfo?.wordCount,
            widget.item?.wordCount,
          ], ''),
        );
    final controller = context.read<LibraryController>();
    // Removing is destructive (progress, bookmarks, highlights and notes are
    // cleared with the shelf row), so keep the same explicit confirmation as
    // the overflow menu instead of unlinking on a single tap.
    final confirmed = await confirmDeleteBook(context, item, stats: _stats);
    if (!confirmed || !mounted) return;
    setState(() {
      _adding = true;
      _onlineError = null;
    });
    try {
      await controller.deleteBook(item.book.id);
    } catch (_) {
      if (mounted) {
        setState(() => _adding = false);
        showMoliSnackBar(context, '移除失败，书籍仍在书架上，请重试。');
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _adding = false;
      _stats = null;
    });
    showMoliSnackBar(context, '已从书架移除《$title》');
    unawaited(_fireSourceEvent('delBookShelf'));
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
        isOnline: item.book.format == 'online',
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'read':
        await _readItem(item);
      case 'refresh':
        await _retryOnline();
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
    if (item == null &&
        widget.source == null &&
        (_previewSource == null || _previewSeed == null)) {
      // Deleted elsewhere while open: leave quietly.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      });
      return Scaffold(backgroundColor: scheme.surface);
    }
    final book = item?.book;
    final info = _onlineInfo;
    final meta = _onlineMeta;
    final seed = widget.item ?? _previewSeed;
    final sourceName = _firstNonEmpty([
      widget.source?.bookSourceName,
      meta?.sourceName,
      book?.fileName,
    ], '在线书源');
    final title = _firstNonEmpty([book?.title, info?.name, seed?.title], '未命名');
    final author = _firstNonEmpty([
      book?.author,
      info?.author,
      seed?.author,
    ], '佚名');
    final format = book?.format ?? 'online';
    final isOnlineDetail = widget.source != null || format == 'online';
    final intro = _firstNonEmpty([info?.intro, meta?.intro, seed?.intro], '');
    final kind = _firstNonEmpty([info?.kind, meta?.kind, seed?.kind], '');
    final lastChapter = _firstNonEmpty([
      info?.lastChapter,
      meta?.lastChapter,
      seed?.lastChapter,
    ], '');
    final wordCount = _firstNonEmpty([
      info?.wordCount,
      meta?.wordCountText,
      seed?.wordCount,
    ], '');
    final onlineBookUrl = _firstNonEmpty([
      meta?.bookUrl,
      seed?.bookUrl,
      widget.source == null ? book?.sourcePath : null,
    ], '');
    final coverSeed =
        book?.id ??
        'online_${widget.source?.bookSourceUrl ?? ''}_${seed?.bookUrl ?? ''}';
    final coverBytes =
        (item == null ? null : controller.coverFor(item)) ?? _remoteCoverBytes;
    final displayWordCount = book != null && book.totalWords > 0
        ? formatWordCount(book.totalWords)
        : (wordCount.isEmpty ? '字数未知' : wordCount);
    final detailSource = widget.source ?? _onlineSource ?? _previewSource;
    final customButtons =
        detailSource?.customButtons ?? const <SourceCustomButton>[];
    final downloadUrls = info?.downloadUrls ?? const <String>[];
    final stats = _stats;
    final percent = ((item?.fraction ?? 0) * 100).round();
    final status = item == null
        ? '在线预览'
        : item.isFinished
        ? '已读完'
        : item.isUnread
        ? '还未开始'
        : '已读 $percent%';

    return Scaffold(
      backgroundColor: scheme.surface,
      body: Stack(
        children: [
          ListView(
            padding: EdgeInsets.fromLTRB(
              22,
              MediaQuery.paddingOf(context).top + 70,
              22,
              // Clearance for the floating capsule row. Online details have
              // one extra capsule (加入/移除书架), which may wrap onto a
              // second line on narrow screens or with large text.
              MediaQuery.paddingOf(context).bottom +
                  (isOnlineDetail ? 170 : 104),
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
                          title: title,
                          author: author,
                          overline: widget.source != null || format == 'online'
                              ? '在线书源 · $sourceName'
                              : '本地藏书 · ${format.toUpperCase()}',
                          coverSeed: coverSeed,
                          coverBytes: coverBytes,
                        ),
                      ),
                      if (_onlineLoading || _onlineError != null) ...[
                        const SizedBox(height: 20),
                        RepaintBoundary(
                          child: _OnlineSyncNotice(
                            loading: _onlineLoading,
                            error: _onlineError,
                            onRetry: _retryOnline,
                          ),
                        ),
                      ],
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
                              status: item == null ? '在线预览' : status,
                              chapterTitle: item == null
                                  ? null
                                  : stats?.currentChapterTitle,
                            ),
                            const SizedBox(height: 22),
                            _StatsStrip(
                              tiles: [
                                ('字数', displayWordCount),
                                (
                                  '章节',
                                  stats != null
                                      ? '${stats.chapterCount} 章'
                                      : item == null
                                      ? (meta != null && meta.chapterCount > 0
                                            ? '${meta.chapterCount} 章'
                                            : '—')
                                      : '…',
                                ),
                                (
                                  '进度',
                                  item == null
                                      ? '未加入'
                                      : (item.isUnread ? '未读' : '$percent%'),
                                ),
                                (
                                  '划线',
                                  item == null
                                      ? '—'
                                      : (stats == null
                                            ? '…'
                                            : '${stats.highlightCount} 条'),
                                ),
                                (
                                  '笔记',
                                  item == null
                                      ? '—'
                                      : (stats == null
                                            ? '…'
                                            : '${stats.noteCount} 条'),
                                ),
                                (
                                  '书签',
                                  item == null
                                      ? '—'
                                      : (stats == null
                                            ? '…'
                                            : '${stats.bookmarkCount} 个'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (widget.source != null || format == 'online') ...[
                        const SizedBox(height: 24),
                        // Blurb + source facts are static once loaded; keep
                        // them in their own layer so scrolling or the sync
                        // notice never re-records this text-heavy block.
                        RepaintBoundary(
                          child: _OnlineOverview(
                            intro: intro,
                            kind: kind,
                            lastChapter: lastChapter,
                            sourceName: sourceName,
                            bookUrl: onlineBookUrl,
                            loading:
                                _onlineLoading && info == null && intro.isEmpty,
                          ),
                        ),
                      ],
                      if (customButtons.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            for (final button in customButtons)
                              GestureDetector(
                                onTap: () => _fireSourceEvent(
                                  'clickCustomButton',
                                  buttonTitle: button.title,
                                  action: button.action,
                                ),
                                onLongPress: () => _fireSourceEvent(
                                  'longClickCustomButton',
                                  isLongClick: true,
                                  buttonTitle: button.title,
                                  action: button.action,
                                ),
                                child: Chip(
                                  avatar: const Icon(
                                    Icons.extension_outlined,
                                    size: 18,
                                  ),
                                  label: Text(button.title),
                                ),
                              ),
                          ],
                        ),
                      ],
                      if (downloadUrls.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        for (final url in downloadUrls)
                          _DetailTextLink(
                            icon: Icons.download_outlined,
                            label: '下载链接 · $url',
                            onTap: () async {
                              await Clipboard.setData(ClipboardData(text: url));
                              if (mounted) {
                                showMoliSnackBar(context, '下载链接已复制');
                              }
                            },
                          ),
                      ],
                      if (item != null) ...[
                        const SizedBox(height: 18),
                        _DetailTextLink(
                          key: const ValueKey('detail-bookmarks-link'),
                          icon: Icons.bookmark_border_rounded,
                          label: '查看书签',
                          onTap: _busy || _adding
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
                          onTap: _busy || _adding ? null : _edit,
                        ),
                        const SizedBox(height: 20),
                        Divider(
                          height: 1,
                          thickness: 0.8,
                          color: semantic.hairline,
                        ),
                        const SizedBox(height: 18),
                        _DetailColophon(book: book!),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
          // Floating capsules: local books keep the original 目录 + 阅读
          // row. Online details add an independent 加入/移除书架 pill, so
          // the top-right delete action and the shelf state are no longer
          // conflated with the reading entry point.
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
                    child: isOnlineDetail
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              _buildTocCapsule(item),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _buildShelfCapsule(item),
                                    const SizedBox(height: 8),
                                    _buildReadCapsule(item),
                                  ],
                                ),
                              ),
                            ],
                          )
                        : Row(
                            children: [
                              _buildTocCapsule(item),
                              const SizedBox(width: 12),
                              Expanded(child: _buildReadCapsule(item)),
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
                child: SizedBox(
                  height: 48,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      // Centred overline between the two equal
                      // 48dp buttons: the page name sits on the
                      // screen's centre axis, never behind them.
                      ExcludeSemantics(
                        child: Text(
                          '书籍详情',
                          style: MoliType.overline.copyWith(
                            color: scheme.onSurfaceVariant,
                            letterSpacing: 2.4,
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          MoliFloatingButton(
                            icon: Icons.arrow_back_rounded,
                            tooltip: '返回书架',
                            onPressed: () => Navigator.of(context).pop(),
                          ),
                          const Spacer(),
                          MoliFloatingButton(
                            icon: item == null
                                ? Icons.refresh_rounded
                                : Icons.more_horiz_rounded,
                            tooltip: item == null ? '刷新书源详情' : '书籍功能',
                            onPressed: item == null
                                ? (_onlineLoading ? null : _retryOnline)
                                : (_busy || _adding
                                      ? null
                                      : () => _showActions(item)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTocCapsule(BookShelfItem? item, {bool compact = false}) {
    return ConstrainedBox(
      // Bounds the capsule so its label can ellipsise instead of
      // overflowing on a narrow screen at large font scales.
      constraints: const BoxConstraints(maxWidth: 180),
      child: item == null
          ? _DetailCapsuleButton(
              key: const ValueKey('detail-toc-button'),
              icon: Icons.list_rounded,
              label: '目录',
              compact: compact,
              onPressed: _adding ? null : _openOnlineToc,
            )
          : _DetailCapsuleButton(
              key: const ValueKey('detail-toc-button'),
              icon: Icons.list_rounded,
              label: '目录',
              compact: compact,
              onPressed: _busy || _adding ? null : () => _openToc(item),
            ),
    );
  }

  Widget _buildShelfCapsule(BookShelfItem? item) {
    final hasSource =
        (_previewSource ?? _onlineSource ?? widget.source) != null;
    return _DetailCapsuleButton(
      key: const ValueKey('detail-shelf-button'),
      icon: item == null
          ? Icons.library_add_rounded
          : Icons.library_add_check_rounded,
      label: _adding
          ? (item == null ? '正在加入…' : '正在移除…')
          : (item == null ? '加入书架' : '移除书架'),
      compact: true,
      onPressed: _busy || _adding || _shelving || (item == null && !hasSource)
          ? null
          : () => _toggleShelf(item),
    );
  }

  Widget _buildReadCapsule(BookShelfItem? item) {
    return _DetailCapsuleButton(
      key: const ValueKey('detail-read-button'),
      icon: Icons.chrome_reader_mode_outlined,
      label: item == null
          ? (_adding ? '正在打开…' : '开始阅读')
          : (item.isUnread ? '开始阅读' : '继续阅读'),
      filled: true,
      onPressed: _busy || _adding
          ? null
          // Reading opens the source preview reader directly; it never
          // adds the book to the shelf. 加入书架 stays independent above.
          : item == null
          ? () => _openReaderPreview()
          : () => _readItem(item),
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
    this.compact = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool filled;
  final bool compact;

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
                padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16),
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
              fontSize: 27,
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
              Center(child: _cover(context, 132, 198)),
              const SizedBox(height: 24),
              _words(context, centered: true),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _cover(context, 126, 189),
            const SizedBox(width: 20),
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

  final BookShelfItem? item;
  final String status;
  final String? chapterTitle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final current = item;
    final finished = current?.isFinished ?? false;
    final unread = current?.isUnread ?? true;
    final reading = current?.isReading ?? false;
    final fraction = current?.fraction ?? 0;
    final caption = current == null
        ? '尚未加入书架。可先预览章节，加入书架后同步进度、书签、划线与笔记。'
        : finished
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

/// Inline source fetch feedback. The snapshot stays readable throughout, and a
/// failure offers a retry here instead of replacing the whole page.
class _OnlineSyncNotice extends StatelessWidget {
  const _OnlineSyncNotice({
    required this.loading,
    required this.error,
    required this.onRetry,
  });

  final bool loading;
  final String? error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (error != null) {
      return Container(
        key: const ValueKey('detail-online-error'),
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 4),
        decoration: BoxDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.error.withValues(alpha: 0.3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.cloud_off_rounded, size: 19, color: scheme.error),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    error!,
                    style: MoliType.sans(
                      fontSize: 13,
                      height: 1.5,
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const ValueKey('detail-online-retry'),
                onPressed: onRetry,
                child: const Text('重试'),
              ),
            ),
          ],
        ),
      );
    }
    return Padding(
      key: const ValueKey('detail-online-loading'),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          // The indeterminate spinner ticks every frame; keep its repaint to
          // this 15dp box so the scrollable detail body is not re-recorded
          // each tick while the source details load (scroll jank that
          // clears once loading finishes).
          RepaintBoundary(
            child: SizedBox(
              width: 15,
              height: 15,
              child: MoliSpinner(strokeWidth: 2, color: scheme.primary),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              loading ? '正在从书源获取完整详情…' : '正在同步书源详情…',
              style: MoliType.sans(
                fontSize: 12.5,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The common online-information block. Search/explore snapshots and shelf
/// books both use it; the shelf-only reading data stays in the shared page.
class _OnlineOverview extends StatelessWidget {
  const _OnlineOverview({
    required this.intro,
    required this.kind,
    required this.lastChapter,
    required this.sourceName,
    required this.bookUrl,
    required this.loading,
  });

  final String intro;
  final String kind;
  final String lastChapter;
  final String sourceName;
  final String bookUrl;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final blurb = cleanSourceIntro(intro).trim();
    return Column(
      key: const ValueKey('detail-online-overview'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (kind.trim().isNotEmpty) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
              decoration: BoxDecoration(
                borderRadius: MoliRadius.pillBorder,
                border: Border.all(color: semantic.hairline),
                color: semantic.card,
              ),
              child: Text(
                kind.trim(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: MoliType.sans(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                  color: semantic.accent,
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),
        ],
        Text(
          '内容简介',
          style: MoliType.overline.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        if (blurb.isNotEmpty)
          Text(
            blurb,
            style: MoliType.serif(
              fontSize: 15,
              height: 1.9,
              color: scheme.onSurface.withValues(alpha: 0.9),
            ),
          )
        else
          Text(
            loading ? '正在获取内容简介…' : '暂无简介',
            style: MoliType.sans(
              fontSize: 13,
              height: 1.6,
              color: scheme.onSurfaceVariant,
            ),
          ),
        const SizedBox(height: 22),
        Divider(height: 1, thickness: 0.8, color: semantic.hairline),
        const SizedBox(height: 16),
        if (lastChapter.trim().isNotEmpty) ...[
          _OnlineFact(label: '最新章节', value: lastChapter.trim()),
          const SizedBox(height: 14),
        ],
        _OnlineFact(label: '书源', value: sourceName),
        if (bookUrl.trim().isNotEmpty) ...[
          const SizedBox(height: 14),
          _OnlineFact(
            label: '原文网址',
            value: bookUrl.trim(),
            onCopy: () async {
              await Clipboard.setData(ClipboardData(text: bookUrl.trim()));
              if (context.mounted) showMoliSnackBar(context, '已复制原文网址');
            },
            onOpen: () => openMoliBrowser(context, url: bookUrl.trim()),
          ),
        ],
      ],
    );
  }
}

/// Toc drawer for a network book not on the shelf yet: identical rows,
/// 卷 badges, 正序/倒序 toggle (persisted in the same reader settings as
/// the reader's own 目录) and counts to the reader's ContentsSheet, so
/// the detail page and 正文 never present different chapter lists.
/// Opens at once with the reader's rotating refresh indicator while the
/// source TOC loads (or comes from the persistent TOC cache); failures
/// offer an in-place retry.
class _OnlineTocSheet extends StatefulWidget {
  const _OnlineTocSheet({
    required this.load,
    required this.repository,
    required this.fallbackTitle,
  });

  final Future<List<SourceChapterItem>> Function(
    void Function(List<SourceChapterItem> partial, bool complete) onPartial,
  )
  load;
  final LibraryRepository repository;
  final String fallbackTitle;

  @override
  State<_OnlineTocSheet> createState() => _OnlineTocSheetState();
}

class _OnlineTocSheetState extends State<_OnlineTocSheet> {
  List<ChapterMeta>? _metas;
  bool _tocComplete = false;
  Object? _error;
  int _loadToken = 0;
  bool _descending = false;

  @override
  void initState() {
    super.initState();
    _load();
    _loadOrder();
  }

  Future<void> _loadOrder() async {
    try {
      final settings = ReaderSettings.decode(
        await widget.repository.getSetting('reader_settings'),
      );
      if (mounted) setState(() => _descending = settings.tocDescending);
    } catch (_) {
      // Reader settings are optional here; 正序 stays the default.
    }
  }

  void _setDescending(bool descending) {
    setState(() => _descending = descending);
    unawaited(() async {
      try {
        final current = ReaderSettings.decode(
          await widget.repository.getSetting('reader_settings'),
        );
        await widget.repository.setSetting(
          'reader_settings',
          current.copyWith(tocDescending: descending).encode(),
        );
      } catch (_) {
        // Persisting the order toggle is best-effort.
      }
    }());
  }

  void _load() {
    final token = ++_loadToken;
    // First page renders (and chapters open) immediately; later
    // pages append in the background. A failure after a partial
    // list keeps the loaded chapters and reports the loaded
    // range plus the error instead of silently stopping.
    widget
        .load((partial, complete) {
          if (!mounted || token != _loadToken) return;
          setState(() {
            _metas = SourceService.chapterMetasFromToc(partial);
            _tocComplete = complete;
          });
        })
        .then(
          (chapters) {
            if (!mounted || token != _loadToken) return;
            setState(() {
              _metas = SourceService.chapterMetasFromToc(chapters);
              _tocComplete = true;
              _error = null;
            });
          },
          onError: (Object error) {
            if (!mounted || token != _loadToken) return;
            setState(() => _error = error);
          },
        );
  }

  void _retry() {
    setState(() {
      _metas = null;
      _tocComplete = false;
      _error = null;
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final metas = _metas;
    final error = _error;
    final loading = metas == null && error == null;
    if (!loading && metas != null && metas.isNotEmpty) {
      return SizedBox(
        key: const ValueKey('online-toc-sheet'),
        height: math.min(
          680,
          MediaQuery.sizeOf(context).height * MoliDrawerSpec.maxHeightFactor,
        ),
        child: Column(
          children: [
            if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '已加载 ${metas.length} 章，后续补齐失败：'
                        '${sourceDetailErrorMessage(error)}',
                        style: MoliType.sans(
                          fontSize: 12.5,
                          color: scheme.error,
                        ),
                      ),
                    ),
                    TextButton(onPressed: _retry, child: const Text('重试')),
                  ],
                ),
              )
            else if (!_tocComplete)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 13,
                      height: 13,
                      child: MoliSpinner(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '已加载 ${metas.length} 章，正在后台补齐…',
                      style: MoliType.sans(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: TocChaptersView(
                metas: metas,
                currentIndex: -1,
                descending: _descending,
                onToggleOrder: () => _setDescending(!_descending),
                fallbackTitle: widget.fallbackTitle,
                onSelect: (index) => Navigator.of(context).pop(index),
              ),
            ),
          ],
        ),
      );
    }
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: Column(
          key: const ValueKey('online-toc-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Row(
                children: [
                  Text(
                    '目录',
                    style: MoliType.serif(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (metas != null)
                    Text(
                      '共 ${metas.length} 章',
                      style: MoliType.sans(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            if (loading)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 44),
                child: Center(
                  child: ReaderPageRefreshIndicator(
                    key: const ValueKey('online-toc-loading'),
                    palette: readerPaletteFor(
                      settings: const ReaderSettings(),
                      brightness: Theme.of(context).brightness,
                      semantic: semantic,
                    ),
                  ),
                ),
              )
            else if (error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
                child: Column(
                  key: const ValueKey('online-toc-error'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      sourceDetailErrorMessage(error),
                      textAlign: TextAlign.center,
                      style: MoliType.sans(
                        fontSize: 13.5,
                        height: 1.6,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextButton(
                      key: const ValueKey('online-toc-retry'),
                      onPressed: _retry,
                      child: const Text('重试'),
                    ),
                  ],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
                child: Text(
                  '这本书暂无目录',
                  textAlign: TextAlign.center,
                  style: MoliType.sans(
                    fontSize: 13.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _OnlineFact extends StatelessWidget {
  const _OnlineFact({
    required this.label,
    required this.value,
    this.onCopy,
    this.onOpen,
  });

  final String label;
  final String value;
  final VoidCallback? onCopy;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: MoliType.sans(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.2,
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (onOpen != null)
              IconButton(
                key: const ValueKey('detail-open-source-url'),
                onPressed: onOpen,
                tooltip: '在内置浏览器打开',
                visualDensity: VisualDensity.compact,
                iconSize: 17,
                color: scheme.onSurfaceVariant,
                icon: const Icon(Icons.language_rounded),
              ),
            if (onCopy != null)
              IconButton(
                key: const ValueKey('detail-copy-source-url'),
                onPressed: onCopy,
                tooltip: '复制原文网址',
                visualDensity: VisualDensity.compact,
                iconSize: 17,
                color: scheme.onSurfaceVariant,
                icon: const Icon(Icons.copy_rounded),
              ),
          ],
        ),
        Text(
          value,
          style: MoliType.sans(
            fontSize: 13,
            height: 1.65,
            color: scheme.onSurface.withValues(alpha: 0.86),
          ),
        ),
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
  const _BookActionsSheet({
    required this.item,
    required this.pinned,
    this.isOnline = false,
  });

  final BookShelfItem item;
  final bool pinned;
  final bool isOnline;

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
          if (isOnline)
            MoliActionRow(
              icon: Icons.refresh_rounded,
              title: '刷新书源详情',
              onTap: () => Navigator.of(context).pop('refresh'),
            ),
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
