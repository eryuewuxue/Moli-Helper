import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../import/diagnostic_log.dart' show MoliDiagRing;
import '../../widgets/edge_blur_band.dart';
import '../../widgets/moli_action_row.dart';
import '../../widgets/moli_masthead.dart';
import '../../widgets/moli_snackbar.dart';
import 'backup_actions.dart';
import 'highlights_screen.dart';
import 'user_error.dart';
import '../../widgets/moli_page_route.dart';
import '../sources/source_entry.dart';
import '../sources/source_explore_screen.dart';
import '../sources/source_manage_screen.dart';

/// Settings as a root page beside the shelf (1.0.6): the bottom bar
/// switches between the two, this page is never pushed, and it has
/// no back button — the bar (always visible, owned by the shell) is
/// the way back.
///
/// 1.0.9: rebuilt in the shelf's language (overline + serif
/// masthead, grouped cards on the unified page margin).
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
    this.legacyCopies = const [],
    this.onRebind,
    this.active = true,
  });

  final LibraryRepository repository;

  /// Called after a backup restore or after returning from the
  /// highlights page, so the shelf can refresh.
  final VoidCallback? onDataChanged;

  /// Legacy app-private EPUB copies awaiting re-selection so the
  /// copy can be deleted and the space freed (1.0.6).
  final List<({String bookId, String title, String path, int bytes})>
  legacyCopies;

  /// Re-select a book's file; returns null on success, else a
  /// user-facing message.
  final Future<String?> Function(String bookId)? onRebind;

  /// Whether this root page is the visible one. All root pages
  /// stay mounted (state preservation), so initState alone would
  /// serve a stale appearance choice forever; becoming active
  /// re-reads it.
  final bool active;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  /// Serialises appearance writes (1.0.11): rapid taps enqueue in
  /// order and a superseded write is skipped, so an older choice
  /// can never land in storage after a newer one.
  Future<void> _appearanceWrites = Future<void>.value();

  int _loadGeneration = 0;

  /// Edge-band gates (1.1.0): the blur is suspended while the list is
  /// scrolling and re-arms 140ms after it settles, exactly like the shelf.
  final ValueNotifier<bool> _scrolling = ValueNotifier<bool>(false);
  Timer? _blurReturnTimer;
  static const Duration _blurReturnDelay = Duration(milliseconds: 140);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _load();
    if (!widget.active && oldWidget.active) {
      _blurReturnTimer?.cancel();
      _scrolling.value = false;
    }
  }

  @override
  void dispose() {
    _blurReturnTimer?.cancel();
    _scrolling.dispose();
    super.dispose();
  }

  bool _onSettingsScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) {
      _blurReturnTimer?.cancel();
      _scrolling.value = true;
    } else if (notification is ScrollEndNotification) {
      _blurReturnTimer?.cancel();
      _blurReturnTimer = Timer(_blurReturnDelay, () {
        if (mounted) _scrolling.value = false;
      });
    }
    return false;
  }

  Future<void> _load() async {
    // Generation guard (1.0.11): capture before the read; if the
    // user switches appearance while it is in flight, the stale
    // stored value is discarded.
    final generation = MoliAppearance.generation;
    final loadGeneration = ++_loadGeneration;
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
    final width = MediaQuery.sizeOf(context).width;
    final margin = MoliSpace.pageMarginFor(width);
    final compact = width < 560;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final insets = MediaQuery.paddingOf(context);
    final routeIsCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final blurAtRest = widget.active && routeIsCurrent;
    final topBand = insets.top + MoliSpace.xl + 12;

    return Material(
      color: scheme.surface,
      child: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: _onSettingsScroll,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                margin,
                topBand,
                margin,
                insets.bottom + MoliSpace.bottomBarClearance + MoliSpace.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  MoliMasthead(title: '设置', compact: compact),
                  const SizedBox(height: MoliSpace.xxl),
                  _Group(
                    overline: 'APPEARANCE',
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
                    overline: 'SOURCES',
                    title: '书源',
                    children: [
                      MoliActionRow(
                        key: const ValueKey('settings-source-manage'),
                        showChevron: true,
                        icon: Icons.auto_stories_outlined,
                        title: '书源管理',
                        subtitle: '导入、导出、启用与删除书源',
                        onTap: () => Navigator.of(context).push(
                          MoliPageRoute<void>(
                            builder: (_) => const BookSourceManageScreen(),
                          ),
                        ),
                      ),
                      MoliActionRow(
                        key: const ValueKey('settings-source-explore'),
                        showChevron: true,
                        icon: Icons.travel_explore_rounded,
                        title: '书源发现',
                        subtitle: '按分类浏览书源里的书',
                        onTap: () => openBookSourceExplore(context),
                      ),
                      MoliActionRow(
                        key: const ValueKey('settings-source-network'),
                        showChevron: true,
                        icon: Icons.link_rounded,
                        title: '网络导入',
                        subtitle: '粘贴书源链接或书源 JSON',
                        onTap: () => openBookSourceImport(
                          context,
                          start: BookSourceImportStart.network,
                        ),
                      ),
                      MoliActionRow(
                        key: const ValueKey('settings-source-local'),
                        showChevron: true,
                        icon: Icons.folder_open_rounded,
                        title: '本地导入',
                        subtitle: '选择手机里的书源文件',
                        onTap: () => openBookSourceImport(
                          context,
                          start: BookSourceImportStart.local,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: MoliSpace.xl),
                  _Group(
                    overline: 'DATA',
                    title: '数据',
                    children: [
                      for (final copy in widget.legacyCopies)
                        MoliActionRow(
                          showChevron: true,
                          icon: Icons.folder_outlined,
                          title: '释放旧版副本空间：${copy.title}',
                          subtitle:
                              '应用内还留着一份副本（${(copy.bytes / 1048576).toStringAsFixed(1)} MB）。'
                              '重新选择这本书在手机里的原文件后，副本会被删除，进度与划线保留。',
                          onTap: widget.onRebind == null
                              ? null
                              : () async {
                                  String? message;
                                  try {
                                    message = await widget.onRebind!(
                                      copy.bookId,
                                    );
                                  } catch (error) {
                                    message = userFacingErrorMessage(
                                      error,
                                      '恢复失败，请重试。',
                                    );
                                  }
                                  if (!context.mounted) return;
                                  showMoliSnackBar(
                                    context,
                                    message == null
                                        ? '已恢复，旧副本已删除'
                                        : sanitizeUserMessage(
                                            message,
                                            '恢复失败，请重试。',
                                          ),
                                  );
                                },
                        ),
                      MoliActionRow(
                        showChevron: true,
                        icon: Icons.backup_outlined,
                        title: '数据备份与恢复',
                        subtitle: '完整 ZIP 备份与导入',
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
                    overline: 'DIAGNOSTICS',
                    title: '诊断',
                    children: [
                      MoliActionRow(
                        icon: Icons.content_copy_outlined,
                        title: '日志',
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
                            dump.isEmpty ? '暂无日志' : '日志已复制',
                          );
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: MoliSpace.xl),
                  _Group(
                    overline: 'ABOUT',
                    title: '关于茉莉',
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
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topBand,
            child: IgnorePointer(
              child: ValueListenableBuilder<bool>(
                valueListenable: _scrolling,
                builder: (context, scrolling, _) => EdgeBlurBand(
                  fromTop: true,
                  tint: scheme.surface,
                  isDark: isDark,
                  blurEnabled: blurAtRest && !scrolling,
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: insets.bottom + 110,
            child: IgnorePointer(
              child: ValueListenableBuilder<bool>(
                valueListenable: _scrolling,
                builder: (context, scrolling, _) => EdgeBlurBand(
                  fromTop: false,
                  tint: scheme.surface,
                  isDark: isDark,
                  blurEnabled: blurAtRest && !scrolling,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One grouped section: overline group title above hairline-separated
/// rows on the page surface (1.1.0: no card, no radius, no shadow).
/// Grouping is expressed by space and a hairline ledger.
class _Group extends StatelessWidget {
  const _Group({
    required this.overline,
    required this.title,
    required this.children,
  });

  final String overline;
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
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Semantics(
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
              const SizedBox(width: MoliSpace.md),
              Flexible(
                child: ExcludeSemantics(
                  child: Text(
                    overline,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: MoliType.overline.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: MoliSpace.sm),
        Divider(height: 1, thickness: 0.8, color: semantic.hairline),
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
        Divider(height: 1, thickness: 0.8, color: semantic.hairline),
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

/// Equal-width choices on a hairline tab rail (1.1.0): selection is
/// spoken in weight, ink and a short accent underline — no pill, no
/// fill, no radius — matching the stats tab strip.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({required this.options});

  final List<_Choice> options;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        MoliSpace.lg,
        MoliSpace.sm,
        MoliSpace.lg,
        MoliSpace.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: MoliSpace.md),
            Expanded(
              child: Semantics(
                button: true,
                selected: options[i].selected,
                label: options[i].semanticsLabel,
                child: ExcludeSemantics(
                  child: InkWell(
                    borderRadius: BorderRadius.zero,
                    onTap: options[i].onTap,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: MoliSpace.touchTarget,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(
                              top: MoliSpace.md,
                              bottom: 10,
                            ),
                            child: Text(
                              options[i].label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: MoliType.sans(
                                fontSize: 14,
                                fontWeight: options[i].selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: options[i].selected
                                    ? scheme.onSurface
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            height: 2,
                            width: options[i].selected ? 22 : 0,
                            color: options[i].selected
                                ? scheme.primary
                                : Colors.transparent,
                          ),
                        ],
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
