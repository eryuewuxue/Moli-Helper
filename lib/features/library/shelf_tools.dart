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
import '../../widgets/moli_group_row.dart';
import 'browse_history_screen.dart';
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

/// Filter controls for the shelf. 排序已移入我的布局页，这里只留筛选。
/// 上行完成状态（全部/未完成/已完成）；下行是统一分组行
/// （batch135）：固定分类（全部/小说/漫画/音频/视频，按内容
/// 本身分）与自建分组同一行横滑，自建排在后面不另开一行，
/// 与扩展页分组行同高同形。整行顺序/显示在「我的分组」里
/// 拖动+开关安排。
class ShelfControls extends StatelessWidget {
  const ShelfControls({super.key, required this.controller});

  final LibraryController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 38,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final filter in ShelfFilter.values) ...[
                  _ShelfPill(
                    label: '${filter.label} ${controller.countFor(filter)}',
                    selected: controller.filter == filter,
                    onTap: () => controller.setFilter(filter),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          MoliGroupRow(
            key: const ValueKey('shelf-group-row'),
            entries: shelfGroupEntries(controller, visibleOnly: true),
            selectedKey: controller.selectedGroupKey,
            onSelect: controller.setSelectedGroupKey,
            pillKeyOf: (entry) => entry.fixed
                ? ValueKey('shelf-content-${entry.key.substring(6)}')
                : ValueKey('shelf-group-${entry.key.substring(7)}'),
          ),
        ],
      ),
    );
  }
}

const _shelfGroupIcons = {
  ShelfContentFilter.all: Icons.apps_rounded,
  ShelfContentFilter.book: Icons.menu_book_rounded,
  ShelfContentFilter.comic: Icons.photo_library_rounded,
  ShelfContentFilter.audio: Icons.headphones_rounded,
  ShelfContentFilter.video: Icons.play_circle_rounded,
};

/// Unified group-row entries for 我的宝藏 (batch135), in arranged
/// order. Fixed categories count by content type; custom groups
/// count their members.
List<MoliGroupEntry> shelfGroupEntries(
  LibraryController controller, {
  bool visibleOnly = false,
}) {
  final keys = visibleOnly
      ? controller.visibleGroupRowKeys
      : controller.groupRowKeys;
  return [
    for (final key in keys)
      if (key.startsWith('custom:'))
        MoliGroupEntry(
          key: key,
          label:
              controller.groups
                  .where((g) => g.id == key.substring(7))
                  .firstOrNull
                  ?.name ??
              key.substring(7),
          count: controller.groupCount(key.substring(7)),
          icon: Icons.folder_outlined,
          fixed: false,
          visible: controller.isGroupRowVisible(key),
        )
      else
        () {
          final filter = ShelfContentFilter.values.firstWhere(
            (e) => LibraryController.fixedGroupKey(e) == key,
          );
          return MoliGroupEntry(
            key: key,
            label: filter.label,
            count: controller.contentCountFor(filter),
            icon: _shelfGroupIcons[filter]!,
            fixed: true,
            visible: controller.isGroupRowVisible(key),
          );
        }(),
  ];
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

enum _ShelfTool { manage, layout, groups, history }

class _GroupMoveTarget {
  const _GroupMoveTarget(this.groupId) : create = false;
  const _GroupMoveTarget.create() : groupId = null, create = true;

  final String? groupId;
  final bool create;
}

Future<void> showShelfToolsSheet({
  required BuildContext context,
  required LibraryController controller,
  required ValueChanged<BookShelfItem> onDetail,
}) async {
  final tool = await showMoliSheet<_ShelfTool>(
    context: context,
    builder: (sheetContext) => MoliMenuSheet(
      title: '我的工具',
      items: [
        MoliMenuItem(
          icon: Icons.bookmarks_outlined,
          label: '我的管理',
          onTap: () => Navigator.pop(sheetContext, _ShelfTool.manage),
        ),
        MoliMenuItem(
          icon: Icons.folder_outlined,
          label: '我的分组',
          onTap: () => Navigator.pop(sheetContext, _ShelfTool.groups),
        ),
        MoliMenuItem(
          icon: Icons.grid_view_rounded,
          label: '我的布局',
          onTap: () => Navigator.pop(sheetContext, _ShelfTool.layout),
        ),
        MoliMenuItem(
          icon: Icons.history_rounded,
          label: '浏览记录',
          onTap: () => Navigator.pop(sheetContext, _ShelfTool.history),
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
    case _ShelfTool.history:
      await Navigator.of(context).push(
        MoliPageRoute<void>(
          builder: (_) => BrowseHistoryPage(controller: controller),
        ),
      );
      break;
    case _ShelfTool.groups:
      await Navigator.of(context).push(
        MoliPageRoute<void>(
          builder: (_) => ShelfGroupsPage(controller: controller),
        ),
      );
      break;
  }
}

/// 新建分组对话框；重名/空名明确提示，不静默失败。
Future<ShelfGroup?> showCreateShelfGroupDialog(
  BuildContext context,
  LibraryController controller,
) {
  return showMoliDialog<ShelfGroup>(
    context: context,
    builder: (_) => _CreateShelfGroupDialog(controller: controller),
  );
}

class _CreateShelfGroupDialog extends StatefulWidget {
  const _CreateShelfGroupDialog({required this.controller});

  final LibraryController controller;

  @override
  State<_CreateShelfGroupDialog> createState() =>
      _CreateShelfGroupDialogState();
}

class _CreateShelfGroupDialogState extends State<_CreateShelfGroupDialog> {
  final _textController = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  void _submit() {
    final created = widget.controller.createGroup(_textController.text);
    if (created == null) {
      setState(() => _error = '名称为空或分组已存在');
    } else {
      Navigator.pop(context, created);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建分组'),
      content: TextField(
        key: const ValueKey('shelf-group-name-input'),
        controller: _textController,
        autofocus: true,
        maxLength: 24,
        decoration: InputDecoration(
          hintText: '分组名称',
          errorText: _error,
          counterText: '',
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('新建')),
      ],
    );
  }
}

/// 我的分组（batch135）：与扩展分组完全一样——固定分类与
/// 自建分组同一列，拖动换位置、开关决定是否出现在宝藏页
/// 分组行；新建分组追加到行尾。点按选中并返回宝藏页。
/// 删除自建分组走长按多选（batch137）：长按自建组进多选，
/// 可逐个勾选或全选后批量删除，组内书只移出不删；固定
/// 分类不可选，只能开关隐藏。
class ShelfGroupsPage extends StatefulWidget {
  const ShelfGroupsPage({super.key, required this.controller});

  final LibraryController controller;

  @override
  State<ShelfGroupsPage> createState() => _ShelfGroupsPageState();
}

class _ShelfGroupsPageState extends State<ShelfGroupsPage> {
  bool _selectionMode = false;
  final Set<String> _selectedIds = {};

  LibraryController get controller => widget.controller;

  void _enterSelection(String groupId) {
    setState(() {
      _selectionMode = true;
      _selectedIds
        ..clear()
        ..add(groupId);
    });
  }

  void _exitSelection() {
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  void _toggle(String groupId) {
    setState(() {
      if (!_selectedIds.remove(groupId)) _selectedIds.add(groupId);
    });
  }

  void _toggleAll(List<MoliGroupEntry> entries) {
    final customIds = [
      for (final e in entries)
        if (!e.fixed) e.key.substring(7),
    ];
    setState(() {
      if (_selectedIds.length == customIds.length) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(customIds);
      }
    });
  }

  Future<void> _confirmDelete(List<MoliGroupEntry> entries) async {
    final targets = [
      for (final e in entries)
        if (!e.fixed && _selectedIds.contains(e.key.substring(7))) e,
    ];
    if (targets.isEmpty) return;
    final bookCount = targets.fold<int>(0, (sum, e) => sum + e.count);
    final confirmed = await showMoliConfirmDialog(
      context,
      title: '删除分组',
      content: '删除所选 ${targets.length} 个分组？组内 $bookCount 本书不会删除，只会移出分组。',
      confirmLabel: '删除',
    );
    if (!confirmed || !mounted) return;
    var deleted = 0;
    for (final entry in targets) {
      if (controller.deleteGroup(entry.key.substring(7))) deleted++;
    }
    _exitSelection();
    if (deleted > 0 && mounted) {
      showMoliSnackBar(context, '已删除 $deleted 个分组');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final entries = shelfGroupEntries(controller);
        final visibleCount = entries.where((e) => e.visible).length;
        final customCount = entries.where((e) => !e.fixed).length;
        // Groups deleted elsewhere drop out of the selection.
        _selectedIds.removeWhere(
          (id) => !entries.any((e) => !e.fixed && e.key == 'custom:$id'),
        );
        return PopScope(
          canPop: !_selectionMode,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _selectionMode) _exitSelection();
          },
          child: MoliFloatingScaffold(
            title: _selectionMode ? '删除分组' : '我的分组',
            onBack: _selectionMode ? _exitSelection : null,
            trailing: [
              if (_selectionMode)
                MoliFloatingButton(
                  icon: Icons.close_rounded,
                  tooltip: '退出多选',
                  onPressed: _exitSelection,
                )
              else
                MoliFloatingButton(
                  icon: Icons.create_new_folder_outlined,
                  tooltip: '新建分组',
                  onPressed: () =>
                      showCreateShelfGroupDialog(context, controller),
                ),
            ],
            bottomBar: _selectionMode
                ? MoliGroupDeleteBar(
                    selectedCount: _selectedIds.length,
                    totalCount: customCount,
                    allSelected:
                        customCount > 0 && _selectedIds.length == customCount,
                    onCancel: _exitSelection,
                    onToggleAll: () => _toggleAll(entries),
                    onDelete: _selectedIds.isEmpty
                        ? null
                        : () => _confirmDelete(entries),
                    keyPrefix: 'shelf-group',
                  )
                : null,
            body: ReorderableListView.builder(
              padding: EdgeInsets.fromLTRB(
                18,
                MoliFloatingScaffold.topPadding(context) + 6,
                18,
                MoliFloatingScaffold.bottomPadding(
                  context,
                  hasBar: _selectionMode,
                ),
              ),
              buildDefaultDragHandles: false,
              itemCount: entries.length,
              onReorderItem: controller.reorderGroupRow,
              // Lifted row floats like the extension list's.
              proxyDecorator: moliGroupDragProxy(context),
              itemBuilder: (context, index) {
                final entry = entries[index];
                final groupId = entry.fixed ? null : entry.key.substring(7);
                return Padding(
                  key: ValueKey('shelf-group-row-${entry.key}'),
                  padding: const EdgeInsets.only(bottom: 10),
                  child: MoliGroupListTile(
                    entry: entry,
                    index: index,
                    selected: controller.selectedGroupKey == entry.key,
                    canHide: visibleCount > 1,
                    selectionMode: _selectionMode,
                    checked: groupId != null && _selectedIds.contains(groupId),
                    checkKey: groupId == null
                        ? null
                        : ValueKey('shelf-group-check-$groupId'),
                    onTap: () {
                      if (_selectionMode) {
                        if (groupId != null) _toggle(groupId);
                        return;
                      }
                      controller.setSelectedGroupKey(entry.key);
                      Navigator.of(context).maybePop();
                    },
                    onLongPress: groupId == null || _selectionMode
                        ? null
                        : () => _enterSelection(groupId),
                    onVisibleChanged: (visible) =>
                        controller.setGroupRowVisible(entry.key, visible),
                    dragKey: ValueKey(
                      entry.fixed
                          ? 'shelf-group-drag-${entry.key}'
                          : 'shelf-group-drag-${entry.key.substring(7)}',
                    ),
                    switchKey: ValueKey('shelf-group-switch-${entry.key}'),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// 我的管理页面：全选/单选/多选，移动分组、批量删除与清理缓存，置顶保留。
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

  Future<void> _moveSelectedToGroup() async {
    final items = _selectedItems;
    if (items.isEmpty || _busy) return;
    var target = await showMoliSheet<_GroupMoveTarget>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: '移动分组',
        items: [
          for (final group in controller.groups)
            MoliMenuItem(
              icon: Icons.folder_outlined,
              label: group.name,
              onTap: () =>
                  Navigator.pop(sheetContext, _GroupMoveTarget(group.id)),
            ),
          MoliMenuItem(
            icon: Icons.create_new_folder_outlined,
            label: '新建分组',
            onTap: () =>
                Navigator.pop(sheetContext, const _GroupMoveTarget.create()),
          ),
          MoliMenuItem(
            icon: Icons.folder_off_outlined,
            label: '移出分组',
            onTap: () =>
                Navigator.pop(sheetContext, const _GroupMoveTarget(null)),
          ),
        ],
      ),
    );
    if (target == null || !mounted) return;
    if (target.create) {
      final created = await showCreateShelfGroupDialog(context, controller);
      if (created == null || !mounted) return;
      target = _GroupMoveTarget(created.id);
    }
    controller.moveBooksToGroup([
      for (final item in items) item.book.id,
    ], target.groupId);
    if (!mounted) return;
    setState(_selected.clear);
    final name = target.groupId == null
        ? null
        : controller.groups
              .where((e) => e.id == target!.groupId)
              .firstOrNull
              ?.name;
    showMoliSnackBar(context, name == null ? '已移出分组' : '已移动到「$name」');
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
          title: '我的管理',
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
            onMoveGroup: _selected.isEmpty ? null : _moveSelectedToGroup,
            onClearCache: _selected.isEmpty ? null : _clearCacheSelected,
            onDelete: _selected.isEmpty ? null : _deleteSelected,
          ),
          body: items.isEmpty
              ? Center(
                  child: Text(
                    '宝藏里还没有内容',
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
                        ? '已完成'
                        : item.progress == null
                        ? '未完成'
                        : '已读 ${(item.fraction * 100).round()}%';
                    final source = item.book.format == 'extension'
                        ? '扩展书'
                        : '本地书';
                    final groupName = controller
                        .groupForBook(item.book.id)
                        ?.name;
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
                                      '${item.book.author} · $source · $status'
                                      '${groupName == null ? '' : ' · $groupName'}',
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
    required this.onMoveGroup,
    required this.onClearCache,
    required this.onDelete,
  });

  final int selectedCount;
  final int totalCount;
  final bool allSelected;
  final bool busy;
  final VoidCallback? onToggleAll;
  final VoidCallback? onMoveGroup;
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
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, size: 16, color: fg),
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
              const SizedBox(width: 7),
              action(
                icon: Icons.drive_file_move_outline,
                label: '移动分组',
                onTap: onMoveGroup,
              ),
              const SizedBox(width: 7),
              action(
                icon: Icons.cleaning_services_rounded,
                label: '清理缓存',
                onTap: onClearCache,
              ),
              const SizedBox(width: 7),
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

/// 我的布局页：排列方式（五档）+ 排序方式（默认最近阅读）+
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
      title: '我的布局',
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
