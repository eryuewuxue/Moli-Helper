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

/// 内置微软 Edge 神经语音（在线合成，失败回退系统默认声音）。
/// [id] 存入 tts_voice_v1 并原样传给原生服务；空字符串为系统默认。
@immutable
class EdgeTtsVoice {
  const EdgeTtsVoice({
    required this.shortName,
    required this.name,
    required this.description,
  });

  final String shortName;
  final String name;
  final String description;

  String get id => 'edge:$shortName';
  String get label => '微软 · $name';
  String get previewText => '你好，我是$name，这是茉莉助手的朗读试听。';
}

/// 主流中文神经语音，男女都有；均已实测接口可合成。
const List<EdgeTtsVoice> kEdgeTtsVoices = [
  EdgeTtsVoice(
    shortName: 'zh-CN-XiaoxiaoNeural',
    name: '晓晓',
    description: '女声 · 温暖自然',
  ),
  EdgeTtsVoice(
    shortName: 'zh-CN-XiaoyiNeural',
    name: '晓伊',
    description: '女声 · 活泼明快',
  ),
  EdgeTtsVoice(
    shortName: 'zh-CN-YunxiNeural',
    name: '云希',
    description: '男声 · 阳光清爽',
  ),
  EdgeTtsVoice(
    shortName: 'zh-CN-YunyangNeural',
    name: '云扬',
    description: '男声 · 专业播报',
  ),
  EdgeTtsVoice(
    shortName: 'zh-CN-YunjianNeural',
    name: '云健',
    description: '男声 · 浑厚有力',
  ),
  EdgeTtsVoice(
    shortName: 'zh-CN-YunxiaNeural',
    name: '云夏',
    description: '男声 · 少年感',
  ),
];

EdgeTtsVoice? edgeTtsVoiceById(String id) {
  for (final voice in kEdgeTtsVoices) {
    if (voice.id == id) return voice;
  }
  return null;
}

/// 保存的声音值归一化：只认系统默认与内置微软音色，
/// 旧版本存下的系统音色名一律回到系统默认。
String normalizeTtsVoiceId(String? saved) {
  if (saved == null || saved.isEmpty) return '';
  if (edgeTtsVoiceById(saved) != null) return saved;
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
  });

  final String state;
  final int chunkIndex;
  final int chunkCount;
  final String error;

  /// 非致命提示（如微软语音失败已回退系统声音），朗读继续。
  final String notice;
  final List<TtsVoiceInfo> voices;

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

  /// 微软语音失败回退等非致命提示，朗读页横幅展示，可关闭。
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
    _resolveChunkVoices();
    return _chunkVoices;
  }

  List<String> get chunkVoices => _chunkVoices;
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

  String _voiceForRole(String role) {
    if (!multiSpeaker) return voiceName;
    final mapped = multiVoices[role];
    if (mapped != null && mapped.isNotEmpty) return mapped;
    return switch (role) {
      'male' => 'edge:zh-CN-YunxiNeural',
      'female' => 'edge:zh-CN-XiaoxiaoNeural',
      _ => voiceName,
    };
  }

  /// 名字映射优先于性别粗分：映射值 role:male 等跟随该档，
  /// system 为系统默认，其余为具体音色 id。
  String _voiceForChunk(int index) {
    final role = index < _chunkRoles.length ? _chunkRoles[index] : 'narrator';
    if (!multiSpeaker) return voiceName;
    final speaker = index < _chunkSpeakers.length ? _chunkSpeakers[index] : '';
    final mapped = speaker.isEmpty ? null : characterVoices.voices[speaker];
    if (mapped != null && mapped.isNotEmpty) {
      if (mapped == 'system') return '';
      if (mapped.startsWith('role:')) {
        return _voiceForRole(mapped.substring(5));
      }
      return normalizeTtsVoiceId(mapped);
    }
    return _voiceForRole(role);
  }

  void _resolveChunkVoices() {
    _chunkVoices = [for (var i = 0; i < _chunks.length; i++) _voiceForChunk(i)];
    _onlineMode = _chunkVoices.any((v) => parseTtsRuleVoiceId(v) != null);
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
      _mergeDetectedCharacters(spokenSpeakers);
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
      await _bridge.play(
        title: chapterTitle,
        bookTitle: book.title,
        chunks: _chunks,
        index: _chunkIndex,
        speed: speed,
        voice: voiceName,
        voices: multiSpeaker ? _chunkVoices : const [],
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
    final voice = index < _chunkVoices.length ? _chunkVoices[index] : voiceName;
    final role = index < _chunkRoles.length ? _chunkRoles[index] : 'narrator';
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
          chunks: [_chunks[index]],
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
          text: _chunks[index],
        );
        if (!_isCurrent(epoch)) return;
        await _bridge.playFile(
          filePath: file.path,
          text: _chunks[index],
          title: chapterTitle,
          bookTitle: book.title,
          speed: speed,
          coverBytes: cover,
        );
        _prefetchOnline(index + 1);
      }
      if (!_isCurrent(epoch)) return;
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
            chunks: [_chunks[index]],
            index: 0,
            speed: speed,
            voice: '',
          );
          if (!_isCurrent(epoch)) return;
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

  void _prefetchOnline(int index) {
    if (index < 0 || index >= _chunks.length) return;
    final voice = index < _chunkVoices.length ? _chunkVoices[index] : voiceName;
    final parsed = parseTtsRuleVoiceId(voice);
    if (parsed == null) return;
    final rule = ttsRules
        .where((r) => r.id == parsed.ruleId && r.enabled)
        .firstOrNull;
    final repository = _repository;
    if (rule == null || repository == null) return;
    _synthesizer ??= TtsRuleSynthesizer(repository);
    unawaited(
      _synthesizer!
          .synthesize(
            rule: rule,
            voiceId: parsed.voiceId,
            role: index < _chunkRoles.length ? _chunkRoles[index] : 'narrator',
            text: _chunks[index],
          )
          .catchError((_) => throw StateError('prefetch')),
    );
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

  Future<void> _refreshStatus(int epoch) async {
    if (!_isCurrent(epoch) || _pollingEpoch == epoch) return;
    _pollingEpoch = epoch;
    try {
      final status = await _bridge.status();
      // `status()` crosses the platform channel. stop(), a chapter switch,
      // dispose(), or a newer playback epoch may have happened meanwhile.
      if (!_isCurrent(epoch)) return;
      final changed =
          status.voices.length != voices.length ||
          status.error != error ||
          status.notice != notice ||
          status.chunkIndex != _chunkIndex ||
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
        if (previewingVoiceId == null && !_onlineMode)
          _chunkIndex = status.chunkIndex;
        error = '';
      } else if (native == 'preparing') {
        state = 'preparing';
      } else if (native == 'error') {
        state = 'error';
        error = status.error.isEmpty ? '朗读暂时不可用' : status.error;
        _stopPolling();
      } else if (native == 'completed') {
        if (_onlineMode && previewingVoiceId == null) {
          if (_chunkIndex + 1 < _chunks.length) {
            if (!_onlineAdvancing) {
              _onlineAdvancing = true;
              _chunkIndex += 1;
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
          _chunkIndex = status.chunkIndex;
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
    if (state == 'paused' && !_serviceHasBookChunks && _chunks.isNotEmpty) {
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
          text: '你好，这是${rule.name}的朗读试听。',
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
        chunks: [edgeTtsVoiceById(id)?.previewText ?? '你好，这是系统默认声音的朗读试听。'],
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

  /// 自动识别到的说话人进本书角色表并落盘（batch294）。
  void _mergeDetectedCharacters(List<String> speakers) {
    final names = characterVoices.names.toSet();
    var changed = false;
    for (final name in speakers) {
      if (name.isNotEmpty && names.add(name)) changed = true;
    }
    if (!changed) return;
    characterVoices = TtsCharacterVoices(
      known: names.toList(),
      voices: characterVoices.voices,
    );
    _persistCharacterVoices();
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
      );
      _persistCharacterVoices();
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
    );
    _persistCharacterVoices();
    notifyListeners();
    await _replayIfSpeaking();
  }

  /// 给角色定音色：value 为音色 id | role:male/female/unknown |
  /// system；空串清除映射、跟随性别粗分。
  Future<void> setCharacterVoice(String name, String value) async {
    final voices = {...characterVoices.voices};
    if (value.isEmpty) {
      voices.remove(name);
    } else {
      voices[name] = value;
    }
    characterVoices = TtsCharacterVoices(
      known: characterVoices.names.contains(name)
          ? characterVoices.names
          : [...characterVoices.names, name],
      voices: voices,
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
    final epoch = _epoch;
    try {
      await _bridge.jump(_chunkIndex);
      if (!_isCurrent(epoch)) return;
      if (const {'speaking', 'preparing'}.contains(state)) _startPolling(epoch);
    } catch (exception) {
      if (!_isCurrent(epoch)) return;
      error = ttsErrorText(exception);
      notifyListeners();
    }
  }
}
