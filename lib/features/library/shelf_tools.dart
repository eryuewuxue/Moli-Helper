import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_sheet.dart';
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

/// Filter, sort and optional group filter for the redesigned shelf.
class ShelfControls extends StatelessWidget {
  const ShelfControls({super.key, required this.controller});

  final LibraryController controller;

  @override
  Widget build(BuildContext context) {
    final groups = controller.groups;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: SizedBox(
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
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              height: 38,
              child: _ShelfPill(
                key: const ValueKey('shelf-sort-trigger'),
                label: switch (controller.sort) {
                  ShelfSort.recent => '最近阅读',
                  ShelfSort.title => '按书名',
                  ShelfSort.imported => '导入时间',
                  ShelfSort.progress => '阅读进度',
                },
                icon: Icons.swap_vert_rounded,
                selected: false,
                onTap: () => _chooseSort(context),
              ),
            ),
          ],
        ),
        if (groups.isNotEmpty) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 34,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                _ShelfPill(
                  label: '全部 ${controller.allItems.length}',
                  selected: controller.groupFilter.isEmpty,
                  onTap: () => controller.setGroupFilter(''),
                  dense: true,
                ),
                const SizedBox(width: 8),
                for (final group in groups) ...[
                  _ShelfPill(
                    label: '${group.name} ${controller.groupCount(group.id)}',
                    icon: Icons.folder_outlined,
                    selected: controller.groupFilter == group.id,
                    onTap: () => controller.setGroupFilter(group.id),
                    dense: true,
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _chooseSort(BuildContext context) async {
    final picked = await showMoliSheet<ShelfSort>(
      context: context,
      builder: (sheetContext) => _ShelfSortSheet(current: controller.sort),
    );
    if (picked != null) controller.setSort(picked);
  }
}

class _ShelfPill extends StatelessWidget {
  const _ShelfPill({
    super.key,
    required this.label,
    required this.selected,
    this.onTap,
    this.icon,
    this.dense = false,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool dense;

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
          padding: EdgeInsets.symmetric(horizontal: dense ? 12 : 15),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: dense ? 14 : 15, color: foreground),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: MoliType.sans(
                  fontSize: dense ? 12 : 13,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: foreground,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ShelfSortSheet extends StatelessWidget {
  const _ShelfSortSheet({required this.current});

  final ShelfSort current;

  static String _label(ShelfSort sort) => switch (sort) {
    ShelfSort.recent => '最近阅读',
    ShelfSort.title => '按书名',
    ShelfSort.imported => '导入时间',
    ShelfSort.progress => '阅读进度',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '排序方式',
              style: MoliType.serif(
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 10),
            for (final sort in ShelfSort.values)
              ListTile(
                key: ValueKey('shelf-sort-${sort.name}'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                leading: Icon(
                  switch (sort) {
                    ShelfSort.recent => Icons.history_rounded,
                    ShelfSort.title => Icons.sort_by_alpha_rounded,
                    ShelfSort.imported => Icons.download_done_rounded,
                    ShelfSort.progress => Icons.trending_up_rounded,
                  },
                  size: 21,
                  color: sort == current
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
                title: Text(
                  _label(sort),
                  style: MoliType.sans(
                    fontSize: 15,
                    fontWeight: sort == current
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: sort == current ? scheme.primary : scheme.onSurface,
                  ),
                ),
                trailing: sort == current
                    ? Icon(Icons.check_rounded, color: scheme.primary)
                    : null,
                onTap: () => Navigator.pop(context, sort),
              ),
          ],
        ),
      ),
    );
  }
}

enum _ShelfTool { manage, groups, layout }

Future<void> showShelfToolsSheet({
  required BuildContext context,
  required LibraryController controller,
  required ValueChanged<BookShelfItem> onDetail,
}) async {
  final tool = await showMoliSheet<_ShelfTool>(
    context: context,
    builder: (sheetContext) => _SheetFrame(
      title: '书架工具',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ToolTile(
            icon: Icons.bookmarks_outlined,
            label: '书架管理',
            onTap: () => Navigator.pop(sheetContext, _ShelfTool.manage),
          ),
          _ToolTile(
            icon: Icons.folder_copy_outlined,
            label: '分组管理',
            onTap: () => Navigator.pop(sheetContext, _ShelfTool.groups),
          ),
          _ToolTile(
            icon: Icons.grid_view_rounded,
            label: '书架布局',
            onTap: () => Navigator.pop(sheetContext, _ShelfTool.layout),
          ),
        ],
      ),
    ),
  );
  if (tool == null || !context.mounted) return;
  switch (tool) {
    case _ShelfTool.manage:
      final selected = await showMoliSheet<BookShelfItem>(
        context: context,
        builder: (_) => _ShelfManageSheet(controller: controller),
      );
      if (context.mounted && selected != null) onDetail(selected);
      break;
    case _ShelfTool.groups:
      await showMoliSheet<void>(
        context: context,
        builder: (_) => _GroupManageSheet(controller: controller),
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
          Flexible(child: child),
        ],
      ),
    );
  }
}

class _ToolTile extends StatelessWidget {
  const _ToolTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: scheme.surfaceContainerLow.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          minTileHeight: 58,
          leading: Icon(icon, color: scheme.primary),
          title: Text(
            label,
            style: MoliType.sans(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: scheme.onSurfaceVariant,
          ),
          onTap: onTap,
        ),
      ),
    );
  }
}

class _ShelfManageSheet extends StatelessWidget {
  const _ShelfManageSheet({required this.controller});

  final LibraryController controller;

  @override
  Widget build(BuildContext context) {
    return _SheetFrame(
      title: '书架管理',
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => ListView.separated(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 12),
          itemCount: controller.allItems.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) {
            final item = controller.allItems[index];
            final pinned = controller.isPinned(item.book.id);
            final scheme = Theme.of(context).colorScheme;
            return Container(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => Navigator.pop(context, item),
                      child: Padding(
                        padding: const EdgeInsets.all(9),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 32,
                              height: 48,
                              child: BookCover(
                                title: item.book.title,
                                author: item.book.author,
                                seed: item.book.id,
                                imageBytes: controller.coverFor(item),
                                borderRadius: BorderRadius.circular(5),
                              ),
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Text(
                                item.book.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: MoliType.serif(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: pinned ? '取消置顶' : '置顶',
                    onPressed: () => controller.togglePin(item.book.id),
                    icon: Icon(
                      pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                      color: pinned ? scheme.primary : scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 2),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _GroupManageSheet extends StatelessWidget {
  const _GroupManageSheet({required this.controller});

  final LibraryController controller;

  Future<void> _editName(BuildContext context, ShelfGroup? group) async {
    final input = TextEditingController(text: group?.name ?? '');
    final name = await showMoliDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(group == null ? '新建分组' : '重命名分组'),
        content: TextField(
          controller: input,
          autofocus: true,
          maxLength: 20,
          textInputAction: TextInputAction.done,
          onSubmitted: (value) => Navigator.pop(dialogContext, value),
          decoration: const InputDecoration(hintText: '分组名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, input.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    input.dispose();
    if (name == null || name.trim().isEmpty) return;
    if (group == null) {
      controller.addGroup(name);
    } else {
      controller.renameGroup(group.id, name);
    }
  }

  Future<void> _delete(BuildContext context, ShelfGroup group) async {
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('删除「${group.name}」？'),
        content: const Text('分组中的书会保留在书架。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) controller.deleteGroup(group.id);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _SheetFrame(
      title: '分组管理',
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final groups = controller.groups;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => _editName(context, null),
                  icon: const Icon(Icons.create_new_folder_outlined),
                  label: const Text('新建分组'),
                ),
              ),
              if (groups.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 34),
                  child: Center(
                    child: Text(
                      '还没有分组',
                      style: MoliType.sans(
                        fontSize: 14,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: groups.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final group = groups[index];
                      return Material(
                        color: scheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(16),
                        clipBehavior: Clip.antiAlias,
                        child: ListTile(
                          leading: Icon(
                            Icons.folder_outlined,
                            color: scheme.primary,
                          ),
                          title: Text(group.name),
                          subtitle: Text(
                            '${controller.groupCount(group.id)} 本',
                          ),
                          onTap: () => showMoliSheet<void>(
                            context: context,
                            builder: (_) => _GroupBooksSheet(
                              controller: controller,
                              group: group,
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '重命名',
                                onPressed: () => _editName(context, group),
                                icon: const Icon(Icons.edit_outlined),
                              ),
                              IconButton(
                                tooltip: '删除分组',
                                onPressed: () => _delete(context, group),
                                icon: const Icon(Icons.delete_outline_rounded),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _GroupBooksSheet extends StatelessWidget {
  const _GroupBooksSheet({required this.controller, required this.group});

  final LibraryController controller;
  final ShelfGroup group;

  @override
  Widget build(BuildContext context) {
    return _SheetFrame(
      title: '选择「${group.name}」中的书',
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => ListView.builder(
          shrinkWrap: true,
          itemCount: controller.allItems.length,
          itemBuilder: (context, index) {
            final item = controller.allItems[index];
            final selected = controller.groupFor(item.book.id)?.id == group.id;
            return CheckboxListTile(
              value: selected,
              onChanged: (checked) => controller.assignBookToGroup(
                item.book.id,
                checked == true ? group.id : null,
              ),
              title: Text(
                item.book.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
            );
          },
        ),
      ),
    );
  }
}

class _ShelfLayoutSheet extends StatelessWidget {
  const _ShelfLayoutSheet({required this.controller});

  final LibraryController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget option(ShelfLayout layout, IconData icon, String label) {
      final selected = controller.layout == layout;
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          label: label,
          child: Material(
            color: selected
                ? scheme.primaryContainer
                : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(22),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                controller.setLayout(layout);
                Navigator.pop(context);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 26),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      icon,
                      size: 34,
                      color: selected
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      label,
                      style: MoliType.sans(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: selected
                            ? scheme.onPrimaryContainer
                            : scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return _SheetFrame(
      title: '书架布局',
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          children: [
            option(ShelfLayout.grid, Icons.grid_view_rounded, '网格'),
            const SizedBox(width: 12),
            option(ShelfLayout.list, Icons.view_list_rounded, '列表'),
          ],
        ),
      ),
    );
  }
}
