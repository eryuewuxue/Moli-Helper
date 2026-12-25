import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import 'book_source.dart';
import 'source_entry.dart';
import 'source_explore_screen.dart';
import 'source_store.dart';

/// 书源管理：启用/停用、删除、导出，以及网络/本地导入的入口 (1.1.0).
class BookSourceManageScreen extends StatelessWidget {
  const BookSourceManageScreen({super.key});

  Future<void> _export(BuildContext context) async {
    final store = BookSourceStore.instance;
    if (store.all.isEmpty) {
      showMoliSnackBar(context, '还没有书源可以导出');
      return;
    }
    try {
      final location = await getSaveLocation(suggestedName: '茉莉书源.json');
      if (location == null) return;
      final text = store.exportJson();
      await XFile.fromData(
        Uint8List.fromList(utf8.encode(text)),
        mimeType: 'application/json',
        name: '茉莉书源.json',
      ).saveTo(location.path);
      if (context.mounted) showMoliSnackBar(context, '已导出 ${store.all.length} 个书源');
    } catch (_) {
      if (context.mounted) showMoliSnackBar(context, '书源导出失败，请重试', isError: true);
    }
  }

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
    if (context.mounted) showMoliSnackBar(context, '已删除书源「${source.bookSourceName}」');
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 8, 12, 0),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: '返回',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.arrow_back_rounded),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          '书源管理',
                          style: MoliType.serif(
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('source-manage-export'),
                        onPressed: () => _export(context),
                        icon: const Icon(Icons.ios_share_rounded, size: 18),
                        label: const Text('导出'),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonalIcon(
                          key: const ValueKey('source-manage-network'),
                          onPressed: () => openBookSourceImport(
                            context,
                            start: BookSourceImportStart.network,
                          ),
                          icon: const Icon(Icons.link_rounded, size: 18),
                          label: const Text('网络导入'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const ValueKey('source-manage-local'),
                          onPressed: () => openBookSourceImport(
                            context,
                            start: BookSourceImportStart.local,
                          ),
                          icon: const Icon(Icons.folder_open_rounded, size: 18),
                          label: const Text('本地导入'),
                        ),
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
                                Icon(
                                  Icons.auto_stories_outlined,
                                  size: 40,
                                  color: scheme.onSurfaceVariant,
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
                                  '可以从网络链接或本地 JSON 文件导入书源',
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
                          padding: const EdgeInsets.fromLTRB(18, 12, 18, 32),
                          itemCount: sources.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final s = sources[index];
                            return Container(
                              padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: scheme.outlineVariant.withValues(alpha: 0.55),
                                ),
                                color: scheme.surfaceContainerLow,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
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
                                            if (s.hasSearch) _tag(context, '搜索'),
                                            if (s.enabledExplore) _tag(context, '发现'),
                                            if (!s.enabled) _tag(context, '已停用'),
                                          ],
                                        ),
                                        if (s.enabled && s.enabledExplore) ...[
                                          const SizedBox(height: 2),
                                          TextButton.icon(
                                            key: ValueKey(
                                              'source-explore-entry-${s.key}',
                                            ),
                                            style: TextButton.styleFrom(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 2,
                                              ),
                                              minimumSize: const Size(0, 32),
                                              tapTargetSize:
                                                  MaterialTapTargetSize.shrinkWrap,
                                              visualDensity:
                                                  VisualDensity.compact,
                                            ),
                                            onPressed: () => Navigator.of(context).push(
                                              MoliPageRoute<void>(
                                                builder: (_) =>
                                                    SourceExploreScreen(source: s),
                                              ),
                                            ),
                                            icon: const Icon(
                                              Icons.travel_explore_rounded,
                                              size: 16,
                                            ),
                                            label: const Text('发现'),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  Switch(
                                    key: ValueKey('source-enable-${s.key}'),
                                    value: s.enabled,
                                    onChanged: (v) =>
                                        BookSourceStore.instance.setEnabled(s, v),
                                  ),
                                  IconButton(
                                    key: ValueKey('source-delete-${s.key}'),
                                    tooltip: '删除书源',
                                    onPressed: () => _delete(context, s),
                                    icon: Icon(
                                      Icons.delete_outline_rounded,
                                      color: scheme.error,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                  child: Text(
                    '共 ${sources.length} 个书源 · 开启后可用于书架搜索与发现',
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

  Widget _tag(BuildContext context, String text) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: MoliType.sans(fontSize: 10.5, color: scheme.onSurfaceVariant),
      ),
    );
  }
}