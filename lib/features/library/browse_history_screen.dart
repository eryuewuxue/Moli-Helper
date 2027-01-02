import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../data/browse_history.dart';
import '../../data/library_repository.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_loading.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_spinner.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_cover_image.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_store.dart';
import '../reader/comic_reader_screen.dart' show ReaderContainer;
import 'library_controller.dart';

/// 浏览记录（batch170）：所有浏览都在，包括未加入宝藏的
/// 扩展预览。入口在我的页工具图标左边。点按直接进容器
/// （batch211：按进度章节续读/续播，无进度进第一章/集，
/// 不经详情页；扩展预览缓存已被每日清理删掉时凭记录条目
/// 重建后进容器），长按删除单条，右上角清空全部。
class BrowseHistoryPage extends StatefulWidget {
  const BrowseHistoryPage({super.key, required this.controller});

  final LibraryController controller;

  @override
  State<BrowseHistoryPage> createState() => _BrowseHistoryPageState();
}

class _BrowseHistoryPageState extends State<BrowseHistoryPage> {
  List<BrowseHistoryEntry>? _entries;
  Set<String> _onShelfKeys = const {};
  Map<int, Uint8List> _coverBytes = const {};
  Map<String, ExtensionImageDecrypt?> _extDecrypts = const {};

  /// batch243：入场转场期晚到数据只存不重建，落定统一刷。
  final _entranceGate = EntranceRebuildGate();

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entranceGate.arm(context, _rebuild);
  }

  LibraryRepository get _repository => widget.controller.repository;
  BrowseHistoryStore get _store => BrowseHistoryStore(_repository);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    var entries = await _store.list();
    // 已有记录补封面（batch208）：缺封面的从书籍记录封面
    // 资产 / ext_item 条目 JSON 补回并落盘；扩展+加密封面
    // 补解密声明。详情页有封面、浏览列表没有的多半在此。
    var backfilled = false;
    for (final entry in entries) {
      final hasCover =
          (entry.coverUrl?.trim().isNotEmpty ?? false) ||
          entry.coverAssetId != null;
      if (hasCover && entry.coverDecrypt != null) continue;
      String? coverUrl = entry.coverUrl;
      int? coverAssetId = entry.coverAssetId;
      Map<String, dynamic>? decrypt = entry.coverDecrypt;
      Map<String, dynamic>? itemJson = entry.itemJson;
      if (itemJson != null) {
        coverUrl ??= extensionCoverOf(itemJson);
        decrypt ??= extensionCoverDecryptOf(itemJson)?.toJson();
      }
      final book = await _repository.getBook(entry.key);
      if (book != null) {
        coverAssetId ??= book.coverAssetId;
        if (itemJson == null && book.format == 'extension') {
          try {
            final raw = await _repository.getSetting('ext_item:${entry.key}');
            if (raw != null && raw.isNotEmpty) {
              final decoded = jsonDecode(raw);
              if (decoded is Map) {
                itemJson = decoded.cast<String, dynamic>();
                coverUrl ??= extensionCoverOf(itemJson);
                decrypt ??= extensionCoverDecryptOf(itemJson)?.toJson();
              }
            }
          } catch (_) {}
        }
      }
      if (coverUrl != entry.coverUrl ||
          coverAssetId != entry.coverAssetId ||
          decrypt != entry.coverDecrypt ||
          itemJson != entry.itemJson) {
        backfilled = true;
        await _store.backfillCover(
          entry.key,
          coverUrl: coverUrl,
          coverAssetId: coverAssetId,
          coverDecrypt: decrypt,
          itemJson: itemJson,
        );
      }
    }
    if (backfilled) entries = await _store.list();
    // 本地/入架封面资产字节（此前存了 coverAssetId 却不显示）。
    final assetIds = {
      for (final e in entries)
        if (e.coverAssetId != null) e.coverAssetId!,
    };
    final coverBytes = assetIds.isEmpty
        ? const <int, Uint8List>{}
        : await _repository.getAssetBytesForIds(assetIds);
    // 扩展 config 级图片解密（one 等）：旧记录没存声明时兜底。
    final extDecrypts = <String, ExtensionImageDecrypt?>{};
    try {
      ExtensionStore store;
      try {
        store = Provider.of<ExtensionStore>(context, listen: false);
      } catch (_) {
        store = ExtensionStore(_repository);
      }
      for (final ext in await store.list()) {
        extDecrypts[ext.config.id] = ext.config.imageDecrypt;
      }
    } catch (_) {}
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
    _entries = entries;
    _onShelfKeys = onShelf;
    _coverBytes = coverBytes;
    _extDecrypts = extDecrypts;
    _entranceGate.request(_rebuild);
  }

  Future<void> _open(BrowseHistoryEntry entry) async {
    final book = await _repository.getBook(entry.key);
    if (!mounted) return;
    if (book != null) {
      await _openContainer(book);
      await _load();
      return;
    }
    // 记录已清（每日清理预览）：凭条目重建预览记录后进容器，
    // 占位页加载圈等待，不卡在浏览记录页。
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
      final ext = installed;
      await Navigator.of(context).push<void>(
        MoliPageRoute<void>(
          builder: (_) => MoliPendingLoaderPage(
            title: entry.title,
            darkBackground:
                ext.config.type == 'comic' || ext.config.type == 'video',
            load: () async {
              final chapters = await store.getChaptersLazy(ext, item);
              if (chapters.isEmpty) throw StateError('目录还没加载出来');
              final bookId = await store.ensurePreviewBook(ext, item, chapters);
              final rebuilt = await _repository.getBook(bookId);
              if (rebuilt == null) throw StateError('打开失败');
              final progress = await _repository.getProgress(bookId);
              return ReaderContainer(
                book: rebuilt,
                repository: _repository,
                initialChapter: progress?.chapterIndex ?? 0,
                initialBlock: progress?.blockIndex,
                initialOffset: progress?.charOffset,
              );
            },
          ),
        ),
      );
      await _load();
      return;
    }
    showMoliSnackBar(context, '内容已删除，无法打开');
  }

  /// 按进度进对应容器（小说/漫画/音频/视频由容器分发）；
  /// 无进度进第一章/集。
  Future<void> _openContainer(Book book) async {
    final progress = await _repository.getProgress(book.id);
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MoliPageRoute<void>(
        builder: (_) => ReaderContainer(
          book: book,
          repository: _repository,
          initialChapter: progress?.chapterIndex ?? 0,
          initialBlock: progress?.blockIndex,
          initialOffset: progress?.charOffset,
          onReselectSource: () => widget.controller.rebindBookSource(book.id),
        ),
      ),
    );
    try {
      await widget.controller.reload(coalesce: true);
    } catch (_) {}
  }

  Future<void> _remove(BrowseHistoryEntry entry) async {
    await _store.remove(entry.key);
    // 存储规则：不在宝藏的删浏览记录后整本清，不留孤儿。
    if (entry.isExtension) {
      await ExtensionStore(_repository)
          .purgeOrphanAfterHistoryRemoved(entry.key);
    }
    await _load();
  }

  Future<void> _clearAll() async {
    final ok = await showMoliConfirmDialog(
      context,
      title: '清空浏览记录',
      content: '全部浏览记录都会删除，宝藏和进度不受影响。',
    );
    if (ok != true) return;
    final entries = _entries ?? const <BrowseHistoryEntry>[];
    await _store.clear();
    final store = ExtensionStore(_repository);
    for (final entry in entries) {
      if (entry.isExtension) {
        await store.purgeOrphanAfterHistoryRemoved(entry.key);
      }
    }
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

  Widget _coverFor(BrowseHistoryEntry entry) {
    final fallback = BookCover(
      title: entry.title,
      author: entry.author,
      seed: entry.key,
      borderRadius: BorderRadius.circular(6),
    );
    final bytes = entry.coverAssetId == null
        ? null
        : _coverBytes[entry.coverAssetId];
    if (bytes != null && bytes.isNotEmpty) {
      final isGif =
          bytes.length > 4 &&
          bytes[0] == 0x47 &&
          bytes[1] == 0x49 &&
          bytes[2] == 0x46 &&
          bytes[3] == 0x38;
      return Image.memory(
        bytes,
        fit: BoxFit.cover,
        // 动态封面不设解码尺寸，否则只剩首帧。
        cacheWidth: isGif ? null : 120,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => fallback,
      );
    }
    final itemJson = entry.itemJson;
    return ExtensionCoverImage(
      url: (entry.coverUrl?.trim().isNotEmpty ?? false)
          ? entry.coverUrl
          : (itemJson == null ? null : extensionCoverOf(itemJson)),
      decrypt:
          ExtensionImageDecrypt.tryParse(entry.coverDecrypt) ??
          (itemJson == null ? null : extensionCoverDecryptOf(itemJson)) ??
          _extDecrypts[entry.extensionId],
      // 按显示尺寸解码，列表滚动不重解码大图（GIF 除外）。
      cacheWidth: 120,
      fallback: fallback,
    );
  }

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
          ? const Center(child: MoliPageSpinner())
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
                return DecoratedBox(
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Material(
                    color: Colors.transparent,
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
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: _coverFor(entry),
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
                  ),
                );
              },
            ),
    );
  }
}
