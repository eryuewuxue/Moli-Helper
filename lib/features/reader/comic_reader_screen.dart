import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart'
    show GestureDisposition, ScaleGestureRecognizer, kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../data/database.dart' show Bookmark;
import '../../data/library_repository.dart';
import '../../core/app_theme.dart';
import '../../widgets/moli_spinner.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/export_text.dart'
    show saveBytesViaNativeSavePicker, saveImageToGallery;
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_loading.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_store.dart';
import 'contents_sheet.dart';
import 'reader_screen.dart';

/// 从图片文件头解析宽高比（只读头、不解码）：占位先按真实
/// 比例预留高度，解码完成原位替换不跳动；超长条图据此
/// 压低解码宽度防巨型位图。认不出返回 null。
@visibleForTesting
double? comicImageAspectFromBytes(Uint8List b) {
  int u16be(int o) => (b[o] << 8) | b[o + 1];
  int u32be(int o) =>
      (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
  int u16le(int o) => b[o] | (b[o + 1] << 8);
  double? ratio(int w, int h) => w > 0 && h > 0 ? w / h : null;
  try {
    // PNG: IHDR 宽高在 16..24 大端。
    if (b.length >= 24 &&
        b[0] == 0x89 &&
        b[1] == 0x50 &&
        b[2] == 0x4E &&
        b[3] == 0x47) {
      return ratio(u32be(16), u32be(20));
    }
    // GIF: 宽高在 6..10 小端。
    if (b.length >= 10 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
      return ratio(u16le(6), u16le(8));
    }
    // WebP: RIFF....WEBP + VP8 /VP8L/VP8X。
    if (b.length >= 30 &&
        b[0] == 0x52 &&
        b[8] == 0x57 &&
        b[9] == 0x45 &&
        b[10] == 0x42 &&
        b[11] == 0x50) {
      final kind = String.fromCharCodes(b.sublist(12, 16));
      if (kind == 'VP8X') {
        final w = 1 + (b[24] | (b[25] << 8) | (b[26] << 16));
        final h = 1 + (b[27] | (b[28] << 8) | (b[29] << 16));
        return ratio(w, h);
      }
      if (kind == 'VP8L' && b.length >= 25) {
        final bits = b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24);
        return ratio(1 + (bits & 0x3FFF), 1 + ((bits >> 14) & 0x3FFF));
      }
      if (kind == 'VP8 ' && b.length >= 30) {
        return ratio(u16le(26) & 0x3FFF, u16le(28) & 0x3FFF);
      }
      return null;
    }
    // JPEG: 扫 SOF0/1/2 段取宽高。
    if (b.length >= 4 && b[0] == 0xFF && b[1] == 0xD8) {
      var o = 2;
      while (o + 9 < b.length) {
        if (b[o] != 0xFF) {
          o++;
          continue;
        }
        final marker = b[o + 1];
        if (marker == 0xC0 || marker == 0xC1 || marker == 0xC2) {
          return ratio(u16be(o + 7), u16be(o + 5));
        }
        if (marker == 0xD8 ||
            marker == 0x01 ||
            (marker >= 0xD0 && marker <= 0xD9)) {
          o += 2;
          continue;
        }
        o += 2 + u16be(o + 2);
      }
    }
  } catch (_) {
    return null;
  }
  return null;
}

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
    this.debugHoldImages = false,
  });

  final Book book;
  final LibraryRepository repository;
  final int? initialChapter;
  final int? initialPage;

  /// 测试/截图注入：跳过扩展取图。
  final List<ComicImage>? debugImages;
  final Uint8List? debugImageBytes;

  /// 测试注入：图片永不返回，验未加载页占位与连翻。
  final bool debugHoldImages;

  static const modeSettingKey = 'comic_reader_mode';

  @override
  State<ComicReaderScreen> createState() => _ComicReaderScreenState();
}

class _ComicReaderScreenState extends State<ComicReaderScreen> {
  List<ChapterMeta> _metas = const [];
  int _chapter = 0;

  /// 页码只驱动底栏胶囊文字：用 notifier 局部更新，滚动/翻页
  /// 落页时不再 setState 整页重建（缓存区全部图片重建是
  /// 呼出菜单与滚动掉帧主因之一）。
  final _pageNotifier = ValueNotifier<int>(0);
  int get _page => _pageNotifier.value;
  set _page(int v) => _pageNotifier.value = v;
  List<ComicImage> _images = const [];
  bool _loading = true;
  String? _error;

  /// 全屏沉浸：悬浮层默认隐藏，点中间唤出。notifier 局部
  /// 更新覆盖层，呼出/收起不重建图片层。
  final _chromeNotifier = ValueNotifier<bool>(false);
  bool get _chrome => _chromeNotifier.value;

  /// 抽屉/菜单/预览打开期间暂停模糊带与邻页预取：抽屉滑动
  /// 动画下 backdrop 每帧重模糊、预解码抢帧，是点开目录
  /// 卡顿主因。计数防嵌套抽屉提前恢复。
  final _overlayNotifier = ValueNotifier<int>(0);

  /// 图片层滚动/翻页运动中暂停模糊（与书籍阅读器同铁律）。
  final _motionNotifier = ValueNotifier<bool>(false);

  /// 覆盖层挂载开关：收起动画播完才卸载（Visibility 保
  /// 状态，二次呼出零挂载成本）。
  final _chromeMountedNotifier = ValueNotifier<bool>(false);
  Timer? _chromeUnmountTimer;

  /// 'scroll' 条漫 | 'page' 翻页
  String _mode = 'scroll';

  final _scrollController = ScrollController();
  PageController? _pageController;

  /// 字节/解码图缓存（LRU 上限，防整章字节常驻内存）。
  final Map<String, Future<Uint8List>> _bytesCache = {};
  final Map<String, ImageProvider> _providerCache = {};
  static const _cacheCap = 24;

  /// 文件头解析出的真实宽高比：占位预留高度、长图限解码宽。
  final Map<String, double> _aspectCache = {};
  final Set<String> _prefetched = {};
  Timer? _prefetchTimer;
  int _prefetchGen = 0;

  /// 连翻目标页：动画未落页时连续点按在此基础上累进，
  /// 不等当前页加载/落定，想翻几页翻几页。
  int? _flipTarget;
  int? _tapPointer;

  /// 下一章预取：图片列表+首图已就绪时衔接零等待。
  int? _nextChapterIndex;
  List<ComicImage>? _nextChapterImages;
  bool _autoNextFired = false;
  Offset? _tapDownPos;
  DateTime? _tapDownAt;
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
    _chromeUnmountTimer?.cancel();
    _chromeNotifier.value = !_chrome;
    if (_chrome) {
      _chromeMountedNotifier.value = true;
    } else {
      _chromeUnmountTimer = Timer(const Duration(milliseconds: 240), () {
        if (!_chrome) _chromeMountedNotifier.value = false;
      });
    }
    _applySystemBars();
  }

  /// 打开抽屉/菜单/预览的统一包裹：期间停模糊+停预取，
  /// 关闭后恢复预取。动作由各菜单项点按时立即执行，
  /// 不等退场动画结束（旧逻辑 await 抽屉 future，模式
  /// 切换/上下章要等动画播完才动，感觉卡手）。
  Future<T?> _withOverlay<T>(Future<T?> Function() open) async {
    _overlayNotifier.value++;
    _prefetchTimer?.cancel();
    try {
      return await open();
    } finally {
      _overlayNotifier.value--;
      if (mounted && _overlayNotifier.value == 0 && !_loading) {
        _schedulePrefetch(_page, delay: const Duration(milliseconds: 350));
      }
    }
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
    _prefetchTimer?.cancel();
    _pageNotifier.dispose();
    _chromeNotifier.dispose();
    _overlayNotifier.dispose();
    _motionNotifier.dispose();
    _chromeMountedNotifier.dispose();
    _chromeUnmountTimer?.cancel();
    _prefetchGen++;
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
    List<ComicImage>? prefetchedImages,
  }) async {
    if (_metas.isEmpty) {
      setState(() {
        _loading = false;
        _error = '这本漫画暂无目录';
      });
      return;
    }
    _prefetchTimer?.cancel();
    _prefetchGen++;
    _prefetched.clear();
    _flipTarget = null;
    _autoNextFired = false;
    if (_nextChapterIndex != chapter) {
      _nextChapterIndex = null;
      _nextChapterImages = null;
    }
    // 预取就绪时直接换章不亮加载页（无缝衔接）。
    final seamless = prefetchedImages != null || widget.debugImages != null;
    setState(() {
      _chapter = chapter;
      _page = page;
      _loading = !seamless;
      _error = null;
      if (!seamless) _images = const [];
    });
    try {
      List<ComicImage> images;
      if (prefetchedImages != null) {
        images = prefetchedImages;
      } else if (widget.debugImages != null) {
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
          // 图片列表缓存进章节（清理缓存/移除书架一并清掉）；
          // 写库不阻塞出图。
          unawaited(
            widget.repository
                .storeExtensionChapterCache(
                  widget.book.id,
                  chapter,
                  'comic:${jsonEncode([for (final i in images) i.toJson()])}',
                  images.length,
                )
                .catchError((Object _) {}),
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
      // PageView 换 controller 仍保留旧滚动位置，换章后
      // 强制落到目标页（否则无缝衔接会停在上一章末页）。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _pageController;
        if (mounted && c != null && c.hasClients && c.page?.round() != _page) {
          c.jumpToPage(_page);
        }
      });
      if (_mode == 'scroll' && _page > 0) {
        _restoringScroll = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToPage(_page);
          _restoringScroll = false;
        });
      }
      _applySystemBars();
      _saveProgress();
      // 落页即预取邻页（取字节+预解码），翻过去时已就绪。
      _schedulePrefetch(_page, delay: const Duration(milliseconds: 60));
      unawaited(_prefetchNextChapter());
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
    // 以视口顶部最近的页为当前页。只扫当前页附近窗口
    // （旧逻辑每帧全章 localToGlobal，长章滚动掉帧）；
    // 快速甩动跳多页时窗口向前扩展到越过视口顶为止。
    var current = _page;
    final start = (_page - 2).clamp(0, _images.length - 1);
    for (var i = start; i < _images.length; i++) {
      final box =
          _pageKeys[i]?.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) {
        if (i > _page + 4) break;
        continue;
      }
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= 120) {
        current = i;
      } else if (i > current) {
        break;
      }
    }
    if (current != _page) {
      _page = current;
      _scheduleSave();
      _schedulePrefetch(current, delay: const Duration(milliseconds: 300));
    }
    // 条漫滚近底自动接下一章，不点按钮不确认。
    final pos = _scrollController.position;
    if (!_autoNextFired &&
        pos.maxScrollExtent > 0 &&
        pos.pixels >= pos.maxScrollExtent - 500 &&
        _adjacentChapter(1) != null) {
      _autoNextFired = true;
      unawaited(_goChapter(1));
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

  void _recordAspect(String url, Uint8List bytes) {
    if (_aspectCache.containsKey(url)) return;
    final aspect = comicImageAspectFromBytes(bytes);
    if (aspect != null) _aspectCache[url] = aspect;
  }

  Future<Uint8List> _bytesFor(ComicImage image) {
    if (widget.debugHoldImages) return Completer<Uint8List>().future;
    if (widget.debugImageBytes != null) {
      _recordAspect(image.url, widget.debugImageBytes!);
      return Future.value(widget.debugImageBytes);
    }
    final hit = _bytesCache.remove(image.url);
    if (hit != null) {
      _bytesCache[image.url] = hit; // LRU 触碰
      return hit;
    }
    final future = () async {
      final store = _store;
      if (store == null) throw StateError('扩展引擎未就绪');
      try {
        final bytes = await store.fetchComicImageByBook(widget.book.id, image);
        _recordAspect(image.url, bytes);
        return bytes;
      } catch (_) {
        _bytesCache.remove(image.url);
        rethrow;
      }
    }();
    _bytesCache[image.url] = future;
    while (_bytesCache.length > _cacheCap) {
      _bytesCache.remove(_bytesCache.keys.first);
    }
    return future;
  }

  /// 按屏宽降采样解码：原图常 1200px+ 宽甚至超长条，
  /// 整图原尺寸解码是翻页瞬间卡顿与内存峰值主因。
  /// 解码宽 = 屏幕物理宽；超长图再压宽使解码高 ≤8192。
  /// provider 按 url+解码宽缓存稳定身份，命中图片缓存。
  ImageProvider _providerFor(ComicImage image, Uint8List bytes) {
    final mq = MediaQuery.of(context);
    var decodeWidth = (mq.size.width * mq.devicePixelRatio).round();
    final aspect = _aspectCache[image.url];
    if (aspect != null && aspect > 0) {
      final capped = (8192 * aspect).floor();
      if (capped > 0 && capped < decodeWidth) decodeWidth = capped;
    }
    decodeWidth = decodeWidth.clamp(320, 1920);
    final key = '${image.url}#$decodeWidth';
    final hit = _providerCache.remove(key);
    if (hit != null) {
      _providerCache[key] = hit;
      return hit;
    }
    final provider = ResizeImage(
      MemoryImage(bytes),
      width: decodeWidth,
      allowUpscaling: false,
    );
    _providerCache[key] = provider;
    while (_providerCache.length > _cacheCap) {
      final oldest = _providerCache.keys.first;
      _providerCache.remove(oldest)?.evict();
    }
    return provider;
  }

  /// 邻页预取+预解码：翻页动画开始前邻页已解码就绪，
  /// 动画不被取图/base64/解码阻塞。逐页串行、翻页后
  /// 延时启动，避免与当前翻页动画抢解码资源；换章作废。
  void _schedulePrefetch(int center, {required Duration delay}) {
    if (_overlayNotifier.value > 0) return; // 抽屉动画期间不抢帧
    _prefetchTimer?.cancel();
    final gen = _prefetchGen;
    _prefetchTimer = Timer(delay, () async {
      final offsets = _mode == 'page'
          ? const [1, 2, -1, 3]
          : const [1, 2, 3, 4, -1];
      for (final off in offsets) {
        if (!mounted || gen != _prefetchGen) return;
        final i = center + off;
        if (i < 0 || i >= _images.length) continue;
        final image = _images[i];
        if (!_prefetched.add(image.url)) continue;
        try {
          final bytes = await _bytesFor(image);
          if (!mounted || gen != _prefetchGen) return;
          await precacheImage(
            _providerFor(image, bytes),
            context,
            onError: (_, _) {},
          );
        } catch (_) {
          _prefetched.remove(image.url); // 失败留待翻到时重试
        }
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

  /// 点按翻页：以连翻目标为基准累进，未加载页照样翻过去
  /// 显示加载占位，不卡手等加载；到章首/尾再进上下章。
  void _flip(int delta) {
    final base = _flipTarget ?? _page;
    final target = base + delta;
    if (target < 0) {
      _flipTarget = null;
      _goChapter(delta);
      return;
    }
    if (target > _images.length) return;
    // target == length 是下一章哨兵页，落页即自动衔接。
    _flipTarget = target;
    _pageController?.animateToPage(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
    _schedulePrefetch(target, delay: const Duration(milliseconds: 280));
  }

  Future<void> _goChapter(int delta) async {
    final target = _adjacentChapter(delta);
    if (target == null) {
      showMoliSnackBar(context, delta > 0 ? '已经是最后一章' : '已经是第一章');
      return;
    }
    final prefetched = delta > 0 && _nextChapterIndex == target
        ? _nextChapterImages
        : null;
    _nextChapterIndex = null;
    _nextChapterImages = null;
    await _loadChapter(target, prefetchedImages: prefetched);
  }

  /// 预取下一章图片列表与首三图（字节+预解码），
  /// 翻过末页/滚到底时直接衔接。失败静默，衔接时再拉。
  Future<void> _prefetchNextChapter() async {
    final target = _adjacentChapter(1);
    if (target == null || _nextChapterIndex == target) return;
    _nextChapterIndex = target;
    try {
      List<ComicImage> images;
      if (widget.debugImages != null) {
        images = widget.debugImages!;
      } else {
        final row = await widget.repository.getChapter(widget.book.id, target);
        final cached = _decodeCached(row?.blocksJson ?? '');
        if (cached != null && cached.isNotEmpty) {
          images = cached;
        } else {
          final store = _store;
          final locator = _metas[target].locator;
          if (store == null || locator == null) return;
          images = await store.fetchChapterImages(widget.book.id, locator);
          unawaited(
            widget.repository
                .storeExtensionChapterCache(
                  widget.book.id,
                  target,
                  'comic:${jsonEncode([for (final i in images) i.toJson()])}',
                  images.length,
                )
                .catchError((Object _) {}),
          );
        }
      }
      if (!mounted || _nextChapterIndex != target) return;
      _nextChapterImages = images;
      for (final image in images.take(3)) {
        if (!mounted || _nextChapterIndex != target) return;
        try {
          final bytes = await _bytesFor(image);
          if (!mounted) return;
          await precacheImage(
            _providerFor(image, bytes),
            context,
            onError: (_, _) {},
          );
        } catch (_) {}
      }
    } catch (_) {
      if (_nextChapterIndex == target) {
        _nextChapterIndex = null;
        _nextChapterImages = null;
      }
    }
  }

  Future<void> _setMode(String mode) async {
    if (_mode == mode) return;
    setState(() => _mode = mode);
    // 持久化不挡容器切换。
    unawaited(
      widget.repository.setSetting(ComicReaderScreen.modeSettingKey, mode),
    );
    if (mode == 'page') {
      _pageController?.dispose();
      _pageController = PageController(initialPage: _page);
      // PageView 换 controller 仍保留旧滚动位置，换章后
      // 强制落到目标页（否则无缝衔接会停在上一章末页）。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _pageController;
        if (mounted && c != null && c.hasClients && c.page?.round() != _page) {
          c.jumpToPage(_page);
        }
      });
    } else if (_page > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToPage(_page));
    }
  }

  Future<void> _addBookmark() async {
    // 先反馈后落库：写库不挡菜单退场与提示出现。
    showMoliSnackBar(context, '书签已添加');
    try {
      await widget.repository.addBookmark(
        bookId: widget.book.id,
        chapterIndex: _chapter,
        blockIndex: _page,
        charOffset: 0,
        chapterTitle: _meta?.title ?? widget.book.title,
        excerpt: '第 ${_page + 1} 页',
      );
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '书签添加失败，请重试');
    }
  }

  Future<void> _openContents() async {
    await _withOverlay(
      () => showMoliSheet<void>(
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
      ),
    );
  }

  Future<void> _openMenu() async {
    await _withOverlay(
      () => showMoliSheet<String>(
        context: context,
        builder: (ctx) => MoliMenuSheet(
          title: '漫画阅读',
          items: [
            MoliMenuItem(
              icon: Icons.view_day_outlined,
              label: '条漫上下滚动${_mode == 'scroll' ? '（当前）' : ''}',
              onTap: () => _menuAction(ctx, 'scroll'),
            ),
            MoliMenuItem(
              icon: Icons.menu_book_outlined,
              label: '翻页左右翻${_mode == 'page' ? '（当前）' : ''}',
              onTap: () => _menuAction(ctx, 'page'),
            ),
            MoliMenuItem(
              icon: Icons.list_alt_rounded,
              label: '目录 / 书签',
              onTap: () => _menuAction(ctx, 'toc'),
            ),
            MoliMenuItem(
              icon: Icons.bookmark_add_outlined,
              label: '添加书签（第 ${_page + 1} 页）',
              onTap: () => _menuAction(ctx, 'bookmark'),
            ),
            MoliMenuItem(
              icon: Icons.skip_previous_rounded,
              label: '上一章',
              onTap: () => _menuAction(ctx, 'prev'),
            ),
            MoliMenuItem(
              icon: Icons.skip_next_rounded,
              label: '下一章',
              onTap: () => _menuAction(ctx, 'next'),
            ),
            MoliMenuItem(
              icon: Icons.refresh_rounded,
              label: '刷新本章图片',
              onTap: () => _menuAction(ctx, 'refresh'),
            ),
          ],
        ),
      ),
    );
  }

  /// 菜单项点按立即执行（抽屉退场动画与动作并行），
  /// 不等 showMoliSheet future 在退场后才完成。
  void _menuAction(BuildContext ctx, String action) {
    Navigator.pop(ctx);
    if (action == 'toc') {
      // 目录是再推一层抽屉，等退场首帧再推避免路由打架；
      // 其余动作同帧执行，退场动画与切换并行。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_runMenuAction(action));
      });
    } else {
      unawaited(_runMenuAction(action));
    }
  }

  Future<void> _runMenuAction(String action) async {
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
        for (final p in _providerCache.values) {
          p.evict();
        }
        _providerCache.clear();
        _prefetched.clear();
        await _loadChapter(_chapter, page: _page, refresh: true);
    }
  }

  (String, String) _imageMimeExt(Uint8List b) {
    if (b.length >= 4 && b[0] == 0x89 && b[1] == 0x50) {
      return ('image/png', 'png');
    }
    if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8) {
      return ('image/jpeg', 'jpg');
    }
    if (b.length >= 12 && b[8] == 0x57 && b[9] == 0x45) {
      return ('image/webp', 'webp');
    }
    if (b.length >= 3 && b[0] == 0x47 && b[1] == 0x49) {
      return ('image/gif', 'gif');
    }
    return ('image/jpeg', 'jpg');
  }

  String _imageFileName(int index, String ext) {
    final safe = widget.book.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return '茉莉漫画-$safe-第${_chapter + 1}章-第${index + 1}页.$ext';
  }

  Future<void> _saveImage(
    Uint8List bytes,
    int index, {
    required bool gallery,
  }) async {
    final (mime, ext) = _imageMimeExt(bytes);
    final name = _imageFileName(index, ext);
    try {
      if (gallery) {
        final status = await saveImageToGallery(bytes, name, mime);
        if (!mounted) return;
        switch (status) {
          case 'saved':
            showMoliSnackBar(context, '图片已保存到相册');
            return;
          case 'permissionDenied':
            showMoliSnackBar(context, '没有存储权限，图片未能保存');
            return;
          case null:
            break; // 通道缺失走 SAF 文件保存兜底
          default:
            showMoliSnackBar(context, '保存图片失败，请重试');
            return;
        }
      }
      final saved = await saveBytesViaNativeSavePicker(
        bytes: bytes,
        fileName: name,
        mimeType: mime,
      );
      if (mounted && saved) showMoliSnackBar(context, '图片已保存');
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '保存图片失败，请重试');
    }
  }

  Future<void> _showImageMenu(Uint8List bytes, int index) async {
    await _withOverlay(
      () => showMoliSheet<String>(
        context: context,
        builder: (ctx) => MoliMenuSheet(
          title: '第 ${index + 1} 页图片',
          items: [
            MoliMenuItem(
              icon: Icons.zoom_in_rounded,
              label: '查看大图',
              onTap: () => _imageMenuAction(ctx, 'view', bytes, index),
            ),
            MoliMenuItem(
              icon: Icons.photo_library_outlined,
              label: '保存到相册',
              onTap: () => _imageMenuAction(ctx, 'gallery', bytes, index),
            ),
            MoliMenuItem(
              icon: Icons.save_alt_rounded,
              label: '保存到文件',
              onTap: () => _imageMenuAction(ctx, 'file', bytes, index),
            ),
          ],
        ),
      ),
    );
  }

  void _imageMenuAction(
    BuildContext ctx,
    String action,
    Uint8List bytes,
    int index,
  ) {
    Navigator.pop(ctx);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_runImageMenuAction(action, bytes, index));
    });
  }

  Future<void> _runImageMenuAction(
    String action,
    Uint8List bytes,
    int index,
  ) async {
    switch (action) {
      case 'view':
        await _previewImage(bytes, index);
      case 'gallery':
        await _saveImage(bytes, index, gallery: true);
      case 'file':
        await _saveImage(bytes, index, gallery: false);
    }
  }

  /// 全屏预览原图：捏合缩放，底部可直接存相册/文件。
  Future<void> _previewImage(Uint8List bytes, int index) async {
    await _withOverlay(
      () => showMoliDialog<void>(
        context: context,
        builder: (ctx) => SizedBox.expand(
          child: ColoredBox(
            color: Colors.black,
            child: Stack(
              children: [
                Positioned.fill(
                  child: InteractiveViewer(
                    minScale: 1,
                    maxScale: 5,
                    // 预览按 2 倍屏宽降采样解码：原图整图解码
                    // 是长按预览打开瞬间卡顿/内存峰值主因，
                    // 2 倍屏宽放大看仍清晰。
                    child: Image.memory(
                      bytes,
                      fit: BoxFit.contain,
                      cacheWidth:
                          (MediaQuery.sizeOf(ctx).width *
                                  MediaQuery.devicePixelRatioOf(ctx) *
                                  2)
                              .round()
                              .clamp(720, 2560),
                    ),
                  ),
                ),
                Positioned(
                  top: MediaQuery.paddingOf(ctx).top + 10,
                  left: 14,
                  child: MoliFloatingButton(
                    icon: Icons.close_rounded,
                    tooltip: '关闭预览',
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ),
                Positioned(
                  bottom: MediaQuery.paddingOf(ctx).bottom + 18,
                  left: 0,
                  right: 0,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: () =>
                            _saveImage(bytes, index, gallery: true),
                        icon: const Icon(
                          Icons.photo_library_outlined,
                          size: 18,
                        ),
                        label: const Text('保存到相册'),
                      ),
                      const SizedBox(width: 12),
                      FilledButton.tonalIcon(
                        onPressed: () =>
                            _saveImage(bytes, index, gallery: false),
                        icon: const Icon(Icons.save_alt_rounded, size: 18),
                        label: const Text('保存到文件'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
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
        // 占位尺寸稳定：条漫按真实宽高比（未知时典型页比）
        // 预留高度，翻页整页占满；字节到手但未解码完时
        // frameBuilder 继续占位，首帧就绪才原位替换，
        // 不再黑屏一闪+高度跳变。
        Widget placeholder() {
          final spinner = Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const MoliSpinner(color: Colors.grey),
                const SizedBox(height: 12),
                Text(
                  '第 ${index + 1} 页加载中',
                  style: const TextStyle(color: Colors.grey, fontSize: 13),
                ),
              ],
            ),
          );
          if (paged) return SizedBox.expand(child: spinner);
          return AspectRatio(
            aspectRatio: _aspectCache[image.url] ?? 0.72,
            child: spinner,
          );
        }

        if (!snapshot.hasData) return placeholder();
        final img = Image(
          image: _providerFor(image, snapshot.data!),
          // 翻页整页适配全屏；条漫宽满全屏、无边距。
          fit: paged ? BoxFit.contain : BoxFit.fitWidth,
          width: double.infinity,
          height: paged ? double.infinity : null,
          gaplessPlayback: true,
          frameBuilder: (context, child, frame, wasSync) {
            if (wasSync || frame != null) return child;
            return placeholder();
          },
        );
        return RepaintBoundary(
          child: GestureDetector(
            // 长按图片：查看大图 / 保存到相册 / 保存到文件。
            onLongPress: () => _showImageMenu(snapshot.data!, index),
            child: _Zoomable(child: img, paged: paged),
          ),
        );
      },
    );
  }

  Widget _body() {
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const MoliSpinner(color: Colors.grey),
            const SizedBox(height: 16),
            Text(
              _meta?.title ?? widget.book.title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              '正在加载这一章…',
              style: TextStyle(color: Colors.grey, fontSize: 13),
            ),
          ],
        ),
      );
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
      final hasNext = _adjacentChapter(1) != null;
      // 原始指针判单击（整页监听）：翻页动画中点按不被
      // 滚动手势竞技场吞掉，连翻不卡手；位移/时长过滤
      // 滑动与长按，双指捏合取消单击。
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          if (_tapPointer != null) {
            _tapPointer = null;
            return;
          }
          _tapPointer = event.pointer;
          _tapDownPos = event.position;
          _tapDownAt = DateTime.now();
        },
        onPointerUp: (event) {
          if (event.pointer != _tapPointer) return;
          _tapPointer = null;
          final down = _tapDownPos;
          final at = _tapDownAt;
          if (down == null || at == null) return;
          if ((event.position - down).distance > 14) return;
          if (DateTime.now().difference(at).inMilliseconds > 400) return;
          // 翻页区只留左右边缘中段，其余任意位置单击呼出。
          final size = MediaQuery.sizeOf(context);
          final pos = event.position;
          final inFlipBand =
              pos.dy > size.height * 0.18 && pos.dy < size.height * 0.82;
          if (inFlipBand && pos.dx < size.width * 0.16) {
            _flip(-1);
          } else if (inFlipBand && pos.dx > size.width * 0.84) {
            _flip(1);
          } else {
            _toggleChrome();
          }
        },
        onPointerCancel: (event) {
          if (event.pointer == _tapPointer) _tapPointer = null;
        },
        child: PageView.builder(
          key: const ValueKey('comic-page-view'),
          controller: _pageController,
          allowImplicitScrolling: true,
          // 末尾哨兵页：滑过末页落到哨兵即自动接下一章。
          itemCount: _images.length + (hasNext ? 1 : 0),
          onPageChanged: (page) {
            if (page >= _images.length) {
              unawaited(_goChapter(1));
              return;
            }
            _page = page;
            if (_flipTarget == page) _flipTarget = null;
            _scheduleSave();
            _schedulePrefetch(
              (_flipTarget ?? page).clamp(0, _images.length - 1),
              delay: const Duration(milliseconds: 280),
            );
          },
          itemBuilder: (context, i) {
            if (i >= _images.length) {
              final next = _adjacentChapter(1);
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const MoliSpinner(color: Colors.grey),
                    const SizedBox(height: 16),
                    Text(
                      next != null ? '下一章 · ${_metas[next].title}' : '下一章',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '正在衔接…',
                      style: TextStyle(color: Colors.grey, fontSize: 13),
                    ),
                  ],
                ),
              );
            }
            return _imageView(_images[i], i, paged: true);
          },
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
        if (pos.dx > size.width * 0.12 &&
            pos.dx < size.width * 0.88 &&
            pos.dy > size.height * 0.15 &&
            pos.dy < size.height * 0.85) {
          _toggleChrome();
        }
      },
      child: ListView.builder(
        key: const ValueKey('comic-scroll-view'),
        controller: _scrollController,
        // 视口外预构建约一屏半，滚到时图片已在解码/就绪。
        scrollCacheExtent: const ScrollCacheExtent.pixels(1400),
        padding: EdgeInsets.zero,
        itemCount: _images.length + 1,
        itemBuilder: (context, i) {
          if (i == _images.length) {
            final next = _adjacentChapter(1);
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: Text(
                  next != null ? '下一章 · ${_metas[next].title}' : '已经是最后一章',
                  style: const TextStyle(color: Colors.grey, fontSize: 13),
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
    // 全屏沉浸：黑底图片铺满；图片层独立 RepaintBoundary，
    // 覆盖层（模糊带+顶底菜单）由 notifier 局部更新，
    // 呼出/收起/页码变化都不重建图片层。
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  // 滚动通知可能在帧内派发，notifier 改值
                  // 推迟到帧后，避免 build scheduled during frame。
                  final moving = n is ScrollStartNotification
                      ? true
                      : n is ScrollEndNotification
                      ? false
                      : null;
                  if (moving != null && _motionNotifier.value != moving) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _motionNotifier.value = moving;
                    });
                  }
                  return false;
                },
                child: _body(),
              ),
            ),
          ),
          Positioned.fill(child: _chromeOverlay(context)),
        ],
      ),
    );
  }

  /// 顶底菜单+上下模糊带：常驻挂载（Visibility 保状态），
  /// 呼出/收起只播透明度+位移动画，不再整页重建/重新挂载
  /// backdrop。模糊在抽屉打开或图片滚动/翻页时暂停，
  /// 避免动画期间每帧重模糊。
  Widget _chromeOverlay(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final top = MediaQuery.paddingOf(context).top;
    final bottom = MediaQuery.paddingOf(context).bottom;
    return ListenableBuilder(
      listenable: Listenable.merge([
        _chromeNotifier,
        _overlayNotifier,
        _motionNotifier,
        _chromeMountedNotifier,
      ]),
      builder: (context, _) {
        final chrome = _chrome;
        final blurOn =
            chrome && _overlayNotifier.value == 0 && !_motionNotifier.value;
        Widget band({required bool fromTop, required double height}) =>
            Positioned(
              top: fromTop ? 0 : null,
              bottom: fromTop ? null : 0,
              left: 0,
              right: 0,
              height: height,
              child: EdgeBlurBand(
                fromTop: fromTop,
                tint: Colors.black,
                isDark: true,
                blurEnabled: blurOn,
              ),
            );
        Widget bar({
          required bool fromTop,
          required double offset,
          required Widget child,
        }) => Positioned(
          top: fromTop ? offset : null,
          bottom: fromTop ? null : offset,
          left: 14,
          right: 14,
          child: AnimatedSlide(
            offset: chrome ? Offset.zero : Offset(0, fromTop ? -0.35 : 0.35),
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: AnimatedOpacity(
              opacity: chrome ? 1 : 0,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              child: child,
            ),
          ),
        );
        return Visibility(
          visible: _chromeMountedNotifier.value,
          maintainState: true,
          maintainAnimation: true,
          child: IgnorePointer(
            ignoring: !chrome,
            child: Stack(
              children: [
                band(fromTop: true, height: top + 150),
                band(fromTop: false, height: bottom + 110),
                bar(
                  fromTop: true,
                  offset: top + 10,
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
                bar(
                  fromTop: false,
                  offset: bottom + 14,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: semantic.card,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: semantic.hairline, width: 0.8),
                      boxShadow: MoliShadow.floating(
                        Theme.of(context).brightness,
                      ),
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
                          child: ValueListenableBuilder<int>(
                            valueListenable: _pageNotifier,
                            builder: (context, page, _) => Text(
                              _images.isEmpty
                                  ? ''
                                  : '第 ${_chapter + 1} 章 · ${page + 1}/${_images.length} 页',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontSize: 13,
                              ),
                            ),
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
            ),
          ),
        );
      },
    );
  }
}

/// 捏合缩放（无双击缩放，用户定版）。
///
/// 不用 InteractiveViewer：它的 ScaleGestureRecognizer 单指
/// 滑动超过 pan slop 也会赢下手势竞技场（panEnabled=false
/// 只在更新回调里拦、竞技场已经输了），条漫上下滑时与
/// ListView 纵向拖动抢手势、偶发滑不动。改自定义识别器：
/// 单指未放大时滑动超 touch slop 立即让给列表/翻页滚动，
/// 双指捏合才接管；放大后条漫纵向滑动仍让给列表（横向
/// 拖动平移图片），翻页模式放大后单指平移。
class _Zoomable extends StatefulWidget {
  const _Zoomable({required this.child, required this.paged});
  final Widget child;
  final bool paged;

  @override
  State<_Zoomable> createState() => _ZoomableState();
}

class _ZoomableState extends State<_Zoomable> {
  final _controller = TransformationController();
  bool _zoomed = false;
  double _startScale = 1;
  Offset _startScene = Offset.zero;

  double get _scale => _controller.value.getMaxScaleOnAxis();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onStart(ScaleStartDetails details) {
    _startScale = _scale;
    final m = _controller.value.storage;
    _startScene = Offset(
      (details.localFocalPoint.dx - m[12]) / _startScale,
      (details.localFocalPoint.dy - m[13]) / _startScale,
    );
  }

  void _onUpdate(ScaleUpdateDetails details) {
    final desired = (_startScale * details.scale).clamp(1.0, 4.0);
    final size = (context.findRenderObject() as RenderBox?)?.size;
    var tx = details.localFocalPoint.dx - desired * _startScene.dx;
    var ty = details.localFocalPoint.dy - desired * _startScene.dy;
    if (size != null) {
      tx = tx.clamp(size.width - size.width * desired, 0.0);
      ty = ty.clamp(size.height - size.height * desired, 0.0);
    }
    _controller.value = Matrix4.identity()
      ..translateByDouble(tx, ty, 0, 1)
      ..scaleByDouble(desired, desired, desired, 1);
    final zoomed = desired > 1.01;
    if (_zoomed != zoomed) setState(() => _zoomed = zoomed);
  }

  void _onEnd(ScaleEndDetails details) {
    if (_scale < 1.05) {
      _controller.value = Matrix4.identity();
      if (_zoomed) setState(() => _zoomed = false);
    }
  }

  /// 单指滑动是否让给外层滚动：未放大一律让；条漫放大后
  /// 纵向为主仍让给列表（上下滑永远跟手），横向平移图片；
  /// 翻页放大后单指平移、不让。
  bool _yieldSinglePointer(Offset delta) {
    if (!_zoomed) return true;
    if (widget.paged) return false;
    return delta.dy.abs() >= delta.dx.abs();
  }

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        _PinchOnlyScaleRecognizer:
            GestureRecognizerFactoryWithHandlers<_PinchOnlyScaleRecognizer>(
              () => _PinchOnlyScaleRecognizer(shouldYield: _yieldSinglePointer),
              (recognizer) {
                recognizer
                  ..onStart = _onStart
                  ..onUpdate = _onUpdate
                  ..onEnd = _onEnd;
              },
            ),
      },
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) =>
              Transform(transform: _controller.value, child: child),
          child: widget.child,
        ),
      ),
    );
  }
}

/// 只接管双指捏合（及放大后平移）的缩放识别器：单指滑动
/// 超 touch slop 且 [shouldYield] 时主动认输，外层
/// ListView/PageView 纵向/横向拖动立即接管，不卡手。
/// 双指在滑动超 slop 前落下则正常捏合。
class _PinchOnlyScaleRecognizer extends ScaleGestureRecognizer {
  _PinchOnlyScaleRecognizer({required this.shouldYield});

  final bool Function(Offset delta) shouldYield;
  final _downPositions = <int, Offset>{};
  bool _yielded = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _downPositions[event.pointer] = event.position;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (!_yielded && event is PointerMoveEvent && pointerCount < 2) {
      final down = _downPositions[event.pointer];
      if (down != null) {
        final delta = event.position - down;
        if (delta.distance > kTouchSlop && shouldYield(delta)) {
          _yielded = true;
          _downPositions.remove(event.pointer);
          resolve(GestureDisposition.rejected);
          // 认输后识别器已停追踪、状态复位，本事件不能再
          // 喂给父类（assert _state != ready）。
          return;
        }
      }
    }
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _downPositions.remove(event.pointer);
      if (_downPositions.isEmpty) _yielded = false;
    }
    super.handleEvent(event);
  }
}
