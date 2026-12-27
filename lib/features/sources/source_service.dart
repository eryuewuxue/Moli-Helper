import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;

import '../../core/content_block.dart';
import '../../data/database.dart';
import '../../data/library_repository.dart';
import '../../import/epub_parser.dart';
import 'book_source.dart';
import 'legado_engine.dart';
import 'replace_rule.dart';
import 'source_http.dart';
import 'source_store.dart';

/// Extra metadata for an online book, stored in app_settings under
/// `online_meta:<bookId>` (no schema migration; rides along with backups).
class OnlineBookMeta {
  const OnlineBookMeta({
    required this.sourceUrl,
    required this.bookUrl,
    required this.tocUrl,
    this.resolvedBookUrl = '',
    this.sourceName = '',
    this.kind = '',
    this.lastChapter = '',
    this.intro = '',
    this.coverUrl = '',
    this.wordCountText = '',
    this.chapterCount = 0,
  });

  final String sourceUrl;
  final String bookUrl;

  /// Canonical URL returned by `bookInfo` when it differs from the
  /// click-through [bookUrl]; cached TOCs may live under either.
  final String resolvedBookUrl;
  final String tocUrl;
  final String sourceName;
  final String kind;
  final String lastChapter;
  final String intro;
  final String coverUrl;
  final String wordCountText;
  final int chapterCount;

  static String settingKey(String bookId) => 'online_meta:$bookId';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'sourceUrl': sourceUrl,
    'bookUrl': bookUrl,
    'resolvedBookUrl': resolvedBookUrl,
    'tocUrl': tocUrl,
    'sourceName': sourceName,
    'kind': kind,
    'lastChapter': lastChapter,
    'intro': intro,
    'coverUrl': coverUrl,
    'wordCountText': wordCountText,
    'chapterCount': chapterCount,
  };

  static OnlineBookMeta? tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return null;
      final sourceUrl = (m['sourceUrl'] ?? '').toString();
      final bookUrl = (m['bookUrl'] ?? '').toString();
      if (sourceUrl.isEmpty || bookUrl.isEmpty) return null;
      return OnlineBookMeta(
        sourceUrl: sourceUrl,
        bookUrl: bookUrl,
        resolvedBookUrl: (m['resolvedBookUrl'] ?? '').toString(),
        tocUrl: (m['tocUrl'] ?? '').toString(),
        sourceName: (m['sourceName'] ?? '').toString(),
        kind: (m['kind'] ?? '').toString(),
        lastChapter: (m['lastChapter'] ?? '').toString(),
        intro: (m['intro'] ?? '').toString(),
        coverUrl: (m['coverUrl'] ?? '').toString(),
        wordCountText: (m['wordCountText'] ?? '').toString(),
        chapterCount: (m['chapterCount'] is num)
            ? (m['chapterCount'] as num).toInt()
            : 0,
      );
    } catch (_) {
      return null;
    }
  }
}

String onlineBookId(String sourceUrl, String bookUrl) {
  final digest = md5.convert(utf8.encode('$sourceUrl|$bookUrl')).toString();
  return 'online_$digest';
}

/// Legado Max `<md>…</md>` intro rules return Markdown. The detail
/// page shows plain text, so degrade the Markdown syntax (headings,
/// emphasis, links, images, lists, …) to readable text instead of
/// leaking the markers.
String _markdownIntroToPlainText(String markdown) {
  var text = markdown.replaceAll('\r\n', '\n');
  // Fenced code blocks keep their content, lose the fences.
  text = text.replaceAll(RegExp(r'^[ \t]*```[^\n]*$', multiLine: true), '');
  // Images first (they share the link syntax): keep the alt text.
  text = text.replaceAllMapped(
    RegExp(r'!\[([^\]]*)\]\([^)]*\)'),
    (m) => m.group(1) ?? '',
  );
  // Inline and reference links keep their visible text.
  text = text.replaceAllMapped(
    RegExp(r'\[([^\]]+)\]\([^)]*\)'),
    (m) => m.group(1) ?? '',
  );
  text = text.replaceAllMapped(
    RegExp(r'\[([^\]]+)\]\[[^\]]*\]'),
    (m) => m.group(1) ?? '',
  );
  // Autolinks keep the address itself.
  text = text.replaceAllMapped(
    RegExp(r'<((?:https?|ftp)://[^>\s]+)>'),
    (m) => m.group(1) ?? '',
  );
  // Line-level structure.
  final lines = <String>[];
  for (final rawLine in text.split('\n')) {
    var line = rawLine;
    if (RegExp(r'^[ \t]*([-*_])(?:[ \t]*\1){2,}[ \t]*$').hasMatch(line)) {
      continue; // horizontal rule
    }
    line = line.replaceFirst(RegExp(r'^[ \t]{0,3}#{1,6}[ \t]+'), '');
    line = line.replaceFirst(RegExp(r'^[ \t]{0,3}>[ \t]?'), '');
    line = line.replaceFirstMapped(
      RegExp(r'^([ \t]*)[-*+][ \t]+'),
      (m) => '${m.group(1)}• ',
    );
    lines.add(line);
  }
  text = lines.join('\n');
  // Inline emphasis/code, strongest first so nested markers unwind.
  text = text.replaceAllMapped(
    RegExp(r'\*\*([^*]+)\*\*'),
    (m) => m.group(1) ?? '',
  );
  text = text.replaceAllMapped(RegExp(r'__([^_]+)__'), (m) => m.group(1) ?? '');
  text = text.replaceAllMapped(RegExp(r'~~([^~]+)~~'), (m) => m.group(1) ?? '');
  text = text.replaceAllMapped(
    RegExp(r'\*([^*\n]+)\*'),
    (m) => m.group(1) ?? '',
  );
  text = text.replaceAllMapped(
    RegExp(r'(^|[^A-Za-z0-9_])_([^_\n]+)_(?![A-Za-z0-9_])'),
    (m) => '${m.group(1)}${m.group(2)}',
  );
  text = text.replaceAllMapped(RegExp(r'`([^`\n]+)`'), (m) => m.group(1) ?? '');
  // Any HTML mixed into the Markdown: <br> becomes a line break,
  // other tags are dropped.
  text = text.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
  text = text.replaceAll(RegExp(r'<[^>]+>'), '');
  // Escaped punctuation loses its backslash.
  text = text.replaceAllMapped(
    RegExp(r'\\([\\`*_{}\[\]()#+\-.!>])'),
    (m) => m.group(1) ?? '',
  );
  return text
      .split('\n')
      .map((line) => line.replaceAll(RegExp(r'[ \t]+$'), ''))
      .join('\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

/// Legado `<useweb>`/`<usehtml>` intro rules return an HTML template (with
/// inline `<style>`/markup). The detail page shows plain text, so reduce the
/// rendered template to its readable text instead of leaking markup and CSS.
/// Legado Max `<md>` intros get the same treatment for Markdown.
String cleanSourceIntro(String intro) {
  final text = intro.trim();
  if (text.isEmpty) return intro;
  final lower = text.toLowerCase();
  if (lower.contains('<md>')) {
    final degraded = text.replaceAllMapped(
      RegExp(r'<md>(.*?)</md>', caseSensitive: false, dotAll: true),
      (m) => _markdownIntroToPlainText(m.group(1) ?? ''),
    );
    if (degraded != text) return degraded.trim();
    // An unclosed <md> still marks the rest as Markdown.
    final open = lower.indexOf('<md>');
    final before = text.substring(0, open).trim();
    final after = _markdownIntroToPlainText(text.substring(open + 4));
    return [before, after].where((part) => part.isNotEmpty).join('\n');
  }
  if (!lower.startsWith('<useweb>') && !lower.startsWith('<usehtml>')) {
    return intro;
  }
  try {
    final fragment = html_parser.parseFragment(text);
    for (final el in fragment.querySelectorAll('style,script')) {
      el.remove();
    }
    const blockTags = <String>{
      'p',
      'div',
      'li',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'tr',
      'section',
      'article',
      'blockquote',
    };
    final out = StringBuffer();
    var endsWithNewline = true;
    void newline() {
      if (!endsWithNewline) {
        out.write('\n');
        endsWithNewline = true;
      }
    }

    void walk(html_dom.Node node) {
      if (node is html_dom.Text) {
        final data = node.data.replaceAll(RegExp(r'[ \t\r\n]+'), ' ');
        if (data.trim().isEmpty && endsWithNewline) return;
        out.write(data);
        if (data.trim().isNotEmpty) endsWithNewline = false;
        return;
      }
      if (node is! html_dom.Element) {
        for (final child in node.nodes) {
          walk(child);
        }
        return;
      }
      final tag = node.localName?.toLowerCase() ?? '';
      if (tag == 'br') {
        out.write('\n');
        endsWithNewline = true;
        return;
      }
      final isBlock = blockTags.contains(tag);
      if (isBlock) newline();
      for (final child in node.nodes) {
        walk(child);
      }
      if (isBlock) newline();
    }

    for (final node in fragment.nodes) {
      walk(node);
    }
    final cleaned = out
        .toString()
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .where((line) => line.isNotEmpty)
        .join('\n')
        .trim();
    return cleaned;
  } catch (_) {
    return text;
  }
}

int parseChineseCount(String text) {
  final t = text.replaceAll(',', '').trim();
  final m = RegExp(r'([0-9]+(?:\.[0-9]+)?)\s*(万|亿)?').firstMatch(t);
  if (m == null) return 0;
  final n = double.tryParse(m.group(1) ?? '') ?? 0;
  final unit = m.group(2);
  if (unit == '万') return (n * 10000).round();
  if (unit == '亿') return (n * 100000000).round();
  return n.round();
}

/// Bridges the Legado source engine with the local library (1.1.0).
class SourceService {
  SourceService(this.repository);

  static SourceService? _shared;

  /// App-wide service bound to [repository]; UI screens use this so the
  /// engine cache (and its QuickJS runtimes) is shared.
  static SourceService instanceFor(LibraryRepository repository) {
    final existing = _shared;
    if (existing != null && identical(existing.repository, repository)) {
      return existing;
    }
    final service = SourceService(repository);
    _shared = service;
    return service;
  }

  final LibraryRepository repository;
  final Map<String, LegadoEngine> _engines = <String, LegadoEngine>{};
  final Map<String, BookSource> _engineSources = <String, BookSource>{};
  final Map<String, Future<Object?>> _inflight = <String, Future<Object?>>{};

  /// Collapses identical reads that are already in flight (detail page
  /// background load + 目录/阅读 taps used to race two bookInfo/chapters
  /// passes on the same single-threaded JS runtime).
  Future<T> _join<T>(String key, Future<T> Function() start) {
    final running = _inflight[key];
    if (running != null) return running.then((value) => value as T);
    late final Future<T> future;
    future = start().whenComplete(() {
      if (identical(_inflight[key], future)) _inflight.remove(key);
    });
    _inflight[key] = future;
    return future;
  }

  LegadoEngine engineFor(BookSource source) {
    final cached = _engines[source.key];
    if (cached != null && identical(_engineSources[source.key], source)) {
      return cached;
    }
    cached?.dispose();
    final engine = LegadoEngine(
      source,
      readVariable: () =>
          BookSourceStore.instance.variable(source.bookSourceUrl),
      writeVariable: (value) {
        unawaited(
          BookSourceStore.instance.setVariable(source.bookSourceUrl, value),
        );
      },
      readLoginInfo: () =>
          BookSourceStore.instance.loginInfo(source.bookSourceUrl),
      writeLoginInfo: (value) {
        unawaited(
          BookSourceStore.instance.setLoginInfo(source.bookSourceUrl, value),
        );
      },
      readLoginHeader: () =>
          BookSourceStore.instance.loginHeader(source.bookSourceUrl),
      writeLoginHeader: (value) {
        unawaited(
          BookSourceStore.instance.setLoginHeader(source.bookSourceUrl, value),
        );
      },
      readSourceValue: (key) =>
          BookSourceStore.instance.sourceValue(source.bookSourceUrl, key),
      writeSourceValue: (key, value) {
        unawaited(
          BookSourceStore.instance.setSourceValue(
            source.bookSourceUrl,
            key,
            value,
          ),
        );
      },
      androidId: () => BookSourceStore.instance.sourceDeviceId,
      cacheDirectoryProvider: () =>
          BookSourceStore.instance.sourceCacheDirectoryPath,
    );
    _engines[source.key] = engine;
    _engineSources[source.key] = source;
    return engine;
  }

  // ------------------------------------------------------------- discovery

  Future<List<SourceBookItem>> search(
    BookSource source,
    String keyword, {
    int page = 1,
  }) => engineFor(source).search(keyword, page: page);

  Future<List<SourceCategory>> exploreCategories(BookSource source) =>
      engineFor(source).exploreCategories();

  Future<List<SourceCategory>> selectCategory(
    BookSource source,
    SourceCategory category,
    String value, {
    Map<String, String> selectedValues = const <String, String>{},
  }) =>
      engineFor(source)
          .selectCategory(category, value, selectedValues: selectedValues);

  Future<List<SourceBookItem>> exploreList(
    BookSource source,
    SourceCategory category,
    int page, {
    String key = '',
  }) => engineFor(source).exploreList(category, page, key: key);

  Future<List<String>> runLoginAction(
    BookSource source,
    String action, {
    Map<String, String> loginInfo = const <String, String>{},
  }) => engineFor(source).runLoginAction(action, loginInfo: loginInfo);

  Future<SourceBookInfo> bookInfo(BookSource source, String bookUrl) async {
    final info = await _join(
      'bookInfo|${source.key}|$bookUrl',
      () => engineFor(source).bookInfo(bookUrl),
    );
    final cleaned = cleanSourceIntro(info.intro);
    if (cleaned == info.intro) return info;
    return SourceBookInfo(
      bookUrl: info.bookUrl,
      tocUrl: info.tocUrl,
      name: info.name,
      author: info.author,
      coverUrl: info.coverUrl,
      intro: cleaned,
      kind: info.kind,
      lastChapter: info.lastChapter,
      wordCount: info.wordCount,
      downloadUrls: info.downloadUrls,
      canReName: info.canReName,
    );
  }

  /// Runs a source event callback (custom button / addBookShelf …).
  Future<({List<String> toasts, bool reGetBook, bool refreshToc})>
  runSourceEvent(
    BookSource source,
    String event, {
    Map<String, dynamic> book = const <String, dynamic>{},
    Map<String, dynamic> chapter = const <String, dynamic>{},
    bool isLongClick = false,
    String buttonTitle = '',
    String action = '',
  }) => engineFor(source).runSourceEvent(
    event,
    book: book,
    chapter: chapter,
    isLongClick: isLongClick,
    buttonTitle: buttonTitle,
    action: action,
  );

  Future<List<SourceChapterItem>> chapters(
    BookSource source,
    SourceBookInfo info, {
    void Function(List<SourceChapterItem> partial, bool complete)? onPartial,
  }) =>
      _join('chapters|${source.key}|${info.bookUrl}|${info.tocUrl}', () async {
        final toc = await engineFor(source)
            .chapters(info, onPartial: onPartial);
        if (toc.isNotEmpty) {
          await _storeCachedChapters(source, info.bookUrl, toc);
        }
        return toc;
      });

  /// Converts a source TOC into the [ChapterMeta] rows the reader's
  /// 目录 lists: index = position in the TOC, volume rows carry `kind:
  /// 'volume'` and a null locator when the source gave none. Shared by
  /// the preview reader and the online detail page's 目录 drawer so both
  /// always show identical rows and indices.
  static List<ChapterMeta> chapterMetasFromToc(List<SourceChapterItem> toc) => [
    for (var i = 0; i < toc.length; i++)
      // Locator/VIP stay lazy: building metas for a 1500-chapter
      // TOC must not evaluate every chapterUrl rule up front.
      ChapterMeta.lazy(
        index: i,
        title: toc[i].title,
        wordCount: 0,
        resolveLocator: () =>
            toc[i].isVolume && toc[i].locator.isEmpty ? null : toc[i].locator,
        kind: toc[i].isVolume ? 'volume' : 'chapter',
        resolveIsVip: () => toc[i].isVip,
        resolveIsPay: () => toc[i].isPay,
      ),
  ];

  // ------------------------------------------------------------- toc cache

  /// Persistent online TOC cache keyed by source + book URL (app_settings,
  /// no schema migration). The preview reader and the detail page's 目录 used
  /// to refetch `bookInfo` + the full chapter list every time the book was
  /// reopened; with this cache only the first open pays for the network.
  static String tocCacheKey(String sourceUrl, String bookUrl) =>
      'source_toc_v1:$sourceUrl\n$bookUrl';

  final Map<String, List<SourceChapterItem>> _tocMemory =
      <String, List<SourceChapterItem>>{};

  Future<List<SourceChapterItem>?> cachedChapters(
    BookSource source,
    String bookUrl,
  ) async {
    if (bookUrl.trim().isEmpty) return null;
    final key = tocCacheKey(source.bookSourceUrl, bookUrl.trim());
    final memory = _tocMemory[key];
    if (memory != null) return memory;
    try {
      final parsed = _decodeCachedToc(await repository.getSetting(key));
      if (parsed == null || parsed.isEmpty) return null;
      _tocMemory[key] = parsed;
      return parsed;
    } catch (_) {
      // A corrupt cache row must behave like a cache miss.
      return null;
    }
  }

  /// Chapter list preferring the cached TOC for [bookUrl], falling back to
  /// `bookInfo` + `chapters`. Pass [forceRefresh] to bypass the cache.
  Future<List<SourceChapterItem>> chaptersWithCache(
    BookSource source,
    String bookUrl, {
    SourceBookInfo? info,
    bool forceRefresh = false,
    void Function(List<SourceChapterItem> partial, bool complete)? onPartial,
  }) async {
    final requestedUrl = bookUrl.trim();
    if (!forceRefresh) {
      final cached = await cachedChapters(source, requestedUrl);
      if (cached != null && cached.isNotEmpty) {
        onPartial?.call(cached, true);
        return cached;
      }
    }
    final resolved = info ?? await bookInfo(source, requestedUrl);
    // Only the complete TOC is cached (below); partial pages are
    // for display/reading while the rest loads in the background.
    final toc = await chapters(source, resolved, onPartial: onPartial);
    if (toc.isNotEmpty &&
        requestedUrl.isNotEmpty &&
        requestedUrl != resolved.bookUrl) {
      await _storeCachedChapters(source, requestedUrl, toc);
    }
    return toc;
  }

  Future<void> _storeCachedChapters(
    BookSource source,
    String bookUrl,
    List<SourceChapterItem> toc,
  ) async {
    final url = bookUrl.trim();
    if (toc.isEmpty || url.isEmpty) return;
    final key = tocCacheKey(source.bookSourceUrl, url);
    _tocMemory[key] = toc;
    try {
      await repository.setSetting(key, _encodeCachedToc(toc));
    } catch (_) {
      // Cache persistence is best-effort; the chapter list is still returned.
    }
  }

  static String _encodeCachedToc(List<SourceChapterItem> toc) => jsonEncode([
    for (final chapter in toc)
      [
        chapter.title,
        chapter.locator,
        chapter.updateTime,
        chapter.isVolume ? 1 : 0,
        chapter.isVip ? 1 : 0,
        chapter.isPay ? 1 : 0,
      ],
  ]);

  static List<SourceChapterItem>? _decodeCachedToc(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! List) return null;
      final items = <SourceChapterItem>[];
      for (final row in data) {
        if (row is! List || row.length < 2) continue;
        items.add(
          SourceChapterItem(
            title: row[0]?.toString() ?? '',
            locator: row[1]?.toString() ?? '',
            updateTime: row.length > 2 ? (row[2]?.toString() ?? '') : '',
            isVolume:
                row.length > 3 &&
                (row[3] == 1 || row[3] == true || row[3] == '1'),
            isVip:
                row.length > 4 &&
                (row[4] == 1 || row[4] == true || row[4] == '1'),
            isPay:
                row.length > 5 &&
                (row[5] == 1 || row[5] == true || row[5] == '1'),
          ),
        );
      }
      return items;
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------- shelf ops

  Future<OnlineBookMeta?> metaFor(String bookId) async =>
      OnlineBookMeta.tryParse(
        await repository.getSetting(OnlineBookMeta.settingKey(bookId)),
      );

  Future<Book?> findOnlineBook(String sourceUrl, String bookUrl) async {
    final id = onlineBookId(sourceUrl, bookUrl);
    return repository.getBook(id);
  }

  /// Drops the in-memory TOC cache for one book (called when the book is
  /// removed from the shelf; the persisted copy is deleted with its row).
  void forgetBookToc(String bookUrl, {String? sourceUrl}) {
    final url = bookUrl.trim();
    if (url.isEmpty) return;
    final source = sourceUrl?.trim() ?? '';
    if (source.isNotEmpty) _tocMemory.remove(tocCacheKey(source, url));
    _tocMemory.removeWhere((key, _) => key.endsWith('\n$url'));
  }

  String _pick(String? preferred, String fallback, String empty) {
    final value = (preferred ?? '').trim();
    if (value.isNotEmpty) return value;
    final other = fallback.trim();
    return other.isEmpty ? empty : other;
  }

  OnlineBookMeta _metaFor(
    BookSource source,
    SourceBookItem item,
    SourceBookInfo? info, {
    required int chapterCount,
  }) {
    return OnlineBookMeta(
      sourceUrl: source.bookSourceUrl,
      bookUrl: item.bookUrl,
      resolvedBookUrl: (info?.bookUrl ?? '').trim(),
      tocUrl: info?.tocUrl ?? '',
      sourceName: source.bookSourceName,
      kind: _pick(info?.kind, item.kind, ''),
      lastChapter: _pick(info?.lastChapter, item.lastChapter, ''),
      intro: cleanSourceIntro(_pick(info?.intro, item.intro, '')),
      coverUrl: _pick(info?.coverUrl, item.coverUrl, ''),
      wordCountText: _pick(info?.wordCount, item.wordCount, ''),
      chapterCount: chapterCount,
    );
  }

  Future<void> _insertOnlineBook({
    required String id,
    required BookSource source,
    required SourceBookItem item,
    required SourceBookInfo? info,
    required OnlineBookMeta meta,
    required List<SourceChapterItem> toc,
    required int now,
    bool replaceChapters = false,
  }) async {
    final title = _pick(info?.name, item.title, '未命名');
    final author = _pick(info?.author, item.author, '佚名');
    await repository.db.transaction(() async {
      await repository.db
          .into(repository.db.books)
          .insertOnConflictUpdate(
            BooksCompanion.insert(
              id: id,
              title: title,
              author: Value(author),
              format: 'online',
              fileName: source.bookSourceName,
              totalWords: Value(parseChineseCount(meta.wordCountText)),
              addedAt: now,
              sourcePath: Value(item.bookUrl),
              sourceBytes: const Value(0),
            ),
          );
      if (replaceChapters) {
        await (repository.db.delete(
          repository.db.chapters,
        )..where((t) => t.bookId.equals(id))).go();
      }
      if (toc.isNotEmpty) {
        final rows = <ChaptersCompanion>[];
        for (var i = 0; i < toc.length; i++) {
          rows.add(
            ChaptersCompanion.insert(
              bookId: id,
              idx: i,
              title: toc[i].title,
              blocksJson: '',
              locator: Value(
                toc[i].isVolume && toc[i].locator.isEmpty
                    ? null
                    : toc[i].locator,
              ),
              kind: Value(toc[i].isVolume ? 'volume' : 'chapter'),
            ),
          );
        }
        for (var start = 0; start < rows.length; start += 200) {
          final end = (start + 200).clamp(0, rows.length);
          final chunk = rows.sublist(start, end);
          await repository.db.batch(
            (batch) => batch.insertAll(repository.db.chapters, chunk),
          );
        }
      }
      await repository.db
          .into(repository.db.appSettings)
          .insertOnConflictUpdate(
            AppSettingsCompanion(
              key: Value(OnlineBookMeta.settingKey(id)),
              value: Value(jsonEncode(meta.toJson())),
            ),
          );
    });
  }

  /// Adds one search/explore result to the shelf. Reuses the detail page's
  /// already-loaded [info] and any cached TOC before touching the network.
  Future<String> addToShelf(
    BookSource source,
    SourceBookItem item, {
    SourceBookInfo? info,
  }) async {
    final id = onlineBookId(source.bookSourceUrl, item.bookUrl);
    final existing = await repository.getBook(id);
    if (existing != null) return id;

    final resolved = info ?? await bookInfo(source, item.bookUrl);
    var toc = await cachedChapters(source, item.bookUrl);
    if (toc == null || toc.isEmpty) {
      toc = await chapters(source, resolved);
    }
    if (toc.isEmpty) {
      throw SourceRuleException('这个书源没有返回目录，暂时无法加入书架');
    }
    await _storeCachedChapters(source, item.bookUrl, toc);
    if (resolved.bookUrl.trim().isNotEmpty &&
        resolved.bookUrl.trim() != item.bookUrl.trim()) {
      await _storeCachedChapters(source, resolved.bookUrl.trim(), toc);
    }
    final meta = _metaFor(source, item, resolved, chapterCount: toc.length);
    await _insertOnlineBook(
      id: id,
      source: source,
      item: item,
      info: resolved,
      meta: meta,
      toc: toc,
      now: DateTime.now().millisecondsSinceEpoch,
    );
    await _tryCacheCover(id, source, meta.coverUrl);
    return id;
  }

  /// Optimistic shelf add: writes the shelf row at once from [item] plus
  /// whatever [info]/cached TOC is on hand, then completes missing detail
  /// and chapters in the background. The caller can reload the shelf
  /// immediately instead of showing a waiting state; if the background
  /// pass finds no TOC at all the provisional row is rolled back.
  Future<({String id, Future<void> completion})> addToShelfInstant(
    BookSource source,
    SourceBookItem item, {
    SourceBookInfo? info,
  }) async {
    final id = onlineBookId(source.bookSourceUrl, item.bookUrl);
    final existing = await repository.getBook(id);
    if (existing != null) {
      return (id: id, completion: Future<void>.value());
    }
    final cached = await cachedChapters(source, item.bookUrl);
    final initialToc = cached ?? const <SourceChapterItem>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    final meta = _metaFor(source, item, info, chapterCount: initialToc.length);
    await _insertOnlineBook(
      id: id,
      source: source,
      item: item,
      info: info,
      meta: meta,
      toc: initialToc,
      now: now,
    );
    final needsHydration =
        info == null || initialToc.isEmpty || meta.tocUrl.trim().isEmpty;
    final completion = () async {
      await _tryCacheCover(id, source, meta.coverUrl);
      if (!needsHydration) return;
      try {
        var resolved = info;
        resolved ??= await bookInfo(source, item.bookUrl);
        var toc = initialToc;
        if (toc.isEmpty) {
          toc = await chapters(source, resolved);
          if (toc.isEmpty) {
            throw SourceRuleException('这个书源没有返回目录，暂时无法加入书架');
          }
          await _storeCachedChapters(source, item.bookUrl, toc);
          if (resolved.bookUrl.trim().isNotEmpty &&
              resolved.bookUrl.trim() != item.bookUrl.trim()) {
            await _storeCachedChapters(source, resolved.bookUrl.trim(), toc);
          }
        }
        if (await repository.getBook(id) == null) return;
        final updatedMeta = _metaFor(
          source,
          item,
          resolved,
          chapterCount: toc.length,
        );
        await _insertOnlineBook(
          id: id,
          source: source,
          item: item,
          info: resolved,
          meta: updatedMeta,
          toc: toc,
          now: now,
          replaceChapters: initialToc.isEmpty && toc.isNotEmpty,
        );
      } catch (error) {
        var hasChapters = false;
        try {
          hasChapters = (await repository.getChapterMetas(id)).isNotEmpty;
          if (!hasChapters && await repository.getBook(id) != null) {
            await repository.deleteBook(id);
          }
        } catch (_) {
          // Rollback is best-effort; the original error is more useful.
        }
        // A cached TOC already makes the shelf entry usable; a failed
        // background metadata refresh must not fail the add.
        if (hasChapters) return;
        rethrow;
      }
    }();
    return (id: id, completion: completion);
  }

  /// Fetches a remote cover with the source's headers and the same guarded
  /// transport used by chapters. Detail pages use this for previews that are
  /// not on the shelf yet; failures simply leave the generated cover visible.
  Future<Uint8List?> fetchCoverBytes(BookSource source, String coverUrl) async {
    return (await _downloadCover(source, coverUrl))?.bytes;
  }

  Future<({Uint8List bytes, String mime})?> _downloadCover(
    BookSource source,
    String coverUrl,
  ) async {
    if (coverUrl.trim().isEmpty) return null;
    try {
      Map<String, String> headers;
      try {
        headers = await engineFor(source).headersForRequest();
      } catch (_) {
        headers = source.header;
      }
      final res = await SourceHttp.request(
        coverUrl,
        headers: headers,
        maxBytes: 4 * 1024 * 1024,
      );
      final downloaded = res.bytes;
      if (downloaded == null ||
          downloaded.length < 128 ||
          downloaded.length > 4 * 1024 * 1024) {
        return null;
      }
      var bytes = downloaded;
      // coverDecodeJs may unscramble the payload; a hook failure
      // keeps the original bytes (engine guarantee).
      if (source.coverDecodeJs.isNotEmpty) {
        try {
          bytes = await engineFor(source)
              .decodeCoverBytes(bytes, coverUrl: coverUrl);
        } catch (_) {}
        if (bytes.length < 128 || bytes.length > 8 * 1024 * 1024) {
          return null;
        }
      }
      var mime = (res.contentType ?? '').split(';').first.trim().toLowerCase();
      // After coverDecodeJs the declared type may describe the
      // scrambled payload; magic bytes win when they disagree.
      final magic = _imageMimeFromMagic(bytes);
      if (magic != null && source.coverDecodeJs.isNotEmpty) mime = magic;
      if (!mime.startsWith('image/')) {
        final lower = coverUrl.toLowerCase();
        if (lower.contains('.png')) {
          mime = 'image/png';
        } else if (lower.contains('.webp')) {
          mime = 'image/webp';
        } else if (lower.contains('.gif')) {
          mime = 'image/gif';
        } else {
          mime = 'image/jpeg';
        }
      }
      return (bytes: bytes, mime: mime);
    } catch (_) {
      return null;
    }
  }

  Future<void> _tryCacheCover(
    String bookId,
    BookSource source,
    String coverUrl,
  ) async {
    final downloaded = await _downloadCover(source, coverUrl);
    if (downloaded == null) return;
    final bytes = downloaded.bytes;
    final mime = downloaded.mime;
    try {
      final db = repository.db;
      final assetId = await db
          .into(db.bookAssets)
          .insert(
            BookAssetsCompanion.insert(
              bookId: bookId,
              mimeType: mime,
              bytes: bytes,
            ),
          );
      await (db.update(db.books)..where((t) => t.id.equals(bookId))).write(
        BooksCompanion(coverAssetId: Value(assetId)),
      );
    } catch (_) {
      // Cover is a nicety; the generated fallback cover is fine.
    }
  }

  /// Called by LibraryRepository.loadChapterContent for online books.
  Future<LoadedChapterContent> loadChapter(Book book, Chapter chapter) async {
    final meta = await metaFor(book.id);
    if (meta == null) {
      throw SourceRuleException('找不到这本书的书源信息，请从书源重新加入书架');
    }
    final source = BookSourceStore.instance.byUrl(meta.sourceUrl);
    if (source == null) {
      throw SourceRuleException('这本书的书源已被删除，请重新导入书源后再试');
    }
    final locator = chapter.locator;
    if (locator == null || locator.isEmpty) {
      throw SourceRuleException('章节地址缺失');
    }
    return _loadChapterFromSource(
      source,
      meta.bookUrl,
      locator,
      bookName: book.title,
      chapterTitle: chapter.title,
    );
  }

  /// Loads one online chapter straight from its source for the detail page's
  /// preview reader (book not on the shelf yet, so there is no shelf row /
  /// OnlineBookMeta). Never writes to the library.
  Future<LoadedChapterContent> loadChapterPreview(
    BookSource source, {
    required String bookUrl,
    required String locator,
    String? bookName,
    String? chapterTitle,
  }) {
    if (locator.trim().isEmpty) {
      throw SourceRuleException('章节地址缺失');
    }
    return _loadChapterFromSource(
      source,
      bookUrl,
      locator,
      bookName: bookName,
      chapterTitle: chapterTitle,
      // Preview bypasses LibraryRepository, so apply 替换净化 here
      // with the same id the book will have on the shelf.
      replaceBookId: onlineBookId(source.bookSourceUrl, bookUrl),
    );
  }

  Future<LoadedChapterContent> _loadChapterFromSource(
    BookSource source,
    String bookUrl,
    String locator, {
    String? bookName,
    String? chapterTitle,
    String? replaceBookId,
  }) async {
    final html = await engineFor(source).chapterContent(
      locator,
      bookUrl: bookUrl,
      bookName: bookName,
      chapterTitle: chapterTitle,
    );
    if (html.trim().isEmpty) {
      throw SourceRuleException('这一章没有取到正文，请稍后点刷新重试');
    }
    final assets = <int, Uint8List>{};
    var nextAssetId = 1;
    final blocks = _onlineContentBlocks(
      html,
      docDir: bookUrl,
      ensureBytesAsset: (Uint8List data, String mimeHint) {
        final id = nextAssetId++;
        assets[id] = data;
        return (
          id: id,
          mimeType: mimeHint.trim().isEmpty
              ? 'image/png'
              : mimeHint.trim().toLowerCase(),
        );
      },
    );
    if (blocks.isEmpty) {
      throw SourceRuleException('这一章没有可显示的正文，请稍后点刷新重试');
    }
    return LoadedChapterContent(
      blocks: replaceBookId == null
          ? blocks
          : ReplaceRuleStore.instance.applyToBlocks(blocks, replaceBookId),
      assets: assets,
      fonts: const [],
      fixedLayout: false,
    );
  }

  static String? _imageMimeFromMagic(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return 'image/gif';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    return null;
  }

  /// One-line description for a source result (kind · 作者 · 字数).
  static String summarize(SourceBookItem item) {
    final parts = <String>[];
    if (item.author.trim().isNotEmpty) parts.add(item.author.trim());
    if (item.kind.trim().isNotEmpty) parts.add(item.kind.trim());
    if (item.wordCount.trim().isNotEmpty) parts.add(item.wordCount.trim());
    return parts.join(' · ');
  }
}

final RegExp _onlineBlockTag = RegExp(
  r'<\s*/?\s*(?:p|div|h[1-6]|ul|ol|li|blockquote|section|article|pre|table|hr|figure|header|footer|aside|main|nav|dl|dt|dd)\b',
  caseSensitive: false,
);
final RegExp _onlineLineBreak = RegExp(r'<\s*br\b[^>]*>', caseSensitive: false);

/// Online chapters are often plain text with newline separated paragraphs
/// (or `<br>` separated). The HTML walker collapses whitespace into a single
/// paragraph, so split those lines into real paragraph blocks unless the
/// markup already uses block elements.
List<ContentBlock> _onlineContentBlocks(
  String content, {
  required String docDir,
  required ({int id, String mimeType}) Function(Uint8List, String)
  ensureBytesAsset,
}) {
  ({int id, String mimeType})? ensureAsset(String url, {String? mimeHint}) =>
      null;
  if (!_onlineBlockTag.hasMatch(content)) {
    final normalized = content
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(_onlineLineBreak, '\n');
    final lines = normalized.split('\n');
    if (lines.length > 1) {
      final blocks = <ContentBlock>[];
      for (final rawLine in lines) {
        final line = rawLine.trim();
        if (line.isEmpty) continue;
        blocks.addAll(
          htmlToContentBlocks(
            '<p>$line</p>',
            docDir: docDir,
            ensureAsset: ensureAsset,
            ensureBytesAsset: ensureBytesAsset,
          ),
        );
      }
      if (blocks.isNotEmpty) return blocks;
    }
  }
  return htmlToContentBlocks(
    content,
    docDir: docDir,
    ensureAsset: ensureAsset,
    ensureBytesAsset: ensureBytesAsset,
  );
}
