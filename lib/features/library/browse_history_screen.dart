import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../data/browse_history.dart';
import '../../data/library_repository.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_screens.dart' show ExtensionDetailPage;
import '../extensions/extension_store.dart';
import 'book_detail_opener.dart';
import 'library_controller.dart';

/// 浏览记录（batch170）：所有浏览都在，包括未加入宝藏的
/// 扩展预览。入口在「我的工具」。点按回详情（扩展内容
/// 即使预览缓存已被每日清理删掉，也能凭记录里的条目
/// 重新打开），长按删除单条，右上角清空全部。
class BrowseHistoryPage extends StatefulWidget {
  const BrowseHistoryPage({super.key, required this.controller});

  final LibraryController controller;

  @override
  State<BrowseHistoryPage> createState() => _BrowseHistoryPageState();
}

class _BrowseHistoryPageState extends State<BrowseHistoryPage> {
  List<BrowseHistoryEntry>? _entries;
  Set<String> _onShelfKeys = const {};

  LibraryRepository get _repository => widget.controller.repository;
  BrowseHistoryStore get _store => BrowseHistoryStore(_repository);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final entries = await _store.list();
    // 宝藏标记现查：本地书恒在宝藏，扩展看 ext_shelf 标记，
    // 无标记的旧记录按在宝藏处理（与书架列表同口径）。
    final onShelf = <String>{};
    for (final entry in entries) {
      if (!entry.isExtension) {
        onShelf.add(entry.key);
        continue;
      }
      final marker = await _repository.getSetting('ext_shelf:${entry.key}');
      if (marker != '0') onShelf.add(entry.key);
    }
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _onShelfKeys = onShelf;
    });
  }

  Future<void> _open(BrowseHistoryEntry entry) async {
    if (entry.isExtension && entry.itemJson != null) {
      ExtensionStore store;
      try {
        store = Provider.of<ExtensionStore>(context, listen: false);
      } catch (_) {
        store = ExtensionStore(_repository);
      }
      InstalledExtension? installed;
      for (final e in await store.list()) {
        if (e.config.id == entry.extensionId) {
          installed = e;
          break;
        }
      }
      final item = ExtensionItem.tryFromJson(entry.itemJson);
      if (!mounted) return;
      if (installed == null || item == null) {
        showMoliSnackBar(context, '扩展已卸载，无法打开');
        return;
      }
      await Navigator.of(context).push<void>(
        MoliPageRoute<void>(
          builder: (_) =>
              ExtensionDetailPage(extension: installed!, item: item),
        ),
      );
      await _load();
      return;
    }
    final book = await _repository.getBook(entry.key);
    if (!mounted) return;
    if (book == null) {
      showMoliSnackBar(context, '内容已删除，无法打开');
      return;
    }
    await openBookDetailPage(context, book: book, repository: _repository);
    await _load();
  }

  Future<void> _remove(BrowseHistoryEntry entry) async {
    await _store.remove(entry.key);
    await _load();
  }

  Future<void> _clearAll() async {
    final ok = await showMoliConfirmDialog(
      context,
      title: '清空浏览记录',
      content: '全部浏览记录都会删除，宝藏和进度不受影响。',
    );
    if (ok != true) return;
    await _store.clear();
    await _load();
  }

  String _timeText(int ms) {
    final time = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(time.year, time.month, time.day);
    final hm =
        '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    if (day == today) return '今天 $hm';
    if (day == today.subtract(const Duration(days: 1))) return '昨天 $hm';
    if (time.year == now.year) return '${time.month}月${time.day}日 $hm';
    return '${time.year}年${time.month}月${time.day}日';
  }

  String _typeText(String? type) => switch (type) {
    'comic' => '漫画',
    'audio' => '音频',
    'video' => '视频',
    _ => '小说',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final entries = _entries;
    return MoliFloatingScaffold(
      title: '浏览记录',
      trailing: [
        MoliFloatingButton(
          icon: Icons.delete_sweep_outlined,
          tooltip: '清空',
          onPressed: entries == null || entries.isEmpty ? null : _clearAll,
        ),
      ],
      body: entries == null
          ? const Center(child: CircularProgressIndicator())
          : entries.isEmpty
          ? Center(
              child: Text(
                '还没有浏览记录',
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
                MoliFloatingScaffold.bottomPadding(context),
              ),
              itemCount: entries.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final entry = entries[index];
                final onShelf = _onShelfKeys.contains(entry.key);
                return Material(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(18),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: ValueKey('browse-history-${entry.key}'),
                    onTap: () => unawaited(_open(entry)),
                    onLongPress: () => unawaited(_remove(entry)),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 40,
                            height: 58,
                            child:
                                entry.coverUrl != null &&
                                    entry.coverUrl!.isNotEmpty
                                ? ClipRRect(
                                    borderRadius: BorderRadius.circular(6),
                                    child: Image.network(
                                      entry.coverUrl!,
                                      fit: BoxFit.cover,
                                      // 按显示尺寸解码+无缝换图，
                                      // 列表滚动不闪不重解码大图。
                                      cacheWidth: 120,
                                      gaplessPlayback: true,
                                      errorBuilder: (_, _, _) => BookCover(
                                        title: entry.title,
                                        author: entry.author,
                                        seed: entry.key,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                    ),
                                  )
                                : BookCover(
                                    title: entry.title,
                                    author: entry.author,
                                    seed: entry.key,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  entry.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: MoliType.sans(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  [
                                    _typeText(entry.type),
                                    if (entry.author.isNotEmpty) entry.author,
                                    if (entry.sourceName != null &&
                                        entry.sourceName!.isNotEmpty)
                                      entry.sourceName!,
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: MoliType.sans(
                                    fontSize: 12.5,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${_timeText(entry.lastAt)} · '
                                  '${onShelf ? '在宝藏' : '未加入宝藏'}',
                                  style: MoliType.sans(
                                    fontSize: 12.5,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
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
  }
}
