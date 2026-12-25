import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../import/diagnostic_log.dart' show MoliDiagRing;
import '../../widgets/moli_action_row.dart';
import '../../widgets/moli_masthead.dart';
import '../../widgets/moli_snackbar.dart';
import 'backup_actions.dart';
import 'highlights_screen.dart';
import 'user_error.dart';
import '../../widgets/moli_page_route.dart';
import '../sources/source_entry.dart';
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

    return Material(
      color: scheme.surface,
      child: SafeArea(
        bottom: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            margin,
            MoliSpace.xxl,
            margin,
            MoliSpace.bottomBarClearance + MoliSpace.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MoliMasthead(
                overline: 'SETTINGS · PREFERENCES',
                title: '设置',
                compact: compact,
              ),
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
                                message = await widget.onRebind!(copy.bookId);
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
                                    : sanitizeUserMessage(message, '恢复失败，请重试。'),
                              );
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
                    showChevron: true,
                    icon: Icons.format_quote_rounded,
                    title: '划线、笔记与书签',
                    subtitle: '全部书籍的摘录与书签，可多选分享',
                    onTap: () async {
                      await Navigator.of(context).push(
                        MoliPageRoute<void>(
                          builder: (_) =>
                              HighlightsScreen(repository: widget.repository),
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
                    title: '复制诊断日志',
                    subtitle: '翻页/边框异常复现后点此复制，发给鱼鱼定案',
                    onTap: () async {
                      final dump = MoliDiagRing.export();
                      await Clipboard.setData(
                        ClipboardData(text: dump.isEmpty ? '（暂无诊断日志）' : dump),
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
                overline: 'ABOUT',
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
    );
  }
}

/// One grouped card: overline group title above a solid card with
/// hairline border; rows inside are separated by hairlines, groups
/// by space (design brief: spacing expresses grouping).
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
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({required this.options});

  final List<_Choice> options;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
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
                                color: options[i].selected
                                    ? scheme.onSurface
                                    : scheme.onSurfaceVariant,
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
