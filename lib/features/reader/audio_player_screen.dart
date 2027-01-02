import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_spinner.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_buttons.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_login_sheet.dart' show ExtensionLoginButton;
import '../extensions/extension_store.dart';
import '../library/book_detail_opener.dart';
import 'change_source.dart';
import 'contents_sheet.dart';
import 'cover_artwork.dart';
import 'playback_arbiter.dart';
import 'player_settings.dart'
    show loadPlayerSettings, playerSettingsCache, precacheChapterIndices;
import 'stats_banking.dart';
import 'tts_engine.dart';

/// 倍速完整显示：1.0× / 1.25× / 0.5×，不截断不带多余标点。
String formatAudioSpeed(double v) {
  var text = v.toStringAsFixed(2);
  if (text.endsWith('0')) text = text.substring(0, text.length - 1);
  return '$text×';
}

String formatAudioTime(Duration d) {
  final s = d.inSeconds.clamp(0, 359999);
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// 音频状态以原生播放器真相为准（batch278）：snapshot 的
/// state 是服务状态变量，缓冲开始/结束事件偶发丢失时它会
/// 停在 preparing/paused，而 MediaPlayer 已在出声，按钮
/// 图标停在播放三角没变成两竖杠。原生另报 isPlaying 真值：
/// 真在播一律 playing；状态变量报 playing 但播放器没在播
/// 且位置没推进，降为 preparing 转圈等真出声，不闪竖杠。
String audioStateFromSnapshot({
  required String reportedState,
  required bool? nativePlaying,
  required bool positionAdvanced,
}) {
  if (nativePlaying == true) return 'playing';
  if (reportedState == 'playing' &&
      nativePlaying == false &&
      !positionAdvanced) {
    return 'preparing';
  }
  return reportedState;
}

/// 进度局部快照（batch114）：500ms 轮询只推进它，
/// 进度条/时间叶节点监听它局部刷新，不再整页重建。
/// 值相等时 ValueNotifier 不通知（暂停轮询零刷新）。
@visibleForTesting
class AudioProgressSnapshot {
  const AudioProgressSnapshot({
    required this.position,
    required this.duration,
    required this.buffered,
  });

  final Duration position;
  final Duration duration;

  /// 已缓冲比例 0..1。
  final double buffered;

  @override
  bool operator ==(Object other) =>
      other is AudioProgressSnapshot &&
      other.position == position &&
      other.duration == duration &&
      other.buffered == buffered;

  @override
  int get hashCode => Object.hash(position, duration, buffered);
}

/// 音频播放控制器（全局单例，迷你条与播放页共用）。
/// 原生前台服务 MediaPlayer 播放，Dart 轮询 snapshot；
/// 章节无缝：剩余 <60 秒预解析下一章地址，播完自动接。
/// 进度章+毫秒落库（progress.charOffset=毫秒），断点续播。
class AudioPlayerController extends ChangeNotifier with WidgetsBindingObserver {
  static final instance = AudioPlayerController._();

  AudioPlayerController._() {
    WidgetsBinding.instance.addObserver(this);
    // 音视频互斥（batch241）：视频开播时暂停音频。
    PlaybackArbiter.registerAudioPause(() async {
      if (state == 'playing' || state == 'preparing') await pause();
    });
    PlaybackArbiter.registerAudioInvalidate(invalidateForClearCache);
  }

  /// clearCache 失效（batch283）：正打开这本书才 stop
  /// （先存进度、释放旧音色流、置 idle），另一本在播
  /// 不误停。清后继续播放走完整加载按新地址取址。
  Future<bool> invalidateForClearCache(String bookId) async {
    if (book?.id != bookId) return false;
    await stop();
    return true;
  }

  /// 原生服务被系统杀掉：snapshot 回 idle/0 时保留 Dart 侧
  /// 章节与位置，恢复播放时按记录位置重载，不从头播。
  bool _serviceLost = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      // 切屏立即落盘，不等轮询节流（进程可能被杀）。
      if (book != null) unawaited(saveProgress());
    } else if (state == AppLifecycleState.resumed) {
      // 回前台立即同步原生状态/位置，不等下一轮轮询。
      unawaited(_poll());
    }
  }

  @visibleForTesting
  AudioPlayerController.testing() {
    PlaybackArbiter.registerAudioInvalidate(invalidateForClearCache);
  }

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

  /// 稳定播放锁存（batch223，batch224 一轮干净信号即
  /// 置真及时收圈，同视频）：按钮在此之前只转圈，不闪
  /// 暂停又回转圈；切集重置，用户暂停不挡。
  bool _stablePlaying = false;
  int _cleanPolls = 0;

  /// 连续 playing 轮询数（batch259）：位置冻结/直播恒 0
  /// 时位置推进判据永远不成立，按钮一直转圈；原生已报
  /// playing（真出声）连续两轮即收圈变暂停图标。
  int _playingPolls = 0;
  int _lastPollPositionMs = 0;
  bool get buttonSpinning =>
      state != 'error' &&
      state != 'paused' &&
      state != 'completed' &&
      (loading || state == 'preparing' || !_stablePlaying);

  /// 已缓冲比例 0..1（batch98）：进度条缓存段可视化。
  double buffered = 0;

  /// 局部刷新 notifier（batch114）：进度/时间、字幕行、
  /// 播放按钮各自监听，轮询位置变化只刷对应叶节点；
  /// 结构性变化（章节/内容/错误/倍速/定时/状态迁移）
  /// 仍走 [notifyListeners] 整页/迷你条刷新。
  final ValueNotifier<AudioProgressSnapshot> progressNotifier =
      ValueNotifier<AudioProgressSnapshot>(
        const AudioProgressSnapshot(
          position: Duration.zero,
          duration: Duration.zero,
          buffered: 0,
        ),
      );
  final ValueNotifier<int> subtitleNotifier = ValueNotifier<int>(-1);
  final ValueNotifier<({String state, bool spinning})> playbackNotifier =
      ValueNotifier<({String state, bool spinning})>((
        state: 'idle',
        spinning: false,
      ));

  /// 把当前字段同步到局部 notifier；值未变不通知。
  void _syncLocalNotifiers() {
    final snap = AudioProgressSnapshot(
      position: position,
      duration: duration,
      buffered: buffered,
    );
    if (progressNotifier.value != snap) progressNotifier.value = snap;
    final subtitleIndex = currentSubtitleIndex;
    if (subtitleNotifier.value != subtitleIndex) {
      subtitleNotifier.value = subtitleIndex;
    }
    final playback = (state: state, spinning: buttonSpinning);
    if (playbackNotifier.value != playback) {
      playbackNotifier.value = playback;
    }
  }

  /// 测试注入：模拟一轮轮询的位置同步（只刷局部叶节点，
  /// 不触发结构性监听）。
  @visibleForTesting
  void debugSyncLocalNotifiers() => _syncLocalNotifiers();

  /// 测试注入：跑一轮原生 snapshot 轮询。
  @visibleForTesting
  Future<void> debugPoll() => _poll();

  @override
  void notifyListeners() {
    _syncLocalNotifiers();
    super.notifyListeners();
  }

  @override
  void dispose() {
    _poller?.cancel();
    _sleepTimer?.cancel();
    progressNotifier.dispose();
    subtitleNotifier.dispose();
    playbackNotifier.dispose();
    super.dispose();
  }

  /// 字幕：扩展有就显示，无开关。
  List<AudioLyricLine> subtitleLines = const [];
  List<AudioLyricLine> get effectiveSubtitles =>
      content?.lyrics.isNotEmpty == true ? content!.lyrics : subtitleLines;
  int get currentSubtitleIndex {
    // 字幕行按时间升序（解析层保证）：二分找最后一行
    // time <= position，轮询同步不再全表扫描。
    final lines = effectiveSubtitles;
    var lo = 0;
    var hi = lines.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (lines[mid].time <= position) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo - 1;
  }

  String? get currentSubtitle {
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

  /// 跳过片头/片尾秒数（按书记忆，0=不跳）。
  int skipIntroSec = 0;
  int skipOutroSec = 0;
  int _outroSkippedChapter = -1;

  /// 睡眠定时：截止时间 / 本章结束。
  DateTime? sleepDeadline;
  bool sleepAtChapterEnd = false;

  Timer? _poller;

  /// 切集世代（batch120）：loadChapter 递增；加载期轮询
  /// 与旧世代异步结果一律丢弃，旧集 position/duration/
  /// buffered 不回写新集进度条（切集闪上一集进度）。
  int _loadGeneration = 0;
  Timer? _sleepTimer;
  int _saveTick = 0;

  /// 自动重试预算（batch150）：取址挂死/原生 preparing 停滞/
  /// 原生 error 共用，手动切章与真正播起来才清零。旧实现
  /// loadChapter 下达 play 即清零，error→重试→error 无限
  /// 循环，退出重进也一直转圈。
  int _retryCount = 0;
  DateTime? _loadStartedAt;
  DateTime? _preparingSince;

  /// 取址阶段挂死上限与原生 preparing 停滞上限（同视频
  /// 首帧看门狗口径）：超限先强制重取新地址重试，预算
  /// 用完明确报错给重试按钮，不无限转圈。
  @visibleForTesting
  static Duration fetchStuckTimeout = const Duration(seconds: 60);
  @visibleForTesting
  static Duration preparingTimeout = const Duration(seconds: 15);
  bool _advancing = false;
  AudioContent? _nextContent;
  int? _nextContentChapter;
  bool _prefetchingNext = false;
  DateTime? _pausedAt;

  /// 在播放页点暂停后为 true：离开播放页不弹迷你悬浮窗。
  /// 在迷你窗自身点暂停不置位，浮窗保留。恢复播放即清除。
  /// 与 TTS 朗读 miniPlayerHidden 逻辑完全一致。
  bool _miniPlayerSuppressed = false;

  bool get miniPlayerHidden => _miniPlayerSuppressed && state == 'paused';

  bool get canNextChapter => _nextPlayable(chapter + 1, 1) != null;

  /// WebView 嗅探器注册表：播放页/迷你条的隐藏 WebView 宿主
  /// 注册，扩展只给播放网页时由此嗅探真实音频地址。
  final List<Future<String?> Function(String, Map<String, String>)> _sniffers =
      [];

  @visibleForTesting
  Future<String?> Function(String, Map<String, String>)? debugSniffer;

  void registerSniffer(
    Future<String?> Function(String, Map<String, String>) fn,
  ) {
    if (!_sniffers.contains(fn)) _sniffers.add(fn);
  }

  void unregisterSniffer(
    Future<String?> Function(String, Map<String, String>) fn,
  ) => _sniffers.remove(fn);

  Future<AudioContent> _resolveWebView(AudioContent audio) async {
    if (!audio.needsWebViewSniff) return audio;
    final page = audio.webviewUrl ?? audio.webviewHtml!;
    final sniffer = debugSniffer ?? (_sniffers.isEmpty ? null : _sniffers.last);
    if (sniffer == null) {
      throw const ExtensionException('播放网页嗅探未就绪，请打开播放页重试');
    }
    final Future<String?> sniffing = (() async =>
        sniffer(page, audio.headers))();
    final found = await sniffing.timeout(
      const Duration(seconds: 30),
      onTimeout: () => null,
    );
    if (found == null || found.isEmpty) {
      throw const ExtensionException('播放网页里没嗅探到音频地址');
    }
    return AudioContent(
      url: found,
      headers: {
        ...audio.headers,
        if (audio.webviewUrl != null &&
            !audio.headers.keys.any((k) => k.toLowerCase() == 'referer'))
          'Referer': page,
      },
      duration: audio.duration,
      lyrics: audio.lyrics,
      title: audio.title,
      cover: audio.cover,
      expiresAt: audio.expiresAt,
      format: audio.format ?? audioFormatOf(found),
      webviewUrl: audio.webviewUrl,
      webviewHtml: audio.webviewHtml,
      webviewBaseUrl: audio.webviewBaseUrl,
    );
  }

  /// 浏览时长记账（batch144）：实际播放时计入（含后台），
  /// 暂停/完成/停止不计。
  final _statsBanker = StatsTimeBanker();

  void _syncStatsCounting() {
    final b = book;
    final repo = repository;
    if (b != null && repo != null) _statsBanker.bind(repo, b.id);
    _statsBanker.setCounting(state == 'playing' && b != null);
  }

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
    _statsBanker.bind(repository, book.id);
    // 目录/进度/三项设置并行（batch143），touch 不挡播放。
    final metasFuture = debugMetas != null
        ? Future.value(debugMetas)
        : repository.getChapterMetas(book.id);
    final progressFuture = repository.getProgress(book.id);
    final skipIntroFuture = repository.getSetting(
      'audio_skip_intro:${book.id}',
    );
    final skipOutroFuture = repository.getSetting(
      'audio_skip_outro:${book.id}',
    );
    final speedFuture = repository.getSetting('audio_speed:${book.id}');
    unawaited(
      loadPlayerSettings(repository).catchError((_) {
        return playerSettingsCache.value;
      }),
    );
    metas = await metasFuture;
    // 同一软件会话退出到详情再重进同一集（batch279）：
    // 扩展详情/浏览记录会把已存进度转成明确章节传入，
    // 旧条件只认 initialChapter==null，于是绕过会话复用
    // 重新 prepare、时长归零。不分是否加入宝藏：同书同集
    // 且会话活跃就直接 attach，不重新加载。
    final sameChapter = initialChapter == null || initialChapter == chapter;
    if (sameBook && sameChapter && isActive) {
      // 退出重进自愈（batch150）：进程未被杀时控制器还是
      // 旧状态，卡在取址/preparing/error 不能原样返回
      // 一直转圈——服务丢失、出错、取址超限都强制重取
      // 新地址重载本章；正常播放/暂停只恢复轮询同步。
      final fetchStuck =
          loading &&
          _loadStartedAt != null &&
          DateTime.now().difference(_loadStartedAt!) > fetchStuckTimeout;
      if (_serviceLost || state == 'error' || fetchStuck) {
        _serviceLost = false;
        await loadChapter(chapter, position: position, forceRefresh: true);
        return;
      }
      // 明确偏移（书签等）与当前位差大才在会话内 seek，
      // 不 reprepare；播放中传入的旧进度偏移不把位置拉回。
      if (initialOffsetMs != null) {
        final target = Duration(milliseconds: initialOffsetMs);
        final diff = target - position;
        if (diff.abs() > const Duration(milliseconds: 1500) &&
            (state != 'playing' || diff > Duration.zero)) {
          await seek(target);
        }
      }
      _startPoller();
      unawaited(_poll());
      notifyListeners();
      return;
    }
    final progress = await progressFuture;
    var target = initialChapter ?? progress?.chapterIndex ?? 0;
    while (target < metas.length && metas[target].kind == 'volume') {
      target++;
    }
    if (target >= metas.length) target = metas.length - 1;
    if (target < 0) target = 0;
    final offsetMs =
        initialOffsetMs ??
        (initialChapter == null ? progress?.charOffset ?? 0 : 0);
    skipIntroSec = int.tryParse(await skipIntroFuture ?? '') ?? 0;
    skipOutroSec = int.tryParse(await skipOutroFuture ?? '') ?? 0;
    speed = double.tryParse(await speedFuture ?? '') ?? 1.0;
    unawaited(repository.touchBook(book.id));
    await loadChapter(
      target,
      position: Duration(milliseconds: offsetMs),
      debugContent: debugContent,
    );
  }

  Future<AudioContent> _fetch(int index, {bool forceRefresh = false}) async {
    final store = ExtensionStore(repository!);
    final locator = metas[index].locator;
    if (locator == null) throw const ExtensionException('章节无标识');
    return store.fetchChapterAudio(
      book!.id,
      locator,
      forceRefresh: forceRefresh,
    );
  }

  Future<void> loadChapter(
    int index, {
    Duration position = Duration.zero,
    bool autoplay = true,
    bool forceRefresh = false,
    AudioContent? debugContent,
    bool autoRetry = false,
  }) async {
    if (metas.isEmpty) {
      error = '这本音频暂无目录';
      state = 'error';
      notifyListeners();
      return;
    }
    final generation = ++_loadGeneration;
    if (!autoRetry) _retryCount = 0;
    _loadStartedAt = DateTime.now();
    _preparingSince = null;
    // 轮询从取址阶段就启动：取址挂死由轮询看门狗发现，
    // 不等 play 下达才开始看（batch150）。
    _startPoller();
    chapter = index.clamp(0, metas.length - 1);
    _miniPlayerSuppressed = false;
    _outroSkippedChapter = -1;
    if (skipIntroSec > 0 && position < Duration(seconds: skipIntroSec)) {
      position = Duration(seconds: skipIntroSec);
    }
    loading = true;
    _stablePlaying = false;
    _cleanPolls = 0;
    _playingPolls = 0;
    _lastPollPositionMs = position.inMilliseconds - 1;
    error = null;
    state = 'preparing';
    // 新集进度从目标位置起、时长/缓冲清零并立即同步
    // 局部快照；旧集内容/字幕一并清掉，不闪旧进度。
    this.position = position;
    duration = Duration.zero;
    buffered = 0;
    content = null;
    subtitleLines = const [];
    notifyListeners();
    AudioContent? resolved;
    try {
      // 音频与 TTS/视频互斥：新播停旧（batch241）。
      unawaited(TtsReadingController.instance.stop().catchError((_) {}));
      if (autoplay) await PlaybackArbiter.pauseVideo();
      final fetched =
          debugContent ??
          (_nextContentChapter == chapter && _nextContent != null
              ? _nextContent!
              : await _fetch(chapter, forceRefresh: forceRefresh));
      // 扩展只给播放网页：WebView 嗅探地址后进原生播放器。
      final audio = await _resolveWebView(fetched);
      if (generation != _loadGeneration) return;
      resolved = audio;
      _nextContent = null;
      _nextContentChapter = null;
      content = audio;
      subtitleLines = const [];
      if (audio.duration != null) duration = audio.duration!;
      if (audio.lyrics.isEmpty) {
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
      if (generation != _loadGeneration) return;
      // 封面不挡出声（batch143）：先下达 play，封面后台
      // 到达后经 snapshot/通知刷新补上岛图。
      unawaited(() async {
        final cover =
            await loadBookCoverBytes(repository!, book!) ??
            await downloadCoverBytes(audio.cover, headers: audio.headers);
        if (cover != null && generation == _loadGeneration) {
          await _channel
              .invokeMethod<void>('updateCover', {
                'coverBytes': await artworkBytes(cover),
              })
              .catchError((_) {});
        }
      }());
      _preparingSince = DateTime.now();
      await _channel.invokeMethod<void>('play', {
        'url': audio.url,
        'file': filePath,
        'headers': audio.headers,
        'title': audio.title ?? meta?.title ?? '',
        'bookTitle': book!.title,
        'coverBytes': null,
        'positionMs': position.inMilliseconds,
        'speed': speed,
      });
      if (!autoplay) {
        await _channel.invokeMethod<void>('pause');
        state = 'paused';
      }
      _startPoller();
      unawaited(_poll());
      // 地址已下达，延后按章节预缓存，不抢当前集首播。
      unawaited(
        Future<void>.delayed(const Duration(seconds: 2), () {
          if (generation == _loadGeneration) return _precacheChapters();
        }),
      );
    } on MissingPluginException {
      if (generation != _loadGeneration) return;
      // 测试/无原生通道：保留内容供截图与交互验证，
      // 轮询无原生可同步直接停（batch150 轮询提前启动）。
      _poller?.cancel();
      state = 'paused';
      content = resolved ?? debugContent ?? content;
      if (content?.duration != null) duration = content!.duration!;
    } catch (e) {
      if (generation != _loadGeneration) return;
      state = 'error';
      error = '$e';
    } finally {
      // 旧世代收尾不关新集 loading、不刷旧状态。
      if (generation == _loadGeneration) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> _fetchSubtitles(int forChapter) async {
    notifyListeners();
    final locator = metas[forChapter].locator;
    if (locator == null || book == null || repository == null) return;
    final lines = await ExtensionStore(repository!).fetchChapterSubtitles(
      book!.id,
      locator,
      subtitleUrl: content?.subtitleUrl,
      headers: content?.headers ?? const {},
    );
    if (chapter != forChapter) return;
    if (lines.isNotEmpty) {
      subtitleLines = lines;
      notifyListeners();
      return;
    }
    // 扩展没给字幕：不显示任何字幕文字。
    subtitleLines = const [];
    notifyListeners();
  }

  void _startPoller() {
    _poller?.cancel();
    _poller = Timer.periodic(const Duration(milliseconds: 500), (_) {
      unawaited(_poll());
    });
  }

  /// 加载停滞处理（batch150）：预算内强制重取新地址重试
  /// （缓存地址过期是 preparing 停滞主因），预算用完明确
  /// 报错停转圈，用户可点重试/换集。
  Future<void> _handleLoadStuck(String reason) async {
    if (_retryCount < 2) {
      _retryCount++;
      await loadChapter(
        chapter,
        position: position,
        forceRefresh: true,
        autoRetry: true,
      );
      return;
    }
    loading = false;
    state = 'error';
    error = reason;
    _preparingSince = null;
    notifyListeners();
  }

  Future<void> _poll() async {
    // 切集加载期原生仍是旧集：整轮丢弃（pendingChapterDelta
    // 不消费、加载完下一轮再处理），旧进度不闪回新集。
    // 但取址挂死要在这里发现：超限走停滞处理，不无限转圈。
    if (loading) {
      if (_loadStartedAt != null &&
          DateTime.now().difference(_loadStartedAt!) > fetchStuckTimeout) {
        await _handleLoadStuck('音频地址加载超时，可重试或换一集');
      }
      return;
    }
    final generation = _loadGeneration;
    try {
      final snap = await _channel.invokeMapMethod<String, dynamic>('snapshot');
      if (snap == null) return;
      // 轮询在途时发生切集：这份快照属于旧集，丢弃。
      if (generation != _loadGeneration || loading) return;
      final delta = (snap['pendingChapterDelta'] as num?)?.toInt() ?? 0;
      if (delta != 0) {
        await _channel.invokeMethod<int>('consumeChapterDelta');
        await skipChapter(delta);
        return;
      }
      final snapPosForState = (snap['positionMs'] as num?)?.toInt() ?? 0;
      final newState = audioStateFromSnapshot(
        reportedState: '${snap['state'] ?? state}',
        nativePlaying: snap['playing'] as bool?,
        positionAdvanced: snapPosForState > _lastPollPositionMs,
      );
      // 本次加载已终局报错：原生那台停滞的 preparing 快照
      // 不得把状态冲回转圈（batch150），等用户重试/重进
      // 发起新加载；原生真播起来（岛上播放）仍放行同步。
      if (state == 'error' && newState == 'preparing') return;
      final prevState = state;
      final prevError = error;
      final prevMiniHidden = miniPlayerHidden;
      final snapPosMs = (snap['positionMs'] as num?)?.toInt() ?? 0;
      // 原生报出非 idle 状态即服务存活：清掉旧的丢失标记，
      // 否则首次进入误判后标记残留整场，点按钮误走重载
      // （batch266）。
      if (newState != 'idle') _serviceLost = false;
      // 首次进入 play 已下达但前台服务尚未创建/未处理
      // intent 时 snapshot 回 idle+0（batch266）：这不是
      // 服务丢失，保持 preparing 转圈等原生起来，误切
      // paused 会在已出声时闪暂停态播放三角。服务已运行
      // 的后续进入直接报 preparing/playing，故偶发且
      // 像首次点进才有。宽限外仍 idle 才按丢失处理。
      if (newState == 'idle' &&
          snapPosMs == 0 &&
          state == 'preparing' &&
          _preparingSince != null &&
          DateTime.now().difference(_preparingSince!) <
              const Duration(seconds: 3)) {
        return;
      }
      // 服务被杀/重置回 idle+0：不冲掉已播位置、不落盘 0，
      // 标记丢失，恢复播放按记录位置重载本章。
      if (newState == 'idle' &&
          snapPosMs == 0 &&
          (state == 'playing' || state == 'paused' || state == 'preparing')) {
        // preparing 期间服务被杀同样算丢失（batch150）：
        // 旧逻辑只认 playing/paused，preparing 丢失后状态
        // 被冲成 idle、位置清零，点播放也起不来。
        _serviceLost = true;
        state = 'paused';
        _preparingSince = null;
        notifyListeners();
        return;
      }
      // preparing/idle 阶段位置未就绪（0）不回退已记录位置。
      if (!((newState == 'preparing' || newState == 'idle') &&
          snapPosMs == 0)) {
        position = Duration(milliseconds: snapPosMs);
      }
      final durMs = (snap['durationMs'] as num?)?.toInt() ?? 0;
      if (durMs > 0) duration = Duration(milliseconds: durMs);
      buffered =
          ((snap['bufferedPercent'] as num?)?.toDouble() ?? 0).clamp(0, 100) /
          100;
      if (newState == 'error' && state != 'error') {
        // 地址过期/403：强制重取新地址续播（限 2 次；
        // 旧逻辑不 forceRefresh 会拿同一过期缓存地址
        // 反复重试，且预算被 loadChapter 清零无限循环）。
        if (_retryCount < 2) {
          _retryCount++;
          final at = position;
          await loadChapter(
            chapter,
            position: at,
            forceRefresh: true,
            autoRetry: true,
          );
          return;
        }
        error = '${snap['error'] ?? '播放失败'}';
      }
      state = newState;
      _syncStatsCounting();
      if (state == 'playing') {
        _playingPolls++;
        if (snapPosMs > _lastPollPositionMs) _cleanPolls++;
        if (_cleanPolls >= 1 || _playingPolls >= 2) {
          _stablePlaying = true;
        }
      } else {
        _cleanPolls = 0;
        _playingPolls = 0;
      }
      _lastPollPositionMs = snapPosMs;
      if (state == 'playing') {
        _miniPlayerSuppressed = false;
        _retryCount = 0;
        _preparingSince = null;
      }
      // 原生 preparing 停滞看门狗（batch150，同视频首帧）：
      // MediaPlayer prepareAsync 无超时，地址过期/网络停滞
      // 时永远 preparing 转圈。超限强制换地址重试，预算
      // 用完明确报错。后台冻结回来由轮询补判，不靠定时器。
      if (state == 'preparing' &&
          _preparingSince != null &&
          DateTime.now().difference(_preparingSince!) > preparingTimeout) {
        await _handleLoadStuck('音频加载超时，地址可能已过期，可重试');
        return;
      }
      if (state == 'completed') {
        await _onChapterCompleted();
        return;
      }
      // 跳过片尾：剩余 <= 片尾秒数直接接下一章。
      if (state == 'playing' &&
          skipOutroSec > 0 &&
          duration > Duration(seconds: skipOutroSec) &&
          duration - position <= Duration(seconds: skipOutroSec) &&
          _outroSkippedChapter != chapter) {
        _outroSkippedChapter = chapter;
        await _onChapterCompleted();
        return;
      }
      // 章节无缝预解析：剩余 <60 秒拉下一章地址。
      if (state == 'playing' &&
          duration > Duration.zero &&
          duration - position < const Duration(seconds: 60)) {
        unawaited(_precacheChapters());
      }
      if (++_saveTick >= 10) {
        _saveTick = 0;
        unawaited(saveProgress());
      }
      // batch114：状态/错误/迷你条显隐未变时，轮询只同步
      // 局部 notifier（进度/时间/字幕叶节点），不整页
      // notify；位置未变（暂停）时局部快照相等、零刷新。
      if (state != prevState ||
          error != prevError ||
          miniPlayerHidden != prevMiniHidden) {
        notifyListeners();
      } else {
        _syncLocalNotifiers();
      }
    } on MissingPluginException {
      _poller?.cancel();
    } catch (_) {}
  }

  /// 按目录章节预缓存（batch182）：向前/向后各 N 集，
  /// 逐集串行预解析播放地址进章节缓存；最近下一集另留
  /// 内存供无缝接播。失败不打扰当前播放，切集时再拉。
  Future<void> _precacheChapters() async {
    if (_prefetchingNext || book == null || repository == null) return;
    final forChapter = chapter;
    final indices = precacheChapterIndices(
      isVolume: [for (final m in metas) m.isVolume],
      current: forChapter,
      settings: playerSettingsCache.value,
    );
    if (indices.isEmpty) return;
    _prefetchingNext = true;
    try {
      for (final index in indices) {
        if (chapter != forChapter) return;
        try {
          final content = await _fetch(index);
          if (index == _nextPlayable(forChapter + 1, 1)) {
            _nextContent = content;
            _nextContentChapter = index;
          }
        } catch (_) {}
      }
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

  Future<void> toggle({bool fromPlayerPage = false}) async {
    // 点按前先同步原生真相（batch278）：图标状态与出声
    // 脱节时按旧 state 算目标会走错分支要点两下。
    await _poll();
    if (isPlaying) {
      await pause(fromPlayerPage: fromPlayerPage);
    } else {
      await resume();
    }
  }

  /// [fromPlayerPage] 为 true 表示在播放页暂停：之后离开播放页
  /// 不弹迷你悬浮窗。迷你窗自身暂停传 false，浮窗保留。
  Future<void> pause({bool fromPlayerPage = false}) async {
    _miniPlayerSuppressed = fromPlayerPage;
    _pausedAt = DateTime.now();
    try {
      await _channel.invokeMethod<void>('pause');
    } on MissingPluginException {}
    state = 'paused';
    _syncStatsCounting();
    await saveProgress();
    notifyListeners();
    _startPoller();
    unawaited(_poll());
  }

  Future<void> resume() async {
    // 音视频互斥（batch241）：音频恢复先暂停视频。
    await PlaybackArbiter.pauseVideo();
    unawaited(TtsReadingController.instance.stop().catchError((_) {}));
    if (_serviceLost) {
      _serviceLost = false;
      await loadChapter(chapter, position: position);
      return;
    }
    // 久暂停恢复回退 3 秒接半句。
    if (_pausedAt != null &&
        DateTime.now().difference(_pausedAt!) > const Duration(minutes: 10) &&
        position > const Duration(seconds: 3)) {
      await seek(position - const Duration(seconds: 3));
    }
    _pausedAt = null;
    _miniPlayerSuppressed = false;
    try {
      await _channel.invokeMethod<void>('resume');
    } on MissingPluginException {}
    state = 'playing';
    _syncStatsCounting();
    notifyListeners();
    _startPoller();
    unawaited(_poll());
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
    // 只刷进度/时间/字幕叶节点，不整页重建（batch114）。
    _syncLocalNotifiers();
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

  Future<void> setSkipIntro(int seconds) async {
    skipIntroSec = seconds.clamp(0, 3600);
    if (book != null) {
      await repository?.setSetting(
        'audio_skip_intro:${book!.id}',
        '$skipIntroSec',
      );
    }
    notifyListeners();
  }

  Future<void> setSkipOutro(int seconds) async {
    skipOutroSec = seconds.clamp(0, 3600);
    if (book != null) {
      await repository?.setSetting(
        'audio_skip_outro:${book!.id}',
        '$skipOutroSec',
      );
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

  Future<void> stop({bool saveProgressFirst = true}) async {
    _poller?.cancel();
    _sleepTimer?.cancel();
    if (saveProgressFirst) await saveProgress();
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {}
    state = 'idle';
    _syncStatsCounting();
    _miniPlayerSuppressed = false;
    _retryCount = 0;
    _loadStartedAt = null;
    _preparingSince = null;
    _serviceLost = false;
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
    if (finishedChapter && _nextPlayable(chapter + 1, 1) == null) {
      claimFinishedWork(repo, 'audio', b.id);
    }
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
  /// 书籍封面字节（coverAssetId 落库图）；没有则走章节封面地址，
  /// 再没有用 BookCover 生成式默认图。
  Uint8List? _coverBytes;
  String? _itemCoverUrl;

  AudioPlayerController get _c =>
      widget.controller ?? AudioPlayerController.instance;

  /// 目录后台刷新（batch140）：新集追加时原位扩目录，
  /// 正在播放的集与进度不动。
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
      if (!mounted || _c.book?.id != widget.book.id) return;
      if (ExtensionStore.tocExtendsSession(_c.metas, fresh) &&
          fresh.length != _c.metas.length) {
        _c.metas = fresh;
        _c.notifyListeners();
      }
    }());
  }

  /// batch243：封面晚到不抢入场转场帧，落定统一刷。
  final _entranceGate = EntranceRebuildGate();

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entranceGate.arm(context, _rebuild);
  }

  @override
  void initState() {
    super.initState();
    if (widget.book.format == 'extension') {
      _tocStore.tocUpdates.addListener(_onTocUpdated);
    }
    _loadCover();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // batch142: extension fetch + player open wait for entrance.
      await waitForRouteTransition(context);
      if (!mounted) return;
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
      _itemCoverUrl = null;
      _loadCover();
    }
  }

  void _loadCover() {
    final bookId = widget.book.id;
    unawaited(() async {
      try {
        // widget.book 可能为入架前旧快照：重读库取最新 coverAssetId；
        // 未入架预览不下载封面落库，再从扩展 item 元数据取 cover 地址。
        final fresh = await widget.repository.getBook(bookId);
        final assetId = fresh?.coverAssetId ?? widget.book.coverAssetId;
        if (assetId != null) {
          final map = await widget.repository.getAssetBytesForIds([assetId]);
          final bytes = map[assetId];
          if (mounted &&
              widget.book.id == bookId &&
              bytes != null &&
              bytes.isNotEmpty) {
            _coverBytes = bytes;
            _entranceGate.request(_rebuild);
            return;
          }
        }
        final raw = await widget.repository.getSetting(
          ExtensionStore.itemKey(bookId),
        );
        if (raw != null) {
          final item = (jsonDecode(raw) as Map).cast<String, dynamic>();
          final cover = (item['cover'] as String?)?.trim();
          if (mounted &&
              widget.book.id == bookId &&
              cover != null &&
              cover.isNotEmpty) {
            _itemCoverUrl = cover;
            _entranceGate.request(_rebuild);
          }
        }
      } catch (_) {}
    }());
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
    final coverUrl = (_itemCoverUrl ?? _c.content?.cover)?.trim() ?? '';
    if (coverUrl.startsWith('http://') || coverUrl.startsWith('https://')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Image.network(
          coverUrl,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          // 封面显示位有限，限解码宽防原图位图占内存（batch182）。
          cacheWidth: 720,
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
    _tocStore.tocUpdates.removeListener(_onTocUpdated);
    unawaited(_c.saveProgress());
    super.dispose();
  }

  /// 黑夜/白天切换：同阅读器日夜逻辑，全局外观即时切换并持久化。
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

  /// 换源（batch89）：跨音频扩展搜同名同作者，抽屉选定后
  /// 迁移进度/书签/划线，以新来源重开播放页（同章保留
  /// 播放位置）。本地音频明确提示。
  Future<void> _openChangeSource() async {
    if (widget.book.format != 'extension' ||
        parseExtensionBookId(widget.book.id) == null) {
      showMoliSnackBar(context, '本地音频不能换源');
      return;
    }
    ExtensionStore store;
    try {
      store = Provider.of<ExtensionStore>(context, listen: false);
    } catch (_) {
      store = ExtensionStore(widget.repository);
    }
    final chapter = _c.chapter;
    final positionMs = _c.position.inMilliseconds;
    final result = await showChangeSourceSheet(
      context,
      store: store,
      repository: widget.repository,
      book: widget.book,
      currentChapterIndex: chapter,
      currentChapterTitle: chapter >= 0 && chapter < _c.metas.length
          ? _c.metas[chapter].title
          : '',
      type: 'audio',
    );
    if (result == null || !mounted) return;
    final newBook = await widget.repository.getBook(result.bookId);
    if (!mounted) return;
    if (newBook == null) {
      showMoliSnackBar(context, '换源后书籍记录不可用');
      return;
    }
    // 旧书已删：停播不回写旧进度，dispose 的 saveProgress
    // 也因 book 置空成空操作。
    await _c.stop(saveProgressFirst: false);
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      MoliPageRoute<void>(
        builder: (_) => AudioPlayerScreen(
          book: newBook,
          repository: widget.repository,
          initialChapter: result.chapterIndex,
          initialOffsetMs: result.chapterIndex == chapter ? positionMs : 0,
        ),
      ),
    );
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

  Future<int?> _inputNumber({
    required String title,
    required String hint,
    required int initial,
  }) async {
    final controller = TextEditingController(
      text: initial > 0 ? '$initial' : '',
    );
    final value = await showMoliSheet<int>(
      context: context,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              autofocus: true,
              decoration: InputDecoration(hintText: hint),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(sheetContext),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(
                    sheetContext,
                    int.tryParse(controller.text.trim()) ?? 0,
                  ),
                  child: const Text('确定'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    // 等弹窗退场动画结束再释放，避免退场中 TextField 用已释放控制器。
    Future<void>.delayed(const Duration(milliseconds: 400), controller.dispose);
    return value;
  }

  void _openMore() {
    showMoliSheet<void>(
      context: context,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '更多功能',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            ExtensionButtonTiles(
              repository: widget.repository,
              place: 'player.controls',
              bookId: widget.book.id,
            ),
            ListTile(
              key: const ValueKey('audio-open-detail'),
              leading: const Icon(Icons.info_outline_rounded),
              title: const Text('进入详情页'),
              onTap: () {
                Navigator.pop(sheetContext);
                unawaited(
                  openBookDetailPage(
                    context,
                    book: widget.book,
                    repository: widget.repository,
                  ),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.bookmark_add_outlined),
              title: const Text('加入书签'),
              onTap: () {
                Navigator.pop(sheetContext);
                _addBookmark();
              },
            ),
            ListTile(
              leading: const Icon(Icons.skip_next_outlined),
              title: const Text('跳过片头'),
              subtitle: Text(
                _c.skipIntroSec > 0 ? '每章跳过 ${_c.skipIntroSec} 秒' : '未开启，点按填秒数',
              ),
              onTap: () async {
                Navigator.pop(sheetContext);
                final v = await _inputNumber(
                  title: '跳过片头',
                  hint: '填秒数，0 为不跳',
                  initial: _c.skipIntroSec,
                );
                if (v != null) await _c.setSkipIntro(v);
              },
            ),
            ListTile(
              leading: const Icon(Icons.skip_previous_outlined),
              title: const Text('跳过片尾'),
              subtitle: Text(
                _c.skipOutroSec > 0
                    ? '剩 ${_c.skipOutroSec} 秒接下一章'
                    : '未开启，点按填秒数',
              ),
              onTap: () async {
                Navigator.pop(sheetContext);
                final v = await _inputNumber(
                  title: '跳过片尾',
                  hint: '填秒数，0 为不跳',
                  initial: _c.skipOutroSec,
                );
                if (v != null) await _c.setSkipOutro(v);
              },
            ),
          ],
        ),
      ),
    );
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
                    label: Text(formatAudioSpeed(v)),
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
            ListTile(
              title: const Text('自定义分钟'),
              subtitle: const Text('自己填分钟数'),
              onTap: () async {
                Navigator.pop(sheetContext);
                final v = await _inputNumber(
                  title: '睡眠定时',
                  hint: '填分钟数',
                  initial: 0,
                );
                if (v != null && v > 0) _c.setSleep(minutes: v);
              },
            ),
          ],
        ),
      ),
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
          final rawUrl = _c.content?.url ?? _c.content?.webviewUrl;
          final urlText =
              (rawUrl == null ||
                  rawUrl.startsWith('/') ||
                  rawUrl.startsWith('content://') ||
                  rawUrl.startsWith('file://'))
              ? '本地文件'
              : rawUrl;
          return Stack(
            children: [
              AudioWebViewSniffHost(controller: _c),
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
                                  // 书名/章节长名可左右滑，短名按胶囊宽居中。
                                  _CapsuleScrollText(
                                    text: widget.book.title,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  _CapsuleScrollText(
                                    text: chapterTitle,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: scheme.onSurfaceVariant,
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
                            onPressed: _openMore,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    // 网址胶囊整行高 36：左复制/中地址可滑/右刷新；
                    // 带登录的扩展行右边显示登录按钮（batch193）。
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 0),
                      child: Row(
                        children: [
                          const SizedBox(width: 58),
                          Expanded(
                            child: Container(
                              height: 36,
                              decoration: BoxDecoration(
                                color: scheme.surfaceContainerLowest,
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(
                                  color: scheme.outlineVariant,
                                ),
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
                                      forceRefresh: true,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (widget.book.format == 'extension')
                            ExtensionLoginButton(
                              store: _tocStore,
                              bookId: widget.book.id,
                              width: 56,
                              placeholderWidth: 56,
                              onSubmitted: () => _c.loadChapter(
                                _c.chapter,
                                position: _c.position,
                                forceRefresh: true,
                              ),
                            )
                          else
                            const SizedBox(width: 56),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 76),
                          child: AspectRatio(
                            key: const ValueKey('audio-cover'),
                            aspectRatio: 0.78,
                            child: _coverView(),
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
                                forceRefresh: true,
                              ),
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    _AudioSubtitleLeaf(controller: _c),
                    // key 随章节：切集重建进度叶节点，
                    // 上一集拖动值不带到新集。
                    _AudioProgressLeaf(
                      key: ValueKey('audio-progress-${_c.chapter}'),
                      controller: _c,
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
                          ValueListenableBuilder<
                            ({String state, bool spinning})
                          >(
                            valueListenable: _c.playbackNotifier,
                            builder: (context, playback, _) {
                              final preparing = playback.spinning;
                              return FilledButton(
                                style: FilledButton.styleFrom(
                                  shape: const CircleBorder(),
                                  padding: const EdgeInsets.all(20),
                                ),
                                // 加载转动在播放按钮处，加载完变
                                // 暂停图标（batch98，同视频）。
                                onPressed: preparing
                                    ? null
                                    : () => _c.toggle(fromPlayerPage: true),
                                child: preparing
                                    ? const SizedBox(
                                        key: ValueKey('audio-spinner'),
                                        width: 34,
                                        height: 34,
                                        child: MoliPageSpinner(
                                          color: Colors.white,
                                        ),
                                      )
                                    : Icon(
                                        playback.state == 'playing'
                                            ? Icons.pause
                                            : Icons.play_arrow,
                                        size: 34,
                                      ),
                              );
                            },
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            // 与快退同一图标镜像反向。
                            icon: Transform(
                              alignment: Alignment.center,
                              transform: Matrix4.diagonal3Values(-1, 1, 1),
                              child: const Icon(Icons.replay, size: 32),
                            ),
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
                            // 功能名字写在图标下（batch89）；
                            // 定时与日夜换位，换源在中间：
                            // 目录|定时|换源|日夜|倍速。
                            _AudioCapsuleButton(
                              icon: Icons.format_list_bulleted_rounded,
                              name: '目录',
                              tooltip: '目录',
                              onPressed: _openContents,
                            ),
                            _AudioCapsuleButton(
                              icon: Icons.schedule_rounded,
                              name: '定时',
                              tooltip: _c.sleepAtChapterEnd
                                  ? '定时：本章结束停'
                                  : _c.sleepDeadline != null
                                  ? '定时中'
                                  : '定时',
                              selected:
                                  _c.sleepAtChapterEnd ||
                                  _c.sleepDeadline != null,
                              onPressed: _pickSleep,
                            ),
                            _AudioCapsuleButton(
                              icon: Icons.swap_horiz_rounded,
                              name: '换源',
                              tooltip: '换源',
                              onPressed: _openChangeSource,
                            ),
                            _AudioCapsuleButton(
                              icon:
                                  Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? Icons.light_mode_outlined
                                  : Icons.dark_mode_outlined,
                              name:
                                  Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? '日间'
                                  : '夜间',
                              tooltip:
                                  Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? '切换到白天'
                                  : '切换到黑夜',
                              onPressed: _toggleDayNight,
                            ),
                            _AudioCapsuleButton(
                              label: formatAudioSpeed(_c.speed),
                              name: '倍速',
                              tooltip: '倍速',
                              onPressed: _pickSpeed,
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
}

/// 字幕叶节点（batch114）：只监听字幕行号变化，
/// 轮询跨行时局部刷新三行字幕，不整页重建。
/// 扩展不给字幕时不占位（同旧行为）。
class _AudioSubtitleLeaf extends StatelessWidget {
  const _AudioSubtitleLeaf({required this.controller});

  final AudioPlayerController controller;

  Widget _line(String? text, Key key, {required bool blurred}) {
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
    return ValueListenableBuilder<int>(
      valueListenable: controller.subtitleNotifier,
      builder: (context, index, _) {
        if (index < 0 || controller.currentSubtitle == null) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            children: [
              _line(
                controller.previousSubtitle,
                const ValueKey('audio-previous-subtitle'),
                blurred: true,
              ),
              _line(
                controller.currentSubtitle,
                const ValueKey('audio-current-subtitle'),
                blurred: false,
              ),
              _line(
                controller.nextSubtitle,
                const ValueKey('audio-next-subtitle'),
                blurred: true,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 进度叶节点（batch114）：进度条+时间只监听进度快照，
/// 拖动状态自持，轮询/拖动都不整页重建。
class _AudioProgressLeaf extends StatefulWidget {
  const _AudioProgressLeaf({super.key, required this.controller});

  final AudioPlayerController controller;

  @override
  State<_AudioProgressLeaf> createState() => _AudioProgressLeafState();
}

class _AudioProgressLeafState extends State<_AudioProgressLeaf> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ValueListenableBuilder<AudioProgressSnapshot>(
      valueListenable: controller.progressNotifier,
      builder: (context, snap, _) {
        final duration = snap.duration;
        final position = _dragValue != null
            ? Duration(
                milliseconds: (_dragValue! * duration.inMilliseconds).round(),
              )
            : snap.position;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            children: [
              Slider(
                // 缓存可视化（batch98）：已缓冲段
                // secondary 轨道，与视频同口径。
                secondaryTrackValue: snap.buffered.clamp(0.0, 1.0),
                secondaryActiveColor: Theme.of(context).colorScheme.primary
                    .withValues(alpha: 0.35),
                value: duration > Duration.zero
                    ? (_dragValue ??
                              position.inMilliseconds / duration.inMilliseconds)
                          .clamp(0.0, 1.0)
                    : 0,
                onChanged: duration > Duration.zero
                    ? (v) => setState(() => _dragValue = v)
                    : null,
                onChangeEnd: (v) {
                  setState(() => _dragValue = null);
                  controller.seek(
                    Duration(
                      milliseconds: (v * duration.inMilliseconds).round(),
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
        );
      },
    );
  }
}

/// 胶囊内单行文字：短名居中，长名左右滑动查看。
class _CapsuleScrollText extends StatelessWidget {
  const _CapsuleScrollText({required this.text, required this.style});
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

/// 底部长胶囊内的功能项：图标（倍速为文字）+ 功能名字，
/// 选中项以主色小胶囊高亮。
class _AudioCapsuleButton extends StatelessWidget {
  const _AudioCapsuleButton({
    this.label,
    this.icon,
    required this.name,
    required this.tooltip,
    required this.onPressed,
    this.selected = false,
  }) : assert(label != null || icon != null);

  final String? label;
  final IconData? icon;

  /// 图标下写的功能名字（目录/定时/换源/夜间/倍速）。
  final String name;
  final String tooltip;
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
        child: Tooltip(
          message: tooltip,
          child: InkWell(
            onTap: onPressed,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (icon != null)
                      Icon(
                        icon,
                        size: 20,
                        color: selected
                            ? scheme.onPrimaryContainer
                            : scheme.onSurface,
                      )
                    else
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label!,
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 1.2,
                            fontWeight: FontWeight.w600,
                            color: selected
                                ? scheme.onPrimaryContainer
                                : scheme.onSurface,
                          ),
                        ),
                      ),
                    const SizedBox(height: 2),
                    Text(
                      name,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 10.5,
                        height: 1.2,
                        fontWeight: FontWeight.w500,
                        color:
                            (selected
                                    ? scheme.onPrimaryContainer
                                    : scheme.onSurface)
                                .withValues(alpha: 0.92),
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

/// 音频迷你悬浮窗位置持久化键（与 TTS 同逻辑、独立位置）。
const audioMiniPlayerPosKey = 'audio_mini_player_pos_v1';

/// 音频迷你悬浮窗：与 TTS 朗读迷你条完全一致——紧凑条只保留
/// 圆形封面、播放/暂停、下一章、关闭，无文字；点圆形封面回
/// 播放页；可拖动，松手吸附左/右边缘、纵向停在松手处，位置
/// 持久化。playing/paused/preparing 时显示，停止/完成/出错消失；
/// 在播放页点暂停后离开不弹（[AudioPlayerController.miniPlayerHidden]），
/// 在迷你窗自身点暂停保留浮窗；关闭 = 停止播放。
///
/// 挂载点是 shell（LibraryScreen）Stack，推入的播放页盖住它，
/// 回到根页重新出现。隐藏 WebView 嗅探宿主常驻（切章嗅探）。
class AudioMiniPlayer extends StatefulWidget {
  const AudioMiniPlayer({super.key, this.controller, this.onOpen});

  /// 测试注入；默认全局单例。
  final AudioPlayerController? controller;

  /// 点击封面回调；默认推入播放页。
  final VoidCallback? onOpen;

  @override
  State<AudioMiniPlayer> createState() => _AudioMiniPlayerState();
}

class _AudioMiniPlayerState extends State<AudioMiniPlayer> {
  static const _visibleStates = {'playing', 'paused', 'preparing'};
  static const _barHeight = 58.0;
  static const _barWidth = 190.0;

  bool? _snapRight;
  double _topRatio = 1;
  Offset? _dragPos;
  Offset _dragStartGlobal = Offset.zero;
  Offset _dragStartPos = Offset.zero;
  bool _userMoved = false;

  String? _coverBookId;
  Uint8List? _coverBytes;
  String? _itemCoverUrl;

  AudioPlayerController get _controller =>
      widget.controller ?? AudioPlayerController.instance;

  @override
  void initState() {
    super.initState();
    _restorePosition();
  }

  Future<void> _restorePosition() async {
    try {
      final raw = await _controller.repository?.getSetting(
        audioMiniPlayerPosKey,
      );
      if (!mounted || _userMoved || raw == null) return;
      final parts = raw.split(':');
      if (parts.length != 2) return;
      final ratio = double.tryParse(parts[1]);
      if (ratio == null) return;
      setState(() {
        _snapRight = parts[0] == 'right';
        _topRatio = ratio.clamp(0.0, 1.0);
      });
    } catch (_) {}
  }

  void _persistPosition() {
    final repo = _controller.repository;
    if (repo == null || _snapRight == null) return;
    unawaited(
      repo
          .setSetting(
            audioMiniPlayerPosKey,
            '${_snapRight! ? 'right' : 'left'}:${_topRatio.toStringAsFixed(4)}',
          )
          .catchError((_) {}),
    );
  }

  /// 圆形封面字节：书籍封面优先，扩展 item 封面地址次之，
  /// 都没有用 BookCover 生成式默认图（同播放页封面链）。
  void _ensureCover(Book book) {
    if (_coverBookId == book.id) return;
    _coverBookId = book.id;
    _coverBytes = null;
    _itemCoverUrl = null;
    final repo = _controller.repository;
    if (repo == null) return;
    unawaited(() async {
      final bytes = await loadBookCoverBytes(repo, book);
      if (!mounted || _coverBookId != book.id) return;
      if (bytes != null) {
        setState(() => _coverBytes = bytes);
        return;
      }
      try {
        final raw = await repo.getSetting(ExtensionStore.itemKey(book.id));
        if (raw == null || !mounted || _coverBookId != book.id) return;
        final item = (jsonDecode(raw) as Map).cast<String, dynamic>();
        final cover = (item['cover'] as String?)?.trim();
        if (cover != null && cover.isNotEmpty) {
          setState(() => _itemCoverUrl = cover);
        }
      } catch (_) {}
    }());
  }

  Widget _circularCover(Book book) {
    final fallback = BookCover(
      title: book.title,
      author: book.author,
      seed: book.id,
      borderRadius: BorderRadius.zero,
      shadows: const [],
    );
    final coverUrl = (_itemCoverUrl ?? _controller.content?.cover)?.trim();
    final Widget inner;
    if (_coverBytes != null) {
      inner = BookCover(
        title: book.title,
        author: book.author,
        seed: book.id,
        imageBytes: _coverBytes,
        borderRadius: BorderRadius.zero,
        shadows: const [],
      );
    } else if (coverUrl != null &&
        (coverUrl.startsWith('http://') || coverUrl.startsWith('https://'))) {
      inner = Image.network(
        coverUrl,
        fit: BoxFit.cover,
        width: 44,
        height: 66,
        cacheWidth: 176,
        headers: _controller.content?.headers,
        gaplessPlayback: true,
        loadingBuilder: (_, child, progress) =>
            progress == null ? child : fallback,
        errorBuilder: (_, _, _) => fallback,
      );
    } else {
      inner = fallback;
    }
    // BookCover 按 2:3 书封绘制，先 44x66 满幅再 cover 裁进圆形。
    return SizedBox(
      width: 44,
      height: 44,
      child: ClipOval(
        child: FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(width: 44, height: 66, child: inner),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    return Stack(
      children: [
        AudioWebViewSniffHost(controller: c),
        ListenableBuilder(
          listenable: c,
          builder: (context, _) {
            final book = c.book;
            if (book == null ||
                !_visibleStates.contains(c.state) ||
                c.miniPlayerHidden) {
              return const SizedBox.shrink();
            }
            _ensureCover(book);
            final size = MediaQuery.sizeOf(context);
            final insets = MediaQuery.paddingOf(context);
            const barWidth = _barWidth;
            final minTop = insets.top + 12;
            final maxTop = math.max(
              minTop,
              size.height - insets.bottom - 80 - _barHeight,
            );
            const leftEdge = 18.0;
            final rightEdge = size.width - 18 - barWidth;
            final restingLeft = _snapRight == false ? leftEdge : rightEdge;
            final defaultTop = (size.height - insets.bottom - 240 - _barHeight)
                .clamp(minTop, maxTop);
            final restingTop = _snapRight == null
                ? defaultTop
                : minTop + _topRatio * (maxTop - minTop);
            final pos = _dragPos ?? Offset(restingLeft, restingTop);

            void onPanStart(DragStartDetails details) {
              _dragStartGlobal = details.globalPosition;
              _dragStartPos = Offset(restingLeft, restingTop);
              setState(() => _dragPos = _dragStartPos);
            }

            void onPanUpdate(DragUpdateDetails details) {
              final delta = details.globalPosition - _dragStartGlobal;
              setState(() {
                _dragPos = Offset(
                  (_dragStartPos.dx + delta.dx).clamp(leftEdge, rightEdge),
                  (_dragStartPos.dy + delta.dy).clamp(minTop, maxTop),
                );
              });
            }

            void onPanEnd([DragEndDetails? _]) {
              final dropped = _dragPos;
              if (dropped == null) return;
              _userMoved = true;
              setState(() {
                _snapRight = dropped.dx + barWidth / 2 >= size.width / 2;
                _topRatio = maxTop > minTop
                    ? ((dropped.dy - minTop) / (maxTop - minTop)).clamp(
                        0.0,
                        1.0,
                      )
                    : 1;
                _dragPos = null;
              });
              _persistPosition();
            }

            return AnimatedPositioned(
              duration: _dragPos != null ? Duration.zero : MoliMotion.normal,
              curve: MoliMotion.curve,
              left: pos.dx,
              top: pos.dy,
              width: barWidth,
              child: _bar(
                context,
                book: book,
                onPanStart: onPanStart,
                onPanUpdate: onPanUpdate,
                onPanEnd: onPanEnd,
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _bar(
    BuildContext context, {
    required Book book,
    required GestureDragStartCallback onPanStart,
    required GestureDragUpdateCallback onPanUpdate,
    required void Function([DragEndDetails?]) onPanEnd,
  }) {
    final c = _controller;
    final semantic = MoliSemanticColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    // 与播放页一致（batch214/259）：取址 loading 期间只
    // 显示加载圈；按钮听 playbackNotifier 局部通知，稳定
    // 播放锁存翻转（不走整页通知）也能收圈变暂停图标。
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: MoliMotion.normal,
      curve: MoliMotion.curve,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 12 * (1 - t)),
          child: child,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(28),
        child: Container(
          height: _barHeight,
          padding: const EdgeInsets.fromLTRB(6, 6, 2, 6),
          decoration: BoxDecoration(
            color: semantic.card,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: semantic.hairline),
            boxShadow: MoliShadow.floating(Theme.of(context).brightness),
          ),
          child: Row(
            children: [
              GestureDetector(
                key: const ValueKey('audio-mini-player'),
                behavior: HitTestBehavior.opaque,
                onTap: widget.onOpen ?? () => _openPlayer(context),
                onPanStart: onPanStart,
                onPanUpdate: onPanUpdate,
                onPanEnd: onPanEnd,
                onPanCancel: () => onPanEnd(),
                child: Semantics(
                  button: true,
                  label: '回到播放页，《${book.title}》',
                  child: _circularCover(book),
                ),
              ),
              const SizedBox(width: 8),
              ValueListenableBuilder<({String state, bool spinning})>(
                valueListenable: c.playbackNotifier,
                builder: (context, playback, _) {
                  final playing = playback.state == 'playing';
                  final preparing = playback.spinning;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        key: const ValueKey('audio-mini-player-toggle'),
                        tooltip: playing ? '暂停播放' : '继续播放',
                        onPressed: preparing ? null : () => c.toggle(),
                        style: IconButton.styleFrom(
                          backgroundColor: semantic.accent,
                          foregroundColor: scheme.onPrimary,
                          disabledBackgroundColor: semantic.accent.withValues(
                            alpha: 0.35,
                          ),
                          minimumSize: const Size(44, 44),
                          maximumSize: const Size(44, 44),
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: preparing
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: MoliSpinner(
                                  strokeWidth: 2.2,
                                  color: scheme.onPrimary,
                                ),
                              )
                            : Icon(
                                playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 24,
                              ),
                      ),
                      IconButton(
                        key: const ValueKey('audio-mini-player-next'),
                        tooltip: '下一章',
                        onPressed: preparing || !c.canNextChapter
                            ? null
                            : () => c.skipChapter(1),
                        style: IconButton.styleFrom(
                          foregroundColor: scheme.onSurface,
                          minimumSize: const Size(40, 44),
                          maximumSize: const Size(40, 44),
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: const Icon(Icons.skip_next_rounded, size: 26),
                      ),
                    ],
                  );
                },
              ),
              IconButton(
                key: const ValueKey('audio-mini-player-close'),
                tooltip: '停止播放',
                onPressed: c.stop,
                style: IconButton.styleFrom(
                  foregroundColor: scheme.onSurfaceVariant,
                  minimumSize: const Size(36, 44),
                  maximumSize: const Size(36, 44),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openPlayer(BuildContext context) {
    final repo = _controller.repository;
    final book = _controller.book;
    if (repo == null || book == null) return;
    Navigator.of(context).push<void>(
      MoliPageRoute<void>(
        builder: (_) => AudioPlayerScreen(book: book, repository: repo),
      ),
    );
  }
}

/// 隐藏 WebView 嗅探宿主：扩展只给播放网页时加载该页，
/// 注入脚本扫描 audio/video/source、资源请求记录与页面
/// HTML 里的音频地址，嗅探到后回原生播放器播放。
/// 1×1 离屏，不拦触摸；无嗅探任务时不建 WebView。
class AudioWebViewSniffHost extends StatefulWidget {
  const AudioWebViewSniffHost({super.key, required this.controller});
  final AudioPlayerController controller;

  @override
  State<AudioWebViewSniffHost> createState() => _AudioWebViewSniffHostState();
}

class _AudioWebViewSniffHostState extends State<AudioWebViewSniffHost> {
  WebViewController? _web;
  Completer<String?>? _pending;
  Timer? _timer;
  late final Future<String?> Function(String, Map<String, String>) _fn = _sniff;

  @override
  void initState() {
    super.initState();
    widget.controller.registerSniffer(_fn);
  }

  @override
  void dispose() {
    widget.controller.unregisterSniffer(_fn);
    _timer?.cancel();
    if (_pending != null && !_pending!.isCompleted) _pending!.complete(null);
    super.dispose();
  }

  static const _scanScript = r'''
(function(){
  if (window.__moliSniff) return; window.__moliSniff = true;
  function send(list){
    try { MoliSniff.postMessage(JSON.stringify(list)); } catch(e) {}
  }
  function scan(){
    var out = [];
    document.querySelectorAll('audio,video,source').forEach(function(el){
      var u = el.currentSrc || el.src || el.getAttribute('src');
      if (u) out.push(u);
      try { el.muted = true; el.pause(); } catch(e) {}
    });
    try {
      performance.getEntriesByType('resource').forEach(function(r){
        out.push(r.name);
      });
    } catch(e) {}
    var html = document.documentElement ? document.documentElement.innerHTML : '';
    var re = /https?:[^"'\s<>\\]+\.(?:mp3|m4a|aac|ogg|opus|flac|wav|m3u8)(?:\?[^"'\s<>\\]*)?/gi;
    var m; while ((m = re.exec(html)) !== null) out.push(m[0]);
    if (out.length) send(out);
  }
  scan();
  var n = 0;
  var iv = setInterval(function(){
    scan();
    if (++n === 6) {
      var btn = document.querySelector(
        '[class*="play" i],[id*="play" i],button');
      if (btn) { try { btn.click(); } catch(e) {} }
    }
    if (n > 40) clearInterval(iv);
  }, 500);
})();
''';

  Future<String?> _sniff(String page, Map<String, String> headers) async {
    if (_pending != null && !_pending!.isCompleted) _pending!.complete(null);
    final completer = Completer<String?>();
    _pending = completer;
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 28), () {
      if (!completer.isCompleted) completer.complete(null);
      if (mounted) setState(() => _web = null);
    });
    final web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) => _inject(),
          onPageFinished: (_) => _inject(),
          onNavigationRequest: (request) {
            final found = pickSniffedAudioUrl([request.url]);
            if (found != null) {
              _finish(found);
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
      )
      ..addJavaScriptChannel(
        'MoliSniff',
        onMessageReceived: (message) {
          try {
            final list = (jsonDecode(message.message) as List).map((e) => '$e');
            final found = pickSniffedAudioUrl(list);
            if (found != null) _finish(found);
          } catch (_) {}
        },
      );
    if (mounted) setState(() => _web = web);
    try {
      final playerHtml = decodeCustomPlayerHtml(page);
      if (playerHtml != null) {
        await web.loadHtmlString(playerHtml);
      } else {
        await web.loadRequest(Uri.parse(page), headers: headers);
      }
    } catch (_) {
      _finish('');
      return null;
    }
    return completer.future;
  }

  void _inject() {
    _web?.runJavaScript(_scanScript).catchError((_) {});
  }

  void _finish(String url) {
    _timer?.cancel();
    if (_pending != null && !_pending!.isCompleted) _pending!.complete(url);
    if (mounted) setState(() => _web = null);
  }

  @override
  Widget build(BuildContext context) {
    final web = _web;
    return Positioned(
      left: 0,
      top: 0,
      width: 1,
      height: 1,
      child: IgnorePointer(
        child: web == null
            ? const SizedBox.shrink()
            : Opacity(opacity: 0.01, child: WebViewWidget(controller: web)),
      ),
    );
  }
}
