import 'dart:convert';

import 'library_repository.dart';

/// 浏览记录（batch170）：所有浏览都记，包括未加入宝藏的
/// 扩展预览。独立存 app_settings 一键，不依赖书籍记录——
/// 每日清理预览缓存删掉书籍记录后，浏览记录仍在、仍可
/// 点回扩展详情。同一内容一条，重复浏览更新时间并计数，
/// 最多保留 [browseHistoryMax] 条（最旧的先淘汰）。
const browseHistorySettingKey = 'browse_history_v1';
const browseHistoryMax = 200;

class BrowseHistoryEntry {
  const BrowseHistoryEntry({
    required this.key,
    required this.title,
    required this.author,
    required this.lastAt,
    this.coverUrl,
    this.coverAssetId,
    this.coverDecrypt,
    this.type,
    this.sourceName,
    this.extensionId,
    this.itemJson,
    this.count = 1,
  });

  /// 本地书为 bookId；扩展内容为 ext:扩展id:条目id
  /// （与书籍记录同 id，入架/预览/容器共用一条）。
  final String key;
  final String title;
  final String author;
  final int lastAt;
  final String? coverUrl;
  final int? coverAssetId;

  /// 封面解密声明（batch208）：扩展+加密封面（one 等）详情页
  /// 靠 config/条目声明解密，浏览记录此前没存、列表拿密文
  /// 当图片必然空白。存声明 JSON，显示时解析。
  final Map<String, dynamic>? coverDecrypt;

  /// book/comic/audio/video，未定型为 null。
  final String? type;
  final String? sourceName;
  final String? extensionId;

  /// 扩展条目原始 JSON，点回详情时还原 ExtensionItem。
  final Map<String, dynamic>? itemJson;
  final int count;

  bool get isExtension => extensionId != null;

  Map<String, Object?> toJson() => {
    'key': key,
    'title': title,
    'author': author,
    'lastAt': lastAt,
    if (coverUrl != null) 'coverUrl': coverUrl,
    if (coverAssetId != null) 'coverAssetId': coverAssetId,
    if (coverDecrypt != null) 'coverDecrypt': coverDecrypt,
    if (type != null) 'type': type,
    if (sourceName != null) 'sourceName': sourceName,
    if (extensionId != null) 'extensionId': extensionId,
    if (itemJson != null) 'itemJson': itemJson,
    'count': count,
  };

  static BrowseHistoryEntry? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = raw.cast<String, dynamic>();
    final key = json['key'];
    final title = json['title'];
    final lastAt = json['lastAt'];
    if (key is! String || key.isEmpty) return null;
    if (title is! String || title.isEmpty) return null;
    if (lastAt is! num) return null;
    final item = json['itemJson'];
    return BrowseHistoryEntry(
      key: key,
      title: title,
      author: json['author'] is String ? json['author'] as String : '佚名',
      lastAt: lastAt.toInt(),
      coverUrl: json['coverUrl'] is String ? json['coverUrl'] as String : null,
      coverAssetId: json['coverAssetId'] is num
          ? (json['coverAssetId'] as num).toInt()
          : null,
      coverDecrypt: json['coverDecrypt'] is Map
          ? (json['coverDecrypt'] as Map).cast<String, dynamic>()
          : null,
      type: json['type'] is String ? json['type'] as String : null,
      sourceName: json['sourceName'] is String
          ? json['sourceName'] as String
          : null,
      extensionId: json['extensionId'] is String
          ? json['extensionId'] as String
          : null,
      itemJson: item is Map ? item.cast<String, dynamic>() : null,
      count: json['count'] is num ? (json['count'] as num).toInt() : 1,
    );
  }

  BrowseHistoryEntry copyWith({
    String? title,
    String? author,
    int? lastAt,
    String? coverUrl,
    int? coverAssetId,
    Map<String, dynamic>? coverDecrypt,
    String? type,
    String? sourceName,
    Map<String, dynamic>? itemJson,
    int? count,
  }) => BrowseHistoryEntry(
    key: key,
    title: title ?? this.title,
    author: author ?? this.author,
    lastAt: lastAt ?? this.lastAt,
    coverUrl: coverUrl ?? this.coverUrl,
    coverAssetId: coverAssetId ?? this.coverAssetId,
    coverDecrypt: coverDecrypt ?? this.coverDecrypt,
    type: type ?? this.type,
    sourceName: sourceName ?? this.sourceName,
    extensionId: extensionId,
    itemJson: itemJson ?? this.itemJson,
    count: count ?? this.count,
  );
}

/// 浏览记录读写。写入串行队列，避免详情与容器同时记录时
/// 后写覆盖先写丢条目。
class BrowseHistoryStore {
  BrowseHistoryStore(this.repository);

  final LibraryRepository repository;
  static Future<void> _queue = Future<void>.value();

  Future<List<BrowseHistoryEntry>> list() async {
    final raw = await repository.getSetting(browseHistorySettingKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final entries = <BrowseHistoryEntry>[];
      for (final e in decoded) {
        final entry = BrowseHistoryEntry.tryFromJson(e);
        if (entry != null) entries.add(entry);
      }
      entries.sort((a, b) => b.lastAt.compareTo(a.lastAt));
      return entries;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _save(List<BrowseHistoryEntry> entries) async {
    final trimmed = entries.take(browseHistoryMax).toList();
    await repository.setSetting(
      browseHistorySettingKey,
      jsonEncode([for (final e in trimmed) e.toJson()]),
    );
  }

  /// 记录一次浏览。60 秒内同一内容的重复记录（详情→容器）
  /// 只更新时间不重复计数。
  Future<void> record(BrowseHistoryEntry entry) {
    final task = _queue.then((_) async {
      final entries = await list();
      final index = entries.indexWhere((e) => e.key == entry.key);
      final BrowseHistoryEntry merged;
      if (index >= 0) {
        final old = entries.removeAt(index);
        merged = old.copyWith(
          title: entry.title,
          author: entry.author,
          lastAt: entry.lastAt,
          // 空封面不冲掉已有封面（详情补全前列表条目常无封面）。
          coverUrl: (entry.coverUrl?.trim().isNotEmpty ?? false)
              ? entry.coverUrl
              : old.coverUrl,
          coverAssetId: entry.coverAssetId ?? old.coverAssetId,
          coverDecrypt: entry.coverDecrypt ?? old.coverDecrypt,
          type: entry.type,
          sourceName: entry.sourceName,
          itemJson: entry.itemJson,
          count: entry.lastAt - old.lastAt < 60 * 1000
              ? old.count
              : old.count + 1,
        );
      } else {
        merged = entry;
      }
      await _save([merged, ...entries]);
    });
    _queue = task.catchError((_) {});
    return task;
  }

  /// 记录一本已有书籍记录的浏览（宝藏详情/直接进容器）。
  /// 扩展书顺带带上条目 JSON，预览缓存被清理后仍可点回。
  Future<void> recordBook(Book book) async {
    Map<String, dynamic>? itemJson;
    String? coverUrl;
    Map<String, dynamic>? coverDecrypt;
    String? extensionId;
    String? type;
    if (book.format == 'extension') {
      final parts = book.id.split(':');
      if (parts.length >= 3 && parts.first == 'ext') {
        extensionId = parts[1];
      }
      type = await repository.getSetting('ext_type:${book.id}');
      try {
        final raw = await repository.getSetting('ext_item:${book.id}');
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            itemJson = decoded.cast<String, dynamic>();
            // 封面认别名与 {url,decrypt} 对象（batch208）：旧实现
            // 只认 cover 字符串，对象/别名时浏览列表无封面。
            for (final k in const [
              'cover',
              'coverUrl',
              'cover_url',
              'image',
              'imageUrl',
              'poster',
              'pic',
              'thumbnail',
              'thumb',
              'img',
              'imgUrl',
            ]) {
              final v = itemJson[k];
              if (v is Map) {
                final u = v['url'] ?? v['src'] ?? v['href'];
                if (u is String && u.trim().isNotEmpty) {
                  coverUrl = u.trim();
                  final d = v['decrypt'] ?? v['imageDecrypt'];
                  if (d is Map) coverDecrypt = d.cast<String, dynamic>();
                  break;
                }
              } else if (v is String && v.trim().isNotEmpty) {
                coverUrl = v.trim();
                break;
              }
            }
            if (coverDecrypt == null) {
              for (final k in const [
                'coverDecrypt',
                'imageDecrypt',
                'decrypt',
              ]) {
                final d = itemJson[k];
                if (d is Map) {
                  coverDecrypt = d.cast<String, dynamic>();
                  break;
                }
              }
            }
            type ??= itemJson['type'] as String?;
          }
        }
      } catch (_) {}
    } else {
      type = switch (book.format) {
        'comic' || 'cbz' || 'zip' => 'comic',
        'audio' || 'mp3' || 'm4a' || 'flac' || 'wav' || 'ogg' => 'audio',
        'video' || 'mp4' || 'mkv' || 'mov' || 'm3u8' => 'video',
        _ => 'book',
      };
    }
    await record(
      BrowseHistoryEntry(
        key: book.id,
        title: book.title,
        author: book.author,
        lastAt: DateTime.now().millisecondsSinceEpoch,
        coverUrl: coverUrl,
        coverAssetId: book.coverAssetId,
        coverDecrypt: coverDecrypt,
        type: type,
        extensionId: extensionId,
        itemJson: itemJson,
      ),
    );
  }

  /// 补封面（batch208）：已有记录缺封面时从书籍记录/条目
  /// JSON 补回并落盘，不改时间与计数。
  Future<void> backfillCover(
    String key, {
    String? coverUrl,
    int? coverAssetId,
    Map<String, dynamic>? coverDecrypt,
    Map<String, dynamic>? itemJson,
  }) {
    final task = _queue.then((_) async {
      final entries = await list();
      final index = entries.indexWhere((e) => e.key == key);
      if (index < 0) return;
      final old = entries[index];
      entries[index] = old.copyWith(
        coverUrl: (coverUrl?.trim().isNotEmpty ?? false)
            ? coverUrl
            : old.coverUrl,
        coverAssetId: coverAssetId ?? old.coverAssetId,
        coverDecrypt: coverDecrypt ?? old.coverDecrypt,
        itemJson: itemJson ?? old.itemJson,
      );
      await _save(entries);
    });
    _queue = task.catchError((_) {});
    return task;
  }

  Future<void> remove(String key) {
    final task = _queue.then((_) async {
      final entries = await list();
      await _save(entries.where((e) => e.key != key).toList());
    });
    _queue = task.catchError((_) {});
    return task;
  }

  Future<void> clear() {
    final task = _queue.then((_) async {
      await repository.deleteSetting(browseHistorySettingKey);
    });
    _queue = task.catchError((_) {});
    return task;
  }
}
