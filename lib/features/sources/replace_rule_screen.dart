import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_snackbar.dart';
import 'replace_rule.dart';
import 'source_store.dart';

/// 替换净化管理（批次5）：全局 / 按书规则，字面或正则，逐条开关。
/// 作用于正文加载，原始存储不变，关掉即恢复原文。
class ReplaceRuleScreen extends StatelessWidget {
  const ReplaceRuleScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
              child: Row(
                children: [
                  MoliFloatingButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: '返回',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: MoliFloatingCapsule(
                      alignment: Alignment.center,
                      child: _Title(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  MoliFloatingButton(
                    key: const ValueKey('replace-rule-add'),
                    icon: Icons.add_rounded,
                    tooltip: '新建规则',
                    onPressed: () => _edit(context, null),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: ReplaceRuleStore.instance,
                builder: (context, _) {
                  final rules = ReplaceRuleStore.instance.rules;
                  if (rules.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 72,
                              height: 72,
                              decoration: BoxDecoration(
                                color: MoliSemanticColors.of(context)
                                    .accentSoft,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.cleaning_services_outlined,
                                size: 34,
                                color: scheme.primary,
                              ),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              '还没有净化规则',
                              style: MoliType.serif(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '把正文里的广告、水印、错别字替换掉。\n点右上角 + 新建，可选全局或只对某本书。',
                              textAlign: TextAlign.center,
                              style: MoliType.sans(
                                fontSize: 13.5,
                                height: 1.6,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  return ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                    itemCount: rules.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) =>
                        _ruleCard(context, rules[index], index, rules.length),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _ruleCard(
    BuildContext context,
    ReplaceRule rule,
    int index,
    int total,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final scope = rule.isGlobal
        ? '全局'
        : '《${rule.bookTitle.isEmpty ? '指定书' : rule.bookTitle}》';
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    rule.name.isEmpty ? rule.pattern : rule.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: MoliType.serif(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: rule.enabled
                          ? scheme.onSurface
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '「${rule.pattern}」→「${rule.replacement.isEmpty ? '（删除）' : rule.replacement}」',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: MoliType.sans(
                      fontSize: 12.5,
                      height: 1.45,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 7),
                  Wrap(
                    spacing: 6,
                    children: [
                      _tag(context, scope),
                      _tag(context, rule.isRegex ? '正则' : '字面'),
                      if (!rule.enabled) _tag(context, '已停用'),
                    ],
                  ),
                ],
              ),
            ),
            Switch(
              key: ValueKey('replace-rule-enable-${rule.id}'),
              value: rule.enabled,
              onChanged: (v) =>
                  ReplaceRuleStore.instance.setEnabled(rule.id, v),
            ),
            PopupMenuButton<String>(
              key: ValueKey('replace-rule-more-${rule.id}'),
              tooltip: '更多操作',
              icon: const Icon(Icons.more_vert_rounded),
              onSelected: (action) async {
                switch (action) {
                  case 'edit':
                    await _edit(context, rule);
                  case 'up':
                    await ReplaceRuleStore.instance.move(rule.id, -1);
                  case 'down':
                    await ReplaceRuleStore.instance.move(rule.id, 1);
                  case 'delete':
                    await ReplaceRuleStore.instance.remove(rule.id);
                    if (context.mounted) {
                      showMoliSnackBar(context, '已删除净化规则');
                    }
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'edit', child: Text('编辑')),
                PopupMenuItem(
                  value: 'up',
                  enabled: index > 0,
                  child: const Text('上移（先执行）'),
                ),
                PopupMenuItem(
                  value: 'down',
                  enabled: index < total - 1,
                  child: const Text('下移'),
                ),
                PopupMenuItem(
                  value: 'delete',
                  child: Text('删除', style: TextStyle(color: scheme.error)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _tag(BuildContext context, String text) {
    final semantic = MoliSemanticColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: semantic.accentSoft,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: MoliType.sans(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: semantic.accent,
        ),
      ),
    );
  }

  Future<void> _edit(BuildContext context, ReplaceRule? existing) async {
    final saved = await showMoliDialog<bool>(
      context: context,
      builder: (_) => _ReplaceRuleEditor(existing: existing),
    );
    if (saved == true && context.mounted) {
      showMoliSnackBar(context, existing == null ? '净化规则已添加' : '净化规则已保存');
    }
  }
}

class _Title extends StatelessWidget {
  const _Title();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: ReplaceRuleStore.instance,
      builder: (context, _) {
        final count = ReplaceRuleStore.instance.rules.length;
        return Text(
          count == 0 ? '替换净化' : '替换净化 · $count 条',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: MoliType.serif(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        );
      },
    );
  }
}

class _ReplaceRuleEditor extends StatefulWidget {
  const _ReplaceRuleEditor({this.existing});

  final ReplaceRule? existing;

  @override
  State<_ReplaceRuleEditor> createState() => _ReplaceRuleEditorState();
}

class _ReplaceRuleEditorState extends State<_ReplaceRuleEditor> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _pattern = TextEditingController(
    text: widget.existing?.pattern ?? '',
  );
  late final _replacement = TextEditingController(
    text: widget.existing?.replacement ?? '',
  );
  late bool _isRegex = widget.existing?.isRegex ?? false;
  late String? _bookId = widget.existing?.bookId;
  late String _bookTitle = widget.existing?.bookTitle ?? '';
  List<BookShelfItem> _books = const <BookShelfItem>[];
  String? _error;

  @override
  void initState() {
    super.initState();
    final repository = BookSourceStore.instance.repository;
    if (repository != null) {
      repository.listShelf().then((items) {
        if (mounted) setState(() => _books = items);
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _pattern.dispose();
    _replacement.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final draft = ReplaceRule(
      id: widget.existing?.id ?? '',
      name: _name.text.trim(),
      pattern: _pattern.text,
      replacement: _replacement.text,
      isRegex: _isRegex,
      enabled: widget.existing?.enabled ?? true,
      bookId: _bookId,
      bookTitle: _bookTitle,
      order: widget.existing?.order ?? 0,
    );
    final error = draft.validate();
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    if (widget.existing == null) {
      await ReplaceRuleStore.instance.add(draft);
    } else {
      await ReplaceRuleStore.instance.update(draft);
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.existing == null ? '新建净化规则' : '编辑净化规则'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const ValueKey('replace-rule-name'),
              controller: _name,
              decoration: const InputDecoration(
                labelText: '规则名（可选）',
                hintText: '如：去广告',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('replace-rule-pattern'),
              controller: _pattern,
              decoration: InputDecoration(
                labelText: _isRegex ? '查找（正则）' : '查找',
                hintText: _isRegex ? r'如：www\.\S+\.com' : '要替换掉的文字',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('replace-rule-replacement'),
              controller: _replacement,
              decoration: InputDecoration(
                labelText: '替换为（留空 = 删除）',
                hintText: _isRegex ? r'可用 $1 引用分组' : '',
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              key: const ValueKey('replace-rule-regex'),
              contentPadding: EdgeInsets.zero,
              title: const Text('正则替换'),
              subtitle: const Text('关 = 字面替换，原样匹配'),
              value: _isRegex,
              onChanged: (v) => setState(() => _isRegex = v),
            ),
            const SizedBox(height: 4),
            Text(
              '作用范围',
              style: MoliType.sans(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  key: const ValueKey('replace-rule-scope-global'),
                  label: const Text('全局（所有书）'),
                  selected: _bookId == null,
                  onSelected: (_) => setState(() {
                    _bookId = null;
                    _bookTitle = '';
                  }),
                ),
                for (final item in _books.take(30))
                  ChoiceChip(
                    key: ValueKey('replace-rule-scope-${item.book.id}'),
                    label: Text(
                      item.book.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    selected: _bookId == item.book.id,
                    onSelected: (_) => setState(() {
                      _bookId = item.book.id;
                      _bookTitle = item.book.title;
                    }),
                  ),
              ],
            ),
            if (_books.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '书架暂无书籍时只能建全局规则；加书后再建按书规则。',
                  style: MoliType.sans(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: MoliType.sans(fontSize: 13, color: scheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('replace-rule-save'),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
