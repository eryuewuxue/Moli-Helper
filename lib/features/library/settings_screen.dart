import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../core/liquid_glass.dart';
import '../../data/library_repository.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/moli_action_row.dart';
import '../../widgets/moli_snackbar.dart';
import '../browser/browser_screen.dart';
import '../extensions/extension_screens.dart'
    show ExportTargetsPage, ExtensionManagePage;
import '../extensions/extension_store.dart' show ExtensionStore;
import '../reader/bubble_rule.dart' show BubbleRulesPage;
import '../reader/dictionary_rule.dart' show DictionaryRulesPage;
import '../reader/player_settings.dart' show OtherSettingsPage;
import 'backup_actions.dart';
import 'about_screen.dart';
import 'cache_manage_screen.dart';
import 'import_dir.dart';
import 'highlights_screen.dart';
import 'liquid_glass_settings.dart';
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
    // batch142: inactive roots stay mounted but must not load
    // at cold start / under another page. Becoming active
    // loads (didUpdateWidget below).
    if (widget.active) _load();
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
      final glassGeneration = MoliLiquidGlass.generation;
      final glassStored = await repo.getSetting(MoliLiquidGlass.settingKey);
      if (!mounted || loadGeneration != _loadGeneration) return;
      MoliLiquidGlass.applyLoaded(
        MoliGlassConfig.decode(glassStored),
        glassGeneration,
      );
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
                      ValueListenableBuilder<MoliGlassConfig>(
                        valueListenable: MoliLiquidGlass.config,
                        builder: (context, glass, _) => MoliActionRow(
                          key: const ValueKey('settings-liquid-glass'),
                          showChevron: true,
                          icon: Icons.blur_on_rounded,
                          title: '液态玻璃',
                          subtitle: glass.enabled ? '已开启' : '已关闭',
                          onTap: () => Navigator.of(context).push(
                            MoliPageRoute<void>(
                              builder: (_) => LiquidGlassSettingsPage(
                                repository: widget.repository,
                              ),
                            ),
                          ),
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
                        key: const ValueKey('settings-extension-manage'),
                        showChevron: true,
                        icon: Icons.extension_outlined,
                        title: '扩展管理',
                        subtitle: '多选、分组与导出',
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) => ExtensionManagePage(
                              store: ExtensionStore(widget.repository),
                            ),
                          ),
                        ),
                      ),
                      MoliActionRow(
                        key: const ValueKey('settings-extension-plus-manage'),
                        showChevron: true,
                        icon: Icons.bolt_rounded,
                        iconColor: const Color(0xFF16A34A),
                        title: '扩展+管理',
                        subtitle: '增强版扩展，多选、分组与导出',
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) => ExtensionManagePage(
                              store: ExtensionStore(widget.repository),
                              plusOnly: true,
                            ),
                          ),
                        ),
                      ),
                      MoliActionRow(
                        key: const ValueKey('settings-export-targets'),
                        showChevron: true,
                        icon: Icons.link_rounded,
                        title: '直链规则',
                        subtitle: '导出为网络链接时上传到的地方',
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) => ExportTargetsPage(
                              store: ExtensionStore(widget.repository),
                            ),
                          ),
                        ),
                      ),
                      MoliActionRow(
                        key: const ValueKey('settings-dictionary-rules'),
                        showChevron: true,
                        icon: Icons.menu_book_outlined,
                        title: '字典规则',
                        subtitle: '阅读器选区查词，默认必应词典',
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) => DictionaryRulesPage(
                              repository: widget.repository,
                            ),
                          ),
                        ),
                      ),
                      MoliActionRow(
                        key: const ValueKey('settings-bubble-rules'),
                        showChevron: true,
                        icon: Icons.chat_bubble_outline_rounded,
                        title: '气泡规则',
                        subtitle: '段评气泡，默认开启压过扩展气泡',
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) =>
                                BubbleRulesPage(repository: widget.repository),
                          ),
                        ),
                      ),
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
                      MoliActionRow(
                        key: const ValueKey('settings-other'),
                        showChevron: true,
                        icon: Icons.tune_outlined,
                        title: '其它设置',
                        subtitle: '播放器：默认方向、长按速度、双击动作',
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) => OtherSettingsPage(
                              repository: widget.repository,
                            ),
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
                        key: const ValueKey('settings-cache-manage'),
                        showChevron: true,
                        icon: Icons.storage_outlined,
                        title: '缓存管理',
                        subtitle: '按小说、漫画、音频、视频查看与清理缓存',
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) =>
                                CacheManagePage(repository: widget.repository),
                          ),
                        ),
                      ),
                      MoliActionRow(
                        key: const ValueKey('settings-import-dir'),
                        showChevron: true,
                        icon: Icons.folder_outlined,
                        title: '第三方导入目录',
                        subtitle: _importDirSubtitle,
                        onTap: _pickImportDir,
                      ),
                    ],
                  ),
                  const SizedBox(height: MoliSpace.xl),
                  _Group(
                    title: '关于',
                    children: [
                      MoliActionRow(
                        key: const ValueKey('settings-about'),
                        showChevron: true,
                        icon: Icons.local_florist_outlined,
                        title: '关于茉莉',
                        subtitle: '版本、作者与声明',
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) => const AboutMoliPage(),
                          ),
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
        MoliGlassSurface(
          strength: MoliGlassStrength.overlay,
          borderRadius: MoliRadius.mediumBorder,
          fallbackColor: semantic.card,
          fallbackBorder: semantic.hairline,
          shadow: false,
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
                  child: MoliGlassSurface(
                    strength: options[i].selected
                        ? MoliGlassStrength.accent
                        : MoliGlassStrength.control,
                    borderRadius: MoliRadius.pillBorder,
                    fallbackColor: options[i].selected
                        ? semantic.accentSoft
                        : Colors.transparent,
                    fallbackBorder: options[i].selected
                        ? semantic.accent
                        : semantic.hairline,
                    baseColor: options[i].selected ? semantic.accentSoft : null,
                    shadow: false,
                    interactive: true,
                    glassEnabled: options[i].selected,
                    child: Material(
                      // No implicit shape/colour morph: Material's
                      // default 200ms animation tweened the border
                      // side colour/width between accent and hairline
                      // on every selection change, so the pill that
                      // lost selection flashed through intermediate
                      // border colours even when brightness did not
                      // change at all (跟随系统 <-> 白天).
                      animationDuration: Duration.zero,
                      color: Colors.transparent,
                      shape: const StadiumBorder(),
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
/// The drag is the framework [ReorderableListView] with the exact
/// same handle and proxy as the extension list （扩展页
/// SliverReorderableList): immediate handle drag, lifted row as an
/// elevation-6 Material proxy, other rows yielding with the
/// framework 250ms easeInOut gap animation, release settling with
/// the framework drop animation — one drag feel across the app.
/// Nested inside the settings page scroll, the handle locks the
/// page scroll on pointer-down (before the gesture arena decides)
/// so the reorder drag wins over page scrolling; the lock releases
/// on pointer-up/cancel and on reorder end.
class _NavEditor extends StatelessWidget {
  const _NavEditor({
    required this.nav,
    required this.onChanged,
    required this.onDragLock,
  });

  final RootNavConfig nav;
  final ValueChanged<RootNavConfig> onChanged;
  final ValueChanged<bool> onDragLock;

  static const double _rowHeight = 64;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: MoliSpace.sm),
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          itemCount: nav.order.length,
          // onReorderItem 的 newIndex 已按移除旧项调整过，
          // 与 RootNavConfig.reorder 的 insert 语义一致。
          onReorderItem: (oldIndex, newIndex) {
            if (oldIndex != newIndex) {
              onChanged(nav.reorder(oldIndex, newIndex));
            }
          },
          onReorderStart: (_) => onDragLock(true),
          onReorderEnd: (_) => onDragLock(false),
          // 与扩展页单项拖动代理完全一致。
          proxyDecorator: (child, index, animation) => Material(
            elevation: 6,
            color: Colors.transparent,
            shadowColor: Theme.of(context).colorScheme.shadow
                .withValues(alpha: 0.25),
            child: child,
          ),
          itemBuilder: (context, index) =>
              _row(context, nav.order[index], index),
        ),
        const SizedBox(height: MoliSpace.sm),
      ],
    );
  }

  Widget _row(BuildContext context, RootTab tab, int index) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final visible = nav.isVisible(tab);
    final isLast = index == nav.order.length - 1;
    return Container(
      // key 必须在 ReorderableListView 直接子级上。
      key: ValueKey('settings-nav-${tab.id}'),
      height: _rowHeight,
      // 行自带卡片底色：拖起时代理不透底（同扩展卡片），
      // 静止时与分组卡片同色无缝。
      decoration: BoxDecoration(
        color: semantic.card,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Stack(
        children: [
          Padding(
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
                          onChanged(nav.setHidden(tab, !value)),
                    ),
                  ),
                // 手柄与扩展页一致：按下先锁页面滚动，
                // ReorderableDragStartListener 即时起拖。
                Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (_) => onDragLock(true),
                  onPointerUp: (_) => onDragLock(false),
                  onPointerCancel: (_) => onDragLock(false),
                  child: ReorderableDragStartListener(
                    index: index,
                    child: Padding(
                      key: ValueKey('settings-nav-drag-${tab.id}'),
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
                ),
              ],
            ),
          ),
          if (!isLast)
            Positioned(
              left: MoliSpace.lg,
              right: MoliSpace.lg,
              bottom: 0,
              height: 1,
              child: Divider(height: 1, color: semantic.hairline),
            ),
        ],
      ),
    );
  }
}
