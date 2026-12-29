import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import 'library_controller.dart';

/// Compact search button used at the shelf's top-right corner.
class ShelfRoundAction extends StatelessWidget {
  const ShelfRoundAction({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: Material(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.76),
          shape: CircleBorder(
            side: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.56),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              width: 42,
              height: 42,
              child: Icon(icon, size: 21, color: scheme.onSurface),
            ),
          ),
        ),
      ),
    );
  }
}

/// Filter controls for the shelf. 排序已移入书架布局页，这里只留筛选。
class ShelfControls extends StatelessWidget {
  const ShelfControls({super.key, required this.controller});

  final LibraryController controller;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 38,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final filter in ShelfFilter.values) ...[
            _ShelfPill(
              label:
                  '${switch (filter) {
                    ShelfFilter.all => '全部',
                    ShelfFilter.reading => '在读',
                    ShelfFilter.unread => '未读',
                    ShelfFilter.finished => '已读完',
                  }} ${controller.countFor(filter)}',
              selected: controller.filter == filter,
              onTap: () => controller.setFilter(filter),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }
}

class _ShelfPill extends StatelessWidget {
  const _ShelfPill({required this.label, required this.selected, this.onTap});

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = selected ? scheme.onPrimary : scheme.onSurfaceVariant;
    return Material(
      color: selected
          ? scheme.primary
          : scheme.surfaceContainerHighest.withValues(alpha: 0.58),
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          child: Center(
            child: Text(
              label,
              style: MoliType.sans(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: foreground,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _ShelfTool { manage, layout }

Future<void> showShelfToolsSheet({
  required BuildContext context,
  required LibraryController controller,
  required ValueChanged<BookShelfItem> onDetail,
}) async {
  final tool = await showMoliSheet<_ShelfTool>(
    context: context,
    builder: (sheetContext) => MoliMenuSheet(
      title: '书架工具',
      items: [
        MoliMenuItem(
          icon: Icons.bookmarks_outlined,
          label: '书架管理',
          onTap: () => Navigator.pop(sheetContext, _ShelfTool.manage),
        ),
        MoliMenuItem(
          icon: Icons.grid_view_rounded,
          label: '书架布局',
          onTap: () => Navigator.pop(sheetContext, _ShelfTool.layout),
        ),
      ],
    ),
  );
  if (tool == null || !context.mounted) return;
  switch (tool) {
    case _ShelfTool.manage:
      await Navigator.of(context).push(
        MoliPageRoute<void>(
          builder: (_) =>
              ShelfManagePage(controller: controller, onDetail: onDetail),
        ),
      );
      break;
    case _ShelfTool.layout:
      await showMoliSheet<void>(
        context: context,
        builder: (_) => _ShelfLayoutSheet(controller: controller),
      );
      break;
  }
}

/// 书架管理新页面：全选/单选/多选，批量删除与清理缓存，置顶保留。
/// 点行选中/取消，长按进详情。
class ShelfManagePage extends StatefulWidget {
  const ShelfManagePage({
    super.key,
    required this.controller,
    required this.onDetail,
  });

  final LibraryController controller;
  final ValueChanged<BookShelfItem> onDetail;

  @override
  State<ShelfManagePage> createState() => _ShelfManagePageState();
}

class _ShelfManagePageState extends State<ShelfManagePage> {
  final Set<String> _selected = {};
  bool _busy = false;

  LibraryController get controller => widget.controller;

  void _toggle(String id) {
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  void _toggleAll() {
    setState(() {
      if (_selected.length == controller.allItems.length) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(controller.allItems.map((e) => e.book.id));
      }
    });
  }

  List<BookShelfItem> get _selectedItems => [
    for (final item in controller.allItems)
      if (_selected.contains(item.book.id)) item,
  ];

  Future<void> _deleteSelected() async {
    final items = _selectedItems;
    if (items.isEmpty || _busy) return;
    final confirmed = await showMoliConfirmDialog(
      context,
      title: '删除所选书籍',
      content: '删除所选 ${items.length} 本书？整本删除，含正文缓存、阅读进度、书签与划线，不可恢复。',
      confirmLabel: '删除',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    await controller.deleteBooks([for (final e in items) e.book.id]);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _selected.clear();
    });
    showMoliSnackBar(context, '已删除 ${items.length} 本书');
  }

  Future<void> _clearCacheSelected() async {
    final items = _selectedItems;
    if (items.isEmpty || _busy) return;
    final extCount = items.where((e) => e.book.format == 'extension').length;
    if (extCount == 0) {
      showMoliSnackBar(context, '本地书没有正文缓存，无需清理');
      return;
    }
    final confirmed = await showMoliConfirmDialog(
      context,
      title: '清理缓存',
      content:
          '清理所选 $extCount 本扩展书的正文缓存？书籍、目录、阅读进度、书签与划线保留，下次打开重新拉取。'
          '${items.length > extCount ? '本地书没有正文缓存，不受影响。' : ''}',
      confirmLabel: '清理',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    final cleared = await controller.clearBookCache([
      for (final e in items) e.book.id,
    ]);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _selected.clear();
    });
    showMoliSnackBar(context, '已清理 $extCount 本书的正文缓存（$cleared 章）');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final items = controller.allItems;
        _selected.removeWhere((id) => !items.any((e) => e.book.id == id));
        final allSelected =
            items.isNotEmpty && _selected.length == items.length;
        return MoliFloatingScaffold(
          title: '书架管理',
          trailing: [
            MoliFloatingButton(
              icon: allSelected
                  ? Icons.deselect_rounded
                  : Icons.select_all_rounded,
              tooltip: allSelected ? '取消全选' : '全选',
              onPressed: items.isEmpty ? null : _toggleAll,
            ),
          ],
          bottomBar: _ManageBottomBar(
            selectedCount: _selected.length,
            totalCount: items.length,
            allSelected: allSelected,
            busy: _busy,
            onToggleAll: items.isEmpty ? null : _toggleAll,
            onClearCache: _selected.isEmpty ? null : _clearCacheSelected,
            onDelete: _selected.isEmpty ? null : _deleteSelected,
          ),
          body: items.isEmpty
              ? Center(
                  child: Text(
                    '书架上还没有书',
                    style: MoliType.serif(
                      fontSize: 17,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                )
              : ListView.separated(
                  padding: EdgeInsets.fromLTRB(
                    18,
                    MoliFloatingScaffold.topPadding(context) + 6,
                    18,
                    MoliFloatingScaffold.bottomPadding(context, hasBar: true),
                  ),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final item = items[index];
                    final selected = _selected.contains(item.book.id);
                    final pinned = controller.isPinned(item.book.id);
                    final status = item.isFinished
                        ? '已读完'
                        : item.progress == null
                        ? '未读'
                        : '已读 ${(item.fraction * 100).round()}%';
                    final source = item.book.format == 'extension'
                        ? '扩展书'
                        : '本地书';
                    return Material(
                      color: selected
                          ? scheme.primaryContainer.withValues(alpha: 0.55)
                          : scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(18),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: ValueKey('shelf-manage-${item.book.id}'),
                        onTap: () => _toggle(item.book.id),
                        onLongPress: () => widget.onDetail(item),
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Row(
                            children: [
                              _SelectCircle(selected: selected),
                              const SizedBox(width: 12),
                              SizedBox(
                                width: 40,
                                height: 58,
                                child: BookCover(
                                  title: item.book.title,
                                  author: item.book.author,
                                  seed: item.book.id,
                                  imageBytes: controller.coverFor(item),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.book.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: MoliType.serif(
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w600,
                                        color: scheme.onSurface,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      '${item.book.author} · $source · $status',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: MoliType.sans(
                                        fontSize: 12,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: pinned ? '取消置顶' : '置顶',
                                onPressed: () =>
                                    controller.togglePin(item.book.id),
                                icon: Icon(
                                  pinned
                                      ? Icons.push_pin_rounded
                                      : Icons.push_pin_outlined,
                                  size: 20,
                                  color: pinned
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        );
      },
    );
  }
}

class _SelectCircle extends StatelessWidget {
  const _SelectCircle({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? scheme.primary : Colors.transparent,
        border: Border.all(
          color: selected ? scheme.primary : scheme.outline,
          width: 1.6,
        ),
      ),
      child: selected
          ? Icon(Icons.check_rounded, size: 15, color: scheme.onPrimary)
          : null,
    );
  }
}

class _ManageBottomBar extends StatelessWidget {
  const _ManageBottomBar({
    required this.selectedCount,
    required this.totalCount,
    required this.allSelected,
    required this.busy,
    required this.onToggleAll,
    required this.onClearCache,
    required this.onDelete,
  });

  final int selectedCount;
  final int totalCount;
  final bool allSelected;
  final bool busy;
  final VoidCallback? onToggleAll;
  final VoidCallback? onClearCache;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget action({
      required IconData icon,
      required String label,
      required VoidCallback? onTap,
      bool primary = false,
    }) {
      final enabled = onTap != null && !busy;
      final fg = primary
          ? scheme.onPrimary
          : enabled
          ? scheme.onSurface
          : scheme.onSurfaceVariant.withValues(alpha: 0.45);
      return Expanded(
        child: Material(
          color: primary
              ? scheme.primary.withValues(alpha: enabled ? 1 : 0.4)
              : scheme.surfaceContainerHighest.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(999),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onTap : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 17, color: fg),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: MoliType.sans(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: fg,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            selectedCount == 0
                ? '共 $totalCount 本，点按选择'
                : '已选 $selectedCount / $totalCount 本',
            style: MoliType.sans(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 9),
          Row(
            children: [
              action(
                icon: allSelected
                    ? Icons.deselect_rounded
                    : Icons.select_all_rounded,
                label: allSelected ? '取消全选' : '全选',
                onTap: onToggleAll,
              ),
              const SizedBox(width: 9),
              action(
                icon: Icons.cleaning_services_rounded,
                label: '清理缓存',
                onTap: onClearCache,
              ),
              const SizedBox(width: 9),
              action(
                icon: Icons.delete_outline_rounded,
                label: '删除',
                onTap: onDelete,
                primary: true,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SheetFrame extends StatelessWidget {
  const _SheetFrame({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 10),
            child: Text(
              title,
              style: MoliType.serif(
                fontSize: 23,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 8),
              child: child,
            ),
          ),
        ],
      ),
    );
  }
}

/// 书架布局页：排列方式（五档）+ 排序方式（默认最近阅读）+
/// 书名/作者显示开关。选择即时生效，不关抽屉。
class _ShelfLayoutSheet extends StatelessWidget {
  const _ShelfLayoutSheet({required this.controller});

  final LibraryController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget sectionTitle(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 9),
      child: Text(
        text,
        style: MoliType.sans(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );

    // 色块等宽等高：排列方式三列一排（第二排同宽左对齐），
    // 排序方式两列一排，高度统一，图标与文字居中。
    Widget chip({
      required String label,
      IconData? icon,
      ShelfLayout? layoutGlyph,
      required bool selected,
      required VoidCallback onTap,
      required double width,
      bool tile = false,
      Key? key,
    }) {
      final glyphColor = selected
          ? scheme.onPrimaryContainer
          : scheme.onSurfaceVariant;
      final labelStyle = MoliType.sans(
        fontSize: 13.5,
        fontWeight: FontWeight.w700,
        color: selected ? scheme.onPrimaryContainer : scheme.onSurface,
      );
      return Semantics(
        button: true,
        selected: selected,
        label: label,
        child: Material(
          key: key,
          color: selected
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Container(
              width: width,
              height: tile ? 68 : 46,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: selected
                      ? scheme.primary.withValues(alpha: 0.55)
                      : Colors.transparent,
                  width: 1.2,
                ),
              ),
              child: tile
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _LayoutGlyph(
                          layout: layoutGlyph!,
                          color: glyphColor,
                          size: 24,
                        ),
                        const SizedBox(height: 7),
                        Text(label, style: labelStyle, maxLines: 1),
                      ],
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(icon, size: 17, color: glyphColor),
                        const SizedBox(width: 6),
                        Text(label, style: labelStyle, maxLines: 1),
                      ],
                    ),
            ),
          ),
        ),
      );
    }

    Widget switchRow({
      required String label,
      required bool value,
      required ValueChanged<bool> onChanged,
    }) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: MoliType.sans(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ),
            Switch(value: value, onChanged: onChanged),
          ],
        ),
      );
    }

    return _SheetFrame(
      title: '书架布局',
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => LayoutBuilder(
          builder: (context, constraints) {
            const gap = 9.0;
            final tileWidth = (constraints.maxWidth - gap * 2) / 3;
            final sortWidth = (constraints.maxWidth - gap) / 2;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                sectionTitle('排列方式'),
                Wrap(
                  spacing: 9,
                  runSpacing: 9,
                  children: [
                    chip(
                      label: '二列网格',
                      layoutGlyph: ShelfLayout.large,
                      width: tileWidth,
                      tile: true,
                      key: const ValueKey('shelf-layout-large'),
                      selected: controller.layout == ShelfLayout.large,
                      onTap: () => controller.setLayout(ShelfLayout.large),
                    ),
                    chip(
                      label: '三列网格',
                      layoutGlyph: ShelfLayout.grid,
                      width: tileWidth,
                      tile: true,
                      key: const ValueKey('shelf-layout-grid'),
                      selected: controller.layout == ShelfLayout.grid,
                      onTap: () => controller.setLayout(ShelfLayout.grid),
                    ),
                    chip(
                      label: '四列网格',
                      layoutGlyph: ShelfLayout.compact,
                      width: tileWidth,
                      tile: true,
                      key: const ValueKey('shelf-layout-compact'),
                      selected: controller.layout == ShelfLayout.compact,
                      onTap: () => controller.setLayout(ShelfLayout.compact),
                    ),
                    chip(
                      label: '宽松列表',
                      layoutGlyph: ShelfLayout.list,
                      width: tileWidth,
                      tile: true,
                      key: const ValueKey('shelf-layout-list'),
                      selected: controller.layout == ShelfLayout.list,
                      onTap: () => controller.setLayout(ShelfLayout.list),
                    ),
                    chip(
                      label: '紧凑列表',
                      layoutGlyph: ShelfLayout.compactList,
                      width: tileWidth,
                      tile: true,
                      key: const ValueKey('shelf-layout-compactList'),
                      selected: controller.layout == ShelfLayout.compactList,
                      onTap: () =>
                          controller.setLayout(ShelfLayout.compactList),
                    ),
                  ],
                ),
                sectionTitle('排序方式'),
                Wrap(
                  spacing: 9,
                  runSpacing: 9,
                  children: [
                    for (final sort in ShelfSort.values)
                      chip(
                        key: ValueKey('shelf-sort-${sort.name}'),
                        label: sort.label,
                        icon: switch (sort) {
                          ShelfSort.recent => Icons.history_rounded,
                          ShelfSort.title => Icons.sort_by_alpha_rounded,
                          ShelfSort.imported => Icons.download_done_rounded,
                          ShelfSort.progress => Icons.trending_up_rounded,
                        },
                        width: sortWidth,
                        selected: controller.sort == sort,
                        onTap: () => controller.setSort(sort),
                      ),
                  ],
                ),
                sectionTitle('显示'),
                Container(
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.45,
                    ),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    children: [
                      switchRow(
                        label: '显示书名',
                        value: controller.showTitle,
                        onChanged: controller.setShowTitle,
                      ),
                      Divider(
                        height: 1,
                        indent: 14,
                        endIndent: 14,
                        color: scheme.outlineVariant.withValues(alpha: 0.5),
                      ),
                      switchRow(
                        label: '显示作者',
                        value: controller.showAuthor,
                        onChanged: controller.setShowAuthor,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 排列方式自绘图标：格子列数与实际布局一致
/// （二列网格 / 三列网格 / 四列网格），
/// 宽松列表 3 行大行高 / 紧凑列表 4 行小行高。
class _LayoutGlyph extends StatelessWidget {
  const _LayoutGlyph({
    required this.layout,
    required this.color,
    this.size = 18,
  });

  final ShelfLayout layout;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _LayoutGlyphPainter(layout, color)),
    );
  }
}

class _LayoutGlyphPainter extends CustomPainter {
  const _LayoutGlyphPainter(this.layout, this.color);

  final ShelfLayout layout;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    void cell(double x, double y, double w, double h) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, w, h),
          Radius.circular(w > 4 ? 1.6 : 1),
        ),
        paint,
      );
    }

    void grid(int cols) {
      const gap = 2.0;
      final w = (size.width - gap * (cols - 1)) / cols;
      final rows = cols;
      final h = (size.height - gap * (rows - 1)) / rows;
      for (var r = 0; r < rows; r++) {
        for (var c = 0; c < cols; c++) {
          cell(c * (w + gap), r * (h + gap), w, h);
        }
      }
    }

    void list(int rows, double coverW) {
      const gap = 2.0;
      final h = (size.height - gap * (rows - 1)) / rows;
      for (var r = 0; r < rows; r++) {
        final y = r * (h + gap);
        cell(0, y, coverW, h);
        // 右侧两行文字线（紧凑档一行即可辨认行数）
        final lineH = rows == 3 ? 1.8 : 1.5;
        cell(coverW + 2.5, y + h * 0.18, size.width - coverW - 2.5, lineH);
        if (rows == 3) {
          cell(
            coverW + 2.5,
            y + h * 0.58,
            (size.width - coverW - 2.5) * 0.65,
            lineH,
          );
        }
      }
    }

    switch (layout) {
      case ShelfLayout.large:
        grid(2);
      case ShelfLayout.grid:
        grid(3);
      case ShelfLayout.compact:
        grid(4);
      case ShelfLayout.list:
        list(3, 5);
      case ShelfLayout.compactList:
        list(4, 4);
    }
  }

  @override
  bool shouldRepaint(_LayoutGlyphPainter old) =>
      old.layout != layout || old.color != color;
}
