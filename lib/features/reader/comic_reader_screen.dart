import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart'
    show
        DeviceGestureSettings,
        DragStartBehavior,
        GestureDisposition,
        ScaleGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../data/database.dart' show Bookmark;
import '../../data/browse_history.dart';
import '../../data/library_repository.dart';
import '../../core/app_theme.dart';
import '../../core/reader_settings.dart';
import '../../widgets/moli_spinner.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/export_text.dart'
    show saveBytesViaNativeSavePicker, saveImageToGallery;
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_loading.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_buttons.dart';
import '../extensions/extension_models.dart';
import '../library/book_detail_opener.dart';
import '../extensions/extension_login_sheet.dart' show ExtensionLoginButton;
import '../extensions/extension_store.dart';
import 'audio_player_screen.dart';
import 'change_source.dart';
import 'contents_sheet.dart';
import 'player_settings.dart'
    show playerSettingsCache, loadPlayerSettings, precacheChapterIndices;
import 'reader_screen.dart';
import 'stats_banking.dart';
import 'video_player_screen.dart';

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

int _sqrtInt(int v) {
  if (v <= 0) return 0;
  var r = v;
  var next = (r + 1) ~/ 2;
  while (next < r) {
    r = next;
    next = (r + v ~/ r) ~/ 2;
  }
  return r;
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
  // 本地媒体 format 即容器类型；扩展书查扩展声明类型。
  // 已定型（会话缓存命中）跳过 await 直接建容器
  // （batch258），未定型 aggregate 才走探测。
  final cachedType = book.format == 'extension'
      ? ExtensionStore.cachedBookType(book.id)
      : null;
  final bookType = book.format == 'extension'
      ? (cachedType ??
            await ExtensionStore(repository)
                .resolveBookType(book.id, chapterIndex: initialChapter))
      : (book.format == 'audio' ||
            book.format == 'video' ||
            book.format == 'comic')
      ? book.format
      : 'book';
  if (bookType == 'video') {
    unawaited(ExtensionStore.prewarmNativeVideoView());
    // 进页并行预取地址（batch98）：转场期间先取当前集
    // 地址进内存/章节缓存，播放页取址直接命中，不等进页
    // 后才开始签名取流。失败静默，播放页会正常重试。
    if (book.format == 'extension') {
      unawaited(() async {
        try {
          final metas = await repository.getChapterMetas(book.id);
          var idx = initialChapter ?? 0;
          if (initialChapter == null) {
            idx = (await repository.getProgress(book.id))?.chapterIndex ?? 0;
          }
          if (idx < 0 || idx >= metas.length) return;
          final locator = metas[idx].locator;
          if (locator == null) return;
          await ExtensionStore(repository).fetchChapterVideo(book.id, locator);
        } catch (_) {}
      }());
    }
    // 默认竖屏进页，横屏由用户手动切换（不自动探测）。
    return VideoPlayerScreen(
      book: book,
      repository: repository,
      initialChapter: initialChapter,
      initialOffsetMs: initialChapter == null ? null : initialOffset,
      initialLandscape: false,
    );
  }
  if (bookType == 'audio') {
    return AudioPlayerScreen(
      book: book,
      repository: repository,
      initialChapter: initialChapter,
      initialOffsetMs: initialChapter == null ? null : initialOffset,
    );
  }
  if (bookType == 'comic') {
    return ComicReaderScreen(
      book: book,
      repository: repository,
      initialChapter: initialChapter,
      initialPage: initialBlock,
      initialOffset: initialOffset,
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

Widget? _cachedReaderForBook({
  required Book book,
  required LibraryRepository repository,
  int? initialChapter,
  int? initialBlock,
  int? initialOffset,
  Future<String?> Function()? onReselectSource,
}) {
  final type = book.format == 'extension'
      ? ExtensionStore.cachedBookType(book.id)
      : (book.format == 'audio' ||
            book.format == 'video' ||
            book.format == 'comic')
      ? book.format
      : 'book';
  if (type == null) return null;
  return switch (type) {
    'video' => VideoPlayerScreen(
      book: book,
      repository: repository,
      initialChapter: initialChapter,
      initialOffsetMs: initialChapter == null ? null : initialOffset,
      initialLandscape: false,
    ),
    'audio' => AudioPlayerScreen(
      book: book,
      repository: repository,
      initialChapter: initialChapter,
      initialOffsetMs: initialChapter == null ? null : initialOffset,
    ),
    'comic' => ComicReaderScreen(
      book: book,
      repository: repository,
      initialChapter: initialChapter,
      initialPage: initialBlock,
      initialOffset: initialOffset,
    ),
    _ => ReaderScreen(
      book: book,
      repository: repository,
      initialChapter: initialChapter,
      initialBlock: initialBlock,
      initialOffset: initialOffset,
      onReselectSource: onReselectSource,
    ),
  };
}

class _ReaderContainerState extends State<ReaderContainer> {
  Widget? _reader;
  Object? _error;
  Timer? _tocRefreshTimer;

  @override
  void initState() {
    super.initState();
    // 浏览记录：直接进容器也记（batch170）。
    unawaited(BrowseHistoryStore(widget.repository).recordBook(widget.book));
    // 直接进容器后台自动刷新目录（batch140）：缓存目录先行、
    // 打开不等网络；新章落库后各容器经广播原位扩目录。
    // 延后 3 秒触发（batch143）：先让用户直接享受已缓存
    // 内容，目录刷新不与打开/首屏抢扩展 JS 与网络。
    // 从扩展详情进来刚拉过目录时冷却内不重复拉。
    if (widget.book.format == 'extension') {
      _tocRefreshTimer = Timer(const Duration(seconds: 3), () {
        if (!mounted) return;
        unawaited(
          ExtensionStore(widget.repository)
              .refreshBookTocInBackground(widget.book.id),
        );
      });
    }
    // 类型会话命中首帧直建容器（batch143），不闪打开骨架。
    _reader = _cachedReaderForBook(
      book: widget.book,
      repository: widget.repository,
      initialChapter: widget.initialChapter,
      initialBlock: widget.initialBlock,
      initialOffset: widget.initialOffset,
      onReselectSource: widget.onReselectSource,
    );
    if (_reader == null) _resolve();
  }

  @override
  void dispose() {
    _tocRefreshTimer?.cancel();
    super.dispose();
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
    // batch276：本地漫画/视频是黑底容器，占位同黑底，
    // 不先浅色再跳黑。
    final dark = widget.book.format == 'comic' || widget.book.format == 'video';
    final placeholder = MoliLoadingPlaceholder(
      key: const ValueKey('reader-container-loading'),
      title: widget.book.title,
      message: '正在打开…',
      error: _error?.toString(),
      onRetry: () {
        setState(() => _error = null);
        _resolve();
      },
    );
    return Scaffold(
      backgroundColor: dark ? Colors.black : null,
      body: dark
          ? Theme(data: MoliTheme.dark(), child: placeholder)
          : placeholder,
    );
  }
}

/// 条漫滚动物理：安卓默认 Clamping 的拖动起始阈值是
/// kTouchSlop(18dp)，手指先滑一段内容才动、起步发滞；
/// Bouncing 的阈值只有 3.5dp（iOS/成熟漫画容器同款），
/// 内容几乎立即跟手。惯性门槛压回 40（Bouncing 默认
/// 100，轻甩被判静止、滚动戛然而止也是不丝滑感来源）。
class _ComicScrollPhysics extends BouncingScrollPhysics {
  const _ComicScrollPhysics({super.parent});

  @override
  double get minFlingVelocity => 40;

  @override
  _ComicScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return _ComicScrollPhysics(parent: buildParent(ancestor));
  }
}

/// 漫画容器：详情骨架与书籍统一，开始阅读进这里。
/// 条漫上下滚动 / 翻页左右翻两种模式菜单切换并持久化；
/// 双击/捏合缩放，进度（章/页）、上下章、目录、书签沿用
/// 书籍同一套数据（progress.blockIndex = 页码）。
/// 漫画容器图片缓存提升（batch114）：条漫单张解码位图常
/// 10MB+，全局 128MiB 上限（main.dart）只装得下十来张，
/// 预取与可见页互相驱逐、滚回去重解码掉帧。进入漫画页
/// 提升到 192MiB（仍是上限、非预分配），退出恢复进入前
/// 的值，不再像旧实现只升不降、全局缓存永久膨胀。
/// 引用计数：嵌套/叠栈进入（换源 pushReplacement 时新页
/// init 先于旧页 dispose）只在最外层退出时恢复；
/// 重复 release 安全无操作。
@visibleForTesting
class ComicImageCacheBoost {
  ComicImageCacheBoost._();

  static const int boostedBytes = 192 << 20;

  static int _depth = 0;
  static ImageCache? _cache;
  static int? _previousBytes;

  @visibleForTesting
  static int get depth => _depth;

  static void acquire([ImageCache? cache]) {
    if (_depth == 0) {
      final target = cache ?? PaintingBinding.instance.imageCache;
      _cache = target;
      _previousBytes = target.maximumSizeBytes;
      // 用户在其它设置定的图片绘制缓存上限优先：漫画
      // 提升不超过该上限（默认 50MB 时不提升）。
      final userCap = playerSettingsCache.value.imageCacheMaxMb << 20;
      final cap = boostedBytes < userCap ? boostedBytes : userCap;
      if (target.maximumSizeBytes < cap) {
        target.maximumSizeBytes = cap;
      }
    }
    _depth++;
  }

  static void release() {
    if (_depth == 0) return;
    _depth--;
    if (_depth == 0) {
      final target = _cache;
      final previous = _previousBytes;
      if (target != null && previous != null) {
        target.maximumSizeBytes = previous;
      }
      _cache = null;
      _previousBytes = null;
    }
  }
}

class ComicReaderScreen extends StatefulWidget {
  const ComicReaderScreen({
    super.key,
    required this.book,
    required this.repository,
    this.initialChapter,
    this.initialPage,
    this.initialOffset,
    this.debugImages,
    this.debugImageBytes,
    this.debugHoldImages = false,
    this.debugChapterLoader,
  });

  final Book book;
  final LibraryRepository repository;
  final int? initialChapter;
  final int? initialPage;

  /// 页内滚动位置（千分比，progress.charOffset 同口径）。
  final int? initialOffset;

  /// 测试/截图注入：跳过扩展取图。
  final List<ComicImage>? debugImages;
  final Uint8List? debugImageBytes;

  /// 测试注入：图片永不返回，验未加载页占位与连翻。
  final bool debugHoldImages;

  /// 测试注入：按章返回图片列表（可模拟邻章取图失败后
  /// 重试成功），验条漫章间衔接的失败/重试路径。
  final Future<List<ComicImage>> Function(int chapter)? debugChapterLoader;

  static const modeSettingKey = 'comic_reader_mode';

  @override
  State<ComicReaderScreen> createState() => _ComicReaderScreenState();
}

class _ComicReaderScreenState extends State<ComicReaderScreen>
    with WidgetsBindingObserver {
  /// 本页是否持有图片缓存提升（dispose 时配对释放，
  /// 防重复 dispose 多减引用计数）。
  bool _imageCacheBoostHeld = false;
  bool _backgrounded = false;

  /// 浏览时长记账（batch144）：漫画前台停留计入我的统计。
  final _statsBanker = StatsTimeBanker();
  bool _finishedClaimed = false;
  List<ChapterMeta> _metas = const [];

  /// 目录后台刷新（batch140）：新章追加时原位扩目录，
  /// 条漫拼接下标不变，当前章图片不动。
  late final ExtensionStore _tocStore = ExtensionStore(widget.repository);

  void _onTocUpdated() {
    final update = _tocStore.tocUpdates.value;
    if (!mounted || update == null || update.bookId != widget.book.id) {
      return;
    }
    unawaited(() async {
      final fresh = await widget.repository.getChapterMetas(
        widget.book.id,
        forceRefresh: true,
      );
      if (!mounted) return;
      if (ExtensionStore.tocExtendsSession(_metas, fresh) &&
          fresh.length != _metas.length) {
        setState(() => _metas = fresh);
      }
    }());
  }

  /// 当前章 notifier：条漫拼接滚动跨章时章节胶囊/控件随之
  /// 更新，不重建图片层。
  final _chapterNotifier = ValueNotifier<int>(0);
  int get _chapter => _chapterNotifier.value;
  set _chapter(int v) => _chapterNotifier.value = v;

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

  /// 菜单呼出时全屏拦截层的单击判定（原始指针）：拖动/
  /// 长按/双指都不透传到底层图片，短按空白才关菜单。
  int? _chromeBarrierPointer;
  Offset? _chromeBarrierDownPos;
  Duration? _chromeBarrierDownAt;
  bool _chromeBarrierMultiTouch = false;
  Timer? _chromeBarrierLongTimer;
  bool _chromeBarrierLongPress = false;

  /// 'scroll' 条漫 | 'page' 翻页
  String _mode = 'scroll';

  /// 与书籍阅读器同一份设置：亮度（reader_settings）与进度条
  /// 模式 页数/章节（reader_menu_prefs），两容器调一处处处生效。
  ReaderSettings _readerSettings = const ReaderSettings();
  ReaderMenuPrefs _menuPrefs = const ReaderMenuPrefs();
  final _seekDragValue = ValueNotifier<double?>(null);
  final _brightnessDragValue = ValueNotifier<double?>(null);
  bool? _brightnessChannelAvailable;
  static const _readerChannel = MethodChannel(readerNativeChannelName);

  final _scrollController = ScrollController();
  PageController? _pageController;

  /// 字节/解码图会话缓存（batch143）：退出漫画再重进，
  /// 已看页字节与 provider 身份常驻，直接出图不重读盘/
  /// 重解码；LRU 上限防整章常驻。手动刷新本章会清。
  static final Map<String, Future<Uint8List>> _bytesCache = {};
  static final Map<String, ImageProvider> _providerCache = {};
  static const _cacheCap = 48;

  /// 取图并发上限 2 + 按离当前页距离优先：旧逻辑 cacheExtent
  /// 预构建触发五六张图同时经 QuickJS fetch→base64 拼串→
  /// 解码，全部挤在滚动帧上抢主线程/光栅。排队后可见页
  /// 优先、远页等滚动间隙。
  int _fetchActive = 0;
  final List<
    ({
      int index,
      int chapter,
      int page,
      Completer<Uint8List> completer,
      ComicImage image,
    })
  >
  _fetchQueue = [];
  double _lastScrollPixels = -1;

  /// 文件头解析出的真实宽高比：占位预留高度、长图限解码宽。
  static final Map<String, double> _aspectCache = {};
  double? _typicalAspectCache;
  final Set<String> _prefetched = {};
  Timer? _prefetchTimer;
  Timer? _neighborChapterTimer;
  int _prefetchGen = 0;

  /// 连翻目标页：动画未落页时连续点按在此基础上累进，
  /// 不等当前页加载/落定，想翻几页翻几页。
  int? _flipTarget;
  int? _tapPointer;

  /// 邻章预取（双向）：上一章末页/下一章首图先就绪，
  /// 哨兵页直接显示邻章边界图，落稳换章零等待不跳。
  final Map<int, List<ComicImage>> _neighborChapterImages = {};
  final Set<int> _neighborPrefetching = {};

  /// 条漫多章连续拼接：已加载章节段（章下标 -> 图片列表），
  /// 上下滑动直接滚进邻章图片，不整章切换、不回顶跳位。
  /// 锚点章是 CustomScrollView 的 center 段：往前拼上一章
  /// 时视口位置由锚点锁定，当前画面不动。
  final Map<int, List<ComicImage>> _stripChapters = {};
  final Set<int> _stripLoading = {};

  /// 邻章段取图失败原因（章下标 -> 错误）：旧逻辑失败静默，
  /// 章尾只剩一条死提示、滑到尽头再也滑不动，用户无从
  /// 重试。现章尾提示条据此显示失败并可点按重试。
  final Map<int, String> _stripErrors = {};

  /// 衔接提示条局部刷新计数：加载状态变化只重建提示条，
  /// 不整页 setState 重建图片层（滚动帧上抢帧）。
  final _stripBoundaryRevision = ValueNotifier<int>(0);
  int? _stripAnchorChapter;
  bool _chapterTransitioning = false;
  Offset? _tapDownPos;
  Duration? _tapDownAt;
  final Map<String, GlobalKey> _pageKeys = {};
  Timer? _saveTimer;
  bool _restoringScroll = false;

  /// 当前页内滚动比例 0..1（存 progress.charOffset 千分比，
  /// 退出重进恢复到页内位置，不只页顶）。
  double _scrollFraction = 0;
  bool _chapterLoadedOnce = false;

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

  /// 菜单呼出时的全屏拦截层（在菜单控件之下、图片之上）：
  /// opaque 命中后底层 ListView/PageView 与图片的捏合/长按
  /// 识别器都收不到指针，菜单开着不能滑动/翻页/缩放图片；
  /// 只有单指短按空白（位移/时长过滤同翻页单击）才关菜单，
  /// 拖动、长按、双指捏合既不控制图片也不误关菜单。
  /// 菜单收起后外层 IgnorePointer 关闭本层，滑动立即恢复。
  Widget _chromeBarrier() {
    return Positioned.fill(
      child: Semantics(
        button: true,
        label: '关闭菜单',
        onTap: _toggleChrome,
        child: Listener(
          key: const ValueKey('comic-chrome-barrier'),
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            if (_chromeBarrierPointer != null) {
              _chromeBarrierMultiTouch = true;
              return;
            }
            _chromeBarrierPointer = event.pointer;
            _chromeBarrierDownPos = event.position;
            _chromeBarrierDownAt = event.timeStamp;
            _chromeBarrierMultiTouch = false;
            _chromeBarrierLongPress = false;
            _chromeBarrierLongTimer?.cancel();
            _chromeBarrierLongTimer = Timer(
              const Duration(milliseconds: 400),
              () => _chromeBarrierLongPress = true,
            );
          },
          onPointerUp: (event) {
            if (event.pointer != _chromeBarrierPointer) return;
            final down = _chromeBarrierDownPos;
            final at = _chromeBarrierDownAt;
            final multiTouch = _chromeBarrierMultiTouch;
            final longPress = _chromeBarrierLongPress;
            _chromeBarrierLongTimer?.cancel();
            _chromeBarrierPointer = null;
            _chromeBarrierDownPos = null;
            _chromeBarrierDownAt = null;
            _chromeBarrierMultiTouch = false;
            if (multiTouch || longPress || down == null || at == null) {
              return;
            }
            if ((event.position - down).distance > 14) return;
            if ((event.timeStamp - at).inMilliseconds > 400) return;
            if (_chrome) _toggleChrome();
          },
          onPointerCancel: (event) {
            if (event.pointer == _chromeBarrierPointer) {
              _chromeBarrierLongTimer?.cancel();
              _chromeBarrierPointer = null;
              _chromeBarrierDownPos = null;
              _chromeBarrierDownAt = null;
              _chromeBarrierMultiTouch = false;
            }
          },
          child: const SizedBox.expand(),
        ),
      ),
    );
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
    // 漫画容器内图片缓存放宽到 192MiB，退出恢复进入前值
    // （引用计数见 ComicImageCacheBoost，batch114）。
    ComicImageCacheBoost.acquire();
    _imageCacheBoostHeld = true;
    // 章节预缓存/图片缓存上限（其它设置）冷启动补读。
    unawaited(
      loadPlayerSettings(widget.repository).catchError((_) {
        return playerSettingsCache.value;
      }),
    );
    _scrollController.addListener(_onScroll);
    _motionNotifier.addListener(() {
      if (!_motionNotifier.value) _pumpFetchQueue();
    });
    _applySystemBars();
    WidgetsBinding.instance.addObserver(this);
    _statsBanker.bind(widget.repository, widget.book.id);
    _statsBanker.setCounting(true);
    if (widget.book.format == 'extension') {
      _tocStore.tocUpdates.addListener(_onTocUpdated);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // batch142: first-chapter fetch/decode waits for entrance.
      await waitForRouteTransition(context);
      if (mounted) unawaited(_init());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      if (state != AppLifecycleState.inactive) _backgrounded = true;
      // 切屏立即落盘章+页+页内位置，不等 600ms 防抖
      // （进程被杀时防抖未触发会回退到旧位置/从头）。
      _saveTimer?.cancel();
      _saveProgress();
      _statsBanker.setCounting(false);
    } else if (state == AppLifecycleState.resumed) {
      _statsBanker.setCounting(true);
      // batch211: transient inactive return — bars/brightness
      // were never taken away; re-pushing them only flashes.
      if (!_backgrounded) return;
      _backgrounded = false;
      // 回前台重申系统栏与亮度（系统可能已恢复默认）。
      _applySystemBars();
      _pushBrightness();
    }
  }

  @override
  void dispose() {
    _statsBanker.dispose();
    _tocStore.tocUpdates.removeListener(_onTocUpdated);
    if (_imageCacheBoostHeld) {
      _imageCacheBoostHeld = false;
      ComicImageCacheBoost.release();
    }
    WidgetsBinding.instance.removeObserver(this);
    _saveTimer?.cancel();
    _prefetchTimer?.cancel();
    _neighborChapterTimer?.cancel();
    _pageNotifier.dispose();
    _chapterNotifier.dispose();
    _chromeNotifier.dispose();
    _overlayNotifier.dispose();
    _motionNotifier.dispose();
    _chromeMountedNotifier.dispose();
    _chromeUnmountTimer?.cancel();
    _chromeBarrierLongTimer?.cancel();
    _seekDragValue.dispose();
    _brightnessDragValue.dispose();
    _stripBoundaryRevision.dispose();
    // 离开漫画容器把亮度交还系统（与书籍阅读器一致）。
    // 直接发不带超时计时器，dispose 后不留 pending timer。
    unawaited(
      _readerChannel
          .invokeMethod<void>('setBrightness', {'value': -1.0})
          .catchError((Object _) {}),
    );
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
    // 五路查库并行（batch143）：旧串行 await 每多一轮就晚
    // 一帧出图；touchBook 不挡打开。
    final modeFuture = widget.repository.getSetting(
      ComicReaderScreen.modeSettingKey,
    );
    final settingsFuture = widget.repository.getSetting('reader_settings');
    final menuFuture = widget.repository.getSetting(readerMenuPrefsKey);
    final metasFuture = widget.repository.getChapterMetas(widget.book.id);
    final progressFuture = widget.repository.getProgress(widget.book.id);
    final mode = await modeFuture;
    if (mode == 'page' || mode == 'scroll') _mode = mode!;
    _readerSettings = ReaderSettings.decode(await settingsFuture);
    _menuPrefs = ReaderMenuPrefs.decode(await menuFuture);
    _pushBrightness();
    _metas = await metasFuture;
    final progress = await progressFuture;
    var chapter = widget.initialChapter ?? progress?.chapterIndex ?? 0;
    while (chapter < _metas.length && _metas[chapter].kind == 'volume') {
      chapter++;
    }
    if (chapter >= _metas.length) chapter = _metas.length - 1;
    if (chapter < 0) chapter = 0;
    final page =
        widget.initialPage ??
        (widget.initialChapter == null ? progress?.blockIndex ?? 0 : 0);
    _scrollFraction =
        ((widget.initialOffset ??
                    (widget.initialChapter == null
                        ? progress?.charOffset ?? 0
                        : 0)) /
                1000)
            .clamp(0.0, 1.0);
    unawaited(widget.repository.touchBook(widget.book.id));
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
    // 旧章图片列表留作新章的邻章预取：刚翻过来的方向
    // 立刻能无缝翻回去，不用重新拉列表/末页图。
    if (_images.isNotEmpty && chapter != _chapter) {
      _neighborChapterImages[_chapter] = _images;
    }
    final keepNeighbors = <int>{
      if (_adjacentChapterFrom(chapter, -1) != null)
        _adjacentChapterFrom(chapter, -1)!,
      if (_adjacentChapterFrom(chapter, 1) != null)
        _adjacentChapterFrom(chapter, 1)!,
    };
    _neighborChapterImages.removeWhere((k, _) => !keepNeighbors.contains(k));
    // 预取就绪时直接换章不亮加载页（无缝衔接）。
    final seamless = prefetchedImages != null || widget.debugImages != null;
    if (_chapterLoadedOnce && chapter != _chapter) {
      // page=-1 是回上一章落末页：条漫落末页底部。
      _scrollFraction = page < 0 ? 1 : 0;
    }
    _chapterLoadedOnce = true;
    // 显式落章重置条漫拼接窗口（新章为锚点）；同章刷新
    // 保留已拼邻章，只换本章段。
    if (chapter != _chapter || _stripAnchorChapter == null) {
      _resetStrip(chapter);
    }
    setState(() {
      _chapter = chapter;
      _page = page < 0 ? 0 : page;
      _loading = !seamless;
      _error = null;
      if (!seamless) _images = const [];
    });
    try {
      List<ComicImage> images;
      if (prefetchedImages != null) {
        images = prefetchedImages;
      } else if (widget.debugChapterLoader != null) {
        images = await widget.debugChapterLoader!(chapter);
      } else if (widget.debugImages != null) {
        images = widget.debugImages!;
      } else {
        final row = await widget.repository.getChapter(widget.book.id, chapter);
        final cached = (refresh && widget.book.format == 'extension')
            ? null
            : _decodeCached(row?.blocksJson ?? '');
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
          await widget.repository
              .storeExtensionChapterCache(
                widget.book.id,
                chapter,
                'comic:${jsonEncode([for (final i in images) i.toJson()])}',
                images.length,
              )
              .catchError((Object _) {});
        }
      }
      if (!mounted) return;
      setState(() {
        _images = images;
        _stripChapters[chapter] = images;
        _page = page < 0
            ? (images.isEmpty ? 0 : images.length - 1)
            : page.clamp(0, images.isEmpty ? 0 : images.length - 1);
        _loading = false;
      });
      // 同帧落位（不等下一帧）：哨兵页显示的正是邻章首/末
      // 图，换章后同一张图在目标页，位置不跳。旧逻辑换
      // controller 后 postFrame 才 jump，中间一帧停在旧
      // 位置/错误页，就是衔接「跳一下」。
      _syncPageController();
      if (_mode == 'scroll' && _page == 0 && _scrollFraction == 0) {
        // 接下一章落章首：同帧回顶，不保留上一章的滚动
        // 偏移落到新章中段。
        if (_scrollController.hasClients &&
            _scrollController.position.pixels != 0) {
          _scrollController.jumpTo(0);
        }
        _lastScrollPixels = 0;
      }
      if (_mode == 'scroll' && (_page > 0 || _scrollFraction > 0)) {
        _restoringScroll = true;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _restoreScrollPosition(_page, _scrollFraction, 0),
        );
      }
      _applySystemBars();
      _saveProgress();
      // 条漫立即拼双向邻章段：滚到章界时邻章图片已在
      // 列表里连续滚动，不整章切换跳位。
      _ensureStripNeighbors();
      // 落页即预取邻页（取字节+预解码），翻过去时已就绪。
      _schedulePrefetch(_page, delay: const Duration(milliseconds: 60));
      // 邻章预取延后到阅读间隙：落章即拉邻章边界图与
      // 当前章出图/首滚抢带宽与解码。双向都预：下一章
      // 首三图、上一章末三图。
      _neighborChapterTimer?.cancel();
      _neighborChapterTimer = Timer(const Duration(seconds: 2), () {
        if (mounted && !_motionNotifier.value) {
          unawaited(_precacheChapters());
        }
      });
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
    final ctx = _pageKeys['$_chapter:$page']?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(ctx, alignment: 0);
    }
  }

  /// 恢复条漫位置：目标页未构建（cacheExtent 外）时旧逻辑
  /// ensureVisible 无 context 直接放弃、随即解除恢复标记，
  /// 滚动监听把页码打回 0 并保存覆盖——退出重进从头。
  /// 改估算高度先跳近、逐帧 ensureVisible 精确落位，落位
  /// 前不解除标记（_onScroll 不改页码不保存）。
  void _restoreScrollPosition(int page, double fraction, int attempt) {
    if (!mounted || _mode != 'scroll') {
      _restoringScroll = false;
      return;
    }
    final ctx = _pageKeys['$_chapter:$page']?.currentContext;
    final box = ctx?.findRenderObject() as RenderBox?;
    if (box != null && box.attached && _scrollController.hasClients) {
      Scrollable.ensureVisible(ctx!, alignment: 0);
      if (fraction > 0) {
        final pos = _scrollController.position;
        final target = (pos.pixels + box.size.height * fraction).clamp(
          pos.minScrollExtent,
          pos.maxScrollExtent,
        );
        _scrollController.jumpTo(target);
      }
      _lastScrollPixels = _scrollController.position.pixels;
      _restoringScroll = false;
      return;
    }
    if (attempt >= 12 || !_scrollController.hasClients) {
      _restoringScroll = false;
      return;
    }
    // 估算页高（屏宽/典型宽高比）跳到目标附近触发构建，
    // 下一帧再精确落位。
    final width = MediaQuery.sizeOf(context).width;
    // 拼接列表以锚点章首为偏移原点：目标页相对锚点的
    // 全局序号差估算落点（锚点前段为负偏移）。
    final anchor = _stripAnchorChapter ?? _chapter;
    final relative =
        _stripGlobalIndex(_chapter, page) - _stripGlobalIndex(anchor, 0);
    final estimated = relative * width / _typicalAspect;
    final pos = _scrollController.position;
    _scrollController.jumpTo(
      estimated.clamp(pos.minScrollExtent, pos.maxScrollExtent),
    );
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _restoreScrollPosition(page, fraction, attempt + 1),
    );
  }

  void _onScroll() {
    if (_mode != 'scroll' || _restoringScroll || _images.isEmpty) return;
    // 每帧通知都扫页码是纯浪费：位移不足 2px 直接跳过
    // （慢滚靠累积位移触发，不丢页码更新）。
    final pixels = _scrollController.position.pixels;
    if ((pixels - _lastScrollPixels).abs() < 2) return;
    _lastScrollPixels = pixels;
    // 以视口顶部最近的条目为当前页，条目跨章连续：滚过
    // 章界当前章/页自然切换，图片列表本身不换、不跳位。
    // 只扫当前条目附近窗口（cacheExtent 外未构建即停）。
    final entries = _stripEntries;
    if (entries.isEmpty) return;
    final currentGlobal = _stripGlobalIndex(
      _chapter,
      _page,
    ).clamp(0, entries.length - 1);
    var current = currentGlobal;
    final start = (currentGlobal - 3).clamp(0, entries.length - 1);
    for (var i = start; i < entries.length; i++) {
      final entry = entries[i];
      final box =
          _pageKeys['${entry.chapter}:${entry.page}']?.currentContext
                  ?.findRenderObject()
              as RenderBox?;
      if (box == null || !box.attached) {
        if (i > currentGlobal + 4) break;
        continue;
      }
      final top = box.localToGlobal(Offset.zero).dy;
      if (top <= 120) {
        current = i;
      } else if (i > current) {
        break;
      }
    }
    final entry = entries[current];
    final currentBox =
        _pageKeys['${entry.chapter}:${entry.page}']?.currentContext
                ?.findRenderObject()
            as RenderBox?;
    if (currentBox != null &&
        currentBox.attached &&
        currentBox.size.height > 0) {
      final top = currentBox.localToGlobal(Offset.zero).dy;
      _scrollFraction = (-top / currentBox.size.height).clamp(0.0, 1.0);
    }
    if (entry.chapter != _chapter) {
      // 跨章：只更新当前章口径（胶囊/进度/控件），列表
      // 不重建换章；新章的下一邻章提前拼入。
      _chapter = entry.chapter;
      _images = _stripChapters[entry.chapter] ?? _images;
      _typicalAspectCache = null;
      _ensureStripNeighbors();
    }
    if (current != currentGlobal) {
      _page = entry.page;
      _schedulePrefetch(entry.page, delay: const Duration(milliseconds: 300));
    }
    _scheduleSave();
    // 边界兜底：以已拼窗口的最后一章/第一章为准找再邻
    // 章（旧逻辑按当前章找：当前章检测滞后或邻章已拼上
    // 时目标恒为已拼章，滚到尽头也不会再拉下一章，章尾
    // 提示条成了死胡同滑不动）。接近边缘就提前拼再下一
    // 章，跨章前备好、连续滚动不等待；失败的段不在此
    // 自动重拉（防滚动中反复打源站），章尾点按重试。
    final pos = _scrollController.position;
    if (_stripChapters.isNotEmpty) {
      final loaded = _stripChapters.keys.toList()..sort();
      final nextChapter = _adjacentChapterFrom(loaded.last, 1);
      if (nextChapter != null &&
          !_stripChapters.containsKey(nextChapter) &&
          !_stripErrors.containsKey(nextChapter) &&
          pos.pixels >= pos.maxScrollExtent - 600) {
        unawaited(_ensureStripSegment(nextChapter));
      }
      final prevChapter = _adjacentChapterFrom(loaded.first, -1);
      if (prevChapter != null &&
          !_stripChapters.containsKey(prevChapter) &&
          !_stripErrors.containsKey(prevChapter) &&
          pos.pixels <= pos.minScrollExtent + 600) {
        unawaited(_ensureStripSegment(prevChapter));
      }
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
    if (fraction >= 0.999 && !_finishedClaimed) {
      _finishedClaimed = true;
      claimFinishedWork(widget.repository, 'comic', widget.book.id);
    }
    unawaited(
      widget.repository
          .saveProgress(
            bookId: widget.book.id,
            chapterIndex: _chapter,
            blockIndex: _page,
            charOffset: (_scrollFraction * 1000).round(),
            percent: fraction,
            finished: fraction >= 0.999,
          )
          .catchError((Object _) {}),
    );
  }

  void _recordAspect(String url, Uint8List bytes) {
    if (_aspectCache.containsKey(url)) return;
    final aspect = comicImageAspectFromBytes(bytes);
    if (aspect != null) {
      _aspectCache[url] = aspect;
      // 静态缓存封顶防长期增长（batch181）。
      while (_aspectCache.length > 512) {
        _aspectCache.remove(_aspectCache.keys.first);
      }
      _typicalAspectCache = null;
    }
  }

  /// 本章已取图宽高比中位数作占位默认：条漫同章图比例
  /// 高度一致，旧固定 0.72 与长条图（常 0.2~0.4）差数倍，
  /// 图片到手高度跳变、滚动位置被反复修正是不丝滑主因。
  double get _typicalAspect {
    // 缓存中位数：旧逻辑每图 build 都全章收集+排序，
    // 滚动构建帧上 O(n log n) 纯浪费。
    final cached = _typicalAspectCache;
    if (cached != null) return cached;
    final values = [
      for (final image in _images)
        if (_aspectCache[image.url] != null) _aspectCache[image.url]!,
    ]..sort();
    final value = values.isEmpty ? 0.72 : values[values.length ~/ 2];
    _typicalAspectCache = value;
    return value;
  }

  Future<Uint8List> _bytesFor(
    ComicImage image, {
    int index = 0,
    int? chapter,
    int? page,
  }) {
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
    final completer = Completer<Uint8List>();
    _bytesCache[image.url] = completer.future;
    while (_bytesCache.length > _cacheCap) {
      _bytesCache.remove(_bytesCache.keys.first);
    }
    _fetchQueue.add((
      index: index,
      chapter: chapter ?? _chapter,
      page: page ?? index,
      completer: completer,
      image: image,
    ));
    _pumpFetchQueue();
    return completer.future;
  }

  void _pumpFetchQueue() {
    // 条漫队列 index 是拼接全局序号，翻页是章内页码。
    final currentIndex = _mode == 'scroll'
        ? _stripGlobalIndex(_chapter, _page)
        : _page;
    while (_fetchActive < 2 && _fetchQueue.isNotEmpty) {
      // 离当前页最近的先取：快速甩动后可见页不被远页堵住。
      var best = 0;
      for (var i = 1; i < _fetchQueue.length; i++) {
        if ((_fetchQueue[i].index - currentIndex).abs() <
            (_fetchQueue[best].index - currentIndex).abs()) {
          best = i;
        }
      }
      // 滚动运动中只取可见窗口（全局 -2..+4，含邻章边界
      // 页）：cacheExtent 预构建的远页取图/解码与滚动光栅
      // 抢帧，停稳再续（ScrollEnd 时 _pumpFetchQueue 恢复）。
      if (_motionNotifier.value &&
          _mode == 'scroll' &&
          (_fetchQueue[best].index < currentIndex - 2 ||
              _fetchQueue[best].index > currentIndex + 4)) {
        return;
      }
      final job = _fetchQueue.removeAt(best);
      _fetchActive++;
      () async {
        try {
          final store = _store;
          if (store == null) throw StateError('扩展引擎未就绪');
          final bytes = await store.fetchComicImageByBook(
            widget.book.id,
            job.image,
            chapter: job.chapter,
            page: job.page,
          );
          _recordAspect(job.image.url, bytes);
          if (!job.completer.isCompleted) job.completer.complete(bytes);
        } catch (e, stack) {
          _bytesCache.remove(job.image.url);
          if (!job.completer.isCompleted) {
            job.completer.completeError(e, stack);
          }
        } finally {
          _fetchActive--;
          _pumpFetchQueue();
        }
      }();
    }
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
      // 解码高 ≤6144 且总像素 ≤6MP：超长条原图位图可达
      // 25MB+，纹理上传与图层光栅是滚动掉帧大头；压到
      // 6MP 后屏宽显示仍清晰（捏合放大略糊，预览看原图）。
      var capped = (6144 * aspect).floor();
      final byPixels = (6000000 * aspect).floor();
      // w*h = w^2/aspect ≤ 6MP → w ≤ sqrt(6MP*aspect)。
      final pixelWidth = _sqrtInt(byPixels);
      if (pixelWidth > 0 && pixelWidth < capped) capped = pixelWidth;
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
    // 只丢 provider 身份、不 evict 位图：evict 会把仍在
    // 显示/邻页的图踢出 imageCache，滚回去重解码掉帧；
    // 位图淘汰交给 imageCache 自己的字节 LRU。
    while (_providerCache.length > _cacheCap) {
      _providerCache.remove(_providerCache.keys.first);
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
      // 滚动/翻页运动中不预解码：解码与光栅抢帧正是
      // 滑动中一顿一顿的来源。等停稳再预取。
      if (_motionNotifier.value) {
        _schedulePrefetch(center, delay: const Duration(milliseconds: 300));
        return;
      }
      // 邻页预解码是容器内部手感优化（固定前后各 1 页），
      // 与用户「向前/向后预缓存」无关——那按目录章节算，
      // 见 _precacheChapters。逐页串行、向前优先。
      const offsets = <int>[1, -1];
      for (final off in offsets) {
        if (!mounted || gen != _prefetchGen) return;
        // 预缓存途中开始滚动立即停（batch181）：解码不与
        // 滚动光栅抢帧，停稳后由落页调度续预取。预缓存
        // 章节预缓存调大时尤其重要。
        if (_motionNotifier.value) return;
        // 条漫预取跨章：以拼接全局序号取邻条目，章界后
        // 的首图提前就绪，滚过去不转圈。
        final ComicImage image;
        final int queueIndex;
        final int? chapterIndex;
        final int pageIndex;
        if (_mode == 'scroll') {
          final entries = _stripEntries;
          final global = _stripGlobalIndex(_chapter, center) + off;
          if (global < 0 || global >= entries.length) continue;
          final entry = entries[global];
          image = entry.image;
          queueIndex = global;
          chapterIndex = entry.chapter;
          pageIndex = entry.page;
        } else {
          final i = center + off;
          if (i < 0 || i >= _images.length) continue;
          image = _images[i];
          queueIndex = i;
          chapterIndex = null;
          pageIndex = i;
        }
        if (!_prefetched.add(image.url)) continue;
        try {
          final bytes = await _bytesFor(
            image,
            index: queueIndex,
            chapter: chapterIndex,
            page: pageIndex,
          );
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

  int? _adjacentChapter(int delta) => _adjacentChapterFrom(_chapter, delta);

  int? _adjacentChapterFrom(int chapter, int delta) {
    var i = chapter + delta;
    while (i >= 0 && i < _metas.length) {
      if (_metas[i].kind != 'volume') return i;
      i += delta;
    }
    return null;
  }

  /// 条漫拼接的扁平条目（章序 -> 页序），滚动扫描/取图
  /// 队列距离/预取跨章都以它为准。
  List<({int chapter, int page, ComicImage image})> get _stripEntries => [
    for (final chapter in _stripChapters.keys.toList()..sort())
      for (var page = 0; page < _stripChapters[chapter]!.length; page++)
        (chapter: chapter, page: page, image: _stripChapters[chapter]![page]),
  ];

  int _stripGlobalIndex(int chapter, int page) {
    var index = page;
    for (final entry in _stripChapters.entries) {
      if (entry.key < chapter) index += entry.value.length;
    }
    return index;
  }

  GlobalKey _pageKey(int chapter, int page) =>
      _pageKeys.putIfAbsent('$chapter:$page', () => GlobalKey());

  /// 取一章图片列表（缓存 -> 扩展），条漫拼接邻章与邻章
  /// 预取共用；列表落库不阻塞出图。
  Future<List<ComicImage>> _loadChapterImages(int chapter) async {
    final neighbor = _neighborChapterImages[chapter];
    if (neighbor != null && neighbor.isNotEmpty) return neighbor;
    if (widget.debugChapterLoader != null) {
      return widget.debugChapterLoader!(chapter);
    }
    if (widget.debugImages != null) return widget.debugImages!;
    final row = await widget.repository.getChapter(widget.book.id, chapter);
    final cached = _decodeCached(row?.blocksJson ?? '');
    if (cached != null && cached.isNotEmpty) return cached;
    final store = _store;
    final locator = chapter >= 0 && chapter < _metas.length
        ? _metas[chapter].locator
        : null;
    if (store == null || locator == null) {
      throw StateError('扩展引擎未就绪，无法打开漫画');
    }
    final images = await store.fetchChapterImages(widget.book.id, locator);
    await widget.repository
        .storeExtensionChapterCache(
          widget.book.id,
          chapter,
          'comic:${jsonEncode([for (final i in images) i.toJson()])}',
          images.length,
        )
        .catchError((Object _) {});
    return images;
  }

  /// 把邻章图片段拼进条漫列表：往后拼不影响位置，往前拼
  /// 由 center 锚点锁定视口，当前画面不跳。失败不再静默：
  /// 错误记入 _stripErrors，章尾/章首提示条显示失败原因
  /// 并可点按重试（旧逻辑静默吞错，滑到章尾只剩死提示
  /// 再也滑不动）。重试时先清错误再拉。
  Future<void> _ensureStripSegment(int chapter) async {
    if (_stripChapters.containsKey(chapter) || !_stripLoading.add(chapter)) {
      return;
    }
    _stripErrors.remove(chapter);
    _refreshStripBoundary();
    try {
      final images = await _loadChapterImages(chapter);
      if (!mounted) return;
      if (images.isEmpty) {
        throw StateError('本章没有图片');
      }
      _neighborChapterImages[chapter] = images;
      setState(() {
        _stripChapters[chapter] = images;
        _stripErrors.remove(chapter);
        if (chapter == _chapter) _images = images;
      });
    } catch (e) {
      if (!mounted) return;
      _stripErrors[chapter] = '$e';
    } finally {
      _stripLoading.remove(chapter);
      _refreshStripBoundary();
    }
  }

  /// 刷新章尾/章首提示条的加载状态（局部通知，不重建
  /// 图片层）。滚动监听可能在帧内触发，通知推迟到帧后。
  void _refreshStripBoundary() {
    if (!mounted || _mode != 'scroll') return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _mode == 'scroll') _stripBoundaryRevision.value++;
      });
    } else {
      _stripBoundaryRevision.value++;
    }
  }

  /// 当前章双向邻章都拼上：滚到章界时邻章图片已在列表里，
  /// 连续滚动无缝跨章，不等加载、不整章切换。
  void _ensureStripNeighbors() {
    if (_mode != 'scroll') return;
    // 按章节预缓存设置：向前/向后为 0 时不提前拼邻章，
    // 滚到章界提示条再点按加载（_ensureStripSegment）。
    final settings = playerSettingsCache.value;
    for (final delta in const [-1, 1]) {
      if (delta > 0 && settings.forwardPrecache == 0) continue;
      if (delta < 0 && settings.backwardPrecache == 0) continue;
      final target = _adjacentChapter(delta);
      if (target != null) unawaited(_ensureStripSegment(target));
    }
  }

  /// 按目录章节预缓存（batch182）：向前/向后各 N 章，
  /// 逐章串行取图片列表落章节缓存；最近邻章另预边界图
  /// （_prefetchNeighborChapter）。失败静默，打开时再拉。
  Future<void> _precacheChapters() async {
    final forChapter = _chapter;
    final indices = precacheChapterIndices(
      isVolume: [for (final m in _metas) m.isVolume],
      current: forChapter,
      settings: playerSettingsCache.value,
    );
    for (final index in indices) {
      if (!mounted || _chapter != forChapter || _motionNotifier.value) {
        return;
      }
      final delta = index > forChapter ? 1 : -1;
      if (_adjacentChapter(delta) == index) {
        await _prefetchNeighborChapter(delta);
      } else if (!_neighborChapterImages.containsKey(index)) {
        try {
          _neighborChapterImages[index] = await _loadChapterImages(index);
        } catch (_) {}
      }
    }
  }

  /// 显式跳章/刷新/切模式时重置拼接窗口：新章作锚点，
  /// 邻章随后重新拼入。
  void _resetStrip(int chapter, [List<ComicImage>? images]) {
    _stripAnchorChapter = chapter;
    _stripChapters.clear();
    _stripErrors.clear();
    if (images != null && images.isNotEmpty) {
      _stripChapters[chapter] = images;
    }
  }

  /// 翻页模式 PageView 下标偏移：有上一章时第 0 页是
  /// 上一章末页哨兵，逻辑页码 = 下标 - 偏移。
  int get _pageViewOffset => _adjacentChapter(-1) != null ? 1 : 0;

  /// 同帧把 PageView 落到当前逻辑页：已挂载直接 jump
  /// （与换章 setState 同一帧构建，哨兵图与目标页同图
  /// 不跳）；未挂载新建 controller 以目标页为初始页。
  void _syncPageController() {
    final target = _page + _pageViewOffset;
    final c = _pageController;
    if (c != null && c.hasClients) {
      if (c.page?.round() != target) c.jumpToPage(target);
    } else {
      c?.dispose();
      _pageController = PageController(initialPage: target);
    }
  }

  /// 点按翻页：以连翻目标为基准累进，未加载页照样翻过去
  /// 显示加载占位，不卡手等加载；到章首/尾再进上下章。
  void _flip(int delta) {
    if (_chapterTransitioning) return;
    final base = _flipTarget ?? _page;
    final target = base + delta;
    // target == -1 上一章末页哨兵 / == length 下一章首图
    // 哨兵：滑过去显示邻章边界图，落稳自动衔接。
    if (target < -1 || target > _images.length) return;
    if ((target == -1 && _adjacentChapter(-1) == null) ||
        (target == _images.length && _adjacentChapter(1) == null)) {
      _flipTarget = null;
      unawaited(_goChapter(delta)); // 只提示首/末章
      return;
    }
    _flipTarget = target;
    _pageController?.animateToPage(
      target + _pageViewOffset,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
    _schedulePrefetch(
      target.clamp(0, _images.length - 1),
      delay: const Duration(milliseconds: 280),
    );
  }

  Future<void> _goChapter(int delta) async {
    if (_chapterTransitioning) return;
    final target = _adjacentChapter(delta);
    if (target == null) {
      showMoliSnackBar(context, delta > 0 ? '已经是最后一章' : '已经是第一章');
      return;
    }
    _chapterTransitioning = true;
    try {
      // 回上一章落末页（page=-1），进下一章落首图；
      // 双向都用预取列表无缝换章。
      await _loadChapter(
        target,
        page: delta < 0 ? -1 : 0,
        prefetchedImages: _neighborChapterImages[target],
      );
    } finally {
      _chapterTransitioning = false;
    }
  }

  /// 预取邻章图片列表与边界三图（字节+预解码）：下一章
  /// 首三图、上一章末三图（末页优先）。哨兵页直接显示
  /// 边界图，翻过去落稳换章零等待。失败静默，衔接时再拉。
  Future<void> _prefetchNeighborChapter(int delta) async {
    final target = _adjacentChapter(delta);
    if (target == null ||
        _neighborChapterImages.containsKey(target) ||
        !_neighborPrefetching.add(target)) {
      return;
    }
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
          await widget.repository
              .storeExtensionChapterCache(
                widget.book.id,
                target,
                'comic:${jsonEncode([for (final i in images) i.toJson()])}',
                images.length,
              )
              .catchError((Object _) {});
        }
      }
      if (!mounted) return;
      // 期间已换章且 target 不再是邻章：不留过期预取。
      if (_adjacentChapter(1) != target && _adjacentChapter(-1) != target) {
        return;
      }
      _neighborChapterImages[target] = images;
      // 哨兵页可能已构建成转圈衔接页：刷新成边界图。
      if (_mode == 'page' && mounted) setState(() {});
      final boundaryPages = delta > 0
          ? [for (var n = 0; n < images.length && n < 3; n++) n]
          : [
              for (
                var n = images.length - 1;
                n >= 0 && n >= images.length - 3;
                n--
              )
                n,
            ];
      for (final n in boundaryPages) {
        final image = images[n];
        if (!mounted) return;
        try {
          final bytes = await _bytesFor(
            image,
            index: delta > 0 ? _images.length + n : n - images.length,
            chapter: target,
            page: n,
          );
          if (!mounted) return;
          await precacheImage(
            _providerFor(image, bytes),
            context,
            onError: (_, _) {},
          );
        } catch (_) {}
      }
    } catch (_) {
      // 失败静默：衔接时走正常加载。
    } finally {
      _neighborPrefetching.remove(target);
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
      _pageController = PageController(initialPage: _page + _pageViewOffset);
    } else {
      // 切回条漫以当前章为锚点重建拼接窗口并拼邻章，
      // 落回当前页（页内比例一并恢复）。
      _resetStrip(_chapter, _images);
      _ensureStripNeighbors();
      if (_page > 0 || _scrollFraction > 0) {
        _restoringScroll = true;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _restoreScrollPosition(_page, _scrollFraction, 0),
        );
      }
    }
  }

  Future<bool> _invokeReaderChannel(
    String method,
    Map<String, Object?> arguments,
  ) async {
    try {
      await _readerChannel
          .invokeMethod<void>(method, arguments)
          .timeout(const Duration(milliseconds: 250));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 亮度与书籍阅读器同一通道同一设置：手动 0..1、自动 -1
  /// 跟随系统；通道不可用时黑罩兜底（见 build）。
  void _pushBrightness({double? manualValue}) {
    final manual =
        manualValue != null ||
        _readerSettings.brightnessMode == ReaderBrightnessMode.manual;
    final value = manual
        ? (manualValue ?? _readerSettings.brightnessValue)
        : -1.0;
    unawaited(() async {
      final ok = await _invokeReaderChannel('setBrightness', {'value': value});
      if (mounted && _brightnessChannelAvailable != ok) {
        setState(() => _brightnessChannelAvailable = ok);
      }
    }());
  }

  void _applyBrightness(ReaderSettings next, {bool persist = true}) {
    setState(() => _readerSettings = next);
    _pushBrightness();
    if (persist) {
      unawaited(widget.repository.setSetting('reader_settings', next.encode()));
    }
  }

  void _onBrightnessDrag(double value) {
    _brightnessDragValue.value = value;
    _pushBrightness(manualValue: value);
  }

  void _onBrightnessDragEnd(double value) {
    _brightnessDragValue.value = null;
    _applyBrightness(
      _readerSettings.copyWith(
        brightnessMode: ReaderBrightnessMode.manual,
        brightnessValue: value,
      ),
    );
  }

  void _toggleBrightnessMode() {
    _applyBrightness(
      _readerSettings.copyWith(
        brightnessMode:
            _readerSettings.brightnessMode == ReaderBrightnessMode.manual
            ? ReaderBrightnessMode.system
            : ReaderBrightnessMode.manual,
      ),
    );
  }

  void _updateMenuPrefs(ReaderMenuPrefs prefs) {
    setState(() => _menuPrefs = prefs);
    unawaited(widget.repository.setSetting(readerMenuPrefsKey, prefs.encode()));
  }

  /// 非卷章节在 _metas 中的下标（章节进度条映射用）。
  List<int> get _chapterIndices => [
    for (var i = 0; i < _metas.length; i++)
      if (_metas[i].kind != 'volume') i,
  ];

  void _seekToPage(int target) {
    if (_images.isEmpty) return;
    final page = target.clamp(0, _images.length - 1);
    _page = page;
    _flipTarget = null;
    if (_mode == 'page') {
      _pageController?.jumpToPage(page + _pageViewOffset);
    } else if (_scrollController.hasClients) {
      // 远页未构建时先按比例跳近，再 ensureVisible 精确落位。
      // 跳转期间抑制滚动监听：跳到末页会被误判滚到底自动
      // 接下一章，页码也会被位置扫描覆盖。
      _restoringScroll = true;
      final pos = _scrollController.position;
      // 拼接列表偏移原点在锚点章首：按相对全局序号估算。
      final anchor = _stripAnchorChapter ?? _chapter;
      final relative =
          _stripGlobalIndex(_chapter, page) - _stripGlobalIndex(anchor, 0);
      final estimated =
          relative * MediaQuery.sizeOf(context).width / _typicalAspect;
      _scrollController.jumpTo(
        estimated.clamp(pos.minScrollExtent, pos.maxScrollExtent),
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _scrollToPage(page);
        _page = page;
        // 等落位帧过后再恢复监听与自动接章。
        Future<void>.delayed(const Duration(milliseconds: 120), () {
          if (mounted) _restoringScroll = false;
        });
      });
    }
    _scheduleSave();
    _schedulePrefetch(page, delay: const Duration(milliseconds: 200));
  }

  int? _urlChapter;
  Future<String?>? _urlFuture;

  /// 本章原文地址，永不空白：章节有 http(s) 网址（locator /
  /// extra.url / 章节 id 本身）显网址；API 型扩展章节只是 id
  /// 时显来源地址——扩展 homepage/baseUrl + 章节标识（extra
  /// 里的接口地址优先）；连来源域名都没有时显扩展名/标识 +
  /// 章节标识。胶囊与复制共用这一份。
  Future<String?> _resolveChapterUrl() async {
    final locator = _meta?.locator;
    if (locator != null && locator.startsWith('http')) return locator;
    String? chapterId = (locator != null && locator.isNotEmpty)
        ? locator
        : null;
    String? extensionId;
    String? base;
    try {
      final raw = await widget.repository.getSetting(
        'ext_book:${widget.book.id}',
      );
      if (raw != null) {
        final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
        extensionId = meta['extensionId']?.toString();
        for (final key in ['homepage', 'baseUrl', 'url']) {
          final v = meta[key]?.toString();
          if (v != null && v.startsWith('http')) {
            base = v;
            break;
          }
        }
        final chapters = meta['chapters'] as List? ?? const [];
        // 按 locator 对齐章节（目录分批/卷行会让序号错位），
        // 对不上再按序号。
        Map? chapter;
        for (final c in chapters) {
          if (c is Map && chapterId != null && '${c['id']}' == chapterId) {
            chapter = c;
            break;
          }
        }
        if (chapter == null &&
            _chapter >= 0 &&
            _chapter < chapters.length &&
            chapters[_chapter] is Map) {
          chapter = chapters[_chapter] as Map;
        }
        if (chapter != null) {
          final extra = chapter['extra'];
          if (extra is Map) {
            for (final key in ['url', 'href', 'link', 'apiUrl', 'api']) {
              final v = extra[key]?.toString();
              if (v != null && v.startsWith('http')) return v;
            }
          }
          final id = '${chapter['id'] ?? ''}';
          if (id.startsWith('http')) return id;
          if (id.isNotEmpty && id != 'null') chapterId ??= id;
        }
        final item = meta['item'];
        if (item is Map) {
          final extra = item['extra'];
          if (extra is Map) {
            for (final key in ['url', 'href', 'link']) {
              final v = extra[key]?.toString();
              if (v != null && v.startsWith('http')) {
                base ??= v;
                break;
              }
            }
          }
          final itemId = '${item['id'] ?? ''}';
          if (itemId.startsWith('http')) base ??= itemId;
        }
      }
    } catch (_) {}
    // 来源域名：已装扩展 config 的 homepage/baseUrl（旧书
    // ext_book 元数据没存域名，靠这条兜底，不用重新导入）。
    String? extensionName;
    if (base == null || extensionId == null) {
      try {
        final exts = await _store?.list() ?? const [];
        for (final ext in exts) {
          if (extensionId != null && ext.config.id != extensionId) continue;
          if (extensionId == null &&
              !widget.book.id.startsWith('ext:${ext.config.id}:')) {
            continue;
          }
          extensionId ??= ext.config.id;
          extensionName = ext.config.name;
          final rawBase =
              ext.config.homepage ??
              (ext.config.raw['baseUrl'] ?? ext.config.raw['url'])?.toString();
          if (rawBase != null && rawBase.startsWith('http')) base ??= rawBase;
          break;
        }
      } catch (_) {}
    }
    final chapterLabel = chapterId ?? _meta?.title ?? '第 ${_chapter + 1} 章';
    if (base != null) {
      final trimmed = base.replaceAll(RegExp(r'/+$'), '');
      // API 型无声明地址：拼 homepage + 章节 id 作本章 API 地址。
      return '$trimmed/${chapterLabel.replaceAll(RegExp(r'^/+'), '')}';
    }
    final source = extensionName ?? extensionId;
    if (source != null && source.isNotEmpty) {
      return '$source · 章节 $chapterLabel';
    }
    return '${widget.book.title} · 章节 $chapterLabel';
  }

  Future<String?> _chapterUrlFuture() {
    if (_urlChapter != _chapter || _urlFuture == null) {
      _urlChapter = _chapter;
      _urlFuture = _resolveChapterUrl();
    }
    return _urlFuture!;
  }

  Future<void> _copyChapterUrl([String? knownUrl]) async {
    final url = knownUrl ?? await _chapterUrlFuture();
    if (!mounted) return;
    if (url == null || url.isEmpty) {
      showMoliSnackBar(context, '本章没有可复制的网址');
      return;
    }
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted) {
      showMoliSnackBar(
        context,
        url.startsWith('http') && !url.contains(' · 章节 ')
            ? '章节网址已复制'
            : '来源地址已复制',
      );
    }
  }

  /// 刷新本章图片：清内存+落盘缓存后重新拉取。
  Future<void> _refreshChapterImages() async {
    _bytesCache.clear();
    for (final p in _providerCache.values) {
      p.evict();
    }
    _providerCache.clear();
    _prefetched.clear();
    await _store?.clearComicImageCache(widget.book.id, chapter: _chapter);
    await _loadChapter(_chapter, page: _page, refresh: true);
  }

  /// 黑夜/白天切换（batch88）：同阅读器日夜逻辑与图标，
  /// 全局外观即时切换并持久化。
  void _toggleDayNight() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final next = isDark ? MoliAppearanceMode.light : MoliAppearanceMode.dark;
    MoliAppearance.mode.value = next;
    unawaited(
      widget.repository
          .setSetting(MoliAppearance.settingKey, next.id)
          .catchError((Object _) {
            if (mounted) showMoliSnackBar(context, '外观保存失败，重启后可能恢复');
          }),
    );
  }

  /// 换源（batch88）：跨漫画扩展搜同名同作者，迁移进度/
  /// 书签/划线后以新来源重开。本地漫画明确提示。
  Future<void> _openChangeSource() async {
    if (widget.book.format != 'extension' ||
        parseExtensionBookId(widget.book.id) == null) {
      showMoliSnackBar(context, '本地漫画不能换源');
      return;
    }
    ExtensionStore store;
    try {
      store = Provider.of<ExtensionStore>(context, listen: false);
    } catch (_) {
      store = ExtensionStore(widget.repository);
    }
    final result = await showChangeSourceSheet(
      context,
      store: store,
      repository: widget.repository,
      book: widget.book,
      currentChapterIndex: _chapter,
      currentChapterTitle: _meta?.title ?? '',
      type: 'comic',
    );
    if (result == null || !mounted) return;
    final newBook = await widget.repository.getBook(result.bookId);
    if (!mounted) return;
    if (newBook == null) {
      showMoliSnackBar(context, '换源后书籍记录不可用');
      return;
    }
    await Navigator.of(context).pushReplacement(
      MoliPageRoute<void>(
        builder: (_) => ComicReaderScreen(
          book: newBook,
          repository: widget.repository,
          initialChapter: result.chapterIndex,
        ),
      ),
    );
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

  /// 右上角竖三点「更多功能」：进入详情页 + 加入/取消书签
  /// （当前章+页，与目录书签页签同一份数据）；进度条模式/翻页方式在
  /// 底栏「设置」里，不重复。
  Future<void> _openMoreMenu() async {
    final bookmarks = await widget.repository.listBookmarks(widget.book.id);
    if (!mounted) return;
    final existing = bookmarks.where(
      (b) => b.chapterIndex == _chapter && b.blockIndex == _page,
    );
    final bookmarked = existing.isNotEmpty;
    final extCtx = await ExtensionStore(widget.repository)
        .extensionContextForBook(widget.book.id, chapterId: _meta?.locator);
    final extButtons = extCtx == null
        ? const <ExtensionButton>[]
        : await ExtensionStore(widget.repository)
              .buttonsFor(extCtx.ext, 'comic.menu');
    if (!mounted) return;
    await _withOverlay(
      () => showMoliSheet<void>(
        context: context,
        builder: (ctx) => MoliMenuSheet(
          title: '更多功能',
          items: [
            MoliMenuItem(
              key: const ValueKey('comic-open-detail'),
              icon: Icons.info_outline_rounded,
              label: '进入详情页',
              onTap: () {
                Navigator.pop(ctx);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    unawaited(
                      openBookDetailPage(
                        context,
                        book: widget.book,
                        repository: widget.repository,
                      ),
                    );
                  }
                });
              },
            ),
            for (final b in extButtons)
              MoliMenuItem(
                key: ValueKey('ext-button-comic.menu-${b.id}'),
                icon: Icons.extension_outlined,
                label: b.icon == null || b.icon!.isEmpty
                    ? b.label
                    : '${b.icon} ${b.label}',
                onTap: () {
                  Navigator.pop(ctx);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && extCtx != null) {
                      unawaited(
                        tapExtensionButton(
                          context,
                          store: ExtensionStore(widget.repository),
                          extension: extCtx.ext,
                          button: b,
                          item: extCtx.item,
                          chapter: extCtx.chapter,
                        ),
                      );
                    }
                  });
                },
              ),
            MoliMenuItem(
              key: const ValueKey('comic-add-bookmark'),
              icon: bookmarked
                  ? Icons.bookmark_remove_outlined
                  : Icons.bookmark_add_outlined,
              label: bookmarked ? '取消书签' : '加入书签',
              onTap: () {
                Navigator.pop(ctx);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    unawaited(
                      _toggleBookmark(bookmarked ? existing.first : null),
                    );
                  }
                });
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _toggleBookmark(Bookmark? existing) async {
    try {
      if (existing != null) {
        await widget.repository.deleteBookmark(existing.id);
        if (mounted) showMoliSnackBar(context, '已取消书签');
      } else {
        await widget.repository.addBookmark(
          bookId: widget.book.id,
          chapterIndex: _chapter,
          blockIndex: _page,
          charOffset: 0,
          chapterTitle: _meta?.title ?? widget.book.title,
          excerpt: '第 ${_page + 1} 页',
        );
        if (mounted) showMoliSnackBar(context, '已加入书签');
      }
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '书签操作失败，请重试');
    }
  }

  /// 底栏「设置」抽屉：进度条显示页数/章节（与书籍阅读器
  /// 同一偏好）、翻页方式两档。
  Future<void> _openSettings() async {
    await _withOverlay(
      () => showMoliSheet<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, refresh) {
            Widget pill(String label, bool selected, VoidCallback onTap) {
              final scheme = Theme.of(ctx).colorScheme;
              return Semantics(
                button: true,
                selected: selected,
                label: label,
                child: Material(
                  color: selected ? scheme.primary : Colors.transparent,
                  shape: StadiumBorder(
                    side: BorderSide(
                      color: selected ? scheme.primary : scheme.outlineVariant,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: onTap,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            label,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: selected
                                  ? scheme.onPrimary
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }

            Widget heading(String title) => Padding(
              padding: const EdgeInsets.only(top: 20, bottom: 10),
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(ctx).colorScheme.onSurface,
                ),
              ),
            );

            return SafeArea(
              top: false,
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SheetHeading(title: '漫画设置'),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: MoliSpace.sheetInset,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            heading('进度条'),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final mode in ReaderProgressBarMode.values)
                                  pill(
                                    mode.label,
                                    _menuPrefs.progressBarMode == mode,
                                    () {
                                      _seekDragValue.value = null;
                                      _updateMenuPrefs(
                                        _menuPrefs.copyWith(
                                          progressBarMode: mode,
                                        ),
                                      );
                                      refresh(() {});
                                    },
                                  ),
                              ],
                            ),
                            heading('翻页方式'),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                pill('滚动', _mode == 'scroll', () {
                                  unawaited(_setMode('scroll'));
                                  refresh(() {});
                                }),
                                pill('翻页', _mode == 'page', () {
                                  unawaited(_setMode('page'));
                                  refresh(() {});
                                }),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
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

  Widget _imageView(
    ComicImage image,
    int index, {
    required bool paged,
    int? chapterIndex,
    int? queueIndex,
  }) {
    return FutureBuilder<Uint8List>(
      future: _bytesFor(
        image,
        index: queueIndex ?? index,
        chapter: chapterIndex,
        page: index,
      ),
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
                const MoliPageSpinner(),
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
            aspectRatio: _aspectCache[image.url] ?? _typicalAspect,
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
            // 预解码完成（首帧就绪）才替换占位；光圈消失
            // 与出图同帧，图片 120ms 淡入不硬跳。同步命中
            // 缓存（预取已解码）直接上屏不淡入，滚动中
            // 不引入额外动画帧。
            if (wasSync || _motionNotifier.value) return child;
            if (frame == null) return placeholder();
            return TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              builder: (context, opacity, child) =>
                  Opacity(opacity: opacity, child: child),
              child: child,
            );
          },
        );
        // 条漫图片外层固定真实宽高比：占位与出图高度完全
        // 一致，解码完成替换不跳高、滚动位置不被修正。
        final sizedImg = paged
            ? img
            : AspectRatio(
                aspectRatio: _aspectCache[image.url] ?? _typicalAspect,
                child: img,
              );
        return RepaintBoundary(
          child: GestureDetector(
            // 长按图片：查看大图 / 保存到相册 / 保存到文件。
            onLongPress: () => _showImageMenu(snapshot.data!, index),
            child: _Zoomable(child: sizedImg, paged: paged),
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
            const MoliPageSpinner(),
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
      final prevChapter = _adjacentChapter(-1);
      final nextChapter = _adjacentChapter(1);
      final offset = prevChapter != null ? 1 : 0;
      // 哨兵页：预载就绪时直接显示邻章末/首图，滑过去
      // 看到的就是邻章边界页；未就绪才转圈衔接。
      Widget sentinel(int delta) {
        final target = delta < 0 ? prevChapter : nextChapter;
        final neighborImages = target == null
            ? null
            : _neighborChapterImages[target];
        if (target != null &&
            neighborImages != null &&
            neighborImages.isNotEmpty) {
          final pageIndex = delta < 0 ? neighborImages.length - 1 : 0;
          return _imageView(
            neighborImages[pageIndex],
            pageIndex,
            paged: true,
            chapterIndex: target,
            queueIndex: delta < 0 ? -1 : _images.length,
          );
        }
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const MoliPageSpinner(),
              const SizedBox(height: 16),
              Text(
                target != null
                    ? '${delta < 0 ? '上一章' : '下一章'} · ${_metas[target].title}'
                    : (delta < 0 ? '上一章' : '下一章'),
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
          _tapDownAt = event.timeStamp;
        },
        onPointerUp: (event) {
          if (event.pointer != _tapPointer) return;
          _tapPointer = null;
          final down = _tapDownPos;
          final at = _tapDownAt;
          if (down == null || at == null) return;
          if ((event.position - down).distance > 14) return;
          if ((event.timeStamp - at).inMilliseconds > 400) return;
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
        child: NotificationListener<ScrollEndNotification>(
          onNotification: (n) {
            if (_chapterTransitioning) return false;
            // 落稳在哨兵页才换章（旧逻辑 onPageChanged 过
            // 半就换，边界图只露一半整页跳过去）。换章后
            // 同一张边界图在目标页，位置不跳。
            final c = _pageController;
            if (c != null && c.hasClients && c.page != null) {
              final index = c.page!.round();
              if (prevChapter != null && index == 0) {
                unawaited(_goChapter(-1));
              } else if (nextChapter != null &&
                  index == _images.length + offset) {
                unawaited(_goChapter(1));
              }
            }
            return false;
          },
          child: PageView.builder(
            key: const ValueKey('comic-page-view'),
            controller: _pageController,
            allowImplicitScrolling: true,
            // 双向哨兵：首前上一章末页、末后下一章首图。
            itemCount:
                _images.length +
                (prevChapter != null ? 1 : 0) +
                (nextChapter != null ? 1 : 0),
            onPageChanged: (index) {
              // 换章同帧 jump 会触发旧 PageView 回调（旧
              // 偏移映射），忽略否则页码被改回错误页。
              if (_chapterTransitioning) return;
              final page = index - offset;
              if (page < 0 || page >= _images.length) return; // 哨兵
              _page = page;
              if (_flipTarget == page) _flipTarget = null;
              _scheduleSave();
              _schedulePrefetch(
                (_flipTarget ?? page).clamp(0, _images.length - 1),
                delay: const Duration(milliseconds: 280),
              );
            },
            itemBuilder: (context, i) {
              if (prevChapter != null && i == 0) return sentinel(-1);
              final page = i - offset;
              if (page >= _images.length) return sentinel(1);
              return _imageView(_images[page], page, paged: true);
            },
          ),
        ),
      );
    }
    // 点中间唤出/收起顶底悬浮菜单（整页检测，图片未解码
    // 塌陷的空白区也能点）；上下区留给滚动手势。
    // touchSlop 18→8：拖动识别器默认等手指滑满 18dp 才
    // 接管，是条漫起步不跟手的主因；8dp 与成熟阅读器
    // 一致，点按/长按仍可区分（静止才触发）。
    return MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 8)),
      child: GestureDetector(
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
        child: _stripScrollView(),
      ),
    );
  }

  /// 章尾/章首衔接提示条：邻章段还没拼上时显示。加载中
  /// 转圈明示在拉（不是滑不动）、失败显示原因可点按重试、
  /// 未开始点按立即加载；拼上后提示条自然被邻章图片顶
  /// 替，继续连续滚动。target 为 null 表示已是首/末章。
  Widget _stripBoundarySliver(int delta, int? target) {
    return SliverToBoxAdapter(
      child: ValueListenableBuilder<int>(
        valueListenable: _stripBoundaryRevision,
        builder: (context, _, _) => _stripBoundaryContent(delta, target),
      ),
    );
  }

  Widget _stripBoundaryContent(int delta, int? target) {
    final label = delta > 0 ? '下一章' : '上一章';
    Widget content;
    if (target == null) {
      content = Text(
        delta > 0 ? '已经是最后一章' : '已经是第一章',
        style: const TextStyle(color: Colors.grey, fontSize: 13),
      );
    } else if (_stripLoading.contains(target)) {
      content = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const MoliSpinner(size: 16, strokeWidth: 2),
          const SizedBox(width: 10),
          Text(
            '正在加载$label · ${_metas[target].title}',
            style: const TextStyle(color: Colors.grey, fontSize: 13),
          ),
        ],
      );
    } else if (_stripErrors.containsKey(target)) {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label加载失败，点按重试',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _stripErrors[target]!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.grey, fontSize: 12),
          ),
        ],
      );
    } else {
      content = Text(
        '$label · ${_metas[target].title}',
        style: const TextStyle(color: Colors.grey, fontSize: 13),
      );
    }
    return InkWell(
      key: ValueKey(
        delta > 0 ? 'comic-strip-next-boundary' : 'comic-strip-prev-boundary',
      ),
      onTap: target == null || _stripLoading.contains(target)
          ? null
          : () => unawaited(_ensureStripSegment(target)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 24),
        child: Center(child: content),
      ),
    );
  }

  /// 条漫多章连续拼接列表：已加载章节段图片首尾相接，
  /// 上下滑动直接滚进邻章，不整章切换/回顶。锚点章段是
  /// center sliver，往前拼上一章时视口锁定当前画面不跳；
  /// center 前的段按章序排列、段内页序倒置供给（反向
  /// sliver 的视觉顺序才是正序，探针实测）。
  Widget _stripScrollView() {
    final anchor = _stripAnchorChapter ?? _chapter;
    if (!_stripChapters.containsKey(anchor)) {
      _stripChapters[anchor] = _images;
    }
    final chapters = _stripChapters.keys.toList()..sort();
    Widget segmentSliver(int chapter, {required bool reversed}) {
      final images = _stripChapters[chapter]!;
      return SliverList.builder(
        key: chapter == anchor
            ? const ValueKey('comic-strip-center')
            : ValueKey('comic-strip-chapter-$chapter'),
        itemCount: images.length,
        itemBuilder: (context, i) {
          final page = reversed ? images.length - 1 - i : i;
          return KeyedSubtree(
            key: _pageKey(chapter, page),
            child: _imageView(
              images[page],
              page,
              paged: false,
              chapterIndex: chapter,
              queueIndex: _stripGlobalIndex(chapter, page),
            ),
          );
        },
      );
    }

    final lastChapter = chapters.isEmpty ? _chapter : chapters.last;
    final next = _adjacentChapterFrom(lastChapter, 1);
    final firstChapter = chapters.isEmpty ? _chapter : chapters.first;
    final prev = _adjacentChapterFrom(firstChapter, -1);
    return CustomScrollView(
      key: const ValueKey('comic-scroll-view'),
      controller: _scrollController,
      physics: const _ComicScrollPhysics(),
      // 与书籍阅读器一致：内容从落指点跟随，不等越过
      // slop 才跳一截（默认 start 是起步不跟手主因）。
      dragStartBehavior: DragStartBehavior.down,
      // 视口外预构建约一屏半；预构建触发的取图由限并发
      // 队列控帧，不再五六张同时抢。
      scrollCacheExtent: const ScrollCacheExtent.pixels(1400),
      center: const ValueKey('comic-strip-center'),
      slivers: [
        // 章首衔接条（上一章未拼上时）：反向段，供给顺序
        // 与视觉相反，单条目无影响。加载中/失败重试同章尾。
        if (prev != null) _stripBoundarySliver(-1, prev),
        for (final chapter in chapters.where((c) => c < anchor))
          segmentSliver(chapter, reversed: true),
        segmentSliver(anchor, reversed: false),
        for (final chapter in chapters.where((c) => c > anchor))
          segmentSliver(chapter, reversed: false),
        _stripBoundarySliver(1, next),
      ],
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
          if (_brightnessChannelAvailable == false)
            Positioned.fill(
              child: IgnorePointer(
                child: ValueListenableBuilder<double?>(
                  valueListenable: _brightnessDragValue,
                  builder: (context, drag, _) => ColoredBox(
                    color: Colors.black.withValues(
                      alpha: drag == null
                          ? brightnessOverlayAlpha(_readerSettings)
                          : ((1 - drag) * 0.72).clamp(0.0, 0.72),
                    ),
                  ),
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
        // 退场模糊与菜单同步（batch52）：关闭瞬间不再立刻
        // blurEnabled=false（模糊层瞬间消失、黑 tint 满强度
        // 停留，菜单却 220ms 淡出，上下闪一下）。模糊保持
        // 到退场动画播完卸载，整带与菜单同 duration/曲线
        // AnimatedOpacity 淡出；抽屉/滚动暂停模糊不变。
        final blurOn =
            _chromeMountedNotifier.value &&
            _overlayNotifier.value == 0 &&
            !_motionNotifier.value;
        Widget band({required bool fromTop, required double height}) =>
            Positioned(
              top: fromTop ? 0 : null,
              bottom: fromTop ? null : 0,
              left: 0,
              right: 0,
              height: height,
              child: AnimatedOpacity(
                key: ValueKey(fromTop ? 'comic-blur-top' : 'comic-blur-bottom'),
                opacity: chrome ? 1 : 0,
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                child: EdgeBlurBand(
                  fromTop: fromTop,
                  tint: Colors.black,
                  isDark: true,
                  blurEnabled: blurOn,
                ),
              ),
            );
        // 与书籍阅读器同边距：顶栏左右 14、底栏左右 16；
        // 滑入幅度同阅读器（顶 -0.22 / 底 0.1，底栏组更高
        // 时 0.35 会把底栏推出屏外点不到）。
        Widget bar({
          required bool fromTop,
          required double offset,
          required Widget child,
        }) => Positioned(
          top: fromTop ? offset : null,
          bottom: fromTop ? null : offset,
          left: fromTop ? 14 : 16,
          right: fromTop ? 14 : 16,
          child: AnimatedSlide(
            offset: chrome ? Offset.zero : Offset(0, fromTop ? -0.22 : 0.1),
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

        // 复制图标+原文地址同一胶囊：只有点复制按钮才复制，
        // 网址文字可左右滑动看长地址，点网址框不复制；
        // 刷新在胶囊右侧（与书籍阅读器同一行设计）。
        Widget urlRow() {
          return FutureBuilder<String?>(
            future: _chapterUrlFuture(),
            builder: (context, snapshot) {
              final url = snapshot.data;
              final hasUrl = url != null && url.isNotEmpty;
              // 网址胶囊左右与顶部书名胶囊齐平（左侧留
              // 48+8 对齐返回钮），高 36 与刷新钮同高。
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(width: 48),
                  const SizedBox(width: 8),
                  Expanded(
                    // 高 36，与刷新钮同高。
                    child: Padding(
                      padding: EdgeInsets.zero,
                      child: Material(
                        key: const ValueKey('comic-chapter-url'),
                        color: semantic.card,
                        shape: StadiumBorder(
                          side: BorderSide(
                            color: semantic.hairline,
                            width: 0.8,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: SizedBox(
                          height: 36,
                          child: Row(
                            children: [
                              const SizedBox(width: 4),
                              Semantics(
                                button: true,
                                label: '复制原文地址',
                                child: InkWell(
                                  key: const ValueKey('comic-copy-url'),
                                  onTap: () => _copyChapterUrl(url),
                                  customBorder: const CircleBorder(),
                                  child: SizedBox(
                                    width: 38,
                                    height: 36,
                                    child: Icon(
                                      Icons.content_copy_rounded,
                                      size: 16,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                              Expanded(
                                // 点网址框不复制（吸收点击不关菜单），
                                // 左右滑动看长地址。
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () {},
                                  child: SingleChildScrollView(
                                    key: const ValueKey(
                                      'comic-chapter-url-scroll',
                                    ),
                                    scrollDirection: Axis.horizontal,
                                    child: Padding(
                                      padding: const EdgeInsets.only(right: 14),
                                      child: SizedBox(
                                        height: 36,
                                        child: Align(
                                          alignment: Alignment.centerLeft,
                                          child: Text(
                                            hasUrl ? url : '原文网址',
                                            maxLines: 1,
                                            softWrap: false,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: scheme.onSurfaceVariant,
                                              height: 1.15,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Semantics(
                                button: true,
                                label: '刷新本章图片',
                                child: InkWell(
                                  key: const ValueKey('comic-refresh'),
                                  onTap: _refreshChapterImages,
                                  customBorder: const CircleBorder(),
                                  child: SizedBox(
                                    width: 38,
                                    height: 36,
                                    child: Icon(
                                      Icons.refresh_rounded,
                                      size: 18,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  // 右侧 48 位：带登录的扩展显示登录按钮
                  // （batch193），没登录占位同宽不移位。
                  const SizedBox(width: 8),
                  if (widget.book.format == 'extension')
                    ExtensionLoginButton(
                      store: _tocStore,
                      bookId: widget.book.id,
                      onSubmitted: () => unawaited(_refreshChapterImages()),
                    )
                  else
                    const SizedBox(width: 48),
                ],
              );
            },
          );
        }

        // 控件卡：与书籍阅读器同一套同一位置——底栏上面，
        // 进度滑条（页数/章节，设置里调）+ 自动亮度滑条。
        Widget controlsCard() {
          final chapterMode =
              _menuPrefs.progressBarMode == ReaderProgressBarMode.chapter;
          final chapterIndices = _chapterIndices;
          final maxIndex = chapterMode
              ? (chapterIndices.length - 1).clamp(0, 1 << 30)
              : (_images.length - 1).clamp(0, 1 << 30);
          final currentIndex = chapterMode
              ? chapterIndices.indexOf(_chapter).clamp(0, maxIndex)
              : _page.clamp(0, maxIndex);
          Widget chapterButton(
            IconData icon,
            String label,
            bool enabled,
            VoidCallback onTap,
          ) {
            final color = enabled ? scheme.onSurface : scheme.onSurfaceVariant;
            return Tooltip(
              message: label,
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: enabled ? onTap : null,
                  child: SizedBox(
                    width: 44,
                    height: 48,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(icon, size: 20, color: color),
                        const SizedBox(height: 2),
                        Text(
                          label,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w500,
                            color: color,
                            height: 1.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }

          // 与书籍阅读器控件卡同构造（DecoratedBox+Padding，
          // 边框不占高）：同高 102。
          return DecoratedBox(
            key: const ValueKey('comic-menu-controls'),
            decoration: BoxDecoration(
              color: semantic.card,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: semantic.hairline, width: 0.8),
              boxShadow: MoliShadow.floating(Theme.of(context).brightness),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 2),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ValueListenableBuilder<double?>(
                    valueListenable: _seekDragValue,
                    builder: (context, seek, _) {
                      final value =
                          (seek ??
                                  (maxIndex == 0
                                      ? 0.0
                                      : currentIndex / maxIndex))
                              .clamp(0.0, 1.0);
                      final target = (value * maxIndex).round().clamp(
                        0,
                        maxIndex,
                      );
                      return Row(
                        children: [
                          chapterButton(
                            Icons.chevron_left_rounded,
                            '上一章',
                            _adjacentChapter(-1) != null,
                            () => _goChapter(-1),
                          ),
                          Expanded(
                            child: SizedBox(
                              height: 44,
                              child: Slider(
                                key: const ValueKey('comic-progress-slider'),
                                value: value,
                                min: 0,
                                max: 1,
                                divisions: maxIndex > 0 ? maxIndex : null,
                                label: chapterMode
                                    ? '${chapterIndices.isEmpty ? '' : _metas[chapterIndices[target]].title}，第 ${target + 1}/${chapterIndices.length} 章'
                                    : '第 ${target + 1}/${_images.length} 页',
                                onChanged: maxIndex == 0
                                    ? null
                                    : (v) => _seekDragValue.value = v,
                                onChangeEnd: maxIndex == 0
                                    ? null
                                    : (v) {
                                        _seekDragValue.value = null;
                                        final t = (v * maxIndex).round().clamp(
                                          0,
                                          maxIndex,
                                        );
                                        if (chapterMode) {
                                          final metaIndex = chapterIndices[t];
                                          if (metaIndex != _chapter) {
                                            unawaited(_loadChapter(metaIndex));
                                          }
                                        } else {
                                          _seekToPage(t);
                                        }
                                      },
                              ),
                            ),
                          ),
                          chapterButton(
                            Icons.chevron_right_rounded,
                            '下一章',
                            _adjacentChapter(1) != null,
                            () => _goChapter(1),
                          ),
                        ],
                      );
                    },
                  ),
                  ValueListenableBuilder<double?>(
                    valueListenable: _brightnessDragValue,
                    builder: (context, drag, _) {
                      final manual =
                          _readerSettings.brightnessMode ==
                              ReaderBrightnessMode.manual ||
                          drag != null;
                      final shown = (drag ?? _readerSettings.brightnessValue)
                          .clamp(0.0, 1.0);
                      return Row(
                        children: [
                          Tooltip(
                            message: manual
                                ? '手动亮度，点按切换为跟随系统'
                                : '跟随系统亮度，点按切换为手动',
                            child: Semantics(
                              button: true,
                              selected: manual,
                              label: manual ? '手动亮度' : '自动亮度',
                              child: Material(
                                color: manual
                                    ? scheme.onSurface.withValues(alpha: 0.08)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(16),
                                clipBehavior: Clip.antiAlias,
                                child: InkWell(
                                  key: const ValueKey('comic-brightness-mode'),
                                  onTap: _toggleBrightnessMode,
                                  child: SizedBox(
                                    width: 44,
                                    height: 48,
                                    child: Icon(
                                      manual
                                          ? Icons.brightness_medium_rounded
                                          : Icons.brightness_auto_rounded,
                                      size: 20,
                                      color: manual
                                          ? scheme.onSurface
                                          : scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Expanded(
                            child: SizedBox(
                              height: 44,
                              child: Slider(
                                key: const ValueKey('comic-brightness-slider'),
                                value: shown,
                                min: 0,
                                max: 1,
                                label: manual
                                    ? '亮度 ${(shown * 100).round()}%'
                                    : '拖动切换为手动亮度',
                                onChanged: _onBrightnessDrag,
                                onChangeEnd: _onBrightnessDragEnd,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          );
        }

        Widget bottomAction({
          required Key key,
          required IconData icon,
          required String label,
          required VoidCallback onTap,
        }) {
          return Expanded(
            child: Tooltip(
              message: label,
              child: Semantics(
                button: true,
                label: label,
                child: Material(
                  key: key,
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(24),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: onTap,
                    child: SizedBox(
                      height: 48,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(icon, size: 20, color: scheme.onSurface),
                          const SizedBox(height: 3),
                          Text(
                            label,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                              color: scheme.onSurface.withValues(alpha: 0.92),
                              height: 1.2,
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

        return Visibility(
          visible: _chromeMountedNotifier.value,
          maintainState: true,
          maintainAnimation: true,
          child: IgnorePointer(
            ignoring: !chrome,
            child: Stack(
              children: [
                // 菜单开着锁底层：拦截层盖满全屏，菜单控件
                // 在其上照常可点，空白短按只关菜单。
                _chromeBarrier(),
                // 顶栏只剩标题+网址行；控件卡在底栏上面，
                // 底模糊带加高盖住控件卡+底栏整组。
                band(fromTop: true, height: top + 150),
                band(fromTop: false, height: bottom + 200),
                bar(
                  fromTop: true,
                  offset: top + 8,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          MoliFloatingButton(
                            icon: Icons.arrow_back_rounded,
                            tooltip: '返回',
                            onPressed: () => Navigator.of(context).maybePop(),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: MoliFloatingCapsule(
                              key: const ValueKey('comic-title-capsule'),
                              height: 48,
                              alignment: Alignment.center,
                              // 书名下章节行在原胶囊内，按胶囊
                              // 内宽居中（不按书名宽度），长名
                              // 各自左右滑。
                              child: LayoutBuilder(
                                builder: (context, constraints) => Column(
                                  mainAxisSize: MainAxisSize.min,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    SingleChildScrollView(
                                      key: const ValueKey('comic-title-scroll'),
                                      scrollDirection: Axis.horizontal,
                                      physics: const BouncingScrollPhysics(),
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          minWidth: constraints.maxWidth,
                                        ),
                                        child: Text(
                                          widget.book.title,
                                          maxLines: 1,
                                          softWrap: false,
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            color: scheme.onSurface,
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                            height: 1.15,
                                          ),
                                        ),
                                      ),
                                    ),
                                    SingleChildScrollView(
                                      key: const ValueKey(
                                        'comic-chapter-scroll',
                                      ),
                                      scrollDirection: Axis.horizontal,
                                      physics: const BouncingScrollPhysics(),
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          minWidth: constraints.maxWidth,
                                        ),
                                        child: ListenableBuilder(
                                          listenable: Listenable.merge([
                                            _pageNotifier,
                                            _chapterNotifier,
                                          ]),
                                          builder: (context, _) => Text(
                                            _images.isEmpty
                                                ? (_meta?.title ?? '')
                                                : '${_meta?.title ?? ''} · ${_page + 1}/${_images.length} 页',
                                            maxLines: 1,
                                            softWrap: false,
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              color: scheme.onSurfaceVariant,
                                              fontSize: 10.5,
                                              height: 1.15,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          MoliFloatingButton(
                            key: const ValueKey('comic-more-button'),
                            icon: Icons.more_vert_rounded,
                            tooltip: '更多功能',
                            onPressed: _openMoreMenu,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      urlRow(),
                    ],
                  ),
                ),
                bar(
                  fromTop: false,
                  offset: bottom + 8,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 与书籍阅读器一致：进度+亮度控件卡在
                      // 底栏上面（间隔 6），不在顶部。
                      controlsCard(),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: semantic.card,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: semantic.hairline,
                            width: 0.8,
                          ),
                          boxShadow: MoliShadow.floating(
                            Theme.of(context).brightness,
                          ),
                        ),
                        child: Row(
                          children: [
                            bottomAction(
                              key: const ValueKey('comic-bottom-contents'),
                              icon: Icons.format_list_bulleted_rounded,
                              label: '目录',
                              onTap: _openContents,
                            ),
                            bottomAction(
                              key: const ValueKey('comic-bottom-mode'),
                              icon: _mode == 'scroll'
                                  ? Icons.view_day_outlined
                                  : Icons.menu_book_outlined,
                              label: _mode == 'scroll' ? '滚动' : '翻页',
                              onTap: () => _setMode(
                                _mode == 'scroll' ? 'page' : 'scroll',
                              ),
                            ),
                            // 换源在翻页方式与日夜之间，日夜在
                            // 设置左边（batch88，同阅读器图标）：
                            // 目录|滚动/翻页|换源|日夜|设置。
                            bottomAction(
                              key: const ValueKey('comic-bottom-change-source'),
                              icon: Icons.swap_horiz_rounded,
                              label: '换源',
                              onTap: _openChangeSource,
                            ),
                            bottomAction(
                              key: const ValueKey('comic-bottom-day-night'),
                              icon:
                                  Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? Icons.light_mode_outlined
                                  : Icons.dark_mode_outlined,
                              label:
                                  Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? '日间'
                                  : '夜间',
                              onTap: _toggleDayNight,
                            ),
                            bottomAction(
                              key: const ValueKey('comic-menu-button'),
                              icon: Icons.settings_outlined,
                              label: '设置',
                              onTap: _openSettings,
                            ),
                          ],
                        ),
                      ),
                    ],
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
      // 未放大不裁剪：每图常驻 ClipRect 是滚动合成的
      // 额外图层成本，放大后才需要防溢出。
      child: ClipRect(
        clipBehavior: _zoomed ? Clip.hardEdge : Clip.none,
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
        if (delta.distance > 8 && shouldYield(delta)) {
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
