import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../data/library_repository.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../../widgets/moli_spinner.dart';
import '../extensions/extension_buttons.dart';
import '../extensions/extension_http.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_store.dart';
import 'audio_player_screen.dart' show formatAudioSpeed, formatAudioTime;
import 'change_source.dart';
import 'contents_sheet.dart';
import 'cover_artwork.dart';
import 'danmaku_overlay.dart';
import 'playback_arbiter.dart';
import 'player_settings.dart';
import 'tts_engine.dart' show TtsReadingController;
import 'stats_banking.dart';

/// 视频容器：全屏黑底白字白图标（不用胶囊白蓝）、
/// 点按呼出/隐藏菜单、双击左右快退/快进10秒、横滑进度、
/// 倍速/选集/画质、字幕三行（上灰模糊/中白/下灰模糊，
/// 无字幕不显示）、断点续播、WebView 嗅探后原生 VideoView
/// 播放（mp4/webm/m3u8 等，headers 带 Referer/UA）。
/// 横竖屏两档手动切换（竖屏/横屏），不自动探测，默认竖屏。

/// 画面铺满保持比例（contain）：在可用区域内取最大尺寸，
/// 居中显示，黑边对称。未知尺寸时先按 16:9 锁比例
/// （batch122）：旧实现占满区域，横竖屏切换时画面盒
/// 比例随屏幕翻转（竖 9:19 ⇄ 横 19:9），Surface 旧
/// 缓冲被拉到新盒子上一帧即变形；锁 16:9 后转屏盒子
/// 比例恒定，真尺寸到达再一次落位（原生 SCALE_TO_FIT
/// 在盒内留黑边，画面本身不变形）。
Size videoContainSize(Size bounds, int? width, int? height) {
  if (width == null || height == null || width <= 0 || height <= 0) {
    width = 16;
    height = 9;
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

/// 回前台是否必须重新全量重载：同一原生播放器还 prepared、
/// 地址没变、无错误时什么都不做（退后台从未暂停、位置连续），
/// 绝不 seek/resume 打断。只有播放器已死/报错/地址对不上
/// 才兜底重载。
bool videoResumeNeedsReload({
  required bool prepared,
  required bool error,
  required int durationMs,
  required String? nativeUrl,
  required String? expectedUrl,
}) {
  if (!prepared || error || durationMs <= 0) return true;
  if (expectedUrl == null || expectedUrl.isEmpty) return true;
  // 旧原生未回 currentUrl 时不误判重载（prepared 已证明活着）。
  if (nativeUrl != null && nativeUrl.isNotEmpty && nativeUrl != expectedUrl) {
    return true;
  }
  return false;
}

/// 继续播放起始集解析（batch281）：进度只存章节下标时，
/// 目录刷新在前面插入片花/卷/新集，下标漂移会进错集且
/// 显示集数与实际不符。故进度另存 locator，恢复时先按
/// locator 在当前目录里定位，找不到才退回下标；落点是
/// 卷行时顺延到下一个可播章。明确指定集（目录选集/书签）
/// 优先，不受进度 locator 影响。
int videoResolveStartChapter({
  required List<ChapterMeta> metas,
  int? initialChapter,
  int? progressIndex,
  String? progressLocator,
}) {
  if (metas.isEmpty) return 0;
  var start = initialChapter ?? progressIndex ?? 0;
  if (initialChapter == null &&
      progressLocator != null &&
      progressLocator.isNotEmpty) {
    // 重复 locator（batch287）：部分源每集 id 相同靠 extra
    // 区分，indexWhere 取第一个会永远跳回第 1 集；取离
    // 进度下标最近的一集，目录小幅增删时仍落回原集附近。
    var best = -1;
    var bestDistance = 1 << 30;
    for (var i = 0; i < metas.length; i++) {
      if (metas[i].locator != progressLocator) continue;
      final distance = (i - start).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        best = i;
      }
    }
    if (best >= 0) start = best;
  }
  start = start.clamp(0, metas.length - 1);
  if (metas[start].isVolume) {
    for (var i = start + 1; i < metas.length; i++) {
      if (!metas[i].isVolume) return i;
    }
    for (var i = start - 1; i >= 0; i--) {
      if (!metas[i].isVolume) return i;
    }
  }
  return start;
}

/// 嗅探到的真实地址落章节缓存的有效期：签名地址寿命未知，
/// 扩展自带 expiresAt 时用扩展的；没有则给 6 小时，过期
/// 自动重嗅探。旧实现嗅探结果只活在内存，退出重进每章
/// 重新嗅探（最长 12 秒）——退出重进重新加载的根因之一。
int videoSniffedCacheExpiryMs(int nowMs) =>
    nowMs + const Duration(hours: 6).inMilliseconds;

/// 复制 VideoContent 并替换部分字段，其余（fallbackHtml/
/// 画质/弹幕/解密/封面等）全部保留。旧嗅探路径手写新对象
/// 丢 fallbackHtml/qualities，原生失败无兜底、画质消失。
VideoContent videoContentWith(
  VideoContent from, {
  String? url,
  Map<String, String>? headers,
  int? expiresAt,
  List<AudioLyricLine>? lyrics,
  List<DanmakuItem>? danmaku,
}) {
  return VideoContent(
    url: url ?? from.url,
    headers: headers ?? from.headers,
    duration: from.duration,
    lyrics: lyrics ?? from.lyrics,
    title: from.title,
    cover: from.cover,
    expiresAt: expiresAt ?? from.expiresAt,
    format: url != null ? videoFormatOf(url) : from.format,
    webviewUrl: from.webviewUrl,
    webviewHtml: from.webviewHtml,
    webviewBaseUrl: from.webviewBaseUrl,
    subtitleUrl: from.subtitleUrl,
    qualities: from.qualities,
    width: from.width,
    height: from.height,
    dataBase64: from.dataBase64,
    danmaku: danmaku ?? from.danmaku,
    danmakuUrl: from.danmakuUrl,
    decryptScheme: from.decryptScheme,
    decryptKey: from.decryptKey,
    decryptKid: from.decryptKid,
    fallbackHtml: from.fallbackHtml,
  );
}

/// 控件层不透明度：上下滑拖动/转屏期间淡出，画面跟手时
/// 控件不钉在原地与滑动画面割裂；落位/转完淡回。
double videoChromeOpacity({
  required bool controlsVisible,
  required bool pageDragging,
  required bool rotating,
}) => (controlsVisible && !pageDragging && !rotating) ? 1 : 0;

/// 中央按钮是否只显示加载圈（batch214，batch223 修订）：
/// 取址/缓冲中、play 已下达但首帧未出、以及首帧已出
/// 但还没稳定播放（位置连续推进且不缓冲）时都只转圈。
/// 旧判定首帧信号一到就变暂停图标，下一轮缓冲判定
/// 又变回转圈，加载成功前来回闪。稳定播放锁存后才
/// 显示播放/暂停状态；用户主动暂停、出错/兜底不转圈。
bool videoButtonSpinning({
  required bool loading,
  required bool buffering,
  required bool firstFrameSeen,
  required bool playing,
  required bool hasError,
  required bool fallbackVisible,
  bool stablePlaying = true,
  bool userPaused = false,
}) =>
    !hasError &&
    !fallbackVisible &&
    !userPaused &&
    (loading || buffering || (playing && !firstFrameSeen) || !stablePlaying);

/// 首帧看门狗动作：play 已下达但长时间无首帧（原生卡在
/// prepare/首片请求挂死）时先自动重播一次，仍无首帧就
/// 明确报错给重试入口——不再无限转圈。慢网给足 15 秒，
/// 只防挂死不催正常缓冲；后台/兜底/已报错不介入。
enum VideoFirstFrameAction { wait, retry, fail }

VideoFirstFrameAction videoFirstFrameAction({
  required Duration elapsed,
  required int retries,
  required bool firstFrameSeen,
  required bool hasError,
  required bool fallbackVisible,
  required bool backgrounded,
}) {
  if (firstFrameSeen || hasError || fallbackVisible || backgrounded) {
    return VideoFirstFrameAction.wait;
  }
  if (elapsed < const Duration(seconds: 15)) {
    return VideoFirstFrameAction.wait;
  }
  return retries < 1 ? VideoFirstFrameAction.retry : VideoFirstFrameAction.fail;
}

/// 有声无画判定（batch277）：原生已在播、位置推进、确有
/// 视频轨（宽>0），但原生首帧信号（rendering start/纹理
/// 更新）迟迟不来 = Surface 没真正上屏。旧判定拿「位置
/// 推进」冒充首帧，海报撤掉、看门狗取消，黑屏有声永不
/// 自愈。持续 3 秒先重挂 Surface（最多两次），仍无画
/// 强制重播一次。
enum VideoNoPictureAction { wait, rebindSurface, reload }

VideoNoPictureAction videoNoPictureAction({
  required bool playing,
  required int positionMs,
  required int videoWidth,
  required bool nativeFirstFrame,
  required Duration? noPictureFor,
  required int rebinds,
}) {
  if (!playing || positionMs <= 0 || videoWidth <= 0 || nativeFirstFrame) {
    return VideoNoPictureAction.wait;
  }
  if (noPictureFor == null || noPictureFor < const Duration(seconds: 3)) {
    return VideoNoPictureAction.wait;
  }
  return rebinds < 2
      ? VideoNoPictureAction.rebindSurface
      : VideoNoPictureAction.reload;
}

/// 回前台恢复判定（batch277）：resume 下达后必须以原生
/// snapshot 复查为准，旧实现 resume 失败被吞仍写
/// _playing=true，UI 以为在播、原生已暂停，用户第一下
/// 点按走暂停分支无事发生、第二下才播。
enum VideoResumeVerifyAction { done, retryResume, reload }

VideoResumeVerifyAction videoResumeVerifyAction({
  required bool wantPlaying,
  required bool nativePlaying,
  required bool prepared,
  required int retries,
}) {
  if (!wantPlaying || nativePlaying) return VideoResumeVerifyAction.done;
  if (!prepared) return VideoResumeVerifyAction.reload;
  return retries < 1
      ? VideoResumeVerifyAction.retryResume
      : VideoResumeVerifyAction.reload;
}

/// 后台挂岛意图（batch317）：本地 _playing 轮询可能滞后，
/// 缓冲/系统焦点暂停时以原生 desiredPlaying/pausedBySystem
/// 为准；用户主动暂停不挂。
bool videoBackgroundAttachWanted({
  required bool playing,
  required bool loading,
  required bool userPaused,
  bool desiredPlaying = false,
  bool pausedBySystem = false,
}) => !userPaused && (playing || loading || desiredPlaying || pausedBySystem);

/// 回前台是否自动续播（batch317）：系统暂停不冒充岛上
/// 用户暂停；pausedByExternalControl 为真永不自动续。
bool videoResumeWantPlaying({
  required bool wasPlayingBeforeBg,
  bool desiredPlaying = false,
  bool pausedBySystem = false,
  required bool pausedByUser,
}) => !pausedByUser && (wasPlayingBeforeBg || desiredPlaying || pausedBySystem);

/// 缓冲看门狗动作（batch190）：首帧后中途缓冲且位置
/// 15 秒不推进，先自动重播一次，再 15 秒仍不动明确报错
/// 停圈——旧实现只有首帧看门狗，中途缓冲挂死无限转圈。
enum VideoBufferingAction { wait, retry, fail }

VideoBufferingAction videoBufferingAction({
  required Duration elapsed,
  required bool positionAdvanced,
  required int retries,
}) {
  if (positionAdvanced || elapsed < const Duration(seconds: 15)) {
    return VideoBufferingAction.wait;
  }
  return retries < 1 ? VideoBufferingAction.retry : VideoBufferingAction.fail;
}

/// 原生 MediaPlayer 错误码转明确文案（batch190）：旧实现
/// 只回 error 布尔，界面只有一句「播放失败」看不出原因。
String videoNativeErrorText(int? what, int? extra) {
  final detail = switch (extra) {
    -1004 => '网络读取失败（地址失效/防盗链/网络中断）',
    -1007 => '视频数据损坏或不是有效视频',
    -1010 => '不支持的视频编码/格式',
    -110 => '网络超时',
    _ => switch (what) {
      100 => '播放服务中断',
      _ => '原生播放器报错',
    },
  };
  final codes = [
    if (what != null) 'what=$what',
    if (extra != null) 'extra=$extra',
  ].join(' ');
  return '视频播放失败：$detail${codes.isEmpty ? '' : '（$codes）'}，可重试或换源';
}

/// 邻集预取是否该启动：首帧已出且当前集缓冲/播放有余量
/// 才预取，绝不与当前集首片抢带宽和扩展 worker 队列
/// （旧实现加载完 500ms 就双邻集并发预取，当前集还没
/// 出画面带宽已被邻集占走，越预取越转圈）。
bool videoPrefetchReady({
  required bool firstFrameSeen,
  required double buffered,
  required int positionSeconds,
}) => firstFrameSeen && (buffered >= 0.2 || positionSeconds >= 15);

/// 横滑快进/快退秒数（batch235）：跟随拖动距离增减，不再
/// 速度一过阈值固定 ±15 秒。32px 死区内小滑动返回 0 不
/// 误触；整屏宽拖动约跳全长 1/4（夹在 30–180 秒），
/// 半屏约一半，拖多少跳多少、拖动中实时显示、松手 seek。
int videoHorizontalSeekSeconds({
  required double dragDx,
  required double screenWidth,
  required Duration duration,
}) {
  const deadZone = 32.0;
  final absDx = dragDx.abs();
  if (absDx < deadZone || screenWidth <= deadZone) return 0;
  final spanSeconds = duration.inSeconds <= 0
      ? 120.0
      : (duration.inSeconds / 4).clamp(30.0, 180.0);
  final seconds = ((absDx - deadZone) / (screenWidth - deadZone) * spanSeconds)
      .round();
  if (seconds <= 0) return 0;
  return dragDx > 0 ? seconds : -seconds;
}

/// 从文本（画质名/地址）里认具体分辨率档位：720p、1280x720、
/// /720/、height=720、4K/FHD/HD/SD 等。认不出返回 null，
/// 不编造档位。
String? videoResolutionLabelOf(String text) {
  final lower = text.toLowerCase();
  final p = RegExp(
    r'(?<![0-9])(2160|1440|1080|720|576|540|480|360|240)\s*p(?![a-z0-9])',
  ).firstMatch(lower);
  if (p != null) return '${p.group(1)}p';
  final wh = RegExp(r'(?<![0-9])(\d{3,4})\s*[x×]\s*(\d{3,4})(?![0-9])')
      .firstMatch(lower);
  if (wh != null) {
    final w = int.parse(wh.group(1)!);
    final h = int.parse(wh.group(2)!);
    return '${w < h ? w : h}p';
  }
  final named = RegExp(
    r'(?:height|quality|resolution|res|h)[=_/-](2160|1440|1080|720|576|540|480|360|240)(?![0-9])',
  ).firstMatch(lower);
  if (named != null) return '${named.group(1)}p';
  final segment = RegExp(
    r'[/_-](2160|1440|1080|720|576|540|480|360|240)(?:[/_.-]|$)',
  ).firstMatch(lower);
  if (segment != null) return '${segment.group(1)}p';
  if (RegExp(r'(?<![a-z0-9])4k(?![a-z0-9])').hasMatch(lower) ||
      lower.contains('uhd')) {
    return '2160p';
  }
  if (RegExp(r'(?<![a-z0-9])2k(?![a-z0-9])').hasMatch(lower) ||
      lower.contains('qhd')) {
    return '1440p';
  }
  if (lower.contains('fhd') || lower.contains('fullhd')) return '1080p';
  if (RegExp(r'(?<![a-z])hd(?![a-z])').hasMatch(lower)) return '720p';
  if (RegExp(r'(?<![a-z])sd(?![a-z])').hasMatch(lower)) return '480p';
  if (RegExp(r'(?<![a-z])ld(?![a-z])').hasMatch(lower)) return '360p';
  return null;
}

/// 一档画质的显示名（batch235）：菜单/抽屉不显示笼统的
/// 「画质」。优先名字里的具体档位，其次地址里的档位，
/// 当前档再用实际播放尺寸短边（720×1280 竖屏即 720p）；
/// 名字本身具体（如「高清」）原样保留；全认不出才回退
/// [fallback]（如档位序号），绝不显示「画质」二字。
String videoQualityDisplayLabel({
  required String label,
  required String url,
  int? actualWidth,
  int? actualHeight,
  String fallback = '自动',
}) {
  final trimmed = label.trim();
  final fromLabel = videoResolutionLabelOf(trimmed);
  if (fromLabel != null) return fromLabel;
  final generic =
      trimmed.isEmpty ||
      const {
        '画质',
        '默认',
        '自动',
        '原画',
        'quality',
        'default',
        'auto',
      }.contains(trimmed.toLowerCase());
  if (!generic) return trimmed;
  final fromUrl = videoResolutionLabelOf(url);
  if (fromUrl != null) return fromUrl;
  if (actualWidth != null &&
      actualHeight != null &&
      actualWidth > 0 &&
      actualHeight > 0) {
    return '${actualWidth < actualHeight ? actualWidth : actualHeight}p';
  }
  if (trimmed == '原画') return trimmed;
  return fallback;
}

/// 当前画质档下标（batch235）：先按实际播放地址对档位
/// 地址，再按内容默认地址，最后按实际尺寸短边对档位
/// 分辨率；都对不上返回 -1（未知，不冒认某一档）。
int videoCurrentQualityIndex({
  required List<({String label, String url})> qualities,
  String? activeUrl,
  String? contentUrl,
  int? actualWidth,
  int? actualHeight,
}) {
  for (final url in [activeUrl, contentUrl]) {
    if (url == null || url.isEmpty) continue;
    final i = qualities.indexWhere((q) => q.url == url);
    if (i >= 0) return i;
  }
  if (actualWidth != null &&
      actualHeight != null &&
      actualWidth > 0 &&
      actualHeight > 0) {
    final actual =
        '${actualWidth < actualHeight ? actualWidth : actualHeight}p';
    final i = qualities.indexWhere(
      (q) =>
          videoResolutionLabelOf(q.label) == actual ||
          videoResolutionLabelOf(q.url) == actual,
    );
    if (i >= 0) return i;
  }
  return -1;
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

  /// 保留会话提示（batch279）：原生保留播放器同集重进不
  /// 重新缓冲，但 Dart 新页不知道位置/时长，重进盖海报、
  /// 时长归零、按旧进度 seek，像重新加载。退出时记下
  /// 书/集/位置/时长，同集重进直接种子上屏。
  static ({
    String bookId,
    int chapter,
    String? locator,
    Duration position,
    Duration duration,
  })?
  _retainedHint;
  bool _retainedReentry = false;

  /// 当前活跃视频页（batch283 clearCache 失效用）：页
  /// dispose 后保留注册，保留会话也要能被清掉。
  static _VideoPlayerScreenState? _activeState;
  static bool _invalidateRegistered = false;

  static void _registerInvalidate() {
    if (_invalidateRegistered) return;
    _invalidateRegistered = true;
    PlaybackArbiter.registerVideoInvalidate(
      prepare: _prepareInvalidateVideo,
      complete: _completeInvalidateVideo,
    );
  }

  /// clearCache 前（batch283）：保留会话正是这本书就清
  /// 提示并释放原生保留播放器（旧地址流），页还开着
  /// 先存进度暂停，清后 complete 按新地址重载。
  static Future<bool> _prepareInvalidateVideo(String bookId) async {
    var hit = false;
    if (_retainedHint?.bookId == bookId) {
      _retainedHint = null;
      hit = true;
      try {
        await const MethodChannel('com.moli.reader/video_prewarm')
            .invokeMethod<void>('releaseRetained');
      } catch (_) {}
    }
    final active = _activeState;
    if (active != null && active.mounted && active.widget.book.id == bookId) {
      hit = true;
      active._saveProgress();
      active._retainedReentry = false;
      active._playing = false;
      if (active._viewId >= 0) {
        try {
          await _channel.invokeMethod('stop', {'viewId': active._viewId});
        } catch (_) {}
      }
    }
    return hit;
  }

  /// clearCache 后：页还开着这本书按新地址重载当前集
  /// （位置保留），不留黑屏等用户点。
  static Future<bool> _completeInvalidateVideo(String bookId) async {
    final active = _activeState;
    if (active == null || !active.mounted) return false;
    if (active.widget.book.id != bookId) return false;
    await active._loadChapter(
      active._chapter,
      position: active._position,
      forceRefresh: true,
    );
    return true;
  }

  List<ChapterMeta> _metas = const [];
  int _chapter = 0;

  /// 起始集已解析（batch287）：_init 查完目录/进度/locator
  /// 前 _chapter 只是初始 0，此时 dispose/切后台/音频仲裁
  /// 的 _saveProgress 会把进度覆盖回第 1 集（locator 也
  /// 可能被第 1 集覆盖）。解析完成前禁止落盘进度。
  bool _startResolved = false;

  /// 进度 locator 在当前目录找不到（batch287）：多半是目录
  /// 懒加载未补全就进了容器、落点被夹到末集。此时退出/
  /// 节流保存会把原进度覆盖成夹到的错集，目录补全后也
  /// 回不去。用户明确切集前禁止落盘，保留原进度/locator。
  bool _preserveUnresolvedProgress = false;
  int _unresolvedStartChapter = -1;

  /// 首进页码已同步（batch289）：继续播放 initialChapter
  /// 为 null、PageController 初始页 0，_init 在转场期内
  /// 解析出进度集后 _loadChapter 对仍是空目录 1 页的
  /// PageView jumpToPage(进度集)，越界跳页触发框架
  /// ballistic 弹簧回拉第 0 页；扩页上屏后弹簧带负速度
  /// 重新定靶落上一集，onPageChanged 当用户切集改写
  /// _chapter 并落盘——继续播放错集的单一主因。扩页后
  /// （转场落定 / 首进加载收尾）再同步页码，同步完成前
  /// onPageChanged 不当切集。明确选集入口初始页即目标集、
  /// 起始集为第 1 集时页码本就一致，不守卫。
  bool _initialPageSyncDone = false;

  /// 扩页上屏后把页码同步到当前集（batch289）：此时
  /// PageView itemCount 已是目录集数，jumpToPage 在
  /// 范围内不再被弹簧拉回。同步成功后解除 onPageChanged
  /// 首进守卫，上下滑切集恢复正常。
  void _syncPageToChapter() {
    if (!mounted || !_startResolved || _metas.isEmpty) return;
    if (_pageController.hasClients &&
        (_pageController.page?.round() ?? _chapter) != _chapter) {
      _pageController.jumpToPage(_chapter);
    }
    if (!_pageController.hasClients ||
        (_pageController.page?.round() ?? _chapter) == _chapter) {
      _initialPageSyncDone = true;
    }
  }

  /// 目录后台刷新（batch140）：新集追加时原位扩选集，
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
      if (!mounted) return;
      if (ExtensionStore.tocExtendsSession(_metas, fresh) &&
          fresh.length != _metas.length) {
        setState(() => _metas = fresh);
      }
    }());
  }

  VideoContent? _content;
  List<AudioLyricLine> _subtitles = const [];

  /// 弹幕：开关/透明度/字号全局持久化，默认开。
  List<DanmakuItem> _danmaku = const [];
  bool _danmakuOn = true;
  double _danmakuOpacity = 0.85;
  double _danmakuFontSize = 16;

  /// 弹幕区域档位：三条、五条、半屏、全屏可选（前两档
  /// 存量值仍为 0.25、1/3，区域按固定条数规划）。
  double _danmakuArea = 1.0;

  /// 弹幕稳定安全区缓存（batch214）：按横/竖屏各一份，
  /// 只增不减。系统栏显隐会改 viewPadding 原始值，
  /// 弹幕区域只认冻结值，呼出菜单不下移、不重排。
  EdgeInsets? _danmakuPaddingPortrait;
  EdgeInsets? _danmakuPaddingLandscape;

  EdgeInsets _stableDanmakuPadding(BuildContext context, bool landscape) {
    final current = MediaQuery.viewPaddingOf(context);
    final stable = danmakuStableViewPadding(
      landscape ? _danmakuPaddingLandscape : _danmakuPaddingPortrait,
      current,
    );
    if (landscape) {
      _danmakuPaddingLandscape = stable;
    } else {
      _danmakuPaddingPortrait = stable;
    }
    return stable;
  }

  bool _loading = true;
  bool _playing = false;

  /// 浏览时长记账（batch144）：实际播放时计入（含后台续播），
  /// 暂停不计；可见自定义播放器兜底时按前台停留计。
  final _statsBanker = StatsTimeBanker();
  bool _finishedWork = false;

  void _syncStatsCounting() {
    _statsBanker.setCounting(_playing || _fallbackVisible);
  }

  bool _showControls = true;
  // 锁定（batch184/188）：竖屏下一集下方、横屏右侧，
  // 锁定时只留锁定按钮。
  bool _locked = false;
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

  /// 播放器设置（batch180）：默认方向/长按倍速/双击动作。
  PlayerSettings _playerSettings = playerSettingsCache.value;
  bool _orientationTouched = false;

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

  /// 光圈一律延时 450ms 才亮（首进也一样）：章节缓存命中
  /// 的退出重进在 450ms 内出画面，不再闪一圈「重新加载」；
  /// 真慢（现取/嗅探）才亮圈。海报层盖住等待期，不黑屏。
  bool get _spinnerVisible =>
      _error == null &&
      !_fallbackVisible &&
      !_pageDragging &&
      (((_loading || (_playing && !_firstFrameSeen)) &&
              _loadingSpinnerDelayed) ||
          _buffering);

  /// 按钮处转圈不延时（batch98）：加载一开始暂停/播放
  /// 按钮就转圈；batch214 首帧未出也只转圈，首帧就绪
  /// 才变暂停图标，不闪暂停钮。延时只管独立光圈层
  /// 防缓存快切闪圈。
  bool get _buttonSpinning => videoButtonSpinning(
    loading: _loading,
    buffering: _buffering,
    firstFrameSeen: _firstFrameSeen,
    playing: _playing,
    hasError: _error != null,
    fallbackVisible: _fallbackVisible,
    stablePlaying: _stablePlaying,
    userPaused: _userPaused,
  );

  /// 入场转场完成 Future：数据/缓存/嗅探立即开始与转场
  /// 并行，只把建平台视图（赋值 _content 触发 AndroidView）
  /// 压到转场后——旧实现整段初始化等转场播完才启动，
  /// 退出重进白等一遍转场+串行查库，像重新加载。
  Future<void>? _entranceDone;

  /// batch242：入场转场未播完时，封面/设置/目录晚到只存
  /// 数据不 setState——每次整页重建都让转场帧重绘整页
  /// （海报/渐变/控件），是任意页面进播放器掉帧主因之一。
  /// 转场完成统一重建一次，晚到数据一帧全上。
  bool _entranceSettled = false;

  void _rebuildUnlessEntering() {
    if (_entranceSettled && mounted) setState(() {});
  }

  /// 海报交叉淡入层：首进/切集时封面海报盖住黑屏/旧集
  /// 最后一帧，新集首帧就绪（播放且不缓冲）后淡出到真
  /// 画面，不再海报→黑屏→画面的硬切闪动割裂。
  int? _posterChapter;
  bool _posterVisible = false;
  Timer? _posterTimer;

  /// 转屏中：控件淡出、画面盒一次落位（不动画，batch122），转完淡回。
  bool _rotating = false;
  Timer? _rotateTimer;

  /// 后台世代：切后台/回前台各 +1，交接异步流程回来发现
  /// 世代已变（用户已回前台）就放弃，不把已续播的画面
  /// 再暂停/把后台音频服务起在前台上。
  int _bgGen = 0;
  bool _resuming = false;

  /// 已对某平台视图下达 play 的（viewId|集|地址）：建视图
  /// 回调与 _loadChapter 谁先谁后只播一次，防同地址连发
  /// 两次 setVideoURI 二次缓冲。
  String? _playedKey;
  bool _alreadyPlayed(int viewId, int chapter, String url) =>
      _playedKey == '$viewId|$chapter|$url';
  void _markPlayed(int viewId, int chapter, String url) =>
      _playedKey = '$viewId|$chapter|$url';
  int _lastSubtitleIndex = -2;
  bool _buffering = false;
  int _bufferingPolls = 0;

  /// 加载阶段文案（batch190）：转圈时明示在等什么
  /// （取地址/嗅探/缓冲），不再只有一个圈。
  String _loadStage = '加载中…';

  /// 缓冲看门狗（batch190）：缓冲开始时刻/位置/已重播次数。
  DateTime? _bufferingSince;
  int _bufferingStartPositionMs = 0;
  int _bufferingRetries = 0;

  /// snapshot 连续失败次数：通道挂死时明确报错停圈。
  int _snapshotFailures = 0;
  int _lastPolledPositionMs = -1;
  DateTime _lastSaveAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _prefetchedNext = false;
  Timer? _prefetchTimer;

  /// 加载世代：快速切集/上下滑时旧集取址回来不得覆盖
  /// 新集画面与 loading 状态（旧实现无世代守卫，慢的旧
  /// 请求后到会把新集冲掉、finally 还会误关新集光圈）。
  int _loadGen = 0;

  /// 首帧看门狗：play 下达后计时，无首帧先自动重播一次，
  /// 仍无首帧明确报错，不无限转圈。
  Timer? _firstFrameTimer;

  /// 平台视图看门狗（batch281）：地址已到但 AndroidView
  /// 迟迟不建（_viewId<0），play 永不下达、首帧看门狗
  /// 不启动，界面一直转圈。10 秒未建明确报错给重试。
  Timer? _viewWatchdogTimer;
  DateTime? _playIssuedAt;
  bool _firstFrameSeen = false;

  /// 稳定播放锁存（batch223，batch224 一轮干净信号即
  /// 置真及时收圈）：中央按钮在此之前只转圈不闪暂停；
  /// 切集/重播重置。用户主动暂停单独记，不被锁存挡住。
  bool _stablePlaying = false;
  bool _userPaused = false;
  int _firstFrameRetries = 0;
  DateTime? _noPictureSince;
  int _surfaceRebinds = 0;

  /// 字幕/弹幕延后取：不与首帧抢扩展 worker 与带宽。
  Timer? _auxTimer;

  /// 轮询防重叠：snapshot 通道慢时不堆叠并发调用。
  bool _pollInFlight = false;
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
  String? _pendingBackgroundNotice;

  /// 换源后旧书已删，dispose 不再回写旧进度。
  bool _switchedAway = false;
  Uint8List? _coverBytes;

  /// 封面预载 Future：切后台挂岛前等它完成（限时），
  /// 不再因预载未完就带空封面交接、岛上无图。
  Future<Uint8List?>? _coverFuture;

  /// 当前实际播放地址/解密（画质切换后与 content.url 不同）：
  /// 回前台判定同一播放器地址、CENC 兜底重载用。
  String? _activeUrl;
  String? _activeDecryptScheme;
  String? _activeDecryptKey;
  String? _activeDecryptKid;

  /// 当前画质档下标（batch235）：切换成功才更新，失败保留
  /// 旧档；切集重置后按地址/实际尺寸重新判定。-1 未知。
  int _currentQualityIndex = -1;

  /// 正在后台准备的新画质档下标与世代：准备期间旧画面
  /// 照常播不转圈；再选/切集/超时取消旧准备，迟到结果
  /// 按世代作废不覆盖。
  int? _switchingQualityIndex;
  int _qualitySwitchGen = 0;

  /// 横滑拖动累计位移与已显示秒数（batch235）：拖动中
  /// 只显示不 seek，松手才跳；秒数没变不重复 setState。
  double _hDragDx = 0;
  int _hDragSeconds = 0;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // main 的 onResume 会把系统栏改回 edgeToEdge；本页
      // 观察者注册更晚、回调更晚，强制重申当前栏状态。
      _syncBars(_desiredBars, force: true);
      // 没真切过后台（只是 inactive：下拉通知栏/权限弹窗/
      // 分屏焦点变化）回来什么都不做，画面原样续播。旧实现
      // inactive 也标 _backgrounded、resumed 无条件重新
      // setVideoURI，下拉一下通知栏回来就全量重新加载。
      if (!_backgrounded) {
        // 只是下拉通知栏等瞬态失焦：撤掉预挂的岛，
        // 画面原样续播（batch292）。
        if (_backgroundActive) {
          _backgroundActive = false;
          _bgGen++;
          unawaited(
            _audioChannel.invokeMethod<void>('detachVideo').catchError((_) {}),
          );
        }
        return;
      }
      _backgrounded = false;
      _bgGen++;
      _resumeFromBackground();
    } else if (state == AppLifecycleState.inactive) {
      // 瞬态失焦：落盘进度；播放中预挂岛（batch292）。
      // 音频前台服务在前台开播时已启动，视频旧实现等
      // paused/hidden 才 attachVideo，此时应用已在后台，
      // Android 12+ 后台启动前台服务受限（ColorOS 更严），
      // 挂岛失败被吞、播放无前台服务护着被打断。
      // inactive 时应用仍在前台，先把服务挂上；真切后台
      // 直接沿用，只是下拉通知栏回来在 resumed 撤掉。
      _saveProgress();
      _attachBackgroundSession();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (!_backgrounded) {
        _backgrounded = true;
        _bgGen++;
        _resumePosition = _position;
        _wasPlayingBeforeBg = _playing;
        // 立即落盘当前进度，不等 5 秒节流（切屏后进程可能被杀）。
        _saveProgress();
        _attachBackgroundSession();
      }
    }
  }

  @override
  void didChangeMetrics() {
    // 转屏尺寸落定后再等一小段让 surface 适配完，控件
    // 才淡回，不与画面拉伸/黑闪同帧出现。
    if (!_rotating) return;
    _rotateTimer?.cancel();
    _rotateTimer = Timer(const Duration(milliseconds: 380), () {
      if (mounted && _rotating) setState(() => _rotating = false);
    });
  }

  /// 后台播放上岛（batch121 同播放器）：切后台只给同一个
  /// 视频 MediaPlayer 挂前台服务/MediaSession，绝不暂停
  /// 视频、绝不另起音频播放器从旧位置重播。原生层退后台
  /// 只摘 Surface 继续播声音，回前台重新挂 Surface。
  /// 自定义播放器兜底页不挂。
  Future<void> _attachBackgroundSession() async {
    final content = _content;
    if (_backgroundActive || _fallbackVisible || content == null) return;
    // 缓冲中 _playing 可能暂假；本地判定不挂时再查原生
    // 意图（batch317），desiredPlaying/pausedBySystem 为真
    // 同样预挂，避免缓冲/焦点暂停退后台跳过挂岛。
    if (!videoBackgroundAttachWanted(
      playing: _playing,
      loading: _loading,
      userPaused: _userPaused,
    )) {
      Map<String, dynamic>? snap;
      if (_viewId >= 0) {
        try {
          snap = await _channel
              .invokeMapMethod<String, dynamic>('snapshot', {'viewId': _viewId})
              .timeout(const Duration(milliseconds: 300));
        } catch (_) {}
      }
      if (!videoBackgroundAttachWanted(
        playing: _playing,
        loading: _loading,
        userPaused: _userPaused,
        desiredPlaying: snap?['desiredPlaying'] == true,
        pausedBySystem: snap?['pausedBySystem'] == true,
      )) {
        return;
      }
    }
    final gen = _bgGen;
    _backgroundActive = true;
    // 先挂岛再补封面（batch277）：旧实现等封面最长 6 秒
    // 才 attachVideo，这段时间没有前台服务，后台启动
    // 前台服务受限/进程被回收时后台播放直接被打断，
    // 且失败被静默吞掉。封面晚到走 updateCover 补。
    var attached = false;
    for (var attempt = 0; attempt < 2 && !attached; attempt++) {
      try {
        // 不 await 封面处理（batch292）：inactive 窗口很短，
        // 大图解码缩放会拖过前台窗口；大封面先不带，
        // 后面 updateCover 补。
        final cover = _coverBytes;
        await _audioChannel.invokeMethod<void>('attachVideo', {
          'title': _metas.isEmpty ? '' : _metas[_chapter].title,
          'bookTitle': widget.book.title,
          'coverBytes': cover != null && cover.length <= 700 * 1024
              ? cover
              : null,
          'speed': _speed,
        });
        attached = true;
      } catch (_) {
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          if (gen != _bgGen) break;
        }
      }
    }
    if (!attached) {
      // 挂岛失败也不暂停同一播放器，后台声音尽量连续；
      // _backgroundActive 复位，回前台不误撤岛。
      _backgroundActive = false;
      return;
    }
    if (gen != _bgGen) {
      _backgroundActive = false;
      await _audioChannel.invokeMethod<void>('detachVideo').catchError((_) {});
      return;
    }
    // 前台服务失败可见（batch317）：attach 后查服务状态，
    // 通知权限关/前台化失败不再静默；后台时先记下，
    // 回前台再提示（后台弹 SnackBar 用户看不到）。
    unawaited(() async {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (gen != _bgGen) return;
      Map<String, dynamic>? svc;
      try {
        svc = await _audioChannel.invokeMapMethod<String, dynamic>('snapshot');
      } catch (_) {}
      final failed =
          svc?['foregroundFailed'] == true ||
          svc?['notificationsEnabled'] == false ||
          (svc?['state'] == 'error' &&
              (svc?['error'] as String? ?? '').isNotEmpty);
      if (!failed || !mounted) return;
      const msg = '请开启通知权限，否则视频退后台会暂停且无法显示播放通知';
      if (_backgrounded) {
        _pendingBackgroundNotice = msg;
      } else {
        showMoliSnackBar(context, msg);
      }
    }());
    // 封面后台补：不阻塞挂岛，到了更新通知/岛封面。
    if (_coverBytes == null || _coverBytes!.length > 700 * 1024) {
      unawaited(() async {
        var cover = _coverFuture == null
            ? null
            : await _coverFuture!.timeout(
                const Duration(seconds: 3),
                onTimeout: () => null,
              );
        cover ??= await downloadCoverBytes(
          content.cover,
          headers: content.headers,
        ).timeout(const Duration(seconds: 3), onTimeout: () => null);
        if (cover == null || gen != _bgGen) return;
        _coverBytes = cover;
        await _audioChannel
            .invokeMethod<void>('updateCover', {
              'coverBytes': await artworkBytes(cover),
            })
            .catchError((_) {});
      }());
    }
  }

  Future<void> _resumeFromBackground() async {
    if (_resuming) return;
    _resuming = true;
    try {
      final content = _content;
      final hadBackground = _backgroundActive;
      _backgroundActive = false;
      // 只撤岛/通知；同一播放器不暂停、不 seek、不重载。
      if (hadBackground) {
        await _audioChannel
            .invokeMethod<void>('detachVideo')
            .catchError((_) {});
      }
      if (_fallbackVisible || content?.url == null || _viewId < 0) {
        _startPoller();
        return;
      }
      Map<String, dynamic>? snap;
      try {
        snap = await _channel.invokeMapMethod<String, dynamic>('snapshot', {
          'viewId': _viewId,
        });
      } catch (_) {}
      final expectedUrl = _activeUrl ?? content!.url;
      final needsReload = videoResumeNeedsReload(
        prepared: snap?['prepared'] == true,
        error: snap?['error'] == true,
        durationMs: (snap?['durationMs'] as num?)?.toInt() ?? 0,
        nativeUrl: snap?['currentUrl'] as String?,
        expectedUrl: expectedUrl,
      );
      final nativePos = (snap?['positionMs'] as num?)?.toInt() ?? 0;
      final pausedByUser = snap?['pausedByExternalControl'] == true;
      final wantPlaying = videoResumeWantPlaying(
        wasPlayingBeforeBg: _wasPlayingBeforeBg,
        desiredPlaying: snap?['desiredPlaying'] == true,
        pausedBySystem: snap?['pausedBySystem'] == true,
        pausedByUser: pausedByUser,
      );
      var playing = snap?['playing'] == true;
      if (!needsReload) {
        // 同一播放器位置即真相，直接同步 UI；仅系统意外暂停
        // 且用户没在岛上暂停时原地 start，仍不 seek。
        if (nativePos > 0) _position = Duration(milliseconds: nativePos);
        if (wantPlaying && !playing) {
          // resume 后以原生 snapshot 复查（batch277）：失败
          // 重试一次，仍未真播走重载，UI 不写假播放态。
          for (var retry = 0; retry < 2; retry++) {
            await _channel
                .invokeMethod('resume', {'viewId': _viewId})
                .catchError((_) {});
            await Future<void>.delayed(const Duration(milliseconds: 300));
            Map<String, dynamic>? verify;
            try {
              verify = await _channel.invokeMapMethod<String, dynamic>(
                'snapshot',
                {'viewId': _viewId},
              );
            } catch (_) {}
            playing = verify?['playing'] == true;
            final action = videoResumeVerifyAction(
              wantPlaying: true,
              nativePlaying: playing,
              prepared: verify?['prepared'] == true,
              retries: retry,
            );
            if (action == VideoResumeVerifyAction.done) break;
            if (action == VideoResumeVerifyAction.reload) {
              final posMs = nativePos > _resumePosition.inMilliseconds
                  ? nativePos
                  : _resumePosition.inMilliseconds;
              await _channel
                  .invokeMethod('play', {
                    'viewId': _viewId,
                    'url': expectedUrl,
                    'headers': content!.headers,
                    'positionMs': posMs,
                    'speed': _speed,
                    'autoplay': true,
                    'decryptScheme':
                        _activeDecryptScheme ?? content.decryptScheme ?? '',
                    'decryptKey': _activeDecryptKey ?? content.decryptKey ?? '',
                    'decryptKid': _activeDecryptKid ?? content.decryptKid ?? '',
                  })
                  .catchError((_) {});
              if (expectedUrl != null) {
                _markPlayed(_viewId, _chapter, expectedUrl);
              }
              playing = true;
              break;
            }
          }
        }
      } else {
        // 播放器真死了才兜底重载，位置只进不退。
        final posMs = nativePos > _resumePosition.inMilliseconds
            ? nativePos
            : _resumePosition.inMilliseconds;
        _position = Duration(milliseconds: posMs);
        playing = wantPlaying;
        await _channel
            .invokeMethod('play', {
              'viewId': _viewId,
              'url': expectedUrl,
              'headers': content!.headers,
              'positionMs': posMs,
              'speed': _speed,
              'autoplay': playing,
              'decryptScheme':
                  _activeDecryptScheme ?? content.decryptScheme ?? '',
              'decryptKey': _activeDecryptKey ?? content.decryptKey ?? '',
              'decryptKid': _activeDecryptKid ?? content.decryptKid ?? '',
            })
            .catchError((_) {});
        if (expectedUrl != null) _markPlayed(_viewId, _chapter, expectedUrl);
      }
      if (mounted) setState(() => _playing = playing);
      _progressTick.value++;
      final notice = _pendingBackgroundNotice;
      _pendingBackgroundNotice = null;
      if (notice != null && mounted) showMoliSnackBar(context, notice);
      _startPoller();
    } finally {
      _resuming = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _myGen = ++_immersiveGen;
    _statsBanker.bind(widget.repository, widget.book.id);
    WidgetsBinding.instance.addObserver(this);
    // 音视频互斥（batch241）：音频开播时暂停本视频。
    PlaybackArbiter.registerVideoPause(_pauseForAudio);
    _activeState = this;
    _registerInvalidate();
    _syncBars(true, force: true);
    _pageController = PageController(initialPage: widget.initialChapter ?? 0);
    // 明确选集初始页即目标集（batch289），无越界跳页弹簧，
    // onPageChanged 不需首进守卫。
    _initialPageSyncDone = widget.initialChapter != null;
    _landscape = widget.initialLandscape ?? _playerSettings.defaultLandscape;
    _applyOrientation(_landscape);
    // 冷启动缓存未读：异步读播放器设置补默认方向（用户
    // 已手动切过方向则不覆盖）。
    if (widget.initialLandscape == null && !playerSettingsLoaded) {
      loadPlayerSettings(widget.repository)
          .then((settings) {
            if (!mounted) return;
            _playerSettings = settings;
            if (!_orientationTouched &&
                settings.defaultLandscape != _landscape) {
              setState(() => _landscape = settings.defaultLandscape);
              _applyOrientation(_landscape);
            }
          })
          .catchError((_) {});
    } else if (!playerSettingsLoaded) {
      loadPlayerSettings(widget.repository)
          .then((settings) {
            if (mounted) _playerSettings = settings;
          })
          .catchError((_) {});
    }
    // 首进先上海报层（封面随后预载到自动补图），等待期
    // 不是黑屏+光圈；首帧就绪淡出。
    _posterChapter = widget.debugContent == null
        ? (widget.initialChapter ?? 0)
        : null;
    // 同书保留会话重进不盖海报（batch279）；集号待进度
    // 确认后在 _init 校正，不匹配再补海报。
    _posterVisible =
        widget.debugContent == null &&
        !(_retainedHint?.bookId == widget.book.id &&
            (widget.initialChapter == null ||
                widget.initialChapter == _retainedHint!.chapter));
    _armLoadingSpinner();
    if (widget.book.format == 'extension') {
      _tocStore.tocUpdates.addListener(_onTocUpdated);
    }
    // 查库/章节缓存/嗅探立即开始与入场转场并行（退出重进
    // 不再白等转场+串行查库）；只有建平台视图压到转场后
    // （_loadChapter 内 await _entranceDone 再赋值 _content），
    // 转场动画不被平台视图创建抢帧。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _entranceDone = () async {
        await waitForRouteTransition(context);
        _entranceSettled = true;
        if (mounted) {
          setState(() {});
          // 转场落定重建后 PageView 已扩到目录集数
          // （batch289），帧后同步页码到进度集，不被
          // 越界跳页的弹簧停在第 0 页/上一集。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _syncPageToChapter();
          });
        }
      }();
      if (mounted) unawaited(_init());
    });
  }

  @override
  void dispose() {
    if (identical(_activeState, this)) _activeState = null;
    PlaybackArbiter.unregisterVideoPause(_pauseForAudio);
    _statsBanker.dispose();
    _tocStore.tocUpdates.removeListener(_onTocUpdated);
    WidgetsBinding.instance.removeObserver(this);
    _loadGen++;
    _qualitySwitchGen++;
    if (_switchingQualityIndex != null && _viewId >= 0) {
      _channel
          .invokeMethod('cancelQualitySwitch', {'viewId': _viewId})
          .catchError((_) {});
    }
    _poller?.cancel();
    _prefetchTimer?.cancel();
    _firstFrameTimer?.cancel();
    _viewWatchdogTimer?.cancel();
    _auxTimer?.cancel();
    _pageController.dispose();
    _progressTick.dispose();
    _subtitleTick.dispose();
    _spinnerTick.dispose();
    _loadingSpinnerTimer?.cancel();
    _posterTimer?.cancel();
    _rotateTimer?.cancel();
    _hideTimer?.cancel();
    _seekHintTimer?.cancel();
    _saveProgress();
    if (_startResolved && _content?.url != null && _duration > Duration.zero) {
      _retainedHint = (
        bookId: widget.book.id,
        chapter: _chapter,
        locator: _chapter < _metas.length ? _metas[_chapter].locator : null,
        position: _position,
        duration: _duration,
      );
    }
    // 不 stop 原生播放器（batch143）：平台视图 dispose 时
    // 暂停保留，同集重进直接续播不重新缓冲；播别的集/
    // 主动停止时原生侧释放保留会话。
    if (_backgroundActive) {
      _audioChannel.invokeMethod<void>('detachVideo').catchError((_) {});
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
    // 转场期不整页重建（batch289）：未守卫 setState 会在
    // 越界跳页弹簧回拉途中提前扩页，弹簧带负速度重新
    // 定靶落上一集；尺寸先存字段，转场落定统一上屏。
    _rebuildUnlessEntering();
  }

  /// 光圈延时亮：450ms 内出画面（缓存命中）不闪圈。
  void _armLoadingSpinner() {
    _loadingSpinnerTimer?.cancel();
    _loadingSpinnerDelayed = false;
    _loadingSpinnerTimer = Timer(const Duration(milliseconds: 450), () {
      // 首帧未出也算加载中（batch214）：play 已下达、
      // loading 已 false 时独立光圈层同样要能亮。
      if (!mounted || (!_loading && !(_playing && !_firstFrameSeen))) return;
      _loadingSpinnerDelayed = true;
      _spinnerTick.value++;
    });
  }

  /// 海报层上/下：切集/首进盖住，首帧就绪淡出；5 秒兜底
  /// 淡出防首帧信号丢失时海报常驻盖住真画面。
  void _showPoster(int chapter) {
    _posterTimer?.cancel();
    _posterChapter = chapter;
    _posterVisible = true;
    // 兜底撤海报只在已在播时（batch98）：未出首帧就撤会
    // 露出黑屏/解码噪点闪画面，宁可海报多盖一会。
    _posterTimer = Timer(const Duration(seconds: 5), () {
      if (_playing) _hidePoster();
    });
  }

  void _hidePoster() {
    _posterTimer?.cancel();
    if (!mounted || !_posterVisible) return;
    setState(() => _posterVisible = false);
  }

  /// 方向按钮两档切换：竖屏 ⇄ 横屏。转屏期间控件先淡出、
  /// 画面盒在系统转屏里一次落位（不逐帧动画，batch122
  /// 防 Surface 拉伸变形），尺寸落定（didChangeMetrics）
  /// 后控件淡回。
  void _cycleOrientation() {
    _orientationTouched = true;
    setState(() {
      _landscape = !_landscape;
      _rotating = true;
    });
    _applyOrientation(_landscape);
    _rotateTimer?.cancel();
    _rotateTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted && _rotating) setState(() => _rotating = false);
    });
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
        // 海报层/邻集页等封面到了补图（首进海报先黑后图）。
        if (bytes != null) _rebuildUnlessEntering();
      }),
    );
    // 目录/进度/倍速/弹幕设置并行查库：旧实现 7 次串行
    // await，退出重进每多一次往返就晚一帧出画面。
    final metasFuture = widget.debugMetas != null
        ? Future.value(widget.debugMetas!)
        : widget.repository.getChapterMetas(widget.book.id);
    final progressFuture = widget.initialChapter == null
        ? widget.repository.getProgress(widget.book.id)
        : Future.value(null);
    final speedFuture = widget.repository.getSetting(
      'video_speed:${widget.book.id}',
    );
    final danmakuOnFuture = widget.repository.getSetting('video_danmaku_on');
    final danmakuOpacityFuture = widget.repository.getSetting(
      'video_danmaku_opacity',
    );
    final danmakuFontFuture = widget.repository.getSetting(
      'video_danmaku_font',
    );
    final danmakuAreaFuture = widget.repository.getSetting(
      'video_danmaku_area',
    );
    _metas = await metasFuture;
    var offsetMs = widget.initialOffsetMs ?? 0;
    final progress = await progressFuture;
    if (progress != null) {
      offsetMs = progress.charOffset;
    }
    // 起始集按 locator 定位（batch281）：目录插入片花/卷后
    // 进度下标漂移不进错集；解析完立即写 _chapter，加载期
    // 标题/海报集数与实际播放集一致，不先显示第1集。
    final progressLocator = widget.initialChapter == null
        ? await widget.repository.getSetting(
            'video_progress_locator:${widget.book.id}',
          )
        : null;
    final start = videoResolveStartChapter(
      metas: _metas,
      initialChapter: widget.initialChapter,
      progressIndex: progress?.chapterIndex,
      progressLocator: progressLocator,
    );
    _chapter = start;
    _startResolved = true;
    // 起始集即第 1 集时页码本就一致（batch289），不守卫
    // 首进滑动切集。
    if (start == 0) _initialPageSyncDone = true;
    _preserveUnresolvedProgress =
        widget.initialChapter == null &&
        progressLocator != null &&
        progressLocator.isNotEmpty &&
        !_metas.any((m) => m.locator == progressLocator);
    _unresolvedStartChapter = start;
    // 保留会话同集重进（batch279）：位置/时长用退出时
    // 真值，不按旧进度 seek 回去；明确偏移（书签）优先。
    // 同集判定以 locator 为准（batch281），下标漂移不误判。
    final hint = _retainedHint;
    _retainedReentry =
        hint != null &&
        hint.bookId == widget.book.id &&
        (hint.locator != null && start < _metas.length
            ? hint.locator == _metas[start].locator
            : hint.chapter == start);
    if (_retainedReentry) {
      if (widget.initialOffsetMs == null) {
        offsetMs = hint!.position.inMilliseconds;
      }
      _position = Duration(milliseconds: offsetMs);
      _duration = hint!.duration;
      _posterVisible = false;
      _posterChapter = null;
    } else if (widget.debugContent == null && !_posterVisible) {
      _showPoster(start);
    }
    // 海报集号按真实进度集修正（initState 只知 initialChapter）。
    if (_posterVisible) _posterChapter = start;
    // 设置不挡首帧（batch98）：倍速/弹幕设置后台应用，
    // 取址播放先行；倍速晚到经 setSpeed 补上。
    unawaited(() async {
      _speed = double.tryParse(await speedFuture ?? '') ?? 1.0;
      _danmakuOn = await danmakuOnFuture != '0';
      _danmakuOpacity =
          (double.tryParse(await danmakuOpacityFuture ?? '') ?? 0.85).clamp(
            0.1,
            1.0,
          );
      _danmakuFontSize = (double.tryParse(await danmakuFontFuture ?? '') ?? 16)
          .clamp(12, 28);
      _danmakuArea = (double.tryParse(await danmakuAreaFuture ?? '') ?? 1.0)
          .clamp(0.25, 1.0);
      if (_viewId >= 0 && _speed != 1.0) {
        unawaited(
          _channel
              .invokeMethod('setSpeed', {'viewId': _viewId, 'speed': _speed})
              .catchError((_) {}),
        );
      }
      _rebuildUnlessEntering();
    }());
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
    final gen = ++_loadGen;
    bool stale() => !mounted || gen != _loadGen;
    // 切集作废未完成的画质后台准备（batch235）：新集画质
    // 状态重新判定，旧准备迟到不得换掉新集画面。
    _qualitySwitchGen++;
    if (_switchingQualityIndex != null && _viewId >= 0) {
      unawaited(
        _channel
            .invokeMethod('cancelQualitySwitch', {'viewId': _viewId})
            .catchError((_) {}),
      );
    }
    _switchingQualityIndex = null;
    _currentQualityIndex = -1;
    final prevChapter = _chapter;
    final firstLoad = _content == null && debugContent == null;
    _chapter = index.clamp(0, _metas.length - 1);
    _firstFrameSeen = false;
    _stablePlaying = false;
    _lastPolledPositionMs = -1;
    _userPaused = false;
    _firstFrameRetries = 0;
    _noPictureSince = null;
    _surfaceRebinds = 0;
    _playIssuedAt = null;
    _firstFrameTimer?.cancel();
    _auxTimer?.cancel();
    // 切集/首进上海报层交叉淡入（同集刷新/换画质不盖，
    // 画面原地续播不闪海报）。
    if (debugContent == null &&
        (firstLoad || _chapter != prevChapter) &&
        !(_retainedReentry && firstLoad)) {
      _showPoster(_chapter);
    }
    // 非滑动入口（选集/上下集/自动下一集）同步页码；
    // 滑动落位时页码已是目标集，不重复跳。
    if (_pageController.hasClients &&
        (_pageController.page?.round() ?? _chapter) != _chapter) {
      _pageController.jumpToPage(_chapter);
    }
    // batch287：首进时 PageView 可能还没挂载或 itemCount
    // 仍是空目录的 1，jumpToPage 被夹回第 0 页后页码与
    // _chapter 脱节（画面停邻集海报、滑动落位切错集）。
    // 帧后复查补跳，落点恒与当前集一致。
    final syncChapter = _chapter;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _chapter != syncChapter) return;
      if (_pageController.hasClients &&
          (_pageController.page?.round() ?? syncChapter) != syncChapter) {
        _pageController.jumpToPage(syncChapter);
      }
    });
    _fallbackTried = false;
    // 先不亮圈（缓存命中快切无闪烁），取地址超 450ms
    // 才在海报/旧画面上亮同一光圈，不再全程无指示。
    _armLoadingSpinner();
    _prefetchedNext = false;
    _prefetchTimer?.cancel();
    _buffering = false;
    _bufferingPolls = 0;
    _bufferingSince = null;
    _bufferingRetries = 0;
    _snapshotFailures = 0;
    _loadStage = '取播放地址中…';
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
    void applyLoadingState() {
      if (!keepSurface) _content = null;
      _loading = true;
      _error = null;
      _fallbackVisible = false;
      _fallbackWeb = null;
      _position = position;
      if (!keepSurface) {
        // 保留会话重进时长不归零（batch279）。
        if (!(_retainedReentry && firstLoad)) _duration = Duration.zero;
        _subtitles = const [];
        _danmaku = const [];
      }
    }

    // 首进转场期只改字段不重建（batch242）：首帧已是
    // 海报+加载态，目录标题等转场完成统一上屏。
    if (firstLoad && !_entranceSettled) {
      applyLoadingState();
    } else {
      setState(applyLoadingState);
    }
    VideoContent? fetched;
    try {
      var content = debugContent;
      if (content == null) {
        final locator = _metas[_chapter].locator;
        if (locator == null) throw const ExtensionException('章节无标识');
        // 取址看门狗（batch190）：扩展 getContent 调用超时
        // 上限 10 分钟，挂死时界面一直转圈。30 秒无地址先
        // 自动 forceRefresh 重取一次（batch281：不复用挂死
        // 在途请求自愈），仍超时才明确报错给重试。
        Future<VideoContent> fetch(bool force) =>
            ExtensionStore(widget.repository)
                .fetchChapterVideo(widget.book.id, locator, forceRefresh: force)
                .timeout(
                  const Duration(seconds: 30),
                  onTimeout: () => throw const ExtensionException(
                    '取播放地址超时（30 秒扩展无响应），可重试或换源',
                  ),
                );
        try {
          content = await fetch(forceRefresh);
        } on ExtensionException catch (e) {
          if (forceRefresh || !e.message.contains('取播放地址超时')) rethrow;
          _loadStage = '取播放地址超时，自动重试中…';
          content = await fetch(true);
        }
      }
      if (stale()) return;
      fetched = content;
      // 首进平台视图还没建：先预热首片暖连接/CDN，与转场
      // 和建视图并行，play 下达时首片已在路上。已有画面
      // 切集不预热，避免与原生播放重复抢同一首片带宽。
      final warmUrl = urlOverride ?? content.url;
      if (firstLoad &&
          warmUrl != null &&
          warmUrl.startsWith('http') &&
          content.decryptKey == null &&
          !content.needsWebViewSniff) {
        unawaited(ExtensionHttp.warmup(warmUrl, content.headers));
      }
      // 不提前赋值 _content：赋值即建 AndroidView，首进要
      // 等转场播完（下方 _entranceDone 门），取址先并行。
      // 嗅探/兜底前先按声明尺寸定方向，进页不翻转。
      _onVideoSize(content.width, content.height);
      if (content.needsWebViewSniff) {
        _loadStage = '嗅探播放地址中…';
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
        if (stale()) return;
        if (found == null) {
          // 嗅探不到：跳转自定义播放器可见全屏播放，不报错铺屏。
          _content = content;
          _subtitles = content.lyrics;
          _danmaku = content.danmaku;
          await _openFallback(content);
          return;
        }
        content = videoContentWith(
          content,
          url: found,
          headers: {
            ...content.headers,
            if (content.webviewUrl != null &&
                !content.headers.keys.any((k) => k.toLowerCase() == 'referer'))
              'Referer': content.webviewUrl!,
          },
          expiresAt:
              content.expiresAt ??
              videoSniffedCacheExpiryMs(DateTime.now().millisecondsSinceEpoch),
        );
        // 嗅探结果落章节缓存：退出重进直接命中真地址，
        // 不再每章重新嗅探（旧实现只活在内存）。
        unawaited(_persistChapterCache(content));
      }
      // 首进：取址已与转场并行完成，建平台视图等转场播完
      // 再赋值触发，避免转场期建 AndroidView 抢帧。
      if (firstLoad && _entranceDone != null) {
        await _entranceDone!.timeout(
          const Duration(seconds: 3),
          onTimeout: () {},
        );
      }
      if (stale()) return;
      _content = content;
      // 不清旧尺寸：新集尺寸未到时 contain 盒保持旧比例，
      // 避免盒子先撑满再缩回的画面跳变/割裂。
      _onVideoSize(content.width, content.height);
      _subtitles = content.lyrics;
      _danmaku = content.danmaku;
      if (content.duration != null) _duration = content.duration!;
      // 字幕/弹幕延后 3 秒串行取：旧实现与首帧同刻并发
      // 占扩展 worker 队列和带宽，首片被挤到后面转圈。
      // 内容自带字幕/弹幕时不取；切集世代变化自动作废。
      if (_subtitles.isEmpty || _danmaku.isEmpty) {
        final auxChapter = _chapter;
        final needSub = _subtitles.isEmpty;
        final needDan = _danmaku.isEmpty;
        _auxTimer?.cancel();
        _auxTimer = Timer(const Duration(seconds: 3), () async {
          if (stale() || _chapter != auxChapter) return;
          if (needSub) {
            await _fetchSubtitles(auxChapter, force: forceRefresh);
          }
          if (stale() || _chapter != auxChapter) return;
          if (needDan) {
            await _fetchDanmaku(auxChapter, force: forceRefresh);
          }
        });
      }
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
        // 大字节 base64 解码放后台 isolate，不冻主线程转场。
        final bytes = await compute(base64Decode, content.dataBase64!);
        if (stale()) return;
        await file.writeAsBytes(bytes, flush: true);
        if (stale()) return;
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
      // 轮询先于 play 启动：首帧/缓冲/原生错误从下达那刻
      // 就被观察，不等 play 回包才开始看。
      if (url == null || url.isEmpty) {
        throw const ExtensionException('扩展没返回播放地址（url 为空），可重试或换源');
      }
      _loadStage = '缓冲中…';
      _startPoller();
      if (_viewId >= 0) {
        await _issuePlay(
          url: url,
          headers: content.headers,
          position: position,
          decryptScheme: decryptScheme,
          decryptKey: decryptKey,
          decryptKid: urlOverride != null
              ? overrideDecryptKid
              : content.decryptKid,
        );
        if (stale()) return;
      }
      _armHide();
    } on MissingPluginException {
      // 测试环境无原生通道：保留内容供截图验证。
      if (!stale()) _playing = false;
    } catch (e) {
      if (stale()) return;
      // 原生解密不支持/失败且扩展给了播放器页：回退可见播放。
      final fallbackSource = fetched ?? _content;
      if (!_fallbackTried && fallbackSource?.fallbackHtml != null) {
        _fallbackTried = true;
        _content = fallbackSource;
        await _openFallbackHtml(fallbackSource!);
      } else {
        _error = videoErrorText(e);
      }
    } finally {
      // 旧世代收尾不碰新集的 loading/海报/预取。
      if (!stale()) {
        // 首帧未出时保留延时光圈状态（batch214），首帧
        // 到达由 poller 清除；已出首帧/出错/兜底才在这里清。
        if (_firstFrameSeen || _error != null || _fallbackVisible) {
          _loadingSpinnerTimer?.cancel();
          _loadingSpinnerDelayed = false;
        }
        // 出错/兜底/测试环境海报立即撤，不盖错误页与截图画面；
        // 正常播放等首帧信号（poller）淡出。
        if (debugContent != null) _stablePlaying = true;
        if (_error != null || _fallbackVisible || debugContent != null) {
          _posterVisible = false;
          _posterChapter = null;
          _posterTimer?.cancel();
        }
        if (mounted) setState(() => _loading = false);
        // 首进加载收尾的 setState 已把 PageView 扩到目录
        // 集数（batch289），帧后同步页码到当前集，覆盖
        // 取址慢于转场、转场落定时目录还没解析的时序。
        if (firstLoad) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _syncPageToChapter();
          });
        }
        _scheduleNeighborPrefetch();
        // 平台视图看门狗（batch281）：地址已到但视图未建，
        // play 永不下达会一直转圈；10 秒未建明确报错。
        _viewWatchdogTimer?.cancel();
        if (_viewId < 0 &&
            _content?.url != null &&
            _error == null &&
            !_fallbackVisible &&
            debugContent == null) {
          final watchdogGen = gen;
          _viewWatchdogTimer = Timer(const Duration(seconds: 10), () {
            if (!mounted ||
                watchdogGen != _loadGen ||
                _viewId >= 0 ||
                _error != null ||
                _fallbackVisible ||
                _firstFrameSeen) {
              return;
            }
            setState(() {
              _error = '播放器画面创建超时，可重试或返回重进';
              _playing = false;
              _buffering = false;
              _showControls = true;
              _posterVisible = false;
              _posterChapter = null;
            });
            _spinnerTick.value++;
          });
        }
      }
    }
  }

  /// 统一下达原生 play：去重、10 秒防挂死（通道无回包
  /// 不再无限转圈，抛错走重试/兜底）、首帧看门狗计时。
  /// 平台视图回调与 _loadChapter 谁先谁后只播一次。
  Future<void> _issuePlay({
    required String url,
    required Map<String, String> headers,
    required Duration position,
    String? decryptScheme,
    String? decryptKey,
    String? decryptKid,
    bool force = false,
  }) async {
    if (_viewId < 0) return;
    if (!force && _alreadyPlayed(_viewId, _chapter, url)) return;
    await _pauseOthersForVideo();
    _markPlayed(_viewId, _chapter, url);
    _playIssuedAt = DateTime.now();
    _armFirstFrameWatchdog();
    try {
      await _channel
          .invokeMethod('play', {
            'viewId': _viewId,
            'url': url,
            'headers': headers,
            'positionMs': position.inMilliseconds,
            'speed': _speed,
            'decryptScheme': decryptScheme ?? '',
            'decryptKey': decryptKey ?? '',
            'decryptKid': decryptKid ?? '',
          })
          .timeout(const Duration(seconds: 10));
      _playing = true;
    } catch (_) {
      // 下达失败清去重标记，允许重试真正重发。
      if (_playedKey == '$_viewId|$_chapter|$url') _playedKey = null;
      rethrow;
    }
  }

  void _armFirstFrameWatchdog() {
    _firstFrameTimer?.cancel();
    _firstFrameTimer = Timer(const Duration(seconds: 15), () {
      if (!mounted || _playIssuedAt == null) return;
      final action = videoFirstFrameAction(
        elapsed: DateTime.now().difference(_playIssuedAt!),
        retries: _firstFrameRetries,
        firstFrameSeen: _firstFrameSeen,
        hasError: _error != null,
        fallbackVisible: _fallbackVisible,
        backgrounded: _backgrounded,
      );
      if (action == VideoFirstFrameAction.wait) {
        // 后台回来等首帧信号再判，不误杀。
        if (!_firstFrameSeen && _error == null && !_fallbackVisible) {
          _armFirstFrameWatchdog();
        }
        return;
      }
      final url = _activeUrl ?? _content?.url;
      if (action == VideoFirstFrameAction.retry && url != null) {
        _firstFrameRetries++;
        unawaited(
          _issuePlay(
            url: url,
            headers: _content?.headers ?? const {},
            position: _position,
            decryptScheme: _activeDecryptScheme ?? _content?.decryptScheme,
            decryptKey: _activeDecryptKey ?? _content?.decryptKey,
            decryptKid: _activeDecryptKid ?? _content?.decryptKid,
            force: true,
          ).catchError((Object e) {
            if (!mounted) return;
            setState(() {
              _error = '视频重播失败：${videoErrorText(e)}，可重试或换源';
              _playing = false;
              _buffering = false;
              _showControls = true;
            });
            _spinnerTick.value++;
          }),
        );
        return;
      }
      // 重播仍无首帧：明确报错给重试/换源，不无限转圈。
      _firstFrameTimer?.cancel();
      if (_content?.fallbackHtml != null && !_fallbackTried) {
        _fallbackTried = true;
        unawaited(_openFallbackHtml(_content!));
        return;
      }
      setState(() {
        _error = '视频加载超时（30 秒无首帧）：地址可能失效或网络太慢，可重试、换画质或换源';
        _playing = false;
        _buffering = false;
        _showControls = true;
        _posterVisible = false;
        _posterChapter = null;
      });
      _spinnerTick.value++;
    });
  }

  /// 章节缓存落盘（与 ExtensionStore 同槽同前缀 'video:'）：
  /// 嗅探真地址/字幕/弹幕补齐后写回，退出重进直接命中，
  /// 不再重新嗅探/重新向扩展取字幕弹幕。只写扩展书，
  /// 本地视频 payload 是本体绝不覆盖。
  Future<void> _persistChapterCache(VideoContent content) async {
    if (widget.book.format != 'extension' || widget.debugContent != null) {
      return;
    }
    try {
      await widget.repository.storeExtensionChapterCache(
        widget.book.id,
        _chapter,
        'video:${jsonEncode(content.toCacheJson())}',
        0,
      );
    } catch (_) {}
  }

  /// 字幕/弹幕负缓存：本集确认没有就 7 天内不再问扩展
  /// （旧实现每进一章都跑一遍扩展 getSubtitles/getDanmaku
  /// JS+网络，退出重进像重新加载）。手动重新取地址 force
  /// 时绕过。
  Future<bool> _auxNoneCached(String kind, int chapter) async {
    final raw = await widget.repository.getSetting(
      'video_aux_none:$kind:${widget.book.id}:$chapter',
    );
    final at = int.tryParse(raw ?? '') ?? 0;
    return DateTime.now().millisecondsSinceEpoch - at <
        const Duration(days: 7).inMilliseconds;
  }

  Future<void> _markAuxNone(String kind, int chapter, bool none) async {
    await widget.repository.setSetting(
      'video_aux_none:$kind:${widget.book.id}:$chapter',
      none ? '${DateTime.now().millisecondsSinceEpoch}' : '',
    );
  }

  Future<void> _fetchSubtitles(int forChapter, {bool force = false}) async {
    final locator = _metas[forChapter].locator;
    if (locator == null) return;
    if (!force && await _auxNoneCached('sub', forChapter)) return;
    final lines = await ExtensionStore(widget.repository).fetchChapterSubtitles(
      widget.book.id,
      locator,
      subtitleUrl: _content?.subtitleUrl,
      headers: _content?.headers ?? const {},
    );
    unawaited(_markAuxNone('sub', forChapter, lines.isEmpty));
    if (mounted && _chapter == forChapter && lines.isNotEmpty) {
      setState(() => _subtitles = lines);
      // 字幕并入章节缓存，下次进直接有字幕不现取。
      final content = _content;
      if (content != null) {
        final merged = videoContentWith(content, lyrics: lines);
        _content = merged;
        unawaited(_persistChapterCache(merged));
      }
    }
  }

  Future<void> _fetchDanmaku(int forChapter, {bool force = false}) async {
    final locator = _metas[forChapter].locator;
    if (locator == null) return;
    if (!force && await _auxNoneCached('dan', forChapter)) return;
    final items = await ExtensionStore(widget.repository).fetchChapterDanmaku(
      widget.book.id,
      locator,
      danmakuUrl: _content?.danmakuUrl,
      headers: _content?.headers ?? const {},
    );
    unawaited(_markAuxNone('dan', forChapter, items.isEmpty));
    if (mounted && _chapter == forChapter && items.isNotEmpty) {
      setState(() => _danmaku = items);
      final content = _content;
      if (content != null) {
        final merged = videoContentWith(content, danmaku: items);
        _content = merged;
        unawaited(_persistChapterCache(merged));
      }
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
                          // batch214：四个区域胶囊等宽等高、
                          // 两个一行（旧 Wrap 按字数定宽，
                          // 四分之一比半屏宽一截且挤一行）。
                          child: Column(
                            children: [
                              for (final row in const [
                                [('三行显示', 0.25), ('五行显示', 1 / 3)],
                                [('半屏显示', 0.5), ('满屏显示', 1.0)],
                              ]) ...[
                                if (row.first.$2 != 0.25)
                                  const SizedBox(height: 8),
                                Row(
                                  children: [
                                    for (final (label, value) in row) ...[
                                      if (value != row.first.$2)
                                        const SizedBox(width: 8),
                                      Expanded(
                                        child: SizedBox(
                                          height: 40,
                                          child: ChoiceChip(
                                            key: ValueKey(
                                              'danmaku-area-$value',
                                            ),
                                            // 选中靠底色区分，不带勾，
                                            // 四个胶囊文字都正居中。
                                            showCheckmark: false,
                                            label: SizedBox(
                                              width: double.infinity,
                                              child: Text(
                                                label,
                                                textAlign: TextAlign.center,
                                              ),
                                            ),
                                            selected:
                                                (_danmakuArea - value).abs() <
                                                0.01,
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
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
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
      // 上一轮 snapshot 未回不叠新轮：通道慢时并发堆叠
      // 会让位置/缓冲状态乱序回写。
      if (_pollInFlight) return;
      _pollInFlight = true;
      try {
        // snapshot 防挂死（batch190）：通道无回包时旧实现
        // _pollInFlight 永真、缓冲状态冻结一直转圈。
        final snap = await _channel
            .invokeMapMethod<String, dynamic>('snapshot', {'viewId': _viewId})
            .timeout(const Duration(seconds: 3));
        _snapshotFailures = 0;
        if (snap == null || !mounted) return;
        if (_backgrounded) {
          // 同一播放器后台继续播：只同步位置并节流落盘，
          // 不刷新 UI、不干预播放；进程被杀也不丢进度。
          final bgPos = (snap['positionMs'] as num?)?.toInt() ?? 0;
          if (bgPos > 0) _position = Duration(milliseconds: bgPos);
          final bgDur = (snap['durationMs'] as num?)?.toInt() ?? 0;
          if (bgDur > 0) _duration = Duration(milliseconds: bgDur);
          _playing = snap['playing'] == true;
          if (DateTime.now().difference(_lastSaveAt).inSeconds >= 5) {
            _lastSaveAt = DateTime.now();
            _saveProgress();
          }
          return;
        }
        final wasPlaying = _playing;
        _position = Duration(
          milliseconds: (snap['positionMs'] as num?)?.toInt() ?? 0,
        );
        final dur = (snap['durationMs'] as num?)?.toInt() ?? 0;
        if (dur > 0) _duration = Duration(milliseconds: dur);
        _playing = snap['playing'] == true;
        _syncStatsCounting();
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
        final positionAdvanced =
            _position.inMilliseconds > _lastPolledPositionMs;
        _lastPolledPositionMs = _position.inMilliseconds;
        // 首帧真渲染（原生 rendering start 信号）才撤海报
        // 交叉淡入（batch98）：旧判定在播不缓冲就撤，首帧
        // 未出时露出黑屏/噪点闪一帧。旧原生无信号时回退
        // 位置推进判定。
        final nativeFirstFrame = snap['firstFrame'] == true;
        final snapVideoWidth = (snap['videoWidth'] as num?)?.toInt() ?? 0;
        // 首帧只认原生信号（batch277）：位置推进只证明有声，
        // 拿它冒充首帧会撤海报、取消看门狗，黑屏有声不自愈。
        // 无视频轨（宽 0）已准备在播才按首帧处理，不误杀。
        final firstFrame =
            nativeFirstFrame ||
            (snap['prepared'] == true &&
                snapVideoWidth <= 0 &&
                _playing &&
                _position.inMilliseconds > 0);
        // 有声无画自愈：持续 3 秒重挂 Surface，两次仍无画
        // 强制重播，不靠用户点按。
        if (_playing &&
            _position.inMilliseconds > 0 &&
            snapVideoWidth > 0 &&
            !nativeFirstFrame &&
            !_backgrounded &&
            _error == null &&
            !_fallbackVisible) {
          _noPictureSince ??= DateTime.now();
          final action = videoNoPictureAction(
            playing: _playing,
            positionMs: _position.inMilliseconds,
            videoWidth: snapVideoWidth,
            nativeFirstFrame: nativeFirstFrame,
            noPictureFor: DateTime.now().difference(_noPictureSince!),
            rebinds: _surfaceRebinds,
          );
          if (action == VideoNoPictureAction.rebindSurface) {
            _surfaceRebinds++;
            _noPictureSince = DateTime.now();
            unawaited(
              _channel
                  .invokeMethod('rebindSurface', {'viewId': _viewId})
                  .catchError((_) {}),
            );
          } else if (action == VideoNoPictureAction.reload) {
            _surfaceRebinds = 0;
            _noPictureSince = null;
            _firstFrameSeen = false;
            final url = _activeUrl ?? _content?.url;
            if (url != null) {
              unawaited(
                _issuePlay(
                  url: url,
                  headers: _content?.headers ?? const {},
                  position: _position,
                  decryptScheme:
                      _activeDecryptScheme ?? _content?.decryptScheme,
                  decryptKey: _activeDecryptKey ?? _content?.decryptKey,
                  decryptKid: _activeDecryptKid ?? _content?.decryptKid,
                  force: true,
                ).catchError((_) {}),
              );
            }
          }
        } else {
          _noPictureSince = null;
          if (nativeFirstFrame) _surfaceRebinds = 0;
        }
        // 稳定播放锁存（batch223，batch224 收紧时序）：
        // 首帧已出、正在播、不缓冲、位置在推进，这一轮
        // 就算加载成功立即收圈。旧实现先判锁存后置首帧
        // 标志、且要连续两轮（轮询 500ms），画面已出来
        // 还要多转一两秒。一轮干净信号已足够：之后真
        // 缓冲要连续两轮且位置停滞才再亮圈，不会闪暂停
        // 又回转圈。
        if ((firstFrame || _firstFrameSeen) &&
            _playing &&
            !rawBuffering &&
            positionAdvanced &&
            !_stablePlaying) {
          _stablePlaying = true;
          _spinnerTick.value++;
        }
        if (firstFrame && !_firstFrameSeen) {
          _firstFrameSeen = true;
          _firstFrameTimer?.cancel();
          _loadingSpinnerTimer?.cancel();
          _loadingSpinnerDelayed = false;
          // 按钮从加载圈切到暂停图标（batch214）：按钮层
          // 只听 _spinnerTick，首帧到达必须 bump 一次。
          _spinnerTick.value++;
        }
        if (_posterVisible && firstFrame && !rawBuffering) _hidePoster();
        final bufferingChanged = buffering != _buffering;
        _buffering = buffering;
        if (bufferingChanged) _spinnerTick.value++;
        // 缓冲看门狗（batch190）：位置不推进满 15 秒自动
        // 重播一次，再 15 秒仍不动明确报错停圈。
        if (buffering && !_backgrounded && _error == null) {
          _loadStage = '缓冲中…';
          _bufferingSince ??= DateTime.now();
          if (_bufferingSince != null &&
              _position.inMilliseconds <= _bufferingStartPositionMs) {
            final action = videoBufferingAction(
              elapsed: DateTime.now().difference(_bufferingSince!),
              positionAdvanced: false,
              retries: _bufferingRetries,
            );
            final url = _activeUrl ?? _content?.url;
            if (action == VideoBufferingAction.retry && url != null) {
              _bufferingRetries++;
              _bufferingSince = DateTime.now();
              _bufferingStartPositionMs = _position.inMilliseconds;
              unawaited(
                _issuePlay(
                  url: url,
                  headers: _content?.headers ?? const {},
                  position: _position,
                  decryptScheme:
                      _activeDecryptScheme ?? _content?.decryptScheme,
                  decryptKey: _activeDecryptKey ?? _content?.decryptKey,
                  decryptKid: _activeDecryptKid ?? _content?.decryptKid,
                  force: true,
                ).catchError((_) {}),
              );
            } else if (action == VideoBufferingAction.fail) {
              _buffering = false;
              _bufferingSince = null;
              setState(() {
                _error = '视频缓冲超时（30 秒位置无推进）：网络太慢或地址失效，可重试或换源';
                _playing = false;
                _showControls = true;
              });
              _spinnerTick.value++;
              return;
            }
          }
        } else {
          if (_position.inMilliseconds > _bufferingStartPositionMs) {
            _bufferingRetries = 0;
          }
          _bufferingSince = null;
          _bufferingStartPositionMs = _position.inMilliseconds;
        }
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
              _error = videoNativeErrorText(
                (snap['errorWhat'] as num?)?.toInt(),
                (snap['errorExtra'] as num?)?.toInt(),
              );
              _playing = false;
              _buffering = false;
              _showControls = true;
            });
            _spinnerTick.value++;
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
        // batch287：保留播放器上一集的 completed 残留不得
        // 在本集首帧前触发自动下一集（重进就跳集）；本集
        // 真播完必已出首帧且不在加载中。
        if (snap['completed'] == true &&
            _firstFrameSeen &&
            !_loading &&
            _chapter + 1 < _metas.length) {
          await _loadChapter(_chapter + 1);
          return;
        }
        if (snap['completed'] == true &&
            _firstFrameSeen &&
            !_loading &&
            !_finishedWork) {
          // 最后一集播完：看完视频计数 + 进度 finished（batch144，
          // 此前视频 finished 恒 false，统计永远数不到）。
          _finishedWork = true;
          _playing = false;
          _stablePlaying = true;
          _syncStatsCounting();
          claimFinishedWork(widget.repository, 'video', widget.book.id);
          _saveProgress();
        }
        // 进度落库节流 5 秒（原每 500ms 写库抢主线程/IO）。
        if (DateTime.now().difference(_lastSaveAt).inSeconds >= 5) {
          _lastSaveAt = DateTime.now();
          _saveProgress();
        }
        _maybePrefetchNext();
      } catch (_) {
        // 通道连续无响应（batch190）：明确报错停圈，不冻结
        // 在缓冲状态。测试环境无原生通道（debugContent）不介入。
        if (mounted &&
            widget.debugContent == null &&
            _viewId >= 0 &&
            _content?.url != null &&
            _error == null &&
            !_fallbackVisible &&
            !_backgrounded) {
          _snapshotFailures++;
          if (_snapshotFailures >= 3) {
            _buffering = false;
            setState(() {
              _error = '播放器无响应（原生通道连续超时），可重试或返回重进';
              _playing = false;
              _showControls = true;
            });
            _spinnerTick.value++;
          }
        }
      } finally {
        _pollInFlight = false;
      }
    });
  }

  /// 缓冲充足后预取下一集地址进章节缓存（延后触发，
  /// 不与当前集初始缓冲抢带宽），切集直接命中不转圈。
  void _maybePrefetchNext() {
    if (_prefetchedNext || _fallbackVisible || _loading) return;
    if (!videoPrefetchReady(
      firstFrameSeen: _firstFrameSeen,
      buffered: _buffered,
      positionSeconds: _position.inSeconds,
    )) {
      return;
    }
    _scheduleNeighborPrefetch();
  }

  /// 按章节预缓存地址进章节缓存：上下滑落位直接命中不现取
  /// 转圈。首帧已出且缓冲有余量才启动，下一集优先、串行
  /// 再上一集——旧实现加载完 500ms 双邻集并发，与当前集
  /// 首片抢带宽和扩展 worker，当前集反而一直转圈。
  void _scheduleNeighborPrefetch() {
    if (_prefetchedNext) return;
    _prefetchedNext = true;
    final forChapter = _chapter;
    final gen = _loadGen;
    _prefetchTimer?.cancel();
    _prefetchTimer = Timer(const Duration(seconds: 2), () async {
      if (!mounted || _fallbackVisible || _chapter != forChapter) return;
      if (!videoPrefetchReady(
        firstFrameSeen: _firstFrameSeen,
        buffered: _buffered,
        positionSeconds: _position.inSeconds,
      )) {
        // 还没余量：交回轮询，条件满足再触发。
        _prefetchedNext = false;
        return;
      }
      // 按目录章节预缓存（batch182）：向前/向后各 N 集，
      // 逐集串行预解析地址进章节缓存，不并发抢当前集带宽；
      // 只给最近下一集预热首片。
      final indices = precacheChapterIndices(
        isVolume: [for (final m in _metas) m.isVolume],
        current: forChapter,
        settings: _playerSettings,
      );
      for (final i in indices) {
        if (!mounted || gen != _loadGen || _chapter != forChapter) return;
        final locator = _metas[i].locator;
        if (locator == null) continue;
        try {
          final content = await ExtensionStore(widget.repository)
              .fetchChapterVideo(widget.book.id, locator);
          final url = content.url;
          if (i == forChapter + 1 &&
              url != null &&
              content.decryptKey == null &&
              !content.needsWebViewSniff) {
            unawaited(ExtensionHttp.warmup(url, content.headers));
          }
        } catch (_) {}
      }
    });
  }

  void _saveProgress() {
    if (_switchedAway || !_startResolved) return;
    if (_preserveUnresolvedProgress && _chapter == _unresolvedStartChapter) {
      return;
    }
    // 进度另存 locator（batch281）：目录插入片花/卷后下标
    // 漂移，继续播放按 locator 找回同一集。
    final locator = _chapter < _metas.length ? _metas[_chapter].locator : null;
    if (locator != null && locator.isNotEmpty) {
      unawaited(
        widget.repository
            .setSetting('video_progress_locator:${widget.book.id}', locator)
            .catchError((_) {}),
      );
    }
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
            finished: _finishedWork,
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

  /// 音视频互斥（batch241）：视频开播前暂停音频与 TTS，
  /// 视频声音不再被音频焦点压住、两边不同时出声。
  Future<void> _pauseOthersForVideo() async {
    await PlaybackArbiter.pauseAudio();
    unawaited(TtsReadingController.instance.stop().catchError((_) {}));
  }

  /// 音频开播时被仲裁暂停：原生暂停+图标同步，不自动恢复。
  Future<void> _pauseForAudio() async {
    if (!_playing && !_loading) return;
    _userPaused = true;
    _playing = false;
    _saveProgress();
    if (mounted) setState(() {});
    try {
      await _channel.invokeMethod('pause', {'viewId': _viewId});
    } catch (_) {}
  }

  Future<void> _togglePlay() async {
    // 点按前先同步原生真相（batch277）：回前台等状态不同步
    // 时按旧 _playing 算目标，第一下会走错分支要点两下。
    // snapshot 通道快，超时回退本地状态不挡点按。
    try {
      final snap = await _channel
          .invokeMapMethod<String, dynamic>('snapshot', {'viewId': _viewId})
          .timeout(const Duration(milliseconds: 800));
      if (snap != null && snap['prepared'] == true) {
        _playing = snap['playing'] == true;
      }
    } catch (_) {}
    // 乐观更新：图标先变，通道后发（等通道回包才变图标
    // 点按/双击暂停显得不跟手）。
    final target = !_playing;
    if (target) await _pauseOthersForVideo();
    _userPaused = !target;
    setState(() => _playing = target);
    if (!target) _saveProgress();
    _armHide();
    try {
      await _channel.invokeMethod(target ? 'resume' : 'pause', {
        'viewId': _viewId,
      });
    } catch (_) {}
  }

  Future<void> _seekBy(int seconds) async {
    final target = _position + Duration(seconds: seconds);
    var clamped = target < Duration.zero ? Duration.zero : target;
    if (_duration > Duration.zero && clamped > _duration) {
      clamped = _duration;
    }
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
      _orientationTouched = true;
      setState(() {
        _landscape = false;
        _rotating = true;
      });
      _applyOrientation(false);
      _rotateTimer?.cancel();
      _rotateTimer = Timer(const Duration(milliseconds: 900), () {
        if (mounted && _rotating) setState(() => _rotating = false);
      });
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
    final boost = _playerSettings.longPressSpeed;
    if (mounted) {
      setState(
        () => _seekHint = on ? '${boost.toStringAsFixed(1)}× 快进中' : null,
      );
    }
    try {
      await _channel.invokeMethod('setSpeed', {
        'viewId': _viewId,
        'speed': on ? boost : _speed,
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
              ExtensionButtonTiles(
                repository: widget.repository,
                place: 'player.controls',
                bookId: widget.book.id,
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
    await _pauseOthersForVideo();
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
    final content = videoContentWith(
      from,
      url: found,
      headers: {
        ...from.headers,
        if (from.webviewUrl != null &&
            !from.headers.keys.any((k) => k.toLowerCase() == 'referer'))
          'Referer': from.webviewUrl!,
      },
      expiresAt:
          from.expiresAt ??
          videoSniffedCacheExpiryMs(DateTime.now().millisecondsSinceEpoch),
    );
    // 兜底期间嗅到的真地址同样落缓存，重进不再走兜底页。
    unawaited(_persistChapterCache(content));
    _showPoster(_chapter);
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
    _activeUrl = found;
    _firstFrameSeen = false;
    _stablePlaying = false;
    _lastPolledPositionMs = -1;
    _userPaused = false;
    _firstFrameRetries = 0;
    _startPoller();
    try {
      await _issuePlay(
        url: found,
        headers: content.headers,
        position: _position,
      );
    } catch (_) {}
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

  /// 当前画质下标：切换成功记录优先，其次按地址/实际
  /// 尺寸判定（batch235，状态准确不冒认）。
  int get _effectiveQualityIndex {
    final qualities = _content?.qualities ?? const [];
    if (_currentQualityIndex >= 0 && _currentQualityIndex < qualities.length) {
      return _currentQualityIndex;
    }
    return videoCurrentQualityIndex(
      qualities: [for (final q in qualities) (label: q.label, url: q.url)],
      activeUrl: _activeUrl,
      contentUrl: _content?.url,
      actualWidth: _videoWidth ?? _content?.width,
      actualHeight: _videoHeight ?? _content?.height,
    );
  }

  String _qualityLabelAt(int index) {
    final qualities = _content?.qualities ?? const [];
    final q = qualities[index];
    final isCurrent = index == _effectiveQualityIndex;
    return videoQualityDisplayLabel(
      label: q.label,
      url: q.url,
      actualWidth: isCurrent ? (_videoWidth ?? _content?.width) : null,
      actualHeight: isCurrent ? (_videoHeight ?? _content?.height) : null,
      fallback: '档位${index + 1}',
    );
  }

  /// 底部菜单画质按钮显示名：当前具体档位（如 720p），
  /// 不显示笼统「画质」（batch235）。
  String get _qualityButtonLabel {
    final qualities = _content?.qualities ?? const [];
    if (qualities.isEmpty) return '自动';
    final current = _effectiveQualityIndex;
    if (current >= 0) return _qualityLabelAt(current);
    return videoQualityDisplayLabel(
      label: '',
      url: _activeUrl ?? _content?.url ?? '',
      actualWidth: _videoWidth ?? _content?.width,
      actualHeight: _videoHeight ?? _content?.height,
      fallback: _qualityLabelAt(0),
    );
  }

  Future<void> _pickQuality() async {
    final qualities = _content?.qualities ?? const [];
    if (qualities.isEmpty) return;
    final current = _effectiveQualityIndex;
    final picked = await showMoliSheet<int>(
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
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              for (var i = 0; i < qualities.length; i++)
                ListTile(
                  key: ValueKey('video-quality-$i'),
                  title: Text(
                    _qualityLabelAt(i),
                    maxLines: 1,
                    softWrap: false,
                    style: const TextStyle(fontSize: 15, fontFamily: 'Roboto'),
                  ),
                  trailing: i == _switchingQualityIndex
                      ? const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // 统一 MoliSpinner 纯色圆润光圈
                            // （batch235，不用框架指示器）。
                            MoliSpinner(size: 16, strokeWidth: 2),
                            SizedBox(width: 6),
                            Text('切换中'),
                          ],
                        )
                      : i == current
                      ? const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('当前'),
                            SizedBox(width: 4),
                            Icon(Icons.check_rounded),
                          ],
                        )
                      : null,
                  onTap: () => Navigator.pop(context, i),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await _switchQuality(picked);
  }

  /// 无缝切换画质（batch235）：不重取整章、不暂停旧画面
  /// 干等。新档交原生后台 prepare，成功才在同一位置换
  /// 播放器；失败/超时保留旧画质并提示，超时可取消
  /// （再选其它档/切集/退出都会取消未完成准备）。
  Future<void> _switchQuality(int index) async {
    final qualities = _content?.qualities ?? const [];
    if (index < 0 || index >= qualities.length) return;
    if (index == _effectiveQualityIndex && _switchingQualityIndex == null) {
      return;
    }
    final picked = qualities[index];
    final label = _qualityLabelAt(index);
    final currentLabel = _qualityButtonLabel;
    if (_viewId < 0 || widget.debugContent != null) {
      // 测试/无原生视图：只更新当前档状态供界面核对。
      setState(() => _currentQualityIndex = index);
      return;
    }
    final gen = ++_qualitySwitchGen;
    if (_switchingQualityIndex != null) {
      // 上一档还在准备：先取消它，旧画面始终没停过。
      await _channel
          .invokeMethod('cancelQualitySwitch', {'viewId': _viewId})
          .catchError((_) {});
      if (!mounted || gen != _qualitySwitchGen) return;
    }
    setState(() {
      _switchingQualityIndex = index;
      _seekHint = '正在切换到$label…';
    });
    _seekHintTimer?.cancel();
    try {
      await _channel
          .invokeMethod('switchQuality', {
            'viewId': _viewId,
            'url': picked.url,
            'headers': _content?.headers ?? const <String, String>{},
            'speed': _speed,
            'autoplay': _playing,
            'decryptScheme': picked.decryptScheme ?? '',
            'decryptKey': picked.decryptKey ?? '',
            'decryptKid': picked.decryptKid ?? '',
          })
          .timeout(const Duration(seconds: 25));
      if (!mounted || gen != _qualitySwitchGen) return;
      // 原生已在旧位置无缝换上新档，此时才更新当前状态。
      _activeUrl = picked.url;
      _activeDecryptScheme = picked.decryptScheme;
      _activeDecryptKey = picked.decryptKey;
      _activeDecryptKid = picked.decryptKid;
      _markPlayed(_viewId, _chapter, picked.url);
      setState(() {
        _currentQualityIndex = index;
        _switchingQualityIndex = null;
        _seekHint = '已切换到$label';
      });
      _seekHintTimer?.cancel();
      _seekHintTimer = Timer(const Duration(milliseconds: 900), () {
        if (mounted) setState(() => _seekHint = null);
      });
    } catch (_) {
      // 失败/超时：取消后台准备，旧画质原样继续播。
      unawaited(
        _channel
            .invokeMethod('cancelQualitySwitch', {'viewId': _viewId})
            .catchError((_) {}),
      );
      if (!mounted || gen != _qualitySwitchGen) return;
      setState(() {
        _switchingQualityIndex = null;
        _seekHint = null;
      });
      showMoliSnackBar(context, '切换$label失败，已保留当前画质$currentLabel');
    }
  }

  Widget _centerButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    double size = 52,
    bool primary = false,
    Widget? child,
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
            child:
                child ??
                Icon(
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
    Key? key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      key: key,
      icon: Icon(icon, color: Colors.white),
      tooltip: tooltip,
      onPressed: onPressed,
    );
  }

  Widget _lockButton() => _plainIconButton(
    key: const ValueKey('video-lock'),
    icon: _locked ? Icons.lock_rounded : Icons.lock_open_rounded,
    tooltip: _locked ? '解锁' : '锁定',
    onPressed: () => setState(() {
      _locked = !_locked;
      if (!_locked) _showControls = true;
    }),
  );

  /// 顶部书名+章节白字（长名可左右滑，短名居中）。
  Widget _titleBlock(String chapterTitle) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      // 名字和集数靠左不居中（batch184）。
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ScrollText(
          alignLeft: true,
          text: widget.book.title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.w700,
            shadows: [Shadow(color: Colors.black, blurRadius: 6)],
          ),
        ),
        _ScrollText(
          alignLeft: true,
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
    if (_locked) return;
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
      if (_playerSettings.doubleTapAction == DoubleTapAction.seek) {
        // 双击快退/快进（其它设置）：左半屏快退、右半屏
        // 快进，秒数自填；菜单显隐不变（第一下已切换）。
        final width = MediaQuery.sizeOf(context).width;
        final seconds = _playerSettings.doubleTapSeekSeconds;
        unawaited(_seekBy(position.dx < width / 2 ? -seconds : seconds));
      } else {
        // 双击暂停/播放（默认）。第一下已切换菜单，
        // 第二下切回后按播放态定显隐：暂停亮菜单，
        // 播放隐菜单。
        final willPlay = !_playing;
        unawaited(_togglePlay());
        setState(() => _showControls = !willPlay);
      }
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
        onLongPressStart: (_) {
          if (!_locked) _setBoost(true);
        },
        onLongPressEnd: (_) => _setBoost(false),
        onLongPressCancel: () => _setBoost(false),
        // 横滑进度（batch235）：秒数跟随拖动距离增减，
        // 拖动中显示秒数与目标时间、松手才 seek；死区内
        // 小滑动不误触（旧实现速度过阈值固定 ±15 秒）。
        onHorizontalDragStart: (_) {
          _hDragDx = 0;
          _hDragSeconds = 0;
        },
        onHorizontalDragUpdate: (details) {
          if (_locked || _fallbackVisible) return;
          _hDragDx += details.primaryDelta ?? 0;
          final seconds = videoHorizontalSeekSeconds(
            dragDx: _hDragDx,
            screenWidth: MediaQuery.sizeOf(context).width,
            duration: _duration,
          );
          if (seconds == _hDragSeconds) return;
          _hDragSeconds = seconds;
          _seekHintTimer?.cancel();
          setState(() {
            if (seconds == 0) {
              _seekHint = null;
            } else {
              var target = _position + Duration(seconds: seconds);
              if (target < Duration.zero) target = Duration.zero;
              if (_duration > Duration.zero && target > _duration) {
                target = _duration;
              }
              _seekHint =
                  '${seconds > 0 ? '+' : ''}$seconds秒 · '
                  '${formatAudioTime(target)}';
            }
          });
        },
        onHorizontalDragEnd: (_) {
          final seconds = _hDragSeconds;
          _hDragDx = 0;
          _hDragSeconds = 0;
          if (_locked || seconds == 0) {
            if (_seekHint != null && !_boosting) {
              setState(() => _seekHint = null);
            }
            return;
          }
          unawaited(_seekBy(seconds));
        },
        onHorizontalDragCancel: () {
          _hDragDx = 0;
          _hDragSeconds = 0;
          if (_seekHint != null && !_boosting) {
            setState(() => _seekHint = null);
          }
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
            // 画面盒尺寸一次落位、绝不动画（batch122）：
            // AndroidView/SurfaceView 尺寸跟随 Flutter 布局
            // 是异步的，旧实现转屏 320ms 逐帧改盒子尺寸，
            // 原生 Surface 缓冲 resize 滞后，旧缓冲被拉伸
            // 到新尺寸上，画面变形一下才恢复。主流播放器
            // 转屏只在系统转屏动画里一次 snap，盒子比例
            // 恒为视频比例，变形窗口不存在。
            child: SizedBox(
              key: const ValueKey('video-surface'),
              width: surfaceSize.width,
              height: surfaceSize.height,
              child: widget.debugContent == null && _content?.url == null
                  ? const ColoredBox(color: Colors.black)
                  : widget.debugContent != null
                  // 黑底占位（batch235）：上下滑切集全程黑底，
                  // 不用蓝绿渐变占位漏出绿色。
                  ? Container(
                      color: Colors.black,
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
                        _viewWatchdogTimer?.cancel();
                        final url = _activeUrl ?? _content?.url;
                        // 与 _loadChapter 只播一次：谁先下达
                        // play 另一方跳过，防同地址二次缓冲。
                        if (url != null && !_backgrounded) {
                          _startPoller();
                          unawaited(
                            _issuePlay(
                              url: url,
                              headers: _content!.headers,
                              position: _position,
                              decryptScheme:
                                  _activeDecryptScheme ??
                                  _content!.decryptScheme,
                              decryptKey:
                                  _activeDecryptKey ?? _content!.decryptKey,
                              decryptKid:
                                  _activeDecryptKid ?? _content!.decryptKid,
                            ).catchError((Object e) {
                              if (!mounted || _fallbackVisible) return;
                              setState(() {
                                _error = '视频播放失败：${videoErrorText(e)}，可重试或换源';
                                _playing = false;
                                _buffering = false;
                                _showControls = true;
                              });
                              _spinnerTick.value++;
                            }),
                          );
                        }
                      },
                    ),
            ),
          );
        },
      ),
    );
  }

  /// 海报画面（邻集页与切集海报层共用同一视觉）：封面
  /// 压暗铺满+底部渐变集名，接近真画面明暗；上下滑落位
  /// 后海报层同图接管再交叉淡入真画面，不再大图标海报
  /// →黑屏→画面的硬切割裂。
  Widget _posterArt(int index) {
    final title = index < _metas.length ? _metas[index].title : '';
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_coverBytes != null)
          // 限解码宽：封面原图全尺寸解码在拖动首帧抢帧。
          Image.memory(
            _coverBytes!,
            fit: BoxFit.cover,
            // 海报只是压暗背景（batch258）：解码宽 640
            // 足够，首次进入不付 1280 全宽解码抢首帧。
            cacheWidth: 640,
            filterQuality: FilterQuality.medium,
          )
        else
          // 无封面黑底（batch235）：邻集页/海报层上下滑
          // 切集全程黑底，旧蓝灰→青绿渐变漏绿已删。
          const ColoredBox(color: Colors.black),
        Container(color: Colors.black.withValues(alpha: 0.45)),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: const EdgeInsets.fromLTRB(24, 48, 24, 72),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x00000000), Color(0xB3000000)],
              ),
            ),
            child: Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.w700,
                shadows: [Shadow(color: Colors.black, blurRadius: 8)],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 邻集预加载页：上下滑时跟指滑入；地址已预取，落位
  /// 切集直接播。只建封面不建第二个解码器，避免双解码
  /// 抢资源掉帧。
  Widget _neighborPoster(int index) {
    return RepaintBoundary(
      child: KeyedSubtree(
        key: ValueKey('video-neighbor-$index'),
        child: _posterArt(index),
      ),
    );
  }

  /// 切集/首进海报交叉淡入层：盖在 PageView 之上、控件
  /// 之下；首帧就绪 AnimatedOpacity 淡出，不拦截手势。
  Widget _posterOverlay() {
    final chapter = _posterChapter;
    if (chapter == null) return const SizedBox.shrink();
    return Positioned.fill(
      child: IgnorePointer(
        child: AnimatedOpacity(
          key: const ValueKey('video-poster-overlay'),
          opacity: _posterVisible ? 1 : 0,
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOut,
          // 淡出播完才撤层（提前撤子节点就没有交叉淡入）。
          onEnd: () {
            if (!_posterVisible && mounted) {
              setState(() => _posterChapter = null);
            }
          },
          child: RepaintBoundary(child: _posterArt(chapter)),
        ),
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
    final controlsVisible = !_locked && (_showControls || !_playing);
    // 拖动切集/转屏期间控件与渐变淡出，落位/转完淡回。
    final chromeOpacity = videoChromeOpacity(
      controlsVisible: controlsVisible,
      pageDragging: _pageDragging,
      rotating: _rotating,
    );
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
                  // batch287：jumpToPage 在布局期同步派发滚动
                  // 通知时，handler 里 setState/通知 tick 会
                  // 在 build 期调度重建（断言/掉帧）；延后到
                  // 帧后处理，拖动状态语义不变。
                  void handle() {
                    if (!mounted) return;
                    if (n is ScrollStartNotification && n.dragDetails != null) {
                      if (!_pageDragging) {
                        setState(() => _pageDragging = true);
                      }
                      _spinnerTick.value++;
                    } else if (n is ScrollEndNotification) {
                      if (_pageDragging) {
                        setState(() => _pageDragging = false);
                      }
                      _spinnerTick.value++;
                      _armHide();
                    }
                  }

                  if (WidgetsBinding.instance.schedulerPhase ==
                      SchedulerPhase.persistentCallbacks) {
                    WidgetsBinding.instance.addPostFrameCallback(
                      (_) => handle(),
                    );
                  } else {
                    handle();
                  }
                  return false;
                },
                child: PageView.builder(
                  key: const ValueKey('video-page-view'),
                  controller: _pageController,
                  scrollDirection: Axis.vertical,
                  // 预建上下邻集页：拖动首帧不再现建海报页
                  // （解码/布局抢帧，上下滑掉帧）。batch242：
                  // 入场转场期不预建邻集（两张全屏海报解码+
                  // 渐变与转场抢帧），转场完成统一重建时开启。
                  allowImplicitScrolling: _entranceSettled,
                  physics: _locked
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  itemCount: _metas.isEmpty ? 1 : _metas.length,
                  onPageChanged: (index) {
                    // 首进页码同步完成前（batch289）：越界跳页
                    // 弹簧落位不是用户切集，不改 _chapter、
                    // 不落盘错集；同步后上下滑照常切集。
                    if (!_initialPageSyncDone) return;
                    if (index != _chapter) unawaited(_loadChapter(index));
                  },
                  itemBuilder: (context, index) => _pageGesture(
                    index == _chapter
                        ? _videoSurface()
                        : _neighborPoster(index),
                  ),
                ),
              ),
              _posterOverlay(),
              // 上下渐变遮罩：控件浮在画面上也清晰。
              IgnorePointer(
                child: RepaintBoundary(
                  child: AnimatedOpacity(
                    opacity: chromeOpacity,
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
                  // 加载转动在暂停/播放按钮处（batch98）：
                  // 控件可见时按钮内转圈，独立层只在控件
                  // 隐藏（缓冲中自动隐菜单）时兜底显示，
                  // 全页同一时刻只有一个圈。
                  if (!_spinnerVisible || chromeOpacity > 0) {
                    return const SizedBox.shrink();
                  }
                  final showText = widget.debugContent == null;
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
                                ? Text(
                                    _buffering ? '缓冲中…' : _loadStage,
                                    key: const ValueKey('video-load-stage'),
                                    style: const TextStyle(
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
                        SizedBox(
                          width: 320,
                          child: Text(
                            _error!,
                            key: const ValueKey('video-error-text'),
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                            ),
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
              // 锁定按钮（batch188）：竖屏放在下一集按钮正下方
              // （左侧居中会和上一集重叠），横屏改到右侧居中；
              // 菜单时点锁定，锁定时只留此钮，再点击解锁。
              // 中央按钮排总宽 336、下一集中心在屏幕中心右侧
              // 144 处，锁定钮（48）与它同中心线、下方 12。
              if (controlsVisible || _locked)
                if (_landscape)
                  Positioned(
                    right: 16,
                    top: 0,
                    bottom: 0,
                    child: Center(child: _lockButton()),
                  )
                else
                  Positioned(
                    left: MediaQuery.sizeOf(context).width / 2 + 144 - 24,
                    top: MediaQuery.sizeOf(context).height / 2 + 24 + 12,
                    child: _lockButton(),
                  ),
              if (_seekHint != null)
                Positioned(
                  // 横屏长按倍速标识往上移（batch200）：横屏
                  // 高度矮，距顶 120 落在画面中上部；上移到
                  // 顶栏正下方。竖屏与快进/快退提示位置不变。
                  top: insets.top + (_landscape && _boosting ? 56 : 120),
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
                Positioned.fromRect(
                  // batch214：区域按冻结的稳定安全区算（见
                  // danmakuAreaRect/_stableDanmakuPadding），
                  // 菜单/系统栏显隐改的 padding 与
                  // viewPadding 原始值都不读，横屏呼出菜单
                  // 弹幕不下移、轨道不重排；竖屏另预留顶部
                  // 菜单高，弹幕从菜单下方起不重叠，横屏
                  // 预留 0 保持原样。方向按实际画面宽高判，
                  // 转屏途中与菜单设置不一致也不跳。
                  key: const ValueKey('video-danmaku-area'),
                  rect: () {
                    final size = MediaQuery.sizeOf(context);
                    final landscape = size.width > size.height;
                    return danmakuAreaRect(
                      screenSize: size,
                      viewPadding: _stableDanmakuPadding(context, landscape),
                      areaFraction: _danmakuArea,
                      topReserve: landscape ? 0 : danmakuTopMenuReserve,
                      fontSize: _danmakuFontSize,
                    );
                  }(),
                  child: IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: (_pageDragging || _rotating) ? 0 : 1,
                      duration: const Duration(milliseconds: 180),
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
                ),
              Positioned(
                left: 16,
                right: 16,
                bottom: insets.bottom + 205,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: (_pageDragging || _rotating) ? 0 : 1,
                    duration: const Duration(milliseconds: 180),
                    child: RepaintBoundary(
                      child: ValueListenableBuilder<int>(
                        valueListenable: _subtitleTick,
                        builder: (_, _, _) => _subtitleThreeLines(),
                      ),
                    ),
                  ),
                ),
              ),
              IgnorePointer(
                ignoring: chromeOpacity == 0,
                child: AnimatedOpacity(
                  key: const ValueKey('video-controls'),
                  opacity: chromeOpacity,
                  duration: const Duration(milliseconds: 220),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AnimatedPositioned(
                        duration: const Duration(milliseconds: 320),
                        curve: Curves.easeOutCubic,
                        // 横屏菜单往上移的往上（batch184）：顶栏贴顶。
                        top: insets.top + (_landscape ? 2 : 10),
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
                      if (_error == null)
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
                              // 加载转动放暂停/播放按钮处，
                              // 加载完变暂停图标（batch98）。
                              ValueListenableBuilder<int>(
                                valueListenable: _spinnerTick,
                                builder: (context, _, _) {
                                  final spinning = _buttonSpinning;
                                  return _centerButton(
                                    icon: _playing
                                        ? Icons.pause
                                        : Icons.play_arrow,
                                    tooltip: spinning
                                        ? '加载中'
                                        : (_playing ? '暂停' : '播放'),
                                    size: 72,
                                    primary: true,
                                    onPressed: spinning ? null : _togglePlay,
                                    child: spinning
                                        ? const Center(
                                            key: ValueKey('video-spinner'),
                                            child: MoliPageSpinner(
                                              color: Colors.white,
                                            ),
                                          )
                                        : null,
                                  );
                                },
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
                      AnimatedPositioned(
                        duration: const Duration(milliseconds: 320),
                        curve: Curves.easeOutCubic,
                        left: 16,
                        right: 16,
                        // 横屏往下移的往下：底栏贴底，上下拉开不拥挤。
                        bottom: insets.bottom + (_landscape ? 2 : 14),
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
                                            Colors.white54,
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
                            SizedBox(height: _landscape ? 2 : 6),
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
                                      key: const ValueKey(
                                        'video-quality-button',
                                      ),
                                      icon: Icons.high_quality_outlined,
                                      label: _qualityButtonLabel,
                                      // 竖屏四按钮等宽会把 1080p 的 p
                                      // 省略掉（batch270）：画质占更宽
                                      // 份额，档位名完整显示。
                                      flex: 2,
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
  const _ScrollText({
    required this.text,
    required this.style,
    this.alignLeft = false,
  });
  final String text;
  final TextStyle style;
  final bool alignLeft;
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
            textAlign: alignLeft ? TextAlign.left : TextAlign.center,
            style: style,
          ),
        ),
      ),
    );
  }
}

class _CapsuleButton extends StatelessWidget {
  const _CapsuleButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.flex = 1,
  });
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final int flex;
  @override
  Widget build(BuildContext context) {
    return Expanded(
      flex: flex,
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
                  // 不省略（batch270）：窄屏按比例缩字号保全文，
                  // 1080p 的 p 不再被 … 吃掉。
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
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
