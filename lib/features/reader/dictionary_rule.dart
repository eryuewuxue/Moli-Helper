import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../core/picker_filters.dart';
import '../../data/library_repository.dart';
import '../../widgets/export_text.dart' show saveTextFile;
import '../../widgets/moli_dialog.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../../widgets/moli_spinner.dart';
import '../extensions/extension_export.dart';
import '../extensions/system_proxy.dart';

/// 字典规则（batch168）：默认必应词典，可增删改、导入导出
/// JS，同直链规则式。urlTemplate 里 {word} 换成查的词；
/// 没写 {word} 时词拼在末尾（?q= 自动补）。
class DictionaryRule {
  const DictionaryRule({
    required this.id,
    required this.name,
    required this.urlTemplate,
  });

  final String id;
  final String name;
  final String urlTemplate;

  static const defaultRule = DictionaryRule(
    id: 'bing',
    name: '必应词典',
    urlTemplate: 'https://cn.bing.com/dict/search?q={{key}}&qs=ds&form=CM',
  );

  String urlFor(String word) {
    final encoded = Uri.encodeQueryComponent(word);
    if (urlTemplate.contains('{{key}}') ||
        urlTemplate.contains('{key}') ||
        urlTemplate.contains('{word}')) {
      return urlTemplate
          .replaceAll('{{key}}', encoded)
          .replaceAll('{key}', encoded)
          .replaceAll('{word}', encoded);
    }
    final sep = urlTemplate.contains('?') ? '&q=' : '?q=';
    return '$urlTemplate$sep$encoded';
  }

  String toJsRule() =>
      'export default {\n'
      '  name: ${jsonEncode(name)},\n'
      '  urlTemplate: ${jsonEncode(urlTemplate)},\n'
      '};\n';

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'urlTemplate': urlTemplate,
  };

  static DictionaryRule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final url = '${raw['urlTemplate'] ?? raw['url'] ?? ''}'.trim();
    if (url.isEmpty) return null;
    final name = '${raw['name'] ?? ''}'.trim();
    return DictionaryRule(
      id: '${raw['id'] ?? ''}'.trim().isEmpty
          ? 'dict-${url.hashCode}'
          : '${raw['id']}',
      name: name.isEmpty ? (Uri.tryParse(url)?.host ?? '字典') : name,
      urlTemplate: url,
    );
  }
}

const dictionaryRulesSettingKey = 'dictionary_rules_v1';

Future<List<DictionaryRule>> loadDictionaryRules(
  LibraryRepository repository,
) async {
  final raw = await repository.getSetting(dictionaryRulesSettingKey);
  if (raw == null) return const [DictionaryRule.defaultRule];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return [for (final item in decoded) ?DictionaryRule.fromJson(item)];
    }
  } catch (_) {}
  return const [DictionaryRule.defaultRule];
}

Future<void> saveDictionaryRules(
  LibraryRepository repository,
  List<DictionaryRule> rules,
) => repository.setSetting(
  dictionaryRulesSettingKey,
  jsonEncode([for (final r in rules) r.toJson()]),
);

/// 解析字典规则导入：JS（export default/const config）、JSON、
/// 或只填查词地址模板。失败带真实原因。
DictionaryRule parseDictionaryRuleImport(String raw) {
  final text = raw.replaceFirst('\uFEFF', '').trim();
  if (text.isEmpty) throw const FormatException('没有粘贴内容');
  final uri = Uri.tryParse(text);
  if (!text.startsWith('{') &&
      !text.startsWith('export') &&
      !text.startsWith('const') &&
      !text.startsWith('let') &&
      !text.startsWith('var') &&
      !text.startsWith('module') &&
      uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty &&
      !text.contains(RegExp(r'\s'))) {
    return DictionaryRule(
      id: 'dict-${DateTime.now().microsecondsSinceEpoch}',
      name: uri.host,
      urlTemplate: text,
    );
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(jsConfigToJson(text));
  } catch (e) {
    if (e is FormatException && e.message.contains('JS 配置')) rethrow;
    throw FormatException('不是有效 JS/JSON 字典规则：$e');
  }
  final rule = DictionaryRule.fromJson(decoded);
  if (rule == null) {
    throw const FormatException('缺查词地址（urlTemplate）');
  }
  final parsed = Uri.tryParse(
    rule.urlTemplate.replaceAll('{{key}}', 'x').replaceAll('{word}', 'x'),
  );
  if (parsed == null ||
      (parsed.scheme != 'https' && parsed.scheme != 'http') ||
      parsed.host.isEmpty) {
    throw FormatException('查词地址不是有效链接：${rule.urlTemplate}');
  }
  return DictionaryRule(
    id: 'dict-${DateTime.now().microsecondsSinceEpoch}-${rule.name.hashCode}',
    name: rule.name,
    urlTemplate: rule.urlTemplate,
  );
}

Future<DictionaryRule> fetchDictionaryRuleImport(
  String url, {
  HttpClient? client,
}) async {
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
      throw FormatException('下载字典规则失败：HTTP ${response.statusCode}');
    }
    return parseDictionaryRuleImport(text);
  } finally {
    if (ownClient) http.close(force: true);
  }
}

/// 查词：抓规则页面，抽正文文本。必应词典优先取 qdef 释义区。
Future<String> lookupDictionary(
  DictionaryRule rule,
  String word, {
  HttpClient? client,
}) async {
  final ownClient = client == null;
  final http = client ?? HttpClient();
  try {
    if (ownClient) {
      await SystemProxy.ensureFresh();
      http.findProxy = (u) => SystemProxy.routeFor(u).directive;
    }
    http.connectionTimeout = const Duration(seconds: 30);
    final request = await http
        .getUrl(Uri.parse(rule.urlFor(word)))
        .timeout(const Duration(seconds: 60));
    request.headers.set(
      HttpHeaders.userAgentHeader,
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36',
    );
    final response = await request.close().timeout(const Duration(seconds: 60));
    final html = await utf8.decoder.bind(response).join();
    if (response.statusCode != 200) {
      throw FormatException('查词失败：HTTP ${response.statusCode}');
    }
    return extractDictionaryText(html, word);
  } finally {
    if (ownClient) http.close(force: true);
  }
}

String extractDictionaryText(String html, String word) {
  final structured = _extractBingStructured(html);
  if (structured != null) return structured;
  var source = html;
  final qdef = RegExp(r'class="qdef"').firstMatch(source);
  if (qdef != null) {
    source = source.substring(qdef.start);
    final end = source.indexOf('class="se_div"');
    if (end > 0) source = source.substring(0, end);
  }
  source = source
      .replaceAll(RegExp(r'<script[\s\S]*?</script>'), '\n')
      .replaceAll(RegExp(r'<style[\s\S]*?</style>'), '\n')
      .replaceAll(RegExp(r'<br\s*/?>'), '\n')
      .replaceAll(RegExp(r'</(div|p|li|tr|h1|h2|span)>'), '\n');
  var text = source.replaceAll(RegExp(r'<[^>]+>'), ' ');
  text = _decodeEntities(text);
  const skip = {
    'All',
    'AI Mode',
    'Images',
    'Videos',
    'Maps',
    'News',
    'Shopping',
    'More',
    'Flights',
    'Notebook',
    'Privacy',
    'Terms',
    'Advertise',
    'About our ads',
    'Search tips:',
    'Ensure words are spelled correctly.',
    'Try rephrasing keywords or using synonyms.',
    'Try less specific keywords.',
    'Make your queries as concise as possible.',
  };
  final lines = <String>[];
  for (final raw in text.split('\n')) {
    final line = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (line.isEmpty || skip.contains(line) || _isGarbageLine(line)) continue;
    if (line == '$word - Search Dictionary') continue;
    if (line.startsWith('©')) continue;
    if (lines.isNotEmpty && lines.last == line) continue;
    lines.add(line);
  }
  if (lines.isEmpty) return '没有查到「$word」';
  return lines.take(80).join('\n');
}

/// 阅读器选区「字典」抽屉：内置查词，不跳转。
Future<void> showDictionarySheet(
  BuildContext context, {
  required String word,
  required LibraryRepository repository,
  Future<String> Function(DictionaryRule rule, String word)? lookupOverride,
}) async {
  final rules = await loadDictionaryRules(repository);
  if (!context.mounted) return;
  await showMoliSheet<void>(
    context: context,
    builder: (sheetContext) => _DictionarySheet(
      word: word,
      rules: rules.isEmpty ? const [DictionaryRule.defaultRule] : rules,
      lookup: lookupOverride ?? lookupDictionary,
    ),
  );
}

class _DictionarySheet extends StatefulWidget {
  const _DictionarySheet({
    required this.word,
    required this.rules,
    required this.lookup,
  });

  final String word;
  final List<DictionaryRule> rules;
  final Future<String> Function(DictionaryRule rule, String word) lookup;

  @override
  State<_DictionarySheet> createState() => _DictionarySheetState();
}

class _DictionarySheetState extends State<_DictionarySheet> {
  late DictionaryRule _rule = widget.rules.first;
  late Future<String> _future = widget.lookup(_rule, widget.word);

  void _switch(DictionaryRule rule) {
    if (rule.id == _rule.id) return;
    setState(() {
      _rule = rule;
      _future = widget.lookup(rule, widget.word);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final word = widget.word;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    word,
                    key: const ValueKey('dictionary-word'),
                    style: MoliType.serif(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                Text(
                  _rule.name,
                  style: MoliType.sans(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            if (widget.rules.length > 1) ...[
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final rule in widget.rules)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: GestureDetector(
                          key: ValueKey('dictionary-switch-${rule.id}'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _switch(rule),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: rule.id == _rule.id
                                  ? scheme.primary
                                  : scheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              rule.name,
                              style: MoliType.sans(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: rule.id == _rule.id
                                    ? scheme.onPrimary
                                    : scheme.onSurface,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.55,
              ),
              child: FutureBuilder<String>(
                future: _future,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 32),
                      child: Center(child: MoliSpinner()),
                    );
                  }
                  if (snapshot.hasError) {
                    return SelectableText(
                      '查词失败：${snapshot.error}',
                      key: const ValueKey('dictionary-result'),
                    );
                  }
                  return SingleChildScrollView(
                    child: SelectableText(
                      snapshot.data ?? '',
                      key: const ValueKey('dictionary-result'),
                      style: MoliType.sans(
                        fontSize: 15,
                        height: 1.7,
                        color: scheme.onSurface,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 设置「字典规则」管理页：同直链规则式。
class DictionaryRulesPage extends StatefulWidget {
  const DictionaryRulesPage({super.key, required this.repository});

  final LibraryRepository repository;

  @override
  State<DictionaryRulesPage> createState() => _DictionaryRulesPageState();
}

class _DictionaryRulesPageState extends State<DictionaryRulesPage> {
  List<DictionaryRule> _rules = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rules = await loadDictionaryRules(widget.repository);
    if (mounted) {
      setState(() {
        _rules = rules;
        _loading = false;
      });
    }
  }

  Future<void> _save(List<DictionaryRule> rules) async {
    setState(() => _rules = rules);
    await saveDictionaryRules(widget.repository, rules);
  }

  Future<void> _addRule(DictionaryRule rule) async {
    await _save([..._rules, rule]);
    if (mounted) showMoliSnackBar(context, '已添加：${rule.name}');
  }

  Future<void> _addAny(String raw) => _addRule(parseDictionaryRuleImport(raw));

  Future<void> _showImportMenu() async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: '导入字典规则',
        items: [
          MoliMenuItem(
            key: const ValueKey('dictionary-network-import'),
            icon: Icons.cloud_download_rounded,
            label: '网络导入',
            onTap: () => Navigator.pop(sheetContext, 'network'),
          ),
          MoliMenuItem(
            key: const ValueKey('dictionary-new-import'),
            icon: Icons.add_rounded,
            label: '新建导入',
            onTap: () => Navigator.pop(sheetContext, 'new'),
          ),
          MoliMenuItem(
            key: const ValueKey('dictionary-local-import'),
            icon: Icons.folder_open_rounded,
            label: '本地导入',
            onTap: () => Navigator.pop(sheetContext, 'local'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'network':
        await _networkImport();
      case 'new':
        await _newImport();
      case 'local':
        await _localImport();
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

  Future<void> _networkImport() async {
    final link = await _inputDialog(
      title: '网络导入',
      hint: '粘贴 JS 规则链接',
      fieldKey: 'dictionary-network-field',
      confirmKey: 'dictionary-network-confirm',
    );
    if (link == null) return;
    try {
      await _addAny(await fetchRuleText(link));
    } on FormatException catch (e) {
      if (mounted) showMoliSnackBar(context, '导入失败：${e.message}');
    }
  }

  Future<void> _newImport() async {
    final text = await _inputDialog(
      title: '新建导入',
      hint: '粘贴 JS/JSON，或只填查词地址',
      fieldKey: 'dictionary-new-field',
      confirmKey: 'dictionary-new-confirm',
      minLines: 3,
    );
    if (text == null) return;
    try {
      await _addAny(text);
    } on FormatException catch (e) {
      if (mounted) showMoliSnackBar(context, '添加失败：${e.message}');
    }
  }

  Future<void> _localImport() async {
    final file = await openFile(
      acceptedTypeGroups: const [extensionPickerGroup],
    );
    if (file == null) return;
    try {
      await _addAny(await file.readAsString());
    } on FormatException catch (e) {
      if (mounted) showMoliSnackBar(context, '导入失败：${e.message}');
    }
  }

  Future<void> _edit(DictionaryRule rule) async {
    final name = TextEditingController(text: rule.name);
    final url = TextEditingController(text: rule.urlTemplate);
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑字典规则'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('dictionary-edit-name'),
              controller: name,
              decoration: const InputDecoration(labelText: '名称'),
            ),
            TextField(
              key: const ValueKey('dictionary-edit-url'),
              controller: url,
              decoration: const InputDecoration(labelText: '查词地址（{word} 为词）'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('dictionary-edit-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _save([
      for (final r in _rules)
        if (r.id == rule.id)
          DictionaryRule(
            id: r.id,
            name: name.text.trim().isEmpty ? r.name : name.text.trim(),
            urlTemplate: url.text.trim().isEmpty
                ? r.urlTemplate
                : url.text.trim(),
          )
        else
          r,
    ]);
  }

  Future<void> _delete(DictionaryRule rule) async {
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除字典规则'),
        content: Text('删除「${rule.name}」？'),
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
      await _save([
        for (final r in _rules)
          if (r.id != rule.id) r,
      ]);
    }
  }

  Future<void> _exportRule(DictionaryRule rule) async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: rule.name,
        items: [
          MoliMenuItem(
            key: const ValueKey('dictionary-export-link'),
            icon: Icons.link_rounded,
            label: '导出网络链接',
            onTap: () => Navigator.pop(sheetContext, 'link'),
          ),
          MoliMenuItem(
            key: const ValueKey('dictionary-export-file'),
            icon: Icons.javascript_rounded,
            label: '导出本地文件',
            onTap: () => Navigator.pop(sheetContext, 'file'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'file') {
      final message = await saveTextFile(
        context,
        fileName: moliRuleExportFileName('茉莉字典规则', rule.name),
        text: rule.toJsRule(),
        mimeType: 'text/javascript',
      );
      if (mounted && message != null) showMoliSnackBar(context, message);
      return;
    }
    try {
      final link = await uploadExtensionExport(
        ExtensionExportPayload(
          fileName: moliRuleExportFileName('茉莉字典规则', rule.name),
          script: rule.toJsRule(),
          count: 1,
        ),
      );
      if (!mounted) return;
      await showMoliDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('导出网络链接'),
          content: SelectableText(link),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: link));
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('复制链接'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '导出失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MoliFloatingScaffold(
      title: '字典规则',
      trailing: [
        MoliFloatingButton(
          key: const ValueKey('dictionary-more'),
          icon: Icons.more_vert_rounded,
          tooltip: '导入字典规则',
          onPressed: _showImportMenu,
        ),
      ],
      body: _loading
          ? const Center(child: MoliSpinner())
          : _rules.isEmpty
          ? const Center(child: Text('还没有字典规则，点右上角 ⋮ 导入'))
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
                  onTap: () => _edit(rule),
                  onLongPress: () => _exportRule(rule),
                  child: Container(
                    key: ValueKey('dictionary-rule-${rule.id}'),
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
                                rule.urlTemplate,
                                style: MoliType.sans(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          key: ValueKey('dictionary-copy-${rule.id}'),
                          tooltip: '复制 JS 规则',
                          icon: const Icon(Icons.content_copy_rounded),
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: rule.toJsRule()),
                            );
                            if (context.mounted) {
                              showMoliSnackBar(context, '已复制 JS 规则');
                            }
                          },
                        ),
                        IconButton(
                          key: ValueKey('dictionary-delete-${rule.id}'),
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

/// 必应原规则 showRule 等效解析：#headword / .hd_tf_lh 拼音 /
/// .qdef ul 释义 / .df_div 详解 / #sentenceSeg 例句。
/// 例句只取 sentenceSeg 的 sen_en/sen_cn，网页片段垃圾过滤掉；
/// 释义缺失时明确说没查到，不拿垃圾例句充数（batch169）。
String? _extractBingStructured(String html) {
  String? grabIn(String source, String pattern) {
    final m = RegExp(pattern, dotAll: true).firstMatch(source);
    if (m == null) return null;
    final text = _stripHtml(m.group(1)!);
    return text.isEmpty ? null : text;
  }

  String classPat(String cls, String tag) =>
      '<$tag[^>]*class="[^"]*\\b$cls\\b[^"]*"[^>]*>(.*?)</$tag>';

  final headword =
      grabIn(html, r'id="headword"[^>]*>(.*?)</') ??
      grabIn(html, r'<h1[^>]*>(.*?)</h1>');
  final phonetic = [
    grabIn(html, classPat('hd_tf_lh', 'div')),
    grabIn(html, classPat('hd_prUS', 'div')),
    grabIn(html, classPat('hd_pr', 'div')),
  ].whereType<String>().toSet().join('  ');

  // 释义区：qdef 到 se_div / sentenceSeg 之间。
  var qdef = html;
  final qStart = RegExp(r'class="[^"]*\bqdef\b').firstMatch(html);
  if (qStart != null) {
    qdef = html.substring(qStart.start);
    final end = RegExp(r'class="[^"]*\bse_div\b|id="sentenceSeg"')
        .firstMatch(qdef);
    if (end != null) qdef = qdef.substring(0, end.start);
  }
  final defs = <String>[];
  for (final li in RegExp(
    r'<li[^>]*>(.*?)</li>',
    dotAll: true,
  ).allMatches(qdef)) {
    final inner = li.group(1)!;
    final pos = grabIn(inner, classPat('pos', 'span'));
    final def = grabIn(inner, classPat('def', 'span'));
    if (def != null && def.isNotEmpty) {
      defs.add(pos == null ? def : '$pos $def');
    }
  }
  if (defs.isEmpty) {
    // 详解区 df_div：标题 + 内容行。
    for (final m in RegExp(
      r'class="[^"]*\bb_primtxt\b[^"]*"[^>]*>(.*?)</h2>(.*?)(?=class="[^"]*\bb_primtxt\b|id="sentenceSeg"|$)',
      dotAll: true,
    ).allMatches(html)) {
      final title = _stripHtml(m.group(1)!);
      final body = _stripHtml(m.group(2)!);
      if (body.isNotEmpty && !_isGarbageLine(body)) {
        defs.add(title.isEmpty ? body : '$title：$body');
      }
    }
  }
  if (defs.isEmpty && qStart != null) {
    for (final li in RegExp(
      r'<li[^>]*>(.*?)</li>',
      dotAll: true,
    ).allMatches(qdef)) {
      final text = _stripHtml(li.group(1)!);
      if (text.isNotEmpty && !_isGarbageLine(text)) defs.add(text);
    }
  }

  // 例句：只认 sentenceSeg 内的 sen_en/sen_cn 成对；没有就
  // 退到 sen_li 但必须过垃圾过滤。
  final examples = <String>[];
  final segStart = html.indexOf('id="sentenceSeg"');
  final seg = segStart >= 0 ? html.substring(segStart) : html;
  final ens = RegExp(
    classPat('sen_en', 'div'),
    dotAll: true,
  ).allMatches(seg).map((m) => _stripHtml(m.group(1)!)).toList();
  final cns = RegExp(
    classPat('sen_cn', 'div'),
    dotAll: true,
  ).allMatches(seg).map((m) => _stripHtml(m.group(1)!)).toList();
  for (var i = 0; i < ens.length && examples.length < 5; i++) {
    final en = ens[i];
    final cn = i < cns.length ? cns[i] : '';
    final line = cn.isEmpty ? en : '$en $cn';
    if (en.isNotEmpty && !_isGarbageLine(line)) examples.add(line);
  }
  if (examples.isEmpty) {
    for (final m in RegExp(
      classPat('sen_li', 'li'),
      dotAll: true,
    ).allMatches(seg)) {
      final text = _stripHtml(m.group(1)!);
      if (text.isNotEmpty && !_isGarbageLine(text)) examples.add(text);
      if (examples.length >= 5) break;
    }
  }

  if (headword == null && defs.isEmpty) return null;
  final lines = <String>[
    if (headword != null) headword,
    if (phonetic.isNotEmpty) phonetic,
    if (defs.isEmpty) '没有查到释义' else ...defs,
    if (examples.isNotEmpty) ...['例句', ...examples],
  ];
  return lines.join('\n');
}

/// 网页片段垃圾：域名、基于N个网页、网址、过长无标点串。
bool _isGarbageLine(String line) {
  if (RegExp(r'基于\s*\d+\s*个网页').hasMatch(line)) return true;
  if (RegExp(r'(www\.|https?://|\.com\b|\.cn\b|\.net\b)').hasMatch(line)) {
    return true;
  }
  if (line.contains('&#')) return true;
  return false;
}

String _stripHtml(String raw) {
  var text = raw
      .replaceAll(RegExp(r'<script[\s\S]*?</script>'), ' ')
      .replaceAll(RegExp(r'<style[\s\S]*?</style>'), ' ')
      .replaceAll(RegExp(r'<br\s*/?>'), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ');
  text = _decodeEntities(text);
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _decodeEntities(String text) {
  var out = text
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'");
  out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final code = int.tryParse(m.group(1)!);
    return code == null ? m.group(0)! : String.fromCharCode(code);
  });
  out = out.replaceAllMapped(RegExp(r'&#[xX]([0-9a-fA-F]+);'), (m) {
    final code = int.tryParse(m.group(1)!, radix: 16);
    return code == null ? m.group(0)! : String.fromCharCode(code);
  });
  return out.replaceAll('&amp;', '&');
}
