import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/content_block.dart';

/// 替换净化（Legado replaceRule，批次5）。
///
/// 规则作用于正文文本：全局规则对所有书生效，按书规则只对指定
/// bookId 生效（在线书 id 由书源+bookUrl 派生，稳定）。支持字面
/// 替换与正则替换（正则可用 `$1` 引用分组、`$$` 表示字面 `$`），
/// 每条可独立启用/停用。持久化在 app_settings（随完整备份走），
/// 不改原始存储正文——加载时套用，关掉规则即恢复原文。
///
/// 安全边界：正则来自用户自己输入（不是书源），仍做长度上限与
/// 编译失败跳过，避免一条坏规则让整章打不开；替换在块文本上做，
/// 命中后丢弃该块的富文本 spans（偏移已失效，宁可纯文本也不错位）。
class ReplaceRule {
  const ReplaceRule({
    required this.id,
    required this.name,
    required this.pattern,
    this.replacement = '',
    this.isRegex = false,
    this.enabled = true,
    this.bookId,
    this.bookTitle = '',
    this.order = 0,
  });

  final String id;
  final String name;
  final String pattern;
  final String replacement;
  final bool isRegex;
  final bool enabled;

  /// null = 全局；非空 = 只对这本书。
  final String? bookId;
  final String bookTitle;
  final int order;

  bool get isGlobal => bookId == null || bookId!.isEmpty;

  bool appliesTo(String? targetBookId) =>
      enabled && pattern.isNotEmpty && (isGlobal || bookId == targetBookId);

  /// 编译校验：返回错误文案，null = 可用。
  String? validate() {
    if (pattern.isEmpty) return '查找内容不能为空';
    if (pattern.length > 2000) return '查找内容过长（上限 2000 字）';
    if (replacement.length > 2000) return '替换内容过长（上限 2000 字）';
    if (isRegex) {
      try {
        RegExp(pattern);
      } on FormatException catch (e) {
        return '正则不正确：${e.message}';
      }
    }
    return null;
  }

  /// 对一段文本套用本条规则；坏正则原样返回（不抛错打断阅读）。
  String applyToText(String text) {
    if (!enabled || pattern.isEmpty || text.isEmpty) return text;
    if (!isRegex) return text.replaceAll(pattern, replacement);
    final RegExp re;
    try {
      re = RegExp(pattern);
    } on FormatException {
      return text;
    }
    return text.replaceAllMapped(re, (match) {
      return replacement.replaceAllMapped(RegExp(r'\$(\$|\d+)'), (m) {
        final token = m.group(1)!;
        if (token == r'$') return r'$';
        final index = int.parse(token);
        if (index > match.groupCount) return m.group(0)!;
        return match.group(index) ?? '';
      });
    });
  }

  ReplaceRule copyWith({
    String? name,
    String? pattern,
    String? replacement,
    bool? isRegex,
    bool? enabled,
    String? bookId,
    bool clearBook = false,
    String? bookTitle,
    int? order,
  }) {
    return ReplaceRule(
      id: id,
      name: name ?? this.name,
      pattern: pattern ?? this.pattern,
      replacement: replacement ?? this.replacement,
      isRegex: isRegex ?? this.isRegex,
      enabled: enabled ?? this.enabled,
      bookId: clearBook ? null : (bookId ?? this.bookId),
      bookTitle: clearBook ? '' : (bookTitle ?? this.bookTitle),
      order: order ?? this.order,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'pattern': pattern,
    'replacement': replacement,
    'isRegex': isRegex,
    'enabled': enabled,
    if (!isGlobal) 'bookId': bookId,
    if (bookTitle.isNotEmpty) 'bookTitle': bookTitle,
    'order': order,
  };

  static ReplaceRule? tryParse(dynamic raw) {
    if (raw is! Map) return null;
    final pattern = (raw['pattern'] ?? '').toString();
    if (pattern.isEmpty) return null;
    final bookId = (raw['bookId'] ?? '').toString().trim();
    return ReplaceRule(
      id: (raw['id'] ?? '').toString().isEmpty
          ? 'rule_${pattern.hashCode}'
          : raw['id'].toString(),
      name: (raw['name'] ?? '').toString(),
      pattern: pattern,
      replacement: (raw['replacement'] ?? '').toString(),
      isRegex: raw['isRegex'] == true,
      // Legado exports use isEnabled; Moli's own use enabled.
      enabled: raw['enabled'] != false && raw['isEnabled'] != false,
      bookId: bookId.isEmpty ? null : bookId,
      bookTitle: (raw['bookTitle'] ?? '').toString(),
      order: raw['order'] is num ? (raw['order'] as num).toInt() : 0,
    );
  }
}

/// 按 order 依次套用适用于 [bookId] 的规则。
String applyReplaceRules(
  String text,
  Iterable<ReplaceRule> rules, {
  String? bookId,
}) {
  var out = text;
  final sorted = rules.where((r) => r.appliesTo(bookId)).toList()
    ..sort((a, b) => a.order.compareTo(b.order));
  for (final rule in sorted) {
    out = rule.applyToText(out);
    if (out.isEmpty) break;
  }
  return out;
}

/// 套用到整章块列表。无规则命中时返回原列表（不产生新对象，
/// 避免无谓重排版）；文本变化的块丢弃 spans（偏移失效）。
List<ContentBlock> applyReplaceRulesToBlocks(
  List<ContentBlock> blocks,
  Iterable<ReplaceRule> rules, {
  String? bookId,
}) {
  final applicable = rules.where((r) => r.appliesTo(bookId)).toList();
  if (applicable.isEmpty) return blocks;
  var changed = false;
  final out = <ContentBlock>[];
  for (final block in blocks) {
    if (block.text.isEmpty ||
        block.type == BlockType.image ||
        block.type == BlockType.divider) {
      out.add(block);
      continue;
    }
    final next = applyReplaceRules(block.text, applicable, bookId: bookId);
    if (next == block.text) {
      out.add(block);
    } else {
      changed = true;
      out.add(block.copyWith(text: next, spans: const []));
    }
  }
  return changed ? out : blocks;
}

typedef ReplaceRuleSettingReader = Future<String?> Function(String key);
typedef ReplaceRuleSettingWriter = Future<void> Function(
  String key,
  String value,
);

/// 全局单例 store，与 BookSourceStore 同模式：main 里 bind 仓库的
/// get/setSetting，避免与 LibraryRepository 循环 import。
class ReplaceRuleStore extends ChangeNotifier {
  ReplaceRuleStore._();

  static final ReplaceRuleStore instance = ReplaceRuleStore._();

  static const String settingKey = 'replace_rules_v1';

  ReplaceRuleSettingReader? _read;
  ReplaceRuleSettingWriter? _write;
  List<ReplaceRule> _rules = <ReplaceRule>[];
  bool _loaded = false;

  List<ReplaceRule> get rules => List.unmodifiable(_rules);
  List<ReplaceRule> get globalRules =>
      _rules.where((r) => r.isGlobal).toList(growable: false);
  List<ReplaceRule> rulesForBook(String bookId) =>
      _rules.where((r) => r.bookId == bookId).toList(growable: false);
  bool get loaded => _loaded;
  bool get hasEnabled => _rules.any((r) => r.enabled);

  Future<void> bind({
    required ReplaceRuleSettingReader read,
    required ReplaceRuleSettingWriter write,
  }) async {
    _read = read;
    _write = write;
    await reload();
  }

  Future<void> reload() async {
    final read = _read;
    if (read == null) return;
    try {
      final raw = await read(settingKey);
      _rules = decodeRules(raw);
    } catch (_) {
      _rules = <ReplaceRule>[];
    }
    _loaded = true;
    notifyListeners();
  }

  static List<ReplaceRule> decodeRules(String? raw) {
    if (raw == null || raw.trim().isEmpty) return <ReplaceRule>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <ReplaceRule>[];
      final out = <ReplaceRule>[
        for (final item in decoded)
          if (ReplaceRule.tryParse(item) case final rule?) rule,
      ]..sort((a, b) => a.order.compareTo(b.order));
      return out;
    } catch (_) {
      return <ReplaceRule>[];
    }
  }

  static String encodeRules(List<ReplaceRule> rules) =>
      jsonEncode([for (final r in rules) r.toJson()]);

  Future<void> _persist() async {
    final write = _write;
    if (write != null) await write(settingKey, encodeRules(_rules));
    notifyListeners();
  }

  String _newId() =>
      'rr_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';

  /// Imports Legado replaceRule JSON (array or single object).
  /// Legado `scope` names a book/origin the rule is limited to;
  /// Moli scopes by bookId, which cannot be derived from a name,
  /// so scoped rules import disabled with the scope kept in
  /// [ReplaceRule.bookTitle] for the user to re-scope/enable —
  /// never silently widened to global. Returns the import count.
  Future<int> importLegadoRules(String text) async {
    final decoded = jsonDecode(text.trim());
    final items = decoded is List
        ? decoded
        : decoded is Map
        ? <dynamic>[decoded]
        : const <dynamic>[];
    var imported = 0;
    final next = List<ReplaceRule>.of(_rules);
    for (final item in items) {
      final rule = ReplaceRule.tryParse(item);
      if (rule == null || rule.validate() != null) continue;
      final scope = item is Map ? (item['scope'] ?? '').toString().trim() : '';
      final scoped = scope.isNotEmpty && rule.isGlobal;
      next.add(
        ReplaceRule(
          id: _newId(),
          name: rule.name.isEmpty ? '导入规则' : rule.name,
          pattern: rule.pattern,
          replacement: rule.replacement,
          isRegex: rule.isRegex,
          enabled: scoped ? false : rule.enabled,
          bookId: scoped ? 'legado-scope:$scope' : rule.bookId,
          bookTitle: scoped ? scope : rule.bookTitle,
          order: next.length,
        ),
      );
      imported++;
      if (imported >= 500) break;
    }
    if (imported > 0) {
      _rules = next;
      await _persist();
    }
    return imported;
  }

  Future<ReplaceRule> add(ReplaceRule draft) async {
    final rule = ReplaceRule(
      id: draft.id.isEmpty ? _newId() : draft.id,
      name: draft.name,
      pattern: draft.pattern,
      replacement: draft.replacement,
      isRegex: draft.isRegex,
      enabled: draft.enabled,
      bookId: draft.bookId,
      bookTitle: draft.bookTitle,
      order: _rules.length,
    );
    _rules = <ReplaceRule>[..._rules, rule];
    await _persist();
    return rule;
  }

  Future<void> update(ReplaceRule rule) async {
    final idx = _rules.indexWhere((r) => r.id == rule.id);
    if (idx < 0) return;
    _rules = <ReplaceRule>[..._rules]..[idx] = rule;
    await _persist();
  }

  Future<void> setEnabled(String id, bool enabled) async {
    final idx = _rules.indexWhere((r) => r.id == id);
    if (idx < 0) return;
    await update(_rules[idx].copyWith(enabled: enabled));
  }

  Future<void> remove(String id) async {
    _rules = _rules.where((r) => r.id != id).toList();
    _renumber();
    await _persist();
  }

  Future<void> move(String id, int delta) async {
    final idx = _rules.indexWhere((r) => r.id == id);
    if (idx < 0) return;
    final target = (idx + delta).clamp(0, _rules.length - 1);
    if (target == idx) return;
    final next = <ReplaceRule>[..._rules];
    final item = next.removeAt(idx);
    next.insert(target, item);
    _rules = next;
    _renumber();
    await _persist();
  }

  void _renumber() {
    _rules = <ReplaceRule>[
      for (var i = 0; i < _rules.length; i++) _rules[i].copyWith(order: i),
    ];
  }

  /// 正文加载入口（LibraryRepository 调用）。
  List<ContentBlock> applyToBlocks(List<ContentBlock> blocks, String bookId) {
    if (!_loaded || !hasEnabled) return blocks;
    return applyReplaceRulesToBlocks(blocks, _rules, bookId: bookId);
  }

  /// 测试注入：不经持久化直接设定规则。
  @visibleForTesting
  void debugSetRules(List<ReplaceRule> rules) {
    _rules = List<ReplaceRule>.of(rules);
    _loaded = true;
    notifyListeners();
  }
}
