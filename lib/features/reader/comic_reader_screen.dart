import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../data/database.dart' show Bookmark;
import '../../data/library_repository.dart';
import '../../core/app_theme.dart';
import '../../widgets/moli_spinner.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_loading.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_store.dart';
import 'contents_sheet.dart';
import 'reader_screen.dart';

/// 按类型选容器：详情骨架全类型统一，只是容器不同——
/// comic 进漫画容器，其余进书籍阅读器（音视频后续同理）。
Future<Widget> buildReaderForBook({
  required Book book,
  required LibraryRepository repository,
  int? initialChapter,
  int? initialBlock,
  int? initialOffset,
  Future<String?> Function()? onReselectSource,
}) async {
  if (book.format == 'extension' &&
      await ExtensionStore(repository).bookType(book.id) == 'comic') {
    return ComicReaderScreen(
      book: book,
      repository: repository,
      initialChapter: initialChapter,
      initialPage: initialBlock,
    );
  }
  return ReaderScreen(
    book: book,
    repository: repository,
    initialChapter: initialChapter,
    initialBlock: initialBlock,
    initialOffset: initialOffset,
    onReselectSource: onReselectSource,
  );
}

/// 先导航后加载的容器分发：调用方同步 push 本组件立即进页，
/// 类型解析（查库）在页内完成，未解析出容器前光圈+骨架占位，
/// 不再等 buildReaderForBook 的 await 才跳转。
class ReaderContainer extends StatefulWidget {
  const ReaderContainer({
    super.key,
    required this.book,
    required this.repository,
    this.initialChapter,
    this.initialBlock,
    this.initialOffset,
    this.onReselectSource,
  });

  final Book book;
  final LibraryRepository repository;
  final int? initialChapter;
  final int? initialBlock;
  final int? initialOffset;
  final Future<String?> Function()? onReselectSource;

  @override
  State<ReaderContainer> createState() => _ReaderContainerState();
}

class _ReaderContainerState extends State<ReaderContainer> {
  Widget? _reader;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  Future<void> _resolve() async {
    try {
      final reader = await buildReaderForBook(
        book: widget.book,
        repository: widget.repository,
        initialChapter: widget.initialChapter,
        initialBlock: widget.initialBlock,
        initialOffset: widget.initialOffset,
        onReselectSource: widget.onReselectSource,
      );
      if (mounted) setState(() => _reader = reader);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reader = _reader;
    if (reader != null) return reader;
    return Scaffold(
      body: MoliLoadingPlaceholder(
        key: const ValueKey('reader-container-loading'),
        title: widget.book.title,
        message: '正在打开…',
        error: _error?.toString(),
        showSkeleton: true,
        onRetry: () {
          setState(() => _error = null);
          _resolve();
        },
      ),
    );
  }
}

/// 漫画容器：详情骨架与书籍统一，开始阅读进这里。
/// 条漫上下滚动 / 翻页左右翻两种模式菜单切换并持久化；
/// 双击/捏合缩放，进度（章/页）、上下章、目录、书签沿用
/// 书籍同一套数据（progress.blockIndex = 页码）。
class ComicReaderScreen extends StatefulWidget {
  const ComicReaderScreen({
    super.key,
    required this.book,
    required this.repository,
    this.initialChapter,
    this.initialPage,
    this.debugImages,
    this.debugImageBytes,
  });

  final Book book;
  final LibraryRepository repository;
  final int? initialChapter;
  final int? initialPage;

  /// 测试/截图注入：跳过扩展取图。
  final List<ComicImage>? debugImages;
  final Uint8List? debugImageBytes;

  static const modeSettingKey = 'comic_reader_mode';

  @override
  State<ComicReaderScreen> createState() => _ComicReaderScreenState();
}

class _ComicReaderScreenState extends State<ComicReaderScreen> {
  List<ChapterMeta> _metas = const [];
  int _chapter = 0;
  int _page = 0;
  List<ComicImage> _images = const [];
  bool _loading = true;
  String? _error;

  /// 全屏沉浸：悬浮层默认隐藏，点中间唤出。
  bool _chrome = false;

  /// 'scroll' 条漫 | 'page' 翻页
  String _mode = 'scroll';

  final _scrollController = ScrollController();
  PageController? _pageController;
  final Map<String, Future<Uint8List>> _bytesCache = {};
  final Map<int, GlobalKey> _pageKeys = {};
  Timer? _saveTimer;
  bool _restoringScroll = false;

  ExtensionStore? get _store {
    try {
      return context.read<ExtensionStore>();
    } catch (_) {
      return null;
    }
  }

  ChapterMeta? get _meta =>
      _chapter >= 0 && _chapter < _metas.length ? _metas[_chapter] : null;

  /// 全屏沉浸系统栏：隐藏状态栏，保留手势条（与书籍阅读器
  /// 同一铁律——immersiveSticky 会吞第一次返回手势）；悬浮层
  /// 唤出或加载/出错时两栏都显示。
  void _applySystemBars() {
    final showBoth = _chrome || _loading || _error != null;
    unawaited(
      showBoth
          ? SystemChrome.setEnabledSystemUIMode(
              SystemUiMode.edgeToEdge,
              overlays: SystemUiOverlay.values,
            )
          : SystemChrome.setEnabledSystemUIMode(
              SystemUiMode.manual,
              overlays: const [SystemUiOverlay.bottom],
            ),
    );
  }

  void _toggleChrome() {
    setState(() => _chrome = !_chrome);
    _applySystemBars();
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _applySystemBars();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _saveProgress();
    _scrollController.dispose();
    _pageController?.dispose();
    // 离开漫画容器把系统栏交还 edge-to-edge。
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.edgeToEdge,
        overlays: SystemUiOverlay.values,
      ),
    );
    super.dispose();
  }

  Future<void> _init() async {
    final mode = await widget.repository.getSetting(
      ComicReaderScreen.modeSettingKey,
    );
    if (mode == 'page' || mode == 'scroll') _mode = mode!;
    _metas = await widget.repository.getChapterMetas(widget.book.id);
    final progress = await widget.repository.getProgress(widget.book.id);
    var chapter = widget.initialChapter ?? progress?.chapterIndex ?? 0;
    // 跳过卷标题落到最近的正文章。
    while (chapter < _metas.length && _metas[chapter].kind == 'volume') {
      chapter++;
    }
    if (chapter >= _metas.length) chapter = _metas.length - 1;
    if (chapter < 0) chapter = 0;
    final page =
        widget.initialPage ??
        (widget.initialChapter == null ? progress?.blockIndex ?? 0 : 0);
    await widget.repository.touchBook(widget.book.id);
    await _loadChapter(chapter, page: page);
  }

  Future<void> _loadChapter(
    int chapter, {
    int page = 0,
    bool refresh = false,
  }) async {
    if (_metas.isEmpty) {
      setState(() {
        _loading = false;
        _error = '这本漫画暂无目录';
      });
      return;
    }
    setState(() {
      _chapter = chapter;
      _page = page;
      _loading = true;
      _error = null;
      _images = const [];
    });
    try {
      List<ComicImage> images;
      if (widget.debugImages != null) {
        images = widget.debugImages!;
      } else {
        final row = await widget.repository.getChapter(widget.book.id, chapter);
        final cached = refresh ? null : _decodeCached(row?.blocksJson ?? '');
        if (cached != null && cached.isNotEmpty) {
          images = cached;
        } else {
          final store = _store;
          final locator = _meta?.locator;
          if (store == null || locator == null) {
            throw StateError('扩展引擎未就绪，无法打开漫画');
          }
          images = await store.fetchChapterImages(widget.book.id, locator);
          // 图片列表缓存进章节（清理缓存/移除书架一并清掉）。
          await widget.repository.storeExtensionChapterCache(
            widget.book.id,
            chapter,
            'comic:${jsonEncode([for (final i in images) i.toJson()])}',
            images.length,
          );
        }
      }
      if (!mounted) return;
      setState(() {
        _images = images;
        _page = page.clamp(0, images.isEmpty ? 0 : images.length - 1);
        _loading = false;
      });
      _pageController?.dispose();
      _pageController = PageController(initialPage: _page);
      if (_mode == 'scroll' && _page > 0) {
        _restoringScroll = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToPage(_page);
          _restoringScroll = false;
        });
      }
      _applySystemBars();
      _saveProgress();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
      _applySystemBars();
    }
  }

  List<ComicImage>? _decodeCached(String raw) {
    if (!raw.startsWith('comic:')) return null;
    try {
      return parseComicImages(jsonDecode(raw.substring(6)));
    } catch (_) {
      return null;
    }
  }

  void _scrollToPage(int page) {
    final ctx = _pageKeys[page]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(ctx, alignment: 0);
    }
  }

  void _onScroll() {
    if (_mode != 'scroll' || _restoringScroll || _images.isEmpty) return;
    // 以视口顶部最近的页为当前页（页高不一，逐个量位置）。
    var current = _page;
    for (var i = 0; i < _images.length; i++) {
      final box =
          _pageKeys[i]?.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= 120) current = i;
    }
    if (current != _page) {
      setState(() => _page = current);
      _scheduleSave();
    }
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _saveProgress);
  }

  void _saveProgress() {
    if (_metas.isEmpty || _images.isEmpty) return;
    final total = _metas.where((m) => m.kind != 'volume').length;
    final done = _metas.take(_chapter).where((m) => m.kind != 'volume').length;
    final fraction = total == 0
        ? 0.0
        : (done + (_page + 1) / _images.length) / total;
    unawaited(
      widget.repository.saveProgress(
        bookId: widget.book.id,
        chapterIndex: _chapter,
        blockIndex: _page,
        charOffset: 0,
        percent: fraction,
        finished: fraction >= 0.999,
      ),
    );
  }

  Future<Uint8List> _bytesFor(ComicImage image) {
    if (widget.debugImageBytes != null) {
      return Future.value(widget.debugImageBytes);
    }
    return _bytesCache.putIfAbsent(image.url, () async {
      final store = _store;
      if (store == null) throw StateError('扩展引擎未就绪');
      try {
        return await store.fetchComicImageByBook(widget.book.id, image);
      } catch (_) {
        _bytesCache.remove(image.url);
        rethrow;
      }
    });
  }

  int? _adjacentChapter(int delta) {
    var i = _chapter + delta;
    while (i >= 0 && i < _metas.length) {
      if (_metas[i].kind != 'volume') return i;
      i += delta;
    }
    return null;
  }

  Future<void> _goChapter(int delta) async {
    final target = _adjacentChapter(delta);
    if (target == null) {
      showMoliSnackBar(context, delta > 0 ? '已经是最后一章' : '已经是第一章');
      return;
    }
    await _loadChapter(target);
  }

  Future<void> _setMode(String mode) async {
    if (_mode == mode) return;
    setState(() => _mode = mode);
    await widget.repository.setSetting(ComicReaderScreen.modeSettingKey, mode);
    if (mode == 'page') {
      _pageController?.dispose();
      _pageController = PageController(initialPage: _page);
    } else if (_page > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToPage(_page));
    }
  }

  Future<void> _addBookmark() async {
    await widget.repository.addBookmark(
      bookId: widget.book.id,
      chapterIndex: _chapter,
      blockIndex: _page,
      charOffset: 0,
      chapterTitle: _meta?.title ?? widget.book.title,
      excerpt: '第 ${_page + 1} 页',
    );
    if (mounted) showMoliSnackBar(context, '书签已添加');
  }

  Future<void> _openContents() async {
    await showMoliSheet<void>(
      context: context,
      builder: (_) => ContentsSheet(
        metas: _metas,
        currentIndex: _chapter,
        repository: widget.repository,
        book: widget.book,
        chapterTitleAt: (i) =>
            i >= 0 && i < _metas.length ? _metas[i].title : widget.book.title,
        onSelectChapter: (chapter) => _loadChapter(chapter),
        onSelectBookmark: (Bookmark b) =>
            _loadChapter(b.chapterIndex, page: b.blockIndex),
        onSelectHighlight: (_) {},
      ),
    );
  }

  Future<void> _openMenu() async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (ctx) => MoliMenuSheet(
        title: '漫画阅读',
        items: [
          MoliMenuItem(
            icon: Icons.view_day_outlined,
            label: '条漫上下滚动${_mode == 'scroll' ? '（当前）' : ''}',
            onTap: () => Navigator.pop(ctx, 'scroll'),
          ),
          MoliMenuItem(
            icon: Icons.menu_book_outlined,
            label: '翻页左右翻${_mode == 'page' ? '（当前）' : ''}',
            onTap: () => Navigator.pop(ctx, 'page'),
          ),
          MoliMenuItem(
            icon: Icons.list_alt_rounded,
            label: '目录 / 书签',
            onTap: () => Navigator.pop(ctx, 'toc'),
          ),
          MoliMenuItem(
            icon: Icons.bookmark_add_outlined,
            label: '添加书签（第 ${_page + 1} 页）',
            onTap: () => Navigator.pop(ctx, 'bookmark'),
          ),
          MoliMenuItem(
            icon: Icons.skip_previous_rounded,
            label: '上一章',
            onTap: () => Navigator.pop(ctx, 'prev'),
          ),
          MoliMenuItem(
            icon: Icons.skip_next_rounded,
            label: '下一章',
            onTap: () => Navigator.pop(ctx, 'next'),
          ),
          MoliMenuItem(
            icon: Icons.refresh_rounded,
            label: '刷新本章图片',
            onTap: () => Navigator.pop(ctx, 'refresh'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'scroll':
      case 'page':
        await _setMode(action);
      case 'toc':
        await _openContents();
      case 'bookmark':
        await _addBookmark();
      case 'prev':
        await _goChapter(-1);
      case 'next':
        await _goChapter(1);
      case 'refresh':
        _bytesCache.clear();
        await _loadChapter(_chapter, page: _page, refresh: true);
    }
  }

  Widget _imageView(ComicImage image, int index, {required bool paged}) {
    return FutureBuilder<Uint8List>(
      future: _bytesFor(image),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return SizedBox(
            height: paged ? null : 320,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.broken_image_outlined, color: Colors.grey),
                  const SizedBox(height: 8),
                  Text(
                    '第 ${index + 1} 页加载失败\n${snapshot.error}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.grey, fontSize: 13),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      _bytesCache.remove(image.url);
                    }),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          );
        }
        if (!snapshot.hasData) {
          return SizedBox(
            height: paged ? null : 420,
            child: const Center(child: MoliSpinner(color: Colors.grey)),
          );
        }
        final img = Image.memory(
          snapshot.data!,
          // 翻页整页适配全屏；条漫宽满全屏、无边距。
          fit: paged ? BoxFit.contain : BoxFit.fitWidth,
          width: double.infinity,
          height: paged ? double.infinity : null,
          gaplessPlayback: true,
        );
        return _Zoomable(child: img, paged: paged);
      },
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: MoliSpinner(color: Colors.grey));
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.grey),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => _loadChapter(_chapter, page: _page),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (_mode == 'page') {
      return PageView.builder(
        key: const ValueKey('comic-page-view'),
        controller: _pageController,
        itemCount: _images.length,
        onPageChanged: (page) {
          setState(() => _page = page);
          _scheduleSave();
        },
        itemBuilder: (context, i) => GestureDetector(
          onTapUp: (details) {
            final width = MediaQuery.sizeOf(context).width;
            final x = details.localPosition.dx;
            if (x < width * 0.3) {
              if (_page > 0) {
                _pageController?.previousPage(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOut,
                );
              } else {
                _goChapter(-1);
              }
            } else if (x > width * 0.7) {
              if (_page < _images.length - 1) {
                _pageController?.nextPage(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOut,
                );
              } else {
                _goChapter(1);
              }
            } else {
              _toggleChrome();
            }
          },
          child: _imageView(_images[i], i, paged: true),
        ),
      );
    }
    // 点中间唤出/收起顶底悬浮菜单（整页检测，图片未解码
    // 塌陷的空白区也能点）；上下区留给滚动手势。
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapUp: (details) {
        final size = MediaQuery.sizeOf(context);
        final pos = details.globalPosition;
        if (pos.dx > size.width * 0.3 &&
            pos.dx < size.width * 0.7 &&
            pos.dy > size.height * 0.3 &&
            pos.dy < size.height * 0.7) {
          _toggleChrome();
        }
      },
      child: ListView.builder(
        key: const ValueKey('comic-scroll-view'),
        controller: _scrollController,
        padding: EdgeInsets.zero,
        itemCount: _images.length + 1,
        itemBuilder: (context, i) {
          if (i == _images.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: FilledButton.tonal(
                  onPressed: () => _goChapter(1),
                  child: const Text('下一章'),
                ),
              ),
            );
          }
          return KeyedSubtree(
            key: _pageKeys.putIfAbsent(i, () => GlobalKey()),
            child: _imageView(_images[i], i, paged: false),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 全屏沉浸：黑底图片铺满，模糊带不占图片区；悬浮层
    // 默认隐藏、点中间唤出，唤出时仍是茉莉悬浮风格。
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final top = MediaQuery.paddingOf(context).top;
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(child: _body()),
          if (_chrome) ...[
            Positioned(
              top: top + 10,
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
                        '${widget.book.title} · ${_meta?.title ?? ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: scheme.onSurface,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  MoliFloatingButton(
                    key: const ValueKey('comic-menu-button'),
                    icon: Icons.more_vert_rounded,
                    tooltip: '漫画阅读菜单',
                    onPressed: _openMenu,
                  ),
                ],
              ),
            ),
            Positioned(
              bottom: bottom + 14,
              left: 14,
              right: 14,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                decoration: BoxDecoration(
                  color: semantic.card,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: semantic.hairline, width: 0.8),
                  boxShadow: MoliShadow.floating(Theme.of(context).brightness),
                ),
                child: Row(
                  children: [
                    IconButton(
                      icon: Icon(
                        Icons.skip_previous_rounded,
                        color: scheme.onSurface,
                      ),
                      tooltip: '上一章',
                      onPressed: () => _goChapter(-1),
                    ),
                    Expanded(
                      child: Text(
                        _images.isEmpty
                            ? ''
                            : '第 ${_chapter + 1} 章 · ${_page + 1}/${_images.length} 页',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.onSurface, fontSize: 13),
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.list_alt_rounded,
                        color: scheme.onSurface,
                      ),
                      tooltip: '目录',
                      onPressed: _openContents,
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.skip_next_rounded,
                        color: scheme.onSurface,
                      ),
                      tooltip: '下一章',
                      onPressed: () => _goChapter(1),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 双击缩放 + 捏合缩放。翻页模式整页缩放；条漫模式单图缩放
/// （未放大时不抢列表滚动手势）。
class _Zoomable extends StatefulWidget {
  const _Zoomable({required this.child, required this.paged});
  final Widget child;
  final bool paged;

  @override
  State<_Zoomable> createState() => _ZoomableState();
}

class _ZoomableState extends State<_Zoomable> {
  final _controller = TransformationController();
  TapDownDetails? _doubleTapDetails;
  bool _zoomed = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toggleZoom() {
    if (_zoomed) {
      _controller.value = Matrix4.identity();
      setState(() => _zoomed = false);
      return;
    }
    final pos = _doubleTapDetails?.localPosition ?? Offset.zero;
    const scale = 2.5;
    _controller.value = Matrix4.identity()
      ..translateByDouble(-pos.dx * (scale - 1), -pos.dy * (scale - 1), 0, 1)
      ..scaleByDouble(scale, scale, scale, 1);
    setState(() => _zoomed = true);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTapDown: (d) => _doubleTapDetails = d,
      onDoubleTap: _toggleZoom,
      child: InteractiveViewer(
        transformationController: _controller,
        minScale: 1,
        maxScale: 4,
        panEnabled: _zoomed,
        scaleEnabled: true,
        onInteractionEnd: (_) {
          final scale = _controller.value.getMaxScaleOnAxis();
          if (_zoomed != scale > 1.01) {
            setState(() => _zoomed = scale > 1.01);
          }
        },
        child: widget.child,
      ),
    );
  }
}
