import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_spinner.dart';
import '../../widgets/moli_snackbar.dart';
import 'extension_models.dart';
import 'extension_open_url.dart';
import 'extension_store.dart';

/// 筛选抽屉分类标签（id + 显示路径 + 声明的 row/weight）。
typedef ExtensionFilterCategory = ({
  String id,
  String label,
  double? weight,
  String? row,
});

/// 分类/筛选选项标签的分行声明：row 同行标识、weight 宽度权重。
typedef ExtensionTagLayout = ({String? row, double? weight});

double? _validTagWeight(double? weight) =>
    weight != null && weight > 0 ? weight : null;

bool _isFractionalTagWeight(double? weight) =>
    weight != null && weight > 0 && weight < 1;

/// 标签 flex：没写 weight 按 1 等分，写了按 weight 比例分宽
/// （0.25 四分之一宽、2:1 两倍宽）。
int extensionTagFlex(double? weight) =>
    ((_validTagWeight(weight) ?? 1) * 100).round().clamp(1, 100000);

/// 分类/筛选选项统一分行（batch235）：
/// - 没写 row/weight：默认两个一行等宽，落单占满一行；
/// - 写了 row：同 row 一行按 weight 分宽（weight 缺省 1，
///   weight>=1 是相对比例不换行，如同 row 三个 weight:1
///   一行三等分，不再一个一行）；
/// - 分数 weight（0<weight<1，如 0.25/0.5）：按容量换行
///   （0.25 四个一行、0.5 两个一行），写没写 row 都一样；
/// - 只写 weight>=1 没写 row：独占一行（声明整行宽）。
/// 返回每行在 [items] 中的下标组。
List<List<int>> extensionTagRowIndexes(List<ExtensionTagLayout> items) {
  bool fractionalCapacityAllows(List<int> row, ExtensionTagLayout item) {
    final weights = [
      for (final i in row) _validTagWeight(items[i].weight),
      _validTagWeight(item.weight),
    ];
    if (!weights.every(_isFractionalTagWeight)) return true;
    return weights.fold<double>(0, (sum, w) => sum + w!) <= 1.001;
  }

  bool canJoin(List<int> row, ExtensionTagLayout item) {
    final first = items[row.first];
    if (item.row != null || first.row != null) {
      return item.row != null &&
          item.row == first.row &&
          fractionalCapacityAllows(row, item);
    }
    final weight = _validTagWeight(item.weight);
    if (weight == null) {
      // 默认两个一行：只与单个同样没写 row/weight 的相邻标签并排，
      // 第三个起新行，组末落单行内只有一个、渲染时占满整行。
      return row.length == 1 && _validTagWeight(first.weight) == null;
    }
    if (_isFractionalTagWeight(weight)) {
      return row.every(
            (i) => _isFractionalTagWeight(_validTagWeight(items[i].weight)),
          ) &&
          fractionalCapacityAllows(row, item);
    }
    return false;
  }

  final rows = <List<int>>[];
  for (var i = 0; i < items.length; i++) {
    final last = rows.isEmpty ? null : rows.last;
    if (last != null && canJoin(last, items[i])) {
      last.add(i);
    } else {
      rows.add([i]);
    }
  }
  return rows;
}

/// 分数权重行未占满时的占位 flex：落单保持声明列宽不撑满
/// （0.25 末行剩 1 个仍四分之一宽）。默认两个一行与相对
/// 权重行不占位，落单/同行标签按 flex 占满整行。
List<int> extensionTagPlaceholderFlexes(List<ExtensionTagLayout> row) {
  final weights = [for (final e in row) _validTagWeight(e.weight)];
  if (weights.isEmpty || !weights.every(_isFractionalTagWeight)) {
    return const [];
  }
  final used = weights.fold<double>(0, (sum, w) => sum + w!);
  final rest = 1 - used;
  if (rest <= 0.001) return const [];
  // 均匀权重按缺的格数逐格占位（0.25 剩 1 个补 3 格），
  // 格间间距与满行一致，落单列宽才与上一行严格对齐；
  // 混合权重补一格剩余宽度。
  final w = weights.first!;
  if (weights.every((e) => e == w)) {
    final missing = (1.001 / w).floor() - weights.length;
    if (missing > 0) {
      return List.filled(missing, extensionTagFlex(w));
    }
  }
  return [(rest * 100).round().clamp(1, 100000)];
}

/// 标签行估高（抽屉贴合高度用）：按 flex 估每格宽、名字
/// 换行行数估高，长名换行后抽屉不只开一小截。真实高度由
/// Text 换行自适应，这里只作上限估算。
double extensionTagRowHeight(
  List<String> labels,
  List<ExtensionTagLayout> row, {
  required double minHeight,
  required double fontSize,
}) {
  final flexes = [
    for (final e in row) extensionTagFlex(e.weight),
    ...extensionTagPlaceholderFlexes(row),
  ];
  final totalFlex = flexes.fold<int>(0, (sum, f) => sum + f);
  var height = minHeight;
  for (var i = 0; i < labels.length; i++) {
    // 抽屉内宽约 364（412 屏宽减两侧 24），格间 8。
    final chipWidth = (364 - 8 * (flexes.length - 1)) * flexes[i] / totalFlex;
    final charsPerLine = math.max(2, (chipWidth - 16) / fontSize);
    final lines = (labels[i].length / charsPerLine).ceil();
    height = math.max(height, lines * fontSize * 1.35 + 18);
  }
  return height;
}

/// 声明式筛选抽屉：select 单选 / multi 多选（chips）、switch、text。
/// 选项变更即 emit filter.change + getFilters 刷新动态选项（联动），
/// 确定后把分类与 filters 对象交回调用方传
/// explore(categoryId, filters, page)。传入 [categories] 时分类选择
/// 与筛选字段同面板（点分类胶囊直接开此面板，无单独筛选按钮）；
/// 面板内换分类经 [onCategoryChanged] 解析该分类字段/已选值，
/// 取消不改页面当前分类。
class ExtensionFilterSheet extends StatefulWidget {
  const ExtensionFilterSheet({
    super.key,
    required this.store,
    required this.extension,
    required this.categoryId,
    required this.fields,
    required this.values,
    this.categories = const [],
    this.onCategoryChanged,
  });
  final ExtensionStore store;
  final InstalledExtension extension;
  final String categoryId;
  final List<ExtensionPanelField> fields;
  final Map<String, dynamic> values;

  /// 同面板可选分类（id + 显示路径 + row/weight）；为空或只有一个时
  /// 只显筛选字段。单分类没有可切换对象，再渲染一行分类胶囊
  /// （如番茄顶层「发现」）只会与频道/分类筛选重复占位。
  final List<ExtensionFilterCategory> categories;

  /// 面板内换分类：返回该分类筛选字段与已选值。
  final Future<
    ({List<ExtensionPanelField> fields, Map<String, dynamic> values})
  >
  Function(String categoryId)?
  onCategoryChanged;

  @override
  State<ExtensionFilterSheet> createState() => _ExtensionFilterSheetState();
}

class _ExtensionFilterSheetState extends State<ExtensionFilterSheet> {
  late String _categoryId = widget.categoryId;
  late List<ExtensionPanelField> _fields = widget.fields;
  late Map<String, dynamic> _values = ExtensionPanelField.reconcile(
    widget.fields,
    widget.values,
  );
  bool _linking = false;
  bool _switchingCategory = false;

  bool get _busy => _linking || _switchingCategory;

  /// 只有多个分类时才需要面板内切换；单个分类不占一行。
  bool get _showCategories => widget.categories.length > 1;

  /// 面板内换分类：解析新分类字段/值原位替换，失败保留原分类不静默。
  Future<void> _selectCategory(String categoryId) async {
    if (categoryId == _categoryId || _busy) return;
    final resolve = widget.onCategoryChanged;
    if (resolve == null) {
      setState(() => _categoryId = categoryId);
      return;
    }
    setState(() => _switchingCategory = true);
    try {
      final result = await resolve(categoryId);
      if (!mounted) return;
      setState(() {
        _categoryId = categoryId;
        _fields = result.fields;
        _values = result.fields.isEmpty
            ? result.values
            : ExtensionPanelField.reconcile(result.fields, result.values);
      });
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '分类筛选加载失败：$e');
    } finally {
      if (mounted) setState(() => _switchingCategory = false);
    }
  }

  /// 分类行模型只算一次：分组标题行 + 子分类标签行（与分类
  /// 抽屉同一分行规则，见 extensionTagRowIndexes）。旧实现
  /// Wrap 一次构建全部子分类（光遇 781 个 ChoiceChip），抽屉
  /// 转场首帧掉帧；现 sliver 懒构建只建可见行。
  late final List<
    ({
      String? title,
      List<ExtensionFilterCategory> chips,
      List<int> placeholderFlexes,
    })
  >
  _categoryRows = _buildCategoryRows();

  List<
    ({
      String? title,
      List<ExtensionFilterCategory> chips,
      List<int> placeholderFlexes,
    })
  >
  _buildCategoryRows() {
    final rows =
        <
          ({
            String? title,
            List<ExtensionFilterCategory> chips,
            List<int> placeholderFlexes,
          })
        >[];
    String? groupOf(String label) {
      final parts = label.split(' · ');
      return parts.length < 2
          ? null
          : parts.sublist(0, parts.length - 1).join(' · ');
    }

    var i = 0;
    final cats = widget.categories;
    while (i < cats.length) {
      final group = groupOf(cats[i].label);
      if (group != null) {
        rows.add((title: group, chips: const [], placeholderFlexes: const []));
      }
      // 同组内统一分行：没写 row/weight 默认两个一行、落单
      // 占满；同 row 按 weight 分宽；分数 weight 按容量换行。
      var end = i;
      while (end < cats.length && groupOf(cats[end].label) == group) {
        end++;
      }
      final groupCats = cats.sublist(i, end);
      for (final indexes in extensionTagRowIndexes([
        for (final c in groupCats) (row: c.row, weight: c.weight),
      ])) {
        final chips = [for (final j in indexes) groupCats[j]];
        rows.add((
          title: null,
          chips: chips,
          placeholderFlexes: extensionTagPlaceholderFlexes([
            for (final c in chips) (row: c.row, weight: c.weight),
          ]),
        ));
      }
      i = end;
    }
    return rows;
  }

  Widget _categoryChip(ExtensionFilterCategory c) {
    final scheme = Theme.of(context).colorScheme;
    final selected = c.id == _categoryId;
    return Material(
      color: selected
          ? scheme.primaryContainer
          : scheme.surfaceContainerHighest.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: ValueKey('extension-filter-category-${c.id}'),
        borderRadius: BorderRadius.circular(10),
        onTap: _busy ? null : () => _selectCategory(c.id),
        child: Container(
          // 长名完整换行、自适应高度，不截断省略。
          constraints: const BoxConstraints(minHeight: 40),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
          child: Text(
            c.label.split(' · ').last,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? scheme.primary : null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _categoryRow(
    ({
      String? title,
      List<ExtensionFilterCategory> chips,
      List<int> placeholderFlexes,
    })
    row,
  ) {
    if (row.title != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 10, 24, 8),
        child: Text(
          row.title!,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
      // 同行标签等高：长名换行撑高整行，邻格同步高度。
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var j = 0; j < row.chips.length; j++) ...[
              if (j > 0) const SizedBox(width: 8),
              Expanded(
                flex: extensionTagFlex(row.chips[j].weight),
                child: _categoryChip(row.chips[j]),
              ),
            ],
            // 分数权重落单占位保持声明列宽；默认落单无占位、
            // 独自占满整行。
            for (final flex in row.placeholderFlexes) ...[
              const SizedBox(width: 8),
              Expanded(flex: flex, child: const SizedBox.shrink()),
            ],
          ],
        ),
      ),
    );
  }

  Map<String, dynamic> _collect() => Map<String, dynamic>.of(_values);

  /// 变更联动：JS 可换选项表/合并值，失败不静默、保留当前选择。
  Future<void> _changed(String fieldId) async {
    if (_linking) return;
    setState(() => _linking = true);
    try {
      final result = await widget.store.filterChanged(
        widget.extension,
        _categoryId,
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
        categoryId: _categoryId,
      );
      if (!mounted) return;
      if (result is Map) {
        final copied = await applyExtensionCopyAction(result);
        if (!mounted) return;
        final openUrl = extensionOpenUrlRequestOf(result);
        if (openUrl != null) {
          await openExtensionUrl(
            context,
            openUrl,
            baseUrl: extensionBaseUrlOf(widget.extension.config),
            cookieProvider: (uri) => widget.store
                .runtimeFor(widget.extension)
                .cookieHeaderForUrl(uri.toString()),
          );
          if (!mounted) return;
        } else if (result['message'] != null) {
          showMoliSnackBar(context, '${result['message']}');
        } else if (copied != null) {
          showMoliSnackBar(context, '已复制');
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

  /// 滚动区内容估高（只用于小内容时抽屉贴合高度的上限；
  /// 真正封顶按抽屉实际可用高在 build 里算，见下）。
  double _estimatedBodyHeight() {
    final categoryHeight = !_showCategories
        ? 0.0
        : _categoryRows.fold<double>(
            0,
            (sum, r) =>
                sum +
                (r.title != null
                    ? 38
                    : extensionTagRowHeight(
                            [
                              for (final c in r.chips)
                                c.label.split(' · ').last,
                            ],
                            [
                              for (final c in r.chips)
                                (row: c.row, weight: c.weight),
                            ],
                            minHeight: 40,
                            fontSize: 13.5,
                          ) +
                          8),
          );
    // select 多选项按统一分行估高（番茄分类 54 项四列 14 行），
    // 长名换行一并估进去，否则抽屉只开一小截、分类全挤在
    // 滚动区里看不见。
    double fieldHeight(ExtensionPanelField f) {
      if (!f.isSelect) return 76;
      final layouts = [
        for (final o in f.options)
          (row: o.row, weight: o.hasWeight ? o.weight : null),
      ];
      var height = 44.0;
      for (final indexes in extensionTagRowIndexes(layouts)) {
        height +=
            extensionTagRowHeight(
              [for (final i in indexes) f.options[i].label],
              [for (final i in indexes) layouts[i]],
              minHeight: 36,
              fontSize: 14,
            ) +
            8;
      }
      return height;
    }

    final fieldsHeight = _fields.isEmpty
        ? 32.0
        : ExtensionPanelField.rows(_fields).fold<double>(
                0,
                (sum, row) =>
                    sum +
                    row
                        .map(fieldHeight)
                        .fold<double>(0, (a, b) => a > b ? a : b),
              ) +
              24;
    return categoryHeight + (_showCategories ? 12 : 0) + fieldsHeight;
  }

  @override
  Widget build(BuildContext context) {
    // 底部按钮被挡根因（batch110）：旧实现 SafeArea 默认
    // top:true，把状态栏高度又算进卡片内部；滚动区按屏高
    // 85% 固定估高，没扣抽屉手柄/安全区/卡片边距，内容
    // 总高超过卡片可用高，Column 溢出把重置/确定挤出
    // 卡片下半截。现按抽屉实际给的可用高封顶：标题与
    // 底部按钮先占位，滚动区 Flexible 只占剩余空间；
    // 小内容时按估高贴合，不撑满。SafeArea 只留底部
    // 手势条（卡片已在状态栏下方，顶部不再重复算）。
    return LayoutBuilder(
      builder: (context, constraints) {
        final media = MediaQuery.of(context);
        final safeBottom = media.padding.bottom;
        // 标题约 56 + 底部按钮区 80（14+50+16）+ 安全区。
        final estimatedTotal = 56 + _estimatedBodyHeight() + 80 + safeBottom;
        final cap = math.min(media.size.height * 0.85, estimatedTotal);
        final maxContent = constraints.maxHeight.isFinite
            ? math.min(constraints.maxHeight, cap)
            : cap;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxContent),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SheetHeading(title: _showCategories ? '分类' : '筛选'),
                // 懒构建滚动区：分类行 sliver 只建可见行，内容多
                // 打开不掉帧；只占标题与底部按钮之间的剩余高。
                Flexible(
                  child: CustomScrollView(
                    scrollCacheExtent: const ScrollCacheExtent.pixels(240),
                    slivers: [
                      if (_showCategories)
                        SliverList.builder(
                          itemCount: _categoryRows.length,
                          itemBuilder: (context, i) =>
                              _categoryRow(_categoryRows[i]),
                        ),
                      SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_showCategories) const SizedBox(height: 12),
                            if (_switchingCategory)
                              const Padding(
                                padding: EdgeInsets.fromLTRB(24, 8, 24, 8),
                                child: Center(
                                  child: SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: MoliSpinner(
                                      size: 20,
                                      strokeWidth: 2,
                                    ),
                                  ),
                                ),
                              )
                            else if (_fields.isEmpty)
                              const Padding(
                                padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
                                child: Text('该分类未声明筛选'),
                              )
                            else
                              _rowsLayout(),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 14, 24, 16),
                  child: Row(
                    children: [
                      OutlinedButton(
                        key: const ValueKey('extension-filter-reset'),
                        onPressed: _busy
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
                          onPressed: _busy
                              ? null
                              : () => Navigator.of(context).pop((
                                  categoryId: _categoryId,
                                  values: _collect(),
                                  fields: _fields,
                                )),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 50),
                          ),
                          child: _busy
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
      },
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
          // 长名完整换行、自适应高度，不截断省略。
          constraints: const BoxConstraints(minHeight: 56),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: _blockDecoration(),
          child: Text(
            f.title,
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
      constraints: const BoxConstraints(minHeight: 56),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: _blockDecoration(),
      child: Text(
        f.title,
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
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: _blockDecoration(),
          child: Row(
            children: [
              Flexible(
                child: Text(
                  f.title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color:
                        extensionPanelColor(f.raw['labelColor']) ??
                        const Color(0xFFE5484D),
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  label,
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
    Widget chip(
      ({String value, String label, double weight, String? row, bool hasWeight})
      o,
    ) {
      final isSelected = selected.contains(o.value);
      // 自绘芯片铺满所在格（ChoiceChip 窄格会挤掉标签）：
      // 默认两列等宽/落单占满/声明权重分宽都看得见，选中靠底色区分。
      return Material(
        color: isSelected
            ? scheme.primaryContainer
            : scheme.surfaceContainerLowest,
        // 圆角 18：单行高 36 时与胶囊同形，长名换行撑高后
        // 不变成大椭圆。
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: isSelected ? scheme.primaryContainer : scheme.outlineVariant,
          ),
        ),
        child: InkWell(
          key: ValueKey('${widget.keyPrefix}-${f.id}-${o.value}'),
          borderRadius: BorderRadius.circular(18),
          onTap: () {
            if (f.isMulti) {
              final next = {...selected};
              isSelected ? next.remove(o.value) : next.add(o.value);
              widget.onValueChanged(f, next.toList());
            } else {
              widget.onValueChanged(f, o.value);
            }
          },
          child: Container(
            // 长名完整换行、自适应高度，不截断省略。
            constraints: const BoxConstraints(minHeight: 36),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Text(o.label, textAlign: TextAlign.center),
          ),
        ),
      );
    }

    // 选项统一分行（见 extensionTagRowIndexes）：没写
    // row/weight 默认两个一行等宽、落单占满；同 row 按
    // weight 分宽（weight>=1 相对比例不换行，旧版把
    // weight:1 当容量 1、同 row 也一个一行）；分数 weight
    // 按容量换行（0.25 四个一行，番茄分类 54 个同 row
    // 不挤成一排竖线）。
    final layouts = [
      for (final o in f.options)
        (row: o.row, weight: o.hasWeight ? o.weight : null),
    ];
    final options = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final indexes in extensionTagRowIndexes(layouts))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            // 同行标签等高：长名换行撑高整行，邻格同步高度。
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < indexes.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(
                      flex: extensionTagFlex(layouts[indexes[i]].weight),
                      child: chip(f.options[indexes[i]]),
                    ),
                  ],
                  // 分数权重落单占位保持声明列宽；默认落单
                  // 无占位、独自占满整行。
                  for (final flex in extensionTagPlaceholderFlexes([
                    for (final i in indexes) layouts[i],
                  ])) ...[
                    const SizedBox(width: 8),
                    Expanded(flex: flex, child: const SizedBox.shrink()),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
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
        minLines: f.type == 'textarea' ? 3 : 1,
        maxLines: f.type == 'textarea' ? null : 1,
        scrollPhysics: f.type == 'textarea'
            ? const NeverScrollableScrollPhysics()
            : null,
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
