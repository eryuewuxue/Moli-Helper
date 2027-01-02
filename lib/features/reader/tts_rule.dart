import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/export_text.dart' show saveTextFile;
import '../../widgets/floating_button.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../../widgets/moli_spinner.dart';
import '../extensions/extension_export.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_runtime.dart';
import '../extensions/system_proxy.dart';

/// TTS 规则（batch293）：在线合成规则 JS，config.type="tts"，
/// synthesize({text, voice, role, settings}) 返回音频。
/// 用户配置（API Key 等）存本地设置，不进规则文件，导出只
/// 导脚本原文（密钥不在脚本里）。
class TtsRuleField {
  const TtsRuleField({
    required this.id,
    required this.label,
    this.type = 'text',
    this.defaultValue = '',
    this.hint = '',
    this.options = const [],
  });
  final String id;
  final String label;
  final String type; // text | password | select | switch
  final String defaultValue;
  final String hint;
  final List<String> options;
  bool get secret => type == 'password';

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'type': type,
    'default': defaultValue,
    'hint': hint,
    'options': options,
  };

  static TtsRuleField? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? ''}'.trim();
    if (id.isEmpty) return null;
    return TtsRuleField(
      id: id,
      label: '${raw['label'] ?? id}',
      type: '${raw['type'] ?? 'text'}',
      defaultValue: '${raw['default'] ?? raw['defaultValue'] ?? ''}',
      hint: '${raw['hint'] ?? raw['placeholder'] ?? ''}',
      options: [
        for (final o in (raw['options'] as List? ?? const []))
          if (o is Map)
            '${o['value'] ?? o['id'] ?? o['label'] ?? ''}'
          else
            '$o',
      ].where((e) => e.isNotEmpty).toList(),
    );
  }
}

class TtsRuleVoice {
  const TtsRuleVoice({required this.id, required this.name, this.role = ''});
  final String id;
  final String name;

  /// narrator | male | female | unknown | ''（通用）
  final String role;
  Map<String, Object?> toJson() => {'id': id, 'name': name, 'role': role};
  static TtsRuleVoice? fromJson(Object? raw) {
    if (raw is String) return TtsRuleVoice(id: raw, name: raw);
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? raw['voice'] ?? ''}'.trim();
    if (id.isEmpty) return null;
    return TtsRuleVoice(
      id: id,
      name: '${raw['name'] ?? raw['label'] ?? id}',
      role: '${raw['role'] ?? ''}',
    );
  }
}

class TtsRule {
  const TtsRule({
    required this.id,
    required this.name,
    required this.script,
    this.fields = const [],
    this.voices = const [],
    this.enabled = true,
    this.values = const {},
  });
  final String id;
  final String name;
  final String script;
  final List<TtsRuleField> fields;
  final List<TtsRuleVoice> voices;
  final bool enabled;

  /// 用户配置值（含密钥，只存本地）。
  final Map<String, String> values;

  String valueOf(TtsRuleField f) => values[f.id] ?? f.defaultValue;

  Map<String, String> get settings => {
    for (final f in fields) f.id: valueOf(f),
    ...values,
  };

  TtsRule copyWith({bool? enabled, Map<String, String>? values}) => TtsRule(
    id: id,
    name: name,
    script: script,
    fields: fields,
    voices: voices,
    enabled: enabled ?? this.enabled,
    values: values ?? this.values,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'script': script,
    'fields': [for (final f in fields) f.toJson()],
    'voices': [for (final v in voices) v.toJson()],
    'enabled': enabled,
    'values': values,
  };

  static TtsRule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final script = '${raw['script'] ?? ''}';
    if (script.isEmpty) return null;
    return TtsRule(
      id: '${raw['id'] ?? ''}',
      name: '${raw['name'] ?? 'TTS 规则'}',
      script: script,
      fields: [
        for (final f in (raw['fields'] as List? ?? const []))
          ?TtsRuleField.fromJson(f),
      ],
      voices: [
        for (final v in (raw['voices'] as List? ?? const []))
          ?TtsRuleVoice.fromJson(v),
      ],
      enabled: raw['enabled'] != false,
      values: {
        for (final e in ((raw['values'] as Map?) ?? const {}).entries)
          '${e.key}': '${e.value}',
      },
    );
  }
}

const ttsRulesSettingKey = 'tts_rules_v1';

Future<List<TtsRule>> loadTtsRules(LibraryRepository repository) async {
  final raw = await repository.getSetting(ttsRulesSettingKey);
  if (raw == null) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return [for (final item in decoded) ?TtsRule.fromJson(item)];
    }
  } catch (_) {}
  return const [];
}

Future<void> saveTtsRules(LibraryRepository repository, List<TtsRule> rules) =>
    repository.setSetting(
      ttsRulesSettingKey,
      jsonEncode([for (final r in rules) r.toJson()]),
    );

/// 导入解析：沙盒提取 config（禁网络），校验 type=tts 与
/// synthesize 存在（extractConfig 内按 type 校验必填函数）。
Future<TtsRule> parseTtsRuleImport(String raw) async {
  final script = raw.replaceFirst('\uFEFF', '').trim();
  if (script.isEmpty) throw const FormatException('没有粘贴内容');
  final config = await ExtensionRuntime.extractConfig(script);
  if (config.type != 'tts') {
    throw FormatException('不是 TTS 规则（config.type=${config.type}，应为 tts）');
  }
  final rawCfg = config.raw;
  final fields = [
    for (final f in (rawCfg['fields'] as List? ?? const []))
      ?TtsRuleField.fromJson(f),
  ];
  var voices = [
    for (final v in (rawCfg['voices'] as List? ?? const []))
      ?TtsRuleVoice.fromJson(v),
  ];
  if (voices.isEmpty) {
    voices = const [TtsRuleVoice(id: 'default', name: '默认音色')];
  }
  return TtsRule(
    id: config.id,
    name: config.name,
    script: script,
    fields: fields,
    voices: voices,
  );
}

Future<TtsRule> fetchTtsRuleImport(String url, {HttpClient? client}) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty) {
    throw FormatException('不是有效链接：${url.trim()}');
  }
  final ownClient = client == null;
  final http = client ?? HttpClient();
  try {
    if (ownClient) {
      await SystemProxy.ensureFresh();
      http.findProxy = (u) => SystemProxy.routeFor(u).directive;
    }
    final request = await http.getUrl(uri).timeout(const Duration(seconds: 60));
    final response = await request.close().timeout(const Duration(seconds: 60));
    final text = await utf8.decoder.bind(response).join();
    if (response.statusCode != 200) {
      throw FormatException('下载 TTS 规则失败：HTTP ${response.statusCode}');
    }
    return await parseTtsRuleImport(text);
  } finally {
    if (ownClient) http.close(force: true);
  }
}

/// 音色选择 id：ttsrule:<规则id>:<音色id>
String ttsRuleVoiceId(String ruleId, String voiceId) =>
    'ttsrule:$ruleId:$voiceId';

({String ruleId, String voiceId})? parseTtsRuleVoiceId(String id) {
  if (!id.startsWith('ttsrule:')) return null;
  final rest = id.substring('ttsrule:'.length);
  final sep = rest.indexOf(':');
  if (sep <= 0) return null;
  return (ruleId: rest.substring(0, sep), voiceId: rest.substring(sep + 1));
}

/// 合成结果落缓存文件，返回文件路径。缓存键 =
/// 规则+音色+角色+设置哈希（不含明文密钥）+文本哈希。
class TtsRuleSynthesizer {
  TtsRuleSynthesizer(this.repository, {this.cacheDirOverride});
  final LibraryRepository repository;
  final Directory? cacheDirOverride;
  final Map<String, ExtensionRuntime> _runtimes = {};
  final Map<String, Future<File>> _inFlight = {};

  Future<Directory> _cacheDir() async {
    final dir =
        cacheDirOverride ??
        Directory('${(await getApplicationSupportDirectory()).path}/tts_cache');
    await dir.create(recursive: true);
    return dir;
  }

  String cacheKey(TtsRule rule, String voiceId, String role, String text) {
    final settingsHash = sha256
        .convert(utf8.encode(jsonEncode(rule.settings)))
        .toString()
        .substring(0, 12);
    return sha256
        .convert(
          utf8.encode(
            '${rule.id}|${rule.script.hashCode}|$voiceId|$role|$settingsHash|$text',
          ),
        )
        .toString();
  }

  ExtensionRuntime _runtimeFor(TtsRule rule) {
    return _runtimes.putIfAbsent(
      rule.id,
      () => ExtensionRuntime(
        InstalledExtension(
          config: ExtensionConfig(id: rule.id, name: rule.name, type: 'tts'),
          script: rule.script,
        ),
        loadStorage: () async => {},
        saveStorage: (_) async {},
      ),
    );
  }

  /// 合成一句。mock 注入点见 [synthesizeOverride]。
  Future<File> synthesize({
    required TtsRule rule,
    required String voiceId,
    required String role,
    required String text,
  }) {
    final key = cacheKey(rule, voiceId, role, text);
    return _inFlight.putIfAbsent(key, () async {
      try {
        return await _synthesize(rule, voiceId, role, text, key);
      } finally {
        _inFlight.remove(key);
      }
    });
  }

  Future<File> _synthesize(
    TtsRule rule,
    String voiceId,
    String role,
    String text,
    String key,
  ) async {
    final dir = await _cacheDir();
    for (final ext in const ['mp3', 'wav', 'opus', 'm4a', 'aac', 'ogg']) {
      final cached = File('${dir.path}/$key.$ext');
      if (await cached.exists() && await cached.length() > 0) return cached;
    }
    final Object? result;
    if (synthesizeOverride != null) {
      result = await synthesizeOverride!(rule, voiceId, role, text);
    } else {
      result = await _runtimeFor(rule).call('synthesize', [
        {
          'text': text,
          'voice': voiceId,
          'role': role,
          'settings': rule.settings,
        },
      ]);
    }
    final (bytes, format) = await _resultBytes(result);
    if (bytes.isEmpty) {
      throw const FormatException('TTS 规则返回空音频');
    }
    final file = File('${dir.path}/$key.$format');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<(Uint8List, String)> _resultBytes(Object? result) async {
    if (result is String) {
      final value = result.trim();
      if (value.startsWith('http://') || value.startsWith('https://')) {
        return (await _download(value), _formatOf(value));
      }
      return (base64Decode(value), 'mp3');
    }
    if (result is Map) {
      final format = '${result['format'] ?? 'mp3'}'.toLowerCase();
      final url = '${result['url'] ?? ''}'.trim();
      if (url.isNotEmpty) return (await _download(url), format);
      final b64 =
          '${result['dataBase64'] ?? result['base64'] ?? result['data'] ?? ''}'
              .trim();
      if (b64.isNotEmpty) {
        final comma = b64.indexOf(',');
        return (
          base64Decode(comma >= 0 ? b64.substring(comma + 1) : b64),
          format,
        );
      }
    }
    throw FormatException('TTS 规则返回不认识：$result');
  }

  String _formatOf(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    for (final ext in const ['wav', 'opus', 'm4a', 'aac', 'ogg']) {
      if (path.endsWith('.$ext')) return ext;
    }
    return 'mp3';
  }

  Future<Uint8List> _download(String url) async {
    await SystemProxy.ensureFresh();
    final http = HttpClient()
      ..findProxy = (u) => SystemProxy.routeFor(u).directive;
    try {
      final request = await http
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 60));
      final response = await request.close().timeout(
        const Duration(seconds: 60),
      );
      if (response.statusCode != 200) {
        throw FormatException('下载合成音频失败：HTTP ${response.statusCode}');
      }
      final builder = BytesBuilder();
      await for (final chunk in response) {
        builder.add(chunk);
      }
      return builder.takeBytes();
    } finally {
      http.close(force: true);
    }
  }

  void dispose() {
    for (final runtime in _runtimes.values) {
      runtime.dispose();
    }
    _runtimes.clear();
  }

  /// 测试注入：绕过 QuickJS 直接给 synthesize 返回值。
  static Future<Object?> Function(
    TtsRule rule,
    String voiceId,
    String role,
    String text,
  )?
  synthesizeOverride;
}

/// 多人朗读切分：段落内引号对话与旁白分开，性别按对话
/// 前后旁白里的他/她等词粗分，分不准归 unknown。
/// 说话人名字（某某说/道/笑道等）识别进 [speaker]，按书
/// 角色名定音色时名字命中优先于性别粗分（batch294）。
class TtsSpeechSegment {
  const TtsSpeechSegment(this.text, this.role, {this.speaker = ''});
  final String text;

  /// narrator | male | female | unknown
  final String role;

  /// 识别到的说话人名字；旁白与未识别对话为空。
  final String speaker;
}

/// 按书角色表：已知角色名（自动识别 + 手动添加）与
/// 名字→音色映射。映射值：音色 id | role:male/female/unknown
/// （跟随该档）| system（系统默认）；无映射跟随性别粗分。
class TtsCharacterVoices {
  const TtsCharacterVoices({this.known = const [], this.voices = const {}});
  final List<String> known;
  final Map<String, String> voices;

  List<String> get names {
    final seen = <String>{};
    return [
      for (final n in [...known, ...voices.keys])
        if (n.trim().isNotEmpty && seen.add(n.trim())) n.trim(),
    ];
  }

  Map<String, Object?> toJson() => {'known': names, 'voices': voices};

  static TtsCharacterVoices fromJson(Object? raw) {
    if (raw is! Map) return const TtsCharacterVoices();
    return TtsCharacterVoices(
      known: [
        for (final n in (raw['known'] as List? ?? const []))
          if ('$n'.trim().isNotEmpty) '$n'.trim(),
      ],
      voices: {
        for (final e in (raw['voices'] as Map? ?? const {}).entries)
          if ('${e.key}'.trim().isNotEmpty && '${e.value}'.isNotEmpty)
            '${e.key}'.trim(): '${e.value}',
      },
    );
  }
}

Future<TtsCharacterVoices> loadTtsCharacterVoices(
  LibraryRepository repository,
  String bookId,
) async {
  try {
    final raw = await repository.getSetting(
      ttsCharacterVoicesSettingKey(bookId),
    );
    if (raw == null || raw.isEmpty) return const TtsCharacterVoices();
    return TtsCharacterVoices.fromJson(jsonDecode(raw));
  } catch (_) {
    return const TtsCharacterVoices();
  }
}

Future<void> saveTtsCharacterVoices(
  LibraryRepository repository,
  String bookId,
  TtsCharacterVoices value,
) => repository.setSetting(
  ttsCharacterVoicesSettingKey(bookId),
  jsonEncode(value.toJson()),
);

List<TtsSpeechSegment> splitForMultiSpeech(
  String text, {
  int limit = 180,
  bool genderHeuristic = true,
  List<String> knownSpeakers = const [],
}) {
  final normalized = text.replaceAll('\r\n', '\n').trim();
  if (normalized.isEmpty) return const [];
  final segments = <TtsSpeechSegment>[];
  final quotePattern = RegExp('“([^”]*)”|「([^」]*)」|『([^』]*)』|"([^"]*)"');
  for (final paragraph in normalized.split('\n')) {
    final line = paragraph.trim();
    if (line.isEmpty) continue;
    var cursor = 0;
    for (final match in quotePattern.allMatches(line)) {
      final before = line.substring(cursor, match.start);
      _addSplit(segments, before, 'narrator', limit);
      final spoken =
          match.group(1) ??
          match.group(2) ??
          match.group(3) ??
          match.group(4) ??
          '';
      final afterEnd = (match.end + 24).clamp(0, line.length);
      final beforeContext = line.substring(
        (match.start - 24).clamp(0, line.length),
        match.start,
      );
      final afterContext = line.substring(match.end, afterEnd);
      final context = '$beforeContext$afterContext';
      final role = genderHeuristic ? _genderOf(context) : 'unknown';
      final speaker = extractSpeakerName(
        beforeContext,
        afterContext,
        knownSpeakers: knownSpeakers,
      );
      _addSplit(segments, spoken, role, limit, speaker: speaker);
      cursor = match.end;
    }
    _addSplit(segments, line.substring(cursor), 'narrator', limit);
  }
  return segments;
}

/// 说话人名字识别：对话前「林晚笑道：」/对话后「”林晚笑着说」。
/// 已知角色名在对话前后出现也算命中（手动添加的名字靠此生效）。
String extractSpeakerName(
  String before,
  String after, {
  List<String> knownSpeakers = const [],
}) {
  const verbs =
      '笑着说道|笑着说|笑着道|低声说道|低声说|低声道|沉声说道|沉声说|沉声道|'
      '冷笑着说|冷笑道|开口说道|开口说|开口道|缓缓说道|缓缓说|缓缓道|'
      '说道|说|道|笑道|问道|答道|喊道|叫道|怒道|叹道|喝道|吼道|'
      '喃喃道|轻声道|柔声道|厉声道|急道|忙道|又道|续道|接口道';
  const excluded = {
    '他',
    '她',
    '它',
    '这时',
    '忽然',
    '只见',
    '却见',
    '闻言',
    '话音',
    '众人',
    '有人',
    '那人',
    '这人',
    '对方',
    '自己',
    '他们',
    '她们',
    '二人',
    '两人',
    '其中',
    '旁边',
    '身后',
    '耳边',
    '远处',
    '门外',
    '屋内',
    '此时',
    '随后',
    '接着',
    '然后',
    '于是',
    '便听',
    '只听',
    '就听',
    '听得',
    '传来',
    '响起',
  };
  String? clean(String? raw) {
    var name = (raw ?? '').trim();
    // 去掉句首连接词与修饰尾巴，留名字本体。
    name = name.replaceFirst(
      RegExp(r'^(这时|忽然|只见|却见|闻言|随后|接着|然后|于是|此时|旁边|身后)+'),
      '',
    );
    if (name.length < 2 || name.length > 4) return null;
    if (excluded.contains(name)) return null;
    if (RegExp(r'[他她它我你谁什么怎么为何]').hasMatch(name)) return null;
    return name;
  }

  // 对话后：”林晚笑着说 / ”林晚道
  final afterMatch = RegExp('^[，。！？；：、\\s]*([\\u4e00-\\u9fff]{2,4}?)(?:$verbs)')
      .firstMatch(after);
  final afterName = clean(afterMatch?.group(1));
  if (afterName != null) return afterName;
  // 对话前：林晚笑道：/ 林晚说
  final beforeMatch = RegExp('([\\u4e00-\\u9fff]{2,4}?)(?:$verbs)[：:\\s]*\$')
      .firstMatch(before.trimRight());
  final beforeName = clean(beforeMatch?.group(1));
  if (beforeName != null) return beforeName;
  // 已知角色名在对话前后出现（取最长、离对话最近者优先后文）。
  final known = knownSpeakers.where((n) => n.trim().length >= 2).toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  for (final name in known) {
    if (after.contains(name) || before.contains(name)) return name.trim();
  }
  return '';
}

String _genderOf(String context) {
  const femaleWords = [
    '她',
    '小姐',
    '姑娘',
    '姐姐',
    '妹妹',
    '母亲',
    '妈妈',
    '夫人',
    '女士',
    '女孩',
    '女人',
    '阿姨',
    '奶奶',
    '公主',
    '女王',
  ];
  const maleWords = [
    '他',
    '先生',
    '哥哥',
    '弟弟',
    '父亲',
    '爸爸',
    '男孩',
    '男人',
    '叔叔',
    '爷爷',
    '王子',
    '国王',
    '少爷',
    '公子',
  ];
  // 她含他字形不同；先数女词，含「她」直接女。
  if (context.contains('她')) return 'female';
  final female = femaleWords.where(context.contains).length;
  final male = maleWords.where(context.contains).length;
  if (female > male) return 'female';
  if (male > female) return 'male';
  return 'unknown';
}

void _addSplit(
  List<TtsSpeechSegment> out,
  String raw,
  String role,
  int limit, {
  String speaker = '',
}) {
  var text = raw.replaceAll(RegExp(r'[ \t]+'), ' ').trim();
  if (text.isEmpty) return;
  // 纯标点不单独成段，拼回上一段。
  if (RegExp(r'^[，。！？；：、,.!?;:…—·\s]+$').hasMatch(text)) {
    if (out.isNotEmpty) {
      final last = out.removeLast();
      out.add(
        TtsSpeechSegment(last.text + text, last.role, speaker: last.speaker),
      );
    }
    return;
  }
  while (text.length > limit) {
    var cut = text.lastIndexOf(RegExp(r'[。！？；.!?;]'), limit);
    if (cut < limit ~/ 2) cut = limit - 1;
    out.add(
      TtsSpeechSegment(
        text.substring(0, cut + 1).trim(),
        role,
        speaker: speaker,
      ),
    );
    text = text.substring(cut + 1).trim();
  }
  if (text.isNotEmpty) {
    out.add(TtsSpeechSegment(text, role, speaker: speaker));
  }
}

/// 设置「TTS 规则」管理页：同字典规则式，点规则进配置。
class TtsRulesPage extends StatefulWidget {
  const TtsRulesPage({super.key, required this.repository});
  final LibraryRepository repository;
  @override
  State<TtsRulesPage> createState() => _TtsRulesPageState();
}

class _TtsRulesPageState extends State<TtsRulesPage> {
  List<TtsRule> _rules = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rules = await loadTtsRules(widget.repository);
    if (mounted) {
      setState(() {
        _rules = rules;
        _loading = false;
      });
    }
  }

  Future<void> _save(List<TtsRule> rules) async {
    setState(() => _rules = rules);
    await saveTtsRules(widget.repository, rules);
  }

  Future<void> _addRule(TtsRule rule) async {
    final existing = _rules.indexWhere((r) => r.id == rule.id);
    if (existing >= 0) {
      // 同 id 更新脚本，保留用户配置与启停。
      final old = _rules[existing];
      final next = [..._rules];
      next[existing] = TtsRule(
        id: rule.id,
        name: rule.name,
        script: rule.script,
        fields: rule.fields,
        voices: rule.voices,
        enabled: old.enabled,
        values: old.values,
      );
      await _save(next);
    } else {
      await _save([..._rules, rule]);
    }
    if (mounted) showMoliSnackBar(context, '已添加：${rule.name}，点它填配置');
  }

  Future<void> _showImportMenu() async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: '导入 TTS 规则',
        items: [
          MoliMenuItem(
            key: const ValueKey('tts-rule-network-import'),
            icon: Icons.cloud_download_rounded,
            label: '网络导入',
            onTap: () => Navigator.pop(sheetContext, 'network'),
          ),
          MoliMenuItem(
            key: const ValueKey('tts-rule-new-import'),
            icon: Icons.add_rounded,
            label: '新建导入',
            onTap: () => Navigator.pop(sheetContext, 'new'),
          ),
          MoliMenuItem(
            key: const ValueKey('tts-rule-local-import'),
            icon: Icons.folder_open_rounded,
            label: '本地导入',
            onTap: () => Navigator.pop(sheetContext, 'local'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    try {
      switch (action) {
        case 'network':
          final url = await _inputDialog(
            title: '网络导入 TTS 规则',
            hint: '粘贴规则 JS 链接',
            fieldKey: 'tts-rule-network-field',
            confirmKey: 'tts-rule-network-confirm',
          );
          if (url != null && url.trim().isNotEmpty) {
            await _addRule(await fetchTtsRuleImport(url));
          }
        case 'new':
          final raw = await _inputDialog(
            title: '新建导入 TTS 规则',
            hint: '粘贴 TTS 规则 JS',
            fieldKey: 'tts-rule-new-field',
            confirmKey: 'tts-rule-new-confirm',
            minLines: 6,
          );
          if (raw != null && raw.trim().isNotEmpty) {
            await _addRule(await parseTtsRuleImport(raw));
          }
        case 'local':
          final file = await openFile(
            acceptedTypeGroups: const [
              XTypeGroup(label: 'JS', extensions: ['js', 'mjs', 'txt']),
            ],
          );
          if (file != null) {
            await _addRule(await parseTtsRuleImport(await file.readAsString()));
          }
      }
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '导入失败：$e');
    }
  }

  Future<String?> _inputDialog({
    required String title,
    required String hint,
    required String fieldKey,
    required String confirmKey,
    int minLines = 1,
  }) async {
    final controller = TextEditingController();
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          key: ValueKey(fieldKey),
          controller: controller,
          minLines: minLines,
          maxLines: 12,
          decoration: InputDecoration(
            hintText: hint,
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: ValueKey(confirmKey),
            onPressed: () {
              FocusManager.instance.primaryFocus?.unfocus();
              Navigator.pop(ctx, true);
            },
            child: const Text('导入'),
          ),
        ],
      ),
    );
    return confirmed == true ? controller.text : null;
  }

  Future<void> _configure(TtsRule rule) async {
    final controllers = {
      for (final f in rule.fields)
        f.id: TextEditingController(text: rule.valueOf(f)),
    };
    final switches = {
      for (final f in rule.fields.where((f) => f.type == 'switch'))
        f.id: rule.valueOf(f) == 'true',
    };
    final saved = await showMoliSheet<bool>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    rule.name,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '配置只存本机，导出规则不带密钥',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 16),
                  for (final field in rule.fields) ...[
                    if (field.type == 'switch')
                      SwitchListTile(
                        key: ValueKey('tts-rule-field-${field.id}'),
                        contentPadding: EdgeInsets.zero,
                        title: Text(field.label),
                        value: switches[field.id] ?? false,
                        onChanged: (v) =>
                            setSheetState(() => switches[field.id] = v),
                      )
                    else if (field.type == 'select' && field.options.isNotEmpty)
                      DropdownButtonFormField<String>(
                        key: ValueKey('tts-rule-field-${field.id}'),
                        initialValue:
                            field.options.contains(controllers[field.id]!.text)
                            ? controllers[field.id]!.text
                            : field.options.first,
                        decoration: InputDecoration(
                          labelText: field.label,
                          border: const OutlineInputBorder(),
                        ),
                        items: [
                          for (final o in field.options)
                            DropdownMenuItem(value: o, child: Text(o)),
                        ],
                        onChanged: (v) => controllers[field.id]!.text = v ?? '',
                      )
                    else
                      TextField(
                        key: ValueKey('tts-rule-field-${field.id}'),
                        controller: controllers[field.id],
                        obscureText: field.secret,
                        decoration: InputDecoration(
                          labelText: field.label,
                          hintText: field.hint.isEmpty ? null : field.hint,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    const SizedBox(height: 12),
                  ],
                  if (rule.voices.isNotEmpty) ...[
                    const Text(
                      '音色',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final v in rule.voices) Chip(label: Text(v.name)),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const ValueKey('tts-rule-config-save'),
                      onPressed: () => Navigator.pop(sheetContext, true),
                      child: const Text('保存配置'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (saved != true) return;
    final values = {
      for (final f in rule.fields)
        f.id: f.type == 'switch'
            ? '${switches[f.id] ?? false}'
            : controllers[f.id]!.text.trim(),
    };
    await _save([
      for (final r in _rules)
        if (r.id == rule.id) r.copyWith(values: values) else r,
    ]);
    if (mounted) showMoliSnackBar(context, '已保存配置');
  }

  Future<void> _delete(TtsRule rule) async {
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除 TTS 规则'),
        content: Text('删除「${rule.name}」和它的本地配置？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _save(_rules.where((r) => r.id != rule.id).toList());
    }
  }

  Future<void> _exportRule(TtsRule rule) async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: '导出 TTS 规则',
        items: [
          MoliMenuItem(
            key: const ValueKey('tts-rule-export-copy'),
            icon: Icons.content_copy_rounded,
            label: '复制 JS（不带密钥）',
            onTap: () => Navigator.pop(sheetContext, 'copy'),
          ),
          MoliMenuItem(
            key: const ValueKey('tts-rule-export-file'),
            icon: Icons.file_download_outlined,
            label: '导出为 JS 文件',
            onTap: () => Navigator.pop(sheetContext, 'file'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: rule.script));
      if (mounted) showMoliSnackBar(context, '已复制 JS 规则');
    } else {
      await saveTextFile(
        context,
        fileName: moliRuleExportFileName('茉莉TTS规则', rule.name),
        text: rule.script,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MoliFloatingScaffold(
      title: 'TTS 规则',
      trailing: [
        MoliFloatingButton(
          key: const ValueKey('tts-rule-more'),
          icon: Icons.more_vert_rounded,
          tooltip: '导入 TTS 规则',
          onPressed: _showImportMenu,
        ),
      ],
      body: _loading
          ? const Center(child: MoliSpinner())
          : _rules.isEmpty
          ? const Center(child: Text('还没有 TTS 规则，点右上角 ⋮ 导入'))
          : ListView.separated(
              padding: EdgeInsets.fromLTRB(
                18,
                MoliFloatingScaffold.topPadding(context) + 6,
                18,
                MoliFloatingScaffold.bottomPadding(context),
              ),
              itemCount: _rules.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final rule = _rules[index];
                return GestureDetector(
                  onTap: () => _configure(rule),
                  onLongPress: () => _exportRule(rule),
                  child: Container(
                    key: ValueKey('tts-rule-${rule.id}'),
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(
                        alpha: 0.55,
                      ),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                rule.name,
                                style: MoliType.sans(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                rule.voices.map((v) => v.name).join(' · '),
                                style: MoliType.sans(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          key: ValueKey('tts-rule-enabled-${rule.id}'),
                          value: rule.enabled,
                          onChanged: (v) => _save([
                            for (final r in _rules)
                              if (r.id == rule.id)
                                r.copyWith(enabled: v)
                              else
                                r,
                          ]),
                        ),
                        IconButton(
                          key: ValueKey('tts-rule-delete-${rule.id}'),
                          tooltip: '删除',
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () => _delete(rule),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}
