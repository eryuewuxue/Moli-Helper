import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:drift/drift.dart';

import '../core/content_block.dart';
import '../import/diagnostic_log.dart';
import 'chapter_codec.dart';
import 'database.dart';

/// Full-text search + backup/restore data logic (1.0.3).
///
/// Backup format (single JSON file, `moli-reader-backup.json`):
/// reading progress, bookmarks, highlights/notes, reader settings and
/// shelf metadata for every book. Book *files* are deliberately not
/// embedded (a library can be hundreds of MB); on restore, records are
/// matched to already-imported books by id, then by
/// title+author+file name, and records whose book is not on the device
/// yet are kept as pending and applied automatically once that book is
/// imported — never silently dropped.

class BookSearchHit {
  const BookSearchHit({
    required this.chapterIndex,
    required this.chapterTitle,
    required this.blockIndex,
    required this.startOffset,
    required this.endOffset,
    required this.excerpt,
    required this.excerptMatchStart,
  });

  final int chapterIndex;
  final String chapterTitle;
  final int blockIndex;

  /// UTF-16 offsets into the block text (reader anchor space).
  final int startOffset;
  final int endOffset;

  /// Context snippet around the match; the match itself starts at
  /// [excerptMatchStart] inside [excerpt] and is `endOffset-startOffset`
  /// long, so the UI can highlight it exactly.
  final String excerpt;
  final int excerptMatchStart;

  int get matchLength => endOffset - startOffset;
}

/// Literal search over decoded [blocks]. Case-insensitive for Latin
/// letters; CJK and punctuation match literally, so regex-special
/// characters in the query are safe.
///
/// [variants] (1.0.10 简繁互转） are alternate spellings of [query]
/// — chineseSearchVariants in pagination.dart — matched in the
/// same single pass: searching 国 finds 國 and vice versa, so
/// toggling 简繁 display never makes content unsearchable. The
/// conversion is 1:1, so every variant has the query's length and
/// hit offsets stay in the original text; identical spans from
/// several variants are reported once, in reading order.
List<BookSearchHit> searchBlocks(
  List<ContentBlock> blocks,
  String query, {
  required int chapterIndex,
  required String chapterTitle,
  int limit = 200,
  int contextChars = 28,
  List<String>? variants,
}) {
  final needles = <String>{
    for (final variant in variants ?? [query])
      if (variant.trim().isNotEmpty) variant.trim().toLowerCase(),
  }.toList();
  if (needles.isEmpty || limit <= 0) return const [];
  final hits = <BookSearchHit>[];
  for (var b = 0; b < blocks.length && hits.length < limit; b++) {
    final block = blocks[b];
    if (!block.isText || block.text.isEmpty) continue;
    final haystack = block.text.toLowerCase();
    // Every variant's matches in this block, merged into reading
    // order. Non-overlapping per variant (advance past each hit),
    // exactly like the single-needle scan this replaces.
    final matches = <(int, int)>[];
    // Only the first `remaining` matches per variant can enter the
    // merged top-`remaining`: a later match already has that many
    // distinct earlier spans ahead of it. Capping keeps a huge
    // block full of hits from materialising every occurrence.
    final remaining = limit - hits.length;
    for (final needle in needles) {
      var from = 0;
      var found = 0;
      while (found < remaining) {
        final at = haystack.indexOf(needle, from);
        if (at < 0) break;
        matches.add((at, at + needle.length));
        from = at + needle.length;
        found++;
      }
    }
    matches.sort((a, b) {
      final byStart = a.$1.compareTo(b.$1);
      return byStart != 0 ? byStart : b.$2.compareTo(a.$2);
    });
    var lastStart = -1;
    var lastEnd = -1;
    for (final (at, end) in matches) {
      if (hits.length >= limit) break;
      // Same span via another variant, or a shorter variant span
      // inside an already-reported one: report once.
      if (at == lastStart || (at >= lastStart && end <= lastEnd)) continue;
      lastStart = at;
      lastEnd = end;
      final excerptStart = (at - contextChars).clamp(0, block.text.length);
      final excerptEnd = (end + contextChars).clamp(0, block.text.length);
      final prefix = excerptStart > 0 ? '…' : '';
      final suffix = excerptEnd < block.text.length ? '…' : '';
      hits.add(
        BookSearchHit(
          chapterIndex: chapterIndex,
          chapterTitle: chapterTitle,
          blockIndex: b,
          startOffset: at,
          endOffset: end,
          excerpt:
              '$prefix${block.text.substring(excerptStart, excerptEnd).replaceAll('\n', ' ')}$suffix',
          excerptMatchStart: prefix.length + (at - excerptStart),
        ),
      );
    }
  }
  return hits;
}

/// Isolate entry: searches stored chapter text (plain JSON or the
/// 1.0.6 compressed form — decompression happens here, off the UI
/// isolate). Arguments are plain sendable values (index, title,
/// storedBlocks, plus the 简繁 search variants) — never the database.
List<BookSearchHit> searchChapterJson(
  List<(int, String, String)> chapters,
  String query,
  int limit, [
  List<String>? variants,
]) {
  final hits = <BookSearchHit>[];
  for (final (index, title, json) in chapters) {
    if (hits.length >= limit) break;
    List<ContentBlock> blocks;
    try {
      blocks = decodeStoredChapterBlocks(json);
    } catch (error) {
      // One undecodable chapter must not sink the whole search,
      // but it is data damage worth a trace (chapter index only,
      // never its text/title).
      logMoliDegradation(
        'search skipped undecodable chapter $index',
        error,
        name: 'moli.data',
      );
      continue;
    }
    hits.addAll(
      searchBlocks(
        blocks,
        query,
        chapterIndex: index,
        chapterTitle: title,
        limit: limit - hits.length,
        variants: variants,
      ),
    );
  }
  return hits;
}

// ---------------------------------------------------------------------------
// Backup
// ---------------------------------------------------------------------------

const backupFormat = 'moli-reader-backup';
const backupVersion = 1;
const pendingBackupSettingKey = 'pending_backup_records_v1';

/// Restore-side safety limits (1.0.5, item 10). A backup is a small
/// JSON of progress/bookmarks/highlights/settings — even a heavy
/// library stays far below these; anything beyond is treated as a
/// corrupt or hostile file and rejected before any write.
const backupMaxJsonChars = 64 * 1024 * 1024;
const backupMaxBooks = 10000;
const backupMaxProgressRows = 10000;
const backupMaxBookmarkRows = 100000;
const backupMaxHighlightRows = 100000;
const backupMaxSettingEntries = 64;
const backupMaxSettingValueChars = 256 * 1024;
const backupMaxExcerptChars = 20000;
const backupMaxNameChars = 2000;

/// Only these app_settings keys travel in a backup (1.0.5, item 10).
/// Per-book rendering metadata (`book_fonts:*`, `book_fixed_layout:*`)
/// and the pending-records blob are device-local and never exported or
/// accepted; unknown keys in a backup file are ignored, not stored.
const backupSettingsWhitelist = <String>{
  'reader_settings',
  'onboarding_completed_v1',
  'appearance_mode',
  // Reader menu/session prefs (system bars, keep-screen-on, volume
  // keys, progress-bar mode, auto-turn seconds): stored outside
  // reader_settings, so without this entry a restore silently
  // dropped them even though appearance_mode travelled.
  'reader_menu_prefs_v1',
  'shelf_sort_v1',
  'shelf_layout_v1',
  'root_nav_v1',
  'shelf_pinned_ids_v1',
  'treasure_groups_v1',
  'treasure_book_groups_v1',
  'treasure_group_row_v1',
  'extension_groups_v1',
  'extension_group_members_v1',
  'extension_group_row_v1',
  'extension_plus_groups_v1',
  'extension_plus_group_members_v1',
  'extension_plus_group_row_v1',
  'extension_plus_ids_v1',
  'browse_history_v1',
  'bubble_rules_v1',
  'dictionary_rules_v1',
  'player_settings_v1',
};

/// app_settings keys that only existed for removed features
/// (book sources, shelf groups).
/// Old backups may carry them (or a whole source segment, which is
/// ignored as an unknown top-level key); restore drops them silently
/// instead of counting them as damaged rows.
const legacySourceSettingKeys = <String>{
  'book_sources_v1',
  'book_source_variables_v1',
  'book_source_login_info_v1',
  'book_source_login_header_v1',
  'book_source_cookies_v1',
  'book_source_values_v1',
  'book_source_device_id_v1',
  'replace_rules_v1',
  'manual_proxy_v1',
  'shelf_groups_v1',
  'shelf_book_groups_v1',
};

bool isLegacySourceSettingKey(String key) =>
    legacySourceSettingKeys.contains(key) ||
    key.startsWith('online_meta:') ||
    key.startsWith('source_toc_v1:');

enum BackupImportMode {
  /// Keep existing data; newer progress wins, bookmarks/highlights are
  /// unioned (deduplicated), whitelisted settings in the backup win.
  /// Pending records for books this backup does not mention are kept;
  /// for books it does mention, this backup's records replace the
  /// pending ones.
  merge,

  /// Replace progress/bookmarks/highlights with the backup's, discard
  /// any older pending records, and replace the reader settings (if
  /// the backup carries none, local reader settings are cleared).
  /// Books themselves are never deleted and onboarding completion is
  /// never undone.
  overwrite,
}

class BackupImportResult {
  const BackupImportResult({
    required this.matchedBooks,
    required this.pendingBooks,
    required this.progressCount,
    required this.bookmarkCount,
    required this.highlightCount,
    this.skippedRows = 0,
  });

  final int matchedBooks;

  /// Books whose records are still waiting for the book to be imported
  /// after this restore (including pending kept from earlier restores
  /// in merge mode).
  final int pendingBooks;
  final int progressCount;
  final int bookmarkCount;
  final int highlightCount;

  /// Rows dropped by validation (bad indexes, oversized text, unknown
  /// settings keys, records for books not listed in the backup, …).
  final int skippedRows;

  String get summary =>
      '已匹配 $matchedBooks 本书，恢复进度 $progressCount 条、'
      '书签 $bookmarkCount 条、划线 $highlightCount 条'
      '${pendingBooks > 0 ? '；$pendingBooks 本书尚未导入，其记录已保留，导入后自动恢复' : ''}'
      '${skippedRows > 0 ? '；$skippedRows 条记录格式异常已跳过' : ''}。';
}

/// SHA-256 over the canonical JSON of [payload] (map keys sorted
/// recursively), so the checksum survives re-encoding (1.0.5, item 40).
String _backupChecksum(Map<String, dynamic> payload) {
  final canonical = _canonicalJson(payload);
  return sha256.convert(utf8.encode(canonical)).toString();
}

String _canonicalJson(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => '$k').toList()..sort();
    final entries = keys.map(
      (k) => '${jsonEncode(k)}:${_canonicalJson(value[k])}',
    );
    return '{${entries.join(',')}}';
  }
  if (value is List) {
    return '[${value.map(_canonicalJson).join(',')}]';
  }
  return jsonEncode(value);
}

Map<String, dynamic> _withChecksum(Map<String, dynamic> payload) {
  final copy = Map<String, dynamic>.of(payload)..remove('checksum');
  return {...copy, 'checksum': _backupChecksum(copy)};
}

Future<String> buildBackupJson(AppDatabase db) async {
  final allBooks = await db.select(db.books).get();
  // Book sources were removed: online books (deleted by the v7
  // migration; a survivor must not travel) and their records are
  // never exported. Settings already travel by whitelist only, so
  // no source segment is written.
  final onlineIds = {
    for (final b in allBooks)
      if (b.format == 'online') b.id,
  };
  final books = [
    for (final b in allBooks)
      if (!onlineIds.contains(b.id)) b,
  ];
  final progress = [
    for (final row in await db.select(db.readingProgresses).get())
      if (!onlineIds.contains(row.bookId)) row,
  ];
  final bookmarks = [
    for (final row in await db.select(db.bookmarks).get())
      if (!onlineIds.contains(row.bookId)) row,
  ];
  final highlights = [
    for (final row in await db.select(db.highlights).get())
      if (!onlineIds.contains(row.bookId)) row,
  ];
  final settings = await db.select(db.appSettings).get();
  final payload = <String, dynamic>{
    'format': backupFormat,
    'version': backupVersion,
    'app': '茉莉',
    'exportedAt': DateTime.now().toIso8601String(),
    'note': '包含阅读进度、书签、划线/笔记、阅读设置与书架信息；不包含书籍原文件，恢复时按书匹配已导入的书籍。',
    'books': [
      for (final b in books)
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
    ],
    'progress': [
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
    ],
    'bookmarks': [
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
    ],
    'highlights': [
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
    ],
    'settings': {
      for (final s in settings)
        if (backupSettingsWhitelist.contains(s.key)) s.key: s.value,
    },
  };
  return const JsonEncoder.withIndent('  ').convert(_withChecksum(payload));
}

Map<String, dynamic> _parseBackup(
  String jsonText, {
  int maxJsonChars = backupMaxJsonChars,
}) {
  if (jsonText.length > maxJsonChars) {
    throw const FormatException('备份文件过大，已拒绝恢复，未做任何修改。');
  }
  Object? decoded;
  try {
    decoded = jsonDecode(jsonText);
  } catch (error) {
    logMoliDegradation(
      'backup file is not valid JSON',
      error,
      name: 'moli.data',
    );
    throw const FormatException('备份文件不是有效的 JSON，未做任何修改。');
  }
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('备份文件格式不正确，未做任何修改。');
  }
  if (decoded['format'] != backupFormat) {
    throw const FormatException('这不是茉莉的备份文件，未做任何修改。');
  }
  final version = decoded['version'];
  if (version is! num || version < 1 || version > backupVersion) {
    throw const FormatException('备份版本比当前应用新，请先升级应用。未做任何修改。');
  }
  const rowLimits = <String, int>{
    'books': backupMaxBooks,
    'progress': backupMaxProgressRows,
    'bookmarks': backupMaxBookmarkRows,
    'highlights': backupMaxHighlightRows,
  };
  for (final entry in rowLimits.entries) {
    final value = decoded[entry.key];
    if (value != null && value is! List) {
      throw FormatException('备份文件损坏（${entry.key} 不是列表），未做任何修改。');
    }
    if (value is List && value.length > entry.value) {
      throw FormatException(
        '备份文件记录过多（${entry.key} 超过 ${entry.value} 条），已拒绝恢复，未做任何修改。',
      );
    }
  }
  final settings = decoded['settings'];
  if (settings != null && settings is! Map) {
    throw const FormatException('备份文件损坏（settings 不是对象），未做任何修改。');
  }
  if (settings is Map && settings.length > backupMaxSettingEntries) {
    throw const FormatException('备份文件设置项过多，已拒绝恢复，未做任何修改。');
  }
  // Integrity (item 40): backups exported since 1.0.5 carry a SHA-256
  // checksum; verify it when present. Older backups have none and are
  // still accepted.
  final checksum = decoded['checksum'];
  if (checksum != null) {
    if (checksum is! String) {
      throw const FormatException('备份文件校验和格式不正确，未做任何修改。');
    }
    final payload = Map<String, dynamic>.of(decoded)..remove('checksum');
    if (_backupChecksum(payload) != checksum.toLowerCase()) {
      throw const FormatException('备份文件校验失败（文件可能已损坏或被修改），未做任何修改。');
    }
  }
  return decoded;
}

List<Map<String, dynamic>> _rows(Map<String, dynamic> backup, String key) => [
  for (final row in (backup[key] as List? ?? const []))
    if (row is Map) row.cast<String, dynamic>(),
];

/// A validated non-negative index/offset, or null when the raw value is
/// not an integral number inside `[0, max]` (item 10).
int? _indexOf(Object? value, int max) {
  if (value is! num || !value.isFinite) return null;
  final asInt = value.toInt();
  if (value != asInt || asInt < 0 || asInt > max) return null;
  return asInt;
}

const _maxChapterIndex = 1000000;
const _maxBlockIndex = 10000000;
const _maxCharOffset = 100000000;

/// Millisecond timestamps: 0 (unknown, from older rows) .. year 2100.
int? _timestampOf(Object? value) => _indexOf(value, 4102444800000);

String? _textOf(Object? value, int maxChars) =>
    value is String && value.length <= maxChars ? value : null;

String _norm(Object? v) => '${v ?? ''}'.trim().toLowerCase();

/// Matches backup books to local books (1.0.5, item 29): exact id
/// first (same device / same file hash); then title+author, then
/// title+file name — but a fuzzy key only matches when it is unique on
/// *both* sides. Two local editions of 《三体》 or two backup books with
/// the same title+author are ambiguous and stay pending instead of
/// silently merging records into the wrong book.
Map<String, String> _matchBooks(
  List<Map<String, dynamic>> backupBooks,
  List<Book> localBooks,
) {
  final localIds = {for (final b in localBooks) b.id};
  Map<String, List<String>> indexLocal(String Function(Book) keyOf) {
    final map = <String, List<String>>{};
    for (final b in localBooks) {
      if (_norm(b.title).isEmpty) continue;
      map.putIfAbsent(keyOf(b), () => []).add(b.id);
    }
    return map;
  }

  final byTitleAuthor = indexLocal(
    (b) => '${_norm(b.title)}|${_norm(b.author)}',
  );
  final byTitleFile = indexLocal(
    (b) => '${_norm(b.title)}|${_norm(b.fileName)}',
  );
  Map<String, int> countBackupKeys(String Function(Map) keyOf) {
    final counts = <String, int>{};
    for (final b in backupBooks) {
      final key = keyOf(b);
      counts[key] = (counts[key] ?? 0) + 1;
    }
    return counts;
  }

  final backupTitleAuthorCounts = countBackupKeys(
    (b) => '${_norm(b['title'])}|${_norm(b['author'])}',
  );
  final backupTitleFileCounts = countBackupKeys(
    (b) => '${_norm(b['title'])}|${_norm(b['fileName'])}',
  );

  final mapping = <String, String>{};
  // A local book may be claimed by at most one backup book. Exact-id
  // matches claim first (pass 1) so a fuzzy title match can never
  // merge a second backup book's records into a local book that an
  // exact match already owns (or that another fuzzy match took);
  // the loser stays pending instead of silently merging.
  final claimedLocalIds = <String>{};
  for (final book in backupBooks) {
    final id = book['id'];
    if (id is! String || id.isEmpty) continue;
    if (localIds.contains(id) && claimedLocalIds.add(id)) {
      mapping[id] = id;
    }
  }
  for (final book in backupBooks) {
    final id = book['id'];
    if (id is! String || id.isEmpty || mapping.containsKey(id)) continue;
    if (_norm(book['title']).isEmpty) continue;
    String? uniqueHit(
      Map<String, List<String>> index,
      Map<String, int> backupCounts,
      String Function(Map) keyOf,
    ) {
      final key = keyOf(book);
      final candidates = index[key] ?? const <String>[];
      if (candidates.length != 1) return null;
      if (backupCounts[key] != 1) return null;
      if (claimedLocalIds.contains(candidates.single)) return null;
      return candidates.single;
    }

    final matched =
        uniqueHit(
          byTitleAuthor,
          backupTitleAuthorCounts,
          (b) => '${_norm(b['title'])}|${_norm(b['author'])}',
        ) ??
        uniqueHit(
          byTitleFile,
          backupTitleFileCounts,
          (b) => '${_norm(b['title'])}|${_norm(b['fileName'])}',
        );
    if (matched != null && claimedLocalIds.add(matched)) {
      mapping[id] = matched;
    }
  }
  return mapping;
}

/// Whether a pending book is superseded by a book in the incoming
/// backup (same id, or same title+author / title+file name).
bool _sameBackupBook(Map<String, dynamic> a, Map<String, dynamic> b) {
  if (a['id'] is String && a['id'] == b['id']) return true;
  if (_norm(a['title']).isEmpty || _norm(a['title']) != _norm(b['title'])) {
    return false;
  }
  return _norm(a['author']) == _norm(b['author']) ||
      _norm(a['fileName']) == _norm(b['fileName']);
}

/// Applies a backup inside one transaction: any failure rolls back, so
/// a corrupt file can never half-destroy existing data.
///
/// Pending bookkeeping (items 1+2): the pending set is recomputed on
/// every restore. Merge mode keeps pending books this backup does not
/// mention and replaces the ones it does; overwrite mode discards old
/// pending entirely. When nothing is left pending the stored pending
/// blob is deleted — previously it lingered forever and re-applied on
/// every later import, resurrecting highlights the user had deleted.
Future<BackupImportResult> applyBackupJson(
  AppDatabase db,
  String jsonText, {
  required BackupImportMode mode,
  int maxJsonChars = backupMaxJsonChars,
}) async {
  final backup = _parseBackup(jsonText, maxJsonChars: maxJsonChars);
  // Old backups may list online (book-source) books. They can never
  // be opened again: drop them and their records silently — not an
  // error, not pending, and never matched onto a local book that
  // happens to share the title. Unknown top-level segments (e.g. a
  // legacy source list) are likewise ignored.
  final onlineIds = <String>{
    for (final row in _rows(backup, 'books'))
      if (row['format'] == 'online' && row['id'] is String) row['id'] as String,
  };
  if (onlineIds.isNotEmpty) {
    backup['books'] = [
      for (final row in _rows(backup, 'books'))
        if (!onlineIds.contains(row['id'])) row,
    ];
    for (final key in const ['progress', 'bookmarks', 'highlights']) {
      backup[key] = [
        for (final row in _rows(backup, key))
          if (!onlineIds.contains(row['bookId'])) row,
      ];
    }
  }
  var skippedRows = 0;
  // Unknown forward-compatible settings may be ignored, but malformed rows
  // must never turn an "overwrite" restore into a partial wipe.
  var overwriteUnsafeRows = 0;

  // Validate book rows up front; records may only reference listed,
  // valid books.
  final backupBooks = <Map<String, dynamic>>[];
  final backupBookIds = <String>{};
  for (final row in _rows(backup, 'books')) {
    final id = _textOf(row['id'], 512);
    if (id == null ||
        id.isEmpty ||
        !backupBookIds.add(id) ||
        _textOf(row['title'], backupMaxNameChars) == null ||
        (row['author'] != null &&
            _textOf(row['author'], backupMaxNameChars) == null) ||
        (row['fileName'] != null &&
            _textOf(row['fileName'], backupMaxNameChars) == null)) {
      skippedRows++;
      overwriteUnsafeRows++;
      continue;
    }
    backupBooks.add(row);
  }

  var progressCount = 0;
  var bookmarkCount = 0;
  var highlightCount = 0;
  var matchedBooks = 0;
  var pendingBooks = 0;

  await db.transaction(() async {
    final localBooks = await db.select(db.books).get();
    final localById = {for (final b in localBooks) b.id: b};
    final mapping = _matchBooks(backupBooks, localBooks);
    matchedBooks = mapping.length;
    final unmatchedIds = <String>{
      for (final b in backupBooks)
        if (!mapping.containsKey(b['id'])) b['id'] as String,
    };

    if (mode == BackupImportMode.overwrite) {
      await db.delete(db.readingProgresses).go();
      await db.delete(db.bookmarks).go();
      await db.delete(db.highlights).go();
      final settings = backup['settings'];
      if (settings is! Map || !settings.containsKey('reader_settings')) {
        // Overwrite replaces reader settings too (see enum doc).
        await (db.delete(
          db.appSettings,
        )..where((t) => t.key.equals('reader_settings'))).go();
      }
    }

    // Shelf metadata (item 29): restore the original addedAt (earliest
    // wins) and lastOpenedAt (latest wins) for matched books.
    final metadataUpdates = <(String, BooksCompanion)>[];
    for (final book in backupBooks) {
      final localId = mapping[book['id']];
      if (localId == null) continue;
      final local = localById[localId]!;
      final addedAt = _timestampOf(book['addedAt']);
      final lastOpenedAt = _timestampOf(book['lastOpenedAt']);
      final newAddedAt =
          (addedAt != null && addedAt > 0 && addedAt < local.addedAt)
          ? addedAt
          : null;
      final newLastOpenedAt =
          (lastOpenedAt != null &&
              lastOpenedAt > 0 &&
              (local.lastOpenedAt == null ||
                  lastOpenedAt > local.lastOpenedAt!))
          ? lastOpenedAt
          : null;
      if (newAddedAt != null || newLastOpenedAt != null) {
        metadataUpdates.add((
          localId,
          BooksCompanion(
            addedAt: newAddedAt == null
                ? const Value.absent()
                : Value(newAddedAt),
            lastOpenedAt: newLastOpenedAt == null
                ? const Value.absent()
                : Value(newLastOpenedAt),
          ),
        ));
      }
    }
    if (metadataUpdates.isNotEmpty) {
      await db.batch((batch) {
        for (final (id, companion) in metadataUpdates) {
          batch.update(db.books, companion, where: (t) => t.id.equals(id));
        }
      });
    }

    // Progress: merge keeps whichever side was updated later.
    final existingProgress = {
      for (final p in await db.select(db.readingProgresses).get()) p.bookId: p,
    };
    final progressRows = <ReadingProgressesCompanion>[];
    final progressSeen = <String>{};
    for (final row in _rows(backup, 'progress')) {
      final localId = mapping[row['bookId']];
      if (localId == null) {
        if (!unmatchedIds.contains(row['bookId'])) {
          skippedRows++;
          overwriteUnsafeRows++;
        }
        continue;
      }
      final chapterIndex = _indexOf(row['chapterIndex'], _maxChapterIndex);
      final blockIndex = _indexOf(row['blockIndex'], _maxBlockIndex);
      final charOffset = _indexOf(row['charOffset'], _maxCharOffset);
      final updatedAt = _timestampOf(row['updatedAt']);
      final percent = row['percent'];
      if (chapterIndex == null ||
          blockIndex == null ||
          charOffset == null ||
          updatedAt == null ||
          (percent != null && (percent is! num || !percent.isFinite)) ||
          !progressSeen.add(localId)) {
        skippedRows++;
        overwriteUnsafeRows++;
        continue;
      }
      final existing = existingProgress[localId];
      if (mode == BackupImportMode.merge &&
          existing != null &&
          existing.updatedAt > updatedAt) {
        continue;
      }
      progressRows.add(
        ReadingProgressesCompanion(
          bookId: Value(localId),
          chapterIndex: Value(chapterIndex),
          blockIndex: Value(blockIndex),
          charOffset: Value(charOffset),
          percent: Value(
            (percent is num ? percent.toDouble() : 0.0).clamp(0.0, 1.0),
          ),
          finished: Value(row['finished'] == true),
          updatedAt: Value(updatedAt),
        ),
      );
    }
    if (progressRows.isNotEmpty) {
      await db.batch(
        (batch) =>
            batch.insertAllOnConflictUpdate(db.readingProgresses, progressRows),
      );
      progressCount = progressRows.length;
    }

    final bookmarkKeys = {
      for (final b in await db.select(db.bookmarks).get())
        '${b.bookId}|${b.chapterIndex}|${b.blockIndex}|${b.charOffset}',
    };
    final bookmarkRows = <BookmarksCompanion>[];
    for (final row in _rows(backup, 'bookmarks')) {
      final localId = mapping[row['bookId']];
      if (localId == null) {
        if (!unmatchedIds.contains(row['bookId'])) {
          skippedRows++;
          overwriteUnsafeRows++;
        }
        continue;
      }
      final chapterIndex = _indexOf(row['chapterIndex'], _maxChapterIndex);
      final blockIndex = _indexOf(row['blockIndex'], _maxBlockIndex);
      final charOffset = _indexOf(row['charOffset'], _maxCharOffset);
      final createdAt = _timestampOf(row['createdAt']);
      final chapterTitle = _textOf(
        row['chapterTitle'] ?? '',
        backupMaxNameChars,
      );
      final excerpt = _textOf(row['excerpt'] ?? '', backupMaxExcerptChars);
      if (chapterIndex == null ||
          blockIndex == null ||
          charOffset == null ||
          createdAt == null ||
          chapterTitle == null ||
          excerpt == null) {
        skippedRows++;
        overwriteUnsafeRows++;
        continue;
      }
      if (!bookmarkKeys.add('$localId|$chapterIndex|$blockIndex|$charOffset')) {
        continue;
      }
      bookmarkRows.add(
        BookmarksCompanion.insert(
          bookId: localId,
          chapterIndex: chapterIndex,
          blockIndex: blockIndex,
          charOffset: charOffset,
          chapterTitle: chapterTitle,
          excerpt: excerpt,
          createdAt: createdAt,
        ),
      );
    }
    if (bookmarkRows.isNotEmpty) {
      await db.batch(
        (batch) => batch.insertAll(
          db.bookmarks,
          bookmarkRows,
          mode: InsertMode.insertOrIgnore,
        ),
      );
      bookmarkCount = bookmarkRows.length;
    }

    final highlightKeys = {
      for (final h in await db.select(db.highlights).get())
        '${h.bookId}|${h.chapterIndex}|${h.blockIndex}|${h.startOffset}|${h.endBlockIndex ?? h.blockIndex}|${h.endOffset}',
    };
    final highlightRows = <HighlightsCompanion>[];
    for (final row in _rows(backup, 'highlights')) {
      final localId = mapping[row['bookId']];
      if (localId == null) {
        if (!unmatchedIds.contains(row['bookId'])) {
          skippedRows++;
          overwriteUnsafeRows++;
        }
        continue;
      }
      final chapterIndex = _indexOf(row['chapterIndex'], _maxChapterIndex);
      final blockIndex = _indexOf(row['blockIndex'], _maxBlockIndex);
      final startOffset = _indexOf(row['startOffset'], _maxCharOffset);
      final endOffset = _indexOf(row['endOffset'], _maxCharOffset);
      final createdAt = _timestampOf(row['createdAt']);
      final excerpt = _textOf(row['excerpt'] ?? '', backupMaxExcerptChars);
      final note = row['note'] == null
          ? null
          : _textOf(row['note'], backupMaxExcerptChars);
      var endBlockIndex = row['endBlockIndex'] == null
          ? null
          : _indexOf(row['endBlockIndex'], _maxBlockIndex);
      if (chapterIndex == null ||
          blockIndex == null ||
          startOffset == null ||
          endOffset == null ||
          createdAt == null ||
          excerpt == null ||
          (row['note'] != null && note == null) ||
          (row['endBlockIndex'] != null && endBlockIndex == null)) {
        skippedRows++;
        overwriteUnsafeRows++;
        continue;
      }
      // Normalise: same-block end is stored as NULL (unique-index key).
      if (endBlockIndex == blockIndex) endBlockIndex = null;
      final validRange = endBlockIndex == null
          ? endOffset > startOffset
          : endBlockIndex > blockIndex;
      if (!validRange) {
        skippedRows++;
        overwriteUnsafeRows++;
        continue;
      }
      final key =
          '$localId|$chapterIndex|$blockIndex|$startOffset|${endBlockIndex ?? blockIndex}|$endOffset';
      if (!highlightKeys.add(key)) continue;
      highlightRows.add(
        HighlightsCompanion.insert(
          bookId: localId,
          chapterIndex: chapterIndex,
          blockIndex: blockIndex,
          startOffset: startOffset,
          endBlockIndex: Value(endBlockIndex),
          endOffset: endOffset,
          excerpt: excerpt,
          colorArgb: _indexOf(row['colorArgb'], 0xFFFFFFFF) ?? 0xFFFFE082,
          note: Value(note),
          createdAt: createdAt,
        ),
      );
    }
    if (highlightRows.isNotEmpty) {
      await db.batch(
        (batch) => batch.insertAll(
          db.highlights,
          highlightRows,
          mode: InsertMode.insertOrIgnore,
        ),
      );
      highlightCount = highlightRows.length;
    }

    // Settings: whitelist only, string values only; onboarding
    // completion is never un-done by a restore.
    final settings = backup['settings'];
    if (settings is Map) {
      final settingRows = <AppSettingsCompanion>[];
      for (final entry in settings.entries) {
        final key = '${entry.key}';
        if (!backupSettingsWhitelist.contains(key)) {
          if (!isLegacySourceSettingKey(key)) skippedRows++;
          continue;
        }
        final value = _textOf(entry.value, backupMaxSettingValueChars);
        if (value == null) {
          skippedRows++;
          overwriteUnsafeRows++;
          continue;
        }
        if (key == 'onboarding_completed_v1' && value != '1') continue;
        settingRows.add(
          AppSettingsCompanion(key: Value(key), value: Value(value)),
        );
      }
      if (settingRows.isNotEmpty) {
        await db.batch(
          (batch) =>
              batch.insertAllOnConflictUpdate(db.appSettings, settingRows),
        );
      }
    }

    // --- Pending set recompute (items 1+2) ---------------------------
    final pendingBookRows = <Map<String, dynamic>>[];
    final pendingProgress = <Map<String, dynamic>>[];
    final pendingBookmarks = <Map<String, dynamic>>[];
    final pendingHighlights = <Map<String, dynamic>>[];

    if (mode == BackupImportMode.merge) {
      // Keep pending books this backup does not mention.
      final oldRow = await (db.select(
        db.appSettings,
      )..where((t) => t.key.equals(pendingBackupSettingKey))).getSingleOrNull();
      if (oldRow != null && oldRow.value.isNotEmpty) {
        try {
          final oldPending = _parseBackup(oldRow.value);
          final keptIds = <String>{};
          for (final oldBook in _rows(oldPending, 'books')) {
            if (oldBook['id'] is! String) continue;
            if (oldBook['format'] == 'online') continue;
            if (backupBooks.any((b) => _sameBackupBook(oldBook, b))) {
              continue; // Superseded by this backup, matched or not.
            }
            keptIds.add(oldBook['id'] as String);
            pendingBookRows.add(oldBook);
          }
          pendingProgress.addAll([
            for (final r in _rows(oldPending, 'progress'))
              if (keptIds.contains(r['bookId'])) r,
          ]);
          pendingBookmarks.addAll([
            for (final r in _rows(oldPending, 'bookmarks'))
              if (keptIds.contains(r['bookId'])) r,
          ]);
          pendingHighlights.addAll([
            for (final r in _rows(oldPending, 'highlights'))
              if (keptIds.contains(r['bookId'])) r,
          ]);
        } catch (error) {
          // Corrupt pending blob: drop it rather than retry forever.
          logMoliDegradation(
            'corrupt pending backup blob dropped on restore',
            error,
            name: 'moli.data',
          );
        }
      }
    }
    // This backup's unmatched books (replacing any older pending rows
    // for the same books, which were filtered out above).
    pendingBookRows.addAll([
      for (final b in backupBooks)
        if (unmatchedIds.contains(b['id'])) b,
    ]);
    pendingProgress.addAll([
      for (final r in _rows(backup, 'progress'))
        if (unmatchedIds.contains(r['bookId'])) r,
    ]);
    pendingBookmarks.addAll([
      for (final r in _rows(backup, 'bookmarks'))
        if (unmatchedIds.contains(r['bookId'])) r,
    ]);
    pendingHighlights.addAll([
      for (final r in _rows(backup, 'highlights'))
        if (unmatchedIds.contains(r['bookId'])) r,
    ]);

    pendingBooks = pendingBookRows.length;
    if (pendingBookRows.isEmpty) {
      // Nothing waiting: delete the blob so it can never re-apply and
      // resurrect records the user deleted after they were restored.
      await (db.delete(
        db.appSettings,
      )..where((t) => t.key.equals(pendingBackupSettingKey))).go();
    } else {
      final pending = _withChecksum(<String, dynamic>{
        'format': backupFormat,
        'version': backupVersion,
        'books': pendingBookRows,
        'progress': pendingProgress,
        'bookmarks': pendingBookmarks,
        'highlights': pendingHighlights,
        'settings': const <String, dynamic>{},
      });
      await db
          .into(db.appSettings)
          .insertOnConflictUpdate(
            AppSettingsCompanion(
              key: const Value(pendingBackupSettingKey),
              value: Value(jsonEncode(pending)),
            ),
          );
    }
    if (mode == BackupImportMode.overwrite && overwriteUnsafeRows > 0) {
      // Throwing inside the transaction rolls back the deletes above, so
      // a corrupt overwrite restores nothing and destroys nothing.
      throw FormatException(
        '备份中有 $overwriteUnsafeRows 条损坏或无法归属的记录，'
        '已取消覆盖恢复，未做任何修改。',
      );
    }
  });

  return BackupImportResult(
    matchedBooks: matchedBooks,
    pendingBooks: pendingBooks,
    progressCount: progressCount,
    bookmarkCount: bookmarkCount,
    highlightCount: highlightCount,
    skippedRows: skippedRows,
  );
}

/// Applies pending backup records whose books have since been imported.
/// Returns how many books were matched this time. The merge restore
/// recomputes the pending set, so applied books are removed from it
/// (and the blob deleted when empty) — applied records can never be
/// resurrected by a later import.
Future<int> applyPendingBackup(AppDatabase db) async {
  final row = await (db.select(
    db.appSettings,
  )..where((t) => t.key.equals(pendingBackupSettingKey))).getSingleOrNull();
  if (row == null || row.value.isEmpty) return 0;
  Map<String, dynamic> pending;
  try {
    pending = _parseBackup(row.value);
  } catch (error) {
    logMoliDegradation(
      'unparseable pending backup cleared',
      error,
      name: 'moli.data',
    );
    // Unparseable pending can never apply; clear it instead of
    // retrying (and potentially resurrecting) on every import.
    await (db.delete(
      db.appSettings,
    )..where((t) => t.key.equals(pendingBackupSettingKey))).go();
    return 0;
  }
  final pendingBooks = _rows(pending, 'books');
  final localPendingBooks = [
    for (final b in pendingBooks)
      if (b['format'] != 'online') b,
  ];
  if (localPendingBooks.length != pendingBooks.length &&
      localPendingBooks.isEmpty) {
    // Only online (book-source) books were waiting; they can never
    // be imported again, so clear the blob instead of retrying it
    // on every import forever.
    await (db.delete(
      db.appSettings,
    )..where((t) => t.key.equals(pendingBackupSettingKey))).go();
    return 0;
  }
  final localBooks = await db.select(db.books).get();
  final mapping = _matchBooks(localPendingBooks, localBooks);
  if (mapping.isEmpty) return 0;
  await applyBackupJson(db, row.value, mode: BackupImportMode.merge);
  return mapping.length;
}
