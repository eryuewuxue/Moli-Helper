import 'package:flutter/material.dart';

/// True set inversion for 多选 反选 (shared by highlights and
/// bookmarks; previously defined in bookmarks and borrowed).
Set<int> invertSelectionIds(Set<int> all, Set<int> selected) =>
    all.difference(selected);

/// The one multi-select control row (1.0.14 dedup): 已选 N +
/// 全选/反选/分享/删除/取消 while selecting, 多选 otherwise.
/// Highlights and bookmarks previously hand-built this row
/// twice with drifting icon sizes and count labels. Callers own
/// the selection state; this widget only renders and reports.
class MoliSelectionControls extends StatelessWidget {
  const MoliSelectionControls({
    super.key,
    required this.selecting,
    required this.selectedCount,
    required this.unit,
    required this.onSelectAll,
    required this.onInvert,
    required this.onShare,
    this.onDelete,
    required this.onCancel,
    required this.onStartSelect,
  });

  final bool selecting;
  final int selectedCount;

  /// Count unit: 条 for highlights, 枚 for bookmarks.
  final String unit;
  final VoidCallback onSelectAll;
  final VoidCallback onInvert;
  final VoidCallback onShare;
  final VoidCallback? onDelete;
  final VoidCallback onCancel;
  final VoidCallback onStartSelect;

  @override
  Widget build(BuildContext context) {
    if (!selecting) {
      return TextButton(onPressed: onStartSelect, child: const Text('多选'));
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('已选 $selectedCount $unit'),
        TextButton(onPressed: onSelectAll, child: const Text('全选')),
        TextButton(onPressed: onInvert, child: const Text('反选')),
        IconButton(
          tooltip: '分享所选',
          onPressed: selectedCount == 0 ? null : onShare,
          icon: const Icon(Icons.share_rounded, size: 20),
        ),
        if (onDelete != null)
          IconButton(
            tooltip: '删除所选',
            onPressed: selectedCount == 0 ? null : onDelete,
            icon: const Icon(Icons.delete_outline_rounded, size: 20),
          ),
        TextButton(onPressed: onCancel, child: const Text('取消')),
      ],
    );
  }
}
