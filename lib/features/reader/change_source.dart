import 'package:flutter/material.dart';

import '../../data/library_repository.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_spinner.dart';
import '../extensions/extension_aggregate.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_store.dart';

/// 阅读器换源（batch87）：跨书籍扩展搜同名同作者的同一本书，
/// 选定后把书架成员资格、阅读进度（按章节标题/章号对齐）、
/// 书签与划线迁到新来源，旧来源记录删除，书架只留一本。
/// 本地书无来源可换，入口处明确提示。

class ChangeSourceCandidate {
  const ChangeSourceCandidate({
    required this.extension,
    required this.item,
    required this.isCurrent,
  });

  final InstalledExtension extension;
  final ExtensionItem item;
  final bool isCurrent;

  String get bookId => ExtensionStore.shelfBookId(extension.config.id, item.id);
}

/// 从扩展书 bookId（ext:extensionId:itemId，extensionId
/// 不含冒号、itemId 可含）解析当前来源。
({String extensionId, String itemId})? parseExtensionBookId(String bookId) {
  if (!bookId.startsWith('ext:')) return null;
  final rest = bookId.substring(4);
  final colon = rest.indexOf(':');
  if (colon <= 0 || colon == rest.length - 1) return null;
  return (
    extensionId: rest.substring(0, colon),
    itemId: rest.substring(colon + 1),
  );
}

/// 候选第三行「最新 …」文案（batch95）：取扩展返回的最新章节
/// （item.latest 已归一化 latestChapter/lastChapter 等别名），
/// 不从目录最后一章推导（倒序目录/卷名会取错）。
/// 扩展自带「最新/更新至」前缀时不重复拼；latest 被扩展挪作
/// 评分/下载量/全N集等非章节文案时原样显示、不冒充最新章节。
String? changeSourceLatestLabel(ExtensionItem item) {
  var latest = item.latest?.trim() ?? '';
  if (latest.isEmpty) return null;
  final prefix = RegExp(r'^(最新更新至|最新章节|最新更新|最新|已更新至|更新至|更新到)\s*[：:]?\s*');
  while (prefix.hasMatch(latest)) {
    latest = latest.replaceFirst(prefix, '').trim();
  }
  if (latest.isEmpty) return null;
  final nonChapter =
      RegExp(r'^\d+(\.\d+)?\s*分$').hasMatch(latest) || // 评分，如 8.5分
      RegExp(r'^[全共]\s*\d+\s*[集章话回](完|结)?$').hasMatch(latest) ||
      RegExp(r'^\d+$').hasMatch(latest) ||
      latest.contains('下载量') ||
      latest.contains('评分') ||
      latest.contains('阅读量') ||
      latest.contains('播放量');
  return nonChapter ? latest : '最新 $latest';
}

bool _sameAuthor(String? a, String? b) {
  final na = normalizeAggregateText(a ?? '');
  final nb = normalizeAggregateText(b ?? '');
  if (na.isEmpty || nb.isEmpty) return true; // 缺作者不排除
  return na == nb || na.contains(nb) || nb.contains(na);
}

/// 跨已启用书籍扩展聚合搜索同书候选：书名规范化全等 +
/// 作者不冲突；谁先返回谁先出（[onUpdate] 流式回调）。
/// 当前来源保留在列表并标记，不可点选。
Future<List<ChangeSourceCandidate>> searchChangeSources(
  ExtensionStore store, {
  required String title,
  required String? author,
  required String currentExtensionId,
  required String currentItemId,

  /// 只搜同类型扩展（书籍换书籍、漫画换漫画）。
  String type = 'book',
  void Function(List<ChangeSourceCandidate> candidates, int pending)? onUpdate,
  void Function(String extensionName, Object error)? onError,
}) async {
  final bookExtIds = {
    for (final e in await store.list())
      if (e.enabled && (e.config.type == type || e.config.type == 'aggregate'))
        e.config.id,
  };
  final wantedTitle = normalizeAggregateText(title);
  List<ChangeSourceCandidate> flatten(List<AggregateEntry> entries) {
    final out = <ChangeSourceCandidate>[];
    final seen = <String>{};
    for (final entry in entries) {
      for (final source in entry.sources) {
        if (normalizeAggregateText(source.item.title) != wantedTitle) {
          continue;
        }
        if (!_sameAuthor(author, source.item.author)) continue;
        // 聚合扩展候选按条目有效类型过滤，避免同名视频换进书籍。
        if (ExtensionStore.effectiveBookType(source.extension, source.item) !=
            type) {
          continue;
        }
        final candidate = ChangeSourceCandidate(
          extension: source.extension,
          item: source.item,
          isCurrent:
              source.extension.config.id == currentExtensionId &&
              source.item.id == currentItemId,
        );
        if (seen.add(candidate.bookId)) out.add(candidate);
      }
    }
    // 作者全等靠前，当前来源垫底（只是标记，不参与选择）。
    out.sort((a, b) {
      if (a.isCurrent != b.isCurrent) return a.isCurrent ? 1 : -1;
      final ea =
          normalizeAggregateText(a.item.author ?? '') ==
          normalizeAggregateText(author ?? '');
      final eb =
          normalizeAggregateText(b.item.author ?? '') ==
          normalizeAggregateText(author ?? '');
      if (ea != eb) return ea ? -1 : 1;
      return 0;
    });
    return out;
  }

  final entries = await store.aggregateSearch(
    title,
    1,
    onlyExtensionIds: bookExtIds,
    onUpdate: (entries, pending) => onUpdate?.call(flatten(entries), pending),
    onError: onError,
  );
  return flatten(entries);
}

final _chapterNumberPattern = RegExp(r'第\s*([0-9]+)\s*[章节回]');

int? _chapterNumber(String title) {
  final match = _chapterNumberPattern.firstMatch(title);
  if (match != null) return int.tryParse(match.group(1)!);
  final leading = RegExp(r'^\s*([0-9]+)[\s.、:：]').firstMatch(title);
  return leading == null ? null : int.tryParse(leading.group(1)!);
}

/// 新目录里与旧章节对应的下标：先规范化标题全等，再按
/// 「第N章」章号对齐，最后按旧下标钳制。跳过卷标题行。
int matchChapterIndex({
  required String oldTitle,
  required int oldIndex,
  required List<ExtensionChapter> chapters,
}) {
  if (chapters.isEmpty) return 0;
  final wanted = normalizeAggregateText(oldTitle);
  if (wanted.isNotEmpty) {
    for (var i = 0; i < chapters.length; i++) {
      if (!chapters[i].isVolume &&
          normalizeAggregateText(chapters[i].title) == wanted) {
        return i;
      }
    }
  }
  final number = _chapterNumber(oldTitle);
  if (number != null) {
    for (var i = 0; i < chapters.length; i++) {
      if (!chapters[i].isVolume &&
          _chapterNumber(chapters[i].title) == number) {
        return i;
      }
    }
  }
  var index = oldIndex.clamp(0, chapters.length - 1);
  while (index < chapters.length - 1 && chapters[index].isVolume) {
    index++;
  }
  return index;
}

/// 执行换源：拉新来源详情+目录建记录（书架成员资格沿用旧
/// 书），迁移进度/书签/划线，删旧记录。返回新 bookId 与
/// 对齐后的章节下标。任一步失败抛错，旧书原样保留
/// （删除只在迁移全部完成后发生）。
Future<({String bookId, int chapterIndex})> switchBookSource({
  required ExtensionStore store,
  required LibraryRepository repository,
  required Book oldBook,
  required ChangeSourceCandidate candidate,
  required int currentChapterIndex,
  required String currentChapterTitle,
}) async {
  final current = parseExtensionBookId(oldBook.id);
  if (current == null) {
    throw StateError('本地书籍不能换源');
  }
  final detail = await store.getDetail(candidate.extension, candidate.item);
  final chapters = await store.getChaptersLazy(candidate.extension, detail);
  final readable = chapters.where((c) => !c.isVolume).toList();
  if (readable.isEmpty) {
    throw StateError('「${candidate.extension.config.name}」目录为空，换源取消');
  }
  final chapterIndex = matchChapterIndex(
    oldTitle: currentChapterTitle,
    oldIndex: currentChapterIndex,
    chapters: chapters,
  );
  final wasOnShelf = await store.isOnShelf(current.extensionId, current.itemId);
  final newBookId = wasOnShelf
      ? await store.addToShelf(candidate.extension, detail, chapters)
      : await store.ensurePreviewBook(candidate.extension, detail, chapters);
  if (newBookId == oldBook.id) {
    return (bookId: newBookId, chapterIndex: chapterIndex);
  }

  // 迁移：进度按对齐章节，书签/划线按旧章标题逐条对齐。
  final oldMetas = await repository.getChapterMetas(oldBook.id);
  String titleAt(int index) =>
      index >= 0 && index < oldMetas.length ? oldMetas[index].title : '';
  int remap(int oldIndex) => matchChapterIndex(
    oldTitle: titleAt(oldIndex),
    oldIndex: oldIndex,
    chapters: chapters,
  );

  final progress = await repository.getProgress(oldBook.id);
  await repository.saveProgress(
    bookId: newBookId,
    chapterIndex: chapterIndex,
    blockIndex: 0,
    charOffset: 0,
    percent: chapters.length <= 1 ? 0 : chapterIndex / (chapters.length - 1),
    finished: progress?.finished ?? false,
  );
  // 视频进度 locator 跟随换源（batch287）：不带过去的话
  // 新书继续播放只剩下标，目录再变就漂移错集。
  if (chapterIndex >= 0 && chapterIndex < chapters.length) {
    await repository.setSetting(
      'video_progress_locator:$newBookId',
      chapters[chapterIndex].id,
    );
  }
  for (final bookmark in await repository.listBookmarks(oldBook.id)) {
    final index = remap(bookmark.chapterIndex);
    await repository.addBookmark(
      bookId: newBookId,
      chapterIndex: index,
      blockIndex: bookmark.blockIndex,
      charOffset: bookmark.charOffset,
      chapterTitle: chapters[index].title,
      excerpt: bookmark.excerpt,
    );
  }
  for (final highlight in await repository.listHighlights(oldBook.id)) {
    await repository.addHighlight(
      bookId: newBookId,
      chapterIndex: remap(highlight.chapterIndex),
      blockIndex: highlight.blockIndex,
      startOffset: highlight.startOffset,
      endOffset: highlight.endOffset,
      excerpt: highlight.excerpt,
      colorArgb: highlight.colorArgb,
      note: highlight.note,
      endBlockIndex: highlight.endBlockIndex,
    );
  }
  await repository.touchBook(newBookId);
  await repository.deleteBook(oldBook.id);
  if (candidate.extension.config.type == 'comic') {
    await store.clearComicImageCache(oldBook.id);
  }
  return (bookId: newBookId, chapterIndex: chapterIndex);
}

/// 换源抽屉：流式列出各扩展的同书来源，点选即切换，
/// 成功 pop 回 (bookId, chapterIndex)；失败原位报错可重试。
Future<({String bookId, int chapterIndex, ChangeSourceCandidate candidate})?>
showChangeSourceSheet(
  BuildContext context, {
  required ExtensionStore store,
  required LibraryRepository repository,
  required Book book,
  required int currentChapterIndex,
  required String currentChapterTitle,
  String type = 'book',
}) {
  return showMoliSheet<
    ({String bookId, int chapterIndex, ChangeSourceCandidate candidate})
  >(
    context: context,
    builder: (_) => _ChangeSourceSheet(
      store: store,
      repository: repository,
      book: book,
      currentChapterIndex: currentChapterIndex,
      currentChapterTitle: currentChapterTitle,
      type: type,
    ),
  );
}

class _ChangeSourceSheet extends StatefulWidget {
  const _ChangeSourceSheet({
    required this.store,
    required this.repository,
    required this.book,
    required this.currentChapterIndex,
    required this.currentChapterTitle,
    required this.type,
  });

  final ExtensionStore store;
  final LibraryRepository repository;
  final Book book;
  final int currentChapterIndex;
  final String currentChapterTitle;
  final String type;

  @override
  State<_ChangeSourceSheet> createState() => _ChangeSourceSheetState();
}

class _ChangeSourceSheetState extends State<_ChangeSourceSheet> {
  List<ChangeSourceCandidate> _candidates = const [];
  int _pending = -1; // -1 未开始，0 搜索完成
  final List<String> _errors = [];
  String? _switchingId;
  String? _switchError;

  /// batch243：抽屉入场期快源多次返回只存不重建，落定统一刷。
  final _entranceGate = EntranceRebuildGate();

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entranceGate.arm(context, _rebuild);
  }

  @override
  void initState() {
    super.initState();
    _search();
  }

  Future<void> _search() async {
    final current = parseExtensionBookId(widget.book.id);
    if (current == null) return;
    // 首进 initState 调用：直接赋值，首帧即搜索态；
    // 重搜时已落定，request 立即重建。
    _pending = 1;
    _errors.clear();
    _switchError = null;
    _entranceGate.request(_rebuild);
    try {
      final result = await searchChangeSources(
        widget.store,
        title: widget.book.title,
        author: widget.book.author,
        currentExtensionId: current.extensionId,
        currentItemId: current.itemId,
        type: widget.type,
        onUpdate: (candidates, pending) {
          if (!mounted) return;
          _candidates = candidates;
          _pending = pending;
          _entranceGate.request(_rebuild);
        },
        onError: (name, error) {
          if (!mounted) return;
          _errors.add('$name：$error');
          _entranceGate.request(_rebuild);
        },
      );
      if (!mounted) return;
      _candidates = result;
      _pending = 0;
      _entranceGate.request(_rebuild);
    } catch (e) {
      if (!mounted) return;
      _pending = 0;
      _errors.add('$e');
      _entranceGate.request(_rebuild);
    }
  }

  Future<void> _switch(ChangeSourceCandidate candidate) async {
    if (candidate.isCurrent || _switchingId != null) return;
    setState(() {
      _switchingId = candidate.bookId;
      _switchError = null;
    });
    try {
      final result = await switchBookSource(
        store: widget.store,
        repository: widget.repository,
        oldBook: widget.book,
        candidate: candidate,
        currentChapterIndex: widget.currentChapterIndex,
        currentChapterTitle: widget.currentChapterTitle,
      );
      if (!mounted) return;
      Navigator.of(context).pop((
        bookId: result.bookId,
        chapterIndex: result.chapterIndex,
        candidate: candidate,
      ));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _switchingId = null;
        _switchError = '换源失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final searching = _pending > 0;
    final others = _candidates.where((c) => !c.isCurrent).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '换源',
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            searching
                ? '正在各扩展搜索《${widget.book.title}》…'
                : others == 0
                ? '其它扩展没有找到《${widget.book.title}》'
                : '找到 $others 个其它来源，进度与书签会一并迁移',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (_switchError != null) ...[
            const SizedBox(height: 8),
            Text(
              _switchError!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ],
          const SizedBox(height: 12),
          if (_candidates.isEmpty && searching)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(child: MoliPageSpinner()),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _candidates.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final candidate = _candidates[index];
                  final switching = _switchingId == candidate.bookId;
                  final author = candidate.item.author?.trim() ?? '';
                  final latest = changeSourceLatestLabel(candidate.item);
                  final enabled = !candidate.isCurrent && _switchingId == null;
                  return InkWell(
                    key: ValueKey('change-source-${candidate.bookId}'),
                    onTap: enabled ? () => _switch(candidate) : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              Icons.swap_horiz_rounded,
                              color: theme.colorScheme.onPrimaryContainer,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // 名字：长名左右滑，不省略。
                                _HScrollText(
                                  candidate.item.title,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                // 作者 · 扩展名：长了同样左右滑。
                                _HScrollText(
                                  [
                                    if (author.isNotEmpty) author,
                                    candidate.extension.config.name,
                                  ].join(' · '),
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                if (latest != null) ...[
                                  const SizedBox(height: 3),
                                  // 最新章节名：长了左右滑，不省略。
                                  _HScrollText(
                                    latest,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (candidate.isCurrent)
                            const Chip(
                              label: Text('当前来源'),
                              visualDensity: VisualDensity.compact,
                            )
                          else if (switching)
                            const SizedBox(
                              width: 22,
                              height: 22,
                              child: MoliPageSpinner(),
                            )
                          else
                            Icon(
                              Icons.chevron_right_rounded,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          if (_errors.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final error in _errors)
              Text(
                error,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
          ],
          if (!searching)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _switchingId == null ? _search : null,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('重新搜索'),
              ),
            ),
        ],
      ),
    );
  }
}

/// 单行长文本：超出宽度可左右滑动看全，不出现省略号。
class _HScrollText extends StatelessWidget {
  const _HScrollText(this.text, {this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Text(text, style: style, softWrap: false, maxLines: 1),
    );
  }
}
