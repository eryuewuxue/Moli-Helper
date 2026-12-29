import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/moli_action_row.dart';
import '../../widgets/moli_snackbar.dart';
import '../browser/browser_screen.dart';
import 'backup_actions.dart';
import 'import_dir.dart';
import 'highlights_screen.dart';
import 'root_nav.dart';
import '../../widgets/moli_page_route.dart';

/// Settings as a root page beside the shelf (1.0.6): the bottom bar
/// switches between the two, this page is never pushed, and it has
/// no back button — the bar (always visible, owned by the shell) is
/// the way back.
///
/// 1.0.9: rebuilt in the shelf's language (serif title aligned
/// with the shelf title, grouped cards on the unified margin).
/// 1.0.10: appearance is 跟随系统/白天/黑夜 on the white-blue
/// palette, and the 阅读 group moved into the reader itself
/// (B group) — its switches （常亮/音量键/自动翻页间隔） persist in
/// the same `reader_settings` JSON, so nothing is lost, the entry
/// point just lives where it is used. Data backup/highlights and
/// about remain; 阅读统计 moved to its own root page (1.0.16).
/// The list pads its bottom so the last card scrolls clear of
/// the floating bar.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.repository,
    this.onDataChanged,
    this.active = true,
    this.blurEnabled = false,
  });

  final LibraryRepository repository;

  /// Called after a backup restore or after returning from the
  /// highlights page, so the shelf can refresh.
  final VoidCallback? onDataChanged;

  /// Whether this root page is the visible one. All root pages
  /// stay mounted (state preservation), so initState alone would
  /// serve a stale appearance choice forever; becoming active
  /// re-reads it.
  final bool active;

  /// The shell's half of the blur contract, mirroring
  /// [StatsScreen.blurEnabled]: false while another root is
  /// showing, the root fade is running, or a pushed page is
  /// transitioning over the shell. The bands still paint their
  /// tint gradient, so the edge melt never hard-cuts.
  final bool blurEnabled;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  /// Serialises appearance writes (1.0.11): rapid taps enqueue in
  /// order and a superseded write is skipped, so an older choice
  /// can never land in storage after a newer one.
  Future<void> _appearanceWrites = Future<void>.value();

  int _loadGeneration = 0;

  /// 第三方导入目录（原生持有）；null = 未设置/平台缺失。
  ImportDirInfo? _importDir;
  bool _pickingImportDir = false;

  /// True while a 导航栏 row is being dragged: the page scroll
  /// locks so the drag reorders instead of scrolling the page.
  bool _navDragging = false;

  /// Scroll/blur suspension, same pattern as the shelf and
  /// stats roots: the bands drop their backdrop passes while
  /// content moves and fade back [_blurReturnDelay] after it
  /// settles. A notifier, so scroll start/end rebuilds only
  /// the two bands.
  final _scrolling = ValueNotifier<bool>(false);
  Timer? _blurReturnTimer;
  static const _blurReturnDelay = Duration(milliseconds: 140);

  bool _onScroll(ScrollNotification notification) {
    if (notification is ScrollStartNotification) {
      _blurReturnTimer?.cancel();
      _scrolling.value = true;
    } else if (notification is ScrollEndNotification) {
      _blurReturnTimer?.cancel();
      _blurReturnTimer = Timer(_blurReturnDelay, () {
        if (mounted) _scrolling.value = false;
      });
    }
    return false; // observe only; never consume the notification
  }

  @override
  void dispose() {
    _blurReturnTimer?.cancel();
    _scrolling.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _load();
  }

  Future<void> _load() async {
    // Generation guard (1.0.11): capture before the read; if the
    // user switches appearance while it is in flight, the stale
    // stored value is discarded.
    final generation = MoliAppearance.generation;
    final loadGeneration = ++_loadGeneration;
    // 导入目录与外观并行读；通道缺失时 getImportDir 返回 null，
    // 副标题按「未设置」展示，不阻断设置页。
    final importDirFuture = getImportDir();
    final navGeneration = RootNav.generation;
    unawaited(() async {
      try {
        final stored = await widget.repository.getSetting(RootNav.settingKey);
        if (mounted) {
          RootNav.applyLoaded(RootNavConfig.decode(stored), navGeneration);
        }
      } catch (_) {
        // Default bar stays; the group below still edits live.
      }
    }());
    try {
      final repo = widget.repository;
      final stored = await repo.getSetting(MoliAppearance.settingKey);
      if (!mounted || loadGeneration != _loadGeneration) return;
      // The settings page is the authority the user sees; keep the
      // live notifier in sync with what is stored — unless the
      // user already chose something newer during the read.
      MoliAppearance.applyLoaded(MoliAppearanceMode.fromId(stored), generation);
    } catch (_) {
      // Defaults stay on screen; a settings read failure must not
      // take the root page down with it.
    }
    final importDir = await importDirFuture;
    if (!mounted || loadGeneration != _loadGeneration) return;
    setState(() => _importDir = importDir);
  }

  Future<void> _pickImportDir() async {
    if (_pickingImportDir) return;
    _pickingImportDir = true;
    try {
      final picked = await pickImportDir();
      // 取消选择（null）保持原目录，不打扰。
      if (!mounted || picked == null) return;
      setState(() => _importDir = picked);
      showMoliSnackBar(context, '第三方导入目录已设为「${picked.name}」');
    } finally {
      _pickingImportDir = false;
    }
  }

  String get _importDirSubtitle {
    final dir = _importDir;
    if (dir == null) return '未设置，首次导入时选择';
    return dir.valid ? dir.name : '${dir.name}（授权已失效，请重新选择）';
  }

  void _setAppearance(MoliAppearanceMode mode) {
    MoliAppearance.setMode(mode);
    final generation = MoliAppearance.generation;
    _appearanceWrites = _appearanceWrites.then((_) async {
      // A newer tap superseded this write before it ran: skip it
      // so storage ends at the latest choice, never an older one.
      if (generation != MoliAppearance.generation) return;
      try {
        await widget.repository.setSetting(MoliAppearance.settingKey, mode.id);
      } catch (_) {
        // Only the current choice's failure is worth a toast; a
        // superseded write failing is already moot.
        if (mounted && generation == MoliAppearance.generation) {
          showMoliSnackBar(context, '外观保存失败，请重试。');
        }
      }
    });
  }

  /// Serialises 导航栏 writes like appearance writes: rapid
  /// reorder/toggle taps enqueue in order, superseded writes skip.
  Future<void> _navWrites = Future<void>.value();

  void _setNav(RootNavConfig next) {
    RootNav.setConfig(next);
    final generation = RootNav.generation;
    _navWrites = _navWrites.then((_) async {
      if (generation != RootNav.generation) return;
      try {
        await widget.repository.setSetting(RootNav.settingKey, next.encode());
      } catch (_) {
        if (mounted && generation == RootNav.generation) {
          showMoliSnackBar(context, '导航栏保存失败，请重试。');
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final insets = MediaQuery.paddingOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final margin = MoliSpace.pageMarginFor(width);

    return Material(
      color: scheme.surface,
      child: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: SingleChildScrollView(
              physics: _navDragging
                  ? const NeverScrollableScrollPhysics()
                  : null,
              // Top padding and band heights match the 「我的」
              // shelf root (insets.top+74 content under a
              // insets.top+150 band, insets.bottom+110 below);
              // bottom padding lets the last card scroll clear
              // of the floating bar and the bottom band.
              padding: EdgeInsets.fromLTRB(
                margin,
                insets.top + 74,
                margin,
                insets.bottom + MoliSpace.bottomBarClearance + MoliSpace.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Title geometry matches the 「我的」 shelf title
                  // exactly (insets.top+74 content padding, top:4,
                  // serif 31/36 w700 height 1.2 letterSpacing 1.2)
                  // so switching root pages does not make the title
                  // jump. No English overline above it.
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Semantics(
                      header: true,
                      child: Text(
                        '设置',
                        style: MoliType.serif(
                          fontSize: width < 560 ? 31 : 36,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                          letterSpacing: 1.2,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: MoliSpace.xxl),
                  _Group(
                    title: '外观',
                    children: [
                      ValueListenableBuilder<MoliAppearanceMode>(
                        valueListenable: MoliAppearance.mode,
                        builder: (context, mode, _) => _ChoiceRow(
                          options: [
                            for (final option in MoliAppearanceMode.values)
                              (
                                label: option.label,
                                semanticsLabel: option.label,
                                selected: option == mode,
                                onTap: () => _setAppearance(option),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: MoliSpace.xl),
                  _Group(
                    title: '导航栏',
                    children: [
                      ValueListenableBuilder<RootNavConfig>(
                        valueListenable: RootNav.config,
                        builder: (context, nav, _) => _NavEditor(
                          nav: nav,
                          onChanged: _setNav,
                          onDragLock: (locked) =>
                              setState(() => _navDragging = locked),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: MoliSpace.xl),
                  _Group(
                    title: '工具',
                    children: [
                      MoliActionRow(
                        key: const ValueKey('settings-browser'),
                        showChevron: true,
                        icon: Icons.language_outlined,
                        title: '内置浏览器',
                        subtitle: '必应搜索 · 微软 Bing',
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) => const BrowserScreen(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: MoliSpace.xl),
                  _Group(
                    title: '数据',
                    children: [
                      MoliActionRow(
                        key: const ValueKey('settings-import-dir'),
                        showChevron: true,
                        icon: Icons.folder_outlined,
                        title: '第三方导入目录',
                        subtitle: _importDirSubtitle,
                        onTap: _pickImportDir,
                      ),
                      MoliActionRow(
                        showChevron: true,
                        icon: Icons.backup_outlined,
                        title: '数据备份与恢复',
                        subtitle: '进度、书签、划线、笔记与阅读设置',
                        onTap: () => showBackupSheet(
                          context,
                          repository: widget.repository,
                          onRestored: () {
                            widget.onDataChanged?.call();
                            _load();
                          },
                        ),
                      ),
                      MoliActionRow(
                        showChevron: true,
                        icon: Icons.format_quote_rounded,
                        title: '划线、笔记与书签',
                        subtitle: '全部书籍的摘录与书签，可多选分享',
                        onTap: () async {
                          await Navigator.of(context).push(
                            MoliPageRoute<void>(
                              builder: (_) => HighlightsScreen(
                                repository: widget.repository,
                              ),
                            ),
                          );
                          if (context.mounted) widget.onDataChanged?.call();
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: MoliSpace.xl),
                  _Group(
                    title: '关于茉莉阅读',
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          MoliSpace.lg,
                          MoliSpace.md,
                          MoliSpace.lg,
                          MoliSpace.lg,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '版本 ${MoliAppInfo.versionLabel}',
                              style: MoliType.sans(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: semantic.accent,
                              ),
                            ),
                            const SizedBox(height: MoliSpace.sm),
                            Text(
                              '本地优先离线阅读，茉莉结契，愿君莫离。',
                              style: MoliType.serif(
                                fontSize: 15,
                                height: 1.6,
                                color: scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: MoliSpace.sm),
                            Text(
                              '书籍、进度、书签与划线只保存在本机，系统云备份已关闭：'
                              '换机或卸载后不会自动恢复，请用上方「数据备份与恢复」导出备份。',
                              style: MoliType.sans(
                                fontSize: 13,
                                height: 1.65,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          // Edge blur at the shelf's exact heights (top
          // insets+150, bottom insets+110); content melts under
          // both, blur suspends while scrolling.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: insets.top + 150,
            child: ValueListenableBuilder<bool>(
              valueListenable: _scrolling,
              builder: (context, scrolling, _) => EdgeBlurBand(
                fromTop: true,
                tint: scheme.surface,
                isDark: isDark,
                blurEnabled: !scrolling && widget.blurEnabled,
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: insets.bottom + 110,
            child: ValueListenableBuilder<bool>(
              valueListenable: _scrolling,
              builder: (context, scrolling, _) => EdgeBlurBand(
                fromTop: false,
                tint: scheme.surface,
                isDark: isDark,
                blurEnabled: !scrolling && widget.blurEnabled,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One grouped card: Chinese group title above a solid card with
/// hairline border; rows inside are separated by hairlines, groups
/// by space (design brief: spacing expresses grouping).
class _Group extends StatelessWidget {
  const _Group({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: MoliSpace.xs),
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: MoliType.serif(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
        ),
        const SizedBox(height: MoliSpace.md),
        DecoratedBox(
          decoration: BoxDecoration(
            color: semantic.card,
            borderRadius: MoliRadius.mediumBorder,
            border: Border.all(color: semantic.hairline),
            boxShadow: MoliShadow.card(Theme.of(context).brightness),
          ),
          child: ClipRRect(
            borderRadius: MoliRadius.mediumBorder,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      indent: MoliSpace.lg,
                      endIndent: MoliSpace.lg,
                      color: semantic.hairline,
                    ),
                  children[i],
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

typedef _Choice = ({
  String label,
  String semanticsLabel,
  bool selected,
  VoidCallback onTap,
});

/// Equal-width pill choices, 48dp tall, selected = pale-blue /
/// deep-blue soft surface with accent ring — the chip language
/// of the theme.
///
/// Colours come from the ambient (interpolated) semantic set, in
/// lockstep with the group card behind the pills: switching
/// appearance cross-fades the whole page over 250ms
/// (AnimatedTheme), and the unselected border is the very same
/// hairline the card border uses, so border and card drift
/// together and their contrast never spikes. Pinning the pills
/// to endpoint colours instead made the never-selected middle
/// pill （白天， when toggling 跟随系统 <-> 黑夜） flash: its border
/// jumped straight to the dark hairline while the card was still
/// white (and vice versa), a dark/bright ring for the length of
/// the fade. The one animation that must stay off is Material's
/// own shape morph below — that 200ms tween chased the theme
/// colours out of sync with the card, which was the original
/// border flash.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({required this.options});

  final List<_Choice> options;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    return Padding(
      padding: const EdgeInsets.all(MoliSpace.lg),
      child: Row(
        children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: MoliSpace.sm),
            Expanded(
              child: Semantics(
                button: true,
                selected: options[i].selected,
                label: options[i].semanticsLabel,
                child: ExcludeSemantics(
                  child: Material(
                    // No implicit shape/colour morph: Material's
                    // default 200ms animation tweened the border
                    // side colour/width between accent and hairline
                    // on every selection change, so the pill that
                    // lost selection flashed through intermediate
                    // border colours even when brightness did not
                    // change at all (跟随系统 <-> 白天).
                    animationDuration: Duration.zero,
                    color: options[i].selected
                        ? semantic.accentSoft
                        : Colors.transparent,
                    shape: StadiumBorder(
                      side: BorderSide(
                        color: options[i].selected
                            ? semantic.accent
                            : semantic.hairline,
                        width: options[i].selected ? 1.2 : 1,
                      ),
                    ),
                    child: InkWell(
                      customBorder: const StadiumBorder(),
                      // Splash/highlight from the same ambient
                      // accent, matching the theme's alphas.
                      splashColor: semantic.accent.withValues(alpha: 0.12),
                      highlightColor: semantic.accent.withValues(alpha: 0.06),
                      onTap: options[i].onTap,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minHeight: MoliSpace.touchTarget,
                        ),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: MoliSpace.sm,
                              vertical: MoliSpace.md,
                            ),
                            child: Text(
                              options[i].label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: MoliType.sans(
                                fontSize: 13.5,
                                fontWeight: options[i].selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                // ink/secondary track the scheme's
                                // onSurface/onSurfaceVariant through
                                // the cross-fade.
                                color: options[i].selected
                                    ? semantic.ink
                                    : semantic.secondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 设置 · 导航栏 editor: drag the handle to reorder the bottom
/// bar, switch a tab off to hide it. 「我的」/「设置」 have no
/// switch at all — hiding either would strand the user. Hidden rows dim
/// but keep their slot, so switching back on restores the place.
///
/// The drag is hand-rolled (raw pointer tracking on the handle +
/// page-scroll lock) rather than ReorderableListView: nested
/// inside the settings page scroll, the framework reorderable
/// loses the gesture arena to the outer scrollable and the page
/// scrolls instead of the row moving. The lifted row follows the
/// finger 1:1 (scale + shadow), the other rows animate aside to
/// open the target slot, and release settles it into place before
/// the new order is committed.
class _NavEditor extends StatefulWidget {
  const _NavEditor({
    required this.nav,
    required this.onChanged,
    required this.onDragLock,
  });

  final RootNavConfig nav;
  final ValueChanged<RootNavConfig> onChanged;
  final ValueChanged<bool> onDragLock;

  @override
  State<_NavEditor> createState() => _NavEditorState();
}

class _NavEditorState extends State<_NavEditor> {
  static const double _rowHeight = 64;
  static const double _divider = 1;
  static const double _pitch = _rowHeight + _divider;

  RootTab? _dragging;
  int _dragStartIndex = 0;
  int _targetIndex = 0;
  double _dragStartY = 0;
  double _dragDelta = 0;
  bool _settling = false;

  void _onDragStart(RootTab tab, int index, double y) {
    if (_settling) return;
    _dragging = tab;
    _dragStartIndex = index;
    _targetIndex = index;
    _dragStartY = y;
    _dragDelta = 0;
    widget.onDragLock(true);
    setState(() {});
  }

  void _onDragMove(double y) {
    if (_dragging == null || _settling) return;
    final count = widget.nav.order.length;
    final minDelta = -_dragStartIndex * _pitch;
    final maxDelta = (count - 1 - _dragStartIndex) * _pitch;
    setState(() {
      // 1:1 finger following, clamped to the list ends so the row
      // never leaves the card.
      _dragDelta = (y - _dragStartY).clamp(minDelta, maxDelta);
      _targetIndex = (_dragStartIndex + (_dragDelta / _pitch).round()).clamp(
        0,
        count - 1,
      );
    });
  }

  void _onDragEnd({required bool cancelled}) {
    final tab = _dragging;
    if (tab == null || _settling) return;
    if (cancelled) _targetIndex = _dragStartIndex;
    final settleDelta = (_targetIndex - _dragStartIndex) * _pitch;
    if ((_dragDelta - settleDelta).abs() < 0.5) {
      _finishDrag(tab);
      return;
    }
    // Animate the lifted row into its slot, then commit the order.
    setState(() => _settling = true);
    Future<void>.delayed(
      MoliMotion.fast + const Duration(milliseconds: 80),
      () {
        if (mounted && _settling && _dragging == tab) _finishDrag(tab);
      },
    );
  }

  void _finishDrag(RootTab tab) {
    final from = _dragStartIndex;
    final to = _targetIndex;
    _dragging = null;
    _settling = false;
    _dragDelta = 0;
    widget.onDragLock(false);
    if (from != to) {
      widget.onChanged(widget.nav.reorder(from, to));
    }
    if (mounted) setState(() {});
  }

  /// Slot a non-dragging row visually occupies while another row is
  /// lifted: rows between the start and target slots shift one
  /// place to open the gap (animated by AnimatedPositioned).
  int _visualSlot(int index) {
    if (_dragging == null || index == _dragStartIndex) return index;
    if (_dragStartIndex < _targetIndex &&
        index > _dragStartIndex &&
        index <= _targetIndex) {
      return index - 1;
    }
    if (_targetIndex < _dragStartIndex &&
        index >= _targetIndex &&
        index < _dragStartIndex) {
      return index + 1;
    }
    return index;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final nav = widget.nav;
    final count = nav.order.length;
    final listHeight = count * _rowHeight + (count - 1) * _divider;
    // Dragging row renders last so it floats above the others.
    final renderOrder = [
      for (var i = 0; i < count; i++)
        if (nav.order[i] != _dragging) i,
      if (_dragging != null) _dragStartIndex,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            MoliSpace.lg,
            MoliSpace.md,
            MoliSpace.lg,
            MoliSpace.xs,
          ),
          child: Text(
            '拖动手柄排序，关闭后底栏不显示；「我的」「设置」不可关闭。',
            style: MoliType.sans(
              fontSize: 12.5,
              height: 1.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(height: MoliSpace.sm),
        SizedBox(
          height: listHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              for (var i = 1; i < count; i++)
                Positioned(
                  top: i * _pitch - _divider,
                  left: MoliSpace.lg,
                  right: MoliSpace.lg,
                  height: _divider,
                  child: Divider(
                    height: _divider,
                    color: MoliSemanticColors.of(context).hairline,
                  ),
                ),
              for (final index in renderOrder) _positionedRow(context, index),
            ],
          ),
        ),
        const SizedBox(height: MoliSpace.sm),
      ],
    );
  }

  Widget _positionedRow(BuildContext context, int index) {
    final tab = widget.nav.order[index];
    final dragging = _dragging == tab;
    final double top;
    if (dragging && !_settling) {
      top = index * _pitch + _dragDelta;
    } else if (dragging) {
      top = _targetIndex * _pitch;
    } else {
      top = _visualSlot(index) * _pitch;
    }
    return AnimatedPositioned(
      key: ValueKey('settings-nav-pos-${tab.id}'),
      // Finger-following is 1:1 (no duration); yielding rows and
      // the release settle animate.
      duration: dragging && !_settling ? Duration.zero : MoliMotion.fast,
      curve: MoliMotion.curve,
      top: top,
      left: 0,
      right: 0,
      height: _rowHeight,
      child: _row(context, tab, index),
    );
  }

  Widget _row(BuildContext context, RootTab tab, int index) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final visible = widget.nav.isVisible(tab);
    final dragging = _dragging == tab;
    return AnimatedScale(
      scale: dragging ? 1.02 : 1,
      duration: MoliMotion.fast,
      curve: MoliMotion.curve,
      child: AnimatedContainer(
        key: ValueKey('settings-nav-${tab.id}'),
        duration: MoliMotion.fast,
        curve: MoliMotion.curve,
        height: _rowHeight,
        margin: EdgeInsets.symmetric(horizontal: dragging ? MoliSpace.sm : 0),
        decoration: BoxDecoration(
          color: dragging ? scheme.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(dragging ? 14 : 0),
          border: dragging
              ? Border.all(color: semantic.accent.withValues(alpha: 0.35))
              : null,
          boxShadow: dragging
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.16),
                    blurRadius: 18,
                    offset: const Offset(0, 8),
                  ),
                ]
              : null,
        ),
        padding: const EdgeInsets.symmetric(horizontal: MoliSpace.lg),
        child: Row(
          children: [
            Icon(
              tab.icon,
              size: 22,
              color: visible ? scheme.onSurfaceVariant : semantic.secondary,
            ),
            const SizedBox(width: MoliSpace.md),
            Expanded(
              child: Text(
                tab.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: MoliType.sans(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: visible ? scheme.onSurface : semantic.secondary,
                ),
              ),
            ),
            // 「我的」「设置」不可关闭：不显示开关（也无锁图标），
            // 只保留拖动手柄排序。
            if (tab.canHide)
              Semantics(
                label: '显示${tab.label}',
                child: Switch(
                  key: ValueKey('settings-nav-switch-${tab.id}'),
                  value: visible,
                  onChanged: (value) =>
                      widget.onChanged(widget.nav.setHidden(tab, !value)),
                ),
              ),
            Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) =>
                  _onDragStart(tab, index, event.position.dy),
              onPointerMove: (event) => _onDragMove(event.position.dy),
              onPointerUp: (_) => _onDragEnd(cancelled: false),
              onPointerCancel: (_) => _onDragEnd(cancelled: true),
              child: Padding(
                padding: const EdgeInsets.only(
                  left: MoliSpace.sm,
                  top: MoliSpace.md,
                  bottom: MoliSpace.md,
                ),
                child: Icon(
                  Icons.drag_handle_rounded,
                  size: 24,
                  color: dragging ? semantic.accent : semantic.secondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
