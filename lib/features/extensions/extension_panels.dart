import 'package:flutter/material.dart';

import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_spinner.dart';
import '../../widgets/moli_snackbar.dart';
import 'extension_models.dart';
import 'extension_store.dart';

/// 声明式筛选抽屉：select 单选 / multi 多选（chips）、switch、text。
/// 选项变更即 emit filter.change + getFilters 刷新动态选项（联动），
/// 确定后把 filters 对象交回调用方传 explore(categoryId, filters, page)。
class ExtensionFilterSheet extends StatefulWidget {
  const ExtensionFilterSheet({
    super.key,
    required this.store,
    required this.extension,
    required this.categoryId,
    required this.fields,
    required this.values,
  });
  final ExtensionStore store;
  final InstalledExtension extension;
  final String categoryId;
  final List<ExtensionPanelField> fields;
  final Map<String, dynamic> values;

  @override
  State<ExtensionFilterSheet> createState() => _ExtensionFilterSheetState();
}

class _ExtensionFilterSheetState extends State<ExtensionFilterSheet> {
  late List<ExtensionPanelField> _fields = widget.fields;
  late Map<String, dynamic> _values = ExtensionPanelField.reconcile(
    widget.fields,
    widget.values,
  );
  bool _linking = false;

  Map<String, dynamic> _collect() => Map<String, dynamic>.of(_values);

  /// 变更联动：JS 可换选项表/合并值，失败不静默、保留当前选择。
  Future<void> _changed(String fieldId) async {
    if (_linking) return;
    setState(() => _linking = true);
    try {
      final result = await widget.store.filterChanged(
        widget.extension,
        widget.categoryId,
        fieldId,
        _collect(),
      );
      if (!mounted) return;
      setState(() {
        _fields = result.fields;
        _values = result.values;
      });
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '筛选选项刷新失败：$e');
    } finally {
      if (mounted) setState(() => _linking = false);
    }
  }

  /// 筛选内按钮：emit button.tap 带当前筛选值，handler 可返回
  /// {message}/{values}/{filters} 刷新面板。
  Future<void> _tapButton(ExtensionPanelField f) async {
    try {
      final result = await widget.store.panelButtonTap(
        widget.extension,
        f,
        _collect(),
        place: 'filter',
        categoryId: widget.categoryId,
      );
      if (!mounted) return;
      if (result is Map) {
        if (result['message'] != null) {
          showMoliSnackBar(context, '${result['message']}');
        }
        final fields = ExtensionPanelField.parseList(result);
        setState(() {
          if (fields.isNotEmpty) _fields = fields;
          if (result['values'] is Map) {
            _values = ExtensionPanelField.reconcile(_fields, {
              ..._values,
              ...(result['values'] as Map).cast<String, dynamic>(),
            });
          }
        });
      }
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '按钮执行失败：$e');
    }
  }

  Widget _rowsLayout() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: ExtensionPanelGrid(
        fields: _fields,
        values: _values,
        keyPrefix: 'extension-filter',
        onValueChanged: (f, v) {
          setState(() => _values[f.id] = v);
          // 文本输入不逐字联动，提交时 grid 再报一次同值触发。
          if (f.isSelect || f.isDropdown || f.isSwitch) _changed(f.id);
        },
        onButton: _tapButton,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetHeading(title: '筛选'),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_fields.isEmpty)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
                        child: Text('该分类未声明筛选'),
                      ),
                    if (_fields.isNotEmpty) _rowsLayout(),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 16),
              child: Row(
                children: [
                  OutlinedButton(
                    key: const ValueKey('extension-filter-reset'),
                    onPressed: _linking
                        ? null
                        : () => setState(() {
                            _values = ExtensionPanelField.defaultValues(
                              _fields,
                            );
                          }),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 50),
                    ),
                    child: const Text('重置'),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      key: const ValueKey('extension-filter-apply'),
                      onPressed: _linking
                          ? null
                          : () => Navigator.of(context).pop(_collect()),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 50),
                      ),
                      child: _linking
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: MoliSpinner(size: 20, strokeWidth: 2),
                            )
                          : const Text('确定'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 字段声明颜色名（labelColor/color）到 Color 的小映射，
/// 海阔式红字标签写 labelColor:"red"。
Color? extensionPanelColor(Object? raw) => switch ('$raw'.toLowerCase()) {
  'red' => const Color(0xFFE5484D),
  'blue' => const Color(0xFF1565E8),
  'green' => const Color(0xFF1F9D55),
  'orange' => const Color(0xFFF08C00),
  'grey' || 'gray' => const Color(0xFF8A94A6),
  _ => null,
};

/// 面板声明式字段网格（筛选/登录混排）：button 按钮（row/weight 分宽）、
/// dropdown 下拉行（标签+当前值+箭头，点开选项抽屉）、
/// label/divider 分隔标题行，与 select/multi/switch/text 混排。
/// 首页、筛选抽屉共用；登录抽屉同规则（见 extension_screens）。
class ExtensionPanelGrid extends StatefulWidget {
  const ExtensionPanelGrid({
    super.key,
    required this.fields,
    required this.values,
    required this.keyPrefix,
    required this.onValueChanged,
    required this.onButton,
  });
  final List<ExtensionPanelField> fields;
  final Map<String, dynamic> values;

  /// 控件 key 前缀：按钮/下拉/选项/文本开关分别为
  /// keyPrefix-button-id、-dropdown-id、-id-value、-field-id。
  final String keyPrefix;
  final void Function(ExtensionPanelField field, dynamic value) onValueChanged;
  final void Function(ExtensionPanelField field) onButton;

  @override
  State<ExtensionPanelGrid> createState() => _ExtensionPanelGridState();
}

class _ExtensionPanelGridState extends State<ExtensionPanelGrid> {
  final _controllers = <String, TextEditingController>{};

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _controllerFor(ExtensionPanelField f) {
    final c = _controllers.putIfAbsent(
      f.id,
      () => TextEditingController(text: '${widget.values[f.id] ?? ''}'),
    );
    final want = '${widget.values[f.id] ?? ''}';
    if (c.text != want && c.selection.baseOffset < 0) c.text = want;
    return c;
  }

  /// 灰色圆角块（截图按钮面）：主题感知，暗色自动深灰。
  BoxDecoration _blockDecoration() {
    final scheme = Theme.of(context).colorScheme;
    return BoxDecoration(
      color: Color.lerp(scheme.surface, scheme.onSurface, 0.07)!,
      borderRadius: BorderRadius.circular(14),
    );
  }

  Widget _button(ExtensionPanelField f) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('${widget.keyPrefix}-button-${f.id}'),
        borderRadius: BorderRadius.circular(14),
        onTap: () => widget.onButton(f),
        child: Container(
          height: 56,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: _blockDecoration(),
          child: Text(
            f.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: extensionPanelColor(f.raw['color']),
            ),
          ),
        ),
      ),
    );
  }

  Widget _label(ExtensionPanelField f) {
    return Container(
      key: ValueKey('${widget.keyPrefix}-label-${f.id}'),
      height: 56,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: _blockDecoration(),
      child: Text(
        f.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: extensionPanelColor(f.raw['color']),
        ),
      ),
    );
  }

  Future<void> _pickDropdown(ExtensionPanelField f) async {
    final picked = await showMoliSheet<String>(
      context: context,
      builder: (ctx) => MoliMenuSheet(
        title: f.title,
        items: [
          for (final o in f.options)
            MoliMenuItem(
              label: o.label,
              selected: '${widget.values[f.id]}' == o.value,
              trailing: '${widget.values[f.id]}' == o.value
                  ? null
                  : const SizedBox.shrink(),
              onTap: () => Navigator.pop(ctx, o.value),
            ),
        ],
      ),
    );
    if (picked != null) widget.onValueChanged(f, picked);
  }

  /// 下拉行：左标签（缺省红字，海阔式）+ 中当前值 + 右箭头。
  Widget _dropdown(ExtensionPanelField f) {
    final current = f.options.where((o) => o.value == '${widget.values[f.id]}');
    final label = current.isEmpty ? '' : current.first.label;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('${widget.keyPrefix}-dropdown-${f.id}'),
        borderRadius: BorderRadius.circular(14),
        onTap: () => _pickDropdown(f),
        child: Container(
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: _blockDecoration(),
          child: Row(
            children: [
              Text(
                f.title,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color:
                      extensionPanelColor(f.raw['labelColor']) ??
                      const Color(0xFFE5484D),
                ),
              ),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Icon(Icons.arrow_drop_down_rounded, size: 26),
            ],
          ),
        ),
      ),
    );
  }

  Widget _select(ExtensionPanelField f) {
    final scheme = Theme.of(context).colorScheme;
    final selected = f.isMulti
        ? ((widget.values[f.id] as List?) ?? const []).map((e) => '$e').toSet()
        : <String>{if (widget.values[f.id] != null) '${widget.values[f.id]}'};
    Widget chip(({String value, String label, double weight, String? row}) o) {
      return ChoiceChip(
        key: ValueKey('${widget.keyPrefix}-${f.id}-${o.value}'),
        label: Text(o.label),
        selected: selected.contains(o.value),
        selectedColor: scheme.primaryContainer,
        onSelected: (on) {
          if (f.isMulti) {
            final next = {...selected};
            on ? next.add(o.value) : next.remove(o.value);
            widget.onValueChanged(f, next.toList());
          } else {
            widget.onValueChanged(f, o.value);
          }
        },
      );
    }

    Widget options;
    if (f.options.every((o) => o.row == null)) {
      options = Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [for (final o in f.options) chip(o)],
      );
    } else {
      final rows =
          <List<({String value, String label, double weight, String? row})>>[];
      for (final o in f.options) {
        if (o.row != null && rows.isNotEmpty && rows.last.first.row == o.row) {
          rows.last.add(o);
        } else {
          rows.add([o]);
        }
      }
      options = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  for (var i = 0; i < row.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(
                      flex: (row[i].weight * 100).round().clamp(1, 100000),
                      child: SizedBox(
                        width: double.infinity,
                        child: chip(row[i]),
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            f.title,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          options,
        ],
      ),
    );
  }

  Widget _field(ExtensionPanelField f) {
    if (f.isButton) return _button(f);
    if (f.isLabel) return _label(f);
    if (f.isDropdown) return _dropdown(f);
    if (f.isSwitch) {
      return SwitchListTile(
        key: ValueKey('${widget.keyPrefix}-field-${f.id}'),
        contentPadding: EdgeInsets.zero,
        title: Text(f.title),
        value: widget.values[f.id] == true,
        onChanged: (v) => widget.onValueChanged(f, v),
      );
    }
    if (f.isSelect) return _select(f);
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 4),
      child: TextField(
        key: ValueKey('${widget.keyPrefix}-field-${f.id}'),
        controller: _controllerFor(f),
        obscureText: f.type == 'password',
        decoration: InputDecoration(
          labelText: f.title,
          hintText: f.placeholder,
        ),
        onChanged: (v) => widget.onValueChanged(f, v),
        onSubmitted: (_) =>
            widget.onValueChanged(f, _controllers[f.id]?.text.trim() ?? ''),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in ExtensionPanelField.rows(widget.fields))
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < row.length; i++) ...[
                  if (i > 0) const SizedBox(width: 12),
                  Expanded(flex: row[i].flex, child: _field(row[i])),
                ],
              ],
            ),
          ),
      ],
    );
  }
}
