import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../library/shelf_search_screen.dart';
import 'book_source.dart';
import 'source_entry.dart';
import 'source_check_screen.dart';
import 'source_login_sheet.dart';
import 'source_store.dart';

enum BookSourceExportTarget { network, local }

typedef BookSourceLocalExport = Future<bool> Function(
  BookSource source,
  String json,
);

/// 书源管理：启用/停用，以及每本书源自己的排序、搜索、登录和导出操作。
class BookSourceManageScreen extends StatelessWidget {
  const BookSourceManageScreen({super.key, this.localExport});

  /// Override for the native save dialog in widget tests. Returns whether the
  /// user saved the file.
  final BookSourceLocalExport? localExport;

  Future<void> _delete(BuildContext context, BookSource source) async {
    final ok = await showMoliDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除书源'),
        content: Text('删除「${source.bookSourceName}」？已从该书源加入书架的书会保留，但之后可能无法刷新。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await BookSourceStore.instance.remove(source);
    if (context.mounted) {
      showMoliSnackBar(context, '已删除书源「${source.bookSourceName}」');
    }
  }

  Future<void> _exportOne(BuildContext context, BookSource source) async {
    final target = await showMoliSheet<BookSourceExportTarget>(
      context: context,
      builder: (_) => _BookSourceExportSheet(source: source),
    );
    if (target == null || !context.mounted) return;
    if (target == BookSourceExportTarget.local) {
      await _exportLocal(context, source);
      return;
    }
    try {
      final text = BookSourceStore.instance.exportJson(only: [source]);
      await Clipboard.setData(ClipboardData(text: text));
      if (context.mounted) {
        showMoliSnackBar(context, '已复制书源「${source.bookSourceName}」的 JSON');
      }
    } catch (_) {
      if (context.mounted) {
        showMoliSnackBar(context, '复制书源失败，请重试', isError: true);
      }
    }
  }

  Future<void> _exportLocal(BuildContext context, BookSource source) async {
    final store = BookSourceStore.instance;
    if (!store.all.any((item) => item.key == source.key)) {
      if (context.mounted) showMoliSnackBar(context, '该版本已不存在，请重新选择');
      return;
    }
    try {
      final text = store.exportJson(only: [source]);
      final safeName = source.bookSourceName
          .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
          .trim();
      final fileName = '茉莉书源-${safeName.isEmpty ? '未命名' : safeName}.json';
      final save = localExport;
      final saved = save != null
          ? await save(source, text)
          : await _saveWithPicker(fileName, text);
      if (!saved) return;
      if (context.mounted) {
        showMoliSnackBar(context, '已导出书源「${source.bookSourceName}」');
      }
    } catch (_) {
      if (context.mounted) {
        showMoliSnackBar(context, '导出书源失败，请重试', isError: true);
      }
    }
  }

  Future<bool> _saveWithPicker(String fileName, String text) async {
    final location = await getSaveLocation(suggestedName: fileName);
    if (location == null) return false;
    await XFile.fromData(
      Uint8List.fromList(utf8.encode(text)),
      mimeType: 'application/json',
      name: fileName,
    ).saveTo(location.path);
    return true;
  }

  Future<void> _editWeight(BuildContext context, BookSource source) async {
    final controller = TextEditingController(text: '${source.weight}');
    final value = await showMoliDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('聚合搜索权重'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '「${source.bookSourceName}」在聚合搜索中的优先级，越大越靠前；'
              '同名同作者的书只保留权重最高书源的结果。0 为默认。',
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('source-weight-input'),
              controller: controller,
              keyboardType: const TextInputType.numberWithOptions(signed: true),
              decoration: const InputDecoration(labelText: '权重'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('source-weight-save'),
            onPressed: () =>
                Navigator.of(dialogContext)
                    .pop(int.tryParse(controller.text.trim()) ?? 0),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null) return;
    await BookSourceStore.instance.setWeight(source, value);
    if (context.mounted) {
      showMoliSnackBar(context, '「${source.bookSourceName}」权重已设为 $value');
    }
  }

  Future<void> _handleAction(
    BuildContext context,
    BookSource source,
    String action,
  ) async {
    final store = BookSourceStore.instance;
    switch (action) {
      case 'top':
        await store.moveTop(source);
        if (context.mounted) {
          showMoliSnackBar(context, '已置顶「${source.bookSourceName}」');
        }
      case 'up':
        await store.moveUp(source);
        if (context.mounted) {
          showMoliSnackBar(context, '已上移「${source.bookSourceName}」');
        }
      case 'down':
        await store.moveDown(source);
        if (context.mounted) {
          showMoliSnackBar(context, '已下移「${source.bookSourceName}」');
        }
      case 'bottom':
        await store.moveBottom(source);
        if (context.mounted) {
          showMoliSnackBar(context, '已置底「${source.bookSourceName}」');
        }
      case 'search':
        if (!context.mounted) return;
        await Navigator.of(context).push(
          MoliPageRoute<void>(
            builder: (_) => ShelfSearchScreen(onlySource: source),
          ),
        );
      case 'check':
        if (!context.mounted) return;
        await Navigator.of(context).push(
          MoliPageRoute<void>(
            builder: (_) => SourceCheckScreen(source: source),
          ),
        );
      case 'weight':
        await _editWeight(context, source);
      case 'login':
        if (!context.mounted) return;
        await showSourceLoginSheet(context, source);
      case 'export':
        await _exportOne(context, source);
      case 'explore':
        final enable = !source.enabledExplore;
        await store.setExploreEnabled(source, enable);
        if (context.mounted) {
          showMoliSnackBar(
            context,
            enable
                ? '已启用「${source.bookSourceName}」的发现'
                : '已禁用「${source.bookSourceName}」的发现',
          );
        }
      case 'delete':
        await _delete(context, source);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: BookSourceStore.instance,
          builder: (context, _) {
            final sources = BookSourceStore.instance.all;
            return Column(
              children: [
                // 与划线页同种风格：独立悬浮返回钮 + 居中标题药丸
                // + 右上圆形图标钮（导入书源入口）。
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                  child: Row(
                    children: [
                      MoliFloatingButton(
                        icon: Icons.arrow_back_rounded,
                        tooltip: '返回',
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: MoliFloatingCapsule(
                          alignment: Alignment.center,
                          child: Text(
                            sources.isEmpty
                                ? '书源管理'
                                : '书源管理 · ${sources.length} 个',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: MoliType.serif(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      MoliFloatingButton(
                        key: const ValueKey('source-manage-import'),
                        icon: Icons.add_rounded,
                        tooltip: '导入书源',
                        onPressed: () => openBookSourceImport(context),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: sources.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 72,
                                  height: 72,
                                  decoration: BoxDecoration(
                                    color: MoliSemanticColors.of(context)
                                        .accentSoft,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Icons.auto_stories_outlined,
                                    size: 34,
                                    color: scheme.primary,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Text(
                                  '还没有书源',
                                  style: MoliType.serif(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  '请先在设置中打开「导入书源」，添加网络或本地书源',
                                  textAlign: TextAlign.center,
                                  style: MoliType.sans(
                                    fontSize: 13.5,
                                    height: 1.6,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                          itemCount: sources.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final s = sources[index];
                            return Card(
                              margin: EdgeInsets.zero,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  12,
                                  4,
                                  12,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            s.bookSourceName,
                                            style: MoliType.serif(
                                              fontSize: 17,
                                              fontWeight: FontWeight.w700,
                                              color: scheme.onSurface,
                                            ),
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            s.bookSourceUrl,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: MoliType.sans(
                                              fontSize: 11.5,
                                              color: scheme.onSurfaceVariant,
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Wrap(
                                            spacing: 6,
                                            children: [
                                              if (s.hasSearch)
                                                _tag(context, '搜索'),
                                              if (s.enabledExplore)
                                                _tag(context, '发现'),
                                              if (s.weight != 0)
                                                _tag(context, '权重 ${s.weight}'),
                                              if (!s.enabled)
                                                _tag(context, '已停用'),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    Switch(
                                      key: ValueKey('source-enable-${s.key}'),
                                      value: s.enabled,
                                      onChanged: (v) => BookSourceStore.instance
                                          .setEnabled(s, v),
                                    ),
                                    PopupMenuButton<String>(
                                      key: ValueKey('source-more-${s.key}'),
                                      tooltip: '更多操作',
                                      icon: const Icon(Icons.more_vert_rounded),
                                      onSelected: (action) =>
                                          _handleAction(context, s, action),
                                      itemBuilder: (menuContext) => [
                                        PopupMenuItem<String>(
                                          key: ValueKey(
                                            'source-action-top-${s.key}',
                                          ),
                                          value: 'top',
                                          enabled: index > 0,
                                          child: _menuRow(
                                            Icons.vertical_align_top_rounded,
                                            '置顶',
                                          ),
                                        ),
                                        PopupMenuItem<String>(
                                          key: ValueKey(
                                            'source-action-up-${s.key}',
                                          ),
                                          value: 'up',
                                          enabled: index > 0,
                                          child: _menuRow(
                                            Icons.arrow_upward_rounded,
                                            '上移',
                                          ),
                                        ),
                                        PopupMenuItem<String>(
                                          key: ValueKey(
                                            'source-action-down-${s.key}',
                                          ),
                                          value: 'down',
                                          enabled: index < sources.length - 1,
                                          child: _menuRow(
                                            Icons.arrow_downward_rounded,
                                            '下移',
                                          ),
                                        ),
                                        PopupMenuItem<String>(
                                          key: ValueKey(
                                            'source-action-bottom-${s.key}',
                                          ),
                                          value: 'bottom',
                                          enabled: index < sources.length - 1,
                                          child: _menuRow(
                                            Icons.vertical_align_bottom_rounded,
                                            '置底',
                                          ),
                                        ),
                                        PopupMenuItem<String>(
                                          key: ValueKey(
                                            'source-action-search-${s.key}',
                                          ),
                                          value: 'search',
                                          enabled: s.hasSearch,
                                          child: _menuRow(
                                            Icons.travel_explore_rounded,
                                            '单源搜索',
                                          ),
                                        ),
                                        PopupMenuItem<String>(
                                          key: ValueKey(
                                            'source-action-check-${s.key}',
                                          ),
                                          value: 'check',
                                          child: _menuRow(
                                            Icons.fact_check_outlined,
                                            '校验与调试',
                                          ),
                                        ),
                                        PopupMenuItem<String>(
                                          key: ValueKey(
                                            'source-action-weight-${s.key}',
                                          ),
                                          value: 'weight',
                                          child: _menuRow(
                                            Icons.scale_outlined,
                                            '聚合权重（${s.weight}）',
                                          ),
                                        ),
                                        PopupMenuItem<String>(
                                          key: ValueKey(
                                            'source-action-login-${s.key}',
                                          ),
                                          value: 'login',
                                          child: _menuRow(
                                            Icons.login_rounded,
                                            '登录',
                                          ),
                                        ),
                                        PopupMenuItem<String>(
                                          key: ValueKey(
                                            'source-action-export-${s.key}',
                                          ),
                                          value: 'export',
                                          child: _menuRow(
                                            Icons.ios_share_rounded,
                                            '导出',
                                          ),
                                        ),
                                        PopupMenuItem<String>(
                                          key: ValueKey(
                                            'source-action-explore-${s.key}',
                                          ),
                                          value: 'explore',
                                          enabled: s.exploreUrl.isNotEmpty,
                                          child: _menuRow(
                                            s.enabledExplore
                                                ? Icons.visibility_off_outlined
                                                : Icons.visibility_outlined,
                                            s.enabledExplore ? '禁用发现' : '启用发现',
                                          ),
                                        ),
                                        PopupMenuItem<String>(
                                          key: ValueKey(
                                            'source-action-delete-${s.key}',
                                          ),
                                          value: 'delete',
                                          child: _menuRow(
                                            Icons.delete_outline_rounded,
                                            '删除',
                                            color: scheme.error,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                  child: Text(
                    '共 ${sources.length} 个书源 · 开启后可用于书架搜索与发现',
                    textAlign: TextAlign.center,
                    style: MoliType.sans(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _menuRow(IconData icon, String label, {Color? color}) {
    return Row(
      children: [
        Icon(icon, size: 19, color: color),
        const SizedBox(width: 10),
        Text(label, style: color == null ? null : TextStyle(color: color)),
      ],
    );
  }

  Widget _tag(BuildContext context, String text) {
    final semantic = MoliSemanticColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: semantic.accentSoft,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: MoliType.sans(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: semantic.accent,
        ),
      ),
    );
  }
}

class _BookSourceExportSheet extends StatelessWidget {
  const _BookSourceExportSheet({required this.source});

  final BookSource source;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 8, 22, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '导出书源',
              textAlign: TextAlign.center,
              style: MoliType.serif(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              '「${source.bookSourceName}」',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: MoliType.sans(
                fontSize: 13,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            _ExportOption(
              key: const ValueKey('source-export-network'),
              icon: Icons.cloud_upload_outlined,
              title: '网络导出',
              subtitle: '自动复制书源 JSON，可直接粘贴发送',
              onTap: () =>
                  Navigator.of(context).pop(BookSourceExportTarget.network),
            ),
            const SizedBox(height: 10),
            _ExportOption(
              key: const ValueKey('source-export-local'),
              icon: Icons.save_alt_rounded,
              title: '本地导出',
              subtitle: '选择一个位置，保存为 JSON 文件',
              onTap: () =>
                  Navigator.of(context).pop(BookSourceExportTarget.local),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExportOption extends StatelessWidget {
  const _ExportOption({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: MoliSemanticColors.of(context).card,
      shape: RoundedRectangleBorder(
        borderRadius: MoliRadius.mediumBorder,
        side: BorderSide(color: MoliSemanticColors.of(context).hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Row(
            children: [
              Icon(icon, color: scheme.primary, size: 24),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: MoliType.sans(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: MoliType.sans(
                        fontSize: 12,
                        height: 1.45,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}
