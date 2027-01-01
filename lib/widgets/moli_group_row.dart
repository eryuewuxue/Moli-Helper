import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import '../core/liquid_glass.dart';

/// One entry in the unified group row shared by 我的宝藏 and
/// 我的扩展 (batch135): fixed categories first by default, user
/// groups appended behind them in the SAME row — never a second
/// row. Order and visibility are arranged in each page's groups
/// page (drag + switch); tapping a pill selects that one group.
class MoliGroupEntry {
  const MoliGroupEntry({
    required this.key,
    required this.label,
    required this.count,
    required this.icon,
    required this.fixed,
    this.visible = true,
  });

  /// Stable entry key, e.g. `fixed:book` or `custom:<groupId>`.
  final String key;
  final String label;
  final int count;
  final IconData icon;

  /// Fixed categories ship with the app; custom groups are the
  /// user's own. Both can be hidden and dragged in the groups page.
  final bool fixed;
  final bool visible;

  MoliGroupEntry copyWith({bool? visible}) => MoliGroupEntry(
    key: key,
    label: label,
    count: count,
    icon: icon,
    fixed: fixed,
    visible: visible ?? this.visible,
  );
}

/// Horizontal scroll line with an always-visible slim scrollbar
/// under it (batch157): a full-width track plus a thumb whose
/// width/position mirror how much content is off-screen, so a
/// sideways-scrollable row reads as scrollable at a glance —
/// the platform scrollbar only flashes while dragging. The bar
/// space is always reserved (transparent when everything fits)
/// so rows never jump height when content grows past the edge.
/// Shared by the group rows （我的宝藏 / 我的扩展） and the
/// extension-manage bottom action bar.
class MoliHorizontalScroll extends StatefulWidget {
  const MoliHorizontalScroll({
    super.key,
    required this.child,
    this.padding,
    this.scrollKey,
    this.barKey,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;

  /// Key for the inner [SingleChildScrollView].
  final Key? scrollKey;

  /// Key for the scrollbar track (thumb is its only child).
  final Key? barKey;

  @override
  State<MoliHorizontalScroll> createState() => _MoliHorizontalScrollState();
}

class _MoliHorizontalScrollState extends State<MoliHorizontalScroll> {
  final _controller = ScrollController();

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onScroll);
    // First frame the position is not attached yet; repaint once
    // extents are known so the thumb shows without a first drag.
    WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
  }

  @override
  void didUpdateWidget(MoliHorizontalScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Content may have grown/shrunk past the edge.
    WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
  }

  void _onScroll() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onScroll);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          key: widget.scrollKey,
          controller: _controller,
          scrollDirection: Axis.horizontal,
          padding: widget.padding,
          child: widget.child,
        ),
        const SizedBox(height: 5),
        SizedBox(
          height: 4,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final trackWidth = constraints.maxWidth;
              var thumbWidth = trackWidth;
              var thumbLeft = 0.0;
              var scrollable = false;
              if (_controller.hasClients) {
                final position = _controller.position;
                final max = position.maxScrollExtent;
                if (max > 0 && trackWidth > 0) {
                  scrollable = true;
                  final viewport = position.viewportDimension;
                  // batch163: thumb capped short (64) — proportional
                  // width read as a long bar when only slightly
                  // overflowing; position still mirrors progress.
                  thumbWidth = (trackWidth * viewport / (viewport + max)).clamp(
                    24.0,
                    trackWidth < 64 ? trackWidth : 64.0,
                  );
                  thumbLeft =
                      (trackWidth - thumbWidth) *
                      (position.pixels / max).clamp(0.0, 1.0);
                }
              }
              return Stack(
                key: widget.barKey,
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: scrollable
                            ? scheme.onSurfaceVariant.withValues(alpha: 0.18)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  if (scrollable)
                    Positioned(
                      key: const ValueKey('moli-horizontal-scrollbar-thumb'),
                      left: thumbLeft,
                      width: thumbWidth,
                      top: 0,
                      bottom: 0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

/// The single group row: one horizontal scroll line of pills,
/// identical height/shape on both pages, with the visible
/// scrollbar under it. Hidden entries are filtered out by the
/// caller.
class MoliGroupRow extends StatelessWidget {
  const MoliGroupRow({
    super.key,
    required this.entries,
    required this.selectedKey,
    required this.onSelect,
    required this.pillKeyOf,
  });

  final List<MoliGroupEntry> entries;
  final String selectedKey;
  final ValueChanged<String> onSelect;

  /// Test/semantics key per entry (keeps each page's old keys).
  final Key Function(MoliGroupEntry entry) pillKeyOf;

  Widget _pill(BuildContext context, MoliGroupEntry entry) {
    final scheme = Theme.of(context).colorScheme;
    final selected = entry.key == selectedKey;
    final foreground = selected ? scheme.onPrimary : scheme.onSurfaceVariant;
    return MoliGlassSurface(
      strength: selected ? MoliGlassStrength.accent : MoliGlassStrength.control,
      borderRadius: BorderRadius.circular(999),
      fallbackColor: selected
          ? scheme.primary
          : scheme.surfaceContainerHighest.withValues(alpha: 0.58),
      baseColor: selected ? scheme.primary : null,
      shadow: false,
      interactive: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: pillKeyOf(entry),
          onTap: () => onSelect(entry.key),
          child: Padding(
            // No icon in the pill: five fixed categories fit one
            // screen width and the first custom group peeks in
            // behind them, inviting the scroll.
            padding: const EdgeInsets.symmetric(horizontal: 13),
            child: Center(
              child: Text(
                '${entry.label} ${entry.count}',
                maxLines: 1,
                style: MoliType.sans(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: foreground,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Whole row built at once (entries are few): custom groups
    // behind the fixed categories exist in the tree even while
    // scrolled out of view. Pills stay 38 high; the visible
    // scrollbar sits under them (batch157).
    return MoliHorizontalScroll(
      barKey: const ValueKey('moli-group-row-scrollbar'),
      child: SizedBox(
        height: 38,
        child: Row(
          children: [
            for (final (index, entry) in entries.indexed) ...[
              if (index > 0) const SizedBox(width: 8),
              _pill(context, entry),
            ],
          ],
        ),
      ),
    );
  }
}

/// Drag proxy for the groups pages, byte-for-byte the extension
/// list's （扩展页 SliverReorderableList): the lifted row floats as
/// an elevation-6 transparent Material with a soft shadow, other
/// rows yield with the framework gap animation. Without it the
/// framework proxy is the bare child — the group row dragged flat
/// with no lift, visibly different from the extension page
/// (batch153). Shared here so 我的分组 / 扩展分组 cannot drift
/// from each other again.
ReorderItemProxyDecorator moliGroupDragProxy(BuildContext context) {
  final shadow = Theme.of(context).colorScheme.shadow;
  return (child, index, animation) => Material(
    elevation: 6,
    color: Colors.transparent,
    shadowColor: shadow.withValues(alpha: 0.25),
    child: child,
  );
}

/// One row in a groups page （我的分组 / 扩展分组）, identical on
/// both pages: icon, name, count, show/hide switch, drag handle.
/// The handle's hit area matches the extension list's exactly
/// (padding 6×10 around the icon, batch153).
/// The last visible entry's switch is disabled so the group row
/// can never end up empty.
///
/// Deleting user-created groups is long-press multi-select
/// (batch137): long-pressing a custom group enters selection
/// mode with that group checked; fixed categories can never be
/// checked (they can only be hidden with the switch). In
/// selection mode each row keeps only the name and, for custom
/// groups, the check circle on the right (batch139) — no icon,
/// no count, no switch/drag handle to toggle by accident.
class MoliGroupListTile extends StatelessWidget {
  const MoliGroupListTile({
    super.key,
    required this.entry,
    required this.index,
    required this.selected,
    required this.canHide,
    required this.onTap,
    required this.onVisibleChanged,
    required this.dragKey,
    required this.switchKey,
    this.onLongPress,
    this.selectionMode = false,
    this.checked = false,
    this.checkKey,
  });

  final MoliGroupEntry entry;
  final int index;
  final bool selected;

  /// False when this is the only visible entry left.
  final bool canHide;
  final VoidCallback onTap;
  final ValueChanged<bool> onVisibleChanged;
  final Key dragKey;
  final Key switchKey;

  /// Enter multi-select delete. Only wired for custom groups.
  final VoidCallback? onLongPress;

  /// Multi-select delete is active on the page.
  final bool selectionMode;

  /// Checked for deletion (custom groups only).
  final bool checked;
  final Key? checkKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dimmed = !entry.visible || (selectionMode && entry.fixed);
    final highlighted = selectionMode ? checked : selected && !dimmed;
    return Material(
      color: highlighted
          ? scheme.primaryContainer.withValues(alpha: 0.55)
          : scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: selectionMode
              ? const EdgeInsets.fromLTRB(16, 14, 16, 14)
              : const EdgeInsets.fromLTRB(14, 6, 4, 6),
          child: Row(
            children: [
              if (!selectionMode) ...[
                Icon(
                  entry.icon,
                  color: dimmed
                      ? scheme.onSurfaceVariant.withValues(alpha: 0.45)
                      : highlighted
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Text(
                  entry.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: MoliType.sans(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: dimmed
                        ? scheme.onSurface.withValues(alpha: 0.45)
                        : scheme.onSurface,
                  ),
                ),
              ),
              if (selectionMode) ...[
                const SizedBox(width: 12),
                if (entry.fixed)
                  const SizedBox(width: 24)
                else
                  Container(
                    key: checkKey,
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: checked ? scheme.primary : Colors.transparent,
                      border: Border.all(
                        color: checked ? scheme.primary : scheme.outline,
                        width: 1.6,
                      ),
                    ),
                    child: checked
                        ? Icon(
                            Icons.check_rounded,
                            size: 15,
                            color: scheme.onPrimary,
                          )
                        : null,
                  ),
              ] else ...[
                Text(
                  '${entry.count}',
                  style: MoliType.sans(
                    fontSize: 13,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                Switch(
                  key: switchKey,
                  value: entry.visible,
                  onChanged: entry.visible && !canHide
                      ? null
                      : onVisibleChanged,
                ),
                ReorderableDragStartListener(
                  index: index,
                  child: Padding(
                    key: dragKey,
                    // Same hit area as the extension list handle.
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 10,
                    ),
                    child: Icon(
                      Icons.drag_handle_rounded,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Bottom bar for long-press multi-select group deletion,
/// identical on 我的分组 / 扩展分组： cancel, select-all (custom
/// groups only), delete. Delete uses the app primary blue.
class MoliGroupDeleteBar extends StatelessWidget {
  const MoliGroupDeleteBar({
    super.key,
    required this.selectedCount,
    required this.totalCount,
    required this.allSelected,
    required this.onCancel,
    required this.onToggleAll,
    required this.onDelete,
    required this.keyPrefix,
  });

  final int selectedCount;

  /// Number of custom (deletable) groups.
  final int totalCount;
  final bool allSelected;
  final VoidCallback onCancel;
  final VoidCallback onToggleAll;
  final VoidCallback? onDelete;

  /// e.g. `shelf-group` / `extension-group` for test keys.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget action({
      required Key key,
      required IconData icon,
      required String label,
      required VoidCallback? onTap,
      bool primary = false,
    }) {
      final enabled = onTap != null;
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
            key: key,
            onTap: onTap,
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
            '已选 $selectedCount / $totalCount 个自建分组',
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
                key: ValueKey('$keyPrefix-delete-cancel'),
                icon: Icons.close_rounded,
                label: '取消',
                onTap: onCancel,
              ),
              const SizedBox(width: 7),
              action(
                key: ValueKey('$keyPrefix-delete-select-all'),
                icon: allSelected
                    ? Icons.deselect_rounded
                    : Icons.select_all_rounded,
                label: allSelected ? '取消全选' : '全选',
                onTap: totalCount == 0 ? null : onToggleAll,
              ),
              const SizedBox(width: 7),
              action(
                key: ValueKey('$keyPrefix-delete-confirm'),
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
