import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../data/library_repository.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_sheet.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_store.dart';
import 'audio_player_screen.dart' show formatAudioSpeed, formatAudioTime;
import 'contents_sheet.dart';

/// 视频容器：成熟播放器共性融入茉莉胶囊体系——全屏黑底、
/// 点按呼出/隐藏菜单、双击左右快退/快进10秒、横滑进度、
/// 倍速/选集/画质、字幕三行（上灰模糊/中白/下灰模糊，
/// 无字幕不显示）、断点续播、WebView 嗅探后原生 VideoView
/// 播放（mp4/webm/m3u8 等，headers 带 Referer/UA）。
/// 按视频宽高比自动横竖屏：宽明显大于高→横屏(true)，
/// 高明显大于宽→竖屏(false)，接近方形/未知→null 保持当前。
bool? videoAutoLandscape(int? width, int? height) {
  if (width == null || height == null || width <= 0 || height <= 0) {
    return null;
  }
  if (width >= height * 1.05) return true;
  if (height >= width * 1.05) return false;
  return null;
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
  });
  final Book book;
  final LibraryRepository repository;
  final int? initialChapter;
  final int? initialOffsetMs;
  final VideoContent? debugContent;
  final List<ChapterMeta>? debugMetas;

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  static const _channel = MethodChannel('com.moli.reader/video');
  List<ChapterMeta> _metas = const [];
  int _chapter = 0;
  VideoContent? _content;
  List<AudioLyricLine> _subtitles = const [];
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

  /// 横竖屏：null=自动（按视频宽高比），true=手动横屏，false=手动竖屏。
  bool? _manualLandscape;
  bool? _appliedLandscape;
  int? _videoWidth;
  int? _videoHeight;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _init();
  }

  @override
  void dispose() {
    _poller?.cancel();
    _hideTimer?.cancel();
    _saveProgress();
    _channel.invokeMethod('stop', {'viewId': _viewId}).catchError((_) {});
    // 退出恢复自由方向，不把横屏带到其它页面。
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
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

  /// 收到视频尺寸（扩展声明或原生实际尺寸）：自动模式下切横竖屏，
  /// 手动覆盖时只记录不切换。
  void _onVideoSize(int? width, int? height) {
    if (width == null || height == null || width <= 0 || height <= 0) return;
    _videoWidth = width;
    _videoHeight = height;
    if (_manualLandscape != null) return;
    final auto = videoAutoLandscape(width, height);
    if (auto != null) _applyOrientation(auto);
  }

  /// 方向按钮三档循环：自动 → 横屏 → 竖屏 → 自动。
  void _cycleOrientation() {
    setState(() {
      if (_manualLandscape == null) {
        _manualLandscape = true;
      } else if (_manualLandscape == true) {
        _manualLandscape = false;
      } else {
        _manualLandscape = null;
      }
    });
    final manual = _manualLandscape;
    if (manual != null) {
      _applyOrientation(manual);
    } else {
      final auto = videoAutoLandscape(_videoWidth, _videoHeight);
      if (auto != null) _applyOrientation(auto);
    }
    _armHide();
  }

  String get _orientationLabel =>
      _manualLandscape == null ? '自动' : (_manualLandscape! ? '横屏' : '竖屏');

  Future<void> _init() async {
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
  }) async {
    if (_metas.isEmpty) {
      setState(() {
        _loading = false;
        _error = '这部视频暂无选集';
      });
      return;
    }
    _chapter = index.clamp(0, _metas.length - 1);
    setState(() {
      _loading = true;
      _error = null;
      _position = position;
      _duration = Duration.zero;
      _subtitles = const [];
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
      if (content.needsWebViewSniff) {
        final found = await _sniff(content.webviewUrl!, content.headers);
        if (found == null) {
          throw const ExtensionException('播放页未嗅探到视频地址');
        }
        content = VideoContent(
          url: found,
          headers: {...content.headers, 'Referer': content.webviewUrl!},
          duration: content.duration,
          lyrics: content.lyrics,
          subtitleUrl: content.subtitleUrl,
          format: videoFormatOf(found),
          width: content.width,
          height: content.height,
        );
      }
      _content = content;
      _videoWidth = null;
      _videoHeight = null;
      _onVideoSize(content.width, content.height);
      _subtitles = content.lyrics;
      if (content.duration != null) _duration = content.duration!;
      if (_subtitles.isEmpty) unawaited(_fetchSubtitles(_chapter));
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
      if (url != null && _viewId >= 0) {
        await _channel.invokeMethod('play', {
          'viewId': _viewId,
          'url': url,
          'headers': content.headers,
          'positionMs': position.inMilliseconds,
          'speed': _speed,
        });
        _playing = true;
      }
      _startPoller();
      _armHide();
    } on MissingPluginException {
      // 测试环境无原生通道：保留内容供截图验证。
      _playing = false;
    } catch (e) {
      _error = '$e';
    } finally {
      if (mounted) setState(() => _loading = false);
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

  void _startPoller() {
    _poller?.cancel();
    _poller = Timer.periodic(const Duration(milliseconds: 500), (_) async {
      try {
        final snap = await _channel.invokeMapMethod<String, dynamic>(
          'snapshot',
          {'viewId': _viewId},
        );
        if (snap == null || !mounted) return;
        setState(() {
          _position = Duration(
            milliseconds: (snap['positionMs'] as num?)?.toInt() ?? 0,
          );
          final dur = (snap['durationMs'] as num?)?.toInt() ?? 0;
          if (dur > 0) _duration = Duration(milliseconds: dur);
          _playing = snap['playing'] == true;
        });
        _onVideoSize(
          (snap['videoWidth'] as num?)?.toInt(),
          (snap['videoHeight'] as num?)?.toInt(),
        );
        if (snap['completed'] == true && _chapter + 1 < _metas.length) {
          await _loadChapter(_chapter + 1);
        }
        _saveProgress();
      } catch (_) {}
    });
  }

  void _saveProgress() {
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
      if (mounted && _playing) setState(() => _showControls = false);
    });
  }

  Future<void> _togglePlay() async {
    try {
      await _channel.invokeMethod(_playing ? 'pause' : 'resume', {
        'viewId': _viewId,
      });
    } catch (_) {}
    setState(() => _playing = !_playing);
    _armHide();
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
    setState(() => _position = clamped);
  }

  Future<String?> _sniff(String page, Map<String, String> headers) async {
    final completer = Completer<String?>();
    _sniffPending = completer;
    final web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) =>
              _sniffWeb?.runJavaScript(_scanScript).catchError((_) {}),
          onNavigationRequest: (request) {
            final found = pickSniffedVideoUrl([request.url]);
            if (found != null) {
              _finishSniff(found);
              return NavigationDecision.prevent;
            }
            final uri = Uri.tryParse(request.url);
            return (uri != null &&
                    (uri.scheme == 'http' || uri.scheme == 'https'))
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
    await web.loadRequest(Uri.parse(page), headers: headers);
    return completer.future.timeout(
      const Duration(seconds: 28),
      onTimeout: () => null,
    );
  }

  void _finishSniff(String url) {
    if (_sniffPending != null && !_sniffPending!.isCompleted) {
      _sniffPending!.complete(url);
    }
    if (mounted) setState(() => _sniffWeb = null);
  }

  static const _scanScript = r'''
(function(){
  function send(list){ try { MoliSniff.postMessage(JSON.stringify(list)); } catch(e) {} }
  function scan(){
    var out = [];
    document.querySelectorAll('video,source').forEach(function(el){
      var u = el.currentSrc || el.src || el.getAttribute('src');
      if (u) out.push(u);
    });
    try { performance.getEntriesByType('resource').forEach(function(r){ out.push(r.name); }); } catch(e) {}
    var html = document.documentElement ? document.documentElement.innerHTML : '';
    var re = /https?:[^"'\s<>\\]+\.(?:mp4|webm|mkv|mov|m3u8|ts|3gp)(?:\?[^"'\s<>\\]*)?/gi;
    var m; while ((m = re.exec(html)) !== null) out.push(m[0]);
    if (out.length) send(out);
  }
  scan();
  var n = 0;
  var iv = setInterval(function(){
    scan();
    if (++n === 6) {
      var btn = document.querySelector('[class*="play" i],[id*="play" i],button');
      if (btn) { try { btn.click(); } catch(e) {} }
    }
    if (n > 40) clearInterval(iv);
  }, 500);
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final v in [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0])
              ListTile(
                title: Text(formatAudioSpeed(v)),
                trailing: _speed == v ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(context, v),
              ),
          ],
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
    final picked = await showMoliSheet<String>(
      context: context,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final q in qualities)
              ListTile(
                title: Text(q.label),
                onTap: () => Navigator.pop(context, q.url),
              ),
          ],
        ),
      ),
    );
    if (picked != null) {
      await _loadChapter(_chapter, position: _position, urlOverride: picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final insets = MediaQuery.paddingOf(context);
    final chapterTitle = _metas.isEmpty ? '' : _metas[_chapter].title;
    final urlText = _content?.url ?? _content?.webviewUrl ?? '';
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onTap: () {
              setState(() => _showControls = !_showControls);
              _armHide();
            },
            onDoubleTapDown: (details) {
              final width = MediaQuery.sizeOf(context).width;
              _seekBy(details.globalPosition.dx < width / 2 ? -10 : 10);
            },
            onHorizontalDragEnd: (details) {
              final v = details.primaryVelocity ?? 0;
              if (v.abs() > 200) _seekBy(v > 0 ? 15 : -15);
            },
            child: widget.debugContent != null
                ? Container(
                    color: const Color(0xFF1B2A4A),
                    alignment: Alignment.center,
                    child: const Icon(
                      Icons.movie,
                      color: Colors.white24,
                      size: 96,
                    ),
                  )
                : AndroidView(
                    viewType: 'moli/video_view',
                    onPlatformViewCreated: (id) {
                      _viewId = id;
                      final url = _content?.url;
                      if (url != null) {
                        _channel
                            .invokeMethod('play', {
                              'viewId': id,
                              'url': url,
                              'headers': _content!.headers,
                              'positionMs': _position.inMilliseconds,
                              'speed': _speed,
                            })
                            .catchError((_) {});
                      }
                    },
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
          if (_loading)
            const Center(child: CircularProgressIndicator(color: Colors.white)),
          if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ),
          Positioned(
            left: 16,
            right: 16,
            bottom: insets.bottom + 205,
            child: _subtitleThreeLines(),
          ),
          if (_showControls) ...[
            Positioned(
              top: insets.top + 10,
              left: 16,
              right: 16,
              child: Row(
                children: [
                  MoliFloatingButton(
                    icon: Icons.arrow_back,
                    tooltip: '返回',
                    onPressed: () => Navigator.maybePop(context),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: MoliFloatingCapsule(
                      height: 48,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _ScrollText(
                            text: widget.book.title,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          _ScrollText(
                            text: chapterTitle,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  MoliFloatingButton(
                    icon: Icons.more_vert,
                    tooltip: '更多功能',
                    onPressed: () async {
                      await widget.repository.addBookmark(
                        bookId: widget.book.id,
                        chapterIndex: _chapter,
                        blockIndex: _position.inSeconds,
                        charOffset: _position.inMilliseconds,
                        chapterTitle: chapterTitle,
                        excerpt: chapterTitle,
                      );
                    },
                  ),
                ],
              ),
            ),
            Positioned(
              top: insets.top + 66,
              left: 72,
              right: 72,
              child: MoliFloatingCapsule(
                height: 36,
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.copy, size: 16),
                      tooltip: '复制地址',
                      onPressed: () =>
                          Clipboard.setData(ClipboardData(text: urlText)),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Text(
                          urlText,
                          maxLines: 1,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.refresh, size: 16),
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
            ),
            Positioned(
              left: 16,
              right: 16,
              bottom: insets.bottom + 14,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        formatAudioTime(_position),
                        style: const TextStyle(color: Colors.white),
                      ),
                      Expanded(
                        child: Slider(
                          value: _duration.inMilliseconds == 0
                              ? 0
                              : (_position.inMilliseconds /
                                        _duration.inMilliseconds)
                                    .clamp(0.0, 1.0),
                          onChanged: (v) {
                            final target = Duration(
                              milliseconds: (_duration.inMilliseconds * v)
                                  .round(),
                            );
                            setState(() => _position = target);
                          },
                          onChangeEnd: (v) async {
                            final target = Duration(
                              milliseconds: (_duration.inMilliseconds * v)
                                  .round(),
                            );
                            try {
                              await _channel.invokeMethod('seek', {
                                'viewId': _viewId,
                                'positionMs': target.inMilliseconds,
                              });
                            } catch (_) {}
                          },
                        ),
                      ),
                      Text(
                        formatAudioTime(_duration),
                        style: const TextStyle(color: Colors.white),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        icon: const Icon(
                          Icons.skip_previous,
                          color: Colors.white,
                          size: 34,
                        ),
                        tooltip: '上一集',
                        onPressed: _chapter > 0
                            ? () => _loadChapter(_chapter - 1)
                            : null,
                      ),
                      IconButton(
                        icon: Icon(
                          _playing ? Icons.pause_circle : Icons.play_circle,
                          color: Colors.white,
                          size: 56,
                        ),
                        tooltip: _playing ? '暂停' : '播放',
                        onPressed: _togglePlay,
                      ),
                      IconButton(
                        icon: const Icon(
                          Icons.skip_next,
                          color: Colors.white,
                          size: 34,
                        ),
                        tooltip: '下一集',
                        onPressed: _chapter + 1 < _metas.length
                            ? () => _loadChapter(_chapter + 1)
                            : null,
                      ),
                    ],
                  ),
                  MoliFloatingCapsule(
                    key: const ValueKey('video-function-capsule'),
                    height: 56,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      children: [
                        _CapsuleButton(label: '选集', onPressed: _openContents),
                        _CapsuleButton(
                          label: formatAudioSpeed(_speed),
                          onPressed: _pickSpeed,
                        ),
                        if ((_content?.qualities ?? const []).isNotEmpty)
                          _CapsuleButton(label: '画质', onPressed: _pickQuality),
                        _CapsuleButton(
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
        ],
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
  const _CapsuleButton({required this.label, required this.onPressed});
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
            child: Center(
              child: Text(
                label,
                maxLines: 1,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
