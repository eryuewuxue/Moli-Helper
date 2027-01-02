import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../core/content_block.dart';
import '../core/volume_title.dart';
import '../features/reader/pagination.dart' show chineseSearchVariants;
import '../import/epub_parser.dart';
import '../import/epub_source_channel.dart';
import '../import/parsed_book.dart';
import 'chapter_codec.dart';
import 'database.dart';
import 'backup.dart';
import 'reading_stats.dart';

export 'backup.dart' show BackupImportMode, BackupImportResult, BookSearchHit;

export 'database.dart'
    show Book, Bookmark, Chapter, Highlight, ReadingProgressesData;

/// Drift appends `Data` to table rows whose name would otherwise clash with
/// the table class. The repository uses the shorter, natural domain name.
typedef ReadingProgress = ReadingProgressesData;

class ChapterMeta {
  const ChapterMeta({
    required this.index,
    required this.title,
    required this.wordCount,
    this.locator,
    this.kind = 'chapter',
    this.isVip = false,
    this.isPay = false,
    this.subtitle,
  });

  bool get isVolume => kind == 'volume';

  final int index;
  final String title;
  final int wordCount;

  /// EPUB container path of the chapter document, used to resolve
  /// internal link targets (`OEBPS/ch2.xhtml#note1`) to a chapter.
  final String? locator;

  /// 'chapter' or 'volume' （卷扉页， not counted as a chapter).
  final String kind;

  /// Legacy paid-chapter markers. Always false for local books; kept
  /// so the contents sheet badge code compiles unchanged.
  final bool isVip;
  final bool isPay;

  /// 目录标题下方小字（batch244）；为空不显示、不占高。
  final String? subtitle;
}

class BookShelfItem {
  const BookShelfItem({required this.book, this.progress});

  final Book book;
  final ReadingProgress? progress;

  bool get isUnread => progress == null;
  bool get isFinished => progress?.finished ?? false;
  bool get isReading => progress != null && !isFinished;
  double get fraction {
    if (progress == null) return 0;
    if (isFinished) return 1;
    return progress!.percent.clamp(0.0, 1.0);
  }
}

/// Aggregate numbers shown on the book detail page (1.0.9).
class BookDetailStats {
  const BookDetailStats({
    required this.chapterCount,
    required this.highlightCount,
    required this.noteCount,
    required this.bookmarkCount,
    this.currentChapterTitle,
  });

  /// Real chapters only; volume title pages are not counted.
  final int chapterCount;
  final int highlightCount;

  /// Highlights carrying a non-empty user note.
  final int noteCount;
  final int bookmarkCount;

  /// Title of the chapter containing the saved reading position.
  final String? currentChapterTitle;
}

/// Outcome of [LibraryRepository.reconcileBrokenBooks] (1.0.5).
class LibraryReconcileReport {
  const LibraryReconcileReport({
    required this.brokenBooksRemoved,
    required this.preservedRecords,
    required this.orphanFilesRemoved,
    this.brokenReferencesKept = 0,
  });

  final int brokenBooksRemoved;

  /// Progress/bookmark/highlight rows moved to pending records so a
  /// re-import of the same book restores them.
  final int preservedRecords;
  final int orphanFilesRemoved;

  /// Externally referenced EPUBs whose document is gone / grant
  /// revoked (1.0.6). Their rows are kept (progress and highlights
  /// intact) so the user can re-select the file and heal the book in
  /// place instead of re-importing.
  final int brokenReferencesKept;

  bool get isClean =>
      brokenBooksRemoved == 0 &&
      orphanFilesRemoved == 0 &&
      brokenReferencesKept == 0;
}

class BookmarkEntry {
  const BookmarkEntry({required this.row});

  final Bookmark row;
}

/// Parsed content for one chapter plus the (small) set of images it needs.
class LoadedChapterContent {
  const LoadedChapterContent({
    required this.blocks,
    required this.assets,
    this.fonts = const [],
    this.fixedLayout = false,
  });

  final List<ContentBlock> blocks;

  /// Image, box-background and embedded-font bytes keyed by the asset ids
  /// the blocks (and [fonts]) reference.
  final Map<int, Uint8List> assets;

  /// Embedded @font-face faces for this book; [ParsedFont.assetIndex]
  /// keys into [assets]. The reader registers them lazily per book.
  final List<ParsedFont> fonts;

  /// The EPUB declared a pre-paginated (fixed) layout; content is still
  /// reflowed, the reader only hints that layout is approximate.
  final bool fixedLayout;
}

/// app_settings keys for per-book EPUB rendering metadata. Keeping the
/// font family -> asset id mapping and the fixed-layout flag here avoids
/// a schema migration; both are written at import and removed with the
/// book.
String bookFontsSettingKey(String bookId) => 'book_fonts:$bookId';
String bookFixedLayoutSettingKey(String bookId) => 'book_fixed_layout:$bookId';

/// 多人朗读按书角色名→音色映射（batch294），删书随书清理。
String ttsCharacterVoicesSettingKey(String bookId) =>
    'tts_character_voices_v1:$bookId';

/// Single data-access layer for everything stored on the device.
///
/// Local reading only: there is intentionally no network code in
/// this layer.
class LibraryRepository {
  /// 扩展书正文现取回调（main 注入 ExtensionStore.fetchChapterText）：
  /// (bookId, chapterId) -> 正文纯文本。未注入时扩展书打开明确报错。
  static Future<String> Function(String bookId, String chapterId)?
  extensionChapterFetcher;

  /// 带段评气泡的 blocks 版回调（main 注入 fetchChapterBlocks），
  /// 存在时优先于纯文本回调。
  static Future<List<ContentBlock>> Function(String bookId, String chapterId)?
  extensionChapterBlocksFetcher;

  LibraryRepository(this.db, {EpubSourceAccess? sourceAccess})
    : sourceAccess = sourceAccess ?? const MethodChannelEpubSourceAccess();

  final AppDatabase db;

  /// External-document access for EPUBs referenced by SAF URI
  /// (1.0.6 storage governance). Injectable for tests.
  final EpubSourceAccess sourceAccess;

  final _bookLocks = <String, Future<void>>{};

  /// 会话常驻缓存（batch143）：宝藏返回重进四容器时，目录、
  /// 设置小键、已解码正文直接命中内存，不再查库/解码一遍
  /// 才出画面。写路径逐处失效；目录后台刷新经
  /// [invalidateBookSessionCache] 失效后重读。进程重启后
  /// 由落盘缓存 + 宝藏页预热重新填充。
  final _metasCache = <String, List<ChapterMeta>>{};
  final _settingCache = <String, String?>{};
  final _chapterContentCache = <String, LoadedChapterContent>{};

  void invalidateBookSessionCache(String bookId) {
    _metasCache.remove(bookId);
    _chapterContentCache.removeWhere((k, _) => k.startsWith('$bookId|'));
  }

  @visibleForTesting
  int get debugSessionCacheSize =>
      _metasCache.length + _chapterContentCache.length;

  /// Serialises operations on one book (1.0.5, item 30 / delete-race
  /// coordination with the import domain): import, pending-backup
  /// application and deletion of the same book must not interleave,
  /// or a delete racing an import can resurrect rows/files. Wrap the
  /// whole import-or-delete sequence for [bookId] in this lock.
  /// [deleteBook] already acquires it; pass `assumeLocked: true` when
  /// calling [deleteBook] from inside [withBookLock] for the same book
  /// (the lock is not re-entrant). Different books never block each
  /// other. All callers must share one repository instance.
  Future<T> withBookLock<T>(String bookId, Future<T> Function() action) async {
    final previous = _bookLocks[bookId] ?? Future<void>.value();
    final done = Completer<void>();
    _bookLocks[bookId] = done.future;
    try {
      try {
        await previous;
      } catch (_) {
        // A failed predecessor must not block the queue.
      }
      final result = await action();
      return result;
    } finally {
      done.complete();
      if (identical(_bookLocks[bookId], done.future)) {
        // The removed future is already completed above.
        _bookLocks.remove(bookId); // ignore: unawaited_futures
      }
    }
  }

  Future<Book?> getBook(String id) async {
    final query = db.select(db.books)..where((t) => t.id.equals(id));
    return query.getSingleOrNull();
  }

  Future<List<BookShelfItem>> listShelf() async {
    // 书/进度/成员标记三查并行，冷启动少两轮串行往返。
    final booksFuture = db.select(db.books).get();
    final progressFuture = db.select(db.readingProgresses).get();
    final markersFuture = (db.select(
      db.appSettings,
    )..where((t) => t.key.like('ext_shelf:%'))).get();
    final allBooks = await booksFuture;
    // 扩展书统一模型：书籍记录与书架成员资格分离。未入架预览
    // 阅读也会建记录（同一阅读/进度/书签路径），但 ext_book
    // 元数据 onShelf=false 的不进书架列表；旧元数据无该字段
    // 视为已入架（兼容历史数据）。
    final previewIds = <String>{};
    final extBooks = allBooks.where((b) => b.format == 'extension').toList();
    if (extBooks.isNotEmpty) {
      // 性能：ext_book 元数据含全部章节（一本数百 KB），返回书架
      // 时逐本 jsonDecode 只为读 onShelf 是掉帧主因之一。改读
      // 小标记键 ext_shelf:<bookId>（ExtensionStore 维护）；无标记
      // 的旧数据才解码一次并回填标记，之后不再解码。
      final markers = await markersFuture;
      final marked = <String, bool>{};
      for (final row in markers) {
        marked[row.key.substring('ext_shelf:'.length)] = row.value == '1';
      }
      for (final book in extBooks) {
        final onShelf = marked[book.id];
        if (onShelf != null) {
          if (!onShelf) previewIds.add(book.id);
          continue;
        }
        var legacyOnShelf = true;
        try {
          final raw = await getSetting('ext_book:${book.id}');
          if (raw != null) {
            final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
            legacyOnShelf = meta['onShelf'] != false;
          }
        } catch (_) {
          // 元数据损坏不隐藏书籍，避免书架凭空少书。
        }
        if (!legacyOnShelf) previewIds.add(book.id);
        await setSetting('ext_shelf:${book.id}', legacyOnShelf ? '1' : '0');
      }
    }
    final books = allBooks
        .where((b) => b.format != 'extension' || !previewIds.contains(b.id))
        .toList();
    final progress = await progressFuture;
    final byBook = {for (final p in progress) p.bookId: p};
    final items = books
        .map((b) => BookShelfItem(book: b, progress: byBook[b.id]))
        .toList();
    items.sort((a, b) {
      // 与宝藏「最近阅读」同口径：加入时间也算最近活动，
      // 刚导入未打开的内容排最前。
      int activity(BookShelfItem item) {
        final opened = item.book.lastOpenedAt ?? 0;
        return opened > item.book.addedAt ? opened : item.book.addedAt;
      }

      final byActivity = activity(b).compareTo(activity(a));
      if (byActivity != 0) return byActivity;
      return b.book.addedAt.compareTo(a.book.addedAt);
    });
    return items;
  }

  Future<List<ChapterMeta>> getChapterMetas(
    String bookId, {
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh) {
      final hit = _metasCache.remove(bookId);
      if (hit != null) {
        _metasCache[bookId] = hit; // LRU 触碰
        return hit;
      }
    }
    final query = db.selectOnly(db.chapters)
      ..addColumns([
        db.chapters.idx,
        db.chapters.title,
        db.chapters.wordCount,
        db.chapters.locator,
        db.chapters.kind,
        db.chapters.subtitle,
      ])
      ..where(db.chapters.bookId.equals(bookId))
      ..orderBy([OrderingTerm.asc(db.chapters.idx)]);
    final rows = await query.get();
    final metas = rows
        .map(
          (row) => ChapterMeta(
            index: row.read(db.chapters.idx)!,
            title: row.read(db.chapters.title)!,
            wordCount: row.read(db.chapters.wordCount)!,
            locator: row.read(db.chapters.locator),
            kind: row.read(db.chapters.kind) ?? 'chapter',
            subtitle: row.read(db.chapters.subtitle),
          ),
        )
        .toList(growable: false);
    _metasCache[bookId] = metas;
    while (_metasCache.length > 24) {
      _metasCache.remove(_metasCache.keys.first);
    }
    return metas;
  }

  /// 非卷章节数（详情页展示用，免拉全部目录行）。
  Future<int> chapterCount(String bookId) async {
    final count = db.chapters.idx.count();
    final query = db.selectOnly(db.chapters)
      ..addColumns([count])
      ..where(
        db.chapters.bookId.equals(bookId) &
            (db.chapters.kind.isNull() | db.chapters.kind.equals('chapter')),
      );
    final row = await query.getSingle();
    return row.read(count) ?? 0;
  }

  Future<Chapter?> getChapter(String bookId, int index) async {
    final query = db.select(db.chapters)
      ..where((t) => t.bookId.equals(bookId) & t.idx.equals(index));
    return query.getSingleOrNull();
  }

  /// Replaces the visible text of one chapter without changing its id,
  /// reading progress, bookmarks and highlights or the rest of the book.
  Future<void> replaceChapterContent(
    String bookId,
    int chapterIndex,
    List<ContentBlock> blocks, {
    bool preserveLocator = false,
  }) async {
    final wordCount = blocks.fold<int>(
      0,
      (sum, block) =>
          sum +
          block.text.runes
              .where((rune) => !String.fromCharCode(rune).trim().isEmpty)
              .length,
    );
    final changed =
        await (db.update(db.chapters)..where(
              (t) => t.bookId.equals(bookId) & t.idx.equals(chapterIndex),
            ))
            .write(
              ChaptersCompanion(
                blocksJson: Value(encodeStoredChapterBlocks(blocks)),
                wordCount: Value(wordCount),
                // 扩展书编辑保留 locator（batch315）：清掉后刷新/
                // 恢复原文无法再向扩展拉取，误报引擎未就绪。
                locator: preserveLocator
                    ? const Value.absent()
                    : const Value(null),
              ),
            );
    if (changed == 0) {
      throw StateError('Chapter not found');
    }
    invalidateBookSessionCache(bookId);
  }

  static List<ContentBlock> _extensionTextBlocks(String text) =>
      extensionTextToContentBlocks(text);

  /// Writes extension chapter text WITHOUT clearing the locator:
  /// [replaceChapterContent] nulls it (local edit semantics), which
  /// would make a later refresh unable to re-fetch this chapter.
  Future<void> _storeExtensionChapterText(
    String bookId,
    int chapterIndex,
    List<ContentBlock> blocks,
  ) async {
    final wordCount = blocks.fold<int>(
      0,
      (sum, block) =>
          sum +
          block.text.runes
              .where((rune) => !String.fromCharCode(rune).trim().isEmpty)
              .length,
    );
    final changed =
        await (db.update(db.chapters)..where(
              (t) => t.bookId.equals(bookId) & t.idx.equals(chapterIndex),
            ))
            .write(
              ChaptersCompanion(
                blocksJson: Value(encodeStoredChapterBlocks(blocks)),
                wordCount: Value(wordCount),
              ),
            );
    if (changed == 0) {
      throw StateError('Chapter not found');
    }
    _chapterContentCache.removeWhere((k, _) => k.startsWith('$bookId|'));
  }

  /// 写扩展章节缓存（漫画图片列表 JSON 等）不清空 locator，
  /// 清理缓存/移除书架走既有路径一并清掉。
  Future<void> storeExtensionChapterCache(
    String bookId,
    int chapterIndex,
    String payload,
    int wordCount,
  ) async {
    await (db.update(db.chapters)
          ..where((t) => t.bookId.equals(bookId) & t.idx.equals(chapterIndex)))
        .write(
          ChaptersCompanion(
            blocksJson: Value(payload),
            wordCount: Value(wordCount),
          ),
        );
    _chapterContentCache.removeWhere((k, _) => k.startsWith('$bookId|'));
    _metasCache.remove(bookId);
  }

  /// 扩展书刷新正文：重新向扩展拉取本章并落库（保留 locator，
  /// 可反复刷新）。先拉取成功才覆盖缓存；拉取失败或返回空正文
  /// 时抛错且旧缓存原样保留，不丢内容。
  Future<void> refreshExtensionChapterContent(
    Book book,
    Chapter chapter,
  ) async {
    final locator =
        chapter.locator ??
        await _recoverExtensionChapterLocator(book.id, chapter.idx);
    if (chapter.kind == 'volume') {
      // 卷行刷新 = 重取卷首图（batch108）；扩展未声明/取不到
      // 明确报错且保留旧缓存。
      final blocksFetcher = extensionChapterBlocksFetcher;
      if (blocksFetcher == null || locator == null) {
        throw StateError('卷扉页没有正文，无需刷新');
      }
      final blocks = await blocksFetcher(book.id, locator);
      if (blocks.isEmpty) {
        throw StateError('该卷未提供卷首图，已保留原卷扉页');
      }
      await _storeExtensionChapterText(book.id, chapter.idx, blocks);
      if (chapter.locator == null) {
        await _restoreChapterLocator(book.id, chapter.idx, locator);
      }
      return;
    }
    final fetcher = extensionChapterFetcher;
    if (fetcher == null) {
      throw StateError('扩展引擎未就绪，无法刷新正文');
    }
    if (locator == null) {
      throw StateError('章节标识已丢失，无法刷新正文');
    }
    final blocksFetcher = extensionChapterBlocksFetcher;
    final blocks = blocksFetcher != null
        ? await blocksFetcher(book.id, locator)
        : _extensionTextBlocks(await fetcher(book.id, locator));
    if (blocks.isEmpty ||
        (blocks.length == 1 && blocks.single.text.contains('暂无正文'))) {
      throw StateError('扩展返回空正文，已保留原正文');
    }
    await _storeExtensionChapterText(book.id, chapter.idx, blocks);
    if (chapter.locator == null) {
      await _restoreChapterLocator(book.id, chapter.idx, locator);
    }
  }

  /// 旧版编辑正文清掉 locator 的扩展章节（batch315）：按章节
  /// 序号从 ext_book 元数据目录恢复章节 id，刷新/恢复原文
  /// 不再误报引擎未就绪。元数据缺失/对不齐返回 null。
  Future<String?> _recoverExtensionChapterLocator(
    String bookId,
    int chapterIndex,
  ) async {
    try {
      final raw = await getSetting('ext_book:$bookId');
      if (raw == null) return null;
      final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
      final chapters = meta['chapters'];
      if (chapters is! List ||
          chapterIndex < 0 ||
          chapterIndex >= chapters.length) {
        return null;
      }
      final entry = chapters[chapterIndex];
      if (entry is! Map) return null;
      final id = entry['id']?.toString().trim();
      return (id == null || id.isEmpty) ? null : id;
    } catch (_) {
      return null;
    }
  }

  Future<void> _restoreChapterLocator(
    String bookId,
    int chapterIndex,
    String locator,
  ) async {
    await (db.update(db.chapters)
          ..where((t) => t.bookId.equals(bookId) & t.idx.equals(chapterIndex)))
        .write(ChaptersCompanion(locator: Value(locator)));
    invalidateBookSessionCache(bookId);
  }

  /// Loads chapter text plus only the images this chapter needs.
  ///
  /// Old (eager) books keep blocks and image blobs in SQLite. Large lazily
  /// indexed EPUBs keep only their original file and read one XHTML entry and
  /// its referenced images on demand, so opening a chapter never materialises
  /// the whole illustrated book in RAM.
  Future<LoadedChapterContent> loadChapterContent(
    Book book,
    Chapter chapter,
  ) async {
    // 会话命中直接返回已解码正文（batch143）；刷新/编辑/
    // 清缓存写路径都会失效本缓存，不顶旧正文。
    final key = '${book.id}|${chapter.idx}|${chapter.locator}|${chapter.kind}';
    final hit = _chapterContentCache.remove(key);
    if (hit != null) {
      _chapterContentCache[key] = hit;
      return hit;
    }
    final loaded = await _loadChapterContentInner(book, chapter);
    // 只缓存真正有内容的章（卷扉空页不占位）。
    if (loaded.blocks.isNotEmpty) {
      _chapterContentCache[key] = loaded;
      while (_chapterContentCache.length > 8) {
        _chapterContentCache.remove(_chapterContentCache.keys.first);
      }
    }
    return loaded;
  }

  Future<LoadedChapterContent> _loadChapterContentInner(
    Book book,
    Chapter chapter,
  ) async {
    // 卷行（kind='volume'）没有正文：只允许向扩展取卷首图
    // （batch108，store 层按声明判断、失败回空），绝不能把卷
    // id 当章节正文拉取报错整本书（batch107）。取到图落缓存，
    // 重开直接全屏；取不到出卷名扉页。有存量正文的旧合并卷章
    // （blocksJson 非空）走下方存量路径，分页拆卷扉页+正文。
    if (chapter.kind == 'volume' && chapter.blocksJson.isEmpty) {
      final blocksFetcher = extensionChapterBlocksFetcher;
      if (book.format == 'extension' &&
          blocksFetcher != null &&
          chapter.locator != null) {
        try {
          final blocks = await blocksFetcher(book.id, chapter.locator!);
          if (blocks.isNotEmpty) {
            await _storeExtensionChapterText(book.id, chapter.idx, blocks);
            final assetIds = <int>{
              for (final block in blocks) ...block.referencedAssetIds,
            };
            return LoadedChapterContent(
              blocks: blocks,
              assets: assetIds.isEmpty
                  ? const {}
                  : await getAssetBytesForIds(assetIds),
              fonts: const [],
              fixedLayout: false,
            );
          }
        } catch (_) {
          // 卷首图取图失败不挡打开：回退卷名扉页。
        }
      }
      return const LoadedChapterContent(
        blocks: [],
        assets: {},
        fonts: [],
        fixedLayout: false,
      );
    }
    if (book.format == 'extension' && chapter.blocksJson.isEmpty) {
      final fetcher = extensionChapterFetcher;
      if (fetcher == null || chapter.locator == null) {
        throw StateError('扩展引擎未就绪，无法打开正文');
      }
      final blocksFetcher = extensionChapterBlocksFetcher;
      final blocks = blocksFetcher != null
          ? await blocksFetcher(book.id, chapter.locator!)
          : _extensionTextBlocks(await fetcher(book.id, chapter.locator!));
      final effective = blocks.isEmpty
          ? const [ContentBlock.paragraph('（本章暂无正文）')]
          : blocks;
      await _storeExtensionChapterText(book.id, chapter.idx, effective);
      final assetIds = <int>{
        for (final block in effective) ...block.referencedAssetIds,
      };
      return LoadedChapterContent(
        blocks: effective,
        assets: assetIds.isEmpty
            ? const {}
            : await getAssetBytesForIds(assetIds),
        fonts: const [],
        fixedLayout: false,
      );
    }
    if (book.format == 'online') {
      // Book sources were removed and the v7 migration deletes these
      // rows; a survivor (e.g. hand-restored database) fails loudly
      // instead of treating its remote URL as a local file.
      throw StateError('在线书籍已随书源功能移除，无法打开，请删除该书');
    }
    final bool lazilyIndexed =
        chapter.blocksJson.isEmpty &&
        chapter.locator != null &&
        book.sourcePath != null;
    if (lazilyIndexed) {
      final source = book.sourcePath!;
      final locator = chapter.locator!;
      final chapterTitle = chapter.title;
      // External reference (1.0.6): the EPUB stays in the user's
      // chosen location; open a seekable fd for it and read the
      // chapter from the descriptor in place (pread, 1.0.8 —
      // never reopened by path, which Android refuses outside
      // app storage). Nothing is copied into app storage.
      ExternalSourceFd? externalFd;
      if (sourceAccess.isExternalReference(source)) {
        externalFd = await sourceAccess.openFd(source);
        if (externalFd == null || !externalFd.seekable) {
          if (externalFd != null) await sourceAccess.closeFd(externalFd.fd);
          throw const FileSystemException('原书文件已不在设备上或授权已失效，请重新选择文件恢复');
        }
      } else if (!await File(source).exists()) {
        throw const FileSystemException('原书文件已不在设备上，请重新导入');
      }
      try {
        // Unzipping + parsing a chapter (images included) synchronously
        // froze the reader mid chapter-switch; do it in a background
        // isolate. The long-lived lazy worker (1.0.11) keeps the
        // book's archive + CSS cached across chapters — a one-shot
        // Isolate.run per chapter reopened the ZIP and rescanned
        // its central directory every time. The worker dups the
        // descriptor on a cache miss, so closing our fd in the
        // finally below stays correct.
        final descriptor = externalFd?.fd;
        final byteSize = externalFd == null
            ? 0
            : (externalFd.size > book.sourceBytes
                  ? externalFd.size
                  : book.sourceBytes);
        final lazy = await readLazyEpubChapterCached(
          fd: descriptor,
          filePath: descriptor == null ? source : null,
          size: byteSize,
          cacheKey: '${book.id}|$source',
          locator: locator,
          chapterTitle: chapterTitle,
        );
        return LoadedChapterContent(
          blocks: lazy.blocks,
          assets: lazy.assets,
          fonts: lazy.fonts,
          fixedLayout: await _fixedLayoutOf(book.id),
        );
      } finally {
        if (externalFd != null) await sourceAccess.closeFd(externalFd.fd);
      }
    }
    final blocksJson = chapter.blocksJson;
    // Stored chapters may be compressed (1.0.6 chapter_codec); the
    // decompress + JSON decode of a large chapter runs in an isolate
    // so chapter switches never block a UI frame. The stored length
    // underestimates the decompressed size, hence the lower bar for
    // the compressed form.
    var blocks = blocksJson.isEmpty
        ? const <ContentBlock>[]
        : blocksJson.length >
              (isCompressedStoredChapter(blocksJson) ? 64 * 1024 : 256 * 1024)
        ? await Isolate.run(() => decodeStoredChapterBlocks(blocksJson))
        : decodeStoredChapterBlocks(blocksJson);
    // 旧缓存迁移（batch113）：卷首图曾混在卷首章正文里以
    // volumeCover 块缓存，新分页把该块归卷扉页跳过，旧缓存
    // 章节打开就「图都没了」（且没有页眉/标题背景图）。
    // 检出这种旧形态自动向扩展重拉本章并覆盖缓存；重拉
    // 失败保留旧缓存照常打开，不挡阅读。
    if (book.format == 'extension' &&
        chapter.kind != 'volume' &&
        chapter.locator != null &&
        blocks.any(
          (b) => b.type == BlockType.image && b.imageRole == 'volumeCover',
        )) {
      final blocksFetcher = extensionChapterBlocksFetcher;
      if (blocksFetcher != null) {
        try {
          final fresh = await blocksFetcher(book.id, chapter.locator!);
          if (fresh.isNotEmpty) {
            await _storeExtensionChapterText(book.id, chapter.idx, fresh);
            blocks = fresh;
          }
        } catch (_) {
          // 保留旧缓存。
        }
      }
    }
    final fonts = await _storedFontsOf(book.id);
    final ids = <int>{
      // Inline images (small avatars/emotes) are referenced from styled spans,
      // not from block.assetId; include them or eager books show alt text.
      for (final block in blocks) ...block.referencedAssetIds,
      for (final font in fonts)
        if (font.assetIndex != null) font.assetIndex!,
    };
    final assets = ids.isEmpty
        ? const <int, Uint8List>{}
        : await getAssetBytesForIds(ids);
    return LoadedChapterContent(
      blocks: blocks,
      assets: assets,
      fonts: fonts,
      fixedLayout: await _fixedLayoutOf(book.id),
    );
  }

  Future<bool> _fixedLayoutOf(String bookId) async =>
      await getSetting(bookFixedLayoutSettingKey(bookId)) == '1';

  /// Embedded-font mapping persisted at import (family -> asset id).
  /// Corrupt/absent values degrade to "no embedded fonts".
  Future<List<ParsedFont>> _storedFontsOf(String bookId) async {
    final raw = await getSetting(bookFontsSettingKey(bookId));
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final entry in decoded)
          if (entry is Map && entry['family'] is String)
            ParsedFont(
              family: entry['family'] as String,
              assetIndex: (entry['assetId'] as num?)?.toInt(),
              locator: entry['locator'] as String?,
              weight: (entry['weight'] as num?)?.toInt(),
              italic: entry['italic'] == true,
              format: entry['format'] as String?,
            ),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<ReadingProgress?> getProgress(String bookId) async {
    final query = db.select(db.readingProgresses)
      ..where((t) => t.bookId.equals(bookId));
    return query.getSingleOrNull();
  }

  Future<void> saveProgress({
    required String bookId,
    required int chapterIndex,
    required int blockIndex,
    required int charOffset,
    required double percent,
    required bool finished,
  }) async {
    await db
        .into(db.readingProgresses)
        .insertOnConflictUpdate(
          ReadingProgressesCompanion(
            bookId: Value(bookId),
            chapterIndex: Value(chapterIndex),
            blockIndex: Value(blockIndex),
            charOffset: Value(charOffset),
            percent: Value(percent.clamp(0.0, 1.0)),
            finished: Value(finished),
            updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
  }

  Future<void> touchBook(String bookId) async {
    await (db.update(db.books)..where((t) => t.id.equals(bookId))).write(
      BooksCompanion(
        lastOpenedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  Future<List<Bookmark>> listBookmarks(String bookId) async {
    final query = db.select(db.bookmarks)
      ..where((t) => t.bookId.equals(bookId))
      ..orderBy([
        (t) => OrderingTerm.desc(t.chapterIndex),
        (t) => OrderingTerm.desc(t.blockIndex),
        (t) => OrderingTerm.desc(t.charOffset),
      ]);
    return query.get();
  }

  Future<int> addBookmark({
    required String bookId,
    required int chapterIndex,
    required int blockIndex,
    required int charOffset,
    required String chapterTitle,
    required String excerpt,
  }) async {
    // Unique constraint (schema v6): bookmarking the same position
    // twice returns the existing row instead of duplicating/throwing.
    // (The insertOrIgnore return value cannot be trusted to detect
    // the ignore: SQLite reports the stale last_insert_rowid.)
    Future<Bookmark?> findExisting() =>
        (db.select(db.bookmarks)..where(
              (t) =>
                  t.bookId.equals(bookId) &
                  t.chapterIndex.equals(chapterIndex) &
                  t.blockIndex.equals(blockIndex) &
                  t.charOffset.equals(charOffset),
            ))
            .getSingleOrNull();
    final existing = await findExisting();
    if (existing != null) return existing.id;
    await db
        .into(db.bookmarks)
        .insert(
          BookmarksCompanion.insert(
            bookId: bookId,
            chapterIndex: chapterIndex,
            blockIndex: blockIndex,
            charOffset: charOffset,
            chapterTitle: chapterTitle,
            excerpt: excerpt,
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ),
          mode: InsertMode.insertOrIgnore,
        );
    return (await findExisting())!.id;
  }

  Future<List<Bookmark>> listAllBookmarks({int? limit}) async {
    final query = db.select(db.bookmarks)
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]);
    if (limit != null) query.limit(limit);
    return query.get();
  }

  Future<void> deleteBookmark(int id) async {
    await (db.delete(db.bookmarks)..where((t) => t.id.equals(id))).go();
  }

  /// 清理扩展书正文缓存：只清已缓存章节正文，书架成员、目录、
  /// 进度、书签、划线全部保留，下次打开重新拉取。本地书正文即
  /// 本体，不在此列。返回清掉的章节数。
  Future<int> clearExtensionChapterCache(List<String> bookIds) async {
    if (bookIds.isEmpty) return 0;
    final extIds = [
      for (final id in bookIds)
        if ((await getBook(id))?.format == 'extension') id,
    ];
    if (extIds.isEmpty) return 0;
    for (final id in extIds) {
      invalidateBookSessionCache(id);
    }
    return (db.update(
      db.chapters,
    )..where((t) => t.bookId.isIn(extIds) & t.blocksJson.isNotValue(''))).write(
      const ChaptersCompanion(blocksJson: Value(''), wordCount: Value(0)),
    );
  }

  /// 缓存管理统计（batch172）：每本书目录章数、已缓存章数与
  /// 章节缓存字节（blocks_json 的 UTF-8 字节合计，CAST AS BLOB
  /// 后 LENGTH 才是字节数，中文不再按 1 字符算）。只统计，不解码正文。
  Future<List<({Book book, int total, int cached, int bytes})>>
  bookCacheStats() async {
    final books = await db.select(db.books).get();
    final rows = await db
        .customSelect(
          'SELECT book_id AS bid, COUNT(*) AS total, '
          "SUM(CASE WHEN blocks_json <> '' THEN 1 ELSE 0 END) AS cached, "
          'COALESCE(SUM(LENGTH(CAST(blocks_json AS BLOB))), 0) AS bytes '
          'FROM chapters GROUP BY book_id',
        )
        .get();
    final byId = {
      for (final row in rows)
        row.read<String>('bid'): (
          total: row.read<int>('total'),
          cached: row.read<int>('cached'),
          bytes: row.read<int>('bytes'),
        ),
    };
    return [
      for (final book in books)
        (
          book: book,
          total: byId[book.id]?.total ?? 0,
          cached: byId[book.id]?.cached ?? 0,
          bytes: byId[book.id]?.bytes ?? 0,
        ),
    ];
  }

  /// 某本书已缓存的章节目录（batch172 缓存管理展开查看）。
  Future<List<({int idx, String title, int bytes})>> cachedChapters(
    String bookId, {
    bool includeEmpty = false,
  }) async {
    final rows = await db
        .customSelect(
          'SELECT idx, title, LENGTH(CAST(blocks_json AS BLOB)) AS bytes FROM chapters '
          'WHERE book_id = ?${includeEmpty ? '' : " AND blocks_json <> ''"} '
          'ORDER BY idx',
          variables: [Variable.withString(bookId)],
        )
        .get();
    return [
      for (final row in rows)
        (
          idx: row.read<int>('idx'),
          title: row.read<String>('title'),
          bytes: row.read<int>('bytes'),
        ),
    ];
  }

  /// 扩展覆盖更新后清掉该扩展全部书籍的章节缓存（batch113）：
  /// 新版扩展的正文形态（html 样式/卷首图/段评等）必须重新
  /// 拉取才生效，旧缓存不清会一直顶着旧形态（图没了/样式
  /// 没了）。书架成员、目录、进度、书签、划线全部保留。
  Future<int> clearExtensionChapterCacheForExtension(String extensionId) async {
    final prefix = 'ext:$extensionId:';
    final books = await (db.select(
      db.books,
    )..where((t) => t.format.equals('extension'))).get();
    final ids = [
      for (final book in books)
        if (book.id.startsWith(prefix)) book.id,
    ];
    return clearExtensionChapterCache(ids);
  }

  /// Deletes a book and everything attached to it. Serialised per
  /// book via [withBookLock]; pass [assumeLocked] when already inside
  /// that lock for this book.
  Future<void> deleteBook(String id, {bool assumeLocked = false}) {
    if (assumeLocked) return _deleteBook(id);
    return withBookLock(id, () => _deleteBook(id));
  }

  Future<void> _deleteBook(String id) async {
    invalidateBookSessionCache(id);
    _settingCache.removeWhere((k, _) => k.contains(id));
    final existing = await getBook(id);
    // Every cache row keyed by this book must leave with it: reading
    // time (stats_book_seconds_<id>), a prior broken marker and reader
    // pagination entries keyed by the book id.
    String? paginationJson;
    try {
      final raw = await getSetting('pagination_cache_v11');
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final kept = <String, Object?>{};
          var removed = false;
          for (final entry in decoded.entries) {
            final signature = entry.key.toString();
            if (signature.split('|').contains(id)) {
              removed = true;
            } else {
              kept[signature] = entry.value;
            }
          }
          if (removed) paginationJson = jsonEncode(kept);
        }
      }
    } catch (_) {
      // A corrupt pagination cache is a cache miss, never a delete error.
    }
    await db.transaction(() async {
      final settingKeys = <String>{
        bookFontsSettingKey(id),
        bookFixedLayoutSettingKey(id),
        ttsCharacterVoicesSettingKey(id),
        'book_broken:$id',
        statsBookSecondsKey(id),
        // 扩展书元数据与小标记键随书删除，避免孤儿大 meta 残留。
        'ext_book:$id',
        'ext_shelf:$id',
        'ext_item:$id',
        'ext_toc:$id',
        'ext_type:$id',
      };
      // 编辑原文快照 chapter_original:<id>:<idx> 逐章多键，按前缀
      // 过滤（id 含 _ 等 LIKE 通配符，不用 LIKE 匹配）。
      final originalPrefix = 'chapter_original:$id:';
      final settingRows = await db.select(db.appSettings).get();
      settingKeys.addAll([
        for (final row in settingRows)
          if (row.key.startsWith(originalPrefix)) row.key,
      ]);
      await (db.delete(db.bookmarks)..where((t) => t.bookId.equals(id))).go();
      await (db.delete(db.highlights)..where((t) => t.bookId.equals(id))).go();
      await (db.delete(
        db.readingProgresses,
      )..where((t) => t.bookId.equals(id))).go();
      await (db.delete(db.chapters)..where((t) => t.bookId.equals(id))).go();
      await (db.delete(db.bookAssets)..where((t) => t.bookId.equals(id))).go();
      await (db.delete(
        db.appSettings,
      )..where((t) => t.key.isIn(settingKeys))).go();
      if (paginationJson != null) {
        await db
            .into(db.appSettings)
            .insertOnConflictUpdate(
              AppSettingsCompanion(
                key: const Value('pagination_cache_v11'),
                value: Value(paginationJson),
              ),
            );
      }
      await (db.delete(db.books)..where((t) => t.id.equals(id))).go();
    });
    final rawSourcePath = existing?.format == 'online'
        ? null
        : existing?.sourcePath;
    // 在线音视频 sourcePath 为链接，删书不碰文件系统。
    final sourcePath =
        (rawSourcePath != null &&
            (rawSourcePath.startsWith('http://') ||
                rawSourcePath.startsWith('https://')))
        ? null
        : rawSourcePath;
    if (sourcePath != null && sourceAccess.isExternalReference(sourcePath)) {
      // The file is the user's, in their chosen location: deleting
      // the shelf entry must never delete it. Only the persistable
      // permission we held is released (1.0.6).
      await sourceAccess.releasePersistable(sourcePath);
    } else if (sourcePath != null) {
      try {
        final file = File(sourcePath);
        if (await file.exists()) {
          await file.delete();
        } else {
          // 本地漫画图片目录：整目录随书删除。
          final dir = Directory(sourcePath);
          if (await dir.exists()) await dir.delete(recursive: true);
        }
      } catch (_) {
        // A locked/missing original must not resurrect a deleted shelf entry.
      }
    }
    await _vacuumIfWorthwhile();
  }

  /// Reclaims disk space after deleting a large book (item 30).
  /// VACUUM rewrites the whole database, so it only runs when the
  /// freelist is both absolutely large (>8 MiB) and a big fraction
  /// (>25%) of the file; small deletes just reuse pages later.
  Future<void> _vacuumIfWorthwhile() async {
    try {
      Future<int> pragma(String name) async {
        final row = await db.customSelect('PRAGMA $name').getSingle();
        return (row.data.values.first as num?)?.toInt() ?? 0;
      }

      final freelist = await pragma('freelist_count');
      final pageCount = await pragma('page_count');
      final pageSize = await pragma('page_size');
      if (freelist * pageSize > 8 * 1024 * 1024 &&
          pageCount > 0 &&
          freelist * 4 > pageCount) {
        await db.customStatement('VACUUM');
      }
    } catch (_) {
      // Space reclamation must never fail a delete that already landed.
    }
  }

  /// 扩展正文远程图片下载落资产表（batch106），返回资产 id。
  /// 同书同字节长度+首尾字节命中已有资产时复用，避免刷新正文
  /// 反复堆重复图。
  Future<int> insertBookAsset(
    String bookId,
    String mimeType,
    Uint8List bytes,
  ) async {
    final existing = await (db.select(
      db.bookAssets,
    )..where((t) => t.bookId.equals(bookId))).get();
    for (final row in existing) {
      if (row.bytes.length == bytes.length &&
          row.bytes.isNotEmpty &&
          bytes.isNotEmpty &&
          row.bytes.first == bytes.first &&
          row.bytes.last == bytes.last) {
        var same = true;
        for (var i = 0; i < bytes.length; i += 4096) {
          if (row.bytes[i] != bytes[i]) {
            same = false;
            break;
          }
        }
        if (same) return row.id;
      }
    }
    return db
        .into(db.bookAssets)
        .insert(
          BookAssetsCompanion.insert(
            bookId: bookId,
            mimeType: mimeType,
            bytes: bytes,
          ),
        );
  }

  Future<Map<int, Uint8List>> getAssetBytesForIds(Iterable<int> ids) async {
    final unique = ids.toSet();
    if (unique.isEmpty) return const {};
    final query = db.select(db.bookAssets)..where((t) => t.id.isIn(unique));
    final rows = await query.get();
    return {for (final row in rows) row.id: row.bytes};
  }

  /// Loads *every* asset of a book into memory. Production reading
  /// paths must use [getAssetBytesForIds] (one chapter's images);
  /// this whole-book variant exists only so tests/diagnostics can
  /// census a book's assets (1.0.15 blocker fix: marked, not a
  /// production entry point).
  @visibleForTesting
  Future<Map<int, Uint8List>> getBookAssets(String bookId) async {
    final query = db.select(db.bookAssets)
      ..where((t) => t.bookId.equals(bookId));
    final rows = await query.get();
    return {for (final row in rows) row.id: row.bytes};
  }

  Future<String?> getSetting(String key) async {
    // 大值（扩展列表/大 meta/分页缓存）不进会话缓存，防
    // 常驻 MB 级字符串；小键（设置/类型/标记）命中零查库。
    if (_settingCache.containsKey(key)) return _settingCache[key];
    final query = db.select(db.appSettings)..where((t) => t.key.equals(key));
    final value = (await query.getSingleOrNull())?.value;
    if (value != null && value.length <= 8192) {
      _settingCache[key] = value;
      while (_settingCache.length > 512) {
        _settingCache.remove(_settingCache.keys.first);
      }
    }
    return value;
  }

  Future<void> setSetting(String key, String value) async {
    if (value.length <= 8192) {
      _settingCache[key] = value;
    } else {
      _settingCache.remove(key);
    }
    await db
        .into(db.appSettings)
        .insertOnConflictUpdate(
          AppSettingsCompanion(key: Value(key), value: Value(value)),
        );
  }

  Future<void> deleteSetting(String key) async {
    _settingCache.remove(key);
    await (db.delete(db.appSettings)..where((t) => t.key.equals(key))).go();
  }

  /// 列出以 [prefix] 开头的全部设置键（batch235 初始化扩展
  /// 清筛选值用：键带 categoryId 后缀、集合未知）。LIKE
  /// 通配符转义，prefix 里的 _/%/\ 按字面匹配，不串到
  /// 别的扩展。删除仍走 [deleteSetting] 逐键清会话缓存。
  Future<List<String>> settingKeysByPrefix(String prefix) async {
    final escaped = prefix
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    final rows = await (db.select(
      db.appSettings,
    )..where((t) => t.key.like('$escaped%', escapeChar: r'\'))).get();
    return [for (final row in rows) row.key];
  }

  /// Atomically adds [deltas] to integer settings in ONE drift
  /// transaction (1.0.16): the reader's 30s statistics flush used
  /// to do get/get/set/set as four separate statements — four
  /// round-trips and a crash window where the day counter moved
  /// but the total did not. Reads are one batched select, writes
  /// one batch, all inside the transaction. Non-integer stored
  /// values count as 0, matching the old parse-or-zero behaviour.
  Future<void> incrementSettings(Map<String, int> deltas) async {
    if (deltas.isEmpty) return;
    await db.transaction(() async {
      final rows = await (db.select(
        db.appSettings,
      )..where((t) => t.key.isIn(deltas.keys.toList()))).get();
      final current = {for (final row in rows) row.key: row.value};
      await db.batch((batch) {
        for (final entry in deltas.entries) {
          final value =
              (int.tryParse(current[entry.key] ?? '') ?? 0) + entry.value;
          batch.insert(
            db.appSettings,
            AppSettingsCompanion(key: Value(entry.key), value: Value('$value')),
            mode: InsertMode.insertOrReplace,
          );
        }
      });
    });
  }

  /// Atomically claims a one-time counter (1.0.16): if [guardKey]
  /// is not yet '1', sets it and increments [countKey] in the
  /// same transaction, returning true; otherwise changes nothing
  /// and returns false. Used for the finished-books statistic so
  /// the guard and the count can never disagree after a crash.
  Future<bool> claimOnceCounter({
    required String guardKey,
    required String countKey,
  }) {
    return db.transaction(() async {
      final rows = await (db.select(
        db.appSettings,
      )..where((t) => t.key.isIn([guardKey, countKey]))).get();
      final current = {for (final row in rows) row.key: row.value};
      if (current[guardKey] == '1') return false;
      final count = (int.tryParse(current[countKey] ?? '') ?? 0) + 1;
      await db.batch((batch) {
        batch.insert(
          db.appSettings,
          AppSettingsCompanion(key: Value(guardKey), value: const Value('1')),
          mode: InsertMode.insertOrReplace,
        );
        batch.insert(
          db.appSettings,
          AppSettingsCompanion(key: Value(countKey), value: Value('$count')),
          mode: InsertMode.insertOrReplace,
        );
      });
      return true;
    });
  }

  /// Everything the statistics root page shows (1.0.16), read
  /// from what already exists — no new tracking. Per-day seconds
  /// come from ONE prefix query over `app_settings`: the
  /// underscores in `stats_today_seconds_` are LIKE wildcards, so
  /// they are escaped and [parseStatsDayEntries]' anchored
  /// pattern does the real filtering (junk suffixes, impossible
  /// dates and non-positive values never become reading days).
  /// Lifetime counters ride a second keyed select; excerpt
  /// counts are row counts over highlights/bookmarks, split by
  /// empty vs non-empty note exactly as the detail page splits
  /// them. The stored lifetime total wins, but never reads below
  /// the sum of the known days (a restored or partially lost
  /// counter must not contradict the chart under it).
  Future<ReadingStatsSnapshot> readingStats() async {
    final dayRows =
        await (db.select(db.appSettings)..where(
              (t) => t.key.like(r'stats\_today\_seconds\_%', escapeChar: r'\'),
            ))
            .get();
    final counterRows =
        await (db.select(db.appSettings)..where(
              (t) => t.key.isIn([
                statsTotalSecondsKey,
                for (final type in statsContentTypes)
                  statsFinishedCountKey(type),
              ]),
            ))
            .get();
    final counters = {for (final row in counterRows) row.key: row.value};
    final byDay = parseStatsDayEntries({
      for (final row in dayRows) row.key: row.value,
    });
    final bookRows =
        await (db.select(db.appSettings)..where(
              (t) => t.key.like(r'stats\_book\_seconds\_%', escapeChar: r'\'),
            ))
            .get();
    final byBook = parseStatsBookEntries({
      for (final row in bookRows) row.key: row.value,
    });

    final highlightCount = db.highlights.id.count();
    final highlightRow =
        await (db.selectOnly(db.highlights)
              ..addColumns([highlightCount])
              ..where(
                db.highlights.note.isNull() | db.highlights.note.equals(''),
              ))
            .getSingle();
    final noteCount = db.highlights.id.count();
    final noteRow =
        await (db.selectOnly(db.highlights)
              ..addColumns([noteCount])
              ..where(
                db.highlights.note.isNotNull() &
                    db.highlights.note.isNotValue(''),
              ))
            .getSingle();
    final bookmarkCount = db.bookmarks.id.count();
    final bookmarkRow = await (db.selectOnly(
      db.bookmarks,
    )..addColumns([bookmarkCount])).getSingle();

    // batch144: every browsed record counts, not only 我的宝藏
    // members — preview records (onShelf=false) included. Type
    // comes from the local format or the settled ext_type marker;
    // finished counts take the larger of the once-only counter
    // and the finished progress still on record, so works
    // finished before the counters existed count immediately.
    final allBooks = await db.select(db.books).get();
    final allProgress = await db.select(db.readingProgresses).get();
    final finishedIds = {
      for (final row in allProgress)
        if (row.finished) row.bookId,
    };
    final typeRows = await (db.select(
      db.appSettings,
    )..where((t) => t.key.like('ext\\_type:%', escapeChar: r'\'))).get();
    final extTypes = {
      for (final row in typeRows)
        row.key.substring('ext_type:'.length): row.value,
    };
    // 扩展封面 URL（batch260）：封面只在入宝藏时落库，
    // 未入宝藏/落库失败的条目统计列表无图。从 ext_item
    // 小键读 cover 现取，解密声明一并带出。
    final itemRows = await (db.select(
      db.appSettings,
    )..where((t) => t.key.like('ext\\_item:%', escapeChar: r'\'))).get();
    final extCovers =
        <String, ({String? url, Map<String, dynamic>? decrypt})>{};
    for (final row in itemRows) {
      try {
        final item = (jsonDecode(row.value) as Map).cast<String, dynamic>();
        String? pick(Object? v) {
          if (v is Map) return pick(v['url'] ?? v['src'] ?? v['href']);
          final s = v?.toString().trim() ?? '';
          if (s.isEmpty || s == 'null' || s == 'undefined') return null;
          return s.startsWith('//') ? 'https:$s' : s;
        }

        String? url;
        for (final key in const [
          'cover',
          'coverUrl',
          'image',
          'poster',
          'pic',
          'thumbnail',
        ]) {
          url = pick(item[key]);
          if (url != null) break;
        }
        Map<String, dynamic>? decrypt;
        for (final key in const ['coverDecrypt', 'imageDecrypt', 'decrypt']) {
          final v = item[key];
          if (v is Map) {
            decrypt = v.cast<String, dynamic>();
            break;
          }
        }
        if (decrypt == null && item['cover'] is Map) {
          final v = (item['cover'] as Map)['decrypt'];
          if (v is Map) decrypt = v.cast<String, dynamic>();
        }
        if (url != null) {
          extCovers[row.key.substring('ext_item:'.length)] = (
            url: url,
            decrypt: decrypt,
          );
        }
      } catch (_) {}
    }
    final books = <String, StatsBook>{};
    final derivedFinished = {for (final type in statsContentTypes) type: 0};
    for (final book in allBooks) {
      final type = book.format == 'extension'
          ? normalizeStatsContentType(extTypes[book.id])
          : statsContentTypeForFormat(book.format);
      final finished = finishedIds.contains(book.id);
      books[book.id] = StatsBook(
        id: book.id,
        title: book.title,
        author: book.author,
        coverAssetId: book.coverAssetId,
        coverUrl: extCovers[book.id]?.url,
        coverDecrypt: extCovers[book.id]?.decrypt,
        type: type,
        finished: finished,
      );
      if (finished && type != null) {
        derivedFinished[type] = derivedFinished[type]! + 1;
      }
    }
    int finishedFor(String type) {
      final counted = parseStatsCounter(counters[statsFinishedCountKey(type)]);
      final derived = derivedFinished[type] ?? 0;
      return counted > derived ? counted : derived;
    }

    final storedTotal = parseStatsCounter(counters[statsTotalSecondsKey]);
    final knownTotal = statsDaySecondsTotal(byDay);
    return ReadingStatsSnapshot(
      byDay: byDay,
      totalSeconds: storedTotal > knownTotal ? storedTotal : knownTotal,
      finishedBooks: finishedFor('book'),
      finishedComics: finishedFor('comic'),
      finishedAudios: finishedFor('audio'),
      finishedVideos: finishedFor('video'),
      highlightCount: highlightRow.read(highlightCount) ?? 0,
      noteCount: noteRow.read(noteCount) ?? 0,
      bookmarkCount: bookmarkRow.read(bookmarkCount) ?? 0,
      byBook: byBook,
      books: books,
    );
  }

  // ---------------------------------------------------------------------
  // Book metadata editing + detail stats (1.0.9 shelf)
  // ---------------------------------------------------------------------

  /// Updates the user-editable metadata (title/author) of one book.
  /// Title must be non-empty after trimming; an empty author falls
  /// back to 佚名， matching the import default. Returns false when
  /// the book no longer exists.
  Future<bool> updateBookMetadata(
    String bookId, {
    required String title,
    required String author,
  }) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) {
      throw ArgumentError.value(title, 'title', '书名不能为空');
    }
    final cleanAuthor = author.trim().isEmpty ? '佚名' : author.trim();
    final rows = await (db.update(db.books)..where((t) => t.id.equals(bookId)))
        .write(
          BooksCompanion(title: Value(cleanTitle), author: Value(cleanAuthor)),
        );
    return rows > 0;
  }

  /// Replaces a book's cover with user-picked artwork. The bytes are
  /// stored as a book asset in the app database (the same channel
  /// imported covers use, inside the app data directory), so the
  /// shelf/reader/detail cover pipeline and backups see it exactly
  /// like an imported cover. The previous cover asset row is removed
  /// only when nothing else can reference it: imported covers may
  /// also be referenced from chapter blocks, so an asset that is not
  /// solely the cover is kept rather than risking broken in-book
  /// images. Returns the new cover asset id, or null if the book is
  /// gone.
  Future<int?> setBookCover(
    String bookId, {
    required Uint8List bytes,
    required String mimeType,
  }) async {
    if (bytes.isEmpty) {
      throw ArgumentError.value(bytes, 'bytes', '封面图片为空');
    }
    return db.transaction(() async {
      final book = await getBook(bookId);
      if (book == null) return null;
      final id = await db
          .into(db.bookAssets)
          .insert(
            BookAssetsCompanion.insert(
              bookId: bookId,
              mimeType: mimeType,
              bytes: bytes,
            ),
          );
      await (db.update(db.books)..where((t) => t.id.equals(bookId))).write(
        BooksCompanion(coverAssetId: Value(id)),
      );
      final oldId = book.coverAssetId;
      if (oldId != null && oldId != id) {
        // Only a cover we stored ourselves (custom-cover mime marker
        // is not tracked, so be conservative): delete the old row
        // solely when no other book points at it. Chapter blocks of
        // this same book could still reference an imported cover
        // asset, and a dangling reference renders as a broken image,
        // which is worse than one retained blob.
        final others = await (db.select(
          db.books,
        )..where((t) => t.coverAssetId.equals(oldId))).get();
        if (others.isEmpty &&
            !await _isAssetReferencedByBookContent(bookId, oldId)) {
          await (db.delete(
            db.bookAssets,
          )..where((t) => t.id.equals(oldId))).go();
        }
      }
      return id;
    });
  }

  /// Whether any stored content of [bookId] still references asset
  /// [assetId]: chapter blocks (image `'a'` / background `'ba'` keys,
  /// plus the legacy `'assetId'` spelling) or the embedded-font map.
  ///
  /// A plain SQL LIKE cannot answer this: blocks serialize the id
  /// under `'a'`/`'ba'` (content_block.dart), and chapters at/above
  /// the compression threshold are stored zlib+base64
  /// (chapter_codec.dart), invisible to LIKE. The old
  /// `LIKE '%"assetId":…%'` guard therefore never matched and
  /// replacing a cover deleted in-book images. Here LIKE only
  /// prefilters candidate rows (any asset key, or a compressed
  /// chapter); each candidate is decompressed and matched exactly
  /// (digit-boundary, so id 1 does not match `"a":12`). A chapter
  /// that fails to decompress counts as referencing the asset:
  /// keeping one blob beats breaking in-book images.
  Future<bool> _isAssetReferencedByBookContent(
    String bookId,
    int assetId,
  ) async {
    final pattern = RegExp('"(?:a|ba|assetId)"\\s*:\\s*$assetId(?![0-9])');
    final fontsRaw = await getSetting(bookFontsSettingKey(bookId));
    if (fontsRaw != null && pattern.hasMatch(fontsRaw)) return true;
    final rows = await db
        .customSelect(
          'SELECT blocks_json AS j FROM chapters WHERE book_id = ? '
          'AND (blocks_json LIKE ? OR blocks_json LIKE ? '
          'OR blocks_json LIKE ? OR blocks_json LIKE ?)',
          variables: [
            Variable.withString(bookId),
            Variable.withString('%"a"%'),
            Variable.withString('%"ba"%'),
            Variable.withString('%"assetId"%'),
            Variable.withString('$compressedChapterPrefix%'),
          ],
          readsFrom: {db.chapters},
        )
        .get();
    for (final row in rows) {
      final stored = row.data['j'];
      if (stored is! String || stored.isEmpty) continue;
      final String json;
      try {
        json = storedChapterJson(stored);
      } catch (_) {
        return true;
      }
      if (pattern.hasMatch(json)) return true;
    }
    return false;
  }

  /// Removes the cover link so the generated typographic cover shows
  /// again. The asset row itself is kept (it may be referenced by
  /// chapter blocks); only the cover pointer is cleared.
  Future<bool> clearBookCover(String bookId) async {
    final rows = await (db.update(db.books)..where((t) => t.id.equals(bookId)))
        .write(const BooksCompanion(coverAssetId: Value(null)));
    return rows > 0;
  }

  /// Aggregate numbers for the book detail page: chapter count
  /// (volume title pages excluded), highlight/note/bookmark counts,
  /// and the title of the chapter the reader last stopped in.
  Future<BookDetailStats> bookDetailStats(String bookId) async {
    final chapterCount = db.chapters.id.count();
    final chapterRow =
        await (db.selectOnly(db.chapters)
              ..addColumns([chapterCount])
              ..where(
                db.chapters.bookId.equals(bookId) &
                    db.chapters.kind.equals('chapter'),
              ))
            .getSingle();
    final highlightCount = db.highlights.id.count();
    final highlightRow =
        await (db.selectOnly(db.highlights)
              ..addColumns([highlightCount])
              ..where(db.highlights.bookId.equals(bookId)))
            .getSingle();
    final noteCount = db.highlights.id.count();
    final noteRow =
        await (db.selectOnly(db.highlights)
              ..addColumns([noteCount])
              ..where(
                db.highlights.bookId.equals(bookId) &
                    db.highlights.note.isNotNull() &
                    db.highlights.note.isNotValue(''),
              ))
            .getSingle();
    final bookmarkCount = db.bookmarks.id.count();
    final bookmarkRow =
        await (db.selectOnly(db.bookmarks)
              ..addColumns([bookmarkCount])
              ..where(db.bookmarks.bookId.equals(bookId)))
            .getSingle();
    String? currentChapterTitle;
    final progress = await getProgress(bookId);
    if (progress != null) {
      final chapter = await getChapter(bookId, progress.chapterIndex);
      currentChapterTitle = chapter?.title;
    }
    return BookDetailStats(
      chapterCount: chapterRow.read(chapterCount) ?? 0,
      highlightCount: highlightRow.read(highlightCount) ?? 0,
      noteCount: noteRow.read(noteCount) ?? 0,
      bookmarkCount: bookmarkRow.read(bookmarkCount) ?? 0,
      currentChapterTitle: currentChapterTitle,
    );
  }

  /// 本地媒体（音频/视频/漫画）落书架：一本书 + 一章，
  /// 章节 payload 与扩展容器同槽（audio:/video:/comic: 前缀），
  /// 容器打开直接命中 payload，不经扩展。format 即容器类型
  /// （audio/video/comic），sourcePath 为引用 URI 或应用内副本
  /// 路径（漫画为图片目录），删书时随行清理。
  Future<void> insertLocalMediaBook({
    required String id,
    required String title,
    required String format,
    required String fileName,
    required String sourcePath,
    required int sourceBytes,
    required String chapterTitle,
    required String locator,
    required String payload,
  }) async {
    await db.transaction(() async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: id,
              title: title,
              format: format,
              fileName: fileName,
              addedAt: DateTime.now().millisecondsSinceEpoch,
              sourcePath: Value(sourcePath),
              sourceBytes: Value(sourceBytes),
            ),
          );
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: id,
              idx: 0,
              title: chapterTitle,
              blocksJson: payload,
              locator: Value(locator),
            ),
          );
    });
  }

  /// Persists a parsed book and all of its assets atomically.
  Future<void> insertParsedBook(ParsedBook parsed) async {
    await db.transaction(() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      // The book row must exist first so foreign keys on assets and chapters
      // are valid. The cover is linked in a second update once asset ids exist.
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: parsed.id,
              title: parsed.title,
              author: Value(parsed.author),
              format: parsed.format,
              fileName: parsed.fileName,
              totalWords: Value(parsed.totalWords),
              addedAt: now,
            ),
          );
      // Batch inserts in bounded chunks (item 30): a 10k-chapter book
      // used to pay one awaited round-trip per chapter/asset plus an
      // O(n) indexOf per chapter (O(n^2) overall). Asset ids are
      // pre-assigned from MAX(id) inside this transaction (single
      // writer) so chapter blocks can be remapped before inserting.
      final assetIdMap = <int, int>{};
      if (parsed.assets.isNotEmpty) {
        final maxRow = await db
            .customSelect('SELECT COALESCE(MAX(id), 0) AS m FROM book_assets')
            .getSingle();
        var nextAssetId = (maxRow.data['m'] as num).toInt() + 1;
        final assetRows = <BookAssetsCompanion>[];
        for (var i = 0; i < parsed.assets.length; i++) {
          final asset = parsed.assets[i];
          assetIdMap[i] = nextAssetId;
          assetRows.add(
            BookAssetsCompanion.insert(
              id: Value(nextAssetId++),
              bookId: parsed.id,
              mimeType: asset.mimeType,
              bytes: asset.bytes,
            ),
          );
        }
        for (var start = 0; start < assetRows.length; start += 200) {
          final chunk = assetRows.sublist(
            start,
            (start + 200).clamp(0, assetRows.length),
          );
          await db.batch((batch) => batch.insertAll(db.bookAssets, chunk));
        }
      }

      // Chapters: enumerate the index directly (no indexOf scan) and
      // insert in chunks bounded by both row count and JSON size, so
      // neither the DB-isolate message nor peak memory holds the whole
      // book text a second time.
      var chapterChunk = <ChaptersCompanion>[];
      var chapterChunkChars = 0;
      Future<void> flushChapters() async {
        if (chapterChunk.isEmpty) return;
        final chunk = chapterChunk;
        chapterChunk = <ChaptersCompanion>[];
        chapterChunkChars = 0;
        await db.batch((batch) => batch.insertAll(db.chapters, chunk));
      }

      // Encode + compress chapters in bounded slices, yielding to the
      // event loop between slices so a large eager EPUB never blocks
      // UI frames while it is shelved (1.0.6 frame budget). TXT books
      // arrive pre-encoded from the parse isolate instead
      // (insertEncodedBook) and skip this entirely.
      final encodeWatch = Stopwatch()..start();
      for (var i = 0; i < parsed.chapters.length; i++) {
        final chapter = parsed.chapters[i];
        // Remap image and CSS-background asset references alike.
        final remapped = chapter.blocks
            .map((block) => block.remapAssetIds((id) => assetIdMap[id]))
            .toList(growable: false);
        final blocksJson = encodeStoredChapterBlocks(remapped);
        if (encodeWatch.elapsedMilliseconds >= 8) {
          encodeWatch.reset();
          await Future<void>.delayed(Duration.zero);
        }
        chapterChunk.add(
          ChaptersCompanion.insert(
            bookId: parsed.id,
            idx: i,
            title: chapter.title,
            blocksJson: blocksJson,
            wordCount: Value(chapter.wordCount),
            locator: Value(chapter.locator),
            kind: Value(chapter.kind),
          ),
        );
        chapterChunkChars += blocksJson.length;
        if (chapterChunk.length >= 500 ||
            chapterChunkChars >= 4 * 1024 * 1024) {
          await flushChapters();
        }
      }
      await flushChapters();
      if (parsed.fonts.isNotEmpty) {
        await db
            .into(db.appSettings)
            .insertOnConflictUpdate(
              AppSettingsCompanion(
                key: Value(bookFontsSettingKey(parsed.id)),
                value: Value(
                  jsonEncode([
                    for (final font in parsed.fonts)
                      {
                        'family': font.family,
                        if (font.assetIndex != null)
                          'assetId': assetIdMap[font.assetIndex],
                        if (font.locator != null) 'locator': font.locator,
                        if (font.weight != null) 'weight': font.weight,
                        if (font.italic) 'italic': true,
                        if (font.format != null) 'format': font.format,
                      },
                  ]),
                ),
              ),
            );
      }
      if (parsed.fixedLayout) {
        await db
            .into(db.appSettings)
            .insertOnConflictUpdate(
              AppSettingsCompanion(
                key: Value(bookFixedLayoutSettingKey(parsed.id)),
                value: const Value('1'),
              ),
            );
      }

      final coverId = parsed.coverAssetIndex == null
          ? null
          : assetIdMap[parsed.coverAssetIndex];
      if (coverId != null) {
        await (db.update(db.books)..where((t) => t.id.equals(parsed.id))).write(
          BooksCompanion(coverAssetId: Value(coverId)),
        );
      }
    });
  }

  /// Persists a storage-ready book whose chapters were encoded and
  /// compressed in the parse isolate (TXT path, 1.0.6). This isolate
  /// only batches rows into SQLite — no JSON encoding, no compression,
  /// no block object graph — so shelving a large TXT does not block
  /// UI frames. Inserts are chunked by row count and stored size so
  /// neither the DB-isolate message nor peak memory holds the whole
  /// book a second time.
  Future<void> insertEncodedBook(EncodedParsedBook parsed) async {
    await db.transaction(() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: parsed.id,
              title: parsed.title,
              author: Value(parsed.author),
              format: parsed.format,
              fileName: parsed.fileName,
              totalWords: Value(parsed.totalWords),
              addedAt: now,
            ),
          );
      var chunk = <ChaptersCompanion>[];
      var chunkChars = 0;
      Future<void> flush() async {
        if (chunk.isEmpty) return;
        final rows = chunk;
        chunk = <ChaptersCompanion>[];
        chunkChars = 0;
        await db.batch((batch) => batch.insertAll(db.chapters, rows));
      }

      for (var i = 0; i < parsed.chapters.length; i++) {
        final chapter = parsed.chapters[i];
        chunk.add(
          ChaptersCompanion.insert(
            bookId: parsed.id,
            idx: i,
            title: chapter.title,
            blocksJson: chapter.storedBlocks,
            wordCount: Value(chapter.wordCount),
            locator: Value(chapter.locator),
            kind: Value(chapter.kind),
          ),
        );
        chunkChars += chapter.storedBlocks.length;
        if (chunk.length >= 500 || chunkChars >= 4 * 1024 * 1024) {
          await flush();
        }
      }
      await flush();
    });
  }

  /// Points a lazily indexed book at a (re-selected) source document.
  /// Used when a referenced EPUB's file moved or its grant lapsed and
  /// the user picks the file again: the shelf row, progress, bookmarks
  /// and highlights are untouched, only the reference changes (1.0.6).
  Future<void> updateBookSource(
    String bookId, {
    required String sourcePath,
    required int sourceBytes,
  }) async {
    await (db.update(db.books)..where((t) => t.id.equals(bookId))).write(
      BooksCompanion(
        sourcePath: Value(sourcePath),
        sourceBytes: Value(sourceBytes),
      ),
    );
  }

  int chapterIndex(ParsedBook book, ParsedChapter chapter) {
    final index = book.chapters.indexOf(chapter);
    return index < 0 ? 0 : index;
  }

  /// Stores metadata + the original file path for a large, lazily indexed
  /// EPUB. Only the cover is persisted as a blob; chapter text and in-book
  /// images are read from [sourcePath] on demand and never duplicated in DB.
  Future<void> insertLazyEpub({
    required String id,
    required EpubLazyIndex index,
    required String sourcePath,
    required int sourceBytes,
  }) async {
    await db.transaction(() async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: id,
              title: index.title,
              author: Value(index.author),
              format: 'epub',
              fileName: index.fileName,
              totalWords: const Value(0),
              addedAt: now,
              sourcePath: Value(sourcePath),
              sourceBytes: Value(sourceBytes),
            ),
          );
      int? coverId;
      final cover = index.coverBytes;
      if (cover != null) {
        coverId = await db
            .into(db.bookAssets)
            .insert(
              BookAssetsCompanion.insert(
                bookId: id,
                mimeType: index.coverMimeType ?? 'image/jpeg',
                bytes: cover,
              ),
            );
      }
      await db.batch((batch) {
        batch.insertAll(db.chapters, [
          for (final chapter in index.chapters)
            ChaptersCompanion.insert(
              bookId: id,
              idx: chapter.index,
              title: chapter.title,
              blocksJson: '',
              wordCount: const Value(0),
              locator: Value(chapter.locator),
              kind: Value(isVolumeTitle(chapter.title) ? 'volume' : 'chapter'),
            ),
        ]);
      });
      if (coverId != null) {
        await (db.update(db.books)..where((t) => t.id.equals(id))).write(
          BooksCompanion(coverAssetId: Value(coverId)),
        );
      }
      // Lazy books extract font bytes per chapter read; the descriptors
      // (family -> container locator) are still recorded so the mapping
      // survives and can be inspected/repaired.
      if (index.fonts.isNotEmpty) {
        await db
            .into(db.appSettings)
            .insertOnConflictUpdate(
              AppSettingsCompanion(
                key: Value(bookFontsSettingKey(id)),
                value: Value(
                  jsonEncode([
                    for (final font in index.fonts)
                      {
                        'family': font.family,
                        if (font.locator != null) 'locator': font.locator,
                        if (font.weight != null) 'weight': font.weight,
                        if (font.italic) 'italic': true,
                        if (font.format != null) 'format': font.format,
                      },
                  ]),
                ),
              ),
            );
      }
      if (index.fixedLayout) {
        await db
            .into(db.appSettings)
            .insertOnConflictUpdate(
              AppSettingsCompanion(
                key: Value(bookFixedLayoutSettingKey(id)),
                value: const Value('1'),
              ),
            );
      }
    });
  }

  // ---------------------------------------------------------------------
  // Highlights （划线/笔记） — 1.0.3
  // ---------------------------------------------------------------------

  Future<List<Highlight>> listHighlights(String bookId, {int? chapterIndex}) {
    final query = db.select(db.highlights)
      ..where(
        (t) => chapterIndex == null
            ? t.bookId.equals(bookId)
            : t.bookId.equals(bookId) & t.chapterIndex.equals(chapterIndex),
      )
      ..orderBy([
        (t) => OrderingTerm.asc(t.chapterIndex),
        (t) => OrderingTerm.asc(t.blockIndex),
        (t) => OrderingTerm.asc(t.startOffset),
      ]);
    return query.get();
  }

  /// Every highlight in the library, newest book activity first is the
  /// caller's grouping job; rows come back in reading order per book.
  Future<List<Highlight>> listAllHighlights({int? limit}) {
    final query = db.select(db.highlights)
      ..orderBy([
        (t) => OrderingTerm.asc(t.bookId),
        (t) => OrderingTerm.asc(t.chapterIndex),
        (t) => OrderingTerm.asc(t.blockIndex),
        (t) => OrderingTerm.asc(t.startOffset),
      ]);
    if (limit != null) query.limit(limit);
    return query.get();
  }

  Future<int> addHighlight({
    required String bookId,
    required int chapterIndex,
    required int blockIndex,
    required int startOffset,
    required int endOffset,
    required String excerpt,
    required int colorArgb,
    String? note,

    /// Block containing [endOffset]; null/same as [blockIndex] for a
    /// single-block highlight (cross-block since 1.0.4).
    int? endBlockIndex,
  }) async {
    final effectiveEndBlock =
        (endBlockIndex == null || endBlockIndex == blockIndex)
        ? null
        : endBlockIndex;
    // Re-highlighting the exact same range recolours it instead of
    // stacking duplicates that would double-paint.
    final candidates =
        await (db.select(db.highlights)..where(
              (t) =>
                  t.bookId.equals(bookId) &
                  t.chapterIndex.equals(chapterIndex) &
                  t.blockIndex.equals(blockIndex) &
                  t.startOffset.equals(startOffset) &
                  t.endOffset.equals(endOffset),
            ))
            .get();
    final existing = candidates
        .where((h) => h.endBlockIndex == effectiveEndBlock)
        .firstOrNull;
    if (existing != null) {
      await (db.update(
        db.highlights,
      )..where((t) => t.id.equals(existing.id))).write(
        HighlightsCompanion(
          colorArgb: Value(colorArgb),
          note: note == null ? const Value.absent() : Value(note),
        ),
      );
      return existing.id;
    }
    await db
        .into(db.highlights)
        .insert(
          HighlightsCompanion.insert(
            bookId: bookId,
            chapterIndex: chapterIndex,
            blockIndex: blockIndex,
            startOffset: startOffset,
            endBlockIndex: Value(effectiveEndBlock),
            endOffset: endOffset,
            excerpt: excerpt,
            colorArgb: colorArgb,
            note: Value(note),
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ),
          // Schema v6 unique range index: a concurrent insert of the
          // same range must not throw or duplicate. The return value
          // is not trusted (stale last_insert_rowid on ignore); the
          // row is re-queried below.
          mode: InsertMode.insertOrIgnore,
        );
    final inserted =
        await (db.select(db.highlights)..where(
              (t) =>
                  t.bookId.equals(bookId) &
                  t.chapterIndex.equals(chapterIndex) &
                  t.blockIndex.equals(blockIndex) &
                  t.startOffset.equals(startOffset) &
                  t.endOffset.equals(endOffset),
            ))
            .get();
    return inserted.where((h) => h.endBlockIndex == effectiveEndBlock).first.id;
  }

  Future<void> updateHighlight(int id, {int? colorArgb, String? note}) async {
    await (db.update(db.highlights)..where((t) => t.id.equals(id))).write(
      HighlightsCompanion(
        colorArgb: colorArgb == null ? const Value.absent() : Value(colorArgb),
        note: note == null ? const Value.absent() : Value(note),
      ),
    );
  }

  Future<void> deleteHighlight(int id) async {
    await (db.delete(db.highlights)..where((t) => t.id.equals(id))).go();
  }

  // ---------------------------------------------------------------------
  // Full-text search inside one book — 1.0.3
  // ---------------------------------------------------------------------

  /// Searches [query] (literal, case-insensitive for Latin) across the
  /// whole book, streaming chapter text in bounded pages/batches
  /// (1.0.5, item 30 + memory audit): the whole book's text is never
  /// materialised at once. Chapter JSON is cursor-paged 64 rows at a
  /// time and handed to a background isolate in batches of at most
  /// [searchBatchMaxChars]; lazy EPUB chapters are loaded one at a
  /// time through the normal chapter pipeline. Peak extra memory is
  /// roughly one page + one batch + the largest single chapter,
  /// independent of book size. [shouldCancel] is polled between pages
  /// so a newer keystroke can abandon a stale search. Results are in
  /// reading order and capped at [limit].
  static const searchBatchMaxChars = 2 * 1024 * 1024;
  static const _searchPageChapters = 64;

  Future<List<BookSearchHit>> searchInBook(
    Book book,
    String query, {
    int limit = 200,
    bool Function()? shouldCancel,
  }) async {
    final needle = query.trim();
    if (needle.isEmpty || limit <= 0) return const [];
    // 简繁互转 (1.0.10): match the query in either script in the
    // same streaming pass (variants are 1:1, offsets unchanged).
    final variants = chineseSearchVariants(needle);
    final metas = await getChapterMetas(book.id);
    final titleByIndex = {for (final m in metas) m.index: m.title};
    final hits = <BookSearchHit>[];

    var batch = <(int, String, String)>[];
    var batchChars = 0;
    Future<void> flushBatch() async {
      if (batch.isEmpty) return;
      final toSearch = batch;
      batch = <(int, String, String)>[];
      batchChars = 0;
      // Only sendable locals cross into the isolate (see NOTES.md pit:
      // capturing `this` would try to send the database FFI handle).
      final remaining = limit - hits.length;
      final found = await Isolate.run(
        () => searchChapterJson(toSearch, needle, remaining, variants),
      );
      hits.addAll(found);
    }

    var afterIdx = -1;
    while (hits.length < limit) {
      if (shouldCancel?.call() ?? false) return hits;
      // Cursor page of (idx, blocksJson) only — no whole-book load.
      final page =
          await (db.selectOnly(db.chapters)
                ..addColumns([db.chapters.idx, db.chapters.blocksJson])
                ..where(
                  db.chapters.bookId.equals(book.id) &
                      db.chapters.idx.isBiggerThanValue(afterIdx),
                )
                ..orderBy([OrderingTerm.asc(db.chapters.idx)])
                ..limit(_searchPageChapters))
              .get();
      if (page.isEmpty) break;
      for (final row in page) {
        final idx = row.read(db.chapters.idx)!;
        afterIdx = idx;
        final blocksJson = row.read(db.chapters.blocksJson) ?? '';
        if (blocksJson.isNotEmpty) {
          batch.add((idx, titleByIndex[idx] ?? '', blocksJson));
          batchChars += blocksJson.length;
          if (batchChars >= searchBatchMaxChars) {
            await flushBatch();
            if (hits.length >= limit) break;
            if (shouldCancel?.call() ?? false) return hits;
          }
          continue;
        }
        // Lazy chapter (empty JSON): flush first to keep reading
        // order, then load and search this one chapter only.
        await flushBatch();
        if (hits.length >= limit) break;
        if (shouldCancel?.call() ?? false) return hits;
        try {
          final chapter = await getChapter(book.id, idx);
          if (chapter == null) continue;
          final loaded = await loadChapterContent(book, chapter);
          hits.addAll(
            searchBlocks(
              loaded.blocks,
              needle,
              chapterIndex: idx,
              chapterTitle: titleByIndex[idx] ?? chapter.title,
              limit: limit - hits.length,
              variants: variants,
            ),
          );
        } catch (_) {
          // A chapter that cannot be read is skipped, not fatal.
        }
      }
    }
    await flushBatch();
    return hits.take(limit).toList();
  }

  // ---------------------------------------------------------------------
  // Broken-book self-heal — 1.0.5 (item 3)
  // ---------------------------------------------------------------------

  /// A book is broken when it can never be opened again as-is: a lazy
  /// EPUB whose original file is gone (import killed between the DB
  /// insert and the file rename, storage cleaned, …), or a row with
  /// zero chapters (interrupted insert). Eager books whose text lives
  /// in SQLite are never broken by a missing source file.
  Future<bool> isBookBroken(Book book) async {
    // Book sources were removed (v7 migration deletes online books);
    // any survivor is unopenable and reconciles away like other
    // broken rows, with its records preserved as pending first.
    if (book.format == 'online') return true;
    final sourcePath = book.sourcePath;
    if (sourcePath != null && sourcePath.isNotEmpty) {
      if (sourceAccess.isExternalReference(sourcePath)) {
        // Referenced EPUB: broken when the document is gone or the
        // persistable grant was revoked. The row (and its progress /
        // highlights) is kept so re-selecting the file can heal it.
        final check = await sourceAccess.check(sourcePath);
        if (!check.exists || !check.readable) return true;
        if (book.sourceBytes > 0 &&
            check.size > 0 &&
            check.size != book.sourceBytes) {
          return true;
        }
      } else if (!sourcePath.startsWith('http://') &&
          !sourcePath.startsWith('https://') &&
          !await File(sourcePath).exists()) {
        // 在线音视频链接不查本地文件，章节行在即健康。
        return true;
      }
    }
    final count = db.chapters.id.count();
    final row =
        await (db.selectOnly(db.chapters)
              ..addColumns([count])
              ..where(db.chapters.bookId.equals(book.id)))
            .getSingle();
    return (row.read(count) ?? 0) == 0;
  }

  /// Startup reconciliation (item 3): finds broken books, preserves
  /// their progress/bookmarks/highlights as pending backup records
  /// (so re-importing the same book restores them automatically via
  /// [applyPendingBackupRecords]), then removes the broken rows so
  /// re-import is no longer refused as "duplicate". Healthy books and
  /// their records are untouched. When [sourceDirectory] is given,
  /// files in it that no book references and that are older than
  /// [orphanGrace] (leftovers of killed imports) are deleted; recent
  /// files are kept because an import may still be in flight.
  Future<LibraryReconcileReport> reconcileBrokenBooks({
    Directory? sourceDirectory,
    Duration orphanGrace = const Duration(hours: 1),
  }) async {
    final books = await db.select(db.books).get();
    final broken = <Book>[];
    var brokenReferencesKept = 0;
    for (final book in books) {
      if (!await isBookBroken(book)) continue;
      final source = book.sourcePath;
      if (source != null && sourceAccess.isExternalReference(source)) {
        // Referenced EPUB whose file moved / grant lapsed: keep the
        // row so re-selecting the file heals it with progress and
        // highlights untouched (1.0.6). Deleting it here would also
        // release the (possibly recoverable) permission.
        brokenReferencesKept++;
      } else {
        broken.add(book);
      }
    }
    var preservedRecords = 0;
    if (broken.isNotEmpty) {
      preservedRecords = await _preserveRecordsAsPending(broken);
      for (final book in broken) {
        await deleteBook(book.id);
      }
    }
    var orphansRemoved = 0;
    if (sourceDirectory != null && await sourceDirectory.exists()) {
      final referenced = <String>{
        for (final b in await db.select(db.books).get())
          if (b.sourcePath != null &&
              !sourceAccess.isExternalReference(b.sourcePath!))
            File(b.sourcePath!).absolute.path,
      };
      final cutoff = DateTime.now().subtract(orphanGrace);
      await for (final entity in sourceDirectory.list()) {
        if (entity is! File) continue;
        if (referenced.contains(entity.absolute.path)) continue;
        try {
          if ((await entity.stat()).modified.isBefore(cutoff)) {
            await entity.delete();
            orphansRemoved++;
          }
        } catch (_) {
          // Housekeeping only; never fail reconciliation over it.
        }
      }
    }
    return LibraryReconcileReport(
      brokenBooksRemoved: broken.length,
      preservedRecords: preservedRecords,
      orphanFilesRemoved: orphansRemoved,
      brokenReferencesKept: brokenReferencesKept,
    );
  }

  /// Preserves one book's progress/bookmarks/highlights as pending
  /// backup records before its row is deleted (broken-book
  /// re-import), so the fresh copy backfills them via
  /// [applyPendingBackupRecords] instead of losing them with the
  /// row. Returns the number of records preserved (0 if the book
  /// is already gone).
  Future<int> preserveBookRecordsAsPending(String bookId) async {
    final book = await getBook(bookId);
    if (book == null) return 0;
    return _preserveRecordsAsPending([book]);
  }

  /// Moves [broken] books' progress/bookmarks/highlights into the
  /// pending-backup blob, merging with whatever is already pending
  /// (existing pending rows for the same books are replaced by the
  /// fresher local ones). Returns the number of records preserved.
  Future<int> _preserveRecordsAsPending(List<Book> broken) async {
    final brokenIds = {for (final b in broken) b.id};
    final progress = await (db.select(
      db.readingProgresses,
    )..where((t) => t.bookId.isIn(brokenIds))).get();
    final bookmarks = await (db.select(
      db.bookmarks,
    )..where((t) => t.bookId.isIn(brokenIds))).get();
    final highlights = await (db.select(
      db.highlights,
    )..where((t) => t.bookId.isIn(brokenIds))).get();

    final bookRows = <Map<String, dynamic>>[];
    final progressRows = <Map<String, dynamic>>[];
    final bookmarkRows = <Map<String, dynamic>>[];
    final highlightRows = <Map<String, dynamic>>[];
    final existingRaw = await getSetting(pendingBackupSettingKey);
    if (existingRaw != null && existingRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(existingRaw);
        if (decoded is Map<String, dynamic>) {
          List<Map<String, dynamic>> rowsOf(String key) => [
            for (final r in (decoded[key] as List? ?? const []))
              if (r is Map) r.cast<String, dynamic>(),
          ];
          bookRows.addAll([
            for (final r in rowsOf('books'))
              if (!brokenIds.contains(r['id'])) r,
          ]);
          // Fresher local rows replace pending ones per category —
          // but only when the local side actually has rows. A
          // broken copy with no records of its own must not wipe
          // pending records an earlier backup left for the same
          // book (they are still waiting to backfill).
          progressRows.addAll([
            for (final r in rowsOf('progress'))
              if (progress.isEmpty || !brokenIds.contains(r['bookId'])) r,
          ]);
          bookmarkRows.addAll([
            for (final r in rowsOf('bookmarks'))
              if (bookmarks.isEmpty || !brokenIds.contains(r['bookId'])) r,
          ]);
          highlightRows.addAll([
            for (final r in rowsOf('highlights'))
              if (highlights.isEmpty || !brokenIds.contains(r['bookId'])) r,
          ]);
        }
      } catch (_) {
        // Corrupt pending blob is dropped, as in applyPendingBackup.
      }
    }
    bookRows.addAll([
      for (final b in broken)
        {
          'id': b.id,
          'title': b.title,
          'author': b.author,
          'format': b.format,
          'fileName': b.fileName,
          'totalWords': b.totalWords,
          'addedAt': b.addedAt,
          'lastOpenedAt': b.lastOpenedAt,
        },
    ]);
    progressRows.addAll([
      for (final p in progress)
        {
          'bookId': p.bookId,
          'chapterIndex': p.chapterIndex,
          'blockIndex': p.blockIndex,
          'charOffset': p.charOffset,
          'percent': p.percent,
          'finished': p.finished,
          'updatedAt': p.updatedAt,
        },
    ]);
    bookmarkRows.addAll([
      for (final b in bookmarks)
        {
          'bookId': b.bookId,
          'chapterIndex': b.chapterIndex,
          'blockIndex': b.blockIndex,
          'charOffset': b.charOffset,
          'chapterTitle': b.chapterTitle,
          'excerpt': b.excerpt,
          'createdAt': b.createdAt,
        },
    ]);
    highlightRows.addAll([
      for (final h in highlights)
        {
          'bookId': h.bookId,
          'chapterIndex': h.chapterIndex,
          'blockIndex': h.blockIndex,
          'startOffset': h.startOffset,
          'endBlockIndex': h.endBlockIndex,
          'endOffset': h.endOffset,
          'excerpt': h.excerpt,
          'colorArgb': h.colorArgb,
          'note': h.note,
          'createdAt': h.createdAt,
        },
    ]);
    await setSetting(
      pendingBackupSettingKey,
      jsonEncode({
        'format': backupFormat,
        'version': backupVersion,
        'books': bookRows,
        'progress': progressRows,
        'bookmarks': bookmarkRows,
        'highlights': highlightRows,
        'settings': const <String, dynamic>{},
      }),
    );
    return progress.length + bookmarks.length + highlights.length;
  }

  // ---------------------------------------------------------------------
  // Backup / restore — 1.0.3 (format in backup.dart)
  // ---------------------------------------------------------------------

  Future<String> exportBackup() => buildBackupJson(db);

  Future<BackupImportResult> importBackup(
    String jsonText, {
    required BackupImportMode mode,
  }) => applyBackupJson(db, jsonText, mode: mode);

  /// Re-applies backup records that were waiting for their book to be
  /// imported. Called after a book import and after a backup import.
  Future<int> applyPendingBackupRecords() => applyPendingBackup(db);
}
