import 'dart:convert';

import 'package:drift/drift.dart' show Value;

import '../../core/content_block.dart';
import '../../data/chapter_codec.dart';
import '../../data/database.dart';
import '../../data/library_repository.dart';
import 'extension_aggregate.dart';
import 'extension_http.dart';
import 'extension_models.dart';
import 'extension_runtime.dart';
import 'system_proxy.dart';

/// 扩展存储与服务：扩展列表/脚本/storage/Cookie 持久化在 app_settings，
/// 运行时按扩展缓存；加入书架的扩展书 format='extension'，
/// 章节行 locator 存 chapterId，正文打开时现取并缓存进 chapters。
class ExtensionStore {
  ExtensionStore(this.repository);

  final LibraryRepository repository;

  static const _listKey = 'extensions_v1';
  static String _storageKey(String id) => 'ext_storage:$id';
  static String bookMetaKey(String bookId) => 'ext_book:$bookId';

  final Map<String, ExtensionRuntime> _runtimes = {};
  ExtensionUiHandler? uiHandler;
  void Function(ExtensionLogEntry)? onLog;

  Future<List<InstalledExtension>> list() async {
    final raw = await repository.getSetting(_listKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw) as List;
      return [
        for (final e in decoded)
          if (e is Map) InstalledExtension.fromJson(e.cast<String, dynamic>()),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _saveList(List<InstalledExtension> items) async {
    await repository.setSetting(
      _listKey,
      jsonEncode([for (final e in items) e.toJson()]),
    );
  }

  /// 导入脚本：沙盒校验 config 与函数表，同 id 视为更新。
  Future<InstalledExtension> importScript(String script) async {
    if (script.trim().isEmpty) {
      throw const FormatException('扩展脚本为空');
    }
    if (script.length > 2 * 1024 * 1024) {
      throw const FormatException('扩展脚本超过 2MB 上限');
    }
    final config = ExtensionRuntime.extractConfig(script);
    if (config.type != 'book') {
      throw FormatException(
        '扩展 ${config.name} 是 ${config.type} 类型，第一期只支持 book 类型',
      );
    }
    final items = await list();
    final installed = InstalledExtension(
      config: config,
      script: script,
      installedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final next = [
      for (final e in items)
        if (e.config.id != config.id) e,
      installed,
    ];
    await _saveList(next);
    _runtimes.remove(config.id)?.dispose();
    return installed;
  }

  Future<InstalledExtension> importFromUrl(String url) async {
    // 与扩展请求一致：原生 OkHttp 优先（TLS 指纹）、走系统代理，
    // 通道不可用回退 Dart，避免代理模式/WAF 下导入拉取失败。
    await SystemProxy.ensureFresh();
    final uri = Uri.parse(url);
    final proxy = proxyFromDirective(SystemProxy.routeFor(uri).directive);
    final request = ExtensionHttpRequest(
      method: 'GET',
      url: uri,
      headers: const {'User-Agent': ExtensionRuntime.defaultUserAgent},
      timeoutMs: 60000,
      proxyHost: proxy?.host,
      proxyPort: proxy?.port,
      proxyType: proxy == null ? null : 'http',
    );
    ExtensionHttpResponse response;
    try {
      response = await ExtensionHttp.requestViaNative(request);
    } on ExtensionHttpUnavailable {
      response = await ExtensionHttp.requestViaDart(
        request,
        defaultUserAgent: ExtensionRuntime.defaultUserAgent,
      );
    }
    if (response.status != 200) {
      throw FormatException('下载扩展失败：HTTP ${response.status}（$url）');
    }
    return importScript(utf8.decode(response.bodyBytes));
  }

  Future<void> setEnabled(String id, bool enabled) async {
    final items = await list();
    await _saveList([
      for (final e in items)
        e.config.id == id ? e.copyWith(enabled: enabled) : e,
    ]);
    if (!enabled) _runtimes.remove(id)?.dispose();
  }

  Future<void> remove(String id) async {
    final items = await list();
    await _saveList([
      for (final e in items)
        if (e.config.id != id) e,
    ]);
    _runtimes.remove(id)?.dispose();
    await repository.deleteSetting(_storageKey(id));
  }

  ExtensionRuntime runtimeFor(InstalledExtension extension) {
    return _runtimes.putIfAbsent(
      extension.config.id,
      () => ExtensionRuntime(
        extension,
        loadStorage: () async {
          final raw = await repository.getSetting(
            _storageKey(extension.config.id),
          );
          if (raw == null || raw.isEmpty) return {};
          try {
            return (jsonDecode(raw) as Map).cast<String, dynamic>();
          } catch (_) {
            return {};
          }
        },
        saveStorage: (map) => repository.setSetting(
          _storageKey(extension.config.id),
          jsonEncode(map),
        ),
        uiHandler: (action, payload) async {
          final handler = uiHandler;
          if (handler == null) {
            throw ExtensionException('当前环境不支持 $action');
          }
          return handler(action, payload);
        },
        onLog: onLog,
      ),
    );
  }

  // ---- 书籍函数（归一化 + 丢弃日志） ----

  Future<List<ExtensionItem>> _items(
    InstalledExtension ext,
    String fn,
    List<dynamic> args,
  ) async {
    final runtime = runtimeFor(ext);
    final value = await runtime.call(fn, args);
    if (value is! List) {
      throw ExtensionException(
        '$fn 应返回数组，实际返回 ${value.runtimeType}',
        extensionId: ext.config.id,
        functionName: fn,
      );
    }
    final items = <ExtensionItem>[];
    var dropped = 0;
    for (final raw in value) {
      final item = ExtensionItem.tryFromJson(raw);
      if (item == null) {
        dropped++;
      } else {
        items.add(item);
      }
    }
    if (dropped > 0) {
      onLog?.call(
        ExtensionLogEntry(
          DateTime.now(),
          ext.config.id,
          '$fn 丢弃 $dropped 条缺 id/title 的条目',
        ),
      );
    }
    return items;
  }

  Future<List<ExtensionItem>> search(
    InstalledExtension ext,
    String key,
    int page,
  ) => _items(ext, 'search', [key, page]);

  // ---- 扩展页偏好（布局/分类，持久化） ----

  static const layoutKey = 'ext_layout_v1';
  static const groupKey = 'ext_group_v1';

  /// 'list' | 'grid'
  Future<String> layout() async =>
      (await repository.getSetting(layoutKey)) == 'grid' ? 'grid' : 'list';

  Future<void> setLayout(String value) =>
      repository.setSetting(layoutKey, value == 'grid' ? 'grid' : 'list');

  /// 是否按类型分组显示。
  Future<bool> groupByType() async =>
      (await repository.getSetting(groupKey)) == '1';

  Future<void> setGroupByType(bool value) =>
      repository.setSetting(groupKey, value ? '1' : '0');

  // ---- 聚合搜索 ----

  /// 跨已启用书籍扩展同时搜，谁先返回谁先合并进快照回调；
  /// 单个扩展失败不拖垮整体，错误按扩展名收集回传。
  /// 返回全部完成后的合并列表。
  Future<List<AggregateEntry>> aggregateSearch(
    String key,
    int page, {
    AggregateMerger? merger,
    void Function(List<AggregateEntry> entries, int pending)? onUpdate,
    void Function(String extensionName, Object error)? onError,
    Future<List<ExtensionItem>> Function(InstalledExtension ext)? searchFn,
  }) async {
    final merge = merger ?? AggregateMerger(key);
    final exts = (await list())
        .where((e) => e.enabled && e.config.type == 'book')
        .toList();
    var pending = exts.length;
    onUpdate?.call(merge.entries, pending);
    await Future.wait([
      for (final ext in exts)
        () async {
          try {
            final items = searchFn != null
                ? await searchFn(ext)
                : await search(ext, key, page);
            merge.addAll(ext, items);
          } catch (e) {
            onError?.call(ext.config.name, e);
          } finally {
            pending--;
            onUpdate?.call(merge.entries, pending);
          }
        }(),
    ]);
    return merge.entries;
  }

  Future<List<ExtensionItem>> explore(
    InstalledExtension ext,
    String categoryId,
    Map<String, String> filters,
    int page,
  ) => _items(ext, 'explore', [categoryId, filters, page]);

  Future<ExtensionItem> getDetail(
    InstalledExtension ext,
    ExtensionItem item,
  ) async {
    final runtime = runtimeFor(ext);
    try {
      final value = await runtime.call('getDetail', [item.toJson()]);
      final detail = ExtensionItem.tryFromJson(value);
      if (detail == null) return item;
      return item.merge(detail);
    } on ExtensionException catch (e) {
      if (e.message.contains('未实现函数 getDetail')) return item;
      rethrow;
    }
  }

  Future<List<ExtensionChapter>> getChapters(
    InstalledExtension ext,
    ExtensionItem item,
  ) async {
    final runtime = runtimeFor(ext);
    final value = await runtime.call('getChapters', [item.toJson()]);
    if (value is! List) {
      throw ExtensionException(
        'getChapters 应返回数组，实际返回 ${value.runtimeType}',
        extensionId: ext.config.id,
        functionName: 'getChapters',
      );
    }
    return [
      for (final raw in value)
        if (ExtensionChapter.tryFromJson(raw) case final chapter?) chapter,
    ];
  }

  Future<String> getContent(
    InstalledExtension ext,
    ExtensionChapter chapter,
    ExtensionItem item,
  ) async {
    final runtime = runtimeFor(ext);
    final value = await runtime.call('getContent', [
      chapter.toJson(),
      item.toJson(),
      null,
    ]);
    if (value is String) return value;
    if (value is Map && value['text'] is String) return value['text'] as String;
    throw ExtensionException(
      'getContent 应返回正文字符串，实际返回 ${value.runtimeType}',
      extensionId: ext.config.id,
      functionName: 'getContent',
    );
  }

  // ---- 书架 ----

  static String shelfBookId(String extensionId, String itemId) =>
      'ext:$extensionId:$itemId';

  /// 加入书架：写 books(format='extension') + chapters(locator=chapterId，
  /// 正文为空打开时现取缓存) + ext_book 元数据。已在书架则刷新目录。
  Future<String> addToShelf(
    InstalledExtension ext,
    ExtensionItem item,
    List<ExtensionChapter> chapters,
  ) async {
    final bookId = shelfBookId(ext.config.id, item.id);
    final db = repository.db;
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.transaction(() async {
      await db
          .into(db.books)
          .insertOnConflictUpdate(
            BooksCompanion.insert(
              id: bookId,
              title: item.title,
              author: Value(item.author ?? '佚名'),
              format: 'extension',
              fileName: '${ext.config.name} · ${item.title}',
              totalWords: Value(item.wordCount ?? 0),
              addedAt: now,
            ),
          );
      // 刷新目录时保留已缓存正文（按 locator 对齐）
      final existing = await (db.select(
        db.chapters,
      )..where((t) => t.bookId.equals(bookId))).get();
      final cachedByLocator = {
        for (final c in existing)
          if (c.locator != null && c.blocksJson.isNotEmpty) c.locator!: c,
      };
      await (db.delete(
        db.chapters,
      )..where((t) => t.bookId.equals(bookId))).go();
      await db.batch((batch) {
        for (var i = 0; i < chapters.length; i++) {
          final chapter = chapters[i];
          final cached = cachedByLocator[chapter.id];
          batch.insert(
            db.chapters,
            ChaptersCompanion.insert(
              bookId: bookId,
              idx: i,
              title: chapter.title,
              blocksJson: cached?.blocksJson ?? '',
              wordCount: Value(cached?.wordCount ?? 0),
              locator: Value(chapter.id),
              kind: Value(chapter.isVolume ? 'volume' : 'chapter'),
            ),
          );
        }
      });
    });
    await repository.setSetting(
      bookMetaKey(bookId),
      jsonEncode({
        'extensionId': ext.config.id,
        'item': item.toJson(),
        'chapters': [for (final c in chapters) c.toJson()],
      }),
    );
    await runtimeFor(ext).emit('shelf.add', {'item': item.toJson()});
    return bookId;
  }

  Future<bool> isOnShelf(String extensionId, String itemId) async {
    final book = await repository.getBook(shelfBookId(extensionId, itemId));
    return book != null;
  }

  /// 阅读器打开扩展书章节时现取正文（repository 回调）。
  /// 返回正文纯文本；扩展不存在/失败抛明确错误。
  Future<String> fetchChapterText(String bookId, String chapterId) async {
    final raw = await repository.getSetting(bookMetaKey(bookId));
    if (raw == null) {
      throw const ExtensionException('扩展书元数据丢失，请从发现页重新加入书架');
    }
    final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
    final extensionId = '${meta['extensionId']}';
    final items = await list();
    final ext = items.where((e) => e.config.id == extensionId).firstOrNull;
    if (ext == null) {
      throw ExtensionException('扩展 $extensionId 已删除，无法打开正文');
    }
    final item = ExtensionItem.decode(jsonEncode(meta['item']));
    final chapters = [
      for (final c in (meta['chapters'] as List? ?? const []))
        if (ExtensionChapter.tryFromJson(c) case final chapter?) chapter,
    ];
    final chapter = chapters.where((c) => c.id == chapterId).firstOrNull;
    if (chapter == null) {
      throw ExtensionException('章节 $chapterId 不在目录中，请刷新目录');
    }
    final text = await getContent(ext, chapter, item);
    await runtimeFor(ext).emit('chapter.open', {
      'item': item.toJson(),
      'chapter': chapter.toJson(),
    });
    return text;
  }
}

/// 正文纯文本 → 阅读器 blocks（段落切分）。
List<ContentBlock> extensionTextToBlocks(String text) {
  final paragraphs = text
      .split(RegExp(r'\n\s*\n|\n'))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .toList();
  if (paragraphs.isEmpty) {
    return const [ContentBlock.paragraph('（本章暂无正文）')];
  }
  return [for (final p in paragraphs) ContentBlock.paragraph(p)];
}

String encodeExtensionBlocks(String text) =>
    encodeStoredChapterBlocks(extensionTextToBlocks(text));
