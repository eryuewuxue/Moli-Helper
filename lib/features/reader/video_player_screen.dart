import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../data/library_repository.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../../widgets/moli_spinner.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_store.dart';
import 'audio_player_screen.dart' show formatAudioSpeed, formatAudioTime;
import 'change_source.dart';
import 'contents_sheet.dart';
import 'cover_artwork.dart';
import 'danmaku_overlay.dart';

/// 视频容器：全屏黑底白字白图标（不用胶囊白蓝）、
/// 点按呼出/隐藏菜单、双击左右快退/快进10秒、横滑进度、
/// 倍速/选集/画质、字幕三行（上灰模糊/中白/下灰模糊，
/// 无字幕不显示）、断点续播、WebView 嗅探后原生 VideoView
/// 播放（mp4/webm/m3u8 等，headers 带 Referer/UA）。
/// 横竖屏两档手动切换（竖屏/横屏），不自动探测，默认竖屏。

/// 画面铺满保持比例（contain）：在可用区域内取最大尺寸，
/// 居中显示，黑边对称。未知尺寸时占满区域。
Size videoContainSize(Size bounds, int? width, int? height) {
  if (width == null || height == null || width <= 0 || height <= 0) {
    return bounds;
  }
  final scale = (bounds.width / width) < (bounds.height / height)
      ? bounds.width / width
      : bounds.height / height;
  return Size(width * scale, height * scale);
}

/// 错误文案收口：扩展返回的整页 HTML/编码串等不得铺屏，
/// 只显示短句（详情进调试日志）。
/// 自定义播放器页自带解码/解密（MediaSource/blob/CENC）时
/// 真实地址只存在于页面内存，嗅探不到也播不了加密流：
/// 直接可见全屏用它的播放器，不等嗅探超时。
bool videoNeedsVisiblePlayer(String? html) {
  if (html == null) return false;
  return html.contains('MediaSource') ||
      html.contains('blob:') ||
      html.toLowerCase().contains('cenc');
}

/// 缓冲光圈是否显示：原生 BUFFERING_END 有时不发（状态误报），
/// 播放中位置在推进就不是缓冲；且须连续两轮（约 1 秒）真缓冲
/// 才亮光圈，短暂抖动不闪圈、加载完立即消失。
bool videoBufferingVisible({
  required bool rawBuffering,
  required bool playing,
  required int positionMs,
  required int lastPositionMs,
  required int consecutivePolls,
}) {
  if (!rawBuffering) return false;
  if (playing && positionMs > lastPositionMs) return false;
  return consecutivePolls >= 2;
}

String videoErrorText(Object error) {
  var text = '$error'.trim();
  if (text.contains('Missing scheme') ||
      text.contains('data:text/html') ||
      text.contains('%3C') ||
      text.contains('%3c') ||
      text.startsWith('<')) {
    return '自定义播放器页加载失败';
  }
  text = text.replaceAll(RegExp(r'\s+'), ' ');
  if (text.length > 120) text = '${text.substring(0, 120)}…';
  return text.isEmpty ? '播放失败' : text;
}

class VideoPlayerScreen extends StatefulWidget {
  const VideoPlayerScreen({
    super.key,
    required this.book,
    required this.repository,
    this.initialChapter,
    this.initialOffsetMs,
    this.debugContent,
    this.debugMetas,
    this.debugForceFallback = false,
    this.initialLandscape,
  });
  final Book book;
  final LibraryRepository repository;
  final int? initialChapter;
  final int? initialOffsetMs;
  final VideoContent? debugContent;
  final List<ChapterMeta>? debugMetas;

  /// 测试用：跳过嗅探直接进可见 WebView 兜底页截图。
  final bool debugForceFallback;

  /// 进页方向：默认竖屏（false），仅手动切换横屏。
  final bool? initialLandscape;

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel('com.moli.reader/video');

  /// 沉浸世代：退出延迟恢复系统栏时，若新播放页已进场
  /// （世代已变）旧页不得把新页的沉浸改回去。
  static int _immersiveGen = 0;
  int _myGen = 0;
  List<ChapterMeta> _metas = const [];
  int _chapter = 0;
  VideoContent? _content;
  List<AudioLyricLine> _subtitles = const [];

  /// 弹幕：开关/透明度/字号全局持久化，默认开。
  List<DanmakuItem> _danmaku = const [];
  bool _danmakuOn = true;
  double _danmakuOpacity = 0.85;
  double _danmakuFontSize = 16;

  /// 弹幕区域占画面区高度比例：1/4、1/3、1/2、全屏可选。
  double _danmakuArea = 1.0;
  bool _loading = true;
  bool _playing = false;
  bool _showControls = true;
  String? _error;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _speed = 1.0;
  Timer? _poller;
  Timer? _hideTimer;
  int _viewId = -1;
  WebViewController? _sniffWeb;
  Completer<String?>? _sniffPending;

  /// 可见 WebView 兜底：嗅探不到地址时全屏用扩展自定义
  /// 播放器播放（带返回）；期间继续嗅探，嗅到切回原生。
  WebViewController? _fallbackWeb;
  bool _fallbackVisible = false;

  /// 原生解密/播放失败后是否已回退过自定义播放器页，
  /// 每章只回退一次，避免失败循环。
  bool _fallbackTried = false;

  /// 横竖屏两档：false=竖屏（默认），true=横屏。
  double _buffered = 0;
  String? _seekHint;
  Timer? _seekHintTimer;
  bool _boosting = false;

  /// 上下滑画面跟手：竖向 PageView，当前集真画面、邻集
  /// 预加载封面页，拖动跟指、落位切集（短剧式衔接）。
  late final PageController _pageController;
  bool _landscape = false;

  /// 平台视图稳定 GlobalKey：切集时画面元素跨页移动不重建，
  /// AndroidView 不销毁重建（旧实现切集新页重建平台视图，
  /// 黑闪/画面割裂）。
  final GlobalKey _surfaceViewKey = GlobalKey();

  /// 上下滑拖动中：轮询/隐藏定时器不整屏 setState 抢帧。
  bool _pageDragging = false;

  /// 手动点按判定（原始指针）：不用 GestureDetector onTap，
  /// 它要等双击超时（约 300ms）才回调，横屏点呼菜单
  /// 明显不跟手。松手即判定：单击立即呼出/隐藏，双击
  /// 第二下改快进退并保持菜单可见。
  Offset? _tapDownPos;
  DateTime? _tapDownAt;
  DateTime? _lastTapAt;

  /// 进度/字幕局部更新：轮询只 bump notifier，不整屏 setState
  /// （整屏重建会连带 AndroidView/渐变/字幕模糊一起重绘掉帧）。
  final ValueNotifier<int> _progressTick = ValueNotifier(0);
  final ValueNotifier<int> _subtitleTick = ValueNotifier(0);

  /// 全页唯一加载光圈：进页加载/切集取地址/播放缓冲共用
  /// 同一个组件同一位置，状态接力不重挂（旧实现加载圈与
  /// 缓冲圈两个组件先后出现，动画从头转+文字占位变化，
  /// 视觉跳动）。缓冲变化只 bump 本 notifier 局部刷新，
  /// 不再整屏 setState 连带 AndroidView/渐变重绘掉帧。
  final ValueNotifier<int> _spinnerTick = ValueNotifier(0);
  Timer? _loadingSpinnerTimer;
  bool _loadingSpinnerDelayed = false;
  bool get _spinnerVisible =>
      _error == null &&
      !_fallbackVisible &&
      !_pageDragging &&
      ((_loading &&
              ((_content?.url == null && widget.debugContent == null) ||
                  _loadingSpinnerDelayed)) ||
          _buffering);
  int _lastSubtitleIndex = -2;
  bool _buffering = false;
  int _bufferingPolls = 0;
  int _lastPolledPositionMs = 0;
  DateTime _lastSaveAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _prefetchedNext = false;
  Timer? _prefetchTimer;
  bool? _appliedLandscape;
  int? _videoWidth;
  int? _videoHeight;

  /// 系统栏：不用 immersiveSticky（会吞第一次返回手势，
  /// 返回要按两次）；同漫画容器 manual 隐藏状态栏、保留
  /// 手势条，菜单呼出/加载/出错时两栏都显示，一次返回退出。
  bool? _barsShown;
  void _syncBars(bool showBoth, {bool force = false}) {
    if (!force && _barsShown == showBoth) return;
    _barsShown = showBoth;
    Future.microtask(() {
      if (!mounted) return;
      SystemChrome.setEnabledSystemUIMode(
        showBoth ? SystemUiMode.edgeToEdge : SystemUiMode.manual,
        overlays: showBoth
            ? SystemUiOverlay.values
            : const [SystemUiOverlay.bottom],
      );
    });
  }

  bool get _desiredBars =>
      _showControls || !_playing || _loading || _error != null;

  static const _audioChannel = MethodChannel('com.moli.reader/audio');
  bool _backgroundActive = false;

  /// 切屏/息屏前记录：回来按此位置重播。后台期间轮询停跑，
  /// 防平台视图 surface 销毁后 snapshot 位置归 0 被轮询
  /// 写回 _position 并落盘（切屏回来从头播放根因）。
  bool _backgrounded = false;
  Duration _resumePosition = Duration.zero;
  bool _wasPlayingBeforeBg = false;

  /// 换源后旧书已删，dispose 不再回写旧进度。
  bool _switchedAway = false;
  Uint8List? _coverBytes;

  /// 封面预载 Future：切后台交接上岛前等它完成（限时），
  /// 不再因预载未完就带空封面交接、岛上无图。
  Future<Uint8List?>? _coverFuture;

  /// 当前实际播放地址/解密（画质切换后与 content.url 不同）：
  /// 后台交接必须交这一份，CENC 带 key 由音频服务起解密代理。
  String? _activeUrl;
  String? _activeDecryptScheme;
  String? _activeDecryptKey;
  String? _activeDecryptKid;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // main 的 onResume 会把系统栏改回 edgeToEdge；本页
      // 观察者注册更晚、回调更晚，强制重申当前栏状态。
      _syncBars(_desiredBars, force: true);
      _backgrounded = false;
      _resumeFromBackground();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      if (!_backgrounded) {
        _backgrounded = true;
        _resumePosition = _position;
        _wasPlayingBeforeBg = _playing;
        // 立即落盘当前进度，不等 5 秒节流（切屏后进程可能被杀）。
        _saveProgress();
      }
      if (state != AppLifecycleState.inactive) {
        _handoffToBackground();
      }
    }
  }

  /// 后台播放上岛：切后台/息屏时把播放交给音频前台服务
  /// （MediaSession+通知封面，岛上显示），回前台接回视频
  /// 画面同位置续播。自定义播放器兜底页不交接。
  Future<void> _handoffToBackground() async {
    final content = _content;
    final url = _activeUrl ?? content?.url;
    if (_backgroundActive || !_playing || _fallbackVisible || url == null) {
      return;
    }
    _backgroundActive = true;
    try {
      // 封面等预载完成（限时 3 秒），无书籍封面再下章节封面，
      // 岛上封面不再因竞态为空。
      var cover = _coverBytes;
      if (cover == null && _coverFuture != null) {
        cover = await _coverFuture!.timeout(
          const Duration(seconds: 3),
          onTimeout: () => null,
        );
        _coverBytes = cover;
      }
      cover ??= await downloadCoverBytes(
        content?.cover,
        headers: content?.headers ?? const {},
      ).timeout(const Duration(seconds: 3), onTimeout: () => null);
      if (cover != null) _coverBytes = cover;
      // 先起后台服务再停画面：顺序反了中间有一段无声空窗。
      await _audioChannel.invokeMethod<void>('play', {
        'url': url,
        'headers': content?.headers ?? const <String, String>{},
        'title': _metas.isEmpty ? '' : _metas[_chapter].title,
        'bookTitle': widget.book.title,
        'coverBytes': await artworkBytes(cover),
        'positionMs': _position.inMilliseconds,
        'speed': _speed,
        // CENC 加密流（红果）：key 交音频服务起本地解密代理，
        // 后台不再把加密地址直喂 MediaPlayer 无声/报错。
        'decryptScheme': _activeDecryptScheme ?? content?.decryptScheme ?? '',
        'decryptKey': _activeDecryptKey ?? content?.decryptKey ?? '',
        'decryptKid': _activeDecryptKid ?? content?.decryptKid ?? '',
      });
      await _channel.invokeMethod('pause', {'viewId': _viewId});
    } catch (_) {
      _backgroundActive = false;
    }
  }

  Future<void> _resumeFromBackground() async {
    final content = _content;
    if (_fallbackVisible || content?.url == null || _viewId < 0) {
      _backgroundActive = false;
      return;
    }
    var posMs = _resumePosition.inMilliseconds;
    var wasPlaying = _wasPlayingBeforeBg;
    if (_backgroundActive) {
      _backgroundActive = false;
      try {
        final snap = await _audioChannel.invokeMapMethod<String, dynamic>(
          'snapshot',
        );
        final audioPos = (snap?['positionMs'] as num?)?.toInt() ?? 0;
        // 后台音频位置只进不退：服务被杀/未准备时 snapshot
        // 为 0，不得把切屏前位置冲掉从头播。
        if (audioPos > posMs) posMs = audioPos;
        wasPlaying = snap?['state'] == 'playing' || wasPlaying;
      } catch (_) {}
    }
    // surface 销毁后原生播放器可能已重置：seek+resume 无效
    // 会从头播。按记录位置重新 setVideoURI 播放（暂停态
    // autoplay=false 只定位不播）。
    _position = Duration(milliseconds: posMs);
    try {
      await _channel.invokeMethod('play', {
        'viewId': _viewId,
        'url': _activeUrl ?? content!.url,
        'headers': content!.headers,
        'positionMs': posMs,
        'speed': _speed,
        'autoplay': wasPlaying,
        'decryptScheme': _activeDecryptScheme ?? content.decryptScheme ?? '',
        'decryptKey': _activeDecryptKey ?? content.decryptKey ?? '',
        'decryptKid': _activeDecryptKid ?? content.decryptKid ?? '',
      });
      // 画面接回后再停后台服务，不留无声空窗。
      await _audioChannel.invokeMethod<void>('stop');
    } catch (_) {}
    if (mounted) setState(() => _playing = wasPlaying);
    _startPoller();
  }

  @override
  void initState() {
    super.initState();
    _myGen = ++_immersiveGen;
    WidgetsBinding.instance.addObserver(this);
    _syncBars(true, force: true);
    _pageController = PageController(initialPage: widget.initialChapter ?? 0);
    _landscape = widget.initialLandscape ?? false;
    _applyOrientation(_landscape);
    // 重活（查库/扩展取地址/建平台视图/CENC 代理）等入场
    // 转场播完再做：压在转场期会冻住动画、进播放器卡顿。
    // 先黑底+光圈入场，转场后才初始化。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await waitForRouteTransition(context);
      if (mounted) unawaited(_init());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poller?.cancel();
    _prefetchTimer?.cancel();
    _pageController.dispose();
    _progressTick.dispose();
    _subtitleTick.dispose();
    _spinnerTick.dispose();
    _loadingSpinnerTimer?.cancel();
    _hideTimer?.cancel();
    _seekHintTimer?.cancel();
    _saveProgress();
    _channel.invokeMethod('stop', {'viewId': _viewId}).catchError((_) {});
    if (_backgroundActive) {
      _audioChannel.invokeMethod<void>('stop').catchError((_) {});
    }
    // 退出恢复自由方向+系统栏，延迟到转场后一帧再改，
    // 不在退出动画中途触发底层页重排掉帧；新播放页已
    // 进场（世代变化）则不恢复，免得冲掉新页沉浸。
    final gen = _myGen;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (gen != _immersiveGen) return;
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    });
    super.dispose();
  }

  void _applyOrientation(bool landscape) {
    if (_appliedLandscape == landscape) return;
    _appliedLandscape = landscape;
    SystemChrome.setPreferredOrientations(
      landscape
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : const [DeviceOrientation.portraitUp],
    );
  }

  /// 收到视频尺寸只用于画面 contain 铺满，不自动切横竖屏。
  void _onVideoSize(int? width, int? height) {
    if (width == null || height == null || width <= 0 || height <= 0) return;
    if (_videoWidth == width && _videoHeight == height) return;
    _videoWidth = width;
    _videoHeight = height;
    if (mounted) setState(() {});
  }

  /// 方向按钮两档切换：竖屏 ⇄ 横屏。
  void _cycleOrientation() {
    setState(() => _landscape = !_landscape);
    _applyOrientation(_landscape);
    _armHide();
  }

  String get _orientationLabel => _landscape ? '横屏' : '竖屏';

  Future<void> _init() async {
    // 播放更新最近阅读（batch89）：同阅读器/漫画/音频，
    // 书架按 lastOpenedAt 排最近阅读，视频此前从不更新，
    // 入架后播放也沉底。
    unawaited(widget.repository.touchBook(widget.book.id));
    // 封面预载：后台交接上岛时直接带图，不等切后台再查库。
    _coverFuture = loadBookCoverBytes(widget.repository, widget.book);
    unawaited(
      _coverFuture!.then((bytes) {
        _coverBytes = bytes;
      }),
    );
    _metas =
        widget.debugMetas ??
        await widget.repository.getChapterMetas(widget.book.id);
    var start = widget.initialChapter ?? 0;
    var offsetMs = widget.initialOffsetMs ?? 0;
    if (widget.initialChapter == null) {
      final progress = await widget.repository.getProgress(widget.book.id);
      if (progress != null) {
        start = progress.chapterIndex;
        offsetMs = progress.charOffset;
      }
    }
    _speed =
        double.tryParse(
          await widget.repository.getSetting('video_speed:${widget.book.id}') ??
              '',
        ) ??
        1.0;
    _danmakuOn = await widget.repository.getSetting('video_danmaku_on') != '0';
    _danmakuOpacity =
        (double.tryParse(
                  await widget.repository.getSetting('video_danmaku_opacity') ??
                      '',
                ) ??
                0.85)
            .clamp(0.1, 1.0);
    _danmakuFontSize =
        (double.tryParse(
                  await widget.repository.getSetting('video_danmaku_font') ??
                      '',
                ) ??
                16)
            .clamp(12, 28);
    _danmakuArea =
        (double.tryParse(
                  await widget.repository.getSetting('video_danmaku_area') ??
                      '',
                ) ??
                1.0)
            .clamp(0.25, 1.0);
    await _loadChapter(
      start,
      position: Duration(milliseconds: offsetMs),
      debugContent: widget.debugContent,
    );
  }

  Future<void> _loadChapter(
    int index, {
    Duration position = Duration.zero,
    bool forceRefresh = false,
    VideoContent? debugContent,
    String? urlOverride,
    String? overrideDecryptScheme,
    String? overrideDecryptKey,
    String? overrideDecryptKid,
  }) async {
    if (_metas.isEmpty) {
      setState(() {
        _loading = false;
        _error = '这部视频暂无选集';
      });
      return;
    }
    _chapter = index.clamp(0, _metas.length - 1);
    // 非滑动入口（选集/上下集/自动下一集）同步页码；
    // 滑动落位时页码已是目标集，不重复跳。
    if (_pageController.hasClients &&
        (_pageController.page?.round() ?? _chapter) != _chapter) {
      _pageController.jumpToPage(_chapter);
    }
    _fallbackTried = false;
    // 切集保画面时先不亮圈（缓存命中快切无闪烁），取地址
    // 超 450ms 才在旧画面上亮同一光圈，不再全程无指示。
    _loadingSpinnerTimer?.cancel();
    _loadingSpinnerDelayed = false;
    _loadingSpinnerTimer = Timer(const Duration(milliseconds: 450), () {
      if (!mounted || !_loading) return;
      _loadingSpinnerDelayed = true;
      _spinnerTick.value++;
    });
    _prefetchedNext = false;
    _prefetchTimer?.cancel();
    _buffering = false;
    _bufferingPolls = 0;
    // 切集保画面：已有真画面时不清空内容/不亮全屏光圈，
    // 旧集最后一帧留屏（先暂停防旧集声音串集），新集地址
    // 就绪后在同一平台视图上换播——旧实现先 _content=null
    // 画面变黑盒、地址到再重建 AndroidView，闪动割裂。
    final keepSurface = _content?.url != null || widget.debugContent != null;
    if (keepSurface && _viewId >= 0) {
      unawaited(
        _channel.invokeMethod('pause', {'viewId': _viewId}).catchError((_) {}),
      );
    }
    setState(() {
      if (!keepSurface) _content = null;
      _loading = true;
      _error = null;
      _fallbackVisible = false;
      _fallbackWeb = null;
      _position = position;
      if (!keepSurface) {
        _duration = Duration.zero;
        _subtitles = const [];
        _danmaku = const [];
      }
    });
    try {
      var content = debugContent;
      if (content == null) {
        final locator = _metas[_chapter].locator;
        if (locator == null) throw const ExtensionException('章节无标识');
        content = await ExtensionStore(widget.repository).fetchChapterVideo(
          widget.book.id,
          locator,
          forceRefresh: forceRefresh,
        );
      }
      _content = content;
      // 嗅探/兜底前先按声明尺寸定方向，进页不翻转。
      _onVideoSize(content.width, content.height);
      if (content.needsWebViewSniff) {
        final page = content.webviewUrl ?? content.webviewHtml!;
        final found =
            widget.debugForceFallback ||
                videoNeedsVisiblePlayer(content.webviewHtml)
            ? null
            : await _sniff(
                page,
                content.headers,
                baseUrl: content.webviewBaseUrl,
              );
        if (found == null) {
          // 嗅探不到：跳转自定义播放器可见全屏播放，不报错铺屏。
          _content = content;
          _subtitles = content.lyrics;
          _danmaku = content.danmaku;
          await _openFallback(content);
          return;
        }
        content = VideoContent(
          url: found,
          headers: {
            ...content.headers,
            if (content.webviewUrl != null &&
                !content.headers.keys.any((k) => k.toLowerCase() == 'referer'))
              'Referer': content.webviewUrl!,
          },
          duration: content.duration,
          lyrics: content.lyrics,
          subtitleUrl: content.subtitleUrl,
          format: videoFormatOf(found),
          width: content.width,
          height: content.height,
          danmaku: content.danmaku,
          danmakuUrl: content.danmakuUrl,
        );
      }
      _content = content;
      // 不清旧尺寸：新集尺寸未到时 contain 盒保持旧比例，
      // 避免盒子先撑满再缩回的画面跳变/割裂。
      _onVideoSize(content.width, content.height);
      _subtitles = content.lyrics;
      _danmaku = content.danmaku;
      if (content.duration != null) _duration = content.duration!;
      if (_subtitles.isEmpty) unawaited(_fetchSubtitles(_chapter));
      if (_danmaku.isEmpty) unawaited(_fetchDanmaku(_chapter));
      var url = urlOverride ?? content.url;
      final format =
          content.format ?? videoFormatOf(url) ?? (url == null ? 'mp4' : null);
      if (videoIsUnsupported(format)) {
        throw ExtensionException(
          '不支持的视频格式：$format（支持 mp4/webm/mkv/mov/m3u8/ts/3gp）',
        );
      }
      if (content.dataBase64 != null && urlOverride == null) {
        // 自定义解密字节落临时文件播放（同音频）。
        final dir = await getTemporaryDirectory();
        final file = File(
          '${dir.path}/moli_video_${widget.book.id.hashCode}_$_chapter.${format ?? 'mp4'}',
        );
        await file.writeAsBytes(base64Decode(content.dataBase64!), flush: true);
        url = file.path;
      }
      // CENC 加密流：key 交原生本地代理边下边解密；
      // cbcs 等不支持方案明确报错（有兜底页则走兜底）。
      final decryptScheme = urlOverride != null
          ? overrideDecryptScheme
          : content.decryptScheme;
      final decryptKey = urlOverride != null
          ? overrideDecryptKey
          : content.decryptKey;
      if (decryptKey != null &&
          decryptKey.isNotEmpty &&
          decryptScheme != null &&
          decryptScheme != 'cenc' &&
          decryptScheme != 'cens') {
        throw ExtensionException(
          '不支持 $decryptScheme 加密流（只支持 cenc AES-CTR 原生解密）',
        );
      }
      if (url != null) {
        _activeUrl = url;
        _activeDecryptScheme = decryptScheme;
        _activeDecryptKey = decryptKey;
        _activeDecryptKid = urlOverride != null
            ? overrideDecryptKid
            : content.decryptKid;
      }
      if (url != null && _viewId >= 0) {
        await _channel.invokeMethod('play', {
          'viewId': _viewId,
          'url': url,
          'headers': content.headers,
          'positionMs': position.inMilliseconds,
          'speed': _speed,
          'decryptScheme': decryptScheme ?? '',
          'decryptKey': decryptKey ?? '',
          'decryptKid':
              (urlOverride != null ? overrideDecryptKid : content.decryptKid) ??
              '',
        });
        _playing = true;
      }
      _startPoller();
      _armHide();
    } on MissingPluginException {
      // 测试环境无原生通道：保留内容供截图验证。
      _playing = false;
    } catch (e) {
      // 原生解密不支持/失败且扩展给了播放器页：回退可见播放。
      if (!_fallbackTried && _content?.fallbackHtml != null) {
        _fallbackTried = true;
        await _openFallbackHtml(_content!);
      } else {
        _error = videoErrorText(e);
      }
    } finally {
      _loadingSpinnerTimer?.cancel();
      _loadingSpinnerDelayed = false;
      if (mounted) setState(() => _loading = false);
      _scheduleNeighborPrefetch();
    }
  }

  Future<void> _fetchSubtitles(int forChapter) async {
    final locator = _metas[forChapter].locator;
    if (locator == null) return;
    final lines = await ExtensionStore(widget.repository).fetchChapterSubtitles(
      widget.book.id,
      locator,
      subtitleUrl: _content?.subtitleUrl,
      headers: _content?.headers ?? const {},
    );
    if (mounted && _chapter == forChapter && lines.isNotEmpty) {
      setState(() => _subtitles = lines);
    }
  }

  Future<void> _fetchDanmaku(int forChapter) async {
    final locator = _metas[forChapter].locator;
    if (locator == null) return;
    final items = await ExtensionStore(widget.repository).fetchChapterDanmaku(
      widget.book.id,
      locator,
      danmakuUrl: _content?.danmakuUrl,
      headers: _content?.headers ?? const {},
    );
    if (mounted && _chapter == forChapter && items.isNotEmpty) {
      setState(() => _danmaku = items);
    }
  }

  /// 弹幕设置：开关/透明度/字号，黑底白字同播放器体系，
  /// 调整即时生效并持久化。
  Future<void> _openDanmakuSettings() async {
    _armHide();
    await showMoliSheet<void>(
      context: context,
      dark: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          void apply(VoidCallback change) {
            setSheetState(change);
            if (mounted) setState(() {});
          }

          return Container(
            color: Colors.black,
            child: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      '弹幕设置',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            '弹幕',
                            style: TextStyle(color: Colors.white, fontSize: 16),
                          ),
                        ),
                        Text(
                          _danmaku.isEmpty ? '本集无弹幕' : '${_danmaku.length} 条',
                          style: const TextStyle(color: Colors.white54),
                        ),
                        Switch(
                          key: const ValueKey('danmaku-switch'),
                          value: _danmakuOn,
                          activeThumbColor: Colors.black,
                          activeTrackColor: Colors.white,
                          inactiveThumbColor: Colors.white70,
                          inactiveTrackColor: Colors.white24,
                          onChanged: (v) {
                            apply(() => _danmakuOn = v);
                            unawaited(
                              widget.repository.setSetting(
                                'video_danmaku_on',
                                v ? '1' : '0',
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                    _danmakuSliderRow(
                      label: '透明度',
                      valueText: '${(_danmakuOpacity * 100).round()}%',
                      value: _danmakuOpacity,
                      min: 0.1,
                      max: 1,
                      onChanged: (v) {
                        apply(() => _danmakuOpacity = v);
                        unawaited(
                          widget.repository.setSetting(
                            'video_danmaku_opacity',
                            v.toStringAsFixed(2),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        const SizedBox(
                          width: 52,
                          child: Text(
                            '区域',
                            style: TextStyle(color: Colors.white, fontSize: 16),
                          ),
                        ),
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            children: [
                              for (final (label, value) in const [
                                ('四分之一', 0.25),
                                ('三分之一', 1 / 3),
                                ('半屏', 0.5),
                                ('全屏', 1.0),
                              ])
                                ChoiceChip(
                                  key: ValueKey('danmaku-area-$value'),
                                  label: Text(label),
                                  selected: (_danmakuArea - value).abs() < 0.01,
                                  onSelected: (_) {
                                    apply(() => _danmakuArea = value);
                                    unawaited(
                                      widget.repository.setSetting(
                                        'video_danmaku_area',
                                        value.toString(),
                                      ),
                                    );
                                  },
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    _danmakuSliderRow(
                      label: '字号',
                      valueText: '${_danmakuFontSize.round()}',
                      value: _danmakuFontSize,
                      min: 12,
                      max: 28,
                      onChanged: (v) {
                        apply(() => _danmakuFontSize = v);
                        unawaited(
                          widget.repository.setSetting(
                            'video_danmaku_font',
                            v.toStringAsFixed(1),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    _armHide();
  }

  Widget _danmakuSliderRow({
    required String label,
    required String valueText,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double> onChanged,
  }) {
    return Row(
      children: [
        SizedBox(
          width: 52,
          child: Text(
            label,
            style: const TextStyle(color: Colors.white, fontSize: 16),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderThemeData(
              trackHeight: 3,
              activeTrackColor: Colors.white,
              inactiveTrackColor: Colors.white24,
              thumbColor: Colors.white,
              overlayColor: Colors.white24,
            ),
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              onChanged: onChanged,
            ),
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(
            valueText,
            textAlign: TextAlign.right,
            style: const TextStyle(color: Colors.white70),
          ),
        ),
      ],
    );
  }

  void _startPoller() {
    _poller?.cancel();
    _poller = Timer.periodic(const Duration(milliseconds: 500), (_) async {
      // 后台不轮询：surface 销毁后 snapshot 位置归 0，
      // 写回会冲掉进度并落盘（切屏回来从头）。
      if (_backgrounded) return;
      try {
        final snap = await _channel.invokeMapMethod<String, dynamic>(
          'snapshot',
          {'viewId': _viewId},
        );
        if (snap == null || !mounted) return;
        final wasPlaying = _playing;
        _position = Duration(
          milliseconds: (snap['positionMs'] as num?)?.toInt() ?? 0,
        );
        final dur = (snap['durationMs'] as num?)?.toInt() ?? 0;
        if (dur > 0) _duration = Duration(milliseconds: dur);
        _playing = snap['playing'] == true;
        _buffered =
            ((snap['bufferedPercent'] as num?)?.toDouble() ?? 0).clamp(0, 100) /
            100;
        // 缓冲误报防护：位置推进中不算缓冲；连续两轮才亮圈。
        final rawBuffering = snap['buffering'] == true;
        _bufferingPolls = rawBuffering ? _bufferingPolls + 1 : 0;
        final buffering = videoBufferingVisible(
          rawBuffering: rawBuffering,
          playing: _playing,
          positionMs: _position.inMilliseconds,
          lastPositionMs: _lastPolledPositionMs,
          consecutivePolls: _bufferingPolls,
        );
        _lastPolledPositionMs = _position.inMilliseconds;
        final bufferingChanged = buffering != _buffering;
        _buffering = buffering;
        if (bufferingChanged) _spinnerTick.value++;
        // 上下滑拖动中不刷新任何层：进度/字幕/整屏重建都会
        // 与 PageView 跟手动画抢帧（掉帧卡顿感）。光圈层
        // 拖动中隐藏、落位后由 ScrollEnd bump 恢复判定。
        if (_pageDragging) return;
        // 只局部刷新进度条/时间；字幕仅在行号变化时刷新，
        // 避免字幕模糊层每 500ms 重绘。
        _progressTick.value++;
        final idx = _subtitleIndex;
        if (idx != _lastSubtitleIndex) {
          _lastSubtitleIndex = idx;
          _subtitleTick.value++;
        }
        if (snap['error'] == true &&
            _error == null &&
            !_loading &&
            !_fallbackVisible) {
          // 原生（含 CENC 解密代理）播放失败：扩展给了
          // 自定义播放器页就回退可见播放，只回退一次。
          if (!_fallbackTried && _content?.fallbackHtml != null) {
            _fallbackTried = true;
            await _openFallbackHtml(_content!);
          } else {
            setState(() {
              _error = '视频播放失败，可重试或换一集';
              _playing = false;
              _showControls = true;
            });
          }
        } else if (wasPlaying != _playing) {
          // 只有播放图标变化才整屏刷新；缓冲光圈走局部
          // notifier，不整屏重建抢帧。
          setState(() {});
        }
        _onVideoSize(
          (snap['videoWidth'] as num?)?.toInt(),
          (snap['videoHeight'] as num?)?.toInt(),
        );
        if (snap['completed'] == true && _chapter + 1 < _metas.length) {
          await _loadChapter(_chapter + 1);
          return;
        }
        // 进度落库节流 5 秒（原每 500ms 写库抢主线程/IO）。
        if (DateTime.now().difference(_lastSaveAt).inSeconds >= 5) {
          _lastSaveAt = DateTime.now();
          _saveProgress();
        }
        _maybePrefetchNext();
      } catch (_) {}
    });
  }

  /// 缓冲充足后预取下一集地址进章节缓存（延后触发，
  /// 不与当前集初始缓冲抢带宽），切集直接命中不转圈。
  void _maybePrefetchNext() {
    if (_prefetchedNext || _fallbackVisible || _loading) return;
    if (_buffered < 0.5 && _position.inSeconds < 30) return;
    _scheduleNeighborPrefetch();
  }

  /// 预加载上下邻集地址进章节缓存：上下滑落位直接命中，
  /// 不现取转圈。延后 2 秒不抢当前集初始缓冲。
  void _scheduleNeighborPrefetch() {
    if (_prefetchedNext) return;
    _prefetchedNext = true;
    final forChapter = _chapter;
    _prefetchTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted || _fallbackVisible || _chapter != forChapter) return;
      for (final i in [forChapter - 1, forChapter + 1]) {
        if (i < 0 || i >= _metas.length) continue;
        final locator = _metas[i].locator;
        if (locator == null) continue;
        unawaited(
          ExtensionStore(widget.repository)
              .fetchChapterVideo(widget.book.id, locator)
              .then((_) {}, onError: (_) {}),
        );
      }
    });
  }

  void _saveProgress() {
    if (_switchedAway) return;
    unawaited(
      widget.repository
          .saveProgress(
            bookId: widget.book.id,
            chapterIndex: _chapter,
            blockIndex: 0,
            charOffset: _position.inMilliseconds,
            percent: _duration.inMilliseconds == 0
                ? 0
                : _position.inMilliseconds / _duration.inMilliseconds,
            finished: false,
          )
          .catchError((_) {}),
    );
  }

  void _armHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _playing && !_pageDragging) {
        setState(() => _showControls = false);
      }
    });
  }

  Future<void> _togglePlay() async {
    // 乐观更新：图标先变，通道后发（等通道回包才变图标
    // 点按/双击暂停显得不跟手）。
    final target = !_playing;
    setState(() => _playing = target);
    _armHide();
    try {
      await _channel.invokeMethod(target ? 'resume' : 'pause', {
        'viewId': _viewId,
      });
    } catch (_) {}
  }

  Future<void> _seekBy(int seconds) async {
    final target = _position + Duration(seconds: seconds);
    final clamped = target < Duration.zero ? Duration.zero : target;
    try {
      await _channel.invokeMethod('seek', {
        'viewId': _viewId,
        'positionMs': clamped.inMilliseconds,
      });
    } catch (_) {}
    _position = clamped;
    _progressTick.value++;
    _lastSubtitleIndex = -2;
    setState(() {
      _seekHint = seconds > 0 ? '+$seconds秒' : '$seconds秒';
    });
    _seekHintTimer?.cancel();
    _seekHintTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _seekHint = null);
    });
  }

  /// 返回：横屏时先回竖屏（不退出），竖屏才退出播放器。
  /// 系统返回手势/按键走 PopScope，顶栏返回钮走这里。
  void _handleBack() {
    if (_landscape) {
      setState(() => _landscape = false);
      _applyOrientation(false);
      _armHide();
      return;
    }
    Navigator.maybePop(context);
  }

  /// 长按画面临时 2 倍速，松手立即恢复原倍速、提示消失。
  /// 松手由 Listener 原始指针事件兜底（手势竞技场里
  /// onLongPressEnd 可能被横滑/双击抢走不回调，曾出现
  /// 长按一次提示常驻、再长按才消失）。
  Future<void> _setBoost(bool on) async {
    if (_boosting == on || _fallbackVisible) return;
    _boosting = on;
    _seekHintTimer?.cancel();
    if (mounted) setState(() => _seekHint = on ? '2.0× 快进中' : null);
    try {
      await _channel.invokeMethod('setSpeed', {
        'viewId': _viewId,
        'speed': on ? 2.0 : _speed,
      });
    } catch (_) {}
  }

  /// 右上角更多功能抽屉：书签/复制地址/重新取地址/切换来源/弹幕设置。
  Future<void> _openMore(String chapterTitle, String urlText) async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (_) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text(
                  '更多功能',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              if (urlText.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    urlText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.black54, fontSize: 12),
                  ),
                ),
              ListTile(
                dense: true,
                minTileHeight: 40,
                leading: const Icon(Icons.bookmark_add_outlined),
                title: const Text('加入书签'),
                onTap: () => Navigator.pop(context, 'bookmark'),
              ),
              ListTile(
                dense: true,
                minTileHeight: 40,
                leading: const Icon(Icons.copy_outlined),
                title: const Text('复制播放地址'),
                onTap: () => Navigator.pop(context, 'copy'),
              ),
              ListTile(
                dense: true,
                minTileHeight: 40,
                leading: const Icon(Icons.refresh),
                title: const Text('重新取地址'),
                onTap: () => Navigator.pop(context, 'refresh'),
              ),
              ListTile(
                key: const ValueKey('video-more-change-source'),
                dense: true,
                minTileHeight: 40,
                leading: const Icon(Icons.swap_horiz_rounded),
                title: const Text('切换来源'),
                onTap: () => Navigator.pop(context, 'change-source'),
              ),
              ListTile(
                dense: true,
                minTileHeight: 40,
                leading: const Icon(Icons.forum_outlined),
                title: const Text('弹幕设置'),
                onTap: () => Navigator.pop(context, 'danmaku'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'bookmark':
        await widget.repository.addBookmark(
          bookId: widget.book.id,
          chapterIndex: _chapter,
          blockIndex: _position.inSeconds,
          charOffset: _position.inMilliseconds,
          chapterTitle: chapterTitle,
          excerpt: chapterTitle,
        );
      case 'copy':
        await Clipboard.setData(ClipboardData(text: urlText));
      case 'refresh':
        await _loadChapter(_chapter, position: _position, forceRefresh: true);
      case 'danmaku':
        await _openDanmakuSettings();
      case 'change-source':
        await _openChangeSource();
    }
  }

  /// 换源：跨视频扩展搜同名同作者，抽屉选定后迁移进度/
  /// 书签/划线，以新来源重开播放页（同集保留播放位置与
  /// 横竖屏）。本地/在线视频明确提示。
  Future<void> _openChangeSource() async {
    if (widget.book.format != 'extension' ||
        parseExtensionBookId(widget.book.id) == null) {
      showMoliSnackBar(context, '本地视频不能换源');
      return;
    }
    ExtensionStore store;
    try {
      store = Provider.of<ExtensionStore>(context, listen: false);
    } catch (_) {
      store = ExtensionStore(widget.repository);
    }
    final chapter = _chapter;
    final positionMs = _position.inMilliseconds;
    final result = await showChangeSourceSheet(
      context,
      store: store,
      repository: widget.repository,
      book: widget.book,
      currentChapterIndex: chapter,
      currentChapterTitle: chapter >= 0 && chapter < _metas.length
          ? _metas[chapter].title
          : '',
      type: 'video',
    );
    if (result == null || !mounted) return;
    final newBook = await widget.repository.getBook(result.bookId);
    if (!mounted) return;
    if (newBook == null) {
      showMoliSnackBar(context, '换源后书籍记录不可用');
      return;
    }
    _switchedAway = true;
    await Navigator.of(context).pushReplacement(
      MoliPageRoute<void>(
        builder: (_) => VideoPlayerScreen(
          book: newBook,
          repository: widget.repository,
          initialChapter: result.chapterIndex,
          initialOffsetMs: result.chapterIndex == chapter ? positionMs : 0,
          initialLandscape: _landscape,
        ),
      ),
    );
  }

  Future<String?> _sniff(
    String page,
    Map<String, String> headers, {
    String? baseUrl,
  }) async {
    final completer = Completer<String?>();
    _sniffPending = completer;
    final web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) =>
              _sniffWeb?.runJavaScript(_scanScript).catchError((_) {}),
          onPageFinished: (_) =>
              _sniffWeb?.runJavaScript(_scanScript).catchError((_) {}),
          onNavigationRequest: (request) {
            final found = pickSniffedVideoUrl([request.url]);
            if (found != null) {
              _finishSniff(found);
              return NavigationDecision.prevent;
            }
            final uri = Uri.tryParse(request.url);
            // 自定义播放器页内部跳转（iframe/data/about/blob）放行，
            // 其解密脚本才能跑完并请求真实地址供嗅探。
            return (uri != null &&
                    const {
                      'http',
                      'https',
                      'data',
                      'about',
                      'blob',
                    }.contains(uri.scheme))
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
        ),
      )
      ..addJavaScriptChannel(
        'MoliSniff',
        onMessageReceived: (message) {
          try {
            final list = (jsonDecode(message.message) as List).map((e) => '$e');
            final found = pickSniffedVideoUrl(list);
            if (found != null) _finishSniff(found);
          } catch (_) {}
        },
      );
    if (mounted) setState(() => _sniffWeb = web);
    try {
      final playerHtml = decodeCustomPlayerHtml(page);
      if (playerHtml != null) {
        // data:text/html 自定义播放器：解码后直接加载 HTML，
        // 不能走 loadRequest（无 http scheme 会抛 Missing scheme）。
        await web.loadHtmlString(playerHtml, baseUrl: baseUrl);
      } else {
        await web.loadRequest(Uri.parse(page), headers: headers);
      }
    } catch (_) {
      // 加载失败按未嗅探到处理，错误短句提示，不铺屏原文。
      _finishSniff('');
      return null;
    }
    return completer.future.timeout(
      const Duration(seconds: 12),
      onTimeout: () => null,
    );
  }

  void _finishSniff(String url) {
    if (_sniffPending != null && !_sniffPending!.isCompleted) {
      _sniffPending!.complete(url);
    }
    if (mounted) setState(() => _sniffWeb = null);
  }

  /// 原生失败回退：用 fallbackHtml 打开可见自定义播放器。
  Future<void> _openFallbackHtml(VideoContent content) async {
    final html = content.fallbackHtml;
    if (html == null) return;
    _poller?.cancel();
    await _openFallback(
      VideoContent(
        headers: content.headers,
        duration: content.duration,
        lyrics: content.lyrics,
        subtitleUrl: content.subtitleUrl,
        webviewHtml: html,
        webviewBaseUrl: content.webviewBaseUrl,
        width: content.width,
        height: content.height,
        danmaku: content.danmaku,
        danmakuUrl: content.danmakuUrl,
      ),
    );
  }

  /// 打开可见 WebView 兜底全屏播放扩展自定义播放器。
  /// 期间继续嗅探（导航/资源/页面脚本），嗅到真实地址
  /// 立即切回原生播放器；ts 分片不触发切换。
  Future<void> _openFallback(VideoContent content) async {
    if (widget.debugContent != null) {
      // 测试环境无 WebView 平台实现：只显示兜底骨架截图。
      if (mounted) setState(() => _fallbackVisible = true);
      return;
    }
    final web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setNavigationDelegate(
        NavigationDelegate(
          // 自带解码/解密页永不切原生，不注入嗅探脚本抢帧。
          onPageStarted: (_) {
            if (!videoNeedsVisiblePlayer(content.webviewHtml)) {
              _fallbackWeb?.runJavaScript(_scanScript).catchError((_) {});
            }
          },
          onPageFinished: (_) {
            if (!videoNeedsVisiblePlayer(content.webviewHtml)) {
              _fallbackWeb?.runJavaScript(_scanScript).catchError((_) {});
            }
          },
          onNavigationRequest: (request) {
            final found = pickSniffedVideoUrl([request.url]);
            if (found != null &&
                videoFormatOf(found) != 'ts' &&
                !videoNeedsVisiblePlayer(content.webviewHtml)) {
              unawaited(_playSniffed(found, content));
              return NavigationDecision.prevent;
            }
            final uri = Uri.tryParse(request.url);
            return (uri != null &&
                    const {
                      'http',
                      'https',
                      'data',
                      'about',
                      'blob',
                    }.contains(uri.scheme))
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
        ),
      );
    unawaited(
      web.addJavaScriptChannel(
        'MoliSniff',
        onMessageReceived: (message) {
          try {
            final list = (jsonDecode(message.message) as List).map((e) => '$e');
            final found = pickSniffedVideoUrl(list);
            if (found != null &&
                videoFormatOf(found) != 'ts' &&
                !videoNeedsVisiblePlayer(content.webviewHtml)) {
              unawaited(_playSniffed(found, content));
            }
          } catch (_) {}
        },
      ),
    );
    if (mounted) {
      setState(() {
        _fallbackWeb = web;
        _fallbackVisible = true;
        _playing = false;
      });
    }
    final html = content.webviewHtml;
    if (html != null) {
      await web.loadHtmlString(html, baseUrl: content.webviewBaseUrl);
    } else {
      await web.loadRequest(
        Uri.parse(content.webviewUrl!),
        headers: content.headers,
      );
    }
  }

  /// 兜底期间嗅到真实地址：关可见 WebView，切原生播放。
  Future<void> _playSniffed(String found, VideoContent from) async {
    if (!_fallbackVisible) return;
    final content = VideoContent(
      url: found,
      headers: {
        ...from.headers,
        if (from.webviewUrl != null &&
            !from.headers.keys.any((k) => k.toLowerCase() == 'referer'))
          'Referer': from.webviewUrl!,
      },
      duration: from.duration,
      lyrics: from.lyrics,
      subtitleUrl: from.subtitleUrl,
      format: videoFormatOf(found),
      width: from.width,
      height: from.height,
    );
    if (mounted) {
      setState(() {
        _fallbackVisible = false;
        _fallbackWeb = null;
        _content = content;
        _error = null;
        _playing = true;
      });
    }
    _onVideoSize(content.width, content.height);
    if (_viewId >= 0) {
      try {
        await _channel.invokeMethod('play', {
          'viewId': _viewId,
          'url': found,
          'headers': content.headers,
          'positionMs': _position.inMilliseconds,
          'speed': _speed,
        });
      } catch (_) {}
    }
    _startPoller();
    _armHide();
  }

  static const _scanScript = r'''
(function(){
  function send(list){ try { MoliSniff.postMessage(JSON.stringify(list)); } catch(e) {} }
  function scan(){
    var out = [];
    document.querySelectorAll('video,source,iframe').forEach(function(el){
      var u = el.currentSrc || el.src || el.getAttribute('src');
      if (u) out.push(u);
    });
    try { performance.getEntriesByType('resource').forEach(function(r){ out.push(r.name); }); } catch(e) {}
    if (scanCount % 4 === 0) {
      var html = document.documentElement ? document.documentElement.innerHTML : '';
      var re = /https?:[^"'\s<>\\]+\.(?:mp4|webm|mkv|mov|m3u8|ts|3gp)(?:\?[^"'\s<>\\]*)?/gi;
      var m; while ((m = re.exec(html)) !== null && out.length < 80) out.push(m[0]);
    }
    if (out.length) send(out.slice(0, 80));
  }
  var scanCount = 0;
  scan();
  var n = 0;
  var iv = setInterval(function(){
    scanCount++;
    scan();
    if (++n === 4) {
      var btn = document.querySelector('[class*="play" i],[id*="play" i],button');
      if (btn) { try { btn.click(); } catch(e) {} }
    }
    if (n > 20) clearInterval(iv);
  }, 1000);
})();
''';

  int get _subtitleIndex {
    var idx = -1;
    for (var i = 0; i < _subtitles.length; i++) {
      if (_subtitles[i].time <= _position) {
        idx = i;
      } else {
        break;
      }
    }
    return idx;
  }

  Widget _subtitleThreeLines() {
    if (_subtitles.isEmpty) return const SizedBox.shrink();
    final idx = _subtitleIndex;
    String textAt(int i) =>
        (i >= 0 && i < _subtitles.length) ? _subtitles[i].text : '';
    Widget line(String text, {required bool current}) {
      final child = Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: current ? Colors.white : Colors.white54,
          fontSize: current ? 17 : 14,
          fontWeight: current ? FontWeight.w700 : FontWeight.w400,
          shadows: const [Shadow(color: Colors.black, blurRadius: 6)],
        ),
      );
      return SizedBox(
        height: current ? 26 : 22,
        child: current
            ? child
            : ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 1.6, sigmaY: 1.6),
                child: child,
              ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        line(textAt(idx - 1), current: false),
        line(textAt(idx), current: true),
        line(textAt(idx + 1), current: false),
      ],
    );
  }

  Future<void> _openContents() async {
    await showMoliSheet<void>(
      context: context,
      builder: (_) => ContentsSheet(
        metas: _metas,
        currentIndex: _chapter,
        repository: widget.repository,
        book: widget.book,
        chapterTitleAt: (i) => _metas[i].title,
        onSelectChapter: (i) => unawaited(_loadChapter(i)),
        onSelectBookmark: (b) => unawaited(
          _loadChapter(
            b.chapterIndex,
            position: Duration(milliseconds: b.charOffset),
          ),
        ),
        onSelectHighlight: (_) {},
      ),
    );
  }

  Future<void> _pickSpeed() async {
    final picked = await showMoliSheet<double>(
      context: context,
      builder: (_) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text(
                  '倍速',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              for (final v in [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0])
                ListTile(
                  title: Text(formatAudioSpeed(v)),
                  trailing: _speed == v ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(context, v),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null) return;
    _speed = picked;
    await widget.repository.setSetting(
      'video_speed:${widget.book.id}',
      '$picked',
    );
    try {
      await _channel.invokeMethod('setSpeed', {
        'viewId': _viewId,
        'speed': picked,
      });
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _pickQuality() async {
    final qualities = _content?.qualities ?? const [];
    if (qualities.isEmpty) return;
    final picked =
        await showMoliSheet<
          ({
            String label,
            String url,
            String? decryptScheme,
            String? decryptKey,
            String? decryptKid,
          })
        >(
          context: context,
          builder: (_) => SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
                    child: Text(
                      '画质',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  for (final q in qualities)
                    ListTile(
                      title: Text(q.label),
                      onTap: () => Navigator.pop(context, q),
                    ),
                ],
              ),
            ),
          ),
        );
    if (picked != null) {
      await _loadChapter(
        _chapter,
        position: _position,
        urlOverride: picked.url,
        overrideDecryptScheme: picked.decryptScheme,
        overrideDecryptKey: picked.decryptKey,
        overrideDecryptKid: picked.decryptKid,
      );
    }
  }

  Widget _centerButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    double size = 52,
    bool primary = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black.withValues(alpha: primary ? 0.55 : 0.35),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(
              icon,
              size: primary ? 40 : 28,
              color: onPressed == null ? Colors.white38 : Colors.white,
            ),
          ),
        ),
      ),
    );
  }

  /// 黑底白图标按钮（不用胶囊白蓝）。
  Widget _plainIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      icon: Icon(icon, color: Colors.white),
      tooltip: tooltip,
      onPressed: onPressed,
    );
  }

  /// 顶部书名+章节白字（长名可左右滑，短名居中）。
  Widget _titleBlock(String chapterTitle) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ScrollText(
          text: widget.book.title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w700,
            shadows: [Shadow(color: Colors.black, blurRadius: 6)],
          ),
        ),
        _ScrollText(
          text: chapterTitle,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 12,
            shadows: [Shadow(color: Colors.black, blurRadius: 6)],
          ),
        ),
      ],
    );
  }

  /// 松手即判点按：位移小、时长短才算点按（上下滑切集/
  /// 横滑进度/长按倍速不误触）。单击立即切换菜单（不等
  /// 双击超时，竖横屏都跟手灵敏）；320ms 内第二下视为
  /// 双击暂停/播放。
  void _handleTapUp(Offset position) {
    final downPos = _tapDownPos;
    final downAt = _tapDownAt;
    _tapDownPos = null;
    _tapDownAt = null;
    if (downPos == null || downAt == null || _boosting) return;
    if ((position - downPos).distance > 20) return;
    if (DateTime.now().difference(downAt).inMilliseconds > 300) return;
    final now = DateTime.now();
    final isDouble =
        _lastTapAt != null && now.difference(_lastTapAt!).inMilliseconds <= 320;
    _lastTapAt = isDouble ? null : now;
    if (isDouble) {
      // 双击暂停/播放，不再快进退（快进退用中央按钮/横滑）。
      // 第一下已切换菜单，第二下切回后按播放态定显隐：
      // 暂停亮菜单，播放隐菜单。
      final willPlay = !_playing;
      unawaited(_togglePlay());
      setState(() => _showControls = !willPlay);
    } else {
      setState(() => _showControls = !_showControls);
    }
    _armHide();
  }

  /// 每页手势：点按菜单/双击快进退/长按倍速/横滑进度；
  /// 竖滑交给 PageView 跟手切集（手势在页内，滚动祖先
  /// 同收指针，方向竞技场分工不冲突）。
  Widget _pageGesture(Widget child) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) {
        _tapDownPos = event.position;
        _tapDownAt = DateTime.now();
      },
      onPointerUp: (event) {
        _setBoost(false);
        _handleTapUp(event.position);
      },
      onPointerCancel: (_) {
        _setBoost(false);
        _tapDownPos = null;
        _tapDownAt = null;
      },
      child: GestureDetector(
        key: const ValueKey('video-gesture-layer'),
        behavior: HitTestBehavior.translucent,
        onLongPressStart: (_) => _setBoost(true),
        onLongPressEnd: (_) => _setBoost(false),
        onLongPressCancel: () => _setBoost(false),
        onHorizontalDragEnd: (details) {
          final v = details.primaryVelocity ?? 0;
          if (v.abs() > 200) _seekBy(v > 0 ? 15 : -15);
        },
        child: child,
      ),
    );
  }

  /// 当前集真画面（contain 最大化居中）。
  Widget _videoSurface() {
    return ColoredBox(
      color: Colors.black,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final surfaceSize = videoContainSize(
            Size(constraints.maxWidth, constraints.maxHeight),
            _videoWidth,
            _videoHeight,
          );
          return Center(
            child: SizedBox(
              key: const ValueKey('video-surface'),
              width: surfaceSize.width,
              height: surfaceSize.height,
              child: widget.debugContent == null && _content?.url == null
                  ? const ColoredBox(color: Colors.black)
                  : widget.debugContent != null
                  ? Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          colors: [Color(0xFF334155), Color(0xFF0F766E)],
                        ),
                      ),
                      alignment: Alignment.center,
                      child: const Icon(
                        Icons.movie,
                        color: Colors.white24,
                        size: 96,
                      ),
                    )
                  : AndroidView(
                      key: _surfaceViewKey,
                      viewType: 'moli/video_view',
                      onPlatformViewCreated: (id) {
                        _viewId = id;
                        final url = _content?.url;
                        if (url != null && !_backgrounded) {
                          _channel
                              .invokeMethod('play', {
                                'viewId': id,
                                'url': url,
                                'headers': _content!.headers,
                                'positionMs': _position.inMilliseconds,
                                'speed': _speed,
                                'decryptScheme': _content!.decryptScheme ?? '',
                                'decryptKey': _content!.decryptKey ?? '',
                                'decryptKid': _content!.decryptKid ?? '',
                              })
                              .catchError((_) {});
                        }
                      },
                    ),
            ),
          );
        },
      ),
    );
  }

  /// 邻集预加载页：封面铺满+集名，上下滑时跟指滑入；
  /// 地址已预取，落位切集直接播。只建封面不建第二个
  /// 解码器，避免双解码抢资源掉帧。
  Widget _neighborPoster(int index) {
    final title = index < _metas.length ? _metas[index].title : '';
    return RepaintBoundary(
      child: Stack(
        key: ValueKey('video-neighbor-$index'),
        fit: StackFit.expand,
        children: [
          if (_coverBytes != null)
            // 限解码宽：封面原图全尺寸解码在拖动首帧抢帧。
            Image.memory(_coverBytes!, fit: BoxFit.cover, cacheWidth: 720)
          else
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFF1E293B), Color(0xFF0F766E)],
                ),
              ),
            ),
          Container(color: Colors.black.withValues(alpha: 0.45)),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.play_circle_outline,
                  color: Colors.white70,
                  size: 64,
                ),
                const SizedBox(height: 14),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      shadows: [Shadow(color: Colors.black, blurRadius: 8)],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.paddingOf(context);
    final chapterTitle = _metas.isEmpty ? '' : _metas[_chapter].title;
    final urlText =
        _content?.url ??
        _content?.webviewUrl ??
        (_content?.webviewHtml != null ? '自定义播放器页' : '');
    final controlsVisible = _showControls || !_playing;
    _syncBars(controlsVisible || _loading || _error != null);
    return PopScope(
      // 横屏系统返回先回竖屏不退出；竖屏正常退出。
      canPop: !_landscape,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _landscape) _handleBack();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (_fallbackVisible) ...[
              // 可见 WebView 兜底：扩展自定义播放器全屏播放。
              if (_fallbackWeb != null)
                WebViewWidget(controller: _fallbackWeb!)
              else
                Container(
                  color: Colors.black,
                  alignment: Alignment.center,
                  child: const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.web_asset, color: Colors.white24, size: 96),
                      SizedBox(height: 12),
                      Text(
                        '自定义播放器',
                        style: TextStyle(color: Colors.white70, fontSize: 16),
                      ),
                    ],
                  ),
                ),
              Positioned(
                top: insets.top + 10,
                left: 16,
                right: 16,
                child: Row(
                  children: [
                    _plainIconButton(
                      icon: Icons.arrow_back,
                      tooltip: '返回',
                      onPressed: _handleBack,
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: _titleBlock(chapterTitle)),
                    const SizedBox(width: 8),
                    _plainIconButton(
                      icon: Icons.refresh,
                      tooltip: '重新取地址',
                      onPressed: () => _loadChapter(
                        _chapter,
                        position: _position,
                        forceRefresh: true,
                      ),
                    ),
                  ],
                ),
              ),
            ] else ...[
              // 上下滑画面跟手：竖向 PageView 当前集真画面、
              // 邻集预加载封面页，拖动跟指滑入，落位切集；
              // 邻集地址已预取进缓存，落位直接播不转圈。
              NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  if (n is ScrollStartNotification && n.dragDetails != null) {
                    _pageDragging = true;
                    _spinnerTick.value++;
                  } else if (n is ScrollEndNotification) {
                    _pageDragging = false;
                    _spinnerTick.value++;
                  }
                  return false;
                },
                child: PageView.builder(
                  key: const ValueKey('video-page-view'),
                  controller: _pageController,
                  scrollDirection: Axis.vertical,
                  // 预建上下邻集页：拖动首帧不再现建海报页
                  // （解码/布局抢帧，上下滑掉帧）。
                  allowImplicitScrolling: true,
                  itemCount: _metas.isEmpty ? 1 : _metas.length,
                  onPageChanged: (index) {
                    if (index != _chapter) unawaited(_loadChapter(index));
                  },
                  itemBuilder: (context, index) => _pageGesture(
                    index == _chapter
                        ? _videoSurface()
                        : _neighborPoster(index),
                  ),
                ),
              ),
              // 上下渐变遮罩：控件浮在画面上也清晰。
              IgnorePointer(
                child: RepaintBoundary(
                  child: AnimatedOpacity(
                    opacity: controlsVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 220),
                    child: Column(
                      children: [
                        Container(
                          height: insets.top + 130,
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Color(0x99000000), Color(0x00000000)],
                            ),
                          ),
                        ),
                        const Spacer(),
                        Container(
                          height: insets.bottom + 220,
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [Color(0xB3000000), Color(0x00000000)],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (_sniffWeb != null)
                Positioned(
                  left: 0,
                  top: 0,
                  width: 1,
                  height: 1,
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: 0.01,
                      child: WebViewWidget(controller: _sniffWeb!),
                    ),
                  ),
                ),
              // 全页唯一光圈层：加载/切集/缓冲共用同一组件，
              // 接力不重挂动画不跳；文字槽位固定高度，提示
              // 出现/消失不挪动光圈中心。
              ValueListenableBuilder<int>(
                valueListenable: _spinnerTick,
                builder: (context, _, _) {
                  if (!_spinnerVisible) return const SizedBox.shrink();
                  final showText =
                      _loading &&
                      _content?.url == null &&
                      widget.debugContent == null;
                  return IgnorePointer(
                    child: Center(
                      child: Column(
                        key: const ValueKey('video-spinner'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const MoliPageSpinner(color: Colors.white),
                          const SizedBox(height: 14),
                          SizedBox(
                            height: 18,
                            child: showText
                                ? const Text(
                                    '加载中…',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                    ),
                                  )
                                : null,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              if (_error != null && !_loading)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.error_outline,
                          color: Colors.white70,
                          size: 52,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _error!,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 18),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: const BorderSide(color: Colors.white54),
                              ),
                              onPressed: () => _loadChapter(
                                _chapter,
                                position: _position,
                                forceRefresh: true,
                              ),
                              icon: const Icon(Icons.refresh, size: 18),
                              label: const Text('重试'),
                            ),
                            const SizedBox(width: 12),
                            OutlinedButton(
                              onPressed: _handleBack,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: const BorderSide(color: Colors.white54),
                              ),
                              child: const Text('返回'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              if (_seekHint != null)
                Positioned(
                  top: insets.top + 120,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Text(
                      _seekHint!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        shadows: [Shadow(color: Colors.black, blurRadius: 8)],
                      ),
                    ),
                  ),
                ),
              if (_danmakuOn && _danmaku.isNotEmpty && !_fallbackVisible)
                Positioned(
                  // 避开顶栏标题与底部进度/功能行；区域按所选
                  // 比例（1/4、1/3、1/2、全屏）从画面区顶部起。
                  top: insets.top + 64,
                  left: 0,
                  right: 0,
                  height:
                      (MediaQuery.sizeOf(context).height -
                              insets.top -
                              64 -
                              insets.bottom -
                              118)
                          .clamp(0.0, double.infinity) *
                      _danmakuArea,
                  child: IgnorePointer(
                    child: DanmakuOverlay(
                      items: _danmaku,
                      position: _position,
                      playing: _playing,
                      speed: _speed,
                      opacity: _danmakuOpacity,
                      fontSize: _danmakuFontSize,
                    ),
                  ),
                ),
              Positioned(
                left: 16,
                right: 16,
                bottom: insets.bottom + 205,
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: ValueListenableBuilder<int>(
                      valueListenable: _subtitleTick,
                      builder: (_, _, _) => _subtitleThreeLines(),
                    ),
                  ),
                ),
              ),
              IgnorePointer(
                ignoring: !controlsVisible,
                child: AnimatedOpacity(
                  key: const ValueKey('video-controls'),
                  opacity: controlsVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 220),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Positioned(
                        top: insets.top + 10,
                        left: 16,
                        right: 16,
                        child: Row(
                          children: [
                            _plainIconButton(
                              icon: Icons.arrow_back,
                              tooltip: '返回',
                              onPressed: _handleBack,
                            ),
                            const SizedBox(width: 8),
                            Expanded(child: _titleBlock(chapterTitle)),
                            const SizedBox(width: 8),
                            _plainIconButton(
                              icon: Icons.more_vert,
                              tooltip: '更多功能',
                              onPressed: () => _openMore(chapterTitle, urlText),
                            ),
                          ],
                        ),
                      ),
                      if (!_loading && _error == null)
                        Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _centerButton(
                                icon: Icons.skip_previous,
                                tooltip: '上一集',
                                size: 48,
                                onPressed: _chapter > 0
                                    ? () => _loadChapter(_chapter - 1)
                                    : null,
                              ),
                              const SizedBox(width: 14),
                              _centerButton(
                                icon: Icons.replay_10,
                                tooltip: '快退10秒',
                                onPressed: () => _seekBy(-10),
                              ),
                              const SizedBox(width: 18),
                              _centerButton(
                                icon: _playing ? Icons.pause : Icons.play_arrow,
                                tooltip: _playing ? '暂停' : '播放',
                                size: 72,
                                primary: true,
                                onPressed: _togglePlay,
                              ),
                              const SizedBox(width: 18),
                              _centerButton(
                                icon: Icons.forward_10,
                                tooltip: '快进10秒',
                                onPressed: () => _seekBy(10),
                              ),
                              const SizedBox(width: 14),
                              _centerButton(
                                icon: Icons.skip_next,
                                tooltip: '下一集',
                                size: 48,
                                onPressed: _chapter + 1 < _metas.length
                                    ? () => _loadChapter(_chapter + 1)
                                    : null,
                              ),
                            ],
                          ),
                        ),
                      Positioned(
                        left: 16,
                        right: 16,
                        bottom: insets.bottom + 14,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ValueListenableBuilder<int>(
                              valueListenable: _progressTick,
                              builder: (_, _, _) => Row(
                                children: [
                                  Text(
                                    formatAudioTime(_position),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                  Expanded(
                                    child: SliderTheme(
                                      data: SliderTheme.of(context).copyWith(
                                        trackHeight: 3,
                                        activeTrackColor: Colors.white,
                                        secondaryActiveTrackColor:
                                            Colors.white38,
                                        inactiveTrackColor: Colors.white24,
                                        thumbColor: Colors.white,
                                        thumbShape: const RoundSliderThumbShape(
                                          enabledThumbRadius: 7,
                                        ),
                                        overlayShape:
                                            const RoundSliderOverlayShape(
                                              overlayRadius: 16,
                                            ),
                                      ),
                                      child: Slider(
                                        value: _duration.inMilliseconds == 0
                                            ? 0
                                            : (_position.inMilliseconds /
                                                      _duration.inMilliseconds)
                                                  .clamp(0.0, 1.0),
                                        secondaryTrackValue: _buffered.clamp(
                                          0.0,
                                          1.0,
                                        ),
                                        onChanged: (v) {
                                          final target = Duration(
                                            milliseconds:
                                                (_duration.inMilliseconds * v)
                                                    .round(),
                                          );
                                          _position = target;
                                          _progressTick.value++;
                                          _armHide();
                                        },
                                        onChangeEnd: (v) async {
                                          final target = Duration(
                                            milliseconds:
                                                (_duration.inMilliseconds * v)
                                                    .round(),
                                          );
                                          try {
                                            await _channel.invokeMethod(
                                              'seek',
                                              {
                                                'viewId': _viewId,
                                                'positionMs':
                                                    target.inMilliseconds,
                                              },
                                            );
                                          } catch (_) {}
                                        },
                                      ),
                                    ),
                                  ),
                                  Text(
                                    formatAudioTime(_duration),
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 13,
                                      fontFeatures: [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 6),
                            SizedBox(
                              key: const ValueKey('video-function-row'),
                              height: 56,
                              child: Row(
                                children: [
                                  _CapsuleButton(
                                    icon: Icons.playlist_play,
                                    label: '选集',
                                    onPressed: _openContents,
                                  ),
                                  _CapsuleButton(
                                    icon: Icons.speed,
                                    label: formatAudioSpeed(_speed),
                                    onPressed: _pickSpeed,
                                  ),
                                  if ((_content?.qualities ?? const [])
                                      .isNotEmpty)
                                    _CapsuleButton(
                                      icon: Icons.high_quality_outlined,
                                      label: '画质',
                                      onPressed: _pickQuality,
                                    ),
                                  _CapsuleButton(
                                    icon: Icons.screen_rotation_alt_outlined,
                                    label: _orientationLabel,
                                    onPressed: _cycleOrientation,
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
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ScrollText extends StatelessWidget {
  const _ScrollText({required this.text, required this.style});
  final String text;
  final TextStyle style;
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: constraints.maxWidth),
          child: Text(
            text,
            maxLines: 1,
            textAlign: TextAlign.center,
            style: style,
          ),
        ),
      ),
    );
  }
}

class _CapsuleButton extends StatelessWidget {
  const _CapsuleButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(28),
          onTap: onPressed,
          child: SizedBox(
            height: 44,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 19, color: Colors.white),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
