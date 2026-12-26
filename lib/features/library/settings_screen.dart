import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../import/diagnostic_log.dart' show MoliDiagRing;
import '../../widgets/edge_blur_band.dart';
import '../../widgets/moli_action_row.dart';
import '../../widgets/moli_snackbar.dart';
import 'backup_actions.dart';
import 'import_dir.dart';
import 'highlights_screen.dart';
import '../../widgets/moli_page_route.dart';
import '../sources/source_entry.dart';
import '../sources/source_manage_screen.dart';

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
                          // Endpoint brightness of the choice just made,
                          // so the pills paint their final colours on
                          // the first frame instead of riding the
                          // app-wide AnimatedTheme cross-fade.
                          brightness: switch (mode) {
                            MoliAppearanceMode.light => Brightness.light,
                            MoliAppearanceMode.dark => Brightness.dark,
                            MoliAppearanceMode.system =>
                              MediaQuery.platformBrightnessOf(context),
                          },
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
                    title: '书源',
                    children: [
                      MoliActionRow(
                        key: const ValueKey('settings-source-manage'),
                        showChevron: true,
                        icon: Icons.auto_stories_outlined,
                        title: '书源管理',
                        subtitle: '查看、启用与整理书源',
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) => const BookSourceManageScreen(),
                          ),
                        ),
                      ),
                      MoliActionRow(
                        key: const ValueKey('settings-source-import'),
                        showChevron: true,
                        icon: Icons.file_download_outlined,
                        title: '导入书源',
                        subtitle: '网络链接或本地文件',
                        onTap: () => openBookSourceImport(context),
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
                    title: '诊断',
                    children: [
                      MoliActionRow(
                        icon: Icons.content_copy_outlined,
                        title: '复制诊断日志',
                        subtitle: '翻页/边框异常复现后点此复制，发给鱼鱼定案',
                        onTap: () async {
                          final dump = MoliDiagRing.export();
                          await Clipboard.setData(
                            ClipboardData(
                              text: dump.isEmpty ? '（暂无诊断日志）' : dump,
                            ),
                          );
                          if (!context.mounted) return;
                          showMoliSnackBar(
                            context,
                            dump.isEmpty ? '暂无诊断日志' : '诊断日志已复制',
                          );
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
/// Colours come from the endpoint semantic set for [brightness],
/// never from the ambient theme: switching appearance starts the
/// app-wide 250ms AnimatedTheme cross-fade, and pills reading the
/// interpolated semantic colours showed their borders drifting
/// through intermediate colours (the unselected hairline most
/// visibly) while the rest of the page faded. Pinning the
/// endpoint — the same approach as the reader's instant day/night
/// switch — makes selected/unselected borders land on their final
/// colour on the first frame and stay there.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({required this.options, required this.brightness});

  final List<_Choice> options;

  /// Brightness the current choice resolves to (system already
  /// resolved against the platform by the caller).
  final Brightness brightness;

  @override
  Widget build(BuildContext context) {
    final semantic = brightness == Brightness.dark
        ? MoliSemanticColors.dark
        : MoliSemanticColors.light;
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
                      // Splash/highlight from the endpoint accent too,
                      // matching the theme's alphas, so the tap
                      // feedback does not ride the cross-fade either.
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
                                // ink/secondary are exactly the
                                // scheme's onSurface/onSurfaceVariant
                                // at both endpoints.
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
