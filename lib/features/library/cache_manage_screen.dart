import 'dart:io' show Directory;

import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import '../../widgets/moli_spinner.dart';
import '../extensions/extension_models.dart' show normalizeExtensionContentType;
import '../extensions/extension_store.dart' show ExtensionStore;

/// 缓存管理（batch172）：设置入口。全部/小说/漫画/音频/视频
/// 分类列表，每本可展开看已缓存章节目录，可单本/整类清理。
/// 清理只清章节正文缓存与漫画落盘图，目录、进度、书签、
/// 划线保留，下次打开重新拉取；本地书正文即本体，不可清理。
class CacheManagePage extends StatefulWidget {
  const CacheManagePage({
    super.key,
    required this.repository,
    this.comicCacheDirProvider,
  });

  final LibraryRepository repository;

  /// 漫画图片缓存目录（测试注入；缺省应用支持目录）。
  final Future<Directory> Function()? comicCacheDirProvider;

  @override
  State<CacheManagePage> createState() => _CacheManagePageState();
}

class _CacheEntry {
  const _CacheEntry({
    required this.book,
    required this.type,
    required this.onShelf,
    required this.total,
    required this.cached,
    required this.bytes,
    this.imageByChapter = const {},
    this.imageOtherBytes = 0,
  });

  final Book book;

  /// book/comic/audio/video；判不出为 book。
  final String type;
  final bool onShelf;
  final int total;
  final int cached;
  final int bytes;

  /// 漫画落盘图按章字节（目录下标 -> 字节），逐章明细用。
  final Map<int, int> imageByChapter;

  /// 解析不出章号的图片文件字节，明细单列一行对账。
  final int imageOtherBytes;

  bool get isExtension => book.format == 'extension';
}

const _categories = <(String, String)>[
  ('all', '全部'),
  ('book', '小说'),
  ('comic', '漫画'),
  ('audio', '音频'),
  ('video', '视频'),
];

String _typeLabel(String type) => switch (type) {
  'comic' => '漫画',
  'audio' => '音频',
  'video' => '视频',
  _ => '小说',
};

String _localType(String format) => switch (format.toLowerCase()) {
  'comic' ||
  'cbz' ||
  'zip' ||
  'jpg' ||
  'jpeg' ||
  'png' ||
  'webp' ||
  'gif' ||
  'bmp' ||
  'avif' => 'comic',
  'audio' ||
  'mp3' ||
  'm4a' ||
  'm4b' ||
  'aac' ||
  'ogg' ||
  'opus' ||
  'flac' ||
  'wav' ||
  'amr' => 'audio',
  'video' ||
  'mp4' ||
  'm4v' ||
  'webm' ||
  'mkv' ||
  'mov' ||
  'ts' ||
  '3gp' ||
  'm3u8' => 'video',
  _ => 'book',
};

String formatCacheBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

class _CacheManagePageState extends State<CacheManagePage> {
  List<_CacheEntry> _entries = const [];
  bool _loading = true;
  String _category = 'all';
  String? _expandedId;
  List<({int idx, String title, int bytes})> _expandedChapters = const [];
  bool _clearing = false;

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

  ExtensionStore get _store => ExtensionStore(
    widget.repository,
    comicCacheDirProvider: widget.comicCacheDirProvider,
  );

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final stats = await widget.repository.bookCacheStats();
    final store = _store;
    // 每本并行查类型/图片目录，书多时不串行等。
    final loaded = await Future.wait([
      for (final stat in stats) _loadEntry(store, stat),
    ]);
    final entries = [for (final e in loaded) ?e]
      ..sort((a, b) => b.bytes.compareTo(a.bytes));
    if (!mounted) return;
    _entries = entries;
    _loading = false;
    _entranceGate.request(_rebuild);
  }

  Future<_CacheEntry?> _loadEntry(
    ExtensionStore store,
    ({Book book, int total, int cached, int bytes}) stat,
  ) async {
    final book = stat.book;
    var bytes = stat.bytes;
    var cached = stat.cached;
    String type;
    var onShelf = true;
    var imageByChapter = const <int, int>{};
    var imageOtherBytes = 0;
    if (book.format == 'extension') {
      type =
          normalizeExtensionContentType(await store.bookType(book.id)) ??
          'book';
      onShelf =
          await widget.repository.getSetting('ext_shelf:${book.id}') != '0';
      // 不只漫画类型才查图片：类型未定型/已变更时落盘图仍在，
      // 不查总数就对不上、清理也清不掉。
      final images = await store.comicCacheBytesByChapter(book.id);
      if (images.total > 0) {
        bytes += images.total;
        imageByChapter = images.byChapter;
        imageOtherBytes = images.otherBytes;
        // 已缓存章数 = 有正文缓存的章 ∪ 有图片的章，与展开
        // 明细行数一致。
        final blocksCached = await widget.repository.cachedChapters(book.id);
        cached = <int>{
          for (final c in blocksCached) c.idx,
          ...images.byChapter.keys,
        }.length;
      }
    } else {
      type = _localType(book.format);
    }
    if (cached <= 0 && bytes <= 0) return null;
    return _CacheEntry(
      book: book,
      type: type,
      onShelf: onShelf,
      total: stat.total,
      cached: cached,
      bytes: bytes,
      imageByChapter: imageByChapter,
      imageOtherBytes: imageOtherBytes,
    );
  }

  List<_CacheEntry> get _visible => _category == 'all'
      ? _entries
      : [
          for (final e in _entries)
            if (e.type == _category) e,
        ];

  Future<void> _toggleExpand(_CacheEntry entry) async {
    if (_expandedId == entry.book.id) {
      setState(() => _expandedId = null);
      return;
    }
    // 逐章真实大小（batch176）：章节缓存字节 + 该章漫画图片
    // 字节。漫画要连未缓存正文的章一起取标题（图片可能先于
    // 正文落盘/正文已被清），目录里没有的章号与解析不出的
    // 文件单列「其它图片缓存」，明细合计恒等于书目总数。
    final hasImages =
        entry.imageByChapter.isNotEmpty || entry.imageOtherBytes > 0;
    final chapters = await widget.repository.cachedChapters(
      entry.book.id,
      includeEmpty: hasImages,
    );
    final rows = <({int idx, String title, int bytes})>[];
    final seen = <int>{};
    for (final chapter in chapters) {
      seen.add(chapter.idx);
      final bytes = chapter.bytes + (entry.imageByChapter[chapter.idx] ?? 0);
      if (bytes > 0) {
        rows.add((idx: chapter.idx, title: chapter.title, bytes: bytes));
      }
    }
    var other = entry.imageOtherBytes;
    for (final e in entry.imageByChapter.entries) {
      if (!seen.contains(e.key)) other += e.value;
    }
    if (other > 0) {
      rows.add((idx: -1, title: '其它图片缓存', bytes: other));
    }
    if (!mounted) return;
    setState(() {
      _expandedId = entry.book.id;
      _expandedChapters = rows;
    });
  }

  Future<bool> _confirm(String title, String content) async {
    final ok = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _clearEntries(List<_CacheEntry> targets, String label) async {
    final clearable = [
      for (final e in targets)
        if (e.isExtension) e,
    ];
    if (clearable.isEmpty || _clearing) return;
    final bytes = clearable.fold<int>(0, (sum, e) => sum + e.bytes);
    if (!await _confirm(
      '清理缓存',
      '清理$label的缓存（约 ${formatCacheBytes(bytes)}）？'
          '目录、进度、书签、划线保留，下次打开重新拉取。',
    )) {
      return;
    }
    if (!mounted) return;
    setState(() => _clearing = true);
    try {
      await widget.repository.clearExtensionChapterCache([
        for (final e in clearable) e.book.id,
      ]);
      for (final e in clearable) {
        await _store.clearComicCacheFor(e.book.id);
      }
      if (!mounted) return;
      setState(() => _expandedId = null);
      await _load();
      if (mounted) showMoliSnackBar(context, '缓存已清理');
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final visible = _visible;
    final totalBytes = visible.fold<int>(0, (sum, e) => sum + e.bytes);
    return MoliFloatingScaffold(
      title: '缓存管理',
      trailing: [
        MoliFloatingButton(
          key: const ValueKey('cache-clear-category'),
          icon: Icons.cleaning_services_rounded,
          tooltip: '清理当前分类缓存',
          onPressed: _clearing
              ? null
              : () => _clearEntries(
                  visible,
                  _category == 'all' ? '全部' : '「${_typeLabel(_category)}」分类',
                ),
        ),
      ],
      body: _loading
          ? const Center(child: MoliSpinner())
          : ListView(
              padding: EdgeInsets.fromLTRB(
                18,
                MoliFloatingScaffold.topPadding(context) + 6,
                18,
                MoliFloatingScaffold.bottomPadding(context),
              ),
              children: [
                _categoryRow(scheme),
                const SizedBox(height: 12),
                Text(
                  '共 ${visible.length} 本 · ${formatCacheBytes(totalBytes)}',
                  key: const ValueKey('cache-summary'),
                  style: MoliType.sans(
                    fontSize: 13,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                if (visible.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 80),
                    child: Center(child: Text('这个分类还没有缓存')),
                  )
                else
                  for (final entry in visible) ...[
                    _entryCard(scheme, entry),
                    const SizedBox(height: 10),
                  ],
              ],
            ),
    );
  }

  Widget _categoryRow(ColorScheme scheme) {
    return Row(
      children: [
        for (final (key, label) in _categories) ...[
          if (key != 'all') const SizedBox(width: 8),
          Expanded(
            child: GestureDetector(
              key: ValueKey('cache-category-$key'),
              onTap: () => setState(() {
                _category = key;
                _expandedId = null;
              }),
              child: Container(
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _category == key
                      ? scheme.primary
                      : scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  label,
                  style: MoliType.sans(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: _category == key
                        ? scheme.onPrimary
                        : scheme.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _entryCard(ColorScheme scheme, _CacheEntry entry) {
    final expanded = _expandedId == entry.book.id;
    return Container(
      key: ValueKey('cache-entry-${entry.book.id}'),
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _toggleExpand(entry),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: MoliType.sans(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${_typeLabel(entry.type)} · '
                        '${entry.isExtension ? (entry.onShelf ? '在宝藏' : '未加入宝藏') : '本地文件'} · '
                        '已缓存 ${entry.cached}/${entry.total} 章 · '
                        '${formatCacheBytes(entry.bytes)}',
                        style: MoliType.sans(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              IconButton(
                key: ValueKey('cache-expand-${entry.book.id}'),
                icon: Icon(
                  expanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                ),
                tooltip: '已缓存章节',
                onPressed: () => _toggleExpand(entry),
              ),
              if (entry.isExtension)
                IconButton(
                  key: ValueKey('cache-clear-${entry.book.id}'),
                  icon: const Icon(Icons.delete_outline_rounded),
                  tooltip: '清理这本的缓存',
                  onPressed: _clearing
                      ? null
                      : () => _clearEntries([entry], '「${entry.book.title}」'),
                ),
            ],
          ),
          if (expanded) ...[
            const SizedBox(height: 8),
            if (_expandedChapters.isEmpty)
              Text(
                '没有已缓存章节',
                style: MoliType.sans(
                  fontSize: 13,
                  color: scheme.onSurfaceVariant,
                ),
              )
            else
              for (final chapter in _expandedChapters)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          chapter.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: MoliType.sans(
                            fontSize: 13,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      Text(
                        formatCacheBytes(chapter.bytes),
                        style: MoliType.sans(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
            if (_expandedChapters.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '合计',
                        style: MoliType.sans(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    Text(
                      formatCacheBytes(
                        _expandedChapters.fold<int>(
                          0,
                          (sum, c) => sum + c.bytes,
                        ),
                      ),
                      key: ValueKey('cache-expanded-total-${entry.book.id}'),
                      style: MoliType.sans(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
