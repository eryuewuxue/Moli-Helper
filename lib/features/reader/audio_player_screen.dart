import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/library_repository.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../../widgets/moli_spinner.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_store.dart';
import 'contents_sheet.dart';
import 'tts_engine.dart';

String formatAudioTime(Duration d) {
  final s = d.inSeconds.clamp(0, 359999);
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// 音频播放控制器（全局单例，迷你条与播放页共用）。
/// 原生前台服务 MediaPlayer 播放，Dart 轮询 snapshot；
/// 章节无缝：剩余 <60 秒预解析下一章地址，播完自动接。
/// 进度章+毫秒落库（progress.charOffset=毫秒），断点续播。
class AudioPlayerController extends ChangeNotifier {
  AudioPlayerController._();
  static final instance = AudioPlayerController._();

  @visibleForTesting
  AudioPlayerController.testing();

  static const _channel = MethodChannel('com.moli.reader/audio');

  Book? book;
  LibraryRepository? repository;
  List<ChapterMeta> metas = const [];
  int chapter = 0;
  String state = 'idle'; // idle|preparing|playing|paused|completed|error
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  double speed = 1.0;
  String? error;
  AudioContent? content;
  bool loading = false;

  /// 自动字幕：默认开启、可关闭，持久化 audio_auto_subtitles。
  bool autoSubtitles = true;
  List<AudioLyricLine> subtitleLines = const [];
  String? subtitleStatus;
  List<AudioLyricLine> get effectiveSubtitles =>
      content?.lyrics.isNotEmpty == true ? content!.lyrics : subtitleLines;
  int get currentSubtitleIndex {
    var index = -1;
    for (var i = 0; i < effectiveSubtitles.length; i++) {
      if (effectiveSubtitles[i].time <= position) index = i;
    }
    return index;
  }

  String? get currentSubtitle {
    if (!autoSubtitles) return null;
    final i = currentSubtitleIndex;
    return i >= 0 ? effectiveSubtitles[i].text : null;
  }

  String? get previousSubtitle {
    final i = currentSubtitleIndex;
    return i > 0 ? effectiveSubtitles[i - 1].text : null;
  }

  String? get nextSubtitle {
    final i = currentSubtitleIndex;
    return i + 1 < effectiveSubtitles.length
        ? effectiveSubtitles[i + 1].text
        : null;
  }

  /// 睡眠定时：截止时间 / 本章结束。
  DateTime? sleepDeadline;
  bool sleepAtChapterEnd = false;

  Timer? _poller;
  Timer? _sleepTimer;
  int _saveTick = 0;
  int _retryCount = 0;
  bool _advancing = false;
  AudioContent? _nextContent;
  int? _nextContentChapter;
  bool _prefetchingNext = false;
  DateTime? _pausedAt;

  bool get isActive => book != null && state != 'idle';
  bool get isPlaying => state == 'playing';
  ChapterMeta? get meta =>
      chapter >= 0 && chapter < metas.length ? metas[chapter] : null;

  Future<void> open({
    required Book book,
    required LibraryRepository repository,
    int? initialChapter,
    int? initialOffsetMs,
    AudioContent? debugContent,
    List<ChapterMeta>? debugMetas,
  }) async {
    final sameBook = this.book?.id == book.id;
    this.book = book;
    this.repository = repository;
    metas = debugMetas ?? await repository.getChapterMetas(book.id);
    if (sameBook && initialChapter == null && isActive) {
      notifyListeners();
      return;
    }
    final progress = await repository.getProgress(book.id);
    var target = initialChapter ?? progress?.chapterIndex ?? 0;
    while (target < metas.length && metas[target].kind == 'volume') {
      target++;
    }
    if (target >= metas.length) target = metas.length - 1;
    if (target < 0) target = 0;
    final offsetMs =
        initialOffsetMs ??
        (initialChapter == null ? progress?.charOffset ?? 0 : 0);
    autoSubtitles = await repository.getSetting('audio_auto_subtitles') != '0';
    speed =
        double.tryParse(
          await repository.getSetting('audio_speed:${book.id}') ?? '',
        ) ??
        1.0;
    await repository.touchBook(book.id);
    await loadChapter(
      target,
      position: Duration(milliseconds: offsetMs),
      debugContent: debugContent,
    );
  }

  Future<AudioContent> _fetch(int index) async {
    final store = ExtensionStore(repository!);
    final locator = metas[index].locator;
    if (locator == null) throw const ExtensionException('章节无标识');
    return store.fetchChapterAudio(book!.id, locator);
  }

  Future<void> loadChapter(
    int index, {
    Duration position = Duration.zero,
    bool autoplay = true,
    AudioContent? debugContent,
  }) async {
    if (metas.isEmpty) {
      error = '这本音频暂无目录';
      state = 'error';
      notifyListeners();
      return;
    }
    chapter = index.clamp(0, metas.length - 1);
    loading = true;
    error = null;
    state = 'preparing';
    this.position = position;
    duration = Duration.zero;
    notifyListeners();
    try {
      // 音频与 TTS 互斥：新播停旧。
      unawaited(TtsReadingController.instance.stop().catchError((_) {}));
      final audio =
          debugContent ??
          (_nextContentChapter == chapter && _nextContent != null
              ? _nextContent!
              : await _fetch(chapter));
      _nextContent = null;
      _nextContentChapter = null;
      content = audio;
      subtitleLines = const [];
      subtitleStatus = null;
      if (audio.duration != null) duration = audio.duration!;
      if (autoSubtitles && audio.lyrics.isEmpty) {
        unawaited(_fetchSubtitles(chapter));
      }
      String? filePath;
      if (audio.dataBase64 != null) {
        // 自定义解密字节落临时文件播放。
        final dir = await getTemporaryDirectory();
        final ext = audio.format ?? 'mp3';
        final file = File(
          '${dir.path}/moli_audio_${book!.id.hashCode}_$chapter.$ext',
        );
        await file.writeAsBytes(base64Decode(audio.dataBase64!), flush: true);
        filePath = file.path;
      }
      await _channel.invokeMethod<void>('play', {
        'url': audio.url,
        'file': filePath,
        'headers': audio.headers,
        'title': audio.title ?? meta?.title ?? '',
        'bookTitle': book!.title,
        'positionMs': position.inMilliseconds,
        'speed': speed,
      });
      _retryCount = 0;
      if (!autoplay) {
        await _channel.invokeMethod<void>('pause');
        state = 'paused';
      }
      _startPoller();
    } on MissingPluginException {
      // 测试/无原生通道：保留内容供截图与交互验证。
      state = 'paused';
      content = debugContent ?? content;
      if (content?.duration != null) duration = content!.duration!;
    } catch (e) {
      state = 'error';
      error = '$e';
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  Future<void> _fetchSubtitles(int forChapter) async {
    subtitleStatus = '自动字幕识别中…';
    notifyListeners();
    final locator = metas[forChapter].locator;
    if (locator == null || book == null || repository == null) return;
    final lines = await ExtensionStore(repository!)
        .fetchChapterSubtitles(book!.id, locator);
    if (chapter != forChapter) return;
    subtitleLines = lines;
    subtitleStatus = lines.isEmpty ? '暂无自动字幕' : null;
    notifyListeners();
  }

  Future<void> setAutoSubtitles(bool value) async {
    autoSubtitles = value;
    await repository?.setSetting('audio_auto_subtitles', value ? '1' : '0');
    if (value &&
        content != null &&
        content!.lyrics.isEmpty &&
        subtitleLines.isEmpty) {
      unawaited(_fetchSubtitles(chapter));
    }
    notifyListeners();
  }

  void _startPoller() {
    _poller?.cancel();
    _poller = Timer.periodic(const Duration(milliseconds: 500), (_) {
      unawaited(_poll());
    });
  }

  Future<void> _poll() async {
    try {
      final snap = await _channel.invokeMapMethod<String, dynamic>('snapshot');
      if (snap == null) return;
      final delta = (snap['pendingChapterDelta'] as num?)?.toInt() ?? 0;
      if (delta != 0) {
        await _channel.invokeMethod<int>('consumeChapterDelta');
        await skipChapter(delta);
        return;
      }
      final newState = '${snap['state'] ?? state}';
      position = Duration(
        milliseconds: (snap['positionMs'] as num?)?.toInt() ?? 0,
      );
      final durMs = (snap['durationMs'] as num?)?.toInt() ?? 0;
      if (durMs > 0) duration = Duration(milliseconds: durMs);
      if (newState == 'error' && state != 'error') {
        // 地址过期/403：重调 getContent 换地址续播（限 2 次）。
        if (_retryCount < 2) {
          _retryCount++;
          final at = position;
          await loadChapter(chapter, position: at);
          return;
        }
        error = '${snap['error'] ?? '播放失败'}';
      }
      state = newState;
      if (state == 'completed') {
        await _onChapterCompleted();
        return;
      }
      // 章节无缝预解析：剩余 <60 秒拉下一章地址。
      if (state == 'playing' &&
          duration > Duration.zero &&
          duration - position < const Duration(seconds: 60)) {
        unawaited(_prefetchNext());
      }
      if (++_saveTick >= 10) {
        _saveTick = 0;
        unawaited(saveProgress());
      }
      notifyListeners();
    } on MissingPluginException {
      _poller?.cancel();
    } catch (_) {}
  }

  Future<void> _prefetchNext() async {
    final next = _nextPlayable(chapter + 1, 1);
    if (next == null || _prefetchingNext || _nextContentChapter == next) {
      return;
    }
    _prefetchingNext = true;
    try {
      _nextContent = await _fetch(next);
      _nextContentChapter = next;
    } catch (_) {
      // 预解析失败不打扰当前播放，切章时再正式拉并报错。
    } finally {
      _prefetchingNext = false;
    }
  }

  int? _nextPlayable(int from, int step) {
    var i = from;
    while (i >= 0 && i < metas.length) {
      if (metas[i].kind != 'volume') return i;
      i += step;
    }
    return null;
  }

  Future<void> _onChapterCompleted() async {
    if (_advancing) return;
    _advancing = true;
    try {
      await saveProgress(finishedChapter: true);
      if (sleepAtChapterEnd) {
        sleepAtChapterEnd = false;
        state = 'paused';
        notifyListeners();
        return;
      }
      final next = _nextPlayable(chapter + 1, 1);
      if (next == null) {
        state = 'completed';
        notifyListeners();
        return;
      }
      await loadChapter(next);
    } finally {
      _advancing = false;
    }
  }

  Future<void> skipChapter(int delta) async {
    final target = _nextPlayable(chapter + delta, delta.sign);
    if (target == null) return;
    await saveProgress();
    await loadChapter(target);
  }

  Future<void> toggle() async {
    if (isPlaying) {
      await pause();
    } else {
      await resume();
    }
  }

  Future<void> pause() async {
    _pausedAt = DateTime.now();
    try {
      await _channel.invokeMethod<void>('pause');
    } on MissingPluginException {}
    state = 'paused';
    await saveProgress();
    notifyListeners();
  }

  Future<void> resume() async {
    // 久暂停恢复回退 3 秒接半句。
    if (_pausedAt != null &&
        DateTime.now().difference(_pausedAt!) > const Duration(minutes: 10) &&
        position > const Duration(seconds: 3)) {
      await seek(position - const Duration(seconds: 3));
    }
    _pausedAt = null;
    try {
      await _channel.invokeMethod<void>('resume');
    } on MissingPluginException {}
    state = 'playing';
    notifyListeners();
  }

  Future<void> seek(Duration target) async {
    position = target < Duration.zero
        ? Duration.zero
        : (duration > Duration.zero && target > duration ? duration : target);
    try {
      await _channel.invokeMethod<void>('seek', {
        'positionMs': position.inMilliseconds,
      });
    } on MissingPluginException {}
    notifyListeners();
  }

  Future<void> setSpeed(double value) async {
    speed = value.clamp(0.5, 3.0);
    try {
      await _channel.invokeMethod<void>('setSpeed', {'speed': speed});
    } on MissingPluginException {}
    if (book != null) {
      await repository?.setSetting('audio_speed:${book!.id}', '$speed');
    }
    notifyListeners();
  }

  /// 睡眠定时：minutes=null 且 chapterEnd=false 为关闭。
  void setSleep({int? minutes, bool chapterEnd = false}) {
    _sleepTimer?.cancel();
    sleepAtChapterEnd = chapterEnd;
    sleepDeadline = minutes == null
        ? null
        : DateTime.now().add(Duration(minutes: minutes));
    if (minutes != null) {
      _sleepTimer = Timer(Duration(minutes: minutes), () {
        // 结束淡出：音量渐降后暂停并恢复音量。
        unawaited(_fadeOutPause());
      });
    }
    notifyListeners();
  }

  Future<void> _fadeOutPause() async {
    for (var v = 0.8; v >= 0; v -= 0.2) {
      try {
        await _channel.invokeMethod<void>('setVolume', {'volume': v});
      } on MissingPluginException {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    await pause();
    try {
      await _channel.invokeMethod<void>('setVolume', {'volume': 1.0});
    } on MissingPluginException {}
    sleepDeadline = null;
    notifyListeners();
  }

  Future<void> stop() async {
    _poller?.cancel();
    _sleepTimer?.cancel();
    await saveProgress();
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {}
    state = 'idle';
    book = null;
    content = null;
    notifyListeners();
  }

  Future<void> saveProgress({bool finishedChapter = false}) async {
    final repo = repository;
    final b = book;
    if (repo == null || b == null || metas.isEmpty) return;
    final percent = metas.isEmpty
        ? 0.0
        : (chapter +
                  (duration > Duration.zero
                      ? position.inMilliseconds / duration.inMilliseconds
                      : 0)) /
              metas.length;
    await repo.saveProgress(
      bookId: b.id,
      chapterIndex: chapter,
      blockIndex: position.inSeconds,
      charOffset: position.inMilliseconds,
      percent: percent.clamp(0.0, 1.0),
      finished: finishedChapter && _nextPlayable(chapter + 1, 1) == null,
    );
  }
}

/// 音频容器播放页：胶囊体系同两容器（书名胶囊内章节行居中、
/// 网址胶囊整行高 36 左复制/中地址可滑/右刷新重取）。
class AudioPlayerScreen extends StatefulWidget {
  const AudioPlayerScreen({
    super.key,
    required this.book,
    required this.repository,
    this.initialChapter,
    this.initialOffsetMs,
    this.debugContent,
    this.debugMetas,
    this.controller,
  });

  final Book book;
  final LibraryRepository repository;
  final int? initialChapter;
  final int? initialOffsetMs;
  final AudioContent? debugContent;
  final List<ChapterMeta>? debugMetas;
  final AudioPlayerController? controller;

  @override
  State<AudioPlayerScreen> createState() => _AudioPlayerScreenState();
}

class _AudioPlayerScreenState extends State<AudioPlayerScreen> {
  bool _showLyrics = false;
  double? _dragValue;

  /// 书籍封面字节（coverAssetId 落库图）；没有则走章节封面地址，
  /// 再没有用 BookCover 生成式默认图。
  Uint8List? _coverBytes;

  AudioPlayerController get _c =>
      widget.controller ?? AudioPlayerController.instance;

  @override
  void initState() {
    super.initState();
    _loadCover();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _c.open(
        book: widget.book,
        repository: widget.repository,
        initialChapter: widget.initialChapter,
        initialOffsetMs: widget.initialOffsetMs,
        debugContent: widget.debugContent,
        debugMetas: widget.debugMetas,
      );
    });
  }

  @override
  void didUpdateWidget(AudioPlayerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.book.id != widget.book.id ||
        oldWidget.book.coverAssetId != widget.book.coverAssetId) {
      _coverBytes = null;
      _loadCover();
    }
  }

  void _loadCover() {
    final assetId = widget.book.coverAssetId;
    if (assetId == null) return;
    final bookId = widget.book.id;
    unawaited(
      widget.repository
          .getAssetBytesForIds([assetId])
          .then((map) {
            if (!mounted || widget.book.id != bookId) return;
            final bytes = map[assetId];
            if (bytes != null && bytes.isNotEmpty) {
              setState(() => _coverBytes = bytes);
            }
          })
          .catchError((_) {}),
    );
  }

  /// 封面：书籍封面优先，章节封面地址次之，都没有用默认生成图。
  Widget _coverView() {
    final fallback = BookCover(
      title: widget.book.title,
      author: widget.book.author,
      seed: widget.book.id,
    );
    if (_coverBytes != null) {
      return BookCover(
        title: widget.book.title,
        author: widget.book.author,
        seed: widget.book.id,
        imageBytes: _coverBytes,
      );
    }
    final coverUrl = _c.content?.cover?.trim() ?? '';
    if (coverUrl.startsWith('http://') || coverUrl.startsWith('https://')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Image.network(
          coverUrl,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          headers: _c.content?.headers,
          gaplessPlayback: true,
          loadingBuilder: (_, child, progress) =>
              progress == null ? child : fallback,
          errorBuilder: (_, _, _) => fallback,
        ),
      );
    }
    return fallback;
  }

  @override
  void dispose() {
    unawaited(_c.saveProgress());
    super.dispose();
  }

  Future<void> _openContents() async {
    await showMoliSheet<void>(
      context: context,
      builder: (_) => ContentsSheet(
        metas: _c.metas,
        currentIndex: _c.chapter,
        repository: widget.repository,
        book: widget.book,
        chapterTitleAt: (i) => _c.metas[i].title,
        onSelectChapter: (i) => unawaited(_c.loadChapter(i)),
        onSelectBookmark: (b) => unawaited(
          _c.loadChapter(
            b.chapterIndex,
            position: Duration(milliseconds: b.charOffset),
          ),
        ),
        onSelectHighlight: (_) {},
      ),
    );
  }

  Future<void> _addBookmark() async {
    await widget.repository.addBookmark(
      bookId: widget.book.id,
      chapterIndex: _c.chapter,
      blockIndex: _c.position.inSeconds,
      charOffset: _c.position.inMilliseconds,
      chapterTitle: _c.meta?.title ?? '',
      excerpt: '${_c.meta?.title ?? ''} ${formatAudioTime(_c.position)}',
    );
    if (mounted) showMoliSnackBar(context, '已加入书签');
  }

  void _pickSpeed() {
    showMoliSheet<void>(
      context: context,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '倍速',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final v in const [
                  0.5,
                  0.75,
                  1.0,
                  1.25,
                  1.5,
                  2.0,
                  2.5,
                  3.0,
                ])
                  ChoiceChip(
                    label: Text('${v}x'),
                    selected: _c.speed == v,
                    onSelected: (_) {
                      _c.setSpeed(v);
                      Navigator.pop(sheetContext);
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _pickSleep() {
    showMoliSheet<void>(
      context: context,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '睡眠定时',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            for (final (label, minutes, chapterEnd) in const [
              ('关闭', null, false),
              ('15 分钟', 15, false),
              ('30 分钟', 30, false),
              ('45 分钟', 45, false),
              ('60 分钟', 60, false),
              ('本章结束', null, true),
            ])
              ListTile(
                title: Text(label),
                trailing:
                    (minutes == null &&
                            !chapterEnd &&
                            _c.sleepDeadline == null &&
                            !_c.sleepAtChapterEnd) ||
                        (chapterEnd && _c.sleepAtChapterEnd)
                    ? const Icon(Icons.check)
                    : null,
                onTap: () {
                  _c.setSleep(minutes: minutes, chapterEnd: chapterEnd);
                  Navigator.pop(sheetContext);
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _subtitleLine(String? text, Key key, {required bool blurred}) {
    final line = SizedBox(
      height: 24,
      child: Center(
        child: text == null
            ? const SizedBox.shrink()
            : Text(
                text,
                key: key,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: blurred ? 14 : 16,
                  fontWeight: blurred ? FontWeight.w400 : FontWeight.w700,
                  color: blurred
                      ? Colors.grey.withValues(alpha: 0.75)
                      : Colors.black,
                ),
              ),
      ),
    );
    if (!blurred) return line;
    return ImageFiltered(
      imageFilter: ui.ImageFilter.blur(sigmaX: 1.4, sigmaY: 1.4),
      child: line,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final insets = MediaQuery.paddingOf(context);
    return Scaffold(
      body: ListenableBuilder(
        listenable: _c,
        builder: (context, _) {
          final chapterTitle = _c.meta?.title ?? '';
          final urlText = _c.content?.url ?? '本地书籍';
          final duration = _c.duration;
          final position = _dragValue != null
              ? Duration(
                  milliseconds: (_dragValue! * duration.inMilliseconds).round(),
                )
              : _c.position;
          return Stack(
            children: [
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: insets.top + 150,
                child: EdgeBlurBand(fromTop: true, tint: scheme.surface),
              ),
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                height: insets.bottom + 110,
                child: EdgeBlurBand(fromTop: false, tint: scheme.surface),
              ),
              SafeArea(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                      child: Row(
                        children: [
                          MoliFloatingButton(
                            icon: Icons.arrow_back,
                            tooltip: '返回',
                            onPressed: () => Navigator.pop(context),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Container(
                              height: 48,
                              decoration: BoxDecoration(
                                color: scheme.surfaceContainerLowest,
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(
                                  color: scheme.outlineVariant,
                                ),
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    widget.book.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  // 章节行在胶囊内按胶囊宽居中，可左右滑。
                                  SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    child: Text(
                                      chapterTitle,
                                      maxLines: 1,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          MoliFloatingButton(
                            icon: Icons.more_vert,
                            tooltip: '更多',
                            onPressed: _addBookmark,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    // 网址胶囊整行高 36：左复制/中地址可滑/右刷新。
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 72),
                      child: Container(
                        height: 36,
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerLowest,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: scheme.outlineVariant),
                        ),
                        child: Row(
                          children: [
                            IconButton(
                              icon: const Icon(Icons.copy, size: 16),
                              tooltip: '复制地址',
                              onPressed: () async {
                                await Clipboard.setData(
                                  ClipboardData(text: urlText),
                                );
                                if (context.mounted) {
                                  showMoliSnackBar(context, '地址已复制');
                                }
                              },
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
                              onPressed: () => _c.loadChapter(
                                _c.chapter,
                                position: _c.position,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      child: GestureDetector(
                        onTap: () => setState(() => _showLyrics = !_showLyrics),
                        child: Center(
                          child: _showLyrics
                              ? _lyricsView(scheme)
                              : Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 76,
                                  ),
                                  child: AspectRatio(
                                    key: const ValueKey('audio-cover'),
                                    aspectRatio: 0.78,
                                    child: _coverView(),
                                  ),
                                ),
                        ),
                      ),
                    ),
                    if (_c.error != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Flexible(
                              child: Text(
                                _c.error!,
                                style: TextStyle(color: scheme.error),
                              ),
                            ),
                            TextButton(
                              onPressed: () => _c.loadChapter(
                                _c.chapter,
                                position: _c.position,
                              ),
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    if (_c.autoSubtitles &&
                        (_c.currentSubtitle != null ||
                            _c.subtitleStatus != null))
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Column(
                          children: [
                            _subtitleLine(
                              _c.previousSubtitle,
                              const ValueKey('audio-previous-subtitle'),
                              blurred: true,
                            ),
                            _subtitleLine(
                              _c.currentSubtitle ?? _c.subtitleStatus,
                              const ValueKey('audio-current-subtitle'),
                              blurred: false,
                            ),
                            _subtitleLine(
                              _c.nextSubtitle,
                              const ValueKey('audio-next-subtitle'),
                              blurred: true,
                            ),
                          ],
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Column(
                        children: [
                          Slider(
                            value: duration > Duration.zero
                                ? (_dragValue ??
                                          position.inMilliseconds /
                                              duration.inMilliseconds)
                                      .clamp(0.0, 1.0)
                                : 0,
                            onChanged: duration > Duration.zero
                                ? (v) => setState(() => _dragValue = v)
                                : null,
                            onChangeEnd: (v) {
                              setState(() => _dragValue = null);
                              _c.seek(
                                Duration(
                                  milliseconds: (v * duration.inMilliseconds)
                                      .round(),
                                ),
                              );
                            },
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(formatAudioTime(position)),
                              Text(formatAudioTime(duration)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.skip_previous, size: 34),
                            tooltip: '上一章',
                            onPressed: () => _c.skipChapter(-1),
                          ),
                          IconButton(
                            icon: const Icon(Icons.replay, size: 32),
                            tooltip: '快退15秒',
                            onPressed: () => _c.seek(
                              _c.position - const Duration(seconds: 15),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              shape: const CircleBorder(),
                              padding: const EdgeInsets.all(20),
                            ),
                            onPressed: _c.loading ? null : _c.toggle,
                            child: _c.loading || _c.state == 'preparing'
                                ? const MoliSpinner(size: 30)
                                : Icon(
                                    _c.isPlaying
                                        ? Icons.pause
                                        : Icons.play_arrow,
                                    size: 34,
                                  ),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            icon: const Icon(Icons.forward, size: 32),
                            tooltip: '快进15秒',
                            onPressed: () => _c.seek(
                              _c.position + const Duration(seconds: 15),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.skip_next, size: 34),
                            tooltip: '下一章',
                            onPressed: () => _c.skipChapter(1),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        16,
                        0,
                        16,
                        insets.bottom + 14,
                      ),
                      child: MoliFloatingCapsule(
                        key: const ValueKey('audio-function-capsule'),
                        height: 56,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Row(
                          children: [
                            _AudioCapsuleButton(
                              label: '${_c.speed}x 倍速',
                              onPressed: _pickSpeed,
                            ),
                            _AudioCapsuleButton(
                              label: _c.sleepAtChapterEnd
                                  ? '本章结束停'
                                  : _c.sleepDeadline != null
                                  ? '定时中'
                                  : '定时',
                              selected:
                                  _c.sleepAtChapterEnd ||
                                  _c.sleepDeadline != null,
                              onPressed: _pickSleep,
                            ),
                            _AudioCapsuleButton(
                              label: '目录',
                              onPressed: _openContents,
                            ),
                            _AudioCapsuleButton(
                              label: '书签',
                              onPressed: _addBookmark,
                            ),
                            _AudioCapsuleButton(
                              label: _c.autoSubtitles ? '字幕开' : '字幕关',
                              selected: _c.autoSubtitles,
                              onPressed: () =>
                                  _c.setAutoSubtitles(!_c.autoSubtitles),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _lyricsView(ColorScheme scheme) {
    final lyrics = _c.effectiveSubtitles;
    if (lyrics.isEmpty) {
      return Text(
        _c.autoSubtitles ? (_c.subtitleStatus ?? '暂无字幕') : '字幕已关闭',
        style: TextStyle(color: scheme.onSurfaceVariant),
      );
    }
    var current = 0;
    for (var i = 0; i < lyrics.length; i++) {
      if (lyrics[i].time <= _c.position) current = i;
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
      itemCount: lyrics.length,
      itemBuilder: (context, i) => InkWell(
        onTap: () => _c.seek(lyrics[i].time),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            lyrics[i].text,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: i == current ? 19 : 16,
              fontWeight: i == current ? FontWeight.w700 : FontWeight.w400,
              color: i == current ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// 底部长胶囊内的功能项（倍速/定时/目录/书签/字幕），
/// 选中项以主色小胶囊高亮。
class _AudioCapsuleButton extends StatelessWidget {
  const _AudioCapsuleButton({
    required this.label,
    required this.onPressed,
    this.selected = false,
  });

  final String label;
  final VoidCallback onPressed;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Expanded(
      child: Material(
        color: selected ? scheme.primaryContainer : Colors.transparent,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Center(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? scheme.onPrimaryContainer
                      : scheme.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 音频迷你条：离开播放页后底部悬浮（封面+播放/暂停+下一章+X），
/// 与 TTS 迷你条同形态、互斥播放。
class AudioMiniPlayer extends StatelessWidget {
  const AudioMiniPlayer({super.key, this.controller});
  final AudioPlayerController? controller;

  @override
  Widget build(BuildContext context) {
    final c = controller ?? AudioPlayerController.instance;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        if (!c.isActive || c.book == null) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        final insets = MediaQuery.paddingOf(context);
        return Positioned(
          left: 16,
          right: 16,
          bottom: insets.bottom + 86,
          child: Material(
            color: scheme.surfaceContainerLowest,
            elevation: 6,
            borderRadius: BorderRadius.circular(28),
            child: InkWell(
              borderRadius: BorderRadius.circular(28),
              onTap: () {
                final repo = c.repository;
                final book = c.book;
                if (repo == null || book == null) return;
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        AudioPlayerScreen(book: book, repository: repo),
                  ),
                );
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      child: Text(c.book!.title.characters.firstOrNull ?? '音'),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            c.book!.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            c.meta?.title ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: Icon(c.isPlaying ? Icons.pause : Icons.play_arrow),
                      onPressed: c.toggle,
                    ),
                    IconButton(
                      icon: const Icon(Icons.skip_next),
                      onPressed: () => c.skipChapter(1),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: c.stop,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
