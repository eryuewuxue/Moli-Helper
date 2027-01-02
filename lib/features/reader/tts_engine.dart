import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/content_block.dart';
import '../../data/library_repository.dart';
import '../extensions/paragraph_comments.dart';
import 'cover_artwork.dart';
import 'playback_arbiter.dart';
import 'tts_rule.dart';

@immutable
class TtsVoiceInfo {
  const TtsVoiceInfo({
    required this.name,
    required this.locale,
    required this.online,
    required this.installed,
  });

  final String name;
  final String locale;
  final bool online;
  final bool installed;

  String get languageLabel {
    final tag = locale.toLowerCase().replaceAll('_', '-');
    if (tag.startsWith('zh') ||
        tag.startsWith('cmn') ||
        tag.startsWith('yue')) {
      return '中文';
    }
    if (tag.startsWith('en')) return 'English';
    if (tag.startsWith('ja')) return '日本語';
    if (tag.startsWith('ko')) return '한국어';
    return locale;
  }

  String get label => '$languageLabel · ${online ? '在线音色' : '本地音色'}';

  factory TtsVoiceInfo.fromMap(Object? value) {
    final map = value is Map ? value : const <Object?, Object?>{};
    return TtsVoiceInfo(
      name: '${map['name'] ?? ''}',
      locale: '${map['locale'] ?? ''}',
      online: map['online'] == true,
      installed: map['installed'] != false,
    );
  }
}

/// 保存的声音值归一化（batch302）：系统默认、TTS 规则音色；
/// 旧版软件自带微软组存下的 `edge:shortName` 迁移到内置
/// Edge 规则音色 `ttsrule:edge-tts:shortName`，未知旧值回
/// 系统默认。微软组已删除，音色只来自已启用 TTS 规则。
String normalizeTtsVoiceId(String? saved) {
  if (saved == null || saved.isEmpty) return '';
  if (saved.startsWith('edge:')) {
    final shortName = saved.substring('edge:'.length);
    if (builtinEdgeTtsVoices.any((v) => v.id == shortName)) {
      return builtinEdgeVoiceId(shortName);
    }
    return '';
  }
  if (parseTtsRuleVoiceId(saved) != null) return saved;
  return '';
}

@immutable
class SystemTtsStatus {
  const SystemTtsStatus({
    this.state = 'idle',
    this.chunkIndex = 0,
    this.chunkCount = 0,
    this.error = '',
    this.notice = '',
    this.voices = const [],
    this.spokenOffset = 0,
  });

  final String state;
  final int chunkIndex;
  final int chunkCount;
  final String error;

  /// 非致命提示（如在线合成失败已回退系统声音），朗读继续。
  final String notice;
  final List<TtsVoiceInfo> voices;

  /// 当前合并组内已读到的字符偏移（batch297 高亮映射回原句）。
  final int spokenOffset;

  factory SystemTtsStatus.fromMap(Object? value) {
    final map = value is Map ? value : const <Object?, Object?>{};
    final rawVoices = map['voices'];
    final voices = rawVoices is List
        ? rawVoices
              .map(TtsVoiceInfo.fromMap)
              .where((voice) => voice.name.isNotEmpty)
              .toList()
        : const <TtsVoiceInfo>[];
    return SystemTtsStatus(
      state: '${map['state'] ?? 'idle'}',
      chunkIndex: (map['chunkIndex'] as num?)?.toInt() ?? 0,
      chunkCount: (map['chunkCount'] as num?)?.toInt() ?? 0,
      error: '${map['error'] ?? ''}',
      notice: '${map['notice'] ?? ''}',
      voices: voices,
      spokenOffset: (map['spokenOffset'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Thin bridge to the Android playback service. All failures are surfaced to
/// the controller, which keeps retry and platform fallbacks in the UI.
class SystemTtsBridge {
  const SystemTtsBridge();

  static const MethodChannel _channel = MethodChannel('com.moli.reader/tts');

  Future<void> prepare() => _channel.invokeMethod<void>('prepare');

  Future<void> play({
    required String title,
    required String bookTitle,
    required List<String> chunks,
    required int index,
    required double speed,
    required String voice,
    List<String> voices = const [],
    Uint8List? coverBytes,
  }) => _channel.invokeMethod<void>('play', {
    'title': title,
    'bookTitle': bookTitle,
    'chunks': chunks,
    'index': index,
    'speed': speed,
    'voice': voice,
    'voices': voices,
    // 岛/通知封面：书籍封面字节（无封面为 null，系统默认图）。
    'coverBytes': coverBytes,
  });

  Future<void> playFile({
    required String filePath,
    required String text,
    required String title,
    required String bookTitle,
    required double speed,
    Uint8List? coverBytes,
  }) => _channel.invokeMethod<void>('playFile', {
    'filePath': filePath,
    'text': text,
    'title': title,
    'bookTitle': bookTitle,
    'speed': speed,
    'coverBytes': coverBytes,
  });

  Future<void> pause() => _channel.invokeMethod<void>('pause');

  Future<void> resume() => _channel.invokeMethod<void>('resume');

  Future<void> stop() => _channel.invokeMethod<void>('stop');

  Future<void> setSpeed(double speed) =>
      _channel.invokeMethod<void>('setSpeed', {'speed': speed});

  Future<void> setVoice(String voice) =>
      _channel.invokeMethod<void>('setVoice', {'voice': voice});

  Future<void> jump(int index) =>
      _channel.invokeMethod<void>('jump', {'index': index});

  Future<SystemTtsStatus> status() async {
    return SystemTtsStatus.fromMap(
      await _channel.invokeMethod<Object?>('status'),
    );
  }
}

/// Splits chapter text on sentence boundaries, keeping each spoken chunk short
/// enough for the platform engine to report progress and resume reliably.
List<String> splitForSpeech(String text, {int limit = 260}) {
  final normalized = text
      .replaceAll('\r\n', '\n')
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .trim();
  if (normalized.isEmpty) return const [];
  final chunks = <String>[];
  var buffer = StringBuffer();

  void emit() {
    final value = buffer.toString().trim();
    if (value.isNotEmpty) chunks.add(value);
    buffer = StringBuffer();
  }

  for (final paragraph in normalized.split('\n')) {
    final line = paragraph.trim();
    if (line.isEmpty) continue;
    var sentence = StringBuffer();
    void flushSentence() {
      final value = sentence.toString().trim();
      if (value.isEmpty) return;
      sentence = StringBuffer();
      if (buffer.length + value.length > limit) emit();
      buffer.write(value);
      if (buffer.length >= limit) emit();
    }

    for (final rune in line.runes) {
      final character = String.fromCharCode(rune);
      sentence.write(character);
      if ('。！？；.!?;'.contains(character)) flushSentence();
    }
    flushSentence();
    if (buffer.isNotEmpty) emit();
  }
  emit();
  return chunks;
}

/// batch300 章节名朗读结果：章节名作为第 1 个旁白句，
/// 与正文共用同一套 chunk 下标，跳句/高亮/进度口径一致。
class TtsChapterSpeechChunks {
  const TtsChapterSpeechChunks({
    required this.chunks,
    required this.roles,
    required this.speakers,
    required this.hasChapterTitle,
  });

  final List<String> chunks;
  final List<String> roles;
  final List<String> speakers;
  final bool hasChapterTitle;
}

String _speechTitleKey(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

/// [text] 以 [titleKey] 开头时，返回标题在原文中的结束下标；
/// 忽略空格与标点差异（如「第一章：风起」对「第一章 风起」）。
int? _speechTitlePrefixEnd(String text, String titleKey) {
  if (titleKey.isEmpty) return null;
  var keyIndex = 0;
  for (var i = 0; i < text.length; i++) {
    final key = _speechTitleKey(text[i]);
    if (key.isEmpty) continue;
    if (key != titleKey[keyIndex]) return null;
    keyIndex++;
    if (keyIndex == titleKey.length) return i + 1;
  }
  return null;
}

/// 每章开始先读章节名（旁白），再读正文。
///
/// 正文首句已是同名标题时只保留一份；首句是带副标题的
/// 标题行时读该行本身，不再叠加目录标题；长句以标题加
/// 分隔符开头时剥掉重复前缀，标题单独成句、正文照读。
TtsChapterSpeechChunks prependChapterTitleForSpeech({
  required String chapterTitle,
  required List<String> chunks,
  required List<String> roles,
  required List<String> speakers,
}) {
  String roleAt(int i) => i < roles.length ? roles[i] : 'narrator';
  String speakerAt(int i) => i < speakers.length ? speakers[i] : '';
  final title = chapterTitle.trim().replaceAll(RegExp(r'\s+'), ' ');
  final bodyChunks = <String>[];
  final bodyRoles = <String>[];
  final bodySpeakers = <String>[];
  for (var i = 0; i < chunks.length; i++) {
    final chunk = chunks[i].trim();
    if (chunk.isEmpty) continue;
    bodyChunks.add(chunk);
    bodyRoles.add(roleAt(i));
    bodySpeakers.add(speakerAt(i));
  }
  if (title.isEmpty) {
    return TtsChapterSpeechChunks(
      chunks: bodyChunks,
      roles: bodyRoles,
      speakers: bodySpeakers,
      hasChapterTitle: false,
    );
  }
  if (bodyChunks.isEmpty) {
    return TtsChapterSpeechChunks(
      chunks: [title],
      roles: const ['narrator'],
      speakers: const [''],
      hasChapterTitle: true,
    );
  }

  final titleKey = _speechTitleKey(title);
  final first = bodyChunks.first;
  final firstKey = _speechTitleKey(first);
  if (firstKey == titleKey) {
    return TtsChapterSpeechChunks(
      chunks: [title, ...bodyChunks.skip(1)],
      roles: ['narrator', ...bodyRoles.skip(1)],
      speakers: ['', ...bodySpeakers.skip(1)],
      hasChapterTitle: true,
    );
  }

  final prefixEnd = _speechTitlePrefixEnd(first, titleKey);
  if (prefixEnd != null) {
    final rest = first.substring(prefixEnd);
    final stripped = rest.replaceFirst(
      RegExp(r'^[\s:：\-—–·|/\\，。！？；,.!?;]+'),
      '',
    );
    final hadSeparator = stripped.length != rest.length;
    // 首句是标题行（含副标题）：整行即章节名，只读一遍。
    final headingLike =
        bodyRoles.first == 'narrator' &&
        first.length <= 64 &&
        first.length <= title.length + 32 &&
        !RegExp(r'[。！？；.!?;]')
            .hasMatch(first.replaceFirst(RegExp(r'[。！？；.!?;]+$'), ''));
    if (headingLike) {
      return TtsChapterSpeechChunks(
        chunks: bodyChunks,
        roles: ['narrator', ...bodyRoles.skip(1)],
        speakers: ['', ...bodySpeakers.skip(1)],
        hasChapterTitle: true,
      );
    }
    if (hadSeparator && stripped.isNotEmpty) {
      // 长句以「标题 + 分隔符 + 正文」开头：剥掉重复标题，
      // 余下正文保留原角色/说话人，标题单独旁白成句。
      return TtsChapterSpeechChunks(
        chunks: [title, stripped, ...bodyChunks.skip(1)],
        roles: ['narrator', bodyRoles.first, ...bodyRoles.skip(1)],
        speakers: ['', bodySpeakers.first, ...bodySpeakers.skip(1)],
        hasChapterTitle: true,
      );
    }
  }

  return TtsChapterSpeechChunks(
    chunks: [title, ...bodyChunks],
    roles: ['narrator', ...bodyRoles],
    speakers: ['', ...bodySpeakers],
    hasChapterTitle: true,
  );
}

String ttsErrorText(Object error) {
  if (error is PlatformException) {
    final detail = error.message?.trim();
    if (detail != null && detail.isNotEmpty) return detail;
  }
  if (error is MissingPluginException) return '当前设备不支持系统朗读';
  final value = error.toString().replaceFirst('Exception: ', '').trim();
  return value.isEmpty ? '朗读暂时不可用' : value;
}

/// Chapter lookup handed to [TtsReadingController.start] by the reader.
///
/// Online preview books are not on the shelf, so their chapters live in the
/// reader's source TOC instead of the local chapter tables; and whichever
/// book is being read already holds the current chapter's parsed blocks, so
/// TTS can start speaking without another repository read or source fetch.
class TtsChapterSource {
  const TtsChapterSource({required this.chapters, required this.load});

  final List<ChapterMeta> chapters;
  final Future<LoadedChapterContent> Function(ChapterMeta meta) load;
}

/// One app-wide playback controller. It lives above routes, so a chapter keeps
/// reading after the TTS page (or the whole screen) goes away, and advances to
/// the next chapter while the app is in the background.
class TtsReadingController extends ChangeNotifier {
  TtsReadingController._() : _bridge = const SystemTtsBridge();

  /// An isolated controller for deterministic tests; production continues to
  /// use [instance]. No platform calls are made unless a method is invoked.
  @visibleForTesting
  TtsReadingController.testing({
    SystemTtsBridge bridge = const SystemTtsBridge(),
    LibraryRepository? repository,
    Book? book,
    List<ChapterMeta> chapters = const [],
    List<String> chunks = const [],
    String initialState = 'speaking',
    int chunkIndex = 0,
  }) : _bridge = bridge,
       _repository = repository,
       _book = book,
       _chapters = chapters,
       _chunks = chunks,
       state = initialState,
       _chunkIndex = chunkIndex;

  static final TtsReadingController instance = TtsReadingController._();

  final SystemTtsBridge _bridge;
  LibraryRepository? _repository;
  Book? _book;
  TtsChapterSource? _chapterSource;
  List<ChapterMeta> _chapters = const [];
  List<String> _chunks = const [];
  List<String> _chunkRoles = const [];
  List<String> _chunkSpeakers = const [];
  List<String> _chunkVoices = const [];

  /// batch297 短句合并组与已下发给原生服务的组列表。
  /// 原句 [_chunks] 仍是高亮/跳句粒度；原生 status 的
  /// chunkIndex 是组下标，靠 [_sentUnits] 映射回原句。
  List<TtsPlaybackUnit> _units = const [];
  List<TtsPlaybackUnit> _sentUnits = const [];
  int _prefetchSerial = 0;

  /// batch300：当前章第 1 句是章节名（旁白），单独成组
  /// 不与正文首句短句合并，读完有自然停顿再进正文。
  bool _hasChapterTitleChunk = false;

  /// 按书角色表（batch294）：已知角色名 + 名字→音色映射。
  TtsCharacterVoices characterVoices = const TtsCharacterVoices();
  List<TtsRule> ttsRules = const [];
  bool multiSpeaker = false;
  bool genderHeuristic = true;
  bool ruleFallback = true;
  Map<String, String> multiVoices = const {};
  TtsRuleSynthesizer? _synthesizer;
  bool _onlineMode = false;
  bool _onlineAdvancing = false;

  /// 合成/准备中被暂停（batch296）：待播的旧句已被 epoch
  /// 作废，恢复时重新下发当前句，而不是 resume 原生旧句。
  bool _pausedDuringPrepare = false;
  int _chapterPosition = 0;
  int _chunkIndex = 0;
  int _epoch = 0;
  Timer? _poller;
  int? _pollerEpoch;
  int? _pollingEpoch;
  bool _advancing = false;
  bool _disposed = false;

  /// 在朗读页点暂停后为 true：离开朗读页不弹迷你播放条。
  /// 在迷你条自身点暂停不置位，浮窗保留。恢复播放即清除。
  bool _miniPlayerSuppressed = false;

  /// Selection read-aloud (选区朗读): speaks only the selected
  /// chunks in place, never enters the TTS page, never shows the
  /// mini player, and never advances to the next chapter.
  bool _selectionSpeech = false;

  String state = 'idle';
  String chapterTitle = '';
  String error = '';

  /// 在线合成失败回退等非致命提示，朗读页横幅展示，可关闭。
  String notice = '';

  /// 正在试听的声音 id（'' 为系统默认）；null 表示未在试听。
  String? previewingVoiceId;

  /// 原生服务里装的是不是本书段落；试听后为 false，
  /// 恢复播放须重新下发本书段落而不是 resume 试听句。
  bool _serviceHasBookChunks = false;
  double speed = 1.0;
  String voiceName = '';
  bool autoNext = true;
  List<TtsVoiceInfo> voices = const [];
  bool loading = false;

  Book? get book => _book;

  /// 迷你播放条回听书页时需要；与 [book] 同生命周期。
  LibraryRepository? get repository => _repository;

  /// 截图/测试给单例播种迷你播放条状态（不触原生通道）；
  /// 用完以 stop() 复位到 idle。
  @visibleForTesting
  void debugSeedMiniPlayer({
    required Book book,
    required String chapterTitle,
    String state = 'speaking',
    bool hasNextChapter = false,
    bool miniPlayerSuppressed = false,
    String voiceName = '',
    String notice = '',
  }) {
    this.voiceName = voiceName;
    this.notice = notice;
    _miniPlayerSuppressed = miniPlayerSuppressed;
    _book = book;
    _chapterPosition = 0;
    _chapters = hasNextChapter
        ? [
            ChapterMeta(index: 0, title: '第一章', wordCount: 0),
            ChapterMeta(index: 1, title: '第二章', wordCount: 0),
          ]
        : const [];
    this.chapterTitle = chapterTitle;
    this.state = state;
    loading = false;
    error = '';
    notifyListeners();
  }

  List<ChapterMeta> get chapters => _chapters;
  int get chapterPosition => _chapterPosition;
  List<String> get chunks => _chunks;
  List<String> get chunkRoles => _chunkRoles;
  List<String> get chunkSpeakers => _chunkSpeakers;

  /// 测试：给定段/角色/说话人，返回解析出的每段音色。
  @visibleForTesting
  List<String> debugResolveVoices(
    List<String> chunks,
    List<String> roles,
    List<String> speakers,
  ) {
    _chunks = chunks;
    _chunkRoles = roles;
    _chunkSpeakers = speakers;
    _hasChapterTitleChunk = false;
    _resolveChunkVoices();
    return _chunkVoices;
  }

  List<String> get chunkVoices => _chunkVoices;
  List<TtsPlaybackUnit> get playbackUnits => _units;
  int get chunkIndex => _chunkIndex;
  int get chunkCount => _chunks.length;
  ChapterMeta? get currentChapter =>
      _chapterPosition >= 0 && _chapterPosition < _chapters.length
      ? _chapters[_chapterPosition]
      : null;
  bool get canNextChapter => _chapterPosition + 1 < _chapters.length;
  bool get canPreviousChapter => _chapterPosition > 0;
  bool get isSpeaking => state == 'speaking';
  bool get isPaused => state == 'paused';

  /// 迷你播放条是否应隐藏：仅「朗读页暂停」时隐藏，
  /// 朗读中/准备中、迷你条自身暂停时照常显示。
  bool get isSelectionSpeech => _selectionSpeech;
  bool get miniPlayerHidden =>
      _selectionSpeech || (_miniPlayerSuppressed && state == 'paused');
  bool get isActive =>
      const {'speaking', 'paused', 'preparing', 'loading'}.contains(state);
  String? get currentText => _chunkIndex >= 0 && _chunkIndex < _chunks.length
      ? _chunks[_chunkIndex]
      : null;

  bool _isCurrent(int epoch) => !_disposed && epoch == _epoch;

  @visibleForTesting
  Future<void> debugRefreshStatus() => _refreshStatus(_epoch);

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _epoch++;
    _stopPolling();
    _pollingEpoch = null;
    super.dispose();
  }

  Future<void> _loadVoiceSettings(LibraryRepository repository) async {
    voiceName = normalizeTtsVoiceId(
      await repository.getSetting('tts_voice_v1'),
    );
    multiSpeaker = await repository.getSetting('tts_multi_v1') == '1';
    genderHeuristic = await repository.getSetting('tts_multi_gender_v1') != '0';
    ruleFallback = await repository.getSetting('tts_rule_fallback_v1') != '0';
    try {
      final raw = await repository.getSetting('tts_multi_voices_v1');
      if (raw != null) {
        multiVoices = {
          for (final e in (jsonDecode(raw) as Map).entries)
            '${e.key}': normalizeTtsVoiceId('${e.value}'),
        };
      }
    } catch (_) {}
    ttsRules = await loadTtsRules(repository);
    final bookId = _book?.id;
    characterVoices = bookId == null
        ? const TtsCharacterVoices()
        : await loadTtsCharacterVoices(repository, bookId);
  }

  /// 内置 Edge 是否可用：规则未加载（ttsRules 空）时按
  /// 开箱即有处理；加载后以在册且启用为准，删除/停用后
  /// 男女档默认回跟随当前音色，不指向不存在的规则。
  bool get builtinEdgeEnabled =>
      ttsRules.isEmpty ||
      ttsRules.any((r) => r.id == builtinEdgeTtsRuleId && r.enabled);

  String defaultMultiVoiceId(String role) {
    if (!builtinEdgeEnabled) return voiceName;
    return switch (role) {
      'male' => builtinEdgeVoiceId('zh-CN-YunxiNeural'),
      'female' => builtinEdgeVoiceId('zh-CN-XiaoxiaoNeural'),
      _ => voiceName,
    };
  }

  String _voiceForRole(String role) {
    if (!multiSpeaker) return voiceName;
    final mapped = multiVoices[role];
    if (mapped != null && mapped.isNotEmpty) return mapped;
    return defaultMultiVoiceId(role);
  }

  /// 名字映射优先于性别粗分：映射值 role:male 等跟随该档，
  /// system 为系统默认，其余为具体音色 id。
  String _voiceForChunk(int index) {
    final role = index < _chunkRoles.length ? _chunkRoles[index] : 'narrator';
    if (!multiSpeaker) return voiceName;
    final speaker = index < _chunkSpeakers.length ? _chunkSpeakers[index] : '';
    // 用户定音色优先；未定则用自动分配（batch297）。
    final mapped = speaker.isEmpty
        ? null
        : characterVoices.voices[speaker] ??
              characterVoices.autoVoices[speaker];
    if (mapped != null && mapped.isNotEmpty) {
      if (mapped == 'system') return '';
      if (mapped.startsWith('role:')) {
        return _voiceForRole(mapped.substring(5));
      }
      return normalizeTtsVoiceId(mapped);
    }
    // batch299：手动角色未选音色（且未自动分配）即系统
    // 默认，不跟随男女粗分档。
    if (speaker.isNotEmpty && characterVoices.names.contains(speaker)) {
      return '';
    }
    return _voiceForRole(role);
  }

  void _resolveChunkVoices({int? breakAt}) {
    _chunkVoices = [for (var i = 0; i < _chunks.length; i++) _voiceForChunk(i)];
    _onlineMode = _chunkVoices.any((v) => parseTtsRuleVoiceId(v) != null);
    _units = buildTtsPlaybackUnits(
      chunks: _chunks,
      roles: _chunkRoles,
      speakers: _chunkSpeakers,
      voices: _chunkVoices,
      breakAt: breakAt,
      // 章节名单独成组，不与正文首句合并（batch300）。
      breakBefore: _hasChapterTitleChunk && _chunks.length > 1
          ? const {1}
          : const {},
      // 短句合并是多人朗读优化；单人朗读保持原句下发。
      shortChars: multiSpeaker ? 18 : -1,
    );
  }

  TtsPlaybackUnit? _unitAt(int chunkIndex) {
    for (final unit in _units) {
      if (unit.contains(chunkIndex)) return unit;
    }
    return null;
  }

  /// batch297 同性别角色自动分声：手动角色在本章以明确
  /// 男女档出现、且用户未定音色/未退出自动时，从可用
  /// 音色池分配未被同性别角色占用的声音并持久化。
  /// 池耗尽才循环复用；性别未明不分配，等后续章节识别。
  void _autoAssignCharacterVoices() {
    if (!multiSpeaker || characterVoices.names.isEmpty) return;
    final genderByName = <String, String>{};
    for (var i = 0; i < _chunks.length; i++) {
      final speaker = i < _chunkSpeakers.length ? _chunkSpeakers[i] : '';
      final role = i < _chunkRoles.length ? _chunkRoles[i] : '';
      if (speaker.isNotEmpty && (role == 'male' || role == 'female')) {
        genderByName[speaker] = role;
      }
    }
    final auto = {...characterVoices.autoVoices};
    var changed = false;
    for (final name in characterVoices.names) {
      if (characterVoices.voices.containsKey(name) ||
          auto.containsKey(name) ||
          characterVoices.autoOptOut.contains(name)) {
        continue;
      }
      final gender = genderByName[name];
      if (gender == null) continue;
      final pool = _voicePoolForGender(gender);
      if (pool.isEmpty) continue;
      final used = <String>{
        for (final e in characterVoices.voices.entries)
          if (genderByName[e.key] == gender) normalizeTtsVoiceId(e.value),
        for (final e in auto.entries)
          if (genderByName[e.key] == gender) normalizeTtsVoiceId(e.value),
        _voiceForRole(gender),
      };
      final chosen = pool.firstWhere(
        (v) => !used.contains(v),
        orElse: () => pool[auto.length % pool.length],
      );
      auto[name] = chosen;
      changed = true;
    }
    if (!changed) return;
    characterVoices = TtsCharacterVoices(
      known: characterVoices.known,
      voices: characterVoices.voices,
      autoVoices: auto,
      autoOptOut: characterVoices.autoOptOut,
    );
    _persistCharacterVoices();
  }

  List<String> _voicePoolForGender(String gender) {
    final base = _voiceForRole(gender);
    final parsed = parseTtsRuleVoiceId(base);
    if (parsed != null) {
      final rule = ttsRules
          .where((r) => r.id == parsed.ruleId && r.enabled)
          .firstOrNull;
      if (rule != null) {
        final matching = [
          for (final v in rule.voices)
            if (v.role == gender) ttsRuleVoiceId(rule.id, v.id),
        ];
        final rest = [
          for (final v in rule.voices)
            if (v.role != gender && v.role != 'narrator')
              ttsRuleVoiceId(rule.id, v.id),
        ];
        if (matching.isNotEmpty) return [...matching, ...rest];
      }
    }
    // batch302：自动分声池来自内置 Edge 规则同性别音色；
    // 规则已删除/停用则不分配（返回空池）。
    if (!builtinEdgeEnabled) return const [];
    final pool = [
      for (final v in builtinEdgeTtsVoices)
        if (v.role == gender || (gender == 'male' && v.role == 'narrator'))
          builtinEdgeVoiceId(v.id),
    ];
    // 当前档音色排首位作占用基准，其余依次分配给角色。
    return [if (pool.contains(base)) base, ...pool.where((v) => v != base)];
  }

  /// [chapterIndex] is the chapter number from [ChapterMeta.index].
  Future<void> start({
    required LibraryRepository repository,
    required Book book,
    required int chapterIndex,
    TtsChapterSource? chapterSource,
  }) async {
    if (_disposed) return;
    // Tapping the floating tag again while this book is active only returns to
    // the page; it never restarts the current sentence.
    final isSameBook = _book?.id == book.id;
    if (isSameBook &&
        const {'speaking', 'paused', 'preparing', 'loading'}.contains(state)) {
      if (chapterIndex == currentChapter?.index) return;
    }
    final epoch = ++_epoch;
    _stopPolling();
    _pollingEpoch = null;
    _repository = repository;
    _book = book;
    // Keep a preview/reader chapter source when the same book is re-opened
    // without one (mini player), otherwise adopt the caller's source.
    if (!isSameBook || chapterSource != null) {
      _chapterSource = chapterSource;
    }
    _advancing = false;
    _selectionSpeech = false;
    _miniPlayerSuppressed = false;
    _chunks = const [];
    _hasChapterTitleChunk = false;
    _chunkIndex = 0;
    _chapterPosition = 0;
    loading = true;
    error = '';
    state = 'loading';
    notifyListeners();
    try {
      final savedSpeed = double.tryParse(
        await repository.getSetting('tts_speed_v1') ?? '',
      );
      if (!_isCurrent(epoch)) return;
      if (savedSpeed != null && savedSpeed >= 0.5 && savedSpeed <= 2.5)
        speed = savedSpeed;
      final savedAuto = await repository.getSetting('tts_auto_next_v1');
      if (!_isCurrent(epoch)) return;
      if (savedAuto != null) autoNext = savedAuto == '1' || savedAuto == 'true';
      await _loadVoiceSettings(repository);
      if (!_isCurrent(epoch)) return;
      notice = '';
      final source = _chapterSource;
      final metas =
          source?.chapters ?? await repository.getChapterMetas(book.id);
      if (!_isCurrent(epoch)) return;
      _chapters = metas;
      if (metas.isEmpty) {
        loading = false;
        state = 'error';
        error = '本书没有可朗读的章节';
        notifyListeners();
        return;
      }
      final requestedPosition = metas.indexWhere(
        (meta) => meta.index == chapterIndex,
      );
      _chapterPosition = requestedPosition < 0 ? 0 : requestedPosition;
      await _loadChapter(_chapterPosition, autoPlay: true);
    } catch (exception) {
      if (!_isCurrent(epoch)) return;
      loading = false;
      state = 'error';
      error = ttsErrorText(exception);
      notifyListeners();
    }
  }

  Future<void> _loadChapter(int position, {bool autoPlay = true}) async {
    if (_disposed) return;
    final repository = _repository;
    final book = _book;
    final chapterSource = _chapterSource;
    if (repository == null ||
        book == null ||
        position < 0 ||
        position >= _chapters.length)
      return;
    final epoch = ++_epoch;
    _stopPolling();
    _pollingEpoch = null;
    loading = true;
    error = '';
    state = 'loading';
    _advancing = false;
    notifyListeners();
    try {
      var cursor = position;
      List<String> spoken = const [];
      List<String> spokenRoles = const [];
      List<String> spokenSpeakers = const [];
      var spokenHasChapterTitle = false;
      while (cursor >= 0 && cursor < _chapters.length) {
        final meta = _chapters[cursor];
        final LoadedChapterContent loaded;
        if (chapterSource != null) {
          // Preview source chapters / reader preloaded chapter: no local
          // chapter row exists, read straight through the supplied source.
          loaded = await chapterSource.load(meta);
          if (!_isCurrent(epoch)) return;
        } else {
          final chapter = await repository.getChapter(book.id, meta.index);
          if (!_isCurrent(epoch)) return;
          if (chapter == null) {
            cursor++;
            continue;
          }
          loaded = await repository.loadChapterContent(book, chapter);
          if (!_isCurrent(epoch)) return;
        }
        final text = loaded.blocks
            .where(
              (block) =>
                  block.type != BlockType.divider && !isCommentBoxBlock(block),
            )
            .map(
              (block) =>
                  block.text.trim().replaceFirst(RegExp(r'\s*💬[\d.]+万?$'), ''),
            )
            .where((value) => value.isNotEmpty)
            .join('\n');
        if (multiSpeaker) {
          final segments = splitForMultiSpeech(
            text,
            genderHeuristic: genderHeuristic,
            knownSpeakers: characterVoices.names,
          );
          spoken = [for (final seg in segments) seg.text];
          spokenRoles = [for (final seg in segments) seg.role];
          spokenSpeakers = [for (final seg in segments) seg.speaker];
        } else {
          spoken = splitForSpeech(text);
          spokenRoles = List.filled(spoken.length, 'narrator');
          spokenSpeakers = List.filled(spoken.length, '');
        }
        // batch300：每章先以旁白音色读章节名，再读正文；
        // 正文首行同名去重，不读两遍。章节名计入 chunk
        // 下标，跳句/高亮/进度与正文同一口径。
        final withTitle = prependChapterTitleForSpeech(
          chapterTitle: meta.title,
          chunks: spoken,
          roles: spokenRoles,
          speakers: spokenSpeakers,
        );
        spoken = withTitle.chunks;
        spokenRoles = withTitle.roles;
        spokenSpeakers = withTitle.speakers;
        spokenHasChapterTitle = withTitle.hasChapterTitle;
        if (spoken.isNotEmpty) {
          _chapterPosition = cursor;
          chapterTitle = meta.title;
          break;
        }
        cursor++;
      }
      if (!_isCurrent(epoch)) return;
      if (spoken.isEmpty) {
        loading = false;
        state = 'error';
        error = '本书没有可朗读的文字';
        notifyListeners();
        return;
      }
      _chunks = spoken;
      _chunkRoles = spokenRoles;
      _chunkSpeakers = spokenSpeakers;
      _hasChapterTitleChunk = spokenHasChapterTitle;
      // batch296：识别到的说话人不进角色列表，面板只留
      // 用户手动添加的角色；speaker 仍用于名字命中映射。
      _autoAssignCharacterVoices();
      _resolveChunkVoices();
      _chunkIndex = 0;
      loading = false;
      if (autoPlay) {
        await _playCurrent(epoch);
      } else {
        state = 'paused';
        notifyListeners();
      }
    } catch (exception) {
      if (!_isCurrent(epoch)) return;
      loading = false;
      state = 'error';
      error = ttsErrorText(exception);
      notifyListeners();
    }
  }

  Future<void> _playCurrent(int epoch) async {
    if (!_isCurrent(epoch)) return;
    final repository = _repository;
    final book = _book;
    if (repository == null || book == null || _chunks.isEmpty) return;
    state = 'preparing';
    error = '';
    notice = '';
    previewingVoiceId = null;
    _pausedDuringPrepare = false;
    _serviceHasBookChunks = true;
    notifyListeners();
    try {
      await PlaybackArbiter.pauseAudio();
      await PlaybackArbiter.pauseVideo();
      await _bridge.prepare();
      if (!_isCurrent(epoch)) return;
      if (_onlineMode) {
        await _playOnlineChunk(epoch);
        return;
      }
      final cover = await artworkBytes(
        await loadBookCoverBytes(repository, book),
      );
      if (!_isCurrent(epoch)) return;
      // 从当前原句处断开合并组，跳到组中间也精确起播；
      // 原生收到的是合并组文本，status 组下标再映射回原句。
      _resolveChunkVoices(breakAt: _chunkIndex);
      _sentUnits = _units;
      final unitIndex = _sentUnits.indexWhere((u) => u.contains(_chunkIndex));
      await _bridge.play(
        title: chapterTitle,
        bookTitle: book.title,
        chunks: [for (final u in _sentUnits) u.text],
        index: unitIndex < 0 ? 0 : unitIndex,
        speed: speed,
        voice: voiceName,
        voices: multiSpeaker ? [for (final u in _sentUnits) u.voice] : const [],
        coverBytes: cover,
      );
      if (!_isCurrent(epoch)) return;
      state = 'speaking';
      loading = false;
      notifyListeners();
      _startPolling(epoch);
      await _refreshStatus(epoch);
    } catch (exception) {
      if (!_isCurrent(epoch)) return;
      loading = false;
      state = 'error';
      error = ttsErrorText(exception);
      nowPlayingNotice(exception);
      notifyListeners();
    }
  }

  /// 在线规则逐句播放（batch293）：合成当前句落缓存后原生
  /// 播文件，播完由状态轮询推进；下一句提前合成预取。
  Future<void> _playOnlineChunk(int epoch) async {
    final repository = _repository;
    final book = _book;
    if (repository == null || book == null) return;
    if (_chunkIndex >= _chunks.length) {
      state = 'completed';
      loading = false;
      notifyListeners();
      if (autoNext && canNextChapter && !_advancing) {
        _advancing = true;
        unawaited(_loadChapter(_chapterPosition + 1, autoPlay: true));
      }
      return;
    }
    state = 'preparing';
    notifyListeners();
    final index = _chunkIndex;
    // 跳到合并组中间时从该原句断开重组，跳句粒度不变。
    if (_unitAt(index)?.start != index) {
      _resolveChunkVoices(breakAt: index);
    }
    final unit = _unitAt(index);
    final unitText = unit?.text ?? _chunks[index];
    _sentUnits = unit == null ? const [] : [unit];
    final voice = unit?.voice ?? voiceName;
    final role = unit?.role ?? 'narrator';
    try {
      final cover = await artworkBytes(
        await loadBookCoverBytes(repository, book),
      );
      if (!_isCurrent(epoch)) return;
      final parsed = parseTtsRuleVoiceId(voice);
      if (parsed == null) {
        await _bridge.play(
          title: chapterTitle,
          bookTitle: book.title,
          chunks: [unitText],
          index: 0,
          speed: speed,
          voice: voice,
          coverBytes: cover,
        );
      } else {
        final rule = ttsRules
            .where((r) => r.id == parsed.ruleId && r.enabled)
            .firstOrNull;
        if (rule == null) {
          throw StateError('TTS 规则不存在或已停用');
        }
        _synthesizer ??= TtsRuleSynthesizer(repository);
        final file = await _synthesizer!.synthesize(
          rule: rule,
          voiceId: parsed.voiceId,
          role: role,
          text: unitText,
        );
        if (!_isCurrent(epoch)) return;
        await _bridge.playFile(
          filePath: file.path,
          text: unitText,
          title: chapterTitle,
          bookTitle: book.title,
          speed: speed,
          coverBytes: cover,
        );
      }
      if (!_isCurrent(epoch)) return;
      _prefetchOnline(unit?.endExclusive ?? index + 1);
      state = 'speaking';
      loading = false;
      notifyListeners();
      _startPolling(epoch);
    } catch (exception) {
      if (!_isCurrent(epoch)) return;
      if (ruleFallback && parseTtsRuleVoiceId(voice) != null) {
        notice = '在线合成失败，已用系统声音读本句（${ttsErrorText(exception)}）';
        try {
          await _bridge.play(
            title: chapterTitle,
            bookTitle: book.title,
            chunks: [unitText],
            index: 0,
            speed: speed,
            voice: '',
          );
          if (!_isCurrent(epoch)) return;
          _prefetchOnline(unit?.endExclusive ?? index + 1);
          state = 'speaking';
          loading = false;
          notifyListeners();
          _startPolling(epoch);
          return;
        } catch (_) {}
      }
      loading = false;
      state = 'error';
      error = ttsErrorText(exception);
      notifyListeners();
    }
  }

  /// batch297 预取加深：当前组开播后串行预取后续 3 个
  /// 原句所在的合并组（去重后至多 3 组）。缓存命中在
  /// synthesizer 内直接返回文件、不再调用规则；单组失败
  /// 只跳过该组，不阻塞当前句，读到时再合成/回退。
  /// 费用口径：最多提前合成 3 组，中途停读/切章时已发出
  /// 的一组可能白合成，其余靠 serial 令牌取消未发出的。
  void _prefetchOnline(int fromChunk) {
    final repository = _repository;
    if (repository == null || fromChunk >= _chunks.length) return;
    final targets = <TtsPlaybackUnit>[];
    final seenStarts = <int>{};
    for (var i = fromChunk; i < _chunks.length && i < fromChunk + 3; i++) {
      final unit = _unitAt(i);
      if (unit != null && seenStarts.add(unit.start)) targets.add(unit);
    }
    if (targets.isEmpty) return;
    final serial = ++_prefetchSerial;
    final epoch = _epoch;
    _synthesizer ??= TtsRuleSynthesizer(repository);
    unawaited(() async {
      for (final unit in targets) {
        if (serial != _prefetchSerial || !_isCurrent(epoch)) return;
        final parsed = parseTtsRuleVoiceId(unit.voice);
        if (parsed == null) continue;
        final rule = ttsRules
            .where((r) => r.id == parsed.ruleId && r.enabled)
            .firstOrNull;
        if (rule == null) continue;
        try {
          await _synthesizer!.synthesize(
            rule: rule,
            voiceId: parsed.voiceId,
            role: unit.role,
            text: unit.text,
          );
        } catch (_) {
          // 预取失败不打扰当前播放。
        }
      }
    }());
  }

  void nowPlayingNotice(Object error) {
    debugPrint('TTS: ${ttsErrorText(error)}');
  }

  void _startPolling(int epoch) {
    if (!_isCurrent(epoch)) return;
    if (_poller != null && _pollerEpoch == epoch) return;
    _poller?.cancel();
    _pollerEpoch = epoch;
    _poller = Timer.periodic(const Duration(milliseconds: 450), (_) {
      if (_isCurrent(epoch)) unawaited(_refreshStatus(epoch));
    });
  }

  void _stopPolling() {
    _poller?.cancel();
    _poller = null;
    _pollerEpoch = null;
  }

  /// 原生组下标 + 组内已读偏移 -> 原句下标。
  int _originalIndexForNative(SystemTtsStatus status) {
    if (_chunks.isEmpty) return 0;
    if (_sentUnits.isEmpty) {
      return status.chunkIndex.clamp(0, _chunks.length - 1);
    }
    final unit = _sentUnits[status.chunkIndex.clamp(0, _sentUnits.length - 1)];
    return unit.chunkAtTextOffset(_chunks, status.spokenOffset);
  }

  Future<void> _refreshStatus(int epoch) async {
    if (!_isCurrent(epoch) || _pollingEpoch == epoch) return;
    _pollingEpoch = epoch;
    try {
      final status = await _bridge.status();
      // `status()` crosses the platform channel. stop(), a chapter switch,
      // dispose(), or a newer playback epoch may have happened meanwhile.
      if (!_isCurrent(epoch)) return;
      final mappedIndex = _originalIndexForNative(status);
      final changed =
          status.voices.length != voices.length ||
          status.error != error ||
          status.notice != notice ||
          mappedIndex != _chunkIndex ||
          status.state != state;
      if (status.voices.isNotEmpty) voices = status.voices;
      if (status.notice.isNotEmpty) notice = status.notice;
      final native = status.state;
      if (previewingVoiceId != null &&
          (native == 'completed' || native == 'error')) {
        // 试听结束：不推进章节、不动本书进度，回到暂停态；
        // 失败原因（含回退提示）明确展示。
        previewingVoiceId = null;
        _stopPolling();
        if (native == 'error') {
          notice = status.error.isEmpty ? '试听失败，朗读暂时不可用' : status.error;
        }
        state = _chunks.isEmpty ? 'idle' : 'paused';
      } else if (native == 'speaking' || native == 'paused') {
        if (native == 'speaking') _miniPlayerSuppressed = false;
        state = native;
        // 试听时原生段落是试听句，不能覆盖本书进度。
        // 合并组内按已读偏移映射回原句高亮（batch297）。
        if (previewingVoiceId == null) _chunkIndex = mappedIndex;
        error = '';
      } else if (native == 'preparing') {
        state = 'preparing';
      } else if (native == 'error') {
        state = 'error';
        error = status.error.isEmpty ? '朗读暂时不可用' : status.error;
        _stopPolling();
      } else if (native == 'completed') {
        if (_onlineMode && previewingVoiceId == null) {
          final nextChunk =
              _unitAt(_chunkIndex)?.endExclusive ?? _chunkIndex + 1;
          if (nextChunk < _chunks.length) {
            if (!_onlineAdvancing) {
              _onlineAdvancing = true;
              _chunkIndex = nextChunk;
              final nextEpoch = ++_epoch;
              _stopPolling();
              _pollingEpoch = null;
              unawaited(
                _playOnlineChunk(nextEpoch)
                    .whenComplete(() => _onlineAdvancing = false),
              );
            }
          } else {
            state = 'completed';
            _stopPolling();
            if (autoNext && canNextChapter && !_advancing) {
              _advancing = true;
              unawaited(_loadChapter(_chapterPosition + 1, autoPlay: true));
            }
          }
        } else {
          _chunkIndex = mappedIndex;
          state = 'completed';
          _stopPolling();
          if (autoNext && canNextChapter && !_advancing) {
            _advancing = true;
            unawaited(_loadChapter(_chapterPosition + 1, autoPlay: true));
          }
        }
      }
      if (changed && _isCurrent(epoch)) notifyListeners();
    } catch (exception) {
      if (!_isCurrent(epoch)) return;
      if (const {'speaking', 'paused', 'preparing'}.contains(state)) {
        state = 'error';
        error = ttsErrorText(exception);
        _stopPolling();
        notifyListeners();
      }
    } finally {
      if (_pollingEpoch == epoch) _pollingEpoch = null;
    }
  }

  /// Speaks [chunks] only (selection read-aloud). The reader
  /// stays on the page and follows [chunkIndex] to paint the
  /// spoken span; completion does not advance chapters and the
  /// mini player stays hidden. Stopping is [stop].
  Future<void> speakSelectionChunks({
    required LibraryRepository repository,
    required Book book,
    required String title,
    required List<String> chunks,
  }) async {
    if (_disposed || chunks.isEmpty) return;
    final epoch = ++_epoch;
    _stopPolling();
    _pollingEpoch = null;
    _repository = repository;
    _book = book;
    _chapterSource = null;
    _chapters = const [];
    _chapterPosition = 0;
    _chunks = List.of(chunks);
    _chunkRoles = List.filled(chunks.length, 'narrator');
    _chunkSpeakers = List.filled(chunks.length, '');
    // 选区朗读只读选中文字，不加章节名（batch300）。
    _hasChapterTitleChunk = false;
    _chunkIndex = 0;
    _advancing = false;
    _selectionSpeech = true;
    _miniPlayerSuppressed = false;
    autoNext = false;
    chapterTitle = title;
    loading = false;
    error = '';
    notice = '';
    state = 'preparing';
    notifyListeners();
    try {
      final savedSpeed = double.tryParse(
        await repository.getSetting('tts_speed_v1') ?? '',
      );
      if (!_isCurrent(epoch)) return;
      if (savedSpeed != null && savedSpeed >= 0.5 && savedSpeed <= 2.5) {
        speed = savedSpeed;
      }
      await _loadVoiceSettings(repository);
      if (!_isCurrent(epoch)) return;
    } catch (_) {
      // Saved settings are best-effort; defaults still speak.
    }
    _resolveChunkVoices();
    await _playCurrent(epoch);
  }

  /// [fromTtsPage] 为 true 表示在朗读页暂停：之后离开朗读页
  /// 不弹迷你播放条。迷你条自身暂停传 false，浮窗保留。
  Future<void> pause({bool fromTtsPage = false}) async {
    if (_disposed) return;
    if (state == 'preparing') {
      // batch296：合成/准备中暂停也要生效——epoch 作废待播
      // 旧句（合成回来不再下发），原生当前声音一并暂停，
      // 不出现暂停后又自己响起来或与新句重叠。
      _epoch++;
      _stopPolling();
      _pollingEpoch = null;
      _pausedDuringPrepare = true;
      _miniPlayerSuppressed = fromTtsPage;
      state = 'paused';
      notifyListeners();
      try {
        await _bridge.pause();
      } catch (_) {}
      return;
    }
    if (state != 'speaking') return;
    final epoch = _epoch;
    _miniPlayerSuppressed = fromTtsPage;
    state = 'paused';
    notifyListeners();
    try {
      await _bridge.pause();
    } catch (exception) {
      if (!_isCurrent(epoch)) return;
      _epoch++;
      _stopPolling();
      _pollingEpoch = null;
      state = 'error';
      error = ttsErrorText(exception);
      notifyListeners();
    }
  }

  Future<void> resume() async {
    if (_disposed) return;
    if (state == 'paused' &&
        (_pausedDuringPrepare || !_serviceHasBookChunks) &&
        _chunks.isNotEmpty) {
      _pausedDuringPrepare = false;
      // 试听占用过原生服务：重新下发本书段落从当前段继续。
      _stopPolling();
      _pollingEpoch = null;
      _miniPlayerSuppressed = false;
      _epoch++;
      _advancing = false;
      await _playCurrent(_epoch);
    } else if (state == 'paused') {
      final epoch = _epoch;
      _miniPlayerSuppressed = false;
      state = 'speaking';
      notifyListeners();
      try {
        await _bridge.resume();
      } catch (exception) {
        if (!_isCurrent(epoch)) return;
        _epoch++;
        _stopPolling();
        _pollingEpoch = null;
        state = 'error';
        error = ttsErrorText(exception);
        notifyListeners();
      }
    } else if (state == 'completed' || state == 'idle' || state == 'error') {
      _stopPolling();
      _pollingEpoch = null;
      _miniPlayerSuppressed = false;
      _chunkIndex = state == 'completed' ? 0 : _chunkIndex;
      _epoch++;
      _advancing = false;
      await _playCurrent(_epoch);
    }
  }

  Future<void> stop() async {
    if (_disposed) return;
    _epoch++;
    _stopPolling();
    _pollingEpoch = null;
    _miniPlayerSuppressed = false;
    _selectionSpeech = false;
    previewingVoiceId = null;
    _serviceHasBookChunks = false;
    notice = '';
    state = 'idle';
    _chunkIndex = 0;
    loading = false;
    error = '';
    notifyListeners();
    try {
      await _bridge.stop();
    } catch (_) {
      // No active service means playback is already stopped.
    }
  }

  Future<void> retry() async {
    if (_disposed) return;
    if (_selectionSpeech) {
      _epoch++;
      _chunkIndex = 0;
      await _playCurrent(_epoch);
      return;
    }
    loading = true;
    error = '';
    state = 'loading';
    notifyListeners();
    _epoch++;
    _advancing = false;
    await _loadChapter(_chapterPosition, autoPlay: true);
  }

  Future<void> nextChapter() async {
    if (_disposed) return;
    if (!canNextChapter) return;
    await _loadChapter(_chapterPosition + 1, autoPlay: true);
  }

  Future<void> previousChapter() async {
    if (_disposed) return;
    if (!canPreviousChapter) return;
    await _loadChapter(_chapterPosition - 1, autoPlay: true);
  }

  Future<void> setSpeed(double value) async {
    if (_disposed || !value.isFinite) return;
    final next = value.clamp(0.5, 2.5).toDouble();
    if (next == speed) return;
    final epoch = _epoch;
    speed = next;
    notifyListeners();
    final repository = _repository;
    if (repository != null)
      unawaited(repository.setSetting('tts_speed_v1', '$next'));
    try {
      await _bridge.setSpeed(next);
    } catch (exception) {
      if (!_isCurrent(epoch)) return;
      error = ttsErrorText(exception);
      notifyListeners();
    }
  }

  Future<void> setVoice(String name) async {
    if (_disposed) return;
    final epoch = _epoch;
    name = normalizeTtsVoiceId(name);
    voiceName = name;
    notice = '';
    notifyListeners();
    final repository = _repository;
    if (repository != null)
      unawaited(repository.setSetting('tts_voice_v1', name));
    _resolveChunkVoices();
    if (_onlineMode || multiSpeaker) {
      if (const {'speaking', 'preparing'}.contains(state)) {
        _stopPolling();
        _pollingEpoch = null;
        _epoch++;
        await _playCurrent(_epoch);
      }
      return;
    }
    try {
      await _bridge.setVoice(name);
    } catch (exception) {
      if (!_isCurrent(epoch)) return;
      error = ttsErrorText(exception);
      notifyListeners();
    }
  }

  void clearNotice() {
    if (notice.isEmpty) return;
    notice = '';
    notifyListeners();
  }

  /// 试听某个声音（不改变已选声音）。会打断当前段落；
  /// 试听结束后点播放从当前段重新朗读本书。
  Future<void> previewVoice(String voiceId) async {
    if (_disposed) return;
    final id = normalizeTtsVoiceId(voiceId);
    final epoch = ++_epoch;
    _stopPolling();
    _pollingEpoch = null;
    previewingVoiceId = id;
    _serviceHasBookChunks = false;
    notice = '';
    error = '';
    state = 'speaking';
    notifyListeners();
    try {
      // batch296 单通道：试听合成前先停旧播，合成期间
      // 不与本书段落同时出声；快速连点试听由 epoch 作废旧合成。
      try {
        await _bridge.stop();
      } catch (_) {}
      if (!_isCurrent(epoch)) return;
      await _bridge.prepare();
      if (!_isCurrent(epoch)) return;
      final parsed = parseTtsRuleVoiceId(id);
      if (parsed != null) {
        final repository = _repository;
        if (repository == null) throw StateError('先打开一本书再试听');
        if (ttsRules.isEmpty) ttsRules = await loadTtsRules(repository);
        final rule = ttsRules
            .where((r) => r.id == parsed.ruleId && r.enabled)
            .firstOrNull;
        if (rule == null) throw StateError('TTS 规则不存在或已停用');
        _synthesizer ??= TtsRuleSynthesizer(repository);
        final file = await _synthesizer!.synthesize(
          rule: rule,
          voiceId: parsed.voiceId,
          role: 'narrator',
          text:
              '你好，我是${rule.voices.where((v) => v.id == parsed.voiceId).firstOrNull?.name ?? rule.name}，这是茉莉助手的朗读试听。',
        );
        if (!_isCurrent(epoch)) return;
        await _bridge.playFile(
          filePath: file.path,
          text: '试听',
          title: '试听',
          bookTitle: book?.title ?? '茉莉',
          speed: speed,
        );
        if (!_isCurrent(epoch)) return;
        _startPolling(epoch);
        await _refreshStatus(epoch);
        return;
      }
      await _bridge.play(
        title: '试听',
        bookTitle: book?.title ?? '茉莉',
        chunks: const ['你好，这是系统默认声音的朗读试听。'],
        index: 0,
        speed: speed,
        voice: id,
      );
      if (!_isCurrent(epoch)) return;
      _startPolling(epoch);
      await _refreshStatus(epoch);
    } catch (exception) {
      if (!_isCurrent(epoch)) return;
      previewingVoiceId = null;
      notice = '试听失败：${ttsErrorText(exception)}';
      state = _chunks.isEmpty ? 'idle' : 'paused';
      notifyListeners();
    }
  }

  /// 停止试听，回到暂停态（本书进度不变）。
  Future<void> cancelPreview() async {
    if (_disposed || previewingVoiceId == null) return;
    _epoch++;
    _stopPolling();
    _pollingEpoch = null;
    previewingVoiceId = null;
    state = _chunks.isEmpty ? 'idle' : 'paused';
    notifyListeners();
    try {
      await _bridge.stop();
    } catch (_) {
      // No active service means preview is already stopped.
    }
  }

  Future<void> setAutoNext(bool value) async {
    if (_disposed) return;
    autoNext = value;
    notifyListeners();
    final repository = _repository;
    if (repository != null)
      unawaited(repository.setSetting('tts_auto_next_v1', value ? '1' : '0'));
  }

  Future<void> setMultiSpeaker(bool value) async {
    multiSpeaker = value;
    notifyListeners();
    final repository = _repository;
    if (repository != null) {
      unawaited(repository.setSetting('tts_multi_v1', value ? '1' : '0'));
    }
    if (_chunks.isNotEmpty && state != 'idle') {
      // 按新切分重读本章当前段附近：简单从本章重切当前段。
      _epoch++;
      await _loadChapter(_chapterPosition, autoPlay: state == 'speaking');
    }
  }

  Future<void> setMultiVoice(String role, String voiceId) async {
    multiVoices = {...multiVoices, role: normalizeTtsVoiceId(voiceId)};
    notifyListeners();
    final repository = _repository;
    if (repository != null) {
      unawaited(
        repository.setSetting('tts_multi_voices_v1', jsonEncode(multiVoices)),
      );
    }
    _resolveChunkVoices();
    if (const {'speaking', 'preparing'}.contains(state)) {
      _stopPolling();
      _pollingEpoch = null;
      _epoch++;
      await _playCurrent(_epoch);
    }
  }

  void _persistCharacterVoices() {
    final repository = _repository;
    final bookId = _book?.id;
    if (repository == null || bookId == null) return;
    unawaited(saveTtsCharacterVoices(repository, bookId, characterVoices));
  }

  Future<void> _replayIfSpeaking() async {
    _resolveChunkVoices();
    if (const {'speaking', 'preparing'}.contains(state)) {
      _stopPolling();
      _pollingEpoch = null;
      _epoch++;
      await _playCurrent(_epoch);
    }
  }

  /// 手动添加角色名（本书）。
  Future<void> addCharacter(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    if (!characterVoices.names.contains(trimmed)) {
      characterVoices = TtsCharacterVoices(
        known: [...characterVoices.names, trimmed],
        voices: characterVoices.voices,
        autoVoices: characterVoices.autoVoices,
        autoOptOut: characterVoices.autoOptOut,
      );
      // 本章已能识别该角色性别时立即自动分声（batch297）。
      _autoAssignCharacterVoices();
      _persistCharacterVoices();
      _resolveChunkVoices();
      notifyListeners();
    }
  }

  /// 删除角色（名字与映射一并删，只影响本书）。
  Future<void> removeCharacter(String name) async {
    characterVoices = TtsCharacterVoices(
      known: [
        for (final n in characterVoices.names)
          if (n != name) n,
      ],
      voices: {...characterVoices.voices}..remove(name),
      autoVoices: {...characterVoices.autoVoices}..remove(name),
      autoOptOut: [
        for (final n in characterVoices.autoOptOut)
          if (n != name) n,
      ],
    );
    _persistCharacterVoices();
    notifyListeners();
    await _replayIfSpeaking();
  }

  /// 给角色定音色：value 为音色 id | role:male/female/unknown |
  /// system；空串清除映射、跟随性别粗分。
  Future<void> setCharacterVoice(String name, String value) async {
    final voices = {...characterVoices.voices};
    final auto = {...characterVoices.autoVoices};
    var optOut = [...characterVoices.autoOptOut];
    if (value.isEmpty) {
      // 用户明确选「系统默认」：清用户映射与自动分配，
      // 且不再自动分声（batch297）。
      voices.remove(name);
      auto.remove(name);
      if (!optOut.contains(name)) optOut.add(name);
    } else {
      voices[name] = value;
      optOut = [
        for (final n in optOut)
          if (n != name) n,
      ];
    }
    characterVoices = TtsCharacterVoices(
      known: characterVoices.names.contains(name)
          ? characterVoices.names
          : [...characterVoices.names, name],
      voices: voices,
      autoVoices: auto,
      autoOptOut: optOut,
    );
    _persistCharacterVoices();
    notifyListeners();
    await _replayIfSpeaking();
  }

  Future<void> jumpToChunk(int index) async {
    if (_disposed) return;
    if (_chunks.isEmpty) return;
    _chunkIndex = index.clamp(0, _chunks.length - 1);
    notifyListeners();
    if (_onlineMode) {
      _stopPolling();
      _pollingEpoch = null;
      _epoch++;
      await _playOnlineChunk(_epoch);
      return;
    }
    // 目标是已下发合并组首句时原生组内跳；组中间则重组
    // 从该原句起播，跳句粒度保持原句（batch297）。
    final sentUnitIndex = _sentUnits.indexWhere((u) => u.start == _chunkIndex);
    if (sentUnitIndex < 0) {
      _stopPolling();
      _pollingEpoch = null;
      _epoch++;
      await _playCurrent(_epoch);
      return;
    }
    final epoch = _epoch;
    try {
      await _bridge.jump(sentUnitIndex);
      if (!_isCurrent(epoch)) return;
      if (const {'speaking', 'preparing'}.contains(state)) _startPolling(epoch);
    } catch (exception) {
      if (!_isCurrent(epoch)) return;
      error = ttsErrorText(exception);
      notifyListeners();
    }
  }
}
