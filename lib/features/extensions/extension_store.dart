import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:flutter/foundation.dart'
    show ValueNotifier, compute, visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:path_provider/path_provider.dart';

import '../../core/content_block.dart';
import '../../data/chapter_codec.dart';
import '../../data/database.dart';
import '../../data/browse_history.dart';
import '../../data/library_repository.dart';
import 'extension_aggregate.dart';
import 'extension_image_decrypt.dart';
import 'extension_ecosystem.dart';
import 'extension_export.dart' show ExportTarget, decodeExtensionBundle;
import 'extension_html_content.dart';
import 'extension_http.dart';
import 'extension_models.dart';
import 'extension_open_url.dart'
    show extensionBaseUrlOf, resolveExtensionOpenUrl;
import 'extension_runtime.dart';
import '../reader/playback_arbiter.dart';
import 'paragraph_comments.dart';
import 'system_proxy.dart';

/// 书籍正文数据（getContentData 返回，batch268 预热会话缓存共用）。
typedef ExtensionContentData = ({
  String text,
  List<ParagraphCommentRef> paragraphComments,
  List<CommentBox> commentBoxes,
  List<ExtensionHtmlBlock> htmlBlocks,
  String? volumeCover,
  String? html,
  String? css,
});

/// 详情预热取消令牌（batch268）：详情页 dispose/换书时取消。
/// 宿主 fetch 已发出无法真中止（Abort 只在 JS 侧），取消后
/// 丢弃结果不写会话缓存、不再续发后续请求。
class ExtensionPrewarmToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// 扩展存储与服务：扩展列表/脚本/storage/Cookie 持久化在 app_settings，
/// 运行时按扩展缓存；加入书架的扩展书 format='extension'，
/// 章节行 locator 存 chapterId，正文打开时现取并缓存进 chapters。
/// 大图 base64 解码移后台 isolate：主线程同步解码数 MB
/// 字符串会冻住光圈动画与滚动（光圈卡顿根源之一）。
/// 小图直接解，避免 isolate 往返开销。
Uint8List _decodeBase64Sync(String text) =>
    base64Decode(text.replaceAll(RegExp(r'\s'), ''));

Future<Uint8List> decodeComicBase64(String text) async {
  if (text.length < 256 * 1024) return _decodeBase64Sync(text);
  return compute(_decodeBase64Sync, text);
}

/// 漫画落盘图目录扫描（batch176）：后台 isolate 同步扫，
/// 文件多时不卡界面。返回 [byChapter, otherBytes, total]。
List<Object> _scanComicCacheDir(String dirPath) {
  final byChapter = <int, int>{};
  var otherBytes = 0;
  var total = 0;
  final dir = Directory(dirPath);
  if (!dir.existsSync()) return [byChapter, 0, 0];
  final pattern = RegExp(r'^(\d+)_\d+_.+\.bin$');
  for (final entity in dir.listSync()) {
    if (entity is! File) continue;
    final size = entity.lengthSync();
    total += size;
    final match = pattern.firstMatch(entity.uri.pathSegments.last);
    final chapter = match == null ? null : int.tryParse(match.group(1)!);
    if (chapter == null) {
      otherBytes += size;
    } else {
      byChapter[chapter] = (byChapter[chapter] ?? 0) + size;
    }
  }
  return [byChapter, otherBytes, total];
}

/// 用户自建扩展分组（batch134）。batch135 起与「我的分组」完全
/// 同口径：固定分类（全部/小说/漫画/音频/视频/聚合）与自建分组在
/// 同一条分组行里，自建排在后面不另开一行；整行可拖动换位置、
/// 每项可开关显示，扩展管理里批量移动。
class ExtensionGroup {
  const ExtensionGroup({required this.id, required this.name});

  final String id;
  final String name;

  Map<String, String> toJson() => {'id': id, 'name': name};
}

/// 同 repository 全部 ExtensionStore 共享的列表状态（batch128）。
class _SharedExtensionList {
  List<InstalledExtension>? cache;

  /// 列表落库代次（batch164）：list() 查库期间若有导入落库，
  /// 迟到的旧查询结果不得覆盖新缓存（否则刚导入的扩展从
  /// 列表消失/退回旧脚本，要退出重进才恢复）。
  int cacheGeneration = 0;

  /// 导入/编辑保存串行队列（batch164）：多入口并发导入时
  /// 各自拿旧列表落库会互相覆盖，后落库的把先导入的抹掉。
  Future<void> mutationQueue = Future.value();
  final Map<bool, List<ExtensionGroup>> groupsCache = {};
  final Map<bool, Map<String, String>> groupMembersCache = {};
  final Map<bool, (List<String>, Set<String>)> groupRowCache = {};
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// 目录后台刷新（batch140）：同书在飞去重、上次尝试时刻
  /// （冷却防反复进出打源站）、刷新成功广播。按 repository
  /// 共享，详情/阅读器各建一份 store 也只发一次请求。
  final Map<String, Future<bool>> tocRefreshInFlight = {};
  final Map<String, DateTime> tocRefreshLastAttempt = {};
  final ValueNotifier<ExtensionTocUpdate?> tocUpdates =
      ValueNotifier<ExtensionTocUpdate?>(null);
  int tocUpdateSerial = 0;
}

/// 一次目录后台刷新成功落库的广播（batch140）：详情页与
/// 四容器监听后原位换新目录，不退出重进。
class ExtensionTocUpdate {
  const ExtensionTocUpdate({
    required this.bookId,
    required this.chapterCount,
    required this.serial,
  });

  final String bookId;

  /// 刷新后目录总行数（含卷行）。
  final int chapterCount;
  final int serial;
}

/// 一次扩展校验结果（batch162）：全链搜索→发现→详情→目录→
/// 正文全通且各步有实际数据才算正常；任一步报错或返回空即
/// 失效，[message] 写明哪一步、什么原因。结果按脚本指纹
/// 落盘，脚本更新后旧结果自动作废不冒充新脚本状态。
class ExtensionValidationResult {
  const ExtensionValidationResult({
    required this.ok,
    required this.message,
    required this.checkedAt,
    required this.scriptFingerprint,
    this.failureLabel,
  });

  final bool ok;

  /// 失败归因（batch255）：网络超时/登录态失效/签名或脚本失效等。
  final String? failureLabel;
  final String message;
  final int checkedAt;
  final String scriptFingerprint;

  Map<String, dynamic> toJson() => {
    'ok': ok,
    'message': message,
    'checkedAt': checkedAt,
    'fp': scriptFingerprint,
    if (failureLabel != null) 'failureLabel': failureLabel,
  };

  static ExtensionValidationResult? fromJson(Object? raw) {
    if (raw is! Map) return null;
    return ExtensionValidationResult(
      ok: raw['ok'] == true,
      message: '${raw['message'] ?? ''}',
      checkedAt: (raw['checkedAt'] as num?)?.toInt() ?? 0,
      scriptFingerprint: '${raw['fp'] ?? ''}',
      failureLabel: raw['failureLabel']?.toString(),
    );
  }
}

class ExtensionStore {
  ExtensionStore(this.repository, {this.comicCacheDirProvider});

  final LibraryRepository repository;

  /// 漫画图片落盘缓存目录（测试注入临时目录；缺省应用支持目录）。
  final Future<Directory> Function()? comicCacheDirProvider;

  /// 落盘缓存总量上限，超出按最久未用淘汰。
  static const comicCacheCapBytes = 512 * 1024 * 1024;

  static const _listKey = 'extensions_v1';

  /// 页面 HTML 自定义区域（batch252）：发现/搜索/目录返回的
  /// htmlBlocks 按 extId|place 暂存，页面渲染时取。静态表
  /// （ExtensionStore 多实例共用）；新一页返回覆盖旧块，
  /// 返回数组（无 htmlBlocks）时清掉该 place 旧块不残留。
  static final _pageHtmlBlocks = <String, List<ExtensionHtmlBlock>>{};

  static List<ExtensionHtmlBlock> htmlBlocksFor(
    String extensionId,
    String place,
  ) => _pageHtmlBlocks['$extensionId|$place'] ?? const [];

  static void _setHtmlBlocks(
    String extensionId,
    String place,
    List<ExtensionHtmlBlock> blocks,
  ) {
    final key = '$extensionId|$place';
    if (blocks.isEmpty) {
      _pageHtmlBlocks.remove(key);
    } else {
      _pageHtmlBlocks[key] = blocks;
    }
  }

  static const groupsSettingKey = 'extension_groups_v1';
  static const groupMembersSettingKey = 'extension_group_members_v1';
  static const groupRowSettingKey = 'extension_group_row_v1';

  /// 扩展+分组（batch211）：与扩展分组完全分开的另一套
  /// 分组/成员/行序，数据与入口独立，互不影响。
  static const plusGroupsSettingKey = 'extension_plus_groups_v1';
  static const plusGroupMembersSettingKey = 'extension_plus_group_members_v1';
  static const plusGroupRowSettingKey = 'extension_plus_group_row_v1';

  static String _groupsKey(bool plus) =>
      plus ? plusGroupsSettingKey : groupsSettingKey;
  static String _groupMembersKey(bool plus) =>
      plus ? plusGroupMembersSettingKey : groupMembersSettingKey;
  static String _groupRowKey(bool plus) =>
      plus ? plusGroupRowSettingKey : groupRowSettingKey;
  static const validationSettingKey = 'extension_validation_v1';
  static const exportTargetsSettingKey = 'extension_export_targets_v1';

  /// 导出指向（batch163）：从未设置过时默认知秋网盘一条；
  /// 用户删光后存空列表，不再自动补回默认。
  Future<List<ExportTarget>> exportTargets() async {
    final raw = await repository.getSetting(exportTargetsSettingKey);
    if (raw == null) return const [ExportTarget.defaultTarget];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return [for (final item in decoded) ?ExportTarget.fromJson(item)];
      }
    } catch (_) {}
    return const [ExportTarget.defaultTarget];
  }

  /// 扩展+只认 config.plus 声明（batch238 删手动移入/移出）。
  static bool isPlus(InstalledExtension ext) => ext.config.plus;

  Future<void> saveExportTargets(List<ExportTarget> targets) =>
      repository.setSetting(
        exportTargetsSettingKey,
        jsonEncode([for (final t in targets) t.toJson()]),
      );

  /// Fixed group-row categories, in default order — same as
  /// 我的宝藏 (全部/小说/漫画/音频/视频）, with the
  /// extension-only 聚合 behind them (batch141).
  static const fixedGroupKeys = [
    'fixed:all',
    'fixed:book',
    'fixed:comic',
    'fixed:audio',
    'fixed:video',
    'fixed:aggregate',
  ];
  static String customGroupKey(String groupId) => 'custom:$groupId';

  /// 视频地址内存缓存（batch98）：退出重进/上下滑回切同集
  /// 不再查库+JSON 解码，进程内直接命中；过期按内容
  /// expiresAt 判定，forceRefresh 绕过并刷新。静态共享，
  /// ExtensionStore 多处实例化也同一份。
  static final _videoMemCache = <String, VideoContent>{};

  /// 同集并发取址去重（batch98）：预取与点播同时触发只发
  /// 一次扩展请求，后到者等同一 Future，不重复签名/取流。
  static final _videoInFlight =
      <String, ({Future<VideoContent> future, DateTime startedAt})>{};

  /// in-flight 取址挂死上限（batch150）：底层扩展调用若
  /// 长时间不返回，旧实现把同一挂死 Future 缓存给每次
  /// 重进，退出再进也一直加载。超限视为挂死，重新发起
  /// 取址替换之；旧调用晚到不覆盖新结果。
  static const inFlightStaleAfter = Duration(seconds: 60);

  /// 音频地址/容器类型会话缓存（batch143）：宝藏返回重进
  /// 不再查库扫目录+解码 payload、不再查类型小键；与视频
  /// 同口径静态共享，过期/强制刷新照常重取。
  static final _audioMemCache = <String, AudioContent>{};
  static final _audioInFlight =
      <String, ({Future<AudioContent> future, DateTime startedAt})>{};
  static final _bookTypeMemCache = <String, String>{};

  /// 四容器详情预热会话缓存（batch268）：小说正文数据、
  /// 漫画图片列表与首图字节只进内存，不落章节缓存，
  /// 存储规则不变；点进容器直接命中不重取。
  static final _bookContentMemCache = <String, ExtensionContentData>{};
  static final _comicMemCache = <String, List<ComicImage>>{};
  static final _comicImageBytesMemCache = <String, Uint8List>{};
  static final _prewarmInFlight =
      <String, ({Future<bool> future, ExtensionPrewarmToken? token})>{};

  static void debugClearVideoMemCache() {
    _videoMemCache.clear();
    _videoInFlight.clear();
    _audioMemCache.clear();
    _audioInFlight.clear();
    _bookTypeMemCache.clear();
    _bookContentMemCache.clear();
    _comicMemCache.clear();
    _comicImageBytesMemCache.clear();
    _prewarmInFlight.clear();
  }

  /// 测试注入：塞一个已挂死（startedAt 在过去）的 in-flight
  /// 取址，验证重进不再等它（batch150）。
  static void debugSeedStaleAudioInFlight(
    String bookId,
    String chapterId,
    Future<AudioContent> future,
  ) {
    _audioInFlight['$bookId|$chapterId'] = (
      future: future,
      startedAt: DateTime.now().subtract(
        inFlightStaleAfter + const Duration(seconds: 1),
      ),
    );
  }

  static void debugSeedStaleVideoInFlight(
    String bookId,
    String chapterId,
    Future<VideoContent> future,
  ) {
    _videoInFlight['$bookId|$chapterId'] = (
      future: future,
      startedAt: DateTime.now().subtract(
        inFlightStaleAfter + const Duration(seconds: 1),
      ),
    );
  }

  /// 同步读会话内已定型的容器类型（batch143）：命中时
  /// ReaderContainer 首帧直接建对应容器，不先闪「正在
  /// 打开」骨架再等查库。未命中返回 null 走异步解析。
  static String? cachedBookType(String bookId) => _bookTypeMemCache[bookId];

  /// 详情页已知定型时同步种子（batch258）：点开始阅读
  /// 首帧直建容器，不再 await 查类型小键/探测。
  static void rememberBookType(String bookId, String type) =>
      _rememberBookType(bookId, type);

  static void _rememberBookType(String bookId, String type) {
    if (type.isEmpty || type == 'aggregate') return;
    _bookTypeMemCache[bookId] = type;
    while (_bookTypeMemCache.length > 256) {
      _bookTypeMemCache.remove(_bookTypeMemCache.keys.first);
    }
  }

  /// 只预热已落盘的音/视频章节缓存进会话内存（batch143）：
  /// 宝藏页空闲时调用，点开直接命中；没有缓存绝不发
  /// 网络/扩展请求，不为预热打源站。
  Future<bool> prewarmCachedChapter(
    String bookId,
    String chapterId,
    String type,
  ) async {
    final key = '$bookId|$chapterId';
    if (type == 'audio') {
      final mem = _audioMemCache[key];
      if (mem != null && !mem.cacheExpired) return true;
      final cached = await _readChapterPayload(bookId, chapterId, 'audio:');
      if (cached == null) return false;
      try {
        final audio = AudioContent.fromCacheJson(jsonDecode(cached));
        if (audio == null || audio.cacheExpired) return false;
        _audioMemCache[key] = audio;
        return true;
      } catch (_) {
        return false;
      }
    }
    if (type == 'video') {
      final mem = _videoMemCache[key];
      if (mem != null && !mem.cacheExpired) return true;
      final cached = await _readChapterPayload(bookId, chapterId, 'video:');
      if (cached == null) return false;
      try {
        final video = VideoContent.fromCacheJson(jsonDecode(cached));
        if (video == null || video.cacheExpired) return false;
        _videoMemCache[key] = video;
        return true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  static const _videoPrewarmChannel = MethodChannel(
    'com.moli.reader/video_prewarm',
  );
  static bool _nativeVideoPrewarmed = false;
  static Future<void>? _nativeVideoPrewarmInFlight;

  /// 原生视频视图预创建（batch258）：详情页先建备用
  /// MediaPlayer 并加载 TextureView 类，首次进播放页
  /// 不再在首帧窗口付原生库/播放器构造。失败静默，
  /// 播放页照常现建。成功后才置位（batch260）：通道
  /// 未就绪那一瞬失败不锁死，后续进详情/播放页重试；
  /// 并发调用共享同一次在途请求。
  static Future<void> prewarmNativeVideoView() {
    if (_nativeVideoPrewarmed) return Future.value();
    final flying = _nativeVideoPrewarmInFlight;
    if (flying != null) return flying;
    late final Future<void> future;
    future = () async {
      try {
        await _videoPrewarmChannel.invokeMethod<void>('prewarm');
        _nativeVideoPrewarmed = true;
      } catch (_) {
        // 测试/非安卓无通道：不影响播放，下次再试。
      } finally {
        if (identical(_nativeVideoPrewarmInFlight, future)) {
          _nativeVideoPrewarmInFlight = null;
        }
      }
    }();
    _nativeVideoPrewarmInFlight = future;
    return future;
  }

  @visibleForTesting
  static bool get debugNativeVideoPrewarmed => _nativeVideoPrewarmed;

  @visibleForTesting
  static void debugResetNativeVideoPrewarm() {
    _nativeVideoPrewarmed = false;
    _nativeVideoPrewarmInFlight = null;
  }

  /// 预热定型代表性（batch260）：片花/预告/花絮等非正片
  /// 章探测出的类型不写定型，避免打开详情页就把聚合条目
  /// 定偏；正片章（进度章/首个可播章且非片花）才写。
  @visibleForTesting
  static bool isPreviewChapterForTyping(ExtensionChapter chapter) {
    bool flag(Object? v) => v == true || v == 1 || '$v'.toLowerCase() == 'true';
    if (flag(chapter.extra['isPreview']) ||
        flag(chapter.extra['preview']) ||
        flag(chapter.extra['isTrailer']) ||
        flag(chapter.extra['trailer'])) {
      return true;
    }
    final text = '${chapter.title} ${chapter.id}'.toLowerCase();
    return text.contains('片花') ||
        text.contains('预告') ||
        text.contains('花絮') ||
        text.contains('preview') ||
        text.contains('trailer') ||
        text.contains('#preview');
  }

  /// 详情页预热首章兼容入口（batch258 视频，batch268 泛化）。
  Future<bool> prewarmDetailVideo(
    InstalledExtension ext,
    ExtensionItem item,
    List<ExtensionChapter> chapters,
  ) => prewarmDetailChapter(ext, item, chapters);

  /// 四容器详情预热（batch268）：详情停留期后台 ensureLoaded
  /// 解析扩展，并按类型取进度章（无进度首个非卷章）内容进
  /// 会话内存——小说正文数据、漫画图片列表+首图字节、音频/
  /// 视频地址并 warmup 连接。聚合未定型顺带按内容定型（同
  /// resolveBookType 口径，片花/预告章不写定型 batch260）。
  /// 失败静默、不阻塞详情、不建预览记录、不落章节缓存，
  /// 存储规则不变。去重在途预热；[token] 取消后丢弃结果
  /// 不写缓存、不续发后续请求（已发出的宿主 fetch 无法真
  /// 中止，见 ExtensionPrewarmToken）。
  Future<bool> prewarmDetailChapter(
    InstalledExtension ext,
    ExtensionItem item,
    List<ExtensionChapter> chapters, {
    ExtensionPrewarmToken? token,
  }) {
    final bookId = shelfBookId(ext.config.id, item.id);
    final flying = _prewarmInFlight[bookId];
    if (flying != null && !(flying.token?.isCancelled ?? false)) {
      return flying.future;
    }
    late final Future<bool> future;
    future = _prewarmDetailChapterInner(ext, item, chapters, token)
        .whenComplete(() {
          if (identical(_prewarmInFlight[bookId]?.future, future)) {
            _prewarmInFlight.remove(bookId);
          }
        });
    _prewarmInFlight[bookId] = (future: future, token: token);
    return future;
  }

  Future<bool> _prewarmDetailChapterInner(
    InstalledExtension ext,
    ExtensionItem item,
    List<ExtensionChapter> chapters,
    ExtensionPrewarmToken? token,
  ) async {
    bool cancelled() => token?.isCancelled ?? false;
    try {
      final playable = chapters.where((c) => !c.isVolume).toList();
      if (playable.isEmpty || cancelled()) return false;
      // 后台解析扩展 JS（大脚本首次解析不压点进容器首帧）。
      await runtimeFor(ext).ensureLoaded();
      if (cancelled()) return false;
      final type = effectiveBookType(ext, item);
      final bookId = shelfBookId(ext.config.id, item.id);
      rememberBookType(bookId, type);
      var chapter = playable.first;
      try {
        final progress = await repository.getProgress(bookId);
        final idx = progress?.chapterIndex ?? -1;
        if (idx >= 0 && idx < chapters.length && !chapters[idx].isVolume) {
          chapter = chapters[idx];
        }
      } catch (_) {}
      if (cancelled()) return false;
      // 宝藏详情章节无 extra 时恢复完整章节（batch260）。
      if (chapter.extra.isEmpty) {
        try {
          final resolved = await _resolveChapter(bookId, chapter.id);
          if (resolved.chapter.extra.isNotEmpty) {
            chapter = resolved.chapter;
          }
        } catch (_) {}
      }
      if (cancelled()) return false;
      final key = '$bookId|${chapter.id}';
      switch (type) {
        case 'book':
          if (_bookContentMemCache.containsKey(key)) return true;
          final data = await getContentData(ext, chapter, item);
          if (cancelled()) return false;
          _cacheBookContent(key, data);
          return true;
        case 'comic':
          return await _prewarmComic(ext, item, chapter, key, cancelled);
        case 'audio':
          final mem = _audioMemCache[key];
          if (mem != null && !mem.cacheExpired) return true;
          final audio = await getAudioContent(ext, chapter, item);
          if (cancelled()) return false;
          _cacheAudio(key, audio);
          final url = audio.url;
          if (url != null && url.startsWith('http')) {
            unawaited(ExtensionHttp.warmup(url, audio.headers));
          }
          return true;
        case 'video':
          return await _prewarmVideo(ext, item, chapter, key, cancelled);
        case 'aggregate':
          final value = await runtimeFor(ext)
              .call('getContent', [chapter.toJson(), jsItemJson(item), null]);
          if (cancelled()) return false;
          final detected = classifyExtensionContent(value);
          if (detected == null) return false;
          if (!isPreviewChapterForTyping(chapter)) {
            await repository.setSetting(typeKey(bookId), detected);
            rememberBookType(bookId, detected);
          }
          if (cancelled()) return false;
          return await _cachePrewarmedValue(
            ext,
            item,
            chapter,
            key,
            detected,
            value,
            cancelled,
          );
        default:
          return false;
      }
    } catch (_) {
      return false;
    }
  }

  void _cacheBookContent(String key, ExtensionContentData data) {
    _bookContentMemCache[key] = data;
    while (_bookContentMemCache.length > 16) {
      _bookContentMemCache.remove(_bookContentMemCache.keys.first);
    }
  }

  void _cacheAudio(String key, AudioContent audio) {
    _audioMemCache[key] = audio;
    while (_audioMemCache.length > 64) {
      _audioMemCache.remove(_audioMemCache.keys.first);
    }
  }

  void _cacheVideo(String key, VideoContent video) {
    _videoMemCache[key] = video;
    while (_videoMemCache.length > 64) {
      _videoMemCache.remove(_videoMemCache.keys.first);
    }
  }

  void _cacheComicImages(String key, List<ComicImage> images) {
    _comicMemCache[key] = images;
    while (_comicMemCache.length > 16) {
      _comicMemCache.remove(_comicMemCache.keys.first);
    }
  }

  void _cacheComicImageBytes(String url, Uint8List bytes) {
    if (bytes.isEmpty) return;
    _comicImageBytesMemCache[url] = bytes;
    // 首图字节会话缓存封顶：条数与总量双限，不挤占图片缓存。
    var total = _comicImageBytesMemCache.values.fold<int>(
      0,
      (sum, b) => sum + b.length,
    );
    while (_comicImageBytesMemCache.length > 8 || total > 32 * 1024 * 1024) {
      final first = _comicImageBytesMemCache.keys.first;
      total -= _comicImageBytesMemCache[first]!.length;
      _comicImageBytesMemCache.remove(first);
    }
  }

  Future<bool> _prewarmComic(
    InstalledExtension ext,
    ExtensionItem item,
    ExtensionChapter chapter,
    String key,
    bool Function() cancelled,
  ) async {
    var images = _comicMemCache[key];
    if (images == null) {
      images = await getComicImages(ext, chapter, item);
      if (cancelled()) return false;
      _cacheComicImages(key, images);
    }
    if (images.isEmpty) return false;
    final first = images.first;
    if (!_comicImageBytesMemCache.containsKey(first.url)) {
      // 首图字节只进会话内存（不走 fetchComicImageByBook 落盘）。
      final bytes = await fetchComicImageBytes(ext, first);
      if (cancelled()) return false;
      _cacheComicImageBytes(first.url, bytes);
    }
    return true;
  }

  Future<bool> _prewarmVideo(
    InstalledExtension ext,
    ExtensionItem item,
    ExtensionChapter chapter,
    String key,
    bool Function() cancelled,
  ) async {
    unawaited(prewarmNativeVideoView());
    final mem = _videoMemCache[key];
    if (mem != null && !mem.cacheExpired) return true;
    final flying = _videoInFlight[key];
    if (flying != null &&
        DateTime.now().difference(flying.startedAt) <= inFlightStaleAfter) {
      try {
        await flying.future;
        return !cancelled();
      } catch (_) {
        return false;
      }
    }
    final future = getVideoContent(ext, chapter, item);
    _videoInFlight[key] = (future: future, startedAt: DateTime.now());
    try {
      final video = await future;
      if (identical(_videoInFlight[key]?.future, future)) {
        _videoInFlight.remove(key);
      }
      if (cancelled()) return false;
      _cacheVideo(key, video);
      final url = video.url;
      if (url != null && url.startsWith('http')) {
        unawaited(ExtensionHttp.warmup(url, video.headers));
      }
      return true;
    } catch (_) {
      if (identical(_videoInFlight[key]?.future, future)) {
        _videoInFlight.remove(key);
      }
      return false;
    }
  }

  /// 聚合预热已取到的原始返回按定型类型解析进会话缓存，
  /// 不再二次调 getContent。
  Future<bool> _cachePrewarmedValue(
    InstalledExtension ext,
    ExtensionItem item,
    ExtensionChapter chapter,
    String key,
    String detected,
    Object? value,
    bool Function() cancelled,
  ) async {
    final baseText = _baseUrlOf(ext);
    final base = baseText == null ? null : Uri.tryParse(baseText);
    switch (detected) {
      case 'book':
        _cacheBookContent(key, _parseContentData(ext, value));
        return true;
      case 'comic':
        final images = parseComicImages(value, base: base);
        if (images == null || images.isEmpty) return false;
        _cacheComicImages(key, images);
        final first = images.first;
        if (!_comicImageBytesMemCache.containsKey(first.url)) {
          final bytes = await fetchComicImageBytes(ext, first);
          if (cancelled()) return false;
          _cacheComicImageBytes(first.url, bytes);
        }
        return true;
      case 'audio':
        final audio = parseAudioContent(value, base: base);
        if (audio == null) return false;
        _cacheAudio(key, audio);
        final url = audio.url;
        if (url != null && url.startsWith('http')) {
          unawaited(ExtensionHttp.warmup(url, audio.headers));
        }
        return true;
      case 'video':
        unawaited(prewarmNativeVideoView());
        final video = parseVideoContent(value, base: base);
        if (video == null) return false;
        _cacheVideo(key, video);
        final url = video.url;
        if (url != null && url.startsWith('http')) {
          unawaited(ExtensionHttp.warmup(url, video.headers));
        }
        return true;
      default:
        return false;
    }
  }

  static String _storageKey(String id) => 'ext_storage:$id';
  static String bookMetaKey(String bookId) => 'ext_book:$bookId';

  /// 小标记键：书架成员资格（'1'/'0'）与书籍 item JSON。ext_book
  /// 元数据含全部章节（数百 KB），listShelf/isOnShelf/详情只读
  /// 小键，避免打开/返回时整包 jsonDecode 掉帧。
  static String shelfMarkerKey(String bookId) => 'ext_shelf:$bookId';
  static String itemKey(String bookId) => 'ext_item:$bookId';

  /// 目录指纹小键：打开阅读器时比对指纹判断目录未变，避免查
  /// 数千章节行（Drift 行映射本身就是掉帧量级）。
  static String tocKey(String bookId) => 'ext_toc:$bookId';

  /// 扩展类型小键（book/comic/audio）：打开时决定进哪个容器，
  /// 详情骨架全类型统一、只是容器不同。
  static String typeKey(String bookId) => 'ext_type:$bookId';

  static String tocFingerprint(List<ExtensionChapter> chapters) {
    var hash = 0x811c9dc5;
    void mix(String s) {
      for (final unit in s.codeUnits) {
        hash ^= unit;
        hash = (hash * 0x01000193) & 0xffffffff;
      }
      hash ^= 0x2f;
      hash = (hash * 0x01000193) & 0xffffffff;
    }

    for (final c in chapters) {
      mix(c.id);
      mix(c.title);
      mix(c.isVolume ? 'v' : 'c');
      mix(c.tocSubtitle ?? '');
      mix('${c.wordCount ?? 0}');
    }
    return '${chapters.length}:${hash.toRadixString(16)}';
  }

  /// 运行时注册表按 repository 共享（batch124）：ExtensionStore
  /// 在阅读器/按钮抽屉/详情入口等多处被新建，若每份 store
  /// 各自缓存 runtime，单 worker isolate 下同扩展新实例加载
  /// 会拆掉旧实例在途调用（详情补全失败「扩展运行时已被新
  /// 实例替换」）。同 repository 全部 store 共用一份注册表，
  /// 一个扩展只有一个 runtime；Expando 弱键不阻止 repository
  /// 回收，测试多 repository 互不污染。
  static final _sharedRuntimes = Expando<Map<String, ExtensionRuntime>>(
    'extensionRuntimes',
  );

  Map<String, ExtensionRuntime> get _runtimes =>
      _sharedRuntimes[repository] ??= {};

  /// ext_book 元数据内存缓存（fetchChapterText 每章打开都解码
  /// 数百 KB 是阅读器打开掉帧之一）；upsert/remove 时失效。
  final Map<String, Map<String, dynamic>> _metaCache = {};
  ExtensionUiHandler? uiHandler;
  void Function(ExtensionLogEntry)? onLog;

  /// 扩展列表缓存与变更广播按 repository 共享（batch128）：
  /// store 在多处新建，导入更新常走另一份 store；缓存若按
  /// 实例隔离，长驻 store 与已打开页面在更新后仍拿旧脚本，
  /// 旧运行时已被导入 dispose 拆掉 session，首次点详情/
  /// 目录/正文就失败或跑旧版，第二次才被新实例顶上。
  /// 共享后任一 store 落库，全部 store 立即看到新列表，
  /// 广播也只发一份。Expando 弱键同 _sharedRuntimes。
  static final _sharedListState = Expando<_SharedExtensionList>(
    'extensionListState',
  );

  _SharedExtensionList get _listState =>
      _sharedListState[repository] ??= _SharedExtensionList();

  /// 扩展列表变更广播：导入/覆盖/启停/删除/排序/改脚本落库后
  /// 立即 +1。扩展页常驻底栏不重建，靠它在导入成功当刻刷新
  /// 列表（不等从导入页返回、不用重启），从「我的」页 + 或
  /// 第三方打开导入也一样。
  ValueNotifier<int> get listRevision => _listState.revision;

  /// 目录后台刷新成功广播（batch140）。
  ValueNotifier<ExtensionTocUpdate?> get tocUpdates => _listState.tocUpdates;

  /// 同一本书两次目录后台刷新之间的冷却：进详情又马上进
  /// 阅读器只发一次；刚手动刷新/刚从扩展详情拉过目录
  /// （_upsertBook 落盘即记）也不重复打源站。进程内记忆，
  /// 重启后首次进入照常刷新。
  static const tocRefreshCooldown = Duration(seconds: 60);

  /// 记一次目录已刷新（手动刷新、扩展详情拉目录落盘等
  /// 路径经 _upsertBook 自动记；此处供显式调用）。
  void markTocRefreshed(String bookId) {
    _listState.tocRefreshLastAttempt[bookId] = DateTime.now();
  }

  /// 测试注入：清目录刷新冷却/在飞状态（模拟重启后首次进入）。
  @visibleForTesting
  void debugClearTocRefreshState() {
    _listState.tocRefreshInFlight.clear();
    _listState.tocRefreshLastAttempt.clear();
  }

  /// 后台自动刷新一本扩展书的详情与目录（batch140）：宝藏
  /// 详情与直接进容器时触发，缓存目录先行显示、打开不
  /// 等待；拉到新目录后落库并广播 [tocUpdates]，已打开的
  /// 详情/容器原位换上。失败/目录为空/扩展已卸载一律保留
  /// 旧目录、不抛错、不打扰阅读，只记扩展日志。同书并发
  /// 只发一次，冷却期内不重复发。返回是否真的刷新落库。
  Future<bool> refreshBookTocInBackground(String bookId, {bool force = false}) {
    final inFlight = _listState.tocRefreshInFlight[bookId];
    if (inFlight != null) return inFlight;
    if (!force) {
      final last = _listState.tocRefreshLastAttempt[bookId];
      if (last != null &&
          DateTime.now().difference(last) < tocRefreshCooldown) {
        return Future.value(false);
      }
    }
    _listState.tocRefreshLastAttempt[bookId] = DateTime.now();
    final future = _refreshBookToc(bookId);
    _listState.tocRefreshInFlight[bookId] = future;
    future.whenComplete(() {
      if (identical(_listState.tocRefreshInFlight[bookId], future)) {
        _listState.tocRefreshInFlight.remove(bookId);
      }
    }).ignore();
    return future;
  }

  Future<bool> _refreshBookToc(String bookId) async {
    String? extensionId;
    try {
      final book = await repository.getBook(bookId);
      if (book == null || book.format != 'extension') return false;
      final installed = await list();
      // bookId = ext:<extensionId>:<itemId>，按已装扩展前缀
      // 匹配（取最长 id，防 id 互为前缀串话）。
      InstalledExtension? ext;
      for (final e in installed) {
        if (bookId.startsWith('ext:${e.config.id}:') &&
            (ext == null || e.config.id.length > ext.config.id.length)) {
          ext = e;
        }
      }
      if (ext == null) return false;
      extensionId = ext.config.id;
      var item = await _storedItem(bookId);
      item ??= ExtensionItem(
        id: bookId.substring('ext:${ext.config.id}:'.length),
        title: book.title,
        author: book.author,
      );
      // 详情补全失败不挡目录：拿旧 item 照样拉目录。
      var detail = item;
      try {
        detail = await getDetail(ext, item);
      } catch (e) {
        _log(ext.config.id, '目录后台刷新：详情补全失败，用旧信息拉目录：$e');
      }
      final chapters = await getChaptersLazy(ext, detail);
      if (chapters.isEmpty) {
        _log(ext.config.id, '目录后台刷新：《${book.title}》目录为空，保留旧目录');
        return false;
      }
      // 刷新期间书被移除：不复活已删记录。
      final still = await repository.getBook(bookId);
      if (still == null || still.format != 'extension') return false;
      // ensurePreviewBook 保持原入架状态；进度/书签/划线/
      // 已缓存正文按 locator 对齐保留（_upsertBook 既有逻辑）。
      await ensurePreviewBook(ext, detail, chapters);
      _listState.tocUpdates.value = ExtensionTocUpdate(
        bookId: bookId,
        chapterCount: chapters.length,
        serial: ++_listState.tocUpdateSerial,
      );
      return true;
    } catch (e) {
      _log(extensionId ?? 'extension-store', '目录后台刷新失败，保留旧目录：$e');
      return false;
    }
  }

  /// 读已落盘的扩展条目：小 item 键优先，旧数据回退大 meta。
  Future<ExtensionItem?> _storedItem(String bookId) async {
    try {
      final rawItem = await repository.getSetting(itemKey(bookId));
      if (rawItem != null && rawItem.isNotEmpty) {
        final item = ExtensionItem.tryFromJson(jsonDecode(rawItem));
        if (item != null) return item;
      }
      final raw = await repository.getSetting(bookMetaKey(bookId));
      if (raw != null && raw.isNotEmpty) {
        final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
        return ExtensionItem.tryFromJson(meta['item']);
      }
    } catch (_) {}
    return null;
  }

  /// 会话内目录能否原位换成刷新后的目录（batch140）：新
  /// 目录是旧目录的延伸（旧行 locator/卷章类型逐行不变、
  /// 只在尾部追加新章，标题可更新）时，各容器下标全部
  /// 不变，可直接替换不打断阅读/播放；目录重构（删章/
  /// 换序/换 locator）不在会话内硬换，下次进入用新目录，
  /// 当前进度不受影响。
  static bool tocExtendsSession(
    List<ChapterMeta> session,
    List<ChapterMeta> fresh,
  ) {
    if (session.isEmpty || fresh.length < session.length) return false;
    for (var i = 0; i < session.length; i++) {
      if (session[i].locator != fresh[i].locator ||
          session[i].kind != fresh[i].kind) {
        return false;
      }
    }
    return true;
  }

  /// 已解析扩展列表缓存：extensions_v1 含全部脚本（可达 MB
  /// 级），旧逻辑每拉一页漫画图都整包 jsonDecode 一次在
  /// 主线程，是滚动出图卡顿大头。_saveList 同步更新缓存。
  List<InstalledExtension>? get _listCache => _listState.cache;
  set _listCache(List<InstalledExtension>? value) => _listState.cache = value;

  Future<List<InstalledExtension>> list() async {
    final cached = _listCache;
    if (cached != null) return List.of(cached);
    final generation = _listState.cacheGeneration;
    final raw = await repository.getSetting(_listKey);
    // 查库期间已有导入落库并更新缓存：旧查询结果作废，
    // 直接用新缓存，不把刚导入的扩展覆盖没（batch164）。
    if (_listState.cacheGeneration != generation && _listCache != null) {
      return List.of(_listCache!);
    }
    if (raw == null || raw.isEmpty) {
      _listCache = const [];
      return const [];
    }
    try {
      final decoded = jsonDecode(raw) as List;
      final items = [
        for (final e in decoded)
          if (e is Map) InstalledExtension.fromJson(e.cast<String, dynamic>()),
      ];
      if (_listState.cacheGeneration != generation && _listCache != null) {
        return List.of(_listCache!);
      }
      _listCache = items;
      return List.of(items);
    } catch (_) {
      return const [];
    }
  }

  Future<void> _saveList(List<InstalledExtension> items) async {
    await repository.setSetting(
      _listKey,
      jsonEncode([for (final e in items) e.toJson()]),
    );
    _listCache = List.of(items);
    _listState.cacheGeneration++;
    listRevision.value++;
  }

  /// 导入/编辑保存串行执行（batch164）：同 repository 全部
  /// store 共用一条队列，后来的等先完成再拿最新列表落库。
  Future<T> _serializedMutation<T>(Future<T> Function() action) {
    final result = _listState.mutationQueue.then((_) => action());
    _listState.mutationQueue = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  /// 落库后清理旧运行时：只拆脚本已变的旧运行时；同脚本
  /// 重导保留现运行时（首次打开不重载）；广播后页面新建的
  /// 新脚本运行时不误拆。清理失败只记日志，绝不把已落库
  /// 的导入报成失败（batch164 假失败根因之一）。
  void _disposeStaleRuntime(String id, String script) {
    final runtime = _runtimes[id];
    if (runtime == null || runtime.extension.script == script) return;
    _runtimes.remove(id);
    try {
      runtime.dispose();
    } catch (e) {
      _log(id, '导入后释放旧运行时失败（扩展已导入）：$e');
    }
  }

  /// 落库后清旧章节缓存：失败只记日志不报导入失败——扩展
  /// 已经装好，清缓存失败最多旧正文形态多留一轮，刷新可解；
  /// 报失败会让用户以为没装上、反复重导（batch164）。
  Future<void> _clearChapterCacheAfterInstall(String id) async {
    try {
      await repository.clearExtensionChapterCacheForExtension(id);
    } catch (e) {
      _log(id, '导入后清旧章节缓存失败（扩展已导入）：$e');
    }
  }

  /// 导入脚本：沙盒校验 config 与函数表，同 id 视为覆盖更新，
  /// 在扩展列表保持原位置不换位，启停状态与安装时间保留。
  Future<InstalledExtension> importScript(String script) async =>
      (await importScriptAll(script)).first;

  /// 导入并返回全部装好的扩展：合集链接/文件含多个时逐个
  /// 返回，导入页据此逐条显示（batch165：此前只回第一个，
  /// 界面显示「成功 1/1」像只导入了一个）。
  Future<List<InstalledExtension>> importScriptAll(String script) =>
      _serializedMutation(() => _importScriptAllLocked(script));

  Future<List<InstalledExtension>> _importScriptAllLocked(String script) async {
    if (script.trim().isEmpty) {
      throw const FormatException('扩展脚本为空');
    }
    // 导出合集（batch155）：拆开逐个导入；新导入排最前，
    // 逆序导入保住合集内原顺序。单个脚本仍受下方 2MB 上限。
    final bundle = decodeExtensionBundle(script);
    if (bundle != null) {
      final installedByIndex = List<InstalledExtension?>.filled(
        bundle.length,
        null,
      );
      for (var i = bundle.length - 1; i >= 0; i--) {
        final installed = await _importScriptAllLocked(bundle[i]);
        installedByIndex[i] = installed.first;
      }
      return [for (final e in installedByIndex) e!];
    }
    if (script.length > 2 * 1024 * 1024) {
      throw const FormatException('扩展脚本超过 2MB 上限');
    }
    _rejectLegadoAggregateJson(script);
    var config = await ExtensionRuntime.extractConfig(script);
    if (!const {
      'book',
      'comic',
      'audio',
      'video',
      'aggregate',
    }.contains(config.type)) {
      throw FormatException(
        '扩展 ${config.name} 是 ${config.type} 类型，当前只支持 book/comic/audio/video/aggregate 类型',
      );
    }
    final contractIssue = ExtensionEcosystem.contractIssue(config);
    if (contractIssue != null) throw FormatException(contractIssue);
    final items = await list();
    // 自动生成 id 与已装的另一扩展撞车（同 id 不同名）时加后缀，
    // 不覆盖对方；同名同 id 视为同一扩展更新。
    if (config.idGenerated) {
      final taken = {for (final e in items) e.config.id: e.config.name};
      var candidate = config.id;
      var n = 2;
      while (taken.containsKey(candidate) && taken[candidate] != config.name) {
        candidate = '${config.id}-${n++}';
      }
      if (candidate != config.id) config = config.withId(candidate);
    }
    final oldIndex = items.indexWhere((e) => e.config.id == config.id);
    final old = oldIndex < 0 ? null : items[oldIndex];
    final installed = InstalledExtension(
      config: config,
      script: script,
      enabled: old?.enabled ?? true,
      installedAt: old?.installedAt ?? DateTime.now().millisecondsSinceEpoch,
    );
    // 新导入扩展排最前（刚导入的文件在前面）；覆盖更新保位。
    final next = oldIndex < 0
        ? [installed, ...items]
        : [
            for (var i = 0; i < items.length; i++)
              i == oldIndex ? installed : items[i],
          ];
    await _saveList(next);
    // 已落库即导入成功：后续清理失败只记日志不假报失败，
    // 同脚本重导保留现运行时（batch164）。
    _disposeStaleRuntime(config.id, script);
    if (old != null && old.script != script) {
      // 覆盖更新：旧章节缓存是旧版扩展的正文形态，清掉重拉
      // （进度/书签/划线保留），新版图片/样式立即生效。
      await _clearChapterCacheAfterInstall(config.id);
    }
    return [installed];
  }

  /// 与扩展请求一致的 GET 通道：原生 OkHttp 优先（TLS 指纹）、
  /// 走系统代理，通道不可用回退 Dart，避免代理模式/WAF 下拉取失败。
  /// 扩展导入与封面下载共用。
  Future<ExtensionHttpResponse> _fetchBytes(
    Uri uri, {
    required int timeoutMs,
    Map<String, String> headers = const {},
  }) async {
    await SystemProxy.ensureFresh();
    final proxy = proxyFromDirective(SystemProxy.routeFor(uri).directive);
    final request = ExtensionHttpRequest(
      method: 'GET',
      url: uri,
      headers: {'User-Agent': ExtensionRuntime.defaultUserAgent, ...headers},
      timeoutMs: timeoutMs,
      proxyHost: proxy?.host,
      proxyPort: proxy?.port,
      proxyType: proxy == null ? null : 'http',
    );
    try {
      return await ExtensionHttp.requestViaNative(request);
    } on ExtensionHttpUnavailable {
      return ExtensionHttp.requestViaDart(
        request,
        defaultUserAgent: ExtensionRuntime.defaultUserAgent,
      );
    }
  }

  Future<InstalledExtension> importFromUrl(String url) async =>
      (await importFromUrlAll(url)).first;

  /// 拉取链接的扩展脚本原文（不导入）：导入页先拉取再出
  /// 勾选框，单个/合集一致（batch228）。
  Future<String> fetchExtensionScript(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw FormatException('链接不是 http/https 地址：$url');
    }
    final response = await _fetchBytes(uri, timeoutMs: 60000);
    if (response.status != 200) {
      throw FormatException('下载扩展失败：HTTP ${response.status}（$url）');
    }
    return utf8.decode(response.bodyBytes);
  }

  /// 从链接导入并返回全部（合集链接含多个扩展时逐个返回）。
  Future<List<InstalledExtension>> importFromUrlAll(String url) async =>
      importScriptAll(await fetchExtensionScript(url));

  /// 扩展更新（batch174）：按 config.updateUrl 拉新版脚本，
  /// 核对 id 一致、版本变化后覆盖导入（保位、清章节缓存，
  /// 同 importScript）。未声明更新地址/已是最新版不导入，
  /// 返回说明文字；拉取或校验失败抛错由界面显示真实原因。
  Future<({bool updated, String message})> updateExtension(
    InstalledExtension ext,
  ) async {
    final preview = await previewUpdate(ext);
    if (preview == null) {
      return (
        updated: false,
        message: '「${ext.config.name}」未声明更新地址（config.updateUrl）',
      );
    }
    if (!preview.hasChange) {
      return (
        updated: false,
        message:
            '「${ext.config.name}」已是最新版 ${preview.newConfig.versionDisplay}',
      );
    }
    await applyUpdatePreview(preview);
    return (
      updated: true,
      message:
          '「${ext.config.name}」已更新 ${ext.config.versionDisplay} → ${preview.newConfig.versionDisplay}',
    );
  }

  /// 更新预览（batch255）：只拉取核对不应用，界面确认后再
  /// [applyUpdatePreview]；未声明 updateUrl 返回 null。
  Future<ExtensionUpdatePreview?> previewUpdate(InstalledExtension ext) async {
    final url = ext.config.updateUrl;
    if (url == null) return null;
    final script = await fetchExtensionScript(url);
    final config = await ExtensionRuntime.extractConfig(script);
    if (config.id != ext.config.id) {
      throw FormatException(
        '更新脚本 id（${config.id}）与已装扩展（${ext.config.id}）不一致，已取消',
      );
    }
    final issue = ExtensionEcosystem.contractIssue(config);
    if (issue != null) throw FormatException(issue);
    return ExtensionUpdatePreview(
      installed: ext,
      newConfig: config,
      newScript: script,
      sameScript: script == ext.script,
    );
  }

  /// 应用更新预览（batch271：回滚功能已删，直接覆盖导入）。
  Future<void> applyUpdatePreview(ExtensionUpdatePreview preview) =>
      importScript(preview.newScript);

  /// 多行链接拆分：每行一个链接，空行忽略。
  static List<String> parseImportLinks(String text) => [
    for (final line in text.split(RegExp(r'\r?\n')))
      if (line.trim().isNotEmpty) line.trim(),
  ];

  /// 粘贴内容是否全是链接（每行一个 http/https）：是则按链接
  /// 逐个导入，否则按扩展代码导入。
  static bool isLinkList(String text) {
    final lines = parseImportLinks(text);
    return lines.isNotEmpty &&
        lines.every((l) => l.startsWith('http://') || l.startsWith('https://'));
  }

  /// 依次导入多个链接：一个失败不阻断后面的，逐个返回
  /// 成功扩展或失败原因供报告；同 id 覆盖保位（见 importScript）。
  Future<
    List<
      ({
        String url,
        InstalledExtension? extension,
        List<InstalledExtension> extensions,
        Object? error,
      })
    >
  >
  importFromUrls(
    List<String> urls, {
    Future<List<InstalledExtension>> Function(String url)? importer,
    void Function(
      int index,
      ({
        String url,
        InstalledExtension? extension,
        List<InstalledExtension> extensions,
        Object? error,
      })
      result,
    )?
    onResult,
  }) async {
    final results =
        <
          ({
            String url,
            InstalledExtension? extension,
            List<InstalledExtension> extensions,
            Object? error,
          })
        >[];
    for (var i = 0; i < urls.length; i++) {
      final url = urls[i];
      ({
        String url,
        InstalledExtension? extension,
        List<InstalledExtension> extensions,
        Object? error,
      })
      result;
      try {
        final exts = await (importer ?? importFromUrlAll)(url);
        result = (
          url: url,
          extension: exts.isEmpty ? null : exts.first,
          extensions: exts,
          error: null,
        );
      } catch (e) {
        result = (url: url, extension: null, extensions: const [], error: e);
      }
      results.add(result);
      onResult?.call(i, result);
    }
    return results;
  }

  Future<void> setEnabled(String id, bool enabled) =>
      setEnabledMany({id}, enabled);

  /// 批量启停（扩展页多选）：一次落库，停用的运行时立即释放。
  Future<void> setEnabledMany(Set<String> ids, bool enabled) async {
    if (ids.isEmpty) return;
    final items = await list();
    await _saveList([
      for (final e in items)
        ids.contains(e.config.id) ? e.copyWith(enabled: enabled) : e,
    ]);
    if (!enabled) {
      for (final id in ids) {
        _runtimes.remove(id)?.dispose();
      }
    }
  }

  Future<void> remove(String id) => removeMany({id});

  /// 批量删除（扩展页多选）：一次落库并清各自 storage。
  Future<void> removeMany(Set<String> ids) async {
    if (ids.isEmpty) return;
    final items = await list();
    await _saveList([
      for (final e in items)
        if (!ids.contains(e.config.id)) e,
    ]);
    for (final id in ids) {
      _runtimes.remove(id)?.dispose();
      await repository.deleteSetting(_storageKey(id));
    }
    // 分组成员关系同步清理，不留指向已删扩展的记录。
    final members = await extensionGroupIds();
    if (members.keys.any(ids.contains)) {
      await _saveGroupMembers({
        for (final entry in members.entries)
          if (!ids.contains(entry.key)) entry.key: entry.value,
      });
    }
  }

  /// 登录面板输入持久化键（batch235 与登录抽屉共用一处定义，
  /// 初始化时按此键清，不靠两边各写一份字符串）。
  static String loginValuesKey(String id) => 'extension_login_values_v1:$id';

  /// 初始化单个扩展/扩展+（batch235，替代旧「清除 Cookie」）：
  /// 清该扩展自己的全部运行状态——ext_storage 全量（Cookie
  /// jar、localStorage、moli 存储）、登录输入、筛选值、聚合
  /// 子源选择、校验状态——并 dispose 运行时重置 JS 内存态，
  /// 下次打开像刚导入一样从空状态跑。不删扩展本体/脚本/
  /// 启停/分组/宝藏/进度，其它扩展一律不动。
  ///
  /// WebView 全局 Cookie/localStorage（内置浏览器与扩展+
  /// 网页共用一份、无按扩展隔离）不在此清：清了会误伤其它
  /// 扩展与浏览器的登录态，界面提示如实说明。
  Future<void> initializeExtension(String id) async {
    // 先摘注册表再关停：关停期间新调用新建运行时，不会
    // 拿到正在拆的旧实例；旧实例写回已封（shutdownForReset
    // 等排队/在途落盘跑完），删库后不会被旧状态复活。
    final runtime = _runtimes.remove(id);
    if (runtime != null) await runtime.shutdownForReset();
    await repository.deleteSetting(_storageKey(id));
    await repository.deleteSetting(loginValuesKey(id));
    await repository.deleteSetting(sourceKey(id));
    await _deleteFilterValues(id);
    await _deleteValidationResult(id);
    // 校验徽标等靠 listRevision 刷新的页面同步去掉旧标记。
    listRevision.value++;
  }

  /// 清该扩展全部筛选值：键为 `ext_filters:<id>:<categoryId>`，
  /// categoryId 集合未知，按前缀列键逐个删。id 可含冒号，
  /// 另一扩展 id 以「本 id:」开头时其键同前缀——按已装扩展
  /// 最长 id 归属判定，只删归属本扩展的键，不误伤它。
  Future<void> _deleteFilterValues(String id) async {
    final prefix = 'ext_filters:$id:';
    final keys = await repository.settingKeysByPrefix(prefix);
    if (keys.isEmpty) return;
    final installedIds = [for (final e in await list()) e.config.id];
    for (final key in keys) {
      final rest = key.substring('ext_filters:'.length);
      String? owner;
      for (final candidate in installedIds) {
        if (rest.startsWith('$candidate:') &&
            (owner == null || candidate.length > owner.length)) {
          owner = candidate;
        }
      }
      // owner 为空是已删扩展的孤儿键（前缀已锁定本 id 开头），
      // 一并清掉不留残状态。
      if (owner == null || owner == id) {
        await repository.deleteSetting(key);
      }
    }
  }

  /// 清该扩展的校验状态：校验表是全扩展共用一个键的 JSON，
  /// 只摘本 id 一条，其它扩展的红绿标记原样保留；表空了
  /// 整键删除。
  Future<void> _deleteValidationResult(String id) async {
    final raw = await repository.getSetting(validationSettingKey);
    if (raw == null || raw.isEmpty) return;
    Map<String, dynamic> map;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      map = decoded.cast<String, dynamic>();
    } catch (_) {
      return;
    }
    if (map.remove(id) == null) return;
    if (map.isEmpty) {
      await repository.deleteSetting(validationSettingKey);
    } else {
      await repository.setSetting(validationSettingKey, jsonEncode(map));
    }
  }

  /// 拖动排序持久化：按 orderedIds 重排，未提及的扩展保持原相对
  /// 顺序跟在后面（防列表已变化时丢扩展）。
  Future<void> reorder(List<String> orderedIds) async {
    final items = await list();
    final byId = {for (final e in items) e.config.id: e};
    final next = <InstalledExtension>[
      for (final id in orderedIds)
        if (byId.remove(id) case final e?) e,
      ...byId.values,
    ];
    await _saveList(next);
  }

  // -------------------------------------------------------------------
  // 扩展分组（batch134）：与「我的分组」同口径。分组与成员关系
  // 持久化在 app_settings，缓存按 repository 共享（同扩展列表），
  // 变更后 listRevision 广播，扩展页/管理页/分组页同步刷新。
  // -------------------------------------------------------------------

  static List<ExtensionGroup> _decodeGroups(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final seen = <String>{};
      return [
        for (final entry in decoded)
          if (entry is Map &&
              entry['id'] is String &&
              entry['name'] is String &&
              (entry['id'] as String).isNotEmpty &&
              (entry['name'] as String).trim().isNotEmpty &&
              seen.add(entry['id'] as String))
            ExtensionGroup(
              id: entry['id'] as String,
              name: (entry['name'] as String).trim(),
            ),
      ];
    } catch (_) {
      return const [];
    }
  }

  static Map<String, String> _decodeGroupMembers(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } catch (_) {
      return const {};
    }
  }

  Future<List<ExtensionGroup>> groups({bool plus = false}) async {
    final cached = _listState.groupsCache[plus];
    if (cached != null) return List.of(cached);
    final items = _decodeGroups(await repository.getSetting(_groupsKey(plus)));
    _listState.groupsCache[plus] = items;
    return List.of(items);
  }

  /// 扩展 id → 分组 id；不在表里的扩展未分组。
  Future<Map<String, String>> extensionGroupIds({bool plus = false}) async {
    final cached = _listState.groupMembersCache[plus];
    if (cached != null) return Map.of(cached);
    final members = _decodeGroupMembers(
      await repository.getSetting(_groupMembersKey(plus)),
    );
    _listState.groupMembersCache[plus] = members;
    return Map.of(members);
  }

  Future<void> _saveGroups(
    List<ExtensionGroup> items, {
    bool plus = false,
  }) async {
    await repository.setSetting(
      _groupsKey(plus),
      jsonEncode([for (final e in items) e.toJson()]),
    );
    _listState.groupsCache[plus] = List.of(items);
    listRevision.value++;
  }

  Future<void> _saveGroupMembers(
    Map<String, String> members, {
    bool plus = false,
  }) async {
    await repository.setSetting(_groupMembersKey(plus), jsonEncode(members));
    _listState.groupMembersCache[plus] = Map.of(members);
    listRevision.value++;
  }

  /// 新建分组；空名/重名返回 null（调用方明确提示，不静默失败）。
  /// 新分组追加到末尾，拖动排序。
  Future<ExtensionGroup?> createGroup(String name, {bool plus = false}) async {
    final trimmed = name.trim();
    final items = await groups(plus: plus);
    if (trimmed.isEmpty ||
        items.any((e) => e.name.toLowerCase() == trimmed.toLowerCase())) {
      return null;
    }
    final group = ExtensionGroup(
      id: 'eg${DateTime.now().microsecondsSinceEpoch}',
      name: trimmed,
    );
    await _saveGroups([...items, group], plus: plus);
    // New groups append behind everything already in the row.
    final row = await groupRow(plus: plus);
    await _saveGroupRow(row.$1, row.$2, plus: plus);
    return group;
  }

  /// 删除自建分组（batch136）。组内扩展不删除，只移出分组。
  /// 固定分类不是自建分组、删不掉（id 不存在返回 false）。
  /// 分组行顺序/隐藏一并清理；删掉最后一个可见项时把剩下的
  /// 第一项重新显示，分组行不会消失。
  Future<bool> deleteGroup(String groupId, {bool plus = false}) async {
    final items = await groups(plus: plus);
    if (!items.any((e) => e.id == groupId)) return false;
    final key = customGroupKey(groupId);
    final members = await extensionGroupIds(plus: plus);
    final row = await groupRow(plus: plus);
    final order = [
      for (final k in row.$1)
        if (k != key) k,
    ];
    final hidden = {...row.$2}..remove(key);
    if (order.every(hidden.contains)) hidden.remove(order.first);
    await _saveGroupMembers({
      for (final entry in members.entries)
        if (entry.value != groupId) entry.key: entry.value,
    }, plus: plus);
    await _saveGroups([
      for (final g in items)
        if (g.id != groupId) g,
    ], plus: plus);
    await _saveGroupRow(order, hidden, plus: plus);
    return true;
  }

  /// 拖动排序自建分组（legacy 入口；分组页拖整行走
  /// [reorderGroupRow]）。
  Future<void> reorderGroup(
    int oldIndex,
    int newIndex, {
    bool plus = false,
  }) async {
    final items = await groups(plus: plus);
    if (oldIndex < 0 || oldIndex >= items.length) return;
    final next = [...items];
    final group = next.removeAt(oldIndex);
    next.insert(newIndex.clamp(0, next.length), group);
    await _saveGroups(next, plus: plus);
    final row = await groupRow(plus: plus);
    final customKeys = [for (final g in next) customGroupKey(g.id)];
    var slot = 0;
    await _saveGroupRow(
      [
        for (final key in row.$1)
          key.startsWith('custom:') ? customKeys[slot++] : key,
      ],
      row.$2,
      plus: plus,
    );
  }

  static (List<String>, Set<String>) _decodeGroupRow(String? raw) {
    if (raw == null || raw.isEmpty) return (const [], const {});
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return (const [], const {});
      List<String> strings(Object? value) => value is List
          ? [
              for (final e in value)
                if (e is String) e,
            ]
          : const [];
      return (strings(decoded['order']), strings(decoded['hidden']).toSet());
    } catch (_) {
      return (const [], const {});
    }
  }

  /// Unified group row (batch135): (entry keys in arranged
  /// order, hidden keys). Sanitized against current groups —
  /// missing fixed categories and new custom groups append at
  /// the end, stale keys drop out.
  Future<(List<String>, Set<String>)> groupRow({bool plus = false}) async {
    var cached = _listState.groupRowCache[plus];
    if (cached == null) {
      cached = _decodeGroupRow(await repository.getSetting(_groupRowKey(plus)));
      _listState.groupRowCache[plus] = cached;
    }
    final custom = await groups(plus: plus);
    final valid = <String>{
      ...fixedGroupKeys,
      for (final g in custom) customGroupKey(g.id),
    };
    final seen = <String>{};
    final order = [
      for (final key in cached.$1)
        if (valid.contains(key) && seen.add(key)) key,
      for (final key in fixedGroupKeys)
        if (seen.add(key)) key,
      for (final g in custom)
        if (seen.add(customGroupKey(g.id))) customGroupKey(g.id),
    ];
    // One-time migration (batch141): a row saved before 音频 was
    // a fixed category has no fixed:audio and keeps the old
    // 全部/聚合/小说/漫画/视频 order. Slot 音频 in at its
    // default place （漫画后、视频前） and move 聚合 behind 视频
    // so the row matches 我的宝藏's default order; custom-group
    // relative order and hidden state are preserved. Once the
    // migrated order is saved (audio present), later drags are
    // respected as-is.
    if (cached.$1.isNotEmpty && !cached.$1.contains('fixed:audio')) {
      order.remove('fixed:audio');
      order.remove('fixed:aggregate');
      final comicAt = order.indexOf('fixed:comic');
      final videoAt = order.indexOf('fixed:video');
      final audioAt = comicAt >= 0
          ? comicAt + 1
          : (videoAt >= 0 ? videoAt : order.length);
      order.insert(audioAt, 'fixed:audio');
      final videoNow = order.indexOf('fixed:video');
      order.insert(
        videoNow >= 0 ? videoNow + 1 : order.length,
        'fixed:aggregate',
      );
    }
    return (order, {...cached.$2.where(valid.contains)});
  }

  Future<void> _saveGroupRow(
    List<String> order,
    Set<String> hidden, {
    bool plus = false,
  }) async {
    await repository.setSetting(
      _groupRowKey(plus),
      jsonEncode({
        'order': order,
        'hidden': [
          for (final key in order)
            if (hidden.contains(key)) key,
        ],
      }),
    );
    _listState.groupRowCache[plus] = (List.of(order), {...hidden});
    listRevision.value++;
  }

  /// Drag-reorder the whole group row (fixed + custom together).
  /// Custom-group order follows the row.
  Future<void> reorderGroupRow(
    int oldIndex,
    int newIndex, {
    bool plus = false,
  }) async {
    final row = await groupRow(plus: plus);
    final keys = row.$1;
    if (oldIndex < 0 || oldIndex >= keys.length) return;
    final next = [...keys];
    final moved = next.removeAt(oldIndex);
    next.insert(newIndex.clamp(0, next.length), moved);
    final custom = await groups(plus: plus);
    final byId = {for (final g in custom) g.id: g};
    await _saveGroups([
      for (final key in next)
        if (key.startsWith('custom:')) byId[key.substring(7)]!,
    ], plus: plus);
    await _saveGroupRow(next, row.$2, plus: plus);
  }

  /// Show/hide one group-row entry. The last visible entry
  /// cannot be hidden, so the row never disappears entirely.
  Future<void> setGroupRowVisible(
    String key,
    bool visible, {
    bool plus = false,
  }) async {
    final row = await groupRow(plus: plus);
    if (!row.$1.contains(key)) return;
    final hidden = {...row.$2};
    if (visible) {
      if (!hidden.remove(key)) return;
    } else {
      final visibleCount = row.$1.where((k) => !hidden.contains(k)).length;
      if (hidden.contains(key) || visibleCount <= 1) return;
      hidden.add(key);
    }
    await _saveGroupRow(row.$1, hidden, plus: plus);
  }

  /// 把扩展移入 [groupId]，null 为移出分组。目标分组不存在时
  /// 不动（防旧页面拿已删分组 id 写坏成员表）。
  Future<void> moveExtensionsToGroup(
    Iterable<String> extensionIds,
    String? groupId, {
    bool plus = false,
  }) async {
    if (groupId != null &&
        !(await groups(plus: plus)).any((e) => e.id == groupId)) {
      return;
    }
    final next = await extensionGroupIds(plus: plus);
    var changed = false;
    for (final id in extensionIds) {
      if (groupId == null) {
        changed = next.remove(id) != null || changed;
      } else if (next[id] != groupId) {
        next[id] = groupId;
        changed = true;
      }
    }
    if (changed) await _saveGroupMembers(next, plus: plus);
  }

  /// 终端页编辑源码保存：先沙盒校验 config 与函数表，校验失败抛
  /// FormatException 且不落库（原脚本原样保留）；config.id 不许改
  /// （storage/Cookie/书架元数据都按 id 挂靠）。保留启停、安装
  /// 时间与列表位置，保存后释放旧运行时，下次调用跑新脚本。
  Future<InstalledExtension> updateScript(String id, String script) =>
      _serializedMutation(() => _updateScriptLocked(id, script));

  Future<InstalledExtension> _updateScriptLocked(
    String id,
    String script,
  ) async {
    if (script.trim().isEmpty) {
      throw const FormatException('扩展脚本为空，未保存');
    }
    if (script.length > 2 * 1024 * 1024) {
      throw const FormatException('扩展脚本超过 2MB 上限，未保存');
    }
    var config = await ExtensionRuntime.extractConfig(script);
    if (config.idGenerated) {
      // 脚本未写 id：沿用已装 id，改名也不漂移。
      config = config.withId(id);
    } else if (config.id != id) {
      throw FormatException('config.id 不能修改（原 $id，新 ${config.id}），未保存');
    }
    if (!const {
      'book',
      'comic',
      'audio',
      'video',
      'aggregate',
    }.contains(config.type)) {
      throw FormatException(
        '扩展 ${config.name} 是 ${config.type} 类型，当前只支持 book/comic/audio/video/aggregate 类型，未保存',
      );
    }
    final items = await list();
    final index = items.indexWhere((e) => e.config.id == id);
    if (index < 0) {
      throw FormatException('扩展 $id 已不存在，未保存');
    }
    final old = items[index];
    final updated = InstalledExtension(
      config: config,
      script: script,
      enabled: old.enabled,
      installedAt: old.installedAt,
    );
    await _saveList([
      for (var i = 0; i < items.length; i++) i == index ? updated : items[i],
    ]);
    _disposeStaleRuntime(id, script);
    if (old.script != script) {
      await _clearChapterCacheAfterInstall(id);
    }
    return updated;
  }

  /// 扩展+自定义页面（batch184）：JS `getPlusPage(ctx)` 返回
  /// 声明式 {fields,values,items} / {html} / HTML 字符串 / 条目数组；
  /// 未实现时用 config.plusPage/customPage 声明。按钮动作同入口
  /// 带 ctx.action/values，返回新页面或 {toast|openUrl|item}。
  Future<dynamic> plusPage(
    InstalledExtension ext,
    Map<String, dynamic> ctx,
  ) async {
    if (ext.script.contains('getPlusPage')) {
      return runtimeFor(ext).call('getPlusPage', [ctx]);
    }
    final declared = ext.config.raw['plusPage'] ?? ext.config.raw['customPage'];
    if (declared != null) return declared;
    throw ExtensionException('扩展未声明自定义页面');
  }

  static bool hasPlusPage(InstalledExtension ext) =>
      ext.script.contains('getPlusPage') ||
      ext.config.raw['plusPage'] != null ||
      ext.config.raw['customPage'] != null;

  /// 自定义事件统一出口：handler 异常只记日志不阻断主流程；
  /// 返回 handler 结果（{preventDefault:true} 等由调用方判读）。
  Future<dynamic> emitEvent(
    InstalledExtension ext,
    String event,
    Map<String, dynamic> ctx,
  ) async {
    try {
      return await runtimeFor(ext).emit(event, ctx);
    } catch (e) {
      _log(ext.config.id, '事件 $event 失败：$e');
      return null;
    }
  }

  void emitEventLater(
    InstalledExtension ext,
    String event,
    Map<String, dynamic> ctx,
  ) => unawaited(emitEvent(ext, event, ctx));

  /// 某位置的自定义按钮（config.buttons + moli.ui.addButton）。
  Future<List<ExtensionButton>> buttonsFor(
    InstalledExtension ext,
    String place,
  ) async {
    try {
      final runtime = runtimeFor(ext);
      await runtime.ensureLoaded();
      return runtime.buttons.where((b) => b.place == place).toList();
    } catch (_) {
      return const [];
    }
  }

  /// 按 bookId 解析扩展上下文（容器/目录按钮用）：扩展/item，
  /// 给 chapterId 时带 chapter。本地书/扩展已删返回 null。
  Future<
    ({InstalledExtension ext, ExtensionItem item, ExtensionChapter? chapter})?
  >
  extensionContextForBook(String bookId, {String? chapterId}) async {
    try {
      if (chapterId != null && chapterId.isNotEmpty) {
        final ctx = await _resolveChapter(bookId, chapterId);
        return (ext: ctx.ext, item: ctx.item, chapter: ctx.chapter);
      }
      final book = await repository.getBook(bookId);
      if (book == null || book.format != 'extension') return null;
      final metas = await repository.getChapterMetas(bookId);
      final locator = metas
          .where((m) => m.locator != null && m.locator!.isNotEmpty)
          .firstOrNull
          ?.locator;
      if (locator == null) return null;
      final ctx = await _resolveChapter(bookId, locator);
      return (ext: ctx.ext, item: ctx.item, chapter: null);
    } catch (_) {
      return null;
    }
  }

  /// UI 动作分发闭包：动态读本 store 的 uiHandler，页面注入
  /// 后即生效；共享 runtime 复用时由带 handler 的 store 重绑。
  ExtensionUiHandler get _uiDispatch => (action, payload) async {
    final handler = uiHandler;
    if (handler == null) {
      throw ExtensionException('当前环境不支持 $action');
    }
    return handler(action, payload);
  };

  ExtensionRuntime runtimeFor(InstalledExtension passed) {
    // 已打开页面手里可能是更新前的旧对象（batch128）：共享
    // 列表缓存里有同 id 最新脚本时以它为准，首次点击详情/
    // 目录/正文直接跑新版，不先失败一次再恢复。缓存未命中
    // （手动构造/未导入）保持传入对象原语义。
    var extension = passed;
    final cached = _listCache;
    if (cached != null) {
      for (final e in cached) {
        if (e.config.id == passed.config.id) {
          extension = e;
          break;
        }
      }
    }
    final runtimes = _runtimes;
    var runtime = runtimes[extension.config.id];
    if (runtime != null &&
        (runtime.isDisposed || runtime.extension.script != extension.script)) {
      // 脚本已变（覆盖更新未走本 store 的 dispose 路径时）：
      // 旧运行时拆掉重建，新脚本立即生效。
      runtimes.remove(extension.config.id);
      runtime.dispose();
      runtime = null;
    }
    if (runtime == null) {
      runtime = ExtensionRuntime(
        extension,
        loadStorage: () async {
          final raw = await repository.getSetting(
            _storageKey(extension.config.id),
          );
          if (raw == null || raw.isEmpty) return {};
          try {
            return (jsonDecode(raw) as Map).cast<String, dynamic>();
          } catch (_) {
            return {};
          }
        },
        saveStorage: (map) => repository.setSetting(
          _storageKey(extension.config.id),
          jsonEncode(map),
        ),
        uiHandler: _uiDispatch,
        onLog: onLog,
      );
      runtime.clearCacheHandler = (bookId) => clearCacheForExtension(
        extensionId: extension.config.id,
        bookId: bookId,
      );
      runtimes[extension.config.id] = runtime;
    } else {
      // 共享复用：刷新扩展声明；带 UI handler / 日志回调的
      // store 重绑，避免先创建的无 handler store 堵死动作。
      runtime.extension = extension;
      runtime.clearCacheHandler = (bookId) => clearCacheForExtension(
        extensionId: extension.config.id,
        bookId: bookId,
      );
      if (uiHandler != null) runtime.uiHandler = _uiDispatch;
      if (onLog != null) runtime.onLog = onLog;
    }
    return runtime;
  }

  // ---- 书籍函数（归一化 + 丢弃日志） ----

  Future<List<ExtensionItem>> _items(
    InstalledExtension ext,
    String fn,
    List<dynamic> args,
  ) async {
    final runtime = runtimeFor(ext);
    final value = await runtime.call(fn, args);
    // batch252：{items:[...], htmlBlocks:[...]} 形态，页面顶部
    // HTML 自定义区域；旧数组形态不变（并清旧块）。
    final List<dynamic> rawList;
    if (value is List) {
      rawList = value;
      _setHtmlBlocks(
        ext.config.id,
        fn == 'explore' ? 'discover' : fn,
        const [],
      );
    } else if (value is Map && value['items'] is List) {
      rawList = value['items'] as List;
      _setHtmlBlocks(
        ext.config.id,
        fn == 'explore' ? 'discover' : fn,
        ExtensionHtmlBlock.ofMap(value.cast<dynamic, dynamic>()),
      );
    } else {
      throw ExtensionException(
        '$fn 应返回数组或 {items, htmlBlocks}，实际返回 ${value.runtimeType}',
        extensionId: ext.config.id,
        functionName: fn,
      );
    }
    final items = <ExtensionItem>[];
    var dropped = 0;
    for (final raw in rawList) {
      final item = ExtensionItem.tryFromJson(raw);
      if (item == null) {
        dropped++;
      } else {
        items.add(item.withCoverDecrypt(ext.config.imageDecrypt));
      }
    }
    if (dropped > 0) {
      onLog?.call(
        ExtensionLogEntry(
          DateTime.now(),
          ext.config.id,
          '$fn 丢弃 $dropped 条缺 id/title 的条目',
        ),
      );
    }
    return items;
  }

  /// Legado 聚合书源 JSON 数组识别：茉莉不跑 Legado 规则引擎，
  /// 明确报错并指引聚合 JS 契约（config.sources），不静默拆分
  /// 也不把 JSON 当 JS 解析出看不懂的语法错误。
  static void _rejectLegadoAggregateJson(String script) {
    final text = script.trim();
    if (!text.startsWith('[') && !text.startsWith('{')) return;
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return;
    }
    final list = decoded is List ? decoded : [decoded];
    final legado = list.where(
      (e) =>
          e is Map &&
          (e.containsKey('bookSourceName') ||
              e.containsKey('bookSourceUrl') ||
              e.containsKey('ruleSearch')),
    );
    if (legado.isNotEmpty) {
      throw FormatException(
        '这是 Legado 聚合书源 JSON（${legado.length} 个源），茉莉不直接运行 '
        'Legado 规则。请转成一个聚合 JS 扩展：config.type 写 aggregate、'
        'config.sources 声明各子源，软件负责子源切换与聚合搜索，不用拆开导入。',
      );
    }
  }

  // ---- 聚合子源选择 ----

  static String sourceKey(String extensionId) =>
      'extension_source_v1:$extensionId';

  /// 当前选中子源 id：'' = 全部聚合（默认），否则子源 id。
  /// 已删/改名的子源回退全部聚合。
  Future<String> selectedSource(InstalledExtension ext) async {
    if (!ext.config.isAggregate) return '';
    final saved = await repository.getSetting(sourceKey(ext.config.id));
    if (saved == null || saved.isEmpty) return '';
    return ext.config.sourceById(saved) == null ? '' : saved;
  }

  Future<void> setSelectedSource(InstalledExtension ext, String sourceId) =>
      repository.setSetting(sourceKey(ext.config.id), sourceId);

  Map<String, dynamic> _sourceContext(
    InstalledExtension ext,
    ExtensionSubSource? source,
  ) => {
    'sourceId': source?.id,
    'sourceName': source?.name,
    'aggregate': source == null,
    'sources': [for (final s in ext.config.sources) s.toJson()],
  };

  /// 单子源调用并打标；条目自带 sourceId 且与当前子源一致时
  /// 同样补前缀防撞。
  Future<List<ExtensionItem>> _itemsFromSource(
    InstalledExtension ext,
    String fn,
    List<dynamic> args,
    ExtensionSubSource source,
  ) async {
    final items = await _items(ext, fn, [...args, _sourceContext(ext, source)]);
    return [for (final item in items) item.withSource(source)];
  }

  /// 聚合扇出：各子源并发调用，谁先返回谁先合并，同书
  /// （书名+作者+类型）去重保留先到来源；单子源失败不拖垮
  /// 整体，全部失败才抛第一个错误。
  Future<List<ExtensionItem>> _fanOut(
    InstalledExtension ext,
    String fn,
    List<dynamic> args,
  ) async {
    final merged = <ExtensionItem>[];
    final seen = <String>{};
    Object? firstError;
    var succeeded = 0;
    await Future.wait([
      for (final source in ext.config.sources)
        () async {
          try {
            final items = await _itemsFromSource(ext, fn, args, source);
            succeeded++;
            for (final item in items) {
              final key =
                  '${item.title.trim().toLowerCase()}|'
                  '${(item.author ?? '').trim().toLowerCase()}|'
                  '${item.type ?? ''}';
              if (seen.add(key)) merged.add(item);
            }
          } catch (e) {
            firstError ??= e;
            _log(ext.config.id, '子源「${source.name}」$fn 失败：$e');
          }
        }(),
    ]);
    if (succeeded == 0 && firstError != null) throw firstError!;
    return merged;
  }

  /// 解析调用目标子源：显式 sourceId（''=全部聚合）优先，
  /// 未传用持久化选择；非聚合扩展恒为单源直调。
  Future<List<ExtensionItem>> _dispatchItems(
    InstalledExtension ext,
    String fn,
    List<dynamic> args, {
    String? sourceId,
  }) async {
    if (!ext.config.isAggregate || ext.config.sources.isEmpty) {
      // 混合类型但未声明子源：扩展自控搜索，上下文告知聚合态。
      if (ext.config.isMixedType) {
        return _items(ext, fn, [...args, _sourceContext(ext, null)]);
      }
      return _items(ext, fn, args);
    }
    final target = sourceId ?? await selectedSource(ext);
    if (target.isEmpty) return _fanOut(ext, fn, args);
    final source = ext.config.sourceById(target);
    if (source == null) return _fanOut(ext, fn, args);
    return _itemsFromSource(ext, fn, args, source);
  }

  Future<List<ExtensionItem>> search(
    InstalledExtension ext,
    String key,
    int page, {
    String? sourceId,
  }) async {
    final before = await emitEvent(ext, 'search.before', {
      'keyword': key,
      'key': key,
      'page': page,
      'sourceId': sourceId,
    });
    if (before is Map && before['preventDefault'] == true) return const [];
    final items = await _dispatchItems(ext, 'search', [
      key,
      page,
    ], sourceId: sourceId);
    emitEventLater(ext, 'search.after', {
      'keyword': key,
      'key': key,
      'page': page,
      'sourceId': sourceId,
      'count': items.length,
    });
    return items;
  }

  // ---- 扩展页偏好（布局/分类，持久化） ----

  static const layoutKey = 'ext_layout_v1';
  static const groupKey = 'ext_group_v1';

  /// 'list' | 'grid'
  Future<String> layout() async =>
      (await repository.getSetting(layoutKey)) == 'grid' ? 'grid' : 'list';

  Future<void> setLayout(String value) =>
      repository.setSetting(layoutKey, value == 'grid' ? 'grid' : 'list');

  /// 是否按类型分组显示。
  Future<bool> groupByType() async =>
      (await repository.getSetting(groupKey)) == '1';

  Future<void> setGroupByType(bool value) =>
      repository.setSetting(groupKey, value ? '1' : '0');

  // ---- 聚合搜索 ----

  /// 跨已启用书籍/漫画扩展同时搜，谁先返回谁先合并进快照回调；
  /// 单个扩展失败不拖垮整体，错误按扩展名收集回传。
  /// 返回全部完成后的合并列表。
  Future<List<AggregateEntry>> aggregateSearch(
    String key,
    int page, {
    AggregateMerger? merger,
    void Function(List<AggregateEntry> entries, int pending)? onUpdate,
    void Function(String extensionName, Object error)? onError,
    Future<List<ExtensionItem>> Function(InstalledExtension ext)? searchFn,

    /// 只搜这些扩展 id（搜索范围多选）；null = 全部已启用书籍扩展。
    Set<String>? onlyExtensionIds,
  }) async {
    final merge = merger ?? AggregateMerger(key);
    final exts = (await list())
        .where(
          (e) =>
              e.enabled &&
              (e.config.type == 'book' ||
                  e.config.type == 'comic' ||
                  e.config.type == 'audio' ||
                  e.config.type == 'video' ||
                  e.config.type == 'aggregate') &&
              (onlyExtensionIds == null ||
                  onlyExtensionIds.contains(e.config.id)),
        )
        .toList();
    var pending = exts.length;
    onUpdate?.call(merge.entries, pending);
    await Future.wait([
      for (final ext in exts)
        () async {
          try {
            final items = searchFn != null
                ? await searchFn(ext)
                : await search(ext, key, page, sourceId: '');
            merge.addAll(ext, items);
          } catch (e) {
            onError?.call(ext.config.name, e);
          } finally {
            pending--;
            onUpdate?.call(merge.entries, pending);
          }
        }(),
    ]);
    return merge.entries;
  }

  Future<List<ExtensionItem>> explore(
    InstalledExtension ext,
    String categoryId,
    Map<String, dynamic> filters,
    int page, {
    String? sourceId,
  }) async {
    final before = await emitEvent(ext, 'discover.before', {
      'categoryId': categoryId,
      'filters': filters,
      'page': page,
      'sourceId': sourceId,
    });
    if (before is Map && before['preventDefault'] == true) return const [];
    final items = await _dispatchItems(ext, 'explore', [
      categoryId,
      filters,
      page,
    ], sourceId: sourceId);
    emitEventLater(ext, 'discover.after', {
      'categoryId': categoryId,
      'filters': filters,
      'page': page,
      'sourceId': sourceId,
      'count': items.length,
    });
    return items;
  }

  // ---- 声明式面板：筛选 / 登录 ----

  /// 分类声明的筛选字段（分类 filters 优先，无则 config.filters）。
  List<ExtensionPanelField> declaredFilters(
    InstalledExtension ext,
    String categoryId,
  ) {
    for (final c in ext.config.categories) {
      for (final leaf in c.leaves) {
        if (leaf.category.id == categoryId &&
            leaf.category.filters.isNotEmpty) {
          return leaf.category.filterFields;
        }
      }
    }
    return ExtensionPanelField.parseList(ext.config.filters);
  }

  /// 筛选字段：扩展实现 getFilters(categoryId, filters) 时动态返回
  /// （选项可随已选值联动），未实现回退 config 声明。
  Future<List<ExtensionPanelField>> getFilters(
    InstalledExtension ext,
    String categoryId,
    Map<String, dynamic> filters,
  ) async {
    try {
      final value = await runtimeFor(ext)
          .call('getFilters', [categoryId, filters]);
      final fields = ExtensionPanelField.parseList(value);
      if (fields.isNotEmpty) return fields;
      // 动态返回空数组 = 该分类明确无筛选，不回退声明。
      if (value is List) return const [];
      return declaredFilters(ext, categoryId);
    } on ExtensionException catch (e) {
      if (e.message.contains('未实现函数 getFilters')) {
        return declaredFilters(ext, categoryId);
      }
      rethrow;
    }
  }

  /// 筛选变更：先 emit filter.change（handler 可返回
  /// {filters:[...]} 换字段表、{values:{...}} 合并值），
  /// 再调 getFilters 刷新动态选项（联动）。返回新字段表与值。
  Future<({List<ExtensionPanelField> fields, Map<String, dynamic> values})>
  filterChanged(
    InstalledExtension ext,
    String categoryId,
    String fieldId,
    Map<String, dynamic> filters,
  ) async {
    var values = Map<String, dynamic>.of(filters);
    List<ExtensionPanelField>? fields;
    final result = await runtimeFor(ext).emit('filter.change', {
      'categoryId': categoryId,
      'fieldId': fieldId,
      'value': values[fieldId],
      'filters': values,
    });
    if (result is Map) {
      if (result['values'] is Map) {
        values = {
          ...values,
          ...(result['values'] as Map).cast<String, dynamic>(),
        };
      }
      final parsed = ExtensionPanelField.parseList(result['filters']);
      if (parsed.isNotEmpty) fields = parsed;
    }
    fields ??= await getFilters(ext, categoryId, values);
    return (
      fields: fields,
      values: ExtensionPanelField.reconcile(fields, values),
    );
  }

  /// 面板按钮点击：emit 字段声明的 event（缺省 button.tap），
  /// ctx 带 buttonId/id、place（filter/login）、当前字段值
  /// values/fields 与字段声明 raw。handler 可返回
  /// {message?, categoryId?, filters?, values?, fields?}。
  Future<dynamic> panelButtonTap(
    InstalledExtension ext,
    ExtensionPanelField field,
    Map<String, dynamic> values, {
    required String place,
    String? categoryId,
  }) => runtimeFor(ext).emit(field.event, {
    'buttonId': field.id,
    'id': field.id,
    'place': place,
    if (categoryId != null) 'categoryId': categoryId,
    'values': values,
    'fields': values,
    'field': field.raw,
    ...values,
  });

  static String _filterValuesKey(String extId, String categoryId) =>
      'ext_filters:$extId:$categoryId';

  Future<Map<String, dynamic>> savedFilterValues(
    InstalledExtension ext,
    String categoryId,
  ) async {
    final raw = await repository.getSetting(
      _filterValuesKey(ext.config.id, categoryId),
    );
    if (raw == null || raw.isEmpty) return {};
    try {
      return (jsonDecode(raw) as Map).cast<String, dynamic>();
    } catch (_) {
      return {};
    }
  }

  Future<void> saveFilterValues(
    InstalledExtension ext,
    String categoryId,
    Map<String, dynamic> values,
  ) => repository.setSetting(
    _filterValuesKey(ext.config.id, categoryId),
    jsonEncode(values),
  );

  /// 登录态检查：emit login.check，handler 返回
  /// {loggedIn:true/false, username?} 或布尔；无 handler 返回 null。
  Future<({bool loggedIn, String? username})?> loginStatus(
    InstalledExtension ext,
  ) async {
    final result = await runtimeFor(ext).emit('login.check', {});
    if (result is bool) return (loggedIn: result, username: null);
    if (result is Map && result['loggedIn'] is bool) {
      return (
        loggedIn: result['loggedIn'] as bool,
        username: result['username']?.toString(),
      );
    }
    return null;
  }

  /// 登出：emit login.logout，返回 handler 结果（可含 message）。
  Future<dynamic> logout(InstalledExtension ext) =>
      runtimeFor(ext).emit('login.logout', {});

  /// 取动态验证码图片字节。优先级：扩展 getCaptcha(fieldId, values)
  /// 返回 {base64|data|url} 或字符串（data URI / base64 / URL）；
  /// 未实现且字段声明 url 时宿主经扩展 fetch 拉取（带本源 Cookie）。
  Future<Uint8List> getCaptcha(
    InstalledExtension ext,
    Map<String, dynamic> field,
    Map<String, dynamic> values,
  ) async {
    final fieldId = '${field['id'] ?? 'captcha'}';
    dynamic result;
    try {
      result = await runtimeFor(ext).call('getCaptcha', [fieldId, values]);
    } on ExtensionException catch (e) {
      if (!e.message.contains('未实现函数 getCaptcha')) rethrow;
      final url = field['url']?.toString() ?? '';
      if (url.isEmpty) {
        throw ExtensionException(
          '验证码字段 $fieldId 未声明 url，扩展也未实现 getCaptcha',
          extensionId: ext.config.id,
        );
      }
      return Uint8List.fromList(await runtimeFor(ext).fetchBytes(url));
    }
    // getCaptcha 直接返回图片 URL 时同样经扩展 fetch 拉取带 Cookie。
    final maybeUrl = result is String
        ? result
        : result is Map
        ? result['url']?.toString()
        : null;
    if (maybeUrl != null &&
        (maybeUrl.startsWith('http://') || maybeUrl.startsWith('https://'))) {
      return Uint8List.fromList(await runtimeFor(ext).fetchBytes(maybeUrl));
    }
    final bytes = _captchaBytes(result);
    if (bytes == null || bytes.isEmpty) {
      throw ExtensionException(
        'getCaptcha 未返回可用图片（须返回 base64/data URI/{base64|data|url}）',
        extensionId: ext.config.id,
      );
    }
    return bytes;
  }

  Uint8List? _captchaBytes(dynamic result) {
    String? text;
    if (result is String) {
      text = result;
    } else if (result is Map) {
      text = (result['base64'] ?? result['data'] ?? result['url'])?.toString();
    }
    if (text == null || text.isEmpty) return null;
    if (text.startsWith('data:')) {
      final comma = text.indexOf(',');
      if (comma < 0) return null;
      text = text.substring(comma + 1);
    }
    try {
      return base64Decode(text.replaceAll(RegExp(r'\s'), ''));
    } catch (_) {
      return null;
    }
  }

  /// 传回 JS 的条目：id 还原为子源原始 id（extra.rawId），
  /// sourceId/sourceName/type 保留，扩展按 sourceId 分发。
  static Map<String, dynamic> jsItemJson(ExtensionItem item) {
    final json = item.toJson();
    final rawId = item.extra['rawId'];
    if (rawId != null) json['id'] = rawId;
    return json;
  }

  Future<ExtensionItem> getDetail(
    InstalledExtension ext,
    ExtensionItem item,
  ) async {
    final runtime = runtimeFor(ext);
    try {
      final value = await runtime.call('getDetail', [jsItemJson(item)]);
      final detail = ExtensionItem.tryFromJson(value);
      if (detail == null) return item;
      final merged = item
          .merge(detail)
          .withCoverDecrypt(ext.config.imageDecrypt);
      emitEventLater(ext, 'detail.loaded', {'item': merged.toJson()});
      return merged;
    } on ExtensionException catch (e) {
      if (e.message.contains('未实现函数 getDetail')) return item;
      rethrow;
    }
  }

  Future<List<ExtensionChapter>> getChapters(
    InstalledExtension ext,
    ExtensionItem item,
  ) async {
    final runtime = runtimeFor(ext);
    final value = await runtime.call('getChapters', [jsItemJson(item)]);
    final List<dynamic> rawChapters;
    if (value is List) {
      rawChapters = value;
      _setHtmlBlocks(ext.config.id, 'toc:${item.id}', const []);
    } else if (value is Map && value['chapters'] is List) {
      rawChapters = value['chapters'] as List;
      _setHtmlBlocks(
        ext.config.id,
        'toc:${item.id}',
        ExtensionHtmlBlock.ofMap(value.cast<dynamic, dynamic>()),
      );
    } else {
      throw ExtensionException(
        'getChapters 应返回数组或 {chapters, htmlBlocks}，'
        '实际返回 ${value.runtimeType}',
        extensionId: ext.config.id,
        functionName: 'getChapters',
      );
    }
    final chapters = [
      for (final raw in rawChapters)
        if (ExtensionChapter.tryFromJson(raw) case final chapter?) chapter,
    ];
    final withVolumes = withVolumeRows(chapters);
    emitEventLater(ext, 'chapters.loaded', {
      'item': item.toJson(),
      'count': withVolumes.length,
      'complete': true,
    });
    return withVolumes;
  }

  /// 目录懒加载：扩展可分批返回
  /// `{chapters:[...], complete:false, cursor:<任意 JSON>}`，
  /// 软件以 `{partial:true, cursor}` 续拉并逐批回调
  /// [onPartial]，首批到手即可开始阅读/打开目录，不等全部
  /// 章节拉完。旧扩展直接返回数组即全量，行为不变。
  Future<List<ExtensionChapter>> getChaptersLazy(
    InstalledExtension ext,
    ExtensionItem item, {
    void Function(List<ExtensionChapter> partial)? onPartial,
  }) async {
    final runtime = runtimeFor(ext);
    final all = <ExtensionChapter>[];
    final seen = <String>{};
    Object? cursor;
    for (var page = 0; page < 200; page++) {
      final value = await runtime.call('getChapters', [
        jsItemJson(item),
        {'partial': true, 'cursor': cursor},
      ]);
      final List<dynamic> rawList;
      var complete = true;
      Object? nextCursor;
      if (value is List) {
        rawList = value;
      } else if (value is Map && value['chapters'] is List) {
        rawList = value['chapters'] as List;
        complete = value['complete'] != false;
        nextCursor = value['cursor'];
        final tocBlocks = ExtensionHtmlBlock.ofMap(
          value.cast<dynamic, dynamic>(),
        );
        if (tocBlocks.isNotEmpty || page == 0) {
          _setHtmlBlocks(ext.config.id, 'toc:${item.id}', tocBlocks);
        }
      } else {
        throw ExtensionException(
          'getChapters 应返回数组或 {chapters, complete, cursor}，'
          '实际返回 ${value.runtimeType}',
          extensionId: ext.config.id,
          functionName: 'getChapters',
        );
      }
      var added = 0;
      for (final raw in rawList) {
        final chapter = ExtensionChapter.tryFromJson(raw);
        if (chapter == null) continue;
        if (chapter.id.isNotEmpty && !seen.add(chapter.id)) continue;
        all.add(chapter);
        added++;
      }
      if (complete || nextCursor == null) return withVolumeRows(all);
      if (added == 0 && nextCursor == cursor) return withVolumeRows(all);
      cursor = nextCursor;
      onPartial?.call(List.unmodifiable(withVolumeRows(all)));
    }
    return withVolumeRows(all);
  }

  String _textOfContentData(InstalledExtension ext, ExtensionContentData data) {
    if (data.text.trim().isNotEmpty) return data.text;
    // 只给 html 的扩展：纯文本从解析 blocks 派生（TTS/搜索用）。
    final html = data.html;
    if (html != null && html.trim().isNotEmpty) {
      return extensionHtmlBlocksPlainText(
        extensionHtmlToBlocks(html, css: data.css, baseUrl: _baseUrlOf(ext)),
      );
    }
    return data.text;
  }

  Future<String> getContent(
    InstalledExtension ext,
    ExtensionChapter chapter,
    ExtensionItem item,
  ) async {
    final data = await getContentData(ext, chapter, item);
    return _textOfContentData(ext, data);
  }

  String? _baseUrlOf(InstalledExtension ext) =>
      ext.config.homepage ??
      (ext.config.raw['baseUrl'] ?? ext.config.raw['url'])?.toString();

  static String? _volumeCoverOf(Map<dynamic, dynamic> map) {
    final raw =
        map['volumeCover'] ?? map['volumeCoverUrl'] ?? map['volumePicture'];
    final url = raw?.toString().trim() ?? '';
    return url.isEmpty ? null : url;
  }

  static String? _htmlOf(Map<dynamic, dynamic> map) {
    final raw = map['html'] ?? map['xhtml'];
    final html = raw is String ? raw.trim() : '';
    return html.isEmpty ? null : html;
  }

  static String? _cssOf(Map<dynamic, dynamic> map) {
    final raw = map['css'] ?? map['style'];
    final css = raw is String ? raw.trim() : '';
    return css.isEmpty ? null : css;
  }

  /// 评论框三键合并（batch248）：commentBoxes / inlineComments
  /// 数组与单个 chapterCommentBox 可同时声明，互不吞掉。
  static List<CommentBox> _commentBoxesOf(Map<dynamic, dynamic> map) => [
    ...parseCommentBoxes(map['commentBoxes']),
    ...parseCommentBoxes(map['inlineComments']),
    ...parseCommentBoxes(map['chapterCommentBox']),
  ];

  ContentBlock _volumeCoverBlock(String url) => ContentBlock.image(
    null,
    text: '卷首图',
    imageUrl: url,
    imageRole: 'volumeCover',
  );

  /// 书籍正文 + 段评引用：字符串 / {text|content, paragraphComments} /
  /// {paragraphs:[{text,count?,id?,url?,comments?}]} 三种形态。
  /// 卷行/卷首章可另带 volumeCover（卷首图 URL，batch108）。
  /// EPUB 式 XHTML 正文另带 {html, css?}（batch111）：软件按
  /// EPUB 解析器还原标题背景/装饰图/段落样式，text 走纯文本。
  Future<ExtensionContentData> getContentData(
    InstalledExtension ext,
    ExtensionChapter chapter,
    ExtensionItem item,
  ) async {
    final runtime = runtimeFor(ext);
    final value = await runtime.call('getContent', [
      chapter.toJson(),
      jsItemJson(item),
      null,
    ]);
    return _parseContentData(ext, value);
  }

  /// getContent 原始返回解析（batch268 聚合预热复用，不二次取）。
  ExtensionContentData _parseContentData(
    InstalledExtension ext,
    Object? value,
  ) {
    if (value is String) {
      return (
        text: value,
        paragraphComments: const <ParagraphCommentRef>[],
        commentBoxes: const <CommentBox>[],
        htmlBlocks: const <ExtensionHtmlBlock>[],
        volumeCover: null,
        html: null,
        css: null,
      );
    }
    if (value is Map) {
      final map = value.cast<dynamic, dynamic>();
      final paragraphs = map['paragraphs'];
      if (paragraphs is List) {
        final texts = <String>[];
        final refs = <ParagraphCommentRef>[];
        final boxes = <CommentBox>[];
        for (final raw in paragraphs) {
          if (raw is String) {
            if (raw.trim().isNotEmpty) texts.add(raw.trim());
            continue;
          }
          if (raw is! Map) continue;
          final entry = raw.cast<dynamic, dynamic>();
          final t = '${entry['text'] ?? entry['content'] ?? ''}'.trim();
          if (t.isEmpty || isStandaloneCommentBoxEntry(entry)) {
            // 独立评论框条目 {commentBox:{...}}：插在已出段落之后
            // （文首则 position start），不占段落下标。
            final box = commentBoxOfParagraphEntry(
              entry,
              afterIndex: texts.isEmpty ? null : texts.length - 1,
            );
            if (box != null) {
              boxes.add(
                texts.isEmpty && box.afterIndex == null && box.position == null
                    ? CommentBox(ref: box.ref, position: 'start')
                    : box,
              );
            }
            continue;
          }
          final index = texts.length;
          texts.add(t);
          refs.addAll(
            parseParagraphCommentRefs([
              {...entry, 'index': index},
            ]),
          );
          final box = commentBoxOfParagraphEntry(entry, afterIndex: index);
          if (box != null) boxes.add(box);
        }
        if (texts.isNotEmpty || boxes.isNotEmpty) {
          return (
            text: texts.join('\n'),
            paragraphComments: refs,
            commentBoxes: [...boxes, ..._commentBoxesOf(map)],
            htmlBlocks: ExtensionHtmlBlock.ofMap(map),
            volumeCover: _volumeCoverOf(map),
            html: _htmlOf(map),
            css: _cssOf(map),
          );
        }
      }
      final text = map['text'] ?? map['content'];
      final html = _htmlOf(map);
      if (text is String || html != null) {
        return (
          text: text is String ? text : '',
          paragraphComments: parseParagraphCommentRefs(
            map['paragraphComments'] ??
                map['paraComments'] ??
                map['paragraphComment'],
          ),
          commentBoxes: _commentBoxesOf(map),
          htmlBlocks: ExtensionHtmlBlock.ofMap(map),
          volumeCover: _volumeCoverOf(map),
          html: html,
          css: _cssOf(map),
        );
      }
      final volumeCover = _volumeCoverOf(map);
      final boxesOnly = _commentBoxesOf(map);
      if (volumeCover != null ||
          boxesOnly.isNotEmpty ||
          ExtensionHtmlBlock.ofMap(map).isNotEmpty) {
        return (
          text: '',
          paragraphComments: const <ParagraphCommentRef>[],
          commentBoxes: boxesOnly,
          htmlBlocks: ExtensionHtmlBlock.ofMap(map),
          volumeCover: volumeCover,
          html: null,
          css: null,
        );
      }
    }
    throw ExtensionException(
      'getContent 应返回正文字符串，实际返回 ${value.runtimeType}',
      extensionId: ext.config.id,
      functionName: 'getContent',
    );
  }

  /// comic getContent：返回图片列表（契约见 parseComicImages）。
  Future<List<ComicImage>> getComicImages(
    InstalledExtension ext,
    ExtensionChapter chapter,
    ExtensionItem item,
  ) async {
    final runtime = runtimeFor(ext);
    final value = await runtime.call('getContent', [
      chapter.toJson(),
      jsItemJson(item),
      null,
    ]);
    final baseText =
        ext.config.homepage ??
        (ext.config.raw['baseUrl'] ?? ext.config.raw['url'])?.toString();
    final images = parseComicImages(
      value,
      base: baseText == null ? null : Uri.tryParse(baseText),
    );
    if (images == null || images.isEmpty) {
      // 失败时把返回前 200 字进调试日志并附在报错里，
      // 方便定位扩展到底返回了什么，不静默吞错。
      final rawText = value is String ? value : '$value';
      final preview = rawText.length > 200
          ? rawText.substring(0, 200)
          : rawText;
      _log(
        ext.config.id,
        'comic getContent 无法解析为图片列表'
        '（实际返回 ${value.runtimeType}），返回前200字：$preview',
      );
      throw ExtensionException(
        images == null
            ? 'comic getContent 应返回 {images:[url...]}、图片数组或图片 URL，'
                  '实际返回 ${value.runtimeType}，返回前200字：$preview'
            : 'comic getContent 返回 0 张图片，返回前200字：$preview',
        extensionId: ext.config.id,
        functionName: 'getContent',
      );
    }
    return images;
  }

  /// audio getContent：返回播放地址/解密字节（契约见
  /// parseAudioContent，自定义解密在 JS 内完成）。
  Future<AudioContent> getAudioContent(
    InstalledExtension ext,
    ExtensionChapter chapter,
    ExtensionItem item,
  ) async {
    final value = await runtimeFor(ext)
        .call('getContent', [chapter.toJson(), jsItemJson(item), null]);
    final baseText =
        ext.config.homepage ??
        (ext.config.raw['baseUrl'] ?? ext.config.raw['url'])?.toString();
    final audio = parseAudioContent(
      value,
      base: baseText == null ? null : Uri.tryParse(baseText),
    );
    if (audio == null) {
      final rawText = value is String ? value : '$value';
      final preview = rawText.length > 200
          ? rawText.substring(0, 200)
          : rawText;
      _log(
        ext.config.id,
        'audio getContent 无法解析为播放地址'
        '（实际返回 ${value.runtimeType}），返回前200字：$preview',
      );
      throw ExtensionException(
        'audio getContent 应返回 {url, headers?, duration?, lyric?}、'
        '音频 URL 或 {dataBase64}，实际返回 ${value.runtimeType}，'
        '返回前200字：$preview',
        extensionId: ext.config.id,
        functionName: 'getContent',
      );
    }
    return audio;
  }

  Future<VideoContent> getVideoContent(
    InstalledExtension ext,
    ExtensionChapter chapter,
    ExtensionItem item,
  ) async {
    final value = await runtimeFor(ext)
        .call('getContent', [chapter.toJson(), jsItemJson(item), null]);
    final baseText =
        ext.config.homepage ??
        (ext.config.raw['baseUrl'] ?? ext.config.raw['url'])?.toString();
    final video = parseVideoContent(
      value,
      base: baseText == null ? null : Uri.tryParse(baseText),
    );
    if (video == null) {
      final rawText = value is String ? value : '$value';
      final preview = rawText.length > 200
          ? rawText.substring(0, 200)
          : rawText;
      _log(
        ext.config.id,
        'video getContent 无法解析为播放地址'
        '（实际返回 ${value.runtimeType}），返回前200字：$preview',
      );
      throw ExtensionException(
        'video getContent 应返回 {url, headers?, duration?, subtitle?}、'
        '视频 URL 或 {webview:播放页}，实际返回 ${value.runtimeType}，'
        '返回前200字：$preview',
        extensionId: ext.config.id,
        functionName: 'getContent',
      );
    }
    return video;
  }

  /// 拉一页漫画图字节：经扩展 fetch（原生 OkHttp 优先、系统
  /// 代理、本源 Cookie jar、默认浏览器 UA），图片自带
  /// headers（Referer/UA 等）显式优先。data: URI 直接解码。
  Future<Uint8List> fetchComicImageBytes(
    InstalledExtension ext,
    ComicImage image,
  ) async {
    if (image.url.startsWith('data:')) {
      final comma = image.url.indexOf(',');
      if (comma < 0) throw const ExtensionException('图片 data URI 不合法');
      return decodeComicBase64(image.url.substring(comma + 1));
    }
    // 宿主直取字节：不经 QuickJS、不拼 base64（旧链路每图
    // 数 MB 字符串 JS 拼串+btoa+JSON 回传+Dart 解码，滚动
    // 出图一顿）。Cookie/UA/代理/headers 与扩展 fetch 同套。
    final bytes = await runtimeFor(ext)
        .fetchBytes(image.url, headers: image.headers);
    if (bytes.isEmpty) {
      throw ExtensionException('漫画图片拉取失败：${image.url}');
    }
    // 逐张解密（batch196）：翻到该页才取图+解密，扩展
    // 不必整章预解密成 data URI。声明优先图片自带，
    // 其次扩展 config.imageDecrypt。
    return decryptExtensionImageBytes(
      Uint8List.fromList(bytes),
      image.decrypt ?? ext.config.imageDecrypt,
    );
  }

  /// 条目有效容器类型：条目 type > 子源 type > 扩展 type。
  /// 聚合扩展条目未声明类型时为 'aggregate'，打开时按正文
  /// 内容探测（见 resolveBookType）。
  static String effectiveBookType(InstalledExtension ext, ExtensionItem item) =>
      item.type ??
      ext.config.sourceById(item.sourceId)?.type ??
      ext.config.type;

  /// 解析书籍容器类型：已确定直接返回；aggregate 未定型时
  /// 取首章（或指定章）getContent 按内容分类并缓存定型，
  /// 音视频顺带写章节缓存免容器重取。判不出回退 book 并记日志。
  Future<String> resolveBookType(String bookId, {int? chapterIndex}) async {
    final marked = await bookType(bookId);
    if (marked != 'aggregate') return marked;
    try {
      final raw = await repository.getSetting(bookMetaKey(bookId));
      final meta = raw == null
          ? <String, dynamic>{}
          : (jsonDecode(raw) as Map).cast<String, dynamic>();
      final chapters = [
        for (final c in (meta['chapters'] as List? ?? const []))
          if (ExtensionChapter.tryFromJson(c) case final chapter?) chapter,
      ];
      final playable = chapters.where((c) => !c.isVolume).toList();
      if (playable.isEmpty) return 'book';
      final idx = (chapterIndex ?? 0).clamp(0, playable.length - 1);
      final chapter = playable[idx];
      final ctx = await _resolveChapter(bookId, chapter.id);
      final value = await runtimeFor(ctx.ext)
          .call('getContent', [chapter.toJson(), jsItemJson(ctx.item), null]);
      final detected = classifyExtensionContent(value);
      if (detected == null) {
        _log(ctx.ext.config.id, '聚合条目《${ctx.item.title}》正文内容判不出容器类型，回退书籍阅读器');
        return 'book';
      }
      await repository.setSetting(typeKey(bookId), detected);
      _rememberBookType(bookId, detected);
      // 音视频探测结果写章节缓存，容器打开直接命中不重取。
      if (detected == 'audio') {
        final audio = parseAudioContent(value);
        if (audio != null) {
          await _writeChapterPayload(
            bookId,
            chapter.id,
            'audio:${jsonEncode(audio.toCacheJson())}',
          );
        }
      } else if (detected == 'video') {
        final video = parseVideoContent(value);
        if (video != null) {
          await _writeChapterPayload(
            bookId,
            chapter.id,
            'video:${jsonEncode(video.toCacheJson())}',
          );
        }
      }
      return detected;
    } catch (e) {
      _log(bookId, '聚合条目容器探测失败，回退书籍阅读器：$e');
      return 'book';
    }
  }

  /// 扩展书类型（book/comic/audio/video/aggregate）：小键优先，
  /// 旧数据解码 meta，再按 bookId 前缀匹配已装扩展；判不出按 book。
  Future<String> bookType(String bookId) async {
    final mem = _bookTypeMemCache[bookId];
    if (mem != null) return mem;
    final marked = await repository.getSetting(typeKey(bookId));
    if (marked != null && marked.isNotEmpty) {
      _rememberBookType(bookId, marked);
      return marked;
    }
    try {
      final raw = await repository.getSetting(bookMetaKey(bookId));
      if (raw != null) {
        final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
        final type = meta['type']?.toString();
        if (type != null && type.isNotEmpty) {
          await repository.setSetting(typeKey(bookId), type);
          _rememberBookType(bookId, type);
          return type;
        }
        final extId = meta['extensionId']?.toString();
        final ext = (await list())
            .where((e) => e.config.id == extId)
            .firstOrNull;
        if (ext != null) {
          _rememberBookType(bookId, ext.config.type);
          return ext.config.type;
        }
      }
    } catch (_) {}
    final match = (await list())
        .where((e) => bookId.startsWith('ext:${e.config.id}:'))
        .firstOrNull;
    final type = match?.config.type ?? 'book';
    _rememberBookType(bookId, type);
    return type;
  }

  // ---- 终端调试（全链） ----

  /// 调试/检验共用链接口径（batch264，风险清零后）：只认已知
  /// 链接字段与键名含 url/link/href/api/path/uri 的链接类字段
  /// （含嵌套，祖先键是链接类时子值同档；封面/图片类键子树
  /// 排除）。简介等非链接字段里嵌的网址不当书链接，键名不像
  /// 链接的靠请求链接兜底。迭代式全量扫描 extra，不设深度/
  /// 节点上限（循环引用用 identity 集断开）。相对地址按扩展
  /// homepage/baseUrl/url 补全。其次 id 本身是 http 链接；都
  /// 取不到时如实显示实际标识/id 并标注，不编造网址。发现不
  /// 显示链接（失败展开 raw 时网址遮蔽，见 [_maskDiscoverLinks]）。
  static String _linkText(
    String id,
    Map<String, dynamic> extra, {
    String? baseUrl,
  }) {
    const knownKeys = {
      'url',
      'link',
      'href',
      'detailurl',
      'bookurl',
      'chapterurl',
      'contenturl',
      'apiurl',
      'sourceurl',
    };
    const imageTokens = {
      'cover',
      'image',
      'img',
      'avatar',
      'poster',
      'thumb',
      'thumbnail',
      'icon',
      'pic',
      'photo',
      'banner',
      'logo',
    };
    const linkTokens = {
      'url',
      'urls',
      'link',
      'links',
      'href',
      'api',
      'apis',
      'path',
      'paths',
      'uri',
      'uris',
    };

    List<String> keyTokens(String key) {
      final spaced = key.replaceAllMapped(
        RegExp(r'(?<=[a-z0-9])(?=[A-Z])'),
        (_) => ' ',
      );
      return [
        for (final t in spaced.toLowerCase().split(RegExp(r'[^a-z0-9]+')))
          if (t.isNotEmpty) t,
      ];
    }

    bool isImageValue(String text) {
      // 只看首个空白前的片段判后缀，避免长文本全量处理。
      var end = text.length;
      for (var i = 0; i < text.length; i++) {
        final c = text.codeUnitAt(i);
        if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
          end = i;
          break;
        }
      }
      final path = text.substring(0, end).split(RegExp(r'[?#]')).first;
      return RegExp(
        r'\.(jpg|jpeg|png|gif|webp|avif|bmp|svg|ico)$',
        caseSensitive: false,
      ).hasMatch(path);
    }

    int? tierOfKey(String key) {
      final normalized = key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      if (knownKeys.contains(normalized)) return 0;
      if (keyTokens(key).any(linkTokens.contains)) return 1;
      return null;
    }

    // 候选按优先级分两档收集（档内保持扫描顺序）。
    final tiers = <List<String>>[[], []];
    String? identifier;
    final seenContainers = Set<Object>.identity();
    // 栈帧：(值, 本键档位或祖先档位)。子条目逆序入栈保序。
    final stack = <(Object?, int?)>[(extra, null)];
    while (stack.isNotEmpty) {
      final (value, inheritedTier) = stack.removeLast();
      if (value is Map) {
        if (!seenContainers.add(value)) continue;
        final entries = value.entries.toList();
        for (var i = entries.length - 1; i >= 0; i--) {
          final key = '${entries[i].key}';
          if (keyTokens(key).any(imageTokens.contains)) continue;
          final own = tierOfKey(key);
          final tier = own == null
              ? inheritedTier
              : (inheritedTier == null || own < inheritedTier
                    ? own
                    : inheritedTier);
          stack.add((entries[i].value, tier));
        }
        continue;
      }
      if (value is List) {
        if (!seenContainers.add(value)) continue;
        for (var i = value.length - 1; i >= 0; i--) {
          stack.add((value[i], inheritedTier));
        }
        continue;
      }
      if (value == null || inheritedTier == null) continue;
      final text = '$value'.trim();
      if (text.isEmpty || isImageValue(text)) continue;
      if (inheritedTier == 0) identifier ??= text;
      tiers[inheritedTier].add(text);
    }

    String? extractHttp(String text) {
      // indexOf 线性查找，不对长文本跑正则；字段本身是链接时
      // 首个空白前即完整链接，不会被截断漏掉。
      var start = -1;
      final httpAt = text.indexOf('http://');
      final httpsAt = text.indexOf('https://');
      if (httpAt >= 0 && httpsAt >= 0) {
        start = httpAt < httpsAt ? httpAt : httpsAt;
      } else {
        start = httpAt >= 0 ? httpAt : httpsAt;
      }
      if (start < 0) return null;
      var end = text.length;
      const delimiters = ' \t\n\r"<>\\)]}，。；、';
      for (var i = start; i < text.length; i++) {
        if (delimiters.contains(text[i])) {
          end = i;
          break;
        }
      }
      var url = text.substring(start, end);
      while (url.endsWith('.') || url.endsWith(',') || url.endsWith(';')) {
        url = url.substring(0, url.length - 1);
      }
      if (url.isEmpty || isImageValue(url)) return null;
      return resolveExtensionOpenUrl(url, baseUrl: baseUrl) != null
          ? url
          : null;
    }

    String? resolveCandidate(String text) {
      final embedded = extractHttp(text);
      if (embedded != null) return embedded;
      // 相对地址：无空白、像路径，按 homepage/baseUrl/url 补全。
      if (text.length > 4096 || RegExp(r'\s').hasMatch(text)) return null;
      final looksRelative =
          text.startsWith('/') ||
          text.startsWith('./') ||
          text.startsWith('../') ||
          text.contains('/') ||
          RegExp(r'\.[a-zA-Z]{2,5}([?#]|$)').hasMatch(text);
      if (!looksRelative) return null;
      final resolved = resolveExtensionOpenUrl(text, baseUrl: baseUrl);
      if (resolved == null || isImageValue(resolved.toString())) return null;
      return resolved.toString();
    }

    for (final tier in tiers) {
      for (final candidate in tier) {
        final resolved = resolveCandidate(candidate);
        if (resolved != null) return resolved;
      }
    }
    final trimmedId = id.trim();
    if (trimmedId.startsWith('http://') || trimmedId.startsWith('https://')) {
      return trimmedId;
    }
    if (identifier != null) return '标识：$identifier（非 http 链接）';
    return 'id：$id（无 http 链接）';
  }

  static bool _isHttpLinkText(String text) =>
      text.startsWith('http://') || text.startsWith('https://');

  static String _itemLinkText(ExtensionItem item, {String? baseUrl}) =>
      _linkText(item.id, item.extra, baseUrl: baseUrl);

  static String _chapterLinkText(ExtensionChapter chapter, {String? baseUrl}) =>
      _linkText(chapter.id, chapter.extra, baseUrl: baseUrl);

  /// 发现不显示链接严格化（batch264，风险清零后）：发现步失败
  /// 展开的原始返回/原始响应/日志里一切网址形态统一遮蔽——
  /// http/https（含 JSON 转义与 URL 编码）、协议相对 //host、
  /// www.、任意域名/路径（不挑顶级域名，.museum/.internal/
  /// 自造后缀都遮）、IP:端口/路径。版本号（1.2.3）、小数、
  /// 无路径文件名（file.txt）不误遮：无协议域名须带路径或
  /// 端口才遮，末段须为至少两字母。
  static String _maskDiscoverLinks(String line) {
    const mask = '【发现链接已隐藏】';
    const tail = r'[^\s"<>\]\)\}，。；、]*';
    var masked = line.replaceAll(
      RegExp(r'https?:\\{0,2}/\\{0,2}/' + tail),
      mask,
    );
    masked = masked.replaceAll(
      RegExp(r'https?%3A%2F%2F' + tail, caseSensitive: false),
      mask,
    );
    // 协议相对 //host/path 与 www.host[/path]。
    masked = masked.replaceAll(
      RegExp(
        r'(?<![\w:])//[a-zA-Z0-9\-._~%]+(?::\d+)?(?:\\{0,2}/' + tail + r')?',
      ),
      mask,
    );
    masked = masked.replaceAll(
      RegExp(r'\bwww\.[a-zA-Z0-9\-._~%]+(?::\d+)?(?:\\{0,2}/' + tail + r')?'),
      mask,
    );
    // IP:端口[/路径] 与 IP/路径。
    masked = masked.replaceAll(
      RegExp(
        r'\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+(?:\\{0,2}/' +
            tail +
            r')?|\\{0,2}/' +
            tail +
            r')',
      ),
      mask,
    );
    // 任意域名/路径或域名:端口[/路径]（含 JSON 转义斜杠与
    // URL 编码斜杠形态），末段至少两字母，不挑顶级域名。
    masked = masked.replaceAll(
      RegExp(
        r'\b(?:[a-zA-Z0-9\-_]+\.)+[a-zA-Z]{2,}(?::\d+(?:(?:\\{0,2}/|%2F)' +
            tail +
            r')?|(?:\\{0,2}/|%2F)' +
            tail +
            r')',
        caseSensitive: false,
      ),
      mask,
    );
    return masked;
  }

  /// 调试/检验共用候选口径（batch264）：详情/目录/正文只测
  /// 前两本，搜索优先、发现补位，同 id+书名去重。
  static List<ExtensionItem> _firstTwoCandidates(
    List<ExtensionItem>? searched,
    List<ExtensionItem>? explored,
  ) {
    final candidates = <ExtensionItem>[];
    final seen = <String>{};
    for (final item in [...?searched, ...?explored]) {
      if (!seen.add('${item.id}\n${item.title}')) continue;
      candidates.add(item);
      if (candidates.length >= 2) break;
    }
    return candidates;
  }

  /// 调试/检验共用空结果口径（batch264）：音视频地址全空判空
  /// （url/dataBase64/webview 任一有值不算空，同批量校验旧口径）。
  static bool _audioContentEmpty(AudioContent a) =>
      (a.url ?? '').isEmpty &&
      (a.dataBase64 ?? '').isEmpty &&
      (a.webviewUrl ?? '').isEmpty &&
      (a.webviewHtml ?? '').isEmpty;

  static bool _videoContentEmpty(VideoContent v) =>
      (v.url ?? '').isEmpty &&
      (v.dataBase64 ?? '').isEmpty &&
      (v.webviewUrl ?? '').isEmpty &&
      (v.webviewHtml ?? '').isEmpty &&
      (v.fallbackHtml ?? '').isEmpty;

  /// 终端页全链调试（batch264 简化）：搜索 → 发现先列第一页
  /// 结果数与前 20 本（名字/作者/分类，搜索带链接、发现不带），
  /// 详情/目录/正文只测前两本（搜索优先、发现补位，同 id+书名
  /// 去重）并显示链接行。成功步只显示简化结果行，原始返回/
  /// HTTP 原始响应/全量日志默认折叠不刷屏；失败步（抛错或空
  /// 结果）展开原始返回与原始响应定位。空结果算失败（搜索/
  /// 发现 0 本、目录无非卷章节、漫画 0 页、音视频地址空、
  /// 小说正文空），与批量校验同口径；发现未声明 categories
  /// 跳过不算失败。返回 (passed, total)，total 为实际执行步数
  /// （搜索+发现+每本详情/目录/正文，满分 8）。
  Future<({int passed, int total})> debugExtension(
    InstalledExtension ext,
    String keyword, {
    required void Function(String line) onLine,
  }) async {
    final runtime = runtimeFor(ext);
    final baseUrl = extensionBaseUrlOf(ext.config);
    var passed = 0;
    var total = 0;
    final overall = Stopwatch()..start();
    // 逐阶段原始响应（batch257 捕获、batch264 折叠）：调试期
    // 捕获每步 HTTP 原始响应与函数原始返回，成功步不打印、
    // 失败步展开定位解析问题。
    runtime.beginRawCapture();
    onLine(
      '开始调试《${ext.config.name}》${ext.config.version.isEmpty ? '未标版本' : 'v${ext.config.version}'}'
      '（${ext.config.id}），关键词「$keyword」',
    );

    String rawValueExcerpt(Object? value) {
      String text;
      try {
        Object? encodable(Object? v) {
          if (v == null || v is num || v is bool || v is String) return v;
          if (v is List) return [for (final e in v) encodable(e)];
          if (v is Map) {
            return {for (final e in v.entries) '${e.key}': encodable(e.value)};
          }
          try {
            return encodable((v as dynamic).toJson());
          } catch (_) {
            return '$v';
          }
        }

        text = value is String ? value : jsonEncode(encodable(value));
      } catch (_) {
        text = '$value';
      }
      const cap = 3000;
      return text.length > cap
          ? '${text.substring(0, cap)}…（共 ${text.length} 字符，已截断）'
          : text;
    }

    Future<T?> step<T>(
      String label,
      Future<T> Function() run,
      String Function(T value) describe, {
      String? Function(T value)? emptyReason,
      // 发现步严格不显示链接：本步所有输出（结果/原始返回/
      // 原始响应/日志/错误）网址统一遮蔽。
      bool hideLinks = false,
      // 条目链接取不到 http 时补本步实际请求链接（去重最多
      // 3 条，标注「请求链接」与条目链接区分）；发现步不补。
      bool Function(T value)? requestLinksWhen,
      bool requestLinksOnError = false,
    }) async {
      total++;
      final logBefore = runtime.logs.length;
      final rawBefore = runtime.rawResponses.length;
      final sw = Stopwatch()..start();
      void emit(String line) =>
          onLine(hideLinks ? _maskDiscoverLinks(line) : line);
      emit('▶ $label …');

      void printRequestLinks() {
        if (hideLinks) return;
        final urls = <String>[];
        final raws = runtime.rawResponses;
        for (var i = rawBefore; i < raws.length; i++) {
          if (!urls.contains(raws[i].url)) urls.add(raws[i].url);
        }
        if (urls.isEmpty) {
          emit('  请求链接：无（本步未捕获 HTTP 请求）');
          return;
        }
        for (final url in urls.take(3)) {
          emit('  请求链接：$url');
        }
        if (urls.length > 3) {
          emit('  请求链接：…其余 ${urls.length - 3} 条未列出');
        }
      }

      // 失败步展开：原始响应（状态/头/正文摘录，Cookie 脱敏）
      // + 本步运行时日志全量。成功步折叠不刷屏，只留关键日志
      // （失败/异常/丢弃/警告类），常规函数返回行不打印。
      void printRawAndLogs({required bool failed}) {
        if (failed) {
          final raws = runtime.rawResponses;
          for (var i = rawBefore; i < raws.length; i++) {
            final raw = raws[i];
            emit(
              '  原始响应 ${raw.method} ${raw.url} → ${raw.status}'
              '（${raw.bodyBytes} 字节${raw.truncated ? '，正文摘录已截断' : ''}）',
            );
            raw.headers.forEach((name, value) {
              emit('    $name: $value');
            });
            for (final line in raw.bodyExcerpt.split('\n')) {
              emit('    $line');
            }
          }
        }
        final logs = runtime.logs;
        for (var i = logBefore; i < logs.length; i++) {
          final message = logs[i].message;
          final keyLog =
              message.contains('失败') ||
              message.contains('异常') ||
              message.contains('丢弃') ||
              message.contains('警告') ||
              message.contains('错误') ||
              message.contains('无法') ||
              message.contains('熔断') ||
              message.contains('未捕获');
          if (failed || keyLog) emit('  日志：$message');
        }
      }

      try {
        final value = await run();
        sw.stop();
        final described = describe(value).split('\n');
        final empty = emptyReason?.call(value);
        if (empty != null) {
          // 空结果算失败（batch264，与批量校验同口径）：不计
          // passed，展开原始返回/响应；value 仍返回供后续链
          // （一边空另一边有条目时照跑）。
          emit('✗ $label 失败（${sw.elapsedMilliseconds}ms）：空结果：$empty');
          for (final extra in described.skip(1)) {
            emit(extra);
          }
          if (requestLinksWhen?.call(value) ?? false) printRequestLinks();
          emit('  原始返回：${rawValueExcerpt(value)}');
          printRawAndLogs(failed: true);
          return value;
        }
        passed++;
        emit('✓ $label 通过（${sw.elapsedMilliseconds}ms）：${described.first}');
        for (final extra in described.skip(1)) {
          emit(extra);
        }
        if (requestLinksWhen?.call(value) ?? false) printRequestLinks();
        printRawAndLogs(failed: false);
        return value;
      } catch (e, stack) {
        sw.stop();
        emit('✗ $label 失败（${sw.elapsedMilliseconds}ms）：$e');
        final frames = stack
            .toString()
            .split('\n')
            .where((l) => l.trim().isNotEmpty)
            .take(5);
        for (final frame in frames) {
          emit('    $frame');
        }
        if (requestLinksOnError) printRequestLinks();
        printRawAndLogs(failed: true);
        return null;
      }
    }

    // batch264：搜索/发现只列第一页前 20 本的名字/作者/分类，
    // 超出部分只报余数，不把整页结果刷满面板。
    String describeItems(
      List<ExtensionItem> items, {
      String? fallbackCategory,
      bool withLinks = false,
    }) {
      if (items.isEmpty) return '第一页 0 本';
      String categoryOf(ExtensionItem item) {
        final kind = item.kind?.trim() ?? '';
        if (kind.isNotEmpty) return kind;
        if (item.tags.isNotEmpty) return item.tags.join('、');
        final fallback = fallbackCategory?.trim() ?? '';
        if (fallback.isNotEmpty) return fallback;
        final source = item.sourceName?.trim() ?? '';
        return source.isEmpty ? '未分类' : source;
      }

      final lines = <String>[
        '第一页 ${items.length} 本'
            '${items.length > 20 ? '，列出前 20 本' : ''}',
      ];
      final shown = items.take(20).toList();
      for (var i = 0; i < shown.length; i++) {
        final item = shown[i];
        final author = item.author?.trim() ?? '';
        lines.add(
          '  ${i + 1}. 《${item.title}》'
          ' 作者：${author.isEmpty ? '未知' : author}'
          ' 分类：${categoryOf(item)}',
        );
        // 搜索每本带链接行；发现不带链接（用户定版）。
        if (withLinks)
          lines.add('     链接：${_itemLinkText(item, baseUrl: baseUrl)}');
      }
      if (items.length > shown.length) {
        lines.add('  …其余 ${items.length - shown.length} 本未列出');
      }
      return lines.join('\n');
    }

    // 目录描述 + 链接行：该书链接与首个非卷章节链接。
    String describeChapters(
      List<ExtensionChapter> chapters,
      ExtensionItem item,
    ) {
      final real = chapters.where((c) => !c.isVolume).toList();
      final lines = <String>[
        chapters.isEmpty
            ? '返回 0 章'
            : '返回 ${chapters.length} 章，首章「${chapters.first.title}」，'
                  '末章「${chapters.last.title}」',
        '  链接：${_itemLinkText(item, baseUrl: baseUrl)}',
        if (real.isNotEmpty)
          '  首章链接：${_chapterLinkText(real.first, baseUrl: baseUrl)}',
      ];
      return lines.join('\n');
    }

    // 条目/章节链接取不到 http 时该步补请求链接（batch264）。
    bool itemNeedsRequest(ExtensionItem item) =>
        !_isHttpLinkText(_itemLinkText(item, baseUrl: baseUrl));
    bool chapterNeedsRequest(ExtensionChapter chapter) =>
        !_isHttpLinkText(_chapterLinkText(chapter, baseUrl: baseUrl));
    bool chaptersNeedRequest(
      List<ExtensionChapter> chapters,
      ExtensionItem item,
    ) {
      if (itemNeedsRequest(item)) return true;
      final real = chapters.where((c) => !c.isVolume).firstOrNull;
      return real != null && chapterNeedsRequest(real);
    }

    // 调试前缀（batch255）：链接=详情、++链接=目录、--链接=正文、
    // 标题::链接=发现条目；普通词走下方全链搜索。
    final debugInput = ExtensionDebugInput.parse(keyword);
    if (debugInput.mode != ExtensionDebugMode.search) {
      final target = ExtensionItem(
        id: debugInput.value,
        title: debugInput.title ?? debugInput.value,
        extra: {'url': debugInput.value},
      );
      onLine('调试模式：${debugInput.mode.name} ${debugInput.value}');
      if (debugInput.mode == ExtensionDebugMode.detail ||
          debugInput.mode == ExtensionDebugMode.discover) {
        await step(
          '详情 getDetail(${target.title})',
          () => getDetail(ext, target),
          (d) =>
              '《${d.title}》作者 ${d.author ?? '未知'}\n'
              '  链接：${_itemLinkText(d, baseUrl: baseUrl)}',
          requestLinksWhen: itemNeedsRequest,
          requestLinksOnError: itemNeedsRequest(target),
        );
      } else if (debugInput.mode == ExtensionDebugMode.chapters) {
        await step(
          '目录 getChapters(${target.title})',
          () => getChapters(ext, target),
          (cs) => describeChapters(cs, target),
          emptyReason: (cs) =>
              cs.where((c) => !c.isVolume).isEmpty ? '目录 0 章（无非卷章节）' : null,
          requestLinksWhen: (cs) => chaptersNeedRequest(cs, target),
          requestLinksOnError: itemNeedsRequest(target),
        );
      } else {
        final chapters = await step(
          '目录 getChapters(${target.title})',
          () => getChapters(ext, target),
          (cs) => describeChapters(cs, target),
          emptyReason: (cs) =>
              cs.where((c) => !c.isVolume).isEmpty ? '目录 0 章（无非卷章节）' : null,
          requestLinksWhen: (cs) => chaptersNeedRequest(cs, target),
          requestLinksOnError: itemNeedsRequest(target),
        );
        final first = chapters?.where((c) => !c.isVolume).firstOrNull;
        if (first == null) {
          onLine('－ 正文跳过：目录为空或只有卷标题');
        } else {
          await step(
            '正文 getContent(「${first.title}」)',
            () => getContent(ext, first, target),
            (text) =>
                '正文 ${text.length} 字\n'
                '  章节链接：${_chapterLinkText(first, baseUrl: baseUrl)}',
            emptyReason: (text) => text.trim().isEmpty ? '小说正文为空' : null,
            requestLinksWhen: (_) => chapterNeedsRequest(first),
            requestLinksOnError: chapterNeedsRequest(first),
          );
        }
      }
      overall.stop();
      runtime.endRawCapture();
      onLine('调试结束：$passed/$total 步通过，总耗时 ${overall.elapsedMilliseconds}ms');
      return (passed: passed, total: total);
    }

    final searched = await step(
      '搜索 search("$keyword", 1)',
      () => search(ext, keyword, 1),
      (items) => describeItems(items, withLinks: true),
      emptyReason: (items) => items.isEmpty ? '搜索 0 本' : null,
      // 任一本链接取不到 http 就补本步请求链接；搜索抛错时
      // 无条目可判，也补请求链接定位实际接口。
      requestLinksWhen: (items) => items.any(itemNeedsRequest),
      requestLinksOnError: true,
    );

    List<ExtensionItem>? explored;
    final categories = ext.config.categories;
    if (categories.isEmpty) {
      onLine('－ 发现 explore 跳过：config 未声明 categories');
    } else {
      final first = categories.first;
      final leaf = first.children.isNotEmpty ? first.children.first : first;
      explored = await step(
        '发现 explore("${leaf.id}", {}, 1)（${leaf.title}）',
        () => explore(ext, leaf.id, const {}, 1),
        // 发现只列名字/作者/分类，不带链接（用户定版）。
        (items) => describeItems(items, fallbackCategory: leaf.title),
        emptyReason: (items) => items.isEmpty ? '发现 0 本' : null,
        // 发现严格不显示链接：失败展开 raw/日志网址遮蔽。
        hideLinks: true,
      );
    }

    // batch264：详情/目录/正文只测前两本（与检验共用口径）。
    final candidates = _firstTwoCandidates(searched, explored);
    if (candidates.isEmpty) {
      onLine('－ 详情/目录/正文跳过：搜索与发现都没有返回条目，无从继续');
    } else {
      onLine(
        '详情/目录/正文只测前 ${candidates.length} 本：'
        '${candidates.map((i) => '《${i.title}》').join('、')}',
      );
      for (var index = 0; index < candidates.length; index++) {
        final item = candidates[index];
        final nth = '（第${index + 1}本）';
        final detail = await step(
          '详情 getDetail(《${item.title}》)$nth',
          () => getDetail(ext, item),
          (d) =>
              '《${d.title}》作者 ${d.author ?? '未知'}'
              '${d.latest == null ? '' : '，最新 ${d.latest}'}'
              '${d.intro == null || d.intro!.isEmpty ? '，无简介' : '，简介 ${d.intro!.length} 字'}'
              '\n  链接：${_itemLinkText(d, baseUrl: baseUrl)}',
          requestLinksWhen: itemNeedsRequest,
          requestLinksOnError: itemNeedsRequest(item),
        );
        final target = detail ?? item;
        final chapters = await step(
          '目录 getChapters(《${target.title}》)$nth',
          () => getChapters(ext, target),
          (cs) => describeChapters(cs, target),
          emptyReason: (cs) =>
              cs.where((c) => !c.isVolume).isEmpty ? '目录 0 章（无非卷章节）' : null,
          requestLinksWhen: (cs) => chaptersNeedRequest(cs, target),
          requestLinksOnError: itemNeedsRequest(target),
        );
        final firstChapter = chapters?.where((c) => !c.isVolume).firstOrNull;
        if (firstChapter == null) {
          onLine('－ 正文 getContent 跳过$nth：目录为空或只有卷标题');
          continue;
        }
        final debugType = effectiveBookType(ext, target);
        final contentLabel = '正文 getContent(「${firstChapter.title}」)$nth';
        if (debugType == 'audio') {
          await step(
            contentLabel,
            () => getAudioContent(ext, firstChapter, target),
            (a) =>
                '音频 ${a.format ?? '未知格式'}\n'
                '  章节链接：${_chapterLinkText(firstChapter, baseUrl: baseUrl)}\n'
                '  播放链接：${a.url ?? a.webviewUrl ?? (a.dataBase64 == null ? '无' : '解密字节（dataBase64）')}',
            emptyReason: (a) => _audioContentEmpty(a) ? '音频地址为空' : null,
            requestLinksWhen: (_) => chapterNeedsRequest(firstChapter),
            requestLinksOnError: chapterNeedsRequest(firstChapter),
          );
        } else if (debugType == 'video') {
          await step(
            contentLabel,
            () => getVideoContent(ext, firstChapter, target),
            (v) =>
                '视频 ${v.format ?? '未知格式'}\n'
                '  章节链接：${_chapterLinkText(firstChapter, baseUrl: baseUrl)}\n'
                '  播放链接：${v.url ?? v.webviewUrl ?? (v.dataBase64 == null ? '无' : '解密字节（dataBase64）')}',
            emptyReason: (v) => _videoContentEmpty(v) ? '视频地址为空' : null,
            requestLinksWhen: (_) => chapterNeedsRequest(firstChapter),
            requestLinksOnError: chapterNeedsRequest(firstChapter),
          );
        } else if (debugType == 'comic') {
          await step(
            contentLabel,
            () => getComicImages(ext, firstChapter, target),
            (images) =>
                '${images.isEmpty ? '漫画 0 页' : '漫画 ${images.length} 页'}'
                '\n  章节链接：${_chapterLinkText(firstChapter, baseUrl: baseUrl)}'
                '${images.isEmpty ? '' : '\n  首图链接：${images.first.url}'}',
            emptyReason: (images) => images.isEmpty ? '漫画 0 页' : null,
            requestLinksWhen: (_) => chapterNeedsRequest(firstChapter),
            requestLinksOnError: chapterNeedsRequest(firstChapter),
          );
        } else {
          await step(
            contentLabel,
            () => getContent(ext, firstChapter, target),
            (text) {
              final preview = text.replaceAll(RegExp(r'\s+'), ' ').trim();
              return '正文 ${text.length} 字：'
                  '${preview.length > 80 ? '${preview.substring(0, 80)}…' : preview}'
                  '\n  章节链接：${_chapterLinkText(firstChapter, baseUrl: baseUrl)}';
            },
            emptyReason: (text) => text.trim().isEmpty ? '小说正文为空' : null,
            requestLinksWhen: (_) => chapterNeedsRequest(firstChapter),
            requestLinksOnError: chapterNeedsRequest(firstChapter),
          );
        }
      }
    }

    overall.stop();
    runtime.endRawCapture();
    onLine('调试结束：$passed/$total 步通过，总耗时 ${overall.elapsedMilliseconds}ms');
    return (passed: passed, total: total);
  }

  // ---- 批量校验（扩展管理红绿标记，batch162） ----

  /// 脚本指纹：FNV-1a 32 位 + 长度，跨进程稳定；脚本改一字
  /// 指纹就变，旧校验结果不再显示。
  static String scriptFingerprint(String script) {
    var hash = 0x811c9dc5;
    for (final unit in script.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return '${script.length}-${hash.toRadixString(16)}';
  }

  /// 读取已落盘的校验结果，只保留与当前脚本指纹一致的。
  Future<Map<String, ExtensionValidationResult>> validationResults(
    List<InstalledExtension> extensions,
  ) async {
    final raw = await repository.getSetting(validationSettingKey);
    if (raw == null || raw.isEmpty) return const {};
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const {};
    }
    if (decoded is! Map) return const {};
    final out = <String, ExtensionValidationResult>{};
    for (final ext in extensions) {
      final result = ExtensionValidationResult.fromJson(decoded[ext.config.id]);
      if (result != null &&
          result.scriptFingerprint == scriptFingerprint(ext.script)) {
        out[ext.config.id] = result;
      }
    }
    return out;
  }

  Future<void> saveValidationResult(
    InstalledExtension ext,
    ExtensionValidationResult result,
  ) async {
    final raw = await repository.getSetting(validationSettingKey);
    var map = <String, dynamic>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) map = decoded.cast<String, dynamic>();
      } catch (_) {}
    }
    map[ext.config.id] = result.toJson();
    await repository.setSetting(validationSettingKey, jsonEncode(map));
  }

  /// 全链校验一个扩展（普通扩展与扩展+同一套，batch264 与
  /// 终端调试对齐）：搜索/发现第一页、详情/目录/正文测前两本
  /// （搜索优先、发现补位、去重同调试），空结果算失效（搜索/
  /// 发现 0 本、目录无非卷章节、漫画 0 页、音视频地址空、
  /// 小说正文空），发现未声明 categories 跳过不算失败。任一
  /// 步失败即红，message 写明失败步与对应链接（搜索/详情/
  /// 目录/正文，取不到 http 显示实际 id 标注；发现不带链接）。
  /// 搜索与发现互相独立，一边失败另一边照跑。
  /// 整体 [timeout] 未跑完判失效超时（底层调用继续跑完但结果
  /// 不再采用）；缺省 90→150 秒：测前两本步数 5→8（+60%），
  /// 超时同比例放宽避免批量校验大面积超时误报，代价是失效
  /// 扩展占并发槽更久（批量 3 并发）。
  Future<ExtensionValidationResult> validateExtension(
    InstalledExtension ext, {
    String keyword = '我的',
    Duration timeout = const Duration(seconds: 150),
  }) {
    final fingerprint = scriptFingerprint(ext.script);
    final completer = Completer<ExtensionValidationResult>();
    final fuse = Zone.root.run(
      () => Timer(timeout, () {
        if (!completer.isCompleted) {
          completer.complete(
            ExtensionValidationResult(
              ok: false,
              message: '校验超时（${timeout.inSeconds} 秒未跑完全链）',
              checkedAt: DateTime.now().millisecondsSinceEpoch,
              scriptFingerprint: fingerprint,
            ),
          );
        }
      }),
    );
    _validateExtensionChain(ext, keyword, fingerprint).then(
      (result) {
        fuse.cancel();
        if (!completer.isCompleted) completer.complete(result);
      },
      onError: (Object e) {
        fuse.cancel();
        if (!completer.isCompleted) {
          completer.complete(
            ExtensionValidationResult(
              ok: false,
              message: '校验异常：$e',
              checkedAt: DateTime.now().millisecondsSinceEpoch,
              scriptFingerprint: fingerprint,
            ),
          );
        }
      },
    );
    return completer.future;
  }

  Future<ExtensionValidationResult> _validateExtensionChain(
    InstalledExtension ext,
    String keyword,
    String fingerprint,
  ) async {
    final baseUrl = extensionBaseUrlOf(ext.config);
    final failures = <String>[];
    final notes = <String>[];
    ExtensionValidationResult done() => ExtensionValidationResult(
      ok: failures.isEmpty,
      message: failures.isEmpty
          ? notes.toSet().join(' · ')
          : failures.join('；'),
      checkedAt: DateTime.now().millisecondsSinceEpoch,
      scriptFingerprint: fingerprint,
      failureLabel: failures.isEmpty
          ? null
          : ExtensionEcosystem.classifyFailure(failures.join('；')),
    );

    List<ExtensionItem>? searched;
    try {
      searched = await search(ext, keyword, 1);
      if (searched.isEmpty) {
        failures.add('搜索无结果（关键词「$keyword」，无返回链接）');
      } else {
        notes.add('搜索 ${searched.length} 条');
      }
    } catch (e) {
      failures.add('搜索失败：$e（关键词「$keyword」，无返回链接）');
    }

    List<ExtensionItem>? explored;
    final categories = ext.config.categories;
    if (categories.isNotEmpty) {
      final first = categories.first;
      final leaf = first.children.isNotEmpty ? first.children.first : first;
      try {
        explored = await explore(ext, leaf.id, const {}, 1);
        if (explored.isEmpty) {
          // 发现失败不带链接（用户定版）。
          failures.add('发现无结果');
        } else {
          notes.add('发现 ${explored.length} 条');
        }
      } catch (e) {
        failures.add('发现失败：${_maskDiscoverLinks('$e')}');
      }
    }

    final candidates = _firstTwoCandidates(searched, explored);
    if (candidates.isEmpty) {
      failures.add('无条目可验详情/目录/正文');
      return done();
    }

    for (var index = 0; index < candidates.length; index++) {
      final item = candidates[index];
      final nth = '第${index + 1}本《${item.title}》';
      var detail = item;
      try {
        detail = await getDetail(ext, item);
      } catch (e) {
        failures.add(
          '详情失败（$nth）：$e 链接：${_itemLinkText(item, baseUrl: baseUrl)}',
        );
      }

      List<ExtensionChapter> chapters = const [];
      try {
        chapters = await getChapters(ext, detail);
        final real = chapters.where((c) => !c.isVolume).length;
        if (real == 0) {
          failures.add(
            '目录为空（$nth） 链接：${_itemLinkText(detail, baseUrl: baseUrl)}',
          );
        } else {
          notes.add('目录 $real 章');
        }
      } catch (e) {
        failures.add(
          '目录失败（$nth）：$e 链接：${_itemLinkText(detail, baseUrl: baseUrl)}',
        );
      }

      final firstChapter = chapters.where((c) => !c.isVolume).firstOrNull;
      if (firstChapter == null) continue;
      final chapterLink = _chapterLinkText(firstChapter, baseUrl: baseUrl);
      final type = effectiveBookType(ext, detail);
      try {
        if (type == 'audio') {
          final audio = await getAudioContent(ext, firstChapter, detail);
          if (_audioContentEmpty(audio)) {
            failures.add('音频地址为空（$nth） 章节链接：$chapterLink');
          } else {
            notes.add('音频地址正常');
          }
        } else if (type == 'video') {
          final video = await getVideoContent(ext, firstChapter, detail);
          if (_videoContentEmpty(video)) {
            failures.add('视频地址为空（$nth） 章节链接：$chapterLink');
          } else {
            notes.add('视频地址正常');
          }
        } else if (type == 'comic') {
          final images = await getComicImages(ext, firstChapter, detail);
          if (images.isEmpty) {
            failures.add('漫画图片为空（$nth） 章节链接：$chapterLink');
          } else {
            notes.add('漫画 ${images.length} 页');
          }
        } else {
          final text = await getContent(ext, firstChapter, detail);
          if (text.trim().isEmpty) {
            failures.add('正文为空（$nth） 章节链接：$chapterLink');
          } else {
            notes.add('正文 ${text.length} 字');
          }
        }
      } catch (e) {
        failures.add('正文失败（$nth）：$e 章节链接：$chapterLink');
      }
    }
    return done();
  }

  // ---- 书架 ----

  static String shelfBookId(String extensionId, String itemId) =>
      'ext:$extensionId:$itemId';

  /// 加入书架：统一模型下仅把成员标记 onShelf 置 true（记录
  /// 与预览共用同一条路径），并下载封面落库。
  Future<String> addToShelf(
    InstalledExtension ext,
    ExtensionItem item,
    List<ExtensionChapter> chapters,
  ) => _upsertBook(ext, item, chapters, onShelf: true);

  /// 未入架预览：建/刷新同一书籍记录供目录与阅读器使用，
  /// onShelf 保持 false（已入架则保持 true），不进书架列表、
  /// 不下载封面、不发 shelf.add。点开始阅读/目录走此路径，
  /// 绝不自动入架。
  Future<String> ensurePreviewBook(
    InstalledExtension ext,
    ExtensionItem item,
    List<ExtensionChapter> chapters,
  ) async {
    final bookId = shelfBookId(ext.config.id, item.id);
    final keepShelf = await isOnShelf(ext.config.id, item.id);
    return _upsertBook(
      ext,
      item,
      chapters,
      onShelf: keepShelf,
      bookIdParam: bookId,
    );
  }

  Future<String> _upsertBook(
    InstalledExtension ext,
    ExtensionItem item,
    List<ExtensionChapter> chapters, {
    required bool onShelf,
    String? bookIdParam,
  }) async {
    final bookId = bookIdParam ?? shelfBookId(ext.config.id, item.id);
    // 覆盖元数据前先读旧封面 URL，判断是否需要重新下载。只读
    // 小 item 键，不解码含全部章节的 ext_book 大 meta。
    String? previousCover;
    final itemJson = jsonEncode(item.toJson());
    final previousItemJson = await repository.getSetting(itemKey(bookId));
    if (previousItemJson != null) {
      try {
        final prev = (jsonDecode(previousItemJson) as Map)
            .cast<String, dynamic>();
        previousCover = prev['cover'] as String?;
      } catch (_) {
        previousCover = null;
      }
    }
    if (previousItemJson == null) {
      // 旧数据无小 item 键：解码大 meta 一次取旧封面，之后走小键。
      try {
        final rawMeta = await repository.getSetting(bookMetaKey(bookId));
        if (rawMeta != null) {
          final meta = (jsonDecode(rawMeta) as Map).cast<String, dynamic>();
          previousCover = (meta['item'] as Map?)?['cover'] as String?;
        }
      } catch (_) {
        previousCover = null;
      }
    }
    final itemChanged = previousItemJson != itemJson;
    final previousMarker = await repository.getSetting(shelfMarkerKey(bookId));
    final shelfChanged = previousMarker != (onShelf ? '1' : '0');
    final fingerprint = tocFingerprint(chapters);
    final storedFingerprint = await repository.getSetting(tocKey(bookId));
    final existingBook = await repository.getBook(bookId);
    final bookExists = existingBook != null;
    final db = repository.db;
    final now = DateTime.now().millisecondsSinceEpoch;
    var chaptersUnchanged = bookExists && storedFingerprint == fingerprint;
    await db.transaction(() async {
      await db
          .into(db.books)
          .insertOnConflictUpdate(
            BooksCompanion.insert(
              id: bookId,
              title: item.title,
              author: Value(item.author ?? '佚名'),
              format: 'extension',
              fileName: '${ext.config.name} · ${item.title}',
              totalWords: Value(item.wordCount ?? 0),
              // 加入时间只在新建或预览转入宝藏时刷新；普通详情/
              // 目录刷新不改，避免旧书无故跳到宝藏最前。
              addedAt:
                  (existingBook == null || (onShelf && previousMarker != '1'))
                  ? now
                  : existingBook.addedAt,
            ),
          );
      // 目录未变（打开阅读器/目录的常态）跳过全量删+插：数千章
      // 重写是打开掉帧主因。指纹命中直接跳过；无指纹的旧数据
      // 查元列比对一次，之后走指纹。
      if (chaptersUnchanged) return;
      if (storedFingerprint != null) {
        // 指纹不同即目录变化，不再逐行比对。
      } else {
        final metaQuery = db.selectOnly(db.chapters)
          ..addColumns([
            db.chapters.idx,
            db.chapters.title,
            db.chapters.locator,
            db.chapters.kind,
          ])
          ..where(db.chapters.bookId.equals(bookId))
          ..orderBy([OrderingTerm.asc(db.chapters.idx)]);
        final existingMetas = await metaQuery.get();
        chaptersUnchanged = existingMetas.length == chapters.length;
        if (chaptersUnchanged) {
          for (var i = 0; i < chapters.length; i++) {
            final row = existingMetas[i];
            final c = chapters[i];
            if (row.read(db.chapters.locator) != c.id ||
                row.read(db.chapters.title) != c.title ||
                (row.read(db.chapters.kind) ?? 'chapter') !=
                    (c.isVolume ? 'volume' : 'chapter')) {
              chaptersUnchanged = false;
              break;
            }
          }
        }
        if (chaptersUnchanged) return;
      }
      // 刷新目录时保留已缓存正文（按 locator 对齐）
      final existing = await (db.select(
        db.chapters,
      )..where((t) => t.bookId.equals(bookId))).get();
      final cachedByLocator = {
        for (final c in existing)
          if (c.locator != null && c.blocksJson.isNotEmpty) c.locator!: c,
      };
      // 目录形态变化（新增卷行/章节增删）时，进度/书签/划线的
      // chapterIndex 按旧 locator 对齐到新下标，不错位到别的章。
      // 重复 locator（batch287）：取离旧下标最近的一集，
      // map 后写覆盖会把进度甩到最后一集。
      int? remappedIndex(int oldIndex) {
        final old = existing.where((c) => c.idx == oldIndex).firstOrNull;
        final locator = old?.locator;
        if (locator == null) return null;
        int? best;
        var bestDistance = 1 << 30;
        for (var i = 0; i < chapters.length; i++) {
          if (chapters[i].id != locator) continue;
          final distance = (i - oldIndex).abs();
          if (distance < bestDistance) {
            bestDistance = distance;
            best = i;
          }
        }
        return best;
      }

      final progress = await (db.select(
        db.readingProgresses,
      )..where((t) => t.bookId.equals(bookId))).getSingleOrNull();
      if (progress != null) {
        final mapped = remappedIndex(progress.chapterIndex);
        if (mapped != null && mapped != progress.chapterIndex) {
          await (db.update(db.readingProgresses)
                ..where((t) => t.bookId.equals(bookId)))
              .write(ReadingProgressesCompanion(chapterIndex: Value(mapped)));
        }
      }
      final bookmarkRows = await (db.select(
        db.bookmarks,
      )..where((t) => t.bookId.equals(bookId))).get();
      for (final row in bookmarkRows) {
        final mapped = remappedIndex(row.chapterIndex);
        if (mapped != null && mapped != row.chapterIndex) {
          await (db.update(db.bookmarks)..where((t) => t.id.equals(row.id)))
              .write(BookmarksCompanion(chapterIndex: Value(mapped)));
        }
      }
      final highlightRows = await (db.select(
        db.highlights,
      )..where((t) => t.bookId.equals(bookId))).get();
      for (final row in highlightRows) {
        final mapped = remappedIndex(row.chapterIndex);
        if (mapped != null && mapped != row.chapterIndex) {
          await (db.update(db.highlights)..where((t) => t.id.equals(row.id)))
              .write(HighlightsCompanion(chapterIndex: Value(mapped)));
        }
      }
      await (db.delete(
        db.chapters,
      )..where((t) => t.bookId.equals(bookId))).go();
      await db.batch((batch) {
        for (var i = 0; i < chapters.length; i++) {
          final chapter = chapters[i];
          final cached = cachedByLocator[chapter.id];
          batch.insert(
            db.chapters,
            ChaptersCompanion.insert(
              bookId: bookId,
              idx: i,
              title: chapter.title,
              blocksJson: cached?.blocksJson ?? '',
              wordCount: Value(
                (chapter.wordCount != null && chapter.wordCount! > 0)
                    ? chapter.wordCount!
                    : (cached?.wordCount ?? 0),
              ),
              subtitle: Value(chapter.tocSubtitle),
              locator: Value(chapter.id),
              kind: Value(chapter.isVolume ? 'volume' : 'chapter'),
            ),
          );
        }
      });
    });
    // 大 meta 只在目录/item/成员资格变化时重编码落盘；小标记键
    // 同步维护，listShelf/isOnShelf/详情走小键。
    if (!chaptersUnchanged || itemChanged || shelfChanged) {
      await repository.setSetting(
        bookMetaKey(bookId),
        jsonEncode({
          'extensionId': ext.config.id,
          'type': effectiveBookType(ext, item),
          // 来源地址：API 型章节只是 id 时，原文胶囊显
          // homepage/baseUrl + 章节标识，不空白。
          if (ext.config.homepage != null) 'homepage': ext.config.homepage,
          if ((ext.config.raw['baseUrl'] ?? ext.config.raw['url']) != null)
            'baseUrl': (ext.config.raw['baseUrl'] ?? ext.config.raw['url'])
                .toString(),
          'onShelf': onShelf,
          'item': item.toJson(),
          'chapters': [for (final c in chapters) c.toJson()],
        }),
      );
      _metaCache.remove(bookId);
    }
    if (itemChanged) {
      await repository.setSetting(itemKey(bookId), itemJson);
    }
    if (shelfChanged) {
      await repository.setSetting(shelfMarkerKey(bookId), onShelf ? '1' : '0');
    }
    if (storedFingerprint != fingerprint) {
      await repository.setSetting(tocKey(bookId), fingerprint);
    }
    await repository.setSetting(typeKey(bookId), effectiveBookType(ext, item));
    _rememberBookType(bookId, effectiveBookType(ext, item));
    // 先建 runtime，封面失败日志才能落进扩展日志页可见的 runtime logs。
    runtimeFor(ext);
    final existingCoverId = (await repository.getBook(bookId))?.coverAssetId;
    if (onShelf && (existingCoverId == null || previousCover != item.cover)) {
      await _fetchAndStoreCover(
        bookId: bookId,
        extensionId: ext.config.id,
        coverUrl: item.cover,
        title: item.title,
        decrypt: item.coverDecrypt ?? ext.config.imageDecrypt,
      );
    }
    // shelf.add 只在成员资格真正变为已入架时发；每次打开阅读器
    // 都发既浪费 JS 执行也误导扩展。
    if (onShelf && shelfChanged) {
      await runtimeFor(ext).emit('shelf.add', {'item': item.toJson()});
    }
    // 本次落盘的目录来自刚拉取的 getChapters（扩展详情/
    // 手动刷新/换源/后台刷新），记冷却，进容器不重复拉。
    markTocRefreshed(bookId);
    repository.invalidateBookSessionCache(bookId);
    return bookId;
  }

  // ---- 封面 ----

  static const _coverMaxBytes = 8 * 1024 * 1024;
  static const _coverTimeoutMs = 30000;

  /// 封面相关日志：进对应扩展的 runtime logs（扩展日志页可见），
  /// 同时回调 onLog，不静默吞错。
  void _log(String extensionId, String message) {
    final entry = ExtensionLogEntry(DateTime.now(), extensionId, message);
    final runtime = _runtimes[extensionId];
    if (runtime != null) {
      runtime.logs.add(entry);
      if (runtime.logs.length > 500) {
        runtime.logs.removeRange(0, runtime.logs.length - 500);
      }
    }
    onLog?.call(entry);
  }

  /// 按图片魔数判 mime（jpeg/png/webp/gif），不认则返回 null。
  /// 魔数为准：错误页常带 text/html 甚至伪造 image/* 头，不能只信
  /// Content-Type 把 HTML 存成封面。
  static String? _imageMimeOf(List<int> bytes) {
    bool startsWith(List<int> magic) {
      if (bytes.length < magic.length) return false;
      for (var i = 0; i < magic.length; i++) {
        if (bytes[i] != magic[i]) return false;
      }
      return true;
    }

    if (startsWith(const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
    if (startsWith(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
      return 'image/png';
    }
    if (startsWith('GIF87a'.codeUnits) || startsWith('GIF89a'.codeUnits)) {
      return 'image/gif';
    }
    if (bytes.length >= 12 &&
        startsWith('RIFF'.codeUnits) &&
        String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
      return 'image/webp';
    }
    return null;
  }

  /// 下载封面并落库。无 cover 直接返回 false（非失败）；
  /// 非 http(s) URL、非 200、超 8MB、非图片魔数、网络异常都记
  /// 日志后返回 false，绝不抛错阻断入架/补齐。
  Future<bool> _fetchAndStoreCover({
    required String bookId,
    required String extensionId,
    required String? coverUrl,
    required String title,
    ExtensionImageDecrypt? decrypt,
  }) async {
    final raw = coverUrl?.trim() ?? '';
    if (raw.isEmpty) return false;
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      _log(extensionId, '封面跳过《$title》：cover 不是 http(s) URL（$raw）');
      return false;
    }
    try {
      final response = await _fetchBytes(
        uri,
        timeoutMs: _coverTimeoutMs,
        headers: const {
          'Accept': 'image/jpeg,image/png,image/webp,image/gif,image/*',
        },
      );
      if (response.status != 200) {
        _log(extensionId, '封面下载失败《$title》：HTTP ${response.status}（$uri）');
        return false;
      }
      final bytes = await decryptExtensionImageBytes(
        Uint8List.fromList(response.bodyBytes),
        decrypt,
      );
      if (bytes.isEmpty) {
        _log(extensionId, '封面下载失败《$title》：响应为空（$uri）');
        return false;
      }
      if (bytes.length > _coverMaxBytes) {
        _log(extensionId, '封面跳过《$title》：${bytes.length} 字节超过 8MB 上限（$uri）');
        return false;
      }
      final mime = _imageMimeOf(bytes);
      if (mime == null) {
        _log(
          extensionId,
          '封面跳过《$title》：响应不是 jpeg/png/webp/gif 图片'
          '（content-type: ${response.header('content-type') ?? '无'}，'
          '${bytes.length} 字节，$uri）',
        );
        return false;
      }
      final assetId = await repository.setBookCover(
        bookId,
        bytes: bytes,
        mimeType: mime,
      );
      if (assetId == null) {
        _log(extensionId, '封面落库失败《$title》：书已不在书架（$bookId）');
        return false;
      }
      return true;
    } catch (e) {
      _log(extensionId, '封面下载失败《$title》：$e（$uri）');
      return false;
    }
  }

  Future<int>? _backfillCoversFuture;

  /// 补齐已入架扩展书的封面（修复前入架的书 coverAssetId 为空）：
  /// 扫描 format='extension' 且无封面的书，从 ext_book 元数据
  /// item.cover 下载补上，返回本次补好的数量。并发调用共享同
  /// 一次扫描，不重复下载。单本失败记日志后继续，不抛错。
  Future<int> backfillShelfCovers() {
    final running = _backfillCoversFuture;
    if (running != null) return running;
    late final Future<int> future;
    future = _backfillShelfCovers().whenComplete(() {
      if (identical(_backfillCoversFuture, future)) {
        _backfillCoversFuture = null;
      }
    });
    _backfillCoversFuture = future;
    return future;
  }

  Future<int> _backfillShelfCovers() async {
    final db = repository.db;
    final books =
        await (db.select(db.books)
              ..where((t) => t.format.equals('extension'))
              ..where((t) => t.coverAssetId.isNull()))
            .get();
    if (books.isEmpty) return 0;
    // 建好对应 runtime，失败日志能落进扩展日志页。
    final extsById = {for (final e in await list()) e.config.id: e};
    var filled = 0;
    for (final book in books) {
      var extensionId = '';
      String? cover;
      ExtensionImageDecrypt? coverDecrypt;
      try {
        final raw = await repository.getSetting(bookMetaKey(book.id));
        if (raw == null) {
          _log(book.id, '封面补齐跳过《${book.title}》：扩展书元数据丢失');
          continue;
        }
        final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
        extensionId = '${meta['extensionId'] ?? ''}';
        cover = (meta['item'] as Map?)?['cover'] as String?;
        coverDecrypt = ExtensionImageDecrypt.tryParse(
          (meta['item'] as Map?)?['coverDecrypt'],
        );
      } catch (e) {
        _log(
          extensionId.isEmpty ? book.id : extensionId,
          '封面补齐跳过《${book.title}》：元数据解析失败：$e',
        );
        continue;
      }
      if (cover == null || cover.trim().isEmpty) continue;
      final ext = extsById[extensionId];
      if (ext != null) runtimeFor(ext);
      if (await _fetchAndStoreCover(
        bookId: book.id,
        extensionId: extensionId,
        coverUrl: cover,
        title: book.title,
        decrypt: coverDecrypt ?? ext?.config.imageDecrypt,
      )) {
        filled++;
      }
    }
    _log('extension-store', '扩展书封面补齐：扫描 ${books.length} 本无封面，补好 $filled 本');
    return filled;
  }

  Future<bool> isOnShelf(String extensionId, String itemId) async {
    final bookId = shelfBookId(extensionId, itemId);
    if (await repository.getBook(bookId) == null) return false;
    // 小标记键优先，不解码含全部章节的大 meta。
    final marker = await repository.getSetting(shelfMarkerKey(bookId));
    if (marker != null) return marker == '1';
    try {
      final raw = await repository.getSetting(bookMetaKey(bookId));
      if (raw == null) return true; // 旧数据无标记视为已入架
      final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
      final onShelf = meta['onShelf'] != false;
      await repository.setSetting(shelfMarkerKey(bookId), onShelf ? '1' : '0');
      return onShelf;
    } catch (_) {
      return true;
    }
  }

  /// 存储规则（batch208，用户定版）：在宝藏记缓存+进度；
  /// 不在宝藏只记进度（浏览记录承载，不留正文/图片缓存）；
  /// 既不在宝藏也不在浏览记录啥也不记。
  /// 移除宝藏：还在浏览记录的清缓存、留进度与记录（标记
  /// 翻未入架）；不在浏览记录的整本删除不留孤儿。
  Future<void> removeFromShelf(String extensionId, String itemId) async {
    final ext = (await list())
        .where((e) => e.config.id == extensionId)
        .firstOrNull;
    if (ext != null) {
      emitEventLater(ext, 'shelf.remove', {'itemId': itemId});
    }
    final bookId = shelfBookId(extensionId, itemId);
    final book = await repository.getBook(bookId);
    if (book != null && book.format != 'extension') return;
    if (book == null) return;
    final inHistory = (await BrowseHistoryStore(
      repository,
    ).list()).any((e) => e.key == bookId);
    if (!inHistory) {
      await _deleteExtensionBookRecord(bookId);
      return;
    }
    await repository.setSetting(shelfMarkerKey(bookId), '0');
    try {
      final raw = await repository.getSetting(bookMetaKey(bookId));
      final meta = raw == null
          ? <String, dynamic>{}
          : (jsonDecode(raw) as Map).cast<String, dynamic>();
      meta['extensionId'] ??= extensionId;
      meta['onShelf'] = false;
      await repository.setSetting(bookMetaKey(bookId), jsonEncode(meta));
      _metaCache[bookId] = meta;
    } catch (_) {}
    await _clearCacheKeepProgress(bookId);
  }

  /// batch275：扩展清自己某本书的缓存（切音色/换源后清旧
  /// 音频地址等会话内存+章节缓存，进度/书签/划线保留）。
  /// [bookId] 可传完整 ext:<扩展id>:<itemId> 或裸 itemId；
  /// 未带时用 [contextBookId]（详情/容器上下文），都没有
  /// 明确报错。只能清本扩展的书，防跨扩展清别人缓存。
  Future<Map<String, dynamic>> clearCacheForExtension({
    required String extensionId,
    String? bookId,
    String? itemId,
    String? contextBookId,
  }) async {
    var resolved = (bookId ?? '').trim();
    if (resolved.isNotEmpty && !resolved.startsWith('ext:')) {
      resolved = shelfBookId(extensionId, resolved);
    }
    if (resolved.isEmpty && (itemId ?? '').trim().isNotEmpty) {
      resolved = shelfBookId(extensionId, itemId!.trim());
    }
    if (resolved.isEmpty) resolved = (contextBookId ?? '').trim();
    if (resolved.isEmpty) {
      throw const ExtensionException('clearCache 缺 bookId/itemId 且当前页面无书籍上下文');
    }
    if (!resolved.startsWith('ext:$extensionId:')) {
      throw ExtensionException('clearCache 只能清本扩展的书：$resolved');
    }
    // batch283 改法一：清缓存时让正打开这本书的播放器
    // 实例失效。音频 stop() 先存进度再释放旧流，state
    // idle/book/content 置空，再点继续播放走完整加载按
    // 新音色取址；只停这本书，另一本在播不误停。视频
    // 保留会话同理释放，页还开着清后按新地址重载。
    // 只在 clearCache 路径触发：移除宝藏/每日清理不清
    // 播放器（移除后仍可经浏览记录听，每日清理冷启动
    // 后台跑无活跃会话），不误停。
    await PlaybackArbiter.prepareInvalidateBook(resolved);
    await _clearCacheKeepProgress(resolved, keepDirectory: true);
    await PlaybackArbiter.completeInvalidateBook(resolved);
    return {'ok': true, 'bookId': resolved};
  }

  /// 只清缓存留进度：正文缓存、章节图片资产（封面资产留给
  /// 浏览列表显示）、漫画落盘图、编辑原文快照、音视频地址
  /// 内存缓存。进度、书签、划线、笔记等数据保留，目录缓存不留。
  Future<void> _clearCacheKeepProgress(
    String bookId, {
    bool keepDirectory = false,
  }) async {
    // 目录缓存也不留（batch208 确认口径）：章节行与 meta
    // 内目录、toc 键清掉，重进凭浏览记录条目重新拉目录；
    // 进度行独立保留，目录回来按下标对齐。
    // batch275 clearCache（切音色）保留目录：只清内容/地址
    // 缓存，否则清完取址报「章节不在目录中」。
    await repository.clearExtensionChapterCache([bookId]);
    if (!keepDirectory) {
      await (repository.db.delete(
        repository.db.chapters,
      )..where((t) => t.bookId.equals(bookId))).go();
      await repository.deleteSetting(tocKey(bookId));
      try {
        final raw = await repository.getSetting(bookMetaKey(bookId));
        if (raw != null) {
          final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
          meta.remove('chapters');
          await repository.setSetting(bookMetaKey(bookId), jsonEncode(meta));
          _metaCache[bookId] = meta;
        }
      } catch (_) {}
    }
    final book = await repository.getBook(bookId);
    final db = repository.db;
    if (book?.coverAssetId == null) {
      await (db.delete(
        db.bookAssets,
      )..where((t) => t.bookId.equals(bookId))).go();
    } else {
      await (db.delete(db.bookAssets)
            ..where((t) => t.bookId.equals(bookId))
            ..where((t) => t.id.isNotValue(book!.coverAssetId!)))
          .go();
    }
    final originalPrefix = 'chapter_original:$bookId:';
    final keyQuery = db.selectOnly(db.appSettings)
      ..addColumns([db.appSettings.key]);
    final originalKeys = [
      for (final row in await keyQuery.get())
        if ((row.read(db.appSettings.key) ?? '').startsWith(originalPrefix))
          row.read(db.appSettings.key)!,
    ];
    if (originalKeys.isNotEmpty) {
      await (db.delete(
        db.appSettings,
      )..where((t) => t.key.isIn(originalKeys))).go();
    }
    _audioMemCache.removeWhere((k, _) => k.startsWith('$bookId|'));
    _videoMemCache.removeWhere((k, _) => k.startsWith('$bookId|'));
    _bookContentMemCache.removeWhere((k, _) => k.startsWith('$bookId|'));
    _comicMemCache.removeWhere((k, _) => k.startsWith('$bookId|'));
    unawaited(clearComicImageCache(bookId));
  }

  /// 删浏览记录后清孤儿（batch208）：不在宝藏的扩展记录
  /// 整本删除（进度缓存一并清）；在宝藏/本地书不动。
  Future<void> purgeOrphanAfterHistoryRemoved(String bookId) async {
    final book = await repository.getBook(bookId);
    if (book == null || book.format != 'extension') return;
    final marker = await repository.getSetting(shelfMarkerKey(bookId));
    if (marker == '1') return;
    if (marker != '0') {
      // 无标记旧数据按宝藏处理，不误删。
      var explicitPreview = false;
      try {
        final raw = await repository.getSetting(bookMetaKey(bookId));
        if (raw != null) {
          explicitPreview = (jsonDecode(raw) as Map)['onShelf'] == false;
        }
      } catch (_) {}
      if (!explicitPreview) return;
    }
    await _deleteExtensionBookRecord(bookId);
  }

  /// 每日清理不在宝藏的预览缓存（batch166 + batch208 存储
  /// 规则）：在浏览记录的只清缓存留进度；不在浏览记录的
  /// 整本删除不留孤儿。冷启动时后台调用，每天最多跑一次
  /// （以本地日期记账）。防误判硬口径——三重确认全满足才删：
  /// ①format='extension'（本地书绝不动）；②小标记键
  /// `ext_shelf:<id>` 明确为 '0'；③ext_book 元数据 onShelf
  /// 明确为 false。宝藏内（标记 '1'）、旧数据无标记/无
  /// onShelf 字段、元数据损坏或缺失，一律按宝藏处理不清。
  /// 防误判口径不变（见下三重确认）。
  /// 返回本次实际清理的本数；当天已清理过返回 0。
  Future<int> cleanupPreviewCacheDaily({DateTime? now}) async {
    final today = now ?? DateTime.now();
    final dayKey =
        '${today.year.toString().padLeft(4, '0')}-'
        '${today.month.toString().padLeft(2, '0')}-'
        '${today.day.toString().padLeft(2, '0')}';
    if (await repository.getSetting(previewCleanupDayKey) == dayKey) {
      return 0;
    }
    final db = repository.db;
    final extBooks = await (db.select(
      db.books,
    )..where((t) => t.format.equals('extension'))).get();
    final historyKeys = {
      for (final e in await BrowseHistoryStore(repository).list()) e.key,
    };
    var cleaned = 0;
    for (final book in extBooks) {
      // ②标记必须明确为 '0'：无标记（旧数据）或 '1'（宝藏）跳过。
      final marker = await repository.getSetting(shelfMarkerKey(book.id));
      if (marker != '0') continue;
      // ③元数据必须明确 onShelf=false：缺失/损坏/无字段跳过。
      var explicitPreview = false;
      try {
        final raw = await repository.getSetting(bookMetaKey(book.id));
        if (raw != null) {
          final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
          explicitPreview = meta['onShelf'] == false;
        }
      } catch (_) {
        explicitPreview = false;
      }
      if (!explicitPreview) continue;
      // 删前复核：期间用户可能刚把它加入宝藏（标记已翻 '1'），
      // 复核不过就跳过，绝不误删刚入架的书。
      if (await repository.getSetting(shelfMarkerKey(book.id)) != '0') {
        continue;
      }
      if (historyKeys.contains(book.id)) {
        await _clearCacheKeepProgress(book.id);
      } else {
        await _deleteExtensionBookRecord(book.id);
      }
      cleaned++;
    }
    // 全部跑完才记账：中途失败下次启动重试，不漏清。
    await repository.setSetting(previewCleanupDayKey, dayKey);
    if (cleaned > 0) {
      _log('extension-store', '每日清理不在宝藏的预览缓存：$cleaned 本（浏览记录内留进度）');
    }
    return cleaned;
  }

  static const previewCleanupDayKey = 'preview_cleanup_last_day_v1';

  /// 整本删除扩展书记录（移除宝藏与每日预览清理共用）。
  Future<void> _deleteExtensionBookRecord(String bookId) async {
    // 编辑原文快照 chapter_original:<bookId>:<idx> 逐章多键，
    // 按前缀过滤删除（bookId 含 _ 等 LIKE 通配符，不用 LIKE 匹配）。
    final db = repository.db;
    final originalPrefix = 'chapter_original:$bookId:';
    // 只查 key 列：全表读 value 会把每本扩展书数百 KB 的 meta
    // 一并拉进内存。
    final keyQuery = db.selectOnly(db.appSettings)
      ..addColumns([db.appSettings.key]);
    final settingKeys = await keyQuery.get();
    final originalKeys = [
      for (final row in settingKeys)
        if ((row.read(db.appSettings.key) ?? '').startsWith(originalPrefix))
          row.read(db.appSettings.key)!,
    ];
    if (originalKeys.isNotEmpty) {
      await (db.delete(
        db.appSettings,
      )..where((t) => t.key.isIn(originalKeys))).go();
    }
    _metaCache.remove(bookId);
    unawaited(clearComicImageCache(bookId));
    await repository.deleteSetting(bookMetaKey(bookId));
    await repository.deleteSetting(shelfMarkerKey(bookId));
    await repository.deleteSetting(itemKey(bookId));
    await repository.deleteSetting(tocKey(bookId));
    await repository.deleteSetting(typeKey(bookId));
    _bookTypeMemCache.remove(bookId);
    _audioMemCache.removeWhere((k, _) => k.startsWith('$bookId|'));
    _videoMemCache.removeWhere((k, _) => k.startsWith('$bookId|'));
    _bookContentMemCache.removeWhere((k, _) => k.startsWith('$bookId|'));
    _comicMemCache.removeWhere((k, _) => k.startsWith('$bookId|'));
    // deleteBook 清书籍/章节（含正文缓存）/资产（封面）/进度/
    // 书签/划线/单书设置/统计秒数/分页缓存。
    await repository.deleteBook(bookId);
  }

  /// 解析扩展书上下文（扩展/item/chapter），正文与漫画共用。
  /// 元数据缺失时按 bookId 前缀匹配已安装扩展重建。
  Future<
    ({
      InstalledExtension ext,
      ExtensionItem item,
      ExtensionChapter chapter,
      List<ExtensionChapter> chapters,
    })
  >
  _resolveChapter(String bookId, String chapterId) async {
    var meta = _metaCache[bookId];
    if (meta == null) {
      final raw = await repository.getSetting(bookMetaKey(bookId));
      try {
        meta = raw == null
            ? <String, dynamic>{}
            : (jsonDecode(raw) as Map).cast<String, dynamic>();
      } catch (_) {
        meta = <String, dynamic>{};
      }
      if (meta.isNotEmpty) _metaCache[bookId] = meta;
    }
    var extensionId = '${meta['extensionId'] ?? ''}';
    final items0 = await list();
    if (extensionId.isEmpty || extensionId == 'null') {
      final match = items0
          .where((e) => bookId.startsWith('ext:${e.config.id}:'))
          .firstOrNull;
      if (match == null) {
        throw const ExtensionException('找不到这本书的扩展，请确认扩展仍已安装');
      }
      extensionId = match.config.id;
    }
    final ext = items0.where((e) => e.config.id == extensionId).firstOrNull;
    if (ext == null) {
      throw ExtensionException('扩展 $extensionId 已删除，无法打开正文');
    }
    final book = await repository.getBook(bookId);
    final item =
        ExtensionItem.tryFromJson(meta['item']) ??
        ExtensionItem(
          id: bookId.substring('ext:$extensionId:'.length),
          title: book?.title ?? '',
          author: book?.author,
        );
    var chapters = [
      for (final c in (meta['chapters'] as List? ?? const []))
        if (ExtensionChapter.tryFromJson(c) case final chapter?) chapter,
    ];
    if (chapters.isEmpty) {
      final metas = await repository.getChapterMetas(bookId);
      chapters = [
        for (final m in metas)
          if (m.locator != null)
            ExtensionChapter(
              id: m.locator!,
              title: m.title,
              isVolume: m.isVolume,
            ),
      ];
    }
    final chapter = chapters.where((c) => c.id == chapterId).firstOrNull;
    if (chapter == null) {
      throw ExtensionException('章节 $chapterId 不在目录中，请刷新目录');
    }
    return (ext: ext, item: item, chapter: chapter, chapters: chapters);
  }

  /// 阅读器打开扩展书章节时现取正文（repository 回调）。
  Future<String> fetchChapterText(String bookId, String chapterId) async {
    final ctx = await _resolveChapter(bookId, chapterId);
    // 卷行无正文，不调扩展 getContent（卷 id 不是章节 id）。
    if (ctx.chapter.isVolume) return '';
    // 详情预热会话命中（batch268）：不重取正文。
    final prewarmed = _bookContentMemCache['$bookId|$chapterId'];
    final text = prewarmed != null
        ? _textOfContentData(ctx.ext, prewarmed)
        : await getContent(ctx.ext, ctx.chapter, ctx.item);
    await runtimeFor(ctx.ext).emit('chapter.open', {
      'item': ctx.item.toJson(),
      'chapter': ctx.chapter.toJson(),
      'container': effectiveBookType(ctx.ext, ctx.item),
    });
    emitEventLater(ctx.ext, 'container.open', {
      'item': ctx.item.toJson(),
      'chapter': ctx.chapter.toJson(),
      'container': effectiveBookType(ctx.ext, ctx.item),
    });
    return text;
  }

  /// 同上但带段评气泡 blocks（repository 优先回调）。
  Future<List<ContentBlock>> fetchChapterBlocks(
    String bookId,
    String chapterId,
  ) async {
    final ctx = await _resolveChapter(bookId, chapterId);
    if (ctx.chapter.isVolume) {
      return _fetchVolumeCoverBlocks(
        bookId,
        ctx.ext,
        ctx.chapter,
        ctx.item,
        ctx.chapters,
      );
    }
    final data =
        _bookContentMemCache['$bookId|$chapterId'] ??
        await getContentData(ctx.ext, ctx.chapter, ctx.item);
    // 卷首章带回卷首图：回填上一卷行缓存，翻回卷扉页全屏显示；
    // 本章正文不重复显示（扩展应已剥离，旧 alt 卷首图块分页跳过）。
    final cover = data.volumeCover ?? ctx.chapter.volumeCover;
    if (cover != null && cover.isNotEmpty) {
      unawaited(
        _backfillVolumeCover(bookId, ctx.ext, ctx.chapters, chapterId, cover),
      );
    }
    await runtimeFor(ctx.ext).emit('chapter.open', {
      'item': ctx.item.toJson(),
      'chapter': ctx.chapter.toJson(),
      'container': effectiveBookType(ctx.ext, ctx.item),
    });
    emitEventLater(ctx.ext, 'container.open', {
      'item': ctx.item.toJson(),
      'chapter': ctx.chapter.toJson(),
      'container': effectiveBookType(ctx.ext, ctx.item),
    });
    // EPUB 式 XHTML 正文（batch111）：有 html 走富文本还原
    // （标题背景/页眉装饰/段落样式），解析为空或失败回退
    // 纯文本并记日志，不静默吞错、不挡正文。
    final html = data.html;
    if (html != null && html.trim().isNotEmpty) {
      try {
        final htmlBlocks = extensionHtmlToBlocks(
          html,
          css: data.css,
          baseUrl: _baseUrlOf(ctx.ext),
        );
        if (htmlBlocks.any((b) => b.isText && b.text.trim().isNotEmpty)) {
          return await _downloadChapterImages(
            bookId,
            ctx.ext,
            insertHtmlBlocks(
              insertCommentBoxes(
                applyParagraphCommentsToBlocks(
                  htmlBlocks,
                  data.paragraphComments,
                ),
                data.commentBoxes,
              ),
              data.htmlBlocks,
            ),
          );
        }
        _log(ctx.ext.config.id, 'HTML 正文解析为空，回退纯文本：${ctx.chapter.title}');
      } catch (e) {
        _log(ctx.ext.config.id, 'HTML 正文解析失败，回退纯文本：${ctx.chapter.title} $e');
      }
    }
    final blocks = insertHtmlBlocks(
      data.text.trim().isEmpty && data.commentBoxes.isNotEmpty
          ? insertCommentBoxes(const [], data.commentBoxes)
          : insertCommentBoxes(
              extensionBlocksWithParagraphComments(
                data.text,
                data.paragraphComments,
              ),
              data.commentBoxes,
            ),
      data.htmlBlocks,
    );
    return _downloadChapterImages(bookId, ctx.ext, blocks);
  }

  /// 卷行取卷首图（batch108）：目录直接声明 volumeCover，或
  /// extra.firstChapterId 声明可现取时调扩展 getContent(卷行)
  /// 返回 {volumeCover}。batch113：旧目录缓存的卷行没带
  /// firstChapterId 时，按目录顺序自动找下一章作卷首章现取
  /// （先带声明调卷行、再直接取卷首章的 volumeCover），
  /// 不再因目录是旧版就整卷没图。失败一律回空出卷名扉页，
  /// 绝不让卷行打开报错（batch107 教训）。
  Future<List<ContentBlock>> _fetchVolumeCoverBlocks(
    String bookId,
    InstalledExtension ext,
    ExtensionChapter chapter,
    ExtensionItem item,
    List<ExtensionChapter> chapters,
  ) async {
    var url = chapter.volumeCover?.trim() ?? '';
    if (url.isEmpty) {
      final extra = chapter.extra;
      final declared =
          extra['firstChapterId'] != null ||
          extra['firstChapter'] != null ||
          extra['volumeCover'] != null ||
          extra['volumeCoverUrl'] != null;
      // 卷首章：目录里卷行之后的第一个非卷行章节。
      final volumeIndex = chapters.indexWhere((c) => c.id == chapter.id);
      final firstChapter = volumeIndex < 0
          ? null
          : chapters
                .skip(volumeIndex + 1)
                .where((c) => !c.isVolume)
                .firstOrNull;
      if (!declared && firstChapter == null) return const [];
      final probeChapter = declared
          ? chapter
          : ExtensionChapter(
              id: chapter.id,
              title: chapter.title,
              isVolume: true,
              volumeName: chapter.volumeName,
              extra: {
                ...extra,
                'firstChapterId': firstChapter!.id,
                'firstChapterTitle': firstChapter.title,
              },
            );
      Future<String> coverFrom(ExtensionChapter target) async {
        final data = await getContentData(ext, target, item);
        final direct = data.volumeCover?.trim() ?? '';
        if (direct.isNotEmpty) return direct;
        // 兼容扩展直接把卷首图写进 text 的 Markdown 图片段。
        final blocks = extensionTextToContentBlocks(data.text);
        final cover = blocks
            .where((b) => b.imageRole == 'volumeCover')
            .firstOrNull;
        return cover?.imageUrl?.trim() ?? '';
      }

      try {
        // 未声明时不拿卷 id 调扩展（旧扩展会抛「卷 id 不是
        // 章节 id」），直接取卷首章带回的 volumeCover。
        url = declared ? await coverFrom(probeChapter) : '';
        if (url.isEmpty && firstChapter != null) {
          url = await coverFrom(firstChapter);
        }
      } catch (e) {
        _log(ext.config.id, '卷首图取图失败（回退卷名扉页）：${chapter.title} $e');
        if (firstChapter != null) {
          try {
            url = await coverFrom(firstChapter);
          } catch (_) {
            return const [];
          }
        } else {
          return const [];
        }
      }
    }
    if (url.isEmpty) return const [];
    return _downloadChapterImages(bookId, ext, [_volumeCoverBlock(url)]);
  }

  Future<void> _backfillVolumeCover(
    String bookId,
    InstalledExtension ext,
    List<ExtensionChapter> chapters,
    String chapterId,
    String coverUrl,
  ) async {
    try {
      final index = chapters.indexWhere((c) => c.id == chapterId);
      if (index <= 0) return;
      // 只回填紧邻的卷首章，避免中段章节误写上一卷。
      final volume = chapters[index - 1];
      if (!volume.isVolume) return;
      final metas = await repository.getChapterMetas(bookId);
      final meta = metas.where((m) => m.locator == volume.id).firstOrNull;
      if (meta == null) return;
      final blocks = await _downloadChapterImages(bookId, ext, [
        _volumeCoverBlock(coverUrl),
      ]);
      await repository.storeExtensionChapterCache(
        bookId,
        meta.index,
        encodeStoredChapterBlocks(blocks),
        0,
      );
    } catch (e) {
      _log(ext.config.id, '卷首图回填失败（不影响正文）：$e');
    }
  }

  /// 正文远程图片经扩展通道下载（系统代理+本源 Cookie）落资产表，
  /// 阅读器按本地图渲染、离线重开也有图。单图失败保留 URL
  /// 走阅读器网络兜底/不挡正文。最多 24 张、单张 10MB。
  /// batch111 起含 CSS 背景图与夜间变体图（标题竖线/页眉装饰），
  /// 同章同 URL 只下载一次。
  Future<List<ContentBlock>> _downloadChapterImages(
    String bookId,
    InstalledExtension ext,
    List<ContentBlock> blocks,
  ) async {
    bool needsDownload(ContentBlock b) =>
        (b.imageUrl != null && b.assetId == null) ||
        (b.backgroundImageUrl != null && b.backgroundAssetId == null) ||
        (b.darkBackgroundImageUrl != null && b.darkBackgroundAssetId == null);
    if (!blocks.any(needsDownload)) return blocks;
    final cache = <String, ({int assetId, double? aspect})?>{};
    var downloaded = 0;
    Future<({int assetId, double? aspect})?> download(String url) async {
      if (cache.containsKey(url)) return cache[url];
      if (downloaded >= 24) return null;
      try {
        // 正文图同封面/漫画（batch201）：扩展声明 imageDecrypt
        // 时下载后解密，扩展不必把正文图预解密内嵌 data URI。
        final bytes = await decryptExtensionImageBytes(
          Uint8List.fromList(await runtimeFor(ext).fetchBytes(url)),
          ext.config.imageDecrypt,
        );
        if (bytes.isEmpty || bytes.length > 10 * 1024 * 1024) {
          cache[url] = null;
          return null;
        }
        final assetId = await repository.insertBookAsset(
          bookId,
          sniffImageMime(bytes, url),
          bytes,
        );
        downloaded++;
        final result = (assetId: assetId, aspect: imageAspectRatio(bytes));
        cache[url] = result;
        return result;
      } catch (e) {
        _log(ext.config.id, '正文图片下载失败（保留网络兜底）：$url $e');
        cache[url] = null;
        return null;
      }
    }

    final out = <ContentBlock>[];
    for (var block in blocks) {
      final url = block.imageUrl;
      if (url != null && block.assetId == null) {
        final got = await download(url);
        if (got != null) {
          block = block.withDownloadedImage(got.assetId, got.aspect);
        }
      }
      final bgUrl = block.backgroundImageUrl;
      if (bgUrl != null && block.backgroundAssetId == null) {
        final got = await download(bgUrl);
        if (got != null) block = block.withDownloadedBackground(got.assetId);
      }
      final darkUrl = block.darkBackgroundImageUrl;
      if (darkUrl != null && block.darkBackgroundAssetId == null) {
        final got = await download(darkUrl);
        if (got != null) {
          block = block.withDownloadedDarkBackground(got.assetId);
        }
      }
      out.add(block);
    }
    return out;
  }

  /// 评论结果补全：相对 openUrl 的 baseUrl 与 Cookie jar
  /// （段评/章评/评论框共用，batch248 章评框此前漏补，
  /// 相对网址进浏览器/抽屉会解析失败）。
  Future<ParagraphCommentResult> _finishCommentResult(
    InstalledExtension ext,
    ParagraphCommentResult result,
  ) async {
    String? baseUrl;
    for (final v in [
      ext.config.homepage,
      ext.config.raw['baseUrl'],
      ext.config.raw['url'],
    ]) {
      final text = v?.toString().trim() ?? '';
      if (text.isNotEmpty) {
        baseUrl = text;
        break;
      }
    }
    var cookies = result.cookies;
    final openUrl = result.openUrl;
    if (openUrl != null && openUrl.isNotEmpty) {
      try {
        var uri = Uri.tryParse(openUrl);
        if (uri != null && !uri.hasScheme && baseUrl != null) {
          uri = Uri.tryParse(baseUrl)?.resolve(openUrl);
        }
        if (uri != null && uri.host.isNotEmpty) {
          final jar = await runtimeFor(ext).cookieHeaderForUrl(uri.toString());
          if (jar != null && jar.trim().isNotEmpty) {
            cookies = ExtensionRuntime.mergeCookies(jar, cookies ?? '');
          }
        }
      } catch (_) {
        // Cookie jar 读取失败不挡扩展声明的打开动作。
      }
    }
    // copyWith 保全 openInDrawer/drawerHtml：手写重建曾丢掉
    // 抽屉标记，段评网页被误送整页内置浏览器（batch179）。
    return result.copyWith(cookies: cookies, baseUrl: baseUrl);
  }

  /// 点段评气泡：打开方式完全尊重扩展声明，软件不根据普通
  /// `url` 猜浏览器。顺序：paragraphComment.tap 自定义事件
  /// （当前扩展逻辑，压过旧缓存声明）→ 气泡显式 open 声明 →
  /// getParagraphComments(chapter,item,paragraph) →
  /// 气泡内联 comments。扩展返回评论走原生抽屉，只有显式
  /// `{openUrl}`/`open:{mode:"browser",url}` 才进内置浏览器；
  /// 也可返回提示、复制或 preventDefault。无声明且扩展不处理时
  /// 明确报错，指出 url 只是数据、不会默认跳浏览器。
  Future<ParagraphCommentResult> fetchParagraphComments(
    String bookId,
    String chapterId,
    ParagraphCommentRef ref, {
    String? cursor,
    int page = 1,
  }) async {
    // 章评框（kind:"chapter"）走章评入口，框声明/内联评论同式。
    if (ref.isChapterCommentBox) {
      return fetchChapterComments(
        bookId,
        chapterId,
        cursor: cursor,
        page: page,
        ref: ref,
      );
    }
    final ctx = await _resolveChapter(bookId, chapterId);
    Future<ParagraphCommentResult> finish(ParagraphCommentResult result) =>
        _finishCommentResult(ctx.ext, result);

    final paragraph = <String, dynamic>{
      ...ref.toJson(),
      // 滚动加载更多（batch195）：续拉时把 cursor/page 带给扩展，
      // 同一入口（tap/getParagraphComments）按页返回。
      if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      'page': page,
      if (page > 1) 'loadMore': true,
    };
    // 扩展当前版本的 tap 处理优先于气泡里缓存的旧声明
    // （batch182）：旧章节缓存可能还写着 open:"browser"，
    // 扩展更新后声明抽屉，点气泡应按新逻辑走抽屉，不被
    // 旧缓存送进整页浏览器。tap 无返回再用气泡声明。
    var eventValue = ref.isCommentBox
        ? await emitEvent(ctx.ext, 'commentBox.tap', {
            'item': jsItemJson(ctx.item),
            'chapter': ctx.chapter.toJson(),
            'paragraph': paragraph,
            'commentBox': paragraph,
          })
        : null;
    if (parseParagraphCommentResult(eventValue) == null) {
      eventValue = await emitEvent(ctx.ext, 'paragraphComment.tap', {
        'item': jsItemJson(ctx.item),
        'chapter': ctx.chapter.toJson(),
        'paragraph': paragraph,
      });
    }
    final eventResult = parseParagraphCommentResult(eventValue);
    if (eventResult != null) return finish(eventResult);

    final declared = page > 1 ? null : paragraphCommentDeclaredResult(ref);
    if (declared != null) {
      if (ref.openMode == ParagraphCommentOpenMode.browser &&
          (declared.openUrl == null || declared.openUrl!.isEmpty)) {
        throw ExtensionException(
          '扩展声明段评用浏览器打开，但没有给 openUrl/url 目标',
          extensionId: ctx.ext.config.id,
          functionName: 'getParagraphComments',
        );
      }
      return finish(declared);
    }

    Object? lastError;
    for (final name in [
      'getParagraphComments',
      'getParaComments',
      'getParagraphComment',
    ]) {
      dynamic value;
      try {
        value = await runtimeFor(
          ctx.ext,
        ).call(name, [ctx.chapter.toJson(), jsItemJson(ctx.item), paragraph]);
      } catch (e) {
        lastError = e;
        continue;
      }
      final result = parseParagraphCommentResult(value);
      if (result != null) return finish(result);
      if (value != null) break;
    }

    if (ref.comments.isNotEmpty) {
      return finish(
        ParagraphCommentResult(
          comments: ref.comments,
          message: ref.message,
          copyText: ref.copyText,
        ),
      );
    }
    if (ref.message != null || ref.copyText != null) {
      return finish(
        ParagraphCommentResult(
          message: ref.message,
          copyText: ref.copyText,
          handled: true,
        ),
      );
    }
    throw ExtensionException(
      '扩展未声明段评打开方式：url 只是数据，软件不会默认跳浏览器；'
      '请返回 comments、{openUrl}、{message}/{copyText}，'
      '或在气泡上声明 open'
      '${lastError == null ? '' : '（扩展处理失败：$lastError）'}',
      extensionId: ctx.ext.config.id,
      functionName: 'getParagraphComments',
    );
  }

  /// 章评（batch195）：整章评论。扩展入口任一：
  /// `chapterComment.tap` 事件 / `getChapterComments(chapter,item,ctx)`
  /// （别名 getChapterComment），返回同段评：
  /// `{comments:[{author,text,images?,emojis?,replies?,replyCount?}],
  /// cursor?,hasMore?,total?}`，滚动加载更多带 cursor/page 续拉；
  /// 也可返回 openUrl/drawerHtml/message 等段评同式动作。
  /// 扩展没实现时明确报错，不猜。
  Future<ParagraphCommentResult> fetchChapterComments(
    String bookId,
    String chapterId, {
    String? cursor,
    int page = 1,
    ParagraphCommentRef? ref,
  }) async {
    final ctx = await _resolveChapter(bookId, chapterId);
    final arg = <String, dynamic>{
      'chapter': ctx.chapter.toJson(),
      'item': jsItemJson(ctx.item),
      if (ref != null) 'commentBox': ref.toJson(),
      if (ref != null) 'paragraph': ref.toJson(),
      if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      'page': page,
      if (page > 1) 'loadMore': true,
    };
    final eventValue = await emitEvent(ctx.ext, 'chapterComment.tap', arg);
    final eventResult = parseParagraphCommentResult(eventValue);
    if (eventResult != null) return _finishCommentResult(ctx.ext, eventResult);
    if (ref != null && page <= 1) {
      final declared = paragraphCommentDeclaredResult(ref);
      if (declared != null) return _finishCommentResult(ctx.ext, declared);
    }
    Object? lastError;
    for (final name in ['getChapterComments', 'getChapterComment']) {
      dynamic value;
      try {
        value = await runtimeFor(ctx.ext)
            .call(name, [ctx.chapter.toJson(), jsItemJson(ctx.item), arg]);
      } catch (e) {
        lastError = e;
        continue;
      }
      final result = parseParagraphCommentResult(value);
      if (result != null) return _finishCommentResult(ctx.ext, result);
      if (value != null) break;
    }
    if (ref != null && ref.comments.isNotEmpty) {
      return _finishCommentResult(
        ctx.ext,
        ParagraphCommentResult(
          comments: ref.comments,
          message: ref.message,
          copyText: ref.copyText,
        ),
      );
    }
    throw ExtensionException(
      '扩展未提供章评：请实现 getChapterComments(chapter,item,ctx) '
      '或 chapterComment.tap 事件'
      '${lastError == null ? '' : '（扩展处理失败：$lastError）'}',
      extensionId: ctx.ext.config.id,
      functionName: 'getChapterComments',
    );
  }

  /// 楼中楼回复续拉（batch195）：评论 replyCount 大于内联
  /// replies 时点「查看回复」调用。扩展入口
  /// `getParagraphReplies(chapter,item,comment,ctx)`（别名
  /// getCommentReplies）或 `paragraphComment.replies` 事件，
  /// 返回 `{comments,cursor?,hasMore?}` 同段评。
  Future<ParagraphCommentResult> fetchParagraphReplies(
    String bookId,
    String chapterId,
    ParagraphComment comment, {
    String? cursor,
    int page = 1,
  }) async {
    final ctx = await _resolveChapter(bookId, chapterId);
    final arg = <String, dynamic>{
      'chapter': ctx.chapter.toJson(),
      'item': jsItemJson(ctx.item),
      'comment': comment.toJson(),
      if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      'page': page,
      if (page > 1) 'loadMore': true,
    };
    final eventValue = await emitEvent(
      ctx.ext,
      'paragraphComment.replies',
      arg,
    );
    final eventResult = parseParagraphCommentResult(eventValue);
    if (eventResult != null) return eventResult;
    Object? lastError;
    for (final name in ['getParagraphReplies', 'getCommentReplies']) {
      dynamic value;
      try {
        value = await runtimeFor(ctx.ext).call(name, [
          ctx.chapter.toJson(),
          jsItemJson(ctx.item),
          comment.toJson(),
          arg,
        ]);
      } catch (e) {
        lastError = e;
        continue;
      }
      final result = parseParagraphCommentResult(value);
      if (result != null) return result;
      if (value != null) break;
    }
    throw ExtensionException(
      '扩展未提供回复列表：请实现 getParagraphReplies'
      '(chapter,item,comment,ctx)'
      '${lastError == null ? '' : '（扩展处理失败：$lastError）'}',
      extensionId: ctx.ext.config.id,
      functionName: 'getParagraphReplies',
    );
  }

  /// 漫画容器打开章节时现取图片列表。
  Future<List<ComicImage>> fetchChapterImages(
    String bookId,
    String chapterId,
  ) async {
    final ctx = await _resolveChapter(bookId, chapterId);
    final images =
        _comicMemCache['$bookId|$chapterId'] ??
        await getComicImages(ctx.ext, ctx.chapter, ctx.item);
    await runtimeFor(ctx.ext).emit('chapter.open', {
      'item': ctx.item.toJson(),
      'chapter': ctx.chapter.toJson(),
      'container': effectiveBookType(ctx.ext, ctx.item),
    });
    emitEventLater(ctx.ext, 'container.open', {
      'item': ctx.item.toJson(),
      'chapter': ctx.chapter.toJson(),
      'container': effectiveBookType(ctx.ext, ctx.item),
    });
    return images;
  }

  /// 章节播放地址缓存（blocksJson 前缀 payload，与漫画图片
  /// 列表同槽）：重进软件直接命中，不再每章重新向扩展取址；
  /// expiresAt 过期或 forceRefresh（刷新钮）才重拉。清理缓存/
  /// 移除书架随章节行一并清掉。
  Future<int?> _chapterIndexOf(String bookId, String chapterId) async {
    var metas = await repository.getChapterMetas(bookId);
    for (final m in metas) {
      if (m.locator == chapterId) return m.index;
    }
    // 会话目录缓存可能落后于刚落库的新章：未命中强制重读一次。
    metas = await repository.getChapterMetas(bookId, forceRefresh: true);
    for (final m in metas) {
      if (m.locator == chapterId) return m.index;
    }
    return null;
  }

  Future<String?> _readChapterPayload(
    String bookId,
    String chapterId,
    String prefix,
  ) async {
    final idx = await _chapterIndexOf(bookId, chapterId);
    if (idx == null) return null;
    final row = await repository.getChapter(bookId, idx);
    final payload = row?.blocksJson ?? '';
    return payload.startsWith(prefix) ? payload.substring(prefix.length) : null;
  }

  Future<void> _writeChapterPayload(
    String bookId,
    String chapterId,
    String payload,
  ) async {
    final idx = await _chapterIndexOf(bookId, chapterId);
    if (idx == null) return;
    await repository.storeExtensionChapterCache(bookId, idx, payload, 0);
  }

  /// 音频容器打开章节：会话内存 → 章节落盘缓存 → 现取
  /// （batch143 与视频同口径：返回重进零查库、并发去重）。
  Future<AudioContent> fetchChapterAudio(
    String bookId,
    String chapterId, {
    bool forceRefresh = false,
  }) {
    final key = '$bookId|$chapterId';
    if (!forceRefresh) {
      final mem = _audioMemCache[key];
      if (mem != null && !mem.cacheExpired) return Future.value(mem);
      final flying = _audioInFlight[key];
      if (flying != null &&
          DateTime.now().difference(flying.startedAt) <= inFlightStaleAfter) {
        return flying.future;
      }
      // 挂死的旧取址不再复用（batch150）：落到下面重新发起。
    }
    final future = _fetchChapterAudioInner(
      bookId,
      chapterId,
      forceRefresh: forceRefresh,
    );
    if (!forceRefresh) {
      _audioInFlight[key] = (future: future, startedAt: DateTime.now());
    }
    unawaited(
      future.then(
        (audio) {
          // 旧挂死调用晚到不覆盖已替换的新取址结果；
          // forceRefresh 的新地址照常进会话缓存。
          final wasCurrent = identical(_audioInFlight[key]?.future, future);
          if (wasCurrent) _audioInFlight.remove(key);
          if (forceRefresh || wasCurrent) {
            _audioMemCache[key] = audio;
            while (_audioMemCache.length > 64) {
              _audioMemCache.remove(_audioMemCache.keys.first);
            }
          }
        },
        onError: (_) {
          if (identical(_audioInFlight[key]?.future, future)) {
            _audioInFlight.remove(key);
          }
        },
      ),
    );
    return future;
  }

  Future<AudioContent> _fetchChapterAudioInner(
    String bookId,
    String chapterId, {
    bool forceRefresh = false,
  }) async {
    // 本地音频 payload 即本体，刷新也直接命中，不走扩展。
    final isLocal = (await repository.getBook(bookId))?.format == 'audio';
    if (!forceRefresh || isLocal) {
      final cached = await _readChapterPayload(bookId, chapterId, 'audio:');
      if (cached != null) {
        try {
          final audio = AudioContent.fromCacheJson(jsonDecode(cached));
          if (audio != null && !audio.cacheExpired) return audio;
        } catch (_) {}
      }
    }
    final ctx = await _resolveChapter(bookId, chapterId);
    final audio = await getAudioContent(ctx.ext, ctx.chapter, ctx.item);
    // 地址到手立即返回：落盘/事件转后台（同视频 batch119），
    // 不等写库与事件 handler 才出声。
    unawaited(
      _writeChapterPayload(
        bookId,
        chapterId,
        'audio:${jsonEncode(audio.toCacheJson())}',
      ).catchError((_) {}),
    );
    emitEventLater(ctx.ext, 'chapter.open', {
      'item': ctx.item.toJson(),
      'chapter': ctx.chapter.toJson(),
      'container': effectiveBookType(ctx.ext, ctx.item),
    });
    emitEventLater(ctx.ext, 'container.open', {
      'item': ctx.item.toJson(),
      'chapter': ctx.chapter.toJson(),
      'container': effectiveBookType(ctx.ext, ctx.item),
    });
    return audio;
  }

  Future<VideoContent> fetchChapterVideo(
    String bookId,
    String chapterId, {
    bool forceRefresh = false,
  }) {
    final key = '$bookId|$chapterId';
    if (!forceRefresh) {
      final mem = _videoMemCache[key];
      if (mem != null && !mem.cacheExpired) return Future.value(mem);
      final flying = _videoInFlight[key];
      if (flying != null &&
          DateTime.now().difference(flying.startedAt) <= inFlightStaleAfter) {
        return flying.future;
      }
      // 挂死的旧取址不再复用（batch150，同音频）。
    }
    final future = _fetchChapterVideoInner(
      bookId,
      chapterId,
      forceRefresh: forceRefresh,
    );
    if (!forceRefresh) {
      _videoInFlight[key] = (future: future, startedAt: DateTime.now());
      unawaited(
        future.then(
          (video) {
            final wasCurrent = identical(_videoInFlight[key]?.future, future);
            if (wasCurrent) {
              _videoInFlight.remove(key);
              // 内存缓存上限 64 集，超限淘汰最早写入。
              _videoMemCache[key] = video;
              while (_videoMemCache.length > 64) {
                _videoMemCache.remove(_videoMemCache.keys.first);
              }
            }
          },
          onError: (_) {
            if (identical(_videoInFlight[key]?.future, future)) {
              _videoInFlight.remove(key);
            }
          },
        ),
      );
    } else {
      unawaited(
        future.then((video) => _videoMemCache[key] = video, onError: (_) {}),
      );
    }
    return future;
  }

  Future<VideoContent> _fetchChapterVideoInner(
    String bookId,
    String chapterId, {
    bool forceRefresh = false,
  }) async {
    final isLocal = (await repository.getBook(bookId))?.format == 'video';
    if (!forceRefresh || isLocal) {
      final cached = await _readChapterPayload(bookId, chapterId, 'video:');
      if (cached != null) {
        try {
          final video = VideoContent.fromCacheJson(jsonDecode(cached));
          if (video != null && !video.cacheExpired) return video;
        } catch (_) {}
      }
    }
    final ctx = await _resolveChapter(bookId, chapterId);
    final video = await getVideoContent(ctx.ext, ctx.chapter, ctx.item);
    // 地址到手立即返回播放：章节缓存落盘与 chapter.open
    // 事件都转后台（旧实现串行 await，事件 handler 慢/排队
    // 时地址明明拿到了也一直转圈不出画面）。
    unawaited(
      _writeChapterPayload(
        bookId,
        chapterId,
        'video:${jsonEncode(video.toCacheJson())}',
      ).catchError((_) {}),
    );
    emitEventLater(ctx.ext, 'chapter.open', {
      'item': ctx.item.toJson(),
      'chapter': ctx.chapter.toJson(),
      'container': effectiveBookType(ctx.ext, ctx.item),
    });
    emitEventLater(ctx.ext, 'container.open', {
      'item': ctx.item.toJson(),
      'chapter': ctx.chapter.toJson(),
      'container': effectiveBookType(ctx.ext, ctx.item),
    });
    return video;
  }

  /// 自动字幕：扩展可选 getSubtitles(chapter,item)（兼容
  /// getSubtitle/getLyrics）返回 LRC/SRT/VTT 字符串、数组、
  /// 对象或字幕文件地址；地址经扩展 fetch 带 Cookie 下载解析。
  /// [subtitleUrl] 为 getContent 直接给的字幕地址，优先下载。
  Future<List<AudioLyricLine>> fetchChapterSubtitles(
    String bookId,
    String chapterId, {
    String? subtitleUrl,
    Map<String, String> headers = const {},
  }) async {
    try {
      final ctx = await _resolveChapter(bookId, chapterId);
      Future<List<AudioLyricLine>> fromUrl(String url) async {
        final bytes = await runtimeFor(ctx.ext)
            .fetchBytes(url, headers: headers);
        return parseSubtitleLines(utf8.decode(bytes, allowMalformed: true));
      }

      if (subtitleUrl != null && subtitleUrl.isNotEmpty) {
        final lines = await fromUrl(subtitleUrl);
        if (lines.isNotEmpty) return lines;
      }
      for (final name in ['getSubtitles', 'getSubtitle', 'getLyrics']) {
        Object? value;
        try {
          value = await runtimeFor(ctx.ext)
              .call(name, [ctx.chapter.toJson(), jsItemJson(ctx.item)]);
        } catch (_) {
          continue;
        }
        final lines = parseSubtitleLines(value);
        if (lines.isNotEmpty) return lines;
        final url = subtitleUrlOf(value);
        if (url != null) {
          final downloaded = await fromUrl(url);
          if (downloaded.isNotEmpty) return downloaded;
        }
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// 弹幕：getContent.danmakuUrl 先拉；没有再问扩展可选
  /// getDanmaku(chapter,item)，返回数组/JSON/XML 或弹幕地址。
  /// 拿不到返回空（播放页不显示弹幕，不报错）。
  Future<List<DanmakuItem>> fetchChapterDanmaku(
    String bookId,
    String chapterId, {
    String? danmakuUrl,
    Map<String, String> headers = const {},
  }) async {
    try {
      final ctx = await _resolveChapter(bookId, chapterId);
      Future<List<DanmakuItem>> fromUrl(String url) async {
        final bytes = await runtimeFor(ctx.ext)
            .fetchBytes(url, headers: headers);
        return parseDanmaku(utf8.decode(bytes, allowMalformed: true));
      }

      if (danmakuUrl != null && danmakuUrl.isNotEmpty) {
        final items = await fromUrl(danmakuUrl);
        if (items.isNotEmpty) return items;
      }
      for (final name in ['getDanmaku', 'getDanmakus', 'getComments']) {
        Object? value;
        try {
          value = await runtimeFor(ctx.ext)
              .call(name, [ctx.chapter.toJson(), jsItemJson(ctx.item)]);
        } catch (_) {
          continue;
        }
        final items = parseDanmaku(value);
        if (items.isNotEmpty) return items;
        final url = value is Map
            ? (value['danmakuUrl'] ?? value['url'])?.toString()
            : value is String && value.startsWith('http')
            ? value
            : null;
        if (url != null && url.isNotEmpty) {
          final downloaded = await fromUrl(url);
          if (downloaded.isNotEmpty) return downloaded;
        }
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  static String _cacheHash(String text) {
    var hash = 0x811c9dc5;
    for (final unit in text.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// 某本书漫画落盘图缓存字节（batch172 缓存管理）。
  Future<int> comicCacheBytesFor(String bookId) async =>
      (await comicCacheBytesByChapter(bookId)).total;

  /// 漫画落盘图按章汇总（batch176 缓存管理逐章对账）：文件名
  /// `{chapter}_{page}_{hash}.bin`，chapter 为目录下标。
  /// 解析不出章号的文件计入 otherBytes，total 恒等于目录真实
  /// 总量，逐章明细加 other 必须与书目总数对得上。
  Future<({Map<int, int> byChapter, int otherBytes, int total})>
  comicCacheBytesByChapter(String bookId) async {
    try {
      final root = await _comicCacheRoot().timeout(const Duration(seconds: 3));
      final dir = Directory('${root.path}/${_cacheHash(bookId)}');
      final scanned = await compute(_scanComicCacheDir, dir.path);
      return (
        byChapter: scanned[0] as Map<int, int>,
        otherBytes: scanned[1] as int,
        total: scanned[2] as int,
      );
    } catch (_) {
      return (byChapter: const <int, int>{}, otherBytes: 0, total: 0);
    }
  }

  /// 清掉某本书漫画落盘图缓存（batch172 缓存管理）。
  Future<void> clearComicCacheFor(String bookId) async {
    try {
      final root = await _comicCacheRoot().timeout(const Duration(seconds: 3));
      final dir = Directory('${root.path}/${_cacheHash(bookId)}');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {
      // 清理失败不阻断章节缓存清理，残留文件靠容量修剪回收。
    }
  }

  Future<Directory> _comicCacheRoot() async {
    final base = comicCacheDirProvider != null
        ? await comicCacheDirProvider!()
        : await getApplicationSupportDirectory();
    return Directory('${base.path}/comic_image_cache');
  }

  /// 按扩展（bookId 含扩展 id）+章+页定位落盘文件；URL/headers
  /// 入哈希，源站换图地址自动失效旧文件。
  Future<File> _comicCacheFile(
    String bookId,
    ComicImage image, {
    required int chapter,
    required int page,
  }) async {
    final root = await _comicCacheRoot();
    final bookDir = Directory('${root.path}/${_cacheHash(bookId)}');
    final key = _cacheHash('${image.url}|${jsonEncode(image.headers)}');
    return File('${bookDir.path}/${chapter}_${page}_$key.bin');
  }

  DateTime? _lastComicTrim;
  int _comicWritesSinceTrim = 0;

  /// 清理限频：每 32 次写入或距上次 5 分钟才全目录扫描，
  /// 不再每图扫一遍。
  Future<void> _trimComicCacheThrottled() async {
    _comicWritesSinceTrim++;
    final last = _lastComicTrim;
    if (_comicWritesSinceTrim < 32 &&
        last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 5)) {
      return;
    }
    _comicWritesSinceTrim = 0;
    _lastComicTrim = DateTime.now();
    await _trimComicCache();
  }

  Future<void> _trimComicCache() async {
    try {
      final root = await _comicCacheRoot();
      if (!await root.exists()) return;
      final files = <File>[];
      var total = 0;
      await for (final entity in root.list(recursive: true)) {
        if (entity is File) {
          files.add(entity);
          total += await entity.length();
        }
      }
      // 同一章同一页只留最新一份（batch176）：源站换图地址后
      // 旧 hash 文件成孤儿，以前要等超 512MB 上限才被淘汰，
      // 是漫画占用虚高的一块。修剪扫描时顺手清掉。
      final newestByPage = <String, (File, DateTime, int)>{};
      final pagePattern = RegExp(r'^(\d+_\d+_)');
      for (final f in files) {
        final name = f.uri.pathSegments.last;
        final match = pagePattern.firstMatch(name);
        if (match == null) continue;
        final key = '${f.parent.path}/${match.group(1)}';
        final stat = await f.stat();
        final current = newestByPage[key];
        if (current == null) {
          newestByPage[key] = (f, stat.modified, stat.size);
        } else if (stat.modified.isAfter(current.$2)) {
          try {
            await current.$1.delete();
            total -= current.$3;
          } catch (_) {}
          newestByPage[key] = (f, stat.modified, stat.size);
        } else {
          try {
            await f.delete();
            total -= stat.size;
          } catch (_) {}
        }
      }
      if (total <= comicCacheCapBytes) return;
      final stats = <(File, DateTime, int)>[];
      for (final f in files) {
        final stat = await f.stat();
        // 上面去重已删的旧图 stat.size 为 -1，跳过免得总量算反。
        if (stat.size < 0) continue;
        stats.add((f, stat.modified, stat.size));
      }
      stats.sort((a, b) => a.$2.compareTo(b.$2));
      for (final (file, _, size) in stats) {
        if (total <= comicCacheCapBytes) break;
        try {
          await file.delete();
          total -= size;
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 清漫画图片落盘缓存：[chapter] 给定只清该章，否则整本。
  /// 清理缓存/移除书架/刷新本章走这里。
  Future<void> clearComicImageCache(String bookId, {int? chapter}) async {
    try {
      final root = await _comicCacheRoot();
      final bookDir = Directory('${root.path}/${_cacheHash(bookId)}');
      if (!await bookDir.exists()) return;
      if (chapter == null) {
        await bookDir.delete(recursive: true);
        return;
      }
      await for (final entity in bookDir.list()) {
        if (entity is File &&
            entity.uri.pathSegments.last.startsWith('${chapter}_')) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// 按 bookId 拉一页漫画图：落盘缓存命中直接出图（重开
  /// 不重新拉），未命中经扩展拉取后落盘。
  Future<Uint8List> fetchComicImageByBook(
    String bookId,
    ComicImage image, {
    int chapter = 0,
    int page = 0,
  }) async {
    // 详情预热首图字节会话命中（batch268）：不读盘不重拉。
    final sessionBytes = _comicImageBytesMemCache[image.url];
    if (sessionBytes != null && sessionBytes.isNotEmpty) {
      return sessionBytes;
    }
    File? cacheFile;
    try {
      cacheFile = await _comicCacheFile(
        bookId,
        image,
        chapter: chapter,
        page: page,
      );
      if (await cacheFile.exists()) {
        final bytes = await cacheFile.readAsBytes();
        if (bytes.isNotEmpty) {
          // 触碰 mtime 供 LRU 淘汰排序（后台，不挡出图）。
          unawaited(
            cacheFile.setLastModified(DateTime.now()).catchError((Object _) {}),
          );
          return bytes;
        }
      }
    } catch (_) {
      cacheFile = null;
    }
    // 本地漫画图片文件直接读，不经扩展。
    if (image.url.startsWith('/') || image.url.startsWith('file://')) {
      final path = image.url.startsWith('file://')
          ? Uri.parse(image.url).toFilePath()
          : image.url;
      final bytes = await File(path).readAsBytes();
      if (bytes.isEmpty) {
        throw const ExtensionException('本地漫画图片读取失败');
      }
      return bytes;
    }
    final ext = (await list())
        .where((e) => bookId.startsWith('ext:${e.config.id}:'))
        .firstOrNull;
    if (ext == null) {
      throw const ExtensionException('找不到这本漫画的扩展，请确认扩展仍已安装');
    }
    final bytes = await fetchComicImageBytes(ext, image);
    _cacheComicImageBytes(image.url, bytes);
    if (cacheFile != null && bytes.isNotEmpty) {
      // 落盘写完再返回（保证重开/删扩展后命中），总量清理
      // 后台限频：旧逻辑等扫全目录算总量才返回堵出图。
      final file = cacheFile;
      try {
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes, flush: false);
        // 同章同页旧地址的图立即删（batch176），不留孤儿等修剪。
        final prefix = '${chapter}_${page}_';
        await for (final entity in file.parent.list()) {
          if (entity is File &&
              entity.path != file.path &&
              entity.uri.pathSegments.last.startsWith(prefix)) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      } catch (_) {}
      unawaited(_trimComicCacheThrottled());
    }
    return bytes;
  }
}

/// 正文纯文本 → 阅读器 blocks（段落切分）。
List<ContentBlock> extensionTextToBlocks(String text) =>
    extensionTextToContentBlocks(text);

String encodeExtensionBlocks(String text) =>
    encodeStoredChapterBlocks(extensionTextToBlocks(text));

/// 图片字节嗅探 MIME（资产表用），认不出按扩展名兜底。
String sniffImageMime(Uint8List b, String url) {
  if (b.length >= 8 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47) {
    return 'image/png';
  }
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (b.length >= 6 && String.fromCharCodes(b.take(4)) == 'GIF8') {
    return 'image/gif';
  }
  if (b.length >= 12 &&
      String.fromCharCodes(b.take(4)) == 'RIFF' &&
      String.fromCharCodes(b.skip(8).take(4)) == 'WEBP') {
    return 'image/webp';
  }
  final lower = url.toLowerCase();
  if (lower.contains('.png')) return 'image/png';
  if (lower.contains('.gif')) return 'image/gif';
  if (lower.contains('.webp')) return 'image/webp';
  return 'image/jpeg';
}

/// 从图片头解析宽高比（PNG/JPEG/GIF/WebP），分页预留正确高度；
/// 解析不出返回 null，阅读器用默认图高。
double? imageAspectRatio(Uint8List b) {
  int be32(int o) =>
      (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
  int be16(int o) => (b[o] << 8) | b[o + 1];
  int le16(int o) => b[o] | (b[o + 1] << 8);
  try {
    if (b.length >= 24 && b[0] == 0x89 && b[1] == 0x50) {
      final w = be32(16), h = be32(20);
      if (w > 0 && h > 0) return w / h;
    }
    if (b.length >= 10 && String.fromCharCodes(b.take(4)) == 'GIF8') {
      final w = le16(6), h = le16(8);
      if (w > 0 && h > 0) return w / h;
    }
    if (b.length >= 30 &&
        String.fromCharCodes(b.take(4)) == 'RIFF' &&
        String.fromCharCodes(b.skip(8).take(4)) == 'WEBP') {
      final kind = String.fromCharCodes(b.skip(12).take(4));
      if (kind == 'VP8X') {
        final w = 1 + (b[24] | (b[25] << 8) | (b[26] << 16));
        final h = 1 + (b[27] | (b[28] << 8) | (b[29] << 16));
        return w / h;
      }
      if (kind == 'VP8L' && b.length >= 25) {
        final bits = b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24);
        final w = 1 + (bits & 0x3FFF);
        final h = 1 + ((bits >> 14) & 0x3FFF);
        return w / h;
      }
      if (kind == 'VP8 ' && b.length >= 30) {
        final w = le16(26) & 0x3FFF, h = le16(28) & 0x3FFF;
        if (w > 0 && h > 0) return w / h;
      }
    }
    if (b.length >= 4 && b[0] == 0xFF && b[1] == 0xD8) {
      var o = 2;
      while (o + 9 < b.length) {
        if (b[o] != 0xFF) break;
        final marker = b[o + 1];
        if (marker >= 0xC0 &&
            marker <= 0xCF &&
            marker != 0xC4 &&
            marker != 0xC8 &&
            marker != 0xCC) {
          final h = be16(o + 5), w = be16(o + 7);
          if (w > 0 && h > 0) return w / h;
          break;
        }
        o += 2 + be16(o + 2);
      }
    }
  } catch (_) {}
  return null;
}
